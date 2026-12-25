import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'online_lyric_candidate.dart';

/// Circuit breaker state for one online lyric source.
enum OnlineLyricCircuitState {
  /// Normal operation: requests are allowed subject to rate limits.
  closed,

  /// Source recently failed repeatedly: requests fast-fail until cooldown ends.
  open,

  /// Cooldown elapsed: one probe request is allowed to test recovery.
  halfOpen,
}

/// Rate limit and circuit-breaker parameters for one [OnlineLyricSourceKind].
class OnlineLyricRateLimitConfig {
  /// Maximum requests started within [window].
  final int maxRequestsPerWindow;

  /// Sliding window duration for [maxRequestsPerWindow].
  final Duration window;

  /// Maximum in-flight concurrent requests to the same source.
  final int maxConcurrent;

  /// Consecutive failures before the circuit opens.
  final int failureThreshold;

  /// Initial open-circuit cooldown before transitioning to half-open.
  final Duration baseCooldown;

  /// Cap on exponential backoff cooldown for repeated circuit trips.
  final Duration maxCooldown;

  const OnlineLyricRateLimitConfig({
    this.maxRequestsPerWindow = 6,
    this.window = const Duration(seconds: 10),
    this.maxConcurrent = 2,
    this.failureThreshold = 3,
    this.baseCooldown = const Duration(seconds: 20),
    this.maxCooldown = const Duration(minutes: 5),
  });
}

/// Diagnostic snapshot of a source's rate limiter and circuit breaker.
class SourceRateLimitSnapshot {
  final OnlineLyricSourceKind kind;
  final OnlineLyricCircuitState circuitState;
  final int consecutiveFailures;
  final int activeRequests;
  final int requestsInWindow;
  final DateTime? openUntilUtc;

  const SourceRateLimitSnapshot({
    required this.kind,
    required this.circuitState,
    required this.consecutiveFailures,
    required this.activeRequests,
    required this.requestsInWindow,
    required this.openUntilUtc,
  });
}

/// Thrown when a source's circuit breaker is open and fast-failing requests.
class OnlineLyricCircuitOpenException implements Exception {
  final OnlineLyricSourceKind kind;
  final Duration remainingCooldown;

  const OnlineLyricCircuitOpenException({
    required this.kind,
    required this.remainingCooldown,
  });

  @override
  String toString() =>
      '${kind.label} 暂时熔断保护中（约 ${math.max(1, remainingCooldown.inSeconds)} 秒后重试）';
}

/// Per-source sliding-window rate limiter, concurrency gate, and exponential
/// backoff circuit breaker.
///
/// Pure Dart with injectable [clock] and [delay] so batch lyrics matching can
/// respect third-party lyric endpoints without real wall-clock waits in tests.
class OnlineLyricRateLimiter {
  final OnlineLyricRateLimitConfig defaultConfig;
  final Map<OnlineLyricSourceKind, OnlineLyricRateLimitConfig> perSourceConfigs;
  final DateTime Function() _clock;
  final Future<void> Function(Duration) _delay;

  final Map<OnlineLyricSourceKind, _SourceBucket> _buckets = {};

  OnlineLyricRateLimiter({
    this.defaultConfig = const OnlineLyricRateLimitConfig(),
    this.perSourceConfigs = const {},
    DateTime Function()? clock,
    Future<void> Function(Duration)? delay,
  }) : _clock = clock ?? DateTime.now,
       _delay = delay ?? Future<void>.delayed;

  OnlineLyricRateLimitConfig configFor(OnlineLyricSourceKind kind) =>
      perSourceConfigs[kind] ?? defaultConfig;

  /// Executes [action] under [kind]'s concurrency gate, sliding-window rate
  /// limit, and circuit breaker.
  Future<T> run<T>(
    OnlineLyricSourceKind kind,
    Future<T> Function() action,
  ) async {
    final config = configFor(kind);
    final bucket = _buckets.putIfAbsent(kind, _SourceBucket.new);

    _checkCircuitBeforeCall(kind, bucket);
    await _acquireConcurrency(bucket, config);
    try {
      await _waitForWindowSlot(bucket, config);
      final result = await action();
      _recordSuccess(bucket);
      return result;
    } on Object {
      _recordFailure(bucket, config);
      rethrow;
    } finally {
      _releaseConcurrency(bucket);
    }
  }

  /// Current state snapshot for [kind].
  SourceRateLimitSnapshot snapshot(OnlineLyricSourceKind kind) {
    final config = configFor(kind);
    final bucket = _buckets[kind];
    if (bucket == null) {
      return SourceRateLimitSnapshot(
        kind: kind,
        circuitState: OnlineLyricCircuitState.closed,
        consecutiveFailures: 0,
        activeRequests: 0,
        requestsInWindow: 0,
        openUntilUtc: null,
      );
    }
    final now = _clock().toUtc();
    _pruneWindow(bucket, config, now);
    final state = _effectiveCircuitState(bucket, now);
    return SourceRateLimitSnapshot(
      kind: kind,
      circuitState: state,
      consecutiveFailures: bucket.consecutiveFailures,
      activeRequests: bucket.activeRequests,
      requestsInWindow: bucket.requestTimestampsUtc.length,
      openUntilUtc: state == OnlineLyricCircuitState.open
          ? bucket.openUntilUtc
          : null,
    );
  }

