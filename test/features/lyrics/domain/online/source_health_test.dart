import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_query.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/source_health.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_outcome_journal.dart';

class _FakeSource implements OnlineLyricSource {
  _FakeSource(this.kind, this._search);

  @override
  final OnlineLyricSourceKind kind;

  final Future<List<OnlineLyricCandidate>> Function(OnlineLyricQuery query)
  _search;

  @override
  Future<List<OnlineLyricCandidate>> search(OnlineLyricQuery query) =>
      _search(query);
}

class _FakeOnlineDiagnostics implements OnlineLyricDiagnostics {
  _FakeOnlineDiagnostics({required this.snapshots, required this.onRun});

  final List<SourceHealthSnapshot> snapshots;
  final Future<SourceHealthSnapshot> Function() onRun;

  @override
  Future<List<SourceHealthSnapshot>> loadSnapshots() async => snapshots;

  @override
  Future<List<ProofreadRunRecord>> loadOutcomes() async => const [];

  @override
  Future<SourceHealthSnapshot> runProbe() => onRun();

  @override
  Future<void> clearHistory() async {
    snapshots.clear();
  }
}

void main() {
  OnlineLyricCandidate candidate(int id) => OnlineLyricCandidate(
    source: OnlineLyricSourceKind.lrclib,
    sourceId: '$id',
    title: '固定测试曲目',
    artist: '固定测试歌手',
    lyricText: '[00:01.00] 固定测试歌词',
    duration: const Duration(minutes: 3),
  );

  group('OnlineLyricSourceHealthProbe', () {
    test('a reachable source with parseable candidates is ok', () async {
      final probe = OnlineLyricSourceHealthProbe(
        sources: [
          _FakeSource(
            OnlineLyricSourceKind.lrclib,
            (query) async => [candidate(1), candidate(2)],
          ),
        ],
      );
      final snapshot = await probe.probeAll();
      expect(snapshot.results, hasLength(1));
      final result = snapshot.results.single;
      expect(result.ok, isTrue);
      expect(result.kind, OnlineLyricSourceKind.lrclib);
      expect(result.candidateCount, 2);
      expect(result.failure, isNull);
    });

    test('a source that answers nothing is reachable but noMatch', () async {
      final probe = OnlineLyricSourceHealthProbe(
        sources: [
          _FakeSource(OnlineLyricSourceKind.kugou, (query) async => []),
        ],
      );
      final result = (await probe.probeAll()).results.single;
      expect(result.ok, isTrue);
      expect(result.candidateCount, 0);
    });

    test('a source past the timeout is classified offline', () async {
      final probe = OnlineLyricSourceHealthProbe(
        sources: [
          _FakeSource(OnlineLyricSourceKind.netease, (query) {
            return Future<List<OnlineLyricCandidate>>.delayed(
              const Duration(milliseconds: 500),
              () => [candidate(3)],
            );
          }),
        ],
        timeout: const Duration(milliseconds: 40),
      );
      final result = (await probe.probeAll()).results.single;
      expect(result.ok, isFalse);
      expect(result.failure, contains('超时'));
    });

    test(
      'a thrown error is recorded as failed with its runtime type',
      () async {
        final probe = OnlineLyricSourceHealthProbe(
          sources: [
            _FakeSource(OnlineLyricSourceKind.lrclib, (query) async {
              throw StateError('boom');
            }),
          ],
        );
        final result = (await probe.probeAll()).results.single;
        expect(result.ok, isFalse);
        expect(result.failure, contains('boom'));
      },
    );

    test('one dead source does not hide the others', () async {
      final probe = OnlineLyricSourceHealthProbe(
        sources: [
          _FakeSource(OnlineLyricSourceKind.lrclib, (query) async {
            throw StateError('boom');
          }),
          _FakeSource(
            OnlineLyricSourceKind.kugou,
            (query) async => [candidate(4)],
          ),
        ],
      );
      final results = (await probe.probeAll()).results;
      expect(results, hasLength(2));
      expect(results[0].ok, isFalse);
      expect(results[1].ok, isTrue);
    });

    test('the probe query is fixed public metadata', () {
      const probe = OnlineLyricSourceHealthProbe(sources: []);
      expect(probe.probeQuery.title, '月亮代表我的心');
      expect(probe.probeQuery.artist, '邓丽君');
      expect(OnlineLyricSourceHealthProbe.defaultProbeQuery.title, '月亮代表我的心');
    });
  });

  group('SourceHealthSnapshot persistence', () {
    test('round-trips through JSON', () {
      final snapshot = SourceHealthSnapshot(
        checkedAtUtc: DateTime.utc(2026, 12, 9, 12, 30),
        results: const [
          SourceProbeResult(
            kind: OnlineLyricSourceKind.lrclib,
            ok: true,
            latency: Duration(milliseconds: 180),
            candidateCount: 2,
          ),
          SourceProbeResult(
            kind: OnlineLyricSourceKind.netease,
            ok: false,
            latency: Duration(milliseconds: 41),
            candidateCount: 0,
            failure: 'timeout',
          ),
        ],
      );
      final parsed = SourceHealthSnapshot.tryParse(snapshot.toJson());
      expect(parsed, isNotNull);
      expect(parsed!.checkedAtUtc, snapshot.checkedAtUtc);
      expect(parsed.results, hasLength(2));
      expect(parsed.resultOf(OnlineLyricSourceKind.lrclib)!.ok, isTrue);
      expect(
        parsed.resultOf(OnlineLyricSourceKind.netease)!.failure,
        'timeout',
      );
    });

    test('rejects rows that are not probe facts', () {
      expect(SourceHealthSnapshot.tryParse(<String, Object?>{}), isNull);
      expect(
        SourceHealthSnapshot.tryParse({
          'checkedAtUtc': 'not-a-date',
          'results': <Object?>[],
        }),
        isNull,
      );
      expect(
        SourceHealthSnapshot.tryParse({
          'checkedAtUtc': DateTime.utc(2026).toIso8601String(),
          'results': [
            <String, Object?>{'kindOf': 'lyrics'},
          ],
        }),
        isNull,
      );
    });
  });

  group('probeIfStale', () {
    SourceHealthSnapshot snapshotAt(DateTime at, {bool ok = true}) =>
        SourceHealthSnapshot(
          checkedAtUtc: at,
          results: [
            SourceProbeResult(
              kind: OnlineLyricSourceKind.lrclib,
              ok: ok,
              latency: const Duration(milliseconds: 90),
              candidateCount: ok ? 1 : 0,
              failure: ok ? null : '超时',
            ),
          ],
        );

    Future<SourceHealthSnapshot> probeAll() async =>
        snapshotAt(DateTime.now().toUtc());

    test('a fresh snapshot is not re-probed', () async {
      var runs = 0;
      final diagnostics = _FakeOnlineDiagnostics(
        snapshots: [
          snapshotAt(DateTime.now().toUtc().subtract(const Duration(hours: 1))),
        ],
        onRun: () {
          runs++;
          return probeAll();
        },
      );
      final latest = await diagnostics.probeIfStale();
      expect(runs, 0);
      expect(latest, isNotNull);
    });

    test('an old snapshot triggers one quiet re-probe', () async {
      var runs = 0;
      final diagnostics = _FakeOnlineDiagnostics(
        snapshots: [
          snapshotAt(
            DateTime.now().toUtc().subtract(const Duration(hours: 48)),
          ),
        ],
        onRun: () {
          runs++;
          return probeAll();
        },
      );
      await diagnostics.probeIfStale();
      expect(runs, 1);
    });

    test('no history triggers one quiet re-probe', () async {
      var runs = 0;
      final diagnostics = _FakeOnlineDiagnostics(
        snapshots: const [],
        onRun: () {
          runs++;
          return probeAll();
        },
      );
      final latest = await diagnostics.probeIfStale();
      expect(runs, 1);
      expect(latest, isNotNull);
    });

    test('a failing background probe keeps the stale snapshot', () async {
      final stale = snapshotAt(
        DateTime.now().toUtc().subtract(const Duration(hours: 48)),
      );
      final diagnostics = _FakeOnlineDiagnostics(
        snapshots: [stale],
        onRun: () async => throw StateError('offline'),
      );
      final latest = await diagnostics.probeIfStale();
      expect(latest, same(stale));
    });
  });

  group('SourceHealthTrend', () {
    test('computes availability and median latency from history', () {
      final at = DateTime.utc(2026, 12, 9);
      List<SourceHealthSnapshot> history(bool last) => [
        SourceHealthSnapshot(
          checkedAtUtc: at,
          results: const [
            SourceProbeResult(
              kind: OnlineLyricSourceKind.lrclib,
              ok: true,
              latency: Duration(milliseconds: 100),
              candidateCount: 1,
            ),
          ],
        ),
        SourceHealthSnapshot(
          checkedAtUtc: at.add(const Duration(hours: 1)),
          results: const [
            SourceProbeResult(
              kind: OnlineLyricSourceKind.lrclib,
              ok: true,
              latency: Duration(milliseconds: 300),
              candidateCount: 1,
            ),
          ],
        ),
        SourceHealthSnapshot(
          checkedAtUtc: at.add(const Duration(hours: 2)),
          results: [
            SourceProbeResult(
              kind: OnlineLyricSourceKind.lrclib,
              ok: last,
              latency: Duration(milliseconds: last ? 200 : 20),
              candidateCount: last ? 1 : 0,
              failure: last ? null : '超时',
            ),
          ],
        ),
      ];
      final trend = SourceHealthTrend.fromSnapshots(
        OnlineLyricSourceKind.lrclib,
        history(false),
      );
      expect(trend.checks, 3);
      expect(trend.okCount, 2);
      expect(trend.consecutiveFailures, 1);
      expect(trend.availability, closeTo(0.667, 0.01));
      // The median covers healthy answers only: 100ms and 300ms.
      expect(trend.medianLatency, const Duration(milliseconds: 300));
    });

    test('an empty history trends to nothing', () {
      final trend = SourceHealthTrend.fromSnapshots(
        OnlineLyricSourceKind.kugou,
        const [],
      );
      expect(trend.availability, isNull);
      expect(trend.medianLatency, isNull);
    });
  });
}
