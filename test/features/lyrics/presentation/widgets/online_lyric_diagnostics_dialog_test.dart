import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/source_health.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/auto_proofread_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_outcome_journal.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/online_lyric_diagnostics_dialog.dart';

class _FakeDiagnostics implements OnlineLyricDiagnostics {
  final List<SourceHealthSnapshot> snapshots;
  final List<ProofreadRunRecord> records;
  int probeRuns = 0;

  _FakeDiagnostics({required this.snapshots, required this.records});

  @override
  Future<List<SourceHealthSnapshot>> loadSnapshots() async => snapshots;

  @override
  Future<List<ProofreadRunRecord>> loadOutcomes() async => records;

  @override
  Future<SourceHealthSnapshot> runProbe() async {
    probeRuns++;
    return snapshots.first;
  }

  @override
  Future<void> clearHistory() async {
    records.clear();
    snapshots.clear();
  }
}

void main() {
  SourceHealthSnapshot snapshot() => SourceHealthSnapshot(
    checkedAtUtc: DateTime.utc(2026, 12, 9, 10),
    results: const [
      SourceProbeResult(
        kind: OnlineLyricSourceKind.lrclib,
        ok: true,
        latency: Duration(milliseconds: 120),
        candidateCount: 2,
      ),
      SourceProbeResult(
        kind: OnlineLyricSourceKind.netease,
        ok: false,
        latency: Duration(milliseconds: 8000),
        candidateCount: 0,
        failure: 'timeout',
      ),
      SourceProbeResult(
        kind: OnlineLyricSourceKind.kugou,
        ok: true,
        latency: Duration(milliseconds: 220),
        candidateCount: 1,
      ),
    ],
  );

  ProofreadRunRecord run() => ProofreadRunRecord(
    at: DateTime.utc(2026, 12, 9, 9, 30),
    landing: ProofreadRunLanding.applied,
    status: AutoProofreadLyricStatus.applied,
    correctedLines: 12,
    insertedLines: 3,
    uncertainLines: 2,
    greyAccepted: 1,
  );

  Future<void> pumpDialog(
    WidgetTester tester,
    _FakeDiagnostics diagnostics,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showOnlineLyricDiagnosticsDialog(
                  context,
                  diagnostics: diagnostics,
                  autoProbe: false,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  group('onlineLyricDiagnosticsSummaryText', () {
    test('names every source and the landing counts, without content', () {
      final text = onlineLyricDiagnosticsSummaryText(
        snapshot: snapshot(),
        snapshots: [snapshot()],
        stats: ProofreadOutcomeStats.fromRecords([run()]),
      );
      expect(text, contains('LRCLIB'));
      expect(text, contains('网易云音乐'));
      expect(text, contains('酷狗音乐'));
      expect(text, contains('已应用：1'));
      expect(text, contains('改正 12 行'));
      expect(text, contains('灰区未决 2 行'));
      // The content-free promise of the whole feature:
      expect(text, isNot(contains('固定测试曲目')));
    });

    test('an empty history still produces an honest summary', () {
      final text = onlineLyricDiagnosticsSummaryText(
        snapshot: null,
        snapshots: const [],
        stats: ProofreadOutcomeStats.fromRecords(const []),
      );
      expect(text, contains('还没有跑过'));
      expect(text, contains('共 0 轮'));
    });
  });

  group('OnlineLyricDiagnosticsDialog', () {
    testWidgets('shows probes, landing bars and the copy action', (
      tester,
    ) async {
      final diagnostics = _FakeDiagnostics(
        snapshots: [snapshot()],
        records: [run()],
      );
      await pumpDialog(tester, diagnostics);

      expect(find.text(OnlineLyricDiagnosticsStrings.title), findsOneWidget);
      expect(find.text('LRCLIB'), findsOneWidget);
      expect(find.text('网易云音乐'), findsOneWidget);
      expect(
        find.text(
          OnlineLyricDiagnosticsStrings.landingLabel(
            ProofreadRunLanding.applied,
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.text('合计：改正 12 行 · 补全 3 行 · 置信确认 0 行 · 清理 0 行 · 灰区接受 1 / 未决 2'),
        findsOneWidget,
      );
      expect(
        find.text(OnlineLyricDiagnosticsStrings.copySummary),
        findsOneWidget,
      );
      expect(find.text('关闭'), findsOneWidget);
    });

    testWidgets('the probe button runs one self-check round', (tester) async {
      final diagnostics = _FakeDiagnostics(
        snapshots: [snapshot()],
        records: const [],
      );
      await pumpDialog(tester, diagnostics);

      await tester.tap(find.text(OnlineLyricDiagnosticsStrings.runProbe));
      await tester.pumpAndSettle();
      expect(diagnostics.probeRuns, 1);
    });

    testWidgets('an empty history says so instead of showing blanks', (
      tester,
    ) async {
      final diagnostics = _FakeDiagnostics(
        snapshots: const [],
        records: const [],
      );
      await pumpDialog(tester, diagnostics);

      expect(
        find.text(OnlineLyricDiagnosticsStrings.neverChecked),
        findsOneWidget,
      );
      expect(
        find.text(OnlineLyricDiagnosticsStrings.noOutcomes),
        findsOneWidget,
      );
    });
  });
}
