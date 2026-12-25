import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_rate_limiter.dart';

void main() {
  group('OnlineLyricRateLimiter', () {
    test(
      'enforces sliding-window rate limit using injectable clock and delay',
      () async {
        var now = DateTime.utc(2026, 12, 25, 12, 0, 0);
        final delays = <Duration>[];
        final limiter = OnlineLyricRateLimiter(
          defaultConfig: const OnlineLyricRateLimitConfig(
            maxRequestsPerWindow: 2,
            window: Duration(seconds: 10),
            maxConcurrent: 2,
          ),
          clock: () => now,
          delay: (duration) async {
            delays.add(duration);
            now = now.add(duration);
          },
        );

        await limiter.run(OnlineLyricSourceKind.lrclib, () async => 'a');
        now = now.add(const Duration(seconds: 2));
        await limiter.run(OnlineLyricSourceKind.lrclib, () async => 'b');
        now = now.add(const Duration(seconds: 1));
        await limiter.run(OnlineLyricSourceKind.lrclib, () async => 'c');

        expect(delays, hasLength(1));
        expect(delays.single, const Duration(seconds: 7));
        expect(
          limiter.snapshot(OnlineLyricSourceKind.lrclib).circuitState,
          OnlineLyricCircuitState.closed,
        );
      },
    );

    test('caps concurrent in-flight requests per source', () async {
      final limiter = OnlineLyricRateLimiter(
        defaultConfig: const OnlineLyricRateLimitConfig(
          maxRequestsPerWindow: 10,
          maxConcurrent: 1,
        ),
        delay: (_) async {},
      );

      var active = 0;
      var maxObservedActive = 0;
      final firstStarted = Completer<void>();
      final releaseFirst = Completer<void>();

      final f1 = limiter.run(OnlineLyricSourceKind.netease, () async {
        active++;
        if (active > maxObservedActive) maxObservedActive = active;
        firstStarted.complete();
        await releaseFirst.future;
        active--;
        return 1;
      });

      await firstStarted.future;

      final f2 = limiter.run(OnlineLyricSourceKind.netease, () async {
        active++;
        if (active > maxObservedActive) maxObservedActive = active;
        active--;
        return 2;
      });

      expect(limiter.snapshot(OnlineLyricSourceKind.netease).activeRequests, 1);
      releaseFirst.complete();

      final results = await Future.wait([f1, f2]);
      expect(results, [1, 2]);
      expect(maxObservedActive, 1);
    });

    test(
      'opens circuit breaker after consecutive failures and recovers via half-open probe',
      () async {
        var now = DateTime.utc(2026, 12, 25, 12, 0, 0);
        final limiter = OnlineLyricRateLimiter(
          defaultConfig: const OnlineLyricRateLimitConfig(
            maxRequestsPerWindow: 20,
            failureThreshold: 2,
            baseCooldown: Duration(seconds: 30),
            maxCooldown: Duration(minutes: 2),
          ),
          clock: () => now,
          delay: (_) async {},
        );

        for (var i = 0; i < 2; i++) {
          await expectLater(
            limiter.run(
              OnlineLyricSourceKind.kugou,
              () async => throw Exception('HTTP 503'),
            ),
            throwsException,
          );
        }

        final openSnap = limiter.snapshot(OnlineLyricSourceKind.kugou);
        expect(openSnap.circuitState, OnlineLyricCircuitState.open);
        expect(openSnap.consecutiveFailures, 2);

        // Immediate call fast-fails with OnlineLyricCircuitOpenException.
        await expectLater(
          limiter.run(
            OnlineLyricSourceKind.kugou,
            () async => 'should-not-run',
          ),
          throwsA(isA<OnlineLyricCircuitOpenException>()),
        );

        // Advance past baseCooldown -> half-open probe succeeds -> closes circuit.
        now = now.add(const Duration(seconds: 31));
        expect(
          limiter.snapshot(OnlineLyricSourceKind.kugou).circuitState,
          OnlineLyricCircuitState.halfOpen,
        );

        final recovered = await limiter.run(
          OnlineLyricSourceKind.kugou,
          () async => 'ok',
        );
        expect(recovered, 'ok');
        final closedSnap = limiter.snapshot(OnlineLyricSourceKind.kugou);
        expect(closedSnap.circuitState, OnlineLyricCircuitState.closed);
        expect(closedSnap.consecutiveFailures, 0);
      },
    );

    test(
      'doubles cooldown on repeated half-open probe failures up to maxCooldown',
      () async {
        var now = DateTime.utc(2026, 12, 25, 12, 0, 0);
        final limiter = OnlineLyricRateLimiter(
          defaultConfig: const OnlineLyricRateLimitConfig(
            maxRequestsPerWindow: 20,
            failureThreshold: 1,
            baseCooldown: Duration(seconds: 20),
            maxCooldown: Duration(seconds: 50),
          ),
          clock: () => now,
          delay: (_) async {},
        );

        // Trip 1 -> 20s cooldown.
        await expectLater(
          limiter.run(
            OnlineLyricSourceKind.lrclib,
            () async => throw StateError('down'),
          ),
          throwsStateError,
        );
        expect(
          limiter.snapshot(OnlineLyricSourceKind.lrclib).openUntilUtc,
          now.add(const Duration(seconds: 20)),
        );

        // Half-open probe fails -> 40s cooldown.
        now = now.add(const Duration(seconds: 21));
        await expectLater(
          limiter.run(
            OnlineLyricSourceKind.lrclib,
            () async => throw StateError('still down'),
          ),
          throwsStateError,
        );
        expect(
          limiter.snapshot(OnlineLyricSourceKind.lrclib).openUntilUtc,
          now.add(const Duration(seconds: 40)),
        );

        // Next half-open probe fails -> clamped to maxCooldown (50s).
        now = now.add(const Duration(seconds: 41));
        await expectLater(
          limiter.run(
            OnlineLyricSourceKind.lrclib,
            () async => throw StateError('still down 2'),
          ),
          throwsStateError,
        );
        expect(
          limiter.snapshot(OnlineLyricSourceKind.lrclib).openUntilUtc,
          now.add(const Duration(seconds: 50)),
        );

        limiter.reset(OnlineLyricSourceKind.lrclib);
        expect(
          limiter.snapshot(OnlineLyricSourceKind.lrclib).circuitState,
          OnlineLyricCircuitState.closed,
        );
      },
    );
  });
}
