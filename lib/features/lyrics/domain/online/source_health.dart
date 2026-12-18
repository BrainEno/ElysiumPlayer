import 'dart:async';

import 'online_lyric_candidate.dart';
import 'online_lyric_query.dart';
import '../proofreading/proofread_outcome_journal.dart';
import '../proofreading/proofread_outcome_report.dart';

/// One probe of one lyric source: reachable and parseable, plus how long it
/// took and how many candidates the probe query brought back.
///
/// The probe asks every site the same fixed, public song metadata (never the
/// user's projects) so the answer is comparable across runs and machines.
class SourceProbeResult {
  final OnlineLyricSourceKind kind;
  final bool ok;
  final Duration latency;
  final int candidateCount;
  final String? failure;

  const SourceProbeResult({
    required this.kind,
    required this.ok,
    required this.latency,
    required this.candidateCount,
    this.failure,
  });

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'ok': ok,
    'latencyMs': latency.inMilliseconds,
    'candidateCount': candidateCount,
    if (failure != null) 'failure': failure,
  };

  static SourceProbeResult? tryParse(Object? raw) {
    if (raw is! Map ||
        raw['kind'] is! String ||
        raw['ok'] is! bool ||
        raw['latencyMs'] is! int ||
        raw['candidateCount'] is! int ||
        (raw['failure'] != null && raw['failure'] is! String))
      return null;
    final kind = OnlineLyricSourceKind.values.asNameMap()[raw['kind']];
    if (kind == null) return null;
    final latencyMs = raw['latencyMs'] as int;
    if (latencyMs < 0) return null;
    return SourceProbeResult(
      kind: kind,
      ok: raw['ok'] as bool,
      latency: Duration(milliseconds: latencyMs),
      candidateCount: raw['candidateCount'] as int,
      failure: raw['failure'] as String?,
    );
  }
}

/// The result of one self-check pass over every configured source.
class SourceHealthSnapshot {
  final DateTime checkedAtUtc;
  final List<SourceProbeResult> results;

  const SourceHealthSnapshot({
    required this.checkedAtUtc,
    required this.results,
  });

  /// Sources that answered with a parseable result.
  int get healthyCount => results.where((result) => result.ok).length;

  /// True when every configured source answered.
  bool get allOk => results.isNotEmpty && healthyCount == results.length;

  /// How old this self-check is; null on clocks that refuse to say.
  Duration? probeAge([DateTime? now]) {
    final reference = (now ?? DateTime.now()).toUtc();
    final age = reference.difference(checkedAtUtc);
    return age.isNegative ? null : age;
  }

  Map<String, Object?> toJson() => {
    'checkedAtUtc': checkedAtUtc.toIso8601String(),
    'results': [for (final result in results) result.toJson()],
  };

  static SourceHealthSnapshot? tryParse(Object? raw) {
    if (raw is! Map ||
        raw['checkedAtUtc'] is! String ||
        raw['results'] is! List)
      return null;
    final checkedAt = DateTime.tryParse(raw['checkedAtUtc'] as String);
    if (checkedAt == null || !checkedAt.isUtc) return null;
    final results = <SourceProbeResult>[];
    for (final item in raw['results'] as List) {
      final parsed = SourceProbeResult.tryParse(item);
      if (parsed == null) return null;
      results.add(parsed);
    }
    return SourceHealthSnapshot(checkedAtUtc: checkedAt, results: results);
  }

  SourceProbeResult? resultOf(OnlineLyricSourceKind kind) {
    for (final result in results) {
      if (result.kind == kind) return result;
    }
    return null;
  }
}

/// Availability and latency of one source across the saved probe history.
///
/// This is what answers 「网易云/酷狗接口健康度」 without any song content:
/// how often the source answered at all, and how fast it usually is.
class SourceHealthTrend {
  final OnlineLyricSourceKind kind;
  final int checks;
  final int okCount;
  final Duration? medianLatency;
  final DateTime? lastCheckedAtUtc;
  final String? lastFailure;

  const SourceHealthTrend({
    required this.kind,
    required this.checks,
    required this.okCount,
    this.medianLatency,
    this.lastCheckedAtUtc,
    this.lastFailure,
    List<SourceHealthSnapshot> history = const [],
  }) : _history = history;

  /// Checks with a parseable answer, 0–1. Null when there is no history.
  double? get availability => checks == 0 ? null : okCount / checks;

  /// True when the last three healthy probes are over twice as slow as the
  /// three before them: the site still answers, but something changed.
  bool get latencyRegressing {
    final healthy = [
      for (final snapshot in _history.reversed)
        if (snapshot.resultOf(kind)?.ok ?? false)
          snapshot.resultOf(kind)!.latency,
    ];
    if (healthy.length < 6) return false;
    Duration median(List<Duration> values) {
      final sorted = [...values]..sort();
      return sorted[sorted.length ~/ 2];
    }

    final recent = median(healthy.sublist(0, 3));
    final prior = median(healthy.sublist(3, 6));
    return recent > prior * 2;
  }

  /// Failed probes back-to-back from the newest one; 0 when healthy.
  ///
  /// The source that broke yesterday is worth saying out loud before any
  /// thresholds are tuned around its silence.
  int get consecutiveFailures {
    var streak = 0;
    for (final snapshot in _history.reversed) {
      final result = snapshot.resultOf(kind);
      if (result == null) continue;
      if (result.ok) break;
      streak += 1;
    }
    return streak;
  }

  final List<SourceHealthSnapshot> _history;

