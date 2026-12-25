import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/local_multiformat_lyric_export_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/multiformat_export_recovery_registry.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/multiformat_lyric_file_io.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/formats/lyric_format_codec.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_file_export_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/multiformat_lyric_export_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/controllers/lyric_export_coordinator.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/multiformat_export_dialog.dart';
import 'package:lyric_forge_ktv/features/project/data/repositories/memory_project_repository.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';

const _sampleDocument = LyricDocument(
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
);

ProjectManifest _project({required ProcessingStage stage}) => ProjectManifest(
  id: 'p-multi',
  name: '夜航',
  artist: '林间',
  album: '星河集',
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
  currentStage: stage,
  lyricDocument: _sampleDocument,
);

Future<BuildContext> _host(WidgetTester tester) async {
  late BuildContext context;
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (value) {
            context = value;
            return const SizedBox.shrink();
          },
        ),
      ),
    ),
  );
  return context;
}

class _FakeMultiformatExportService implements MultiformatLyricExportService {
  _FakeMultiformatExportService({this.result, this.error});

  final MultiformatExportResult? result;
  final Object? error;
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
    if (error != null) throw error!;
    return result;
  }

  @override
  Future<MultiformatRecoveryReport>
  recoverPendingTransactionsWithReport() async =>
      MultiformatRecoveryReport.empty;

  @override
  Future<int> recoverPendingTransactions() async => 0;
}

Future<({String targetPath, List<int> originalBytes})> _plantCrashedTransaction(
  Directory dir, {
  required String fileName,
  required String txId,
  String originalContent = '[00:01.00]Original Line\n',
  String newContent = '[00:01.00]New Line\n',
}) async {
  final targetPath = '${dir.path}${Platform.pathSeparator}$fileName';
  final tempPath = '$targetPath.$txId.tmp';
  final backupPath = '$targetPath.$txId.bak';
  final journalPath = '$targetPath$atomicTransactionJournalSuffix';
  final originalBytes = utf8.encode(originalContent);
  final newBytes = utf8.encode(newContent);
  await File(backupPath).writeAsBytes(originalBytes, flush: true);
  await File(tempPath).writeAsBytes(newBytes, flush: true);
  final journal = AtomicTransactionJournal(
    transactionId: txId,
    targetPath: targetPath,
    tempPath: tempPath,
    backupPath: backupPath,
    originalSha256: sha256Hex(originalBytes),
    originalSizeBytes: originalBytes.length,
    newSha256: sha256Hex(newBytes),
    newSizeBytes: newBytes.length,
    phase: AtomicTransactionPhase.backedUp,
    createdAtUtc: DateTime.now().toUtc().toIso8601String(),
  );
  await File(journalPath).writeAsString(journal.toJsonString(), flush: true);
  return (targetPath: targetPath, originalBytes: originalBytes);
}