  /// Resets the circuit breaker and window history for [kind] (or all sources
  /// when [kind] is null).
  void reset([OnlineLyricSourceKind? kind]) {
    if (kind == null) {
      _buckets.clear();
    } else {
      _buckets.remove(kind);
    }
  }

  void _checkCircuitBeforeCall(
    OnlineLyricSourceKind kind,
    _SourceBucket bucket,
  ) {
    final now = _clock().toUtc();
    final state = _effectiveCircuitState(bucket, now);
    if (state == OnlineLyricCircuitState.open) {
      final remaining = bucket.openUntilUtc!.difference(now);
      throw OnlineLyricCircuitOpenException(
        kind: kind,
        remainingCooldown: remaining.isNegative ? Duration.zero : remaining,
      );
    }
    if (state == OnlineLyricCircuitState.halfOpen) {
      if (bucket.halfOpenProbeInFlight) {
        throw OnlineLyricCircuitOpenException(
          kind: kind,
          remainingCooldown: const Duration(seconds: 1),
        );
      }
      bucket.halfOpenProbeInFlight = true;
    }
  }

  OnlineLyricCircuitState _effectiveCircuitState(
    _SourceBucket bucket,
    DateTime now,
  ) {
    final openUntil = bucket.openUntilUtc;
    if (openUntil == null) return OnlineLyricCircuitState.closed;
    if (now.isBefore(openUntil)) return OnlineLyricCircuitState.open;
    return OnlineLyricCircuitState.halfOpen;
  }

  Future<void> _acquireConcurrency(
    _SourceBucket bucket,
    OnlineLyricRateLimitConfig config,
  ) async {
    final maxConcurrent = math.max(1, config.maxConcurrent);
    if (bucket.activeRequests < maxConcurrent) {
      bucket.activeRequests++;
      return;
    }
    final completer = Completer<void>();
    bucket.waiters.addLast(completer);
    await completer.future;
    bucket.activeRequests++;
  }

  void _releaseConcurrency(_SourceBucket bucket) {
    bucket.activeRequests = math.max(0, bucket.activeRequests - 1);
    if (bucket.waiters.isNotEmpty) {
      final next = bucket.waiters.removeFirst();
      if (!next.isCompleted) next.complete();
    }
  }

  Future<void> _waitForWindowSlot(
    _SourceBucket bucket,
    OnlineLyricRateLimitConfig config,
  ) async {
    final limit = math.max(1, config.maxRequestsPerWindow);
    while (true) {
      final now = _clock().toUtc();
      _pruneWindow(bucket, config, now);
      if (bucket.requestTimestampsUtc.length < limit) {
        bucket.requestTimestampsUtc.addLast(now);
        return;
      }
      final oldest = bucket.requestTimestampsUtc.first;
      final wait = oldest.add(config.window).difference(now);
      if (wait <= Duration.zero) {
        bucket.requestTimestampsUtc.removeFirst();
        continue;
      }
      await _delay(wait);
      // Guard against fake clocks in tests that do not advance on delay:
      // if clock did not move, evict oldest timestamp to prevent spin lock.
      final after = _clock().toUtc();
      if (!after.isAfter(now)) {
        bucket.requestTimestampsUtc.removeFirst();
      }
    }
  }

  void _pruneWindow(
    _SourceBucket bucket,
    OnlineLyricRateLimitConfig config,
    DateTime now,
  ) {
    final cutoff = now.subtract(config.window);
    while (bucket.requestTimestampsUtc.isNotEmpty &&
        !bucket.requestTimestampsUtc.first.isAfter(cutoff)) {
      bucket.requestTimestampsUtc.removeFirst();
    }
  }

  void _recordSuccess(_SourceBucket bucket) {
    bucket.consecutiveFailures = 0;
    bucket.tripCount = 0;
    bucket.openUntilUtc = null;
    bucket.halfOpenProbeInFlight = false;
  }

  void _recordFailure(_SourceBucket bucket, OnlineLyricRateLimitConfig config) {
    final now = _clock().toUtc();
    final wasHalfOpen = bucket.halfOpenProbeInFlight;
    bucket.halfOpenProbeInFlight = false;
    bucket.consecutiveFailures++;
    if (wasHalfOpen || bucket.consecutiveFailures >= config.failureThreshold) {
      final multiplier = 1 << math.min(bucket.tripCount, 6);
      final computedMs = config.baseCooldown.inMilliseconds * multiplier;
      final clampedMs = math.min(computedMs, config.maxCooldown.inMilliseconds);
      bucket.openUntilUtc = now.add(Duration(milliseconds: clampedMs));
      bucket.tripCount++;
    }
  }
}

class _SourceBucket {
  final Queue<DateTime> requestTimestampsUtc = Queue<DateTime>();
  final Queue<Completer<void>> waiters = Queue<Completer<void>>();
  int activeRequests = 0;
  int consecutiveFailures = 0;
  int tripCount = 0;
  DateTime? openUntilUtc;
  bool halfOpenProbeInFlight = false;
}
