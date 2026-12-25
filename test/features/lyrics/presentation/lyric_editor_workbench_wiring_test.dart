import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/local_lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/formats/lyric_format_codec.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/forced_alignment_proofread_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/project_proofread_evidence.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_file_export_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/multiformat_lyric_export_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/workbench/waveform_timeline_model.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/controllers/lyric_editor_document_controller.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/lyric_editor_dependencies.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/screens/lyric_editor_screen.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/dual_asr_diff_workbench_panel.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/lyric_editor_toolbar.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/lyric_review_row.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/multiformat_export_dialog.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/waveform_timeline_canvas.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/playback_state.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_player_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/playback_session_service.dart';
import 'package:lyric_forge_ktv/features/project/data/repositories/memory_project_repository.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:provider/provider.dart';

Future<List<ForcedAlignedSpan>> _noAlignment({
  required String audioPath,
  required String text,
  required String language,
  required Duration audioDuration,
}) async => const [];

class _FakeAudioPlayer implements AudioPlayerService {
  final sought = <Duration>[];

  @override
  PlaybackState get currentState => const PlaybackState.idle();

  @override
  Stream<PlaybackState> get stateStream => const Stream.empty();

  @override
  Stream<Duration> get positionStream => const Stream.empty();

  @override
  Stream<Duration?> get durationStream => const Stream.empty();