  factory SourceHealthTrend.fromSnapshots(
    OnlineLyricSourceKind kind,
    List<SourceHealthSnapshot> snapshots,
  ) {
    var checks = 0;
    var okCount = 0;
    final latencies = <Duration>[];
    DateTime? lastCheckedAtUtc;
    String? lastFailure;
    for (final snapshot in snapshots) {
      final result = snapshot.resultOf(kind);
      if (result == null) continue;
      checks += 1;
      lastCheckedAtUtc = snapshot.checkedAtUtc;
      if (result.ok) {
        okCount += 1;
        latencies.add(result.latency);
        lastFailure = null;
      } else {
        lastFailure = result.failure ?? '未知原因';
      }
    }
    latencies.sort((a, b) => a.compareTo(b));
    return SourceHealthTrend(
      kind: kind,
      checks: checks,
      okCount: okCount,
      medianLatency: latencies.isEmpty
          ? null
          : latencies[latencies.length ~/ 2],
      lastCheckedAtUtc: lastCheckedAtUtc,
      lastFailure: lastFailure,
      history: snapshots,
    );
  }
}

/// Probes every configured source with the same fixed query and times it.
///
/// A source counts as healthy when `search` returns (zero candidates is
/// still a healthy answer); a throw is classified as timeout or failure.
/// The probe never touches project or audio content.
class OnlineLyricSourceHealthProbe {
  /// Fixed public song metadata. Well known on all three catalogs, and
  /// obviously not taken from anyone's library.
  static const OnlineLyricQuery defaultProbeQuery = OnlineLyricQuery(
    title: '月亮代表我的心',
    artist: '邓丽君',
  );

  final List<OnlineLyricSource> sources;
  final Duration timeout;
  final OnlineLyricQuery probeQuery;

  const OnlineLyricSourceHealthProbe({
    required this.sources,
    this.timeout = const Duration(seconds: 8),
    this.probeQuery = defaultProbeQuery,
  });

  Future<SourceHealthSnapshot> probeAll({DateTime Function()? clock}) async {
    final stopwatch = Stopwatch()..start();
    final results = await Future.wait([
      for (final source in sources) _probeOne(source, stopwatch),
    ]);
    stopwatch.stop();
    return SourceHealthSnapshot(
      checkedAtUtc: (clock ?? DateTime.now)().toUtc(),
      results: List.unmodifiable(results),
    );
  }

  Future<SourceProbeResult> _probeOne(
    OnlineLyricSource source,
    Stopwatch stopwatch,
  ) async {
    final started = stopwatch.elapsed;
    try {
      final found = await source.search(probeQuery).timeout(timeout);
      return SourceProbeResult(
        kind: source.kind,
        ok: true,
        latency: stopwatch.elapsed - started,
        candidateCount: found.length,
      );
    } on TimeoutException {
      return SourceProbeResult(
        kind: source.kind,
        ok: false,
        latency: stopwatch.elapsed - started,
        candidateCount: 0,
        failure: '连接超时（${timeout.inSeconds} 秒无响应）',
      );
    } on Object catch (error) {
      final reason = '$error'.replaceAll(RegExp(r'\s+'), ' ').trim();
      return SourceProbeResult(
        kind: source.kind,
        ok: false,
        latency: stopwatch.elapsed - started,
        candidateCount: 0,
        failure: reason.length <= 80 ? reason : '${reason.substring(0, 80)}…',
      );
    }
  }
}

/// App-facing facade for the online-lyric diagnostics surface (round 69):
/// run and read source probes, and read the proofread outcome journal.
///
/// Presentation depends on this domain contract only; the file-backed
/// implementation lives in the data layer (#232 layering ratchet).
abstract interface class OnlineLyricDiagnostics {
  /// Probes every source once, stores the snapshot and returns it.
  Future<SourceHealthSnapshot> runProbe();

  /// Saved probe history, newest first.
  Future<List<SourceHealthSnapshot>> loadSnapshots();

  /// Saved 一键校对 run records, newest first.
  Future<List<ProofreadRunRecord>> loadOutcomes();

  /// Forgets the saved probe history and outcome records.
  Future<void> clearHistory();
}

/// Auto-probe policy for the diagnostics surface (round 69): opening the
/// self-check dialog re-runs a probe only when the newest one is old, so
/// the surface refreshes itself without nagging or hammering the sites.
extension OnlineLyricDiagnosticsStaleness on OnlineLyricDiagnostics {
  static const Duration defaultMaxAge = Duration(hours: 24);

  /// The settings-card teaser text; never throws.
  Future<String> quickSummary() async {
    final snapshots = await loadSnapshots();
    final records = await loadOutcomes();
    return ProofreadOutcomeReport.quickLine(
      snapshot: snapshots.isEmpty ? null : snapshots.first,
      stats: ProofreadOutcomeStats.fromRecords(records),
    );
  }

  /// The newest snapshot, re-probing when it is older than [maxAge].
  /// A failed background probe is not worth a dialog error: the stale
  /// snapshot simply stays.
  Future<SourceHealthSnapshot?> probeIfStale({
    Duration maxAge = defaultMaxAge,
  }) async {
    final snapshots = await loadSnapshots();
    final latest = snapshots.isEmpty ? null : snapshots.first;
    if (latest != null) {
      final age = DateTime.now().toUtc().difference(latest.checkedAtUtc);
      if (age < maxAge) return latest;
    }
    try {
      return await runProbe();
    } on Object {
      return latest;
    }
  }
}