void main() {
  group('LocalMultiformatLyricExportService production wiring', () {
    test(
      'writes ASS and TTML atomically via MultiformatLyricFileIo with metadata and word polish',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'multiformat_export_wiring_',
        );
        addTearDown(() => dir.delete(recursive: true));

        final chosenPaths = <String>[];
        final service = LocalMultiformatLyricExportService(
          fileIo: const MultiformatLyricFileIo(),
          initialDirectory: () async => dir.path,
          pickSavePath:
              ({
                required dialogTitle,
                required fileName,
                required initialDirectory,
                required allowedExtensions,
                bytes,
              }) async {
                final out = '${dir.path}${Platform.pathSeparator}$fileName';
                chosenPaths.add(out);
                return out;
              },
        );

        final assResult = await service.exportDocument(
          _sampleDocument,
          format: LyricFileFormat.ass,
          suggestedFileName: '夜航',
          includeWordTimings: true,
          polishWordTimings: true,
          title: '夜航',
          artist: '林间',
        );
        expect(assResult, isNotNull);
        expect(assResult!.format, LyricFileFormat.ass);
        expect(assResult.polishedWordTimings, isTrue);
        final assText = await File(assResult.outputPath).readAsString();
        expect(assText, contains('[Script Info]'));
        expect(assText, contains(r'\kf'));
        final parsedAss = const LyricFormatRegistry().parseAuto(
          assText,
          fileName: '夜航.ass',
        );
        expect(parsedAss.document.lines.length, 2);

        final ttmlResult = await service.exportDocument(
          _sampleDocument,
          format: LyricFileFormat.ttml,
          suggestedFileName: '夜航',
          includeWordTimings: true,
          polishWordTimings: true,
          title: '夜航',
        );
        expect(ttmlResult, isNotNull);
        final ttmlText = await File(ttmlResult!.outputPath).readAsString();
        expect(ttmlText, contains('xmlns:ttm='));
        expect(ttmlText, contains('夜航'));
        expect(chosenPaths.length, 2);
      },
    );

    test('returns null cleanly when user cancels save picker', () async {
      final dir = await Directory.systemTemp.createTemp(
        'multiformat_cancel_wiring_',
      );
      addTearDown(() => dir.delete(recursive: true));

      final service = LocalMultiformatLyricExportService(
        initialDirectory: () async => dir.path,
        pickSavePath:
            ({
              required dialogTitle,
              required fileName,
              required initialDirectory,
              required allowedExtensions,
              bytes,
            }) async => null,
      );

      final result = await service.exportDocument(
        _sampleDocument,
        format: LyricFileFormat.srt,
        suggestedFileName: '夜航',
      );
      expect(result, isNull);
      expect(await dir.list().toList(), isEmpty);
    });

    test(
      'recoverPendingTransactions restores a crashed atomic write in initialDirectory',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'multiformat_recover_wiring_',
        );
        addTearDown(() => dir.delete(recursive: true));

        final targetPath = '${dir.path}${Platform.pathSeparator}song.lrc';
        const txId = 'tx-crash-1';
        final tempPath = '$targetPath.$txId.tmp';
        final backupPath = '$targetPath.$txId.bak';
        final journalPath = '$targetPath$atomicTransactionJournalSuffix';

        final originalBytes = utf8.encode('[00:01.00]Original Line\n');
        final newBytes = utf8.encode('[00:01.00]New Line\n');
        // Simulate crash right after moving target -> backup (target missing).
        await File(backupPath).writeAsBytes(originalBytes, flush: true);
        await File(tempPath).writeAsBytes(newBytes, flush: true);

        final journal = AtomicTransactionJournal(
          transactionId: txId,
          targetPath: targetPath,
          tempPath: tempPath,
          backupPath: backupPath,
          originalSha256: sha256Hex(originalBytes),
          originalSizeBytes: originalBytes.length,
          newSha256: sha256Hex(newBytes),
          newSizeBytes: newBytes.length,
          phase: AtomicTransactionPhase.backedUp,
          createdAtUtc: DateTime.now().toUtc().toIso8601String(),
        );
        await File(
          journalPath,
        ).writeAsString(journal.toJsonString(), flush: true);

        final service = LocalMultiformatLyricExportService(
          fileIo: const MultiformatLyricFileIo(),
          initialDirectory: () async => dir.path,
        );

        final recoveredCount = await service.recoverPendingTransactions();
        expect(recoveredCount, greaterThanOrEqualTo(1));
        expect(await File(targetPath).exists(), isTrue);
        expect(await File(targetPath).readAsBytes(), originalBytes);
      },
    );

    test(
      'registers custom export directory outside initialDirectory and recovers crashed transaction on restart',
      () async {
        final rootDir = await Directory.systemTemp.createTemp(
          'multiformat_custom_dir_recovery_',
        );
        addTearDown(() => rootDir.delete(recursive: true));

        final defaultLibDir = await Directory(
          '${rootDir.path}${Platform.pathSeparator}library',
        ).create();
        final customExportDir = await Directory(
          '${rootDir.path}${Platform.pathSeparator}custom_exports',
        ).create();
        final registryFile = File(
          '${rootDir.path}${Platform.pathSeparator}recovery_registry.json',
        );

        final registry = MultiformatExportRecoveryRegistry(
          resolveFile: () async => registryFile,
        );

        // First export writes to customExportDir outside defaultLibDir,
        // registering it before the atomic write runs.
        final writerService = LocalMultiformatLyricExportService(
          fileIo: const MultiformatLyricFileIo(),
          initialDirectory: () async => defaultLibDir.path,
          recoveryRegistry: registry,
          pickSavePath:
              ({
                required dialogTitle,
                required fileName,
                required initialDirectory,
                required allowedExtensions,
                bytes,
              }) async =>
                  '${customExportDir.path}${Platform.pathSeparator}$fileName',
        );

        final exported = await writerService.exportDocument(
          _sampleDocument,
          format: LyricFileFormat.lrc,
          suggestedFileName: 'first_export',
        );
        expect(exported, isNotNull);
        expect(await registryFile.exists(), isTrue);

        // Simulate a subsequent crash in that custom directory.
        final planted = await _plantCrashedTransaction(
          customExportDir,
          fileName: 'crashed_custom.lrc',
          txId: 'tx-custom-1',
        );

        // Simulate app restart with a fresh service instance + registry.
        final restartedService = LocalMultiformatLyricExportService(
          fileIo: const MultiformatLyricFileIo(),
          initialDirectory: () async => defaultLibDir.path,
          recoveryRegistry: MultiformatExportRecoveryRegistry(
            resolveFile: () async => registryFile,
          ),
        );

        final report = await restartedService
            .recoverPendingTransactionsWithReport();
        expect(report.recoveredCount, 1);
        expect(report.failures, isEmpty);
        expect(await File(planted.targetPath).exists(), isTrue);
        expect(
          await File(planted.targetPath).readAsBytes(),
          planted.originalBytes,
        );
      },
    );

    test(
      'recovers pending transactions in bounded subdirectories without crawling beyond maxSubdirectoryDepth',
      () async {
        final rootDir = await Directory.systemTemp.createTemp(
          'multiformat_subdir_recovery_',
        );
        addTearDown(() => rootDir.delete(recursive: true));

        final level1Dir = await Directory(
          '${rootDir.path}${Platform.pathSeparator}album_a',
        ).create();
        final level2Dir = await Directory(
          '${level1Dir.path}${Platform.pathSeparator}disc_1',
        ).create();
        final tooDeepDir = await Directory(
          '${level2Dir.path}${Platform.pathSeparator}too_deep',
        ).create();

        final plantedL1 = await _plantCrashedTransaction(
          level1Dir,
          fileName: 'track1.lrc',
          txId: 'tx-sub-1',
        );
        final plantedL2 = await _plantCrashedTransaction(
          level2Dir,
          fileName: 'track2.lrc',
          txId: 'tx-sub-2',
        );
        final plantedDeep = await _plantCrashedTransaction(
          tooDeepDir,
          fileName: 'track3.lrc',
          txId: 'tx-sub-deep',
        );

        final service = LocalMultiformatLyricExportService(
          fileIo: const MultiformatLyricFileIo(),
          initialDirectory: () async => rootDir.path,
          maxSubdirectoryDepth: 2,
        );

        final report = await service.recoverPendingTransactionsWithReport();
        expect(report.recoveredCount, 2);
        expect(await File(plantedL1.targetPath).exists(), isTrue);
        expect(await File(plantedL2.targetPath).exists(), isTrue);
        // Depth 3 must NOT be crawled automatically.
        expect(await File(plantedDeep.targetPath).exists(), isFalse);
      },
    );

    test(
      'rejects untrusted directory paths fail-closed without touching any files',
      () async {
        final rootDir = await Directory.systemTemp.createTemp(
          'multiformat_untrusted_paths_',
        );
        addTearDown(() => rootDir.delete(recursive: true));

        final registryFile = File(
          '${rootDir.path}${Platform.pathSeparator}registry.json',
        );
        final filesystemRoot = Platform.isWindows ? r'C:\' : '/';
        final symlinkPath =
            '${rootDir.path}${Platform.pathSeparator}symlink_like_dir';
        await Directory(symlinkPath).create();

        // Manually inject untrusted entries into the registry file.
        await registryFile.writeAsString(
          jsonEncode({
            'version': 1,
            'directories': [
              'relative/export/dir',
              '${rootDir.path}${Platform.pathSeparator}..${Platform.pathSeparator}escape',
              filesystemRoot,
              symlinkPath,
            ],
          }),
          flush: true,
        );

        final plantedInSymlink = await _plantCrashedTransaction(
          Directory(symlinkPath),
          fileName: 'untouched.lrc',
          txId: 'tx-sym-1',
        );

        final diagnostics = <String>[];
        final registry = MultiformatExportRecoveryRegistry(
          resolveFile: () async => registryFile,
          pathSafetyProbe: (path) {
            if (path == symlinkPath) return AtomicPathSafetyProbe.symbolicLink;
            return AtomicTransactionJournal.defaultPathSafetyProbe(path);
          },
        );
        final service = LocalMultiformatLyricExportService(
          fileIo: const MultiformatLyricFileIo(),
          recoveryRegistry: registry,
          pathSafetyProbe: (path) {
            if (path == symlinkPath) return AtomicPathSafetyProbe.symbolicLink;
            return AtomicTransactionJournal.defaultPathSafetyProbe(path);
          },
          onDiagnostic: (message, {error, stackTrace}) {
            diagnostics.add(message);
          },
        );

        final report = await service.recoverPendingTransactionsWithReport();
        expect(report.recoveredCount, 0);
        expect(report.scannedDirectories, isEmpty);
        expect(report.skippedDirectories.length, greaterThanOrEqualTo(4));
        expect(diagnostics, isNotEmpty);
        // Untrusted symlink directory must not be touched at all.
        expect(await File(plantedInSymlink.targetPath).exists(), isFalse);
      },
    );

    test(
      'inaccessible directory records diagnostic failure without blocking recovery of other directories',
      () async {
        final rootDir = await Directory.systemTemp.createTemp(
          'multiformat_inaccessible_dir_',
        );
        addTearDown(() => rootDir.delete(recursive: true));

        final blockedDir = await Directory(
          '${rootDir.path}${Platform.pathSeparator}blocked_dir',
        ).create();
        final healthyDir = await Directory(
          '${rootDir.path}${Platform.pathSeparator}healthy_dir',
        ).create();
        final registryFile = File(
          '${rootDir.path}${Platform.pathSeparator}registry.json',
        );

        final registry = MultiformatExportRecoveryRegistry(
          resolveFile: () async => registryFile,
        );
        await registry.registerDirectory(blockedDir.path);
        await registry.registerDirectory(healthyDir.path);

        final planted = await _plantCrashedTransaction(
          healthyDir,
          fileName: 'healthy.lrc',
          txId: 'tx-healthy-1',
        );

        final diagnostics = <String>[];
        final service = LocalMultiformatLyricExportService(
          fileIo: const MultiformatLyricFileIo(),
          recoveryRegistry: registry,
          listDirectoryEntries: (dirPath) async {
            if (dirPath == blockedDir.path) {
              throw FileSystemException('Permission denied', dirPath);
            }
            return Directory(dirPath).list(followLinks: false).toList();
          },
          onDiagnostic: (message, {error, stackTrace}) {
            diagnostics.add(message);
          },
        );

        final report = await service.recoverPendingTransactionsWithReport();
        expect(report.recoveredCount, 1);
        expect(report.failures.length, 1);
        expect(report.failures.single.path, blockedDir.path);
        expect(report.failures.single.reason, contains('Permission denied'));
        expect(diagnostics, isNotEmpty);
        expect(await File(planted.targetPath).exists(), isTrue);
        expect(
          await File(planted.targetPath).readAsBytes(),
          planted.originalBytes,
        );
      },
    );

    test(
      'concurrent startup recovery and export write to the same target serialize safely via pathLock',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'multiformat_race_recovery_write_',
        );
        addTearDown(() => dir.delete(recursive: true));

        final planted = await _plantCrashedTransaction(
          dir,
          fileName: 'shared.lrc',
          txId: 'tx-race-1',
        );

        final sharedLock = PathKeyedAsyncLock();
        final fileIo = MultiformatLyricFileIo(pathLock: sharedLock);
        final service = LocalMultiformatLyricExportService(
          fileIo: fileIo,
          initialDirectory: () async => dir.path,
          pickSavePath:
              ({
                required dialogTitle,
                required fileName,
                required initialDirectory,
                required allowedExtensions,
                bytes,
              }) async => planted.targetPath,
        );

        // Launch startup recovery and an export write to the exact same file concurrently.
        final results = await Future.wait<Object?>([
          service.recoverPendingTransactionsWithReport(),
          service.exportDocument(
            _sampleDocument,
            format: LyricFileFormat.lrc,
            suggestedFileName: 'shared',
          ),
        ]);

        final report = results[0] as MultiformatRecoveryReport;
        final exportResult = results[1] as MultiformatExportResult?;
        expect(report.failures, isEmpty);
        expect(exportResult, isNotNull);
        expect(await File(planted.targetPath).exists(), isTrue);
        // No leftover transaction journals or temp files after both complete.
        final remaining = await dir.list().toList();
        expect(
          remaining.where(
            (e) =>
                e.path.endsWith(atomicTransactionJournalSuffix) ||
                e.path.endsWith('.tmp'),
          ),
          isEmpty,
        );
      },
    );

    test(
      'repeated recoverPendingTransactionsWithReport calls are idempotent',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'multiformat_idempotent_recovery_',
        );
        addTearDown(() => dir.delete(recursive: true));

        final planted = await _plantCrashedTransaction(
          dir,
          fileName: 'idempotent.lrc',
          txId: 'tx-idem-1',
        );

        final service = LocalMultiformatLyricExportService(
          fileIo: const MultiformatLyricFileIo(),
          initialDirectory: () async => dir.path,
        );

        final first = await service.recoverPendingTransactionsWithReport();
        final second = await service.recoverPendingTransactionsWithReport();

        expect(first.recoveredCount, 1);
        expect(second.recoveredCount, 0);
        expect(second.failures, isEmpty);
        expect(
          await File(planted.targetPath).readAsBytes(),
          planted.originalBytes,
        );
      },
    );
  });

  group('LyricExportCoordinator.exportMultiformat', () {
    testWidgets('records exported stage and remembers chosen format', (
      tester,
    ) async {
      final context = await _host(tester);
      final repository = MemoryProjectRepository();
      await repository.restoreProject(
        _project(stage: ProcessingStage.lyricsEdited),
      );
      final service = _FakeMultiformatExportService(
        result: const MultiformatExportResult(
          outputPath: '/music/夜航.ass',
          format: LyricFileFormat.ass,
          lineCount: 2,
          polishedWordTimings: true,
        ),
      );
      final coordinator = LyricExportCoordinator(
        showMultiformatRequest:
            (ctx, {required document, required initialFormat}) async =>
                const MultiformatExportRequest(
                  format: LyricFileFormat.ass,
                  includeWordTimings: true,
                  polishWordTimings: true,
                  applyGlobalOffset: false,
                  serializedPreview: '[Script Info]',
                ),
      );

      final updated = await coordinator.exportMultiformat(
        context,
        service: service,
        projects: repository,
        project: _project(stage: ProcessingStage.lyricsEdited),
        document: _sampleDocument,
      );

      expect(updated, isNotNull);
      expect(updated!.currentStage, ProcessingStage.exported);
      expect(coordinator.lastMultiformat, LyricFileFormat.ass);
      expect(service.calls, 1);
      await tester.pump();
      expect(find.textContaining('ASS Karaoke 已原子导出'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets(
      'shows error snackbar when export throws LyricExportException',
      (tester) async {
        final context = await _host(tester);
        final repository = MemoryProjectRepository();
        await repository.restoreProject(
          _project(stage: ProcessingStage.lyricsEdited),
        );
        final service = _FakeMultiformatExportService(
          error: const LyricExportException('目标文件被占用'),
        );
        final coordinator = LyricExportCoordinator(
          showMultiformatRequest:
              (ctx, {required document, required initialFormat}) async =>
                  const MultiformatExportRequest(
                    format: LyricFileFormat.ttml,
                    includeWordTimings: true,
                    polishWordTimings: false,
                    applyGlobalOffset: false,
                    serializedPreview: '<tt/>',
                  ),
        );

        final updated = await coordinator.exportMultiformat(
          context,
          service: service,
          projects: repository,
          project: _project(stage: ProcessingStage.lyricsEdited),
          document: _sampleDocument,
        );

        expect(updated, isNull);
        final saved = await repository.getProjectById('p-multi');
        expect(saved!.currentStage, ProcessingStage.lyricsEdited);
        await tester.pump();
        expect(find.textContaining('目标文件被占用'), findsOneWidget);
        await tester.pump(const Duration(seconds: 5));
      },
    );
  });
}