  @override
  Future<void> seek(Duration position) async {
    sought.add(position);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlaybackSession implements PlaybackSessionService {
  @override
  PlaybackSessionState get currentState => const PlaybackSessionState();

  @override
  Stream<PlaybackSessionState> get stateStream => const Stream.empty();

  @override
  PlaybackState get playbackState => const PlaybackState.idle();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeLyricFileExport implements LyricFileExportService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeMultiformatExport implements MultiformatLyricExportService {
  int calls = 0;
  LyricFileFormat? lastFormat;

  @override
  Future<MultiformatExportResult?> exportDocument(
    LyricDocument document, {
    required LyricFileFormat format,
    required String suggestedFileName,
    bool includeWordTimings = true,
    bool polishWordTimings = false,
    bool applyGlobalOffset = false,
    String? title,
    String? artist,
    String? album,
  }) async {
    calls++;
    lastFormat = format;
    return MultiformatExportResult(
      outputPath: '/exports/$suggestedFileName${format.defaultExtension}',
      format: format,
      lineCount: document.lines.length,
      polishedWordTimings: polishWordTimings,
    );
  }

  @override
  Future<MultiformatRecoveryReport>
  recoverPendingTransactionsWithReport() async =>
      MultiformatRecoveryReport.empty;

  @override
  Future<int> recoverPendingTransactions() async => 0;
}

void main() {
  Future<({LyricEditorDocumentController editor, _FakeMultiformatExport multi})>
  openEditor(
    WidgetTester tester, {
    bool withMultiformat = true,
    bool withWaveform = true,
    bool withDualEvidence = true,
  }) async {
    final repository = MemoryProjectRepository();
    var project = await repository.createProject(name: '星河');
    project = await repository.updateProject(
      project.copyWith(
        lyricDocument: const LyricDocument(
          language: 'zh',
          lines: [
            LyricLine(
              text: '夜航船穿过星河',
              startTime: Duration(seconds: 1),
              endTime: Duration(seconds: 4),
            ),
            LyricLine(
              text: '风把远方吹得很轻',
              startTime: Duration(seconds: 5),
              endTime: Duration(seconds: 8),
            ),
          ],
        ),
        audioAsset: const AudioAsset(
          originalPath: 'song.wav',
          vocalPath: 'vocal.wav',
          format: 'wav',
          duration: Duration(seconds: 12),
        ),
      ),
    );

    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final multi = _FakeMultiformatExport();
    await tester.pumpWidget(
      MaterialApp(
        home: LyricEditorScreen(
          projectId: project.id,
          dependencies: LyricEditorDependencies(
            projectRepository: repository,
            playbackSession: _FakePlaybackSession(),
            audioPlayer: _FakeAudioPlayer(),
            lyricFileExport: _FakeLyricFileExport(),
            lyricFileImport: LocalLyricFileImportService(),
            forcedAlignmentRunner: _noAlignment,
            multiformatLyricExport: withMultiformat ? multi : null,
            waveformLoader: withWaveform
                ? (path) async => WaveformEnvelope(
                    totalDuration: const Duration(seconds: 12),
                    bucketDuration: const Duration(milliseconds: 50),
                    buckets: List.generate(
                      240,
                      (i) => const WaveformBucket(
                        minPeak: -0.4,
                        maxPeak: 0.4,
                        rms: 0.25,
                      ),
                    ),
                    vocalSpans: const [
                      VocalActivitySpan(
                        start: Duration(seconds: 1),
                        end: Duration(seconds: 4),
                      ),
                    ],
                  )
                : null,
            projectProofreadEvidenceLoader: withDualEvidence
                ? ({
                    required projectId,
                    required expectedProjectRevision,
                    required draft,
                  }) async => ProjectProofreadEvidenceResult.available(
                    secondary: const LyricDocument(
                      language: 'zh',
                      lines: [
                        LyricLine(
                          text: '夜航船穿过银河',
                          startTime: Duration(seconds: 1),
                          endTime: Duration(seconds: 4),
                        ),
                        LyricLine(
                          text: '风把远方吹得很轻',
                          startTime: Duration(seconds: 5),
                          endTime: Duration(seconds: 8),
                        ),
                      ],
                    ),
                    secondaryEngine: 'Qwen3-ASR',
                    capturedAtUtc: DateTime.utc(2026),
                  )
                : null,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final editor = Provider.of<LyricEditorDocumentController>(
      tester.element(find.byType(LyricReviewRow).first),
      listen: false,
    );
    return (editor: editor, multi: multi);
  }

  testWidgets('overflow menu toggles WaveformTimelineCanvas panel', (
    tester,
  ) async {
    await openEditor(tester);
    expect(find.byType(WaveformTimelineCanvas), findsNothing);

    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(LyricEditorOverflowMenu.toggleWaveformKey),
      findsOneWidget,
    );
    await tester.tap(find.byKey(LyricEditorOverflowMenu.toggleWaveformKey));
    await tester.pumpAndSettle();

    expect(find.byType(WaveformTimelineCanvas), findsOneWidget);

    // Toggle again to collapse.
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(LyricEditorOverflowMenu.toggleWaveformKey));
    await tester.pumpAndSettle();
    expect(find.byType(WaveformTimelineCanvas), findsNothing);
  });

  testWidgets(
    'overflow menu opens DualAsrDiffWorkbenchPanel and applies undoable adjudication',
    (tester) async {
      final (:editor, multi: _) = await openEditor(tester);

      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(LyricEditorOverflowMenu.dualAsrDiffKey));
      await tester.pumpAndSettle();

      expect(find.byType(DualAsrDiffWorkbenchPanel), findsOneWidget);
      // Row 0 differs ('星河' vs '银河'): pick secondary and apply.
      await tester.tap(
        find.byKey(DualAsrDiffWorkbenchPanel.pickSecondaryKey(0)),
      );
      await tester.pump();
      await tester.tap(find.byKey(DualAsrDiffWorkbenchPanel.applyButtonKey));
      await tester.pumpAndSettle();

      expect(find.byType(DualAsrDiffWorkbenchPanel), findsNothing);
      expect(editor.document!.lines.first.text, '夜航船穿过银河');
      expect(editor.canUndo, isTrue);

      editor.undo();
      expect(editor.document!.lines.first.text, '夜航船穿过星河');
    },
  );

  testWidgets(
    'overflow menu opens MultiformatExportDialog and exports via MultiformatLyricExportService',
    (tester) async {
      final (editor: _, :multi) = await openEditor(tester);

      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      final multiItem = find.byKey(
        LyricEditorOverflowMenu.multiformatExportKey,
      );
      await tester.ensureVisible(multiItem);
      await tester.pumpAndSettle();
      await tester.tap(multiItem);
      await tester.pumpAndSettle();

      expect(find.byType(MultiformatExportDialog), findsOneWidget);
      await tester.tap(find.byKey(const Key('format_chip_ass')));
      await tester.pump();
      await tester.tap(find.byKey(MultiformatExportDialog.exportConfirmKey));
      await tester.pumpAndSettle();

      expect(multi.calls, 1);
      expect(multi.lastFormat, LyricFileFormat.ass);
    },
  );
}
