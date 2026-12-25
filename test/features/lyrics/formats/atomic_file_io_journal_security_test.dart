import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/multiformat_lyric_file_io.dart';

class _JournalUpdateFaultOps implements TransactionalFileSystemOps {
  final LocalAtomicFileSystemOps _delegate = const LocalAtomicFileSystemOps();

  @override
  bool get isWindows => true;

  bool failSecondJournalWrite;
  bool failTempToTargetRename;
  bool failBackupCleanup;
  int _journalTempWriteCount = 0;

  _JournalUpdateFaultOps({
    this.failSecondJournalWrite = false,
    this.failTempToTargetRename = false,
    this.failBackupCleanup = false,
  });

  @override
  Future<bool> exists(String path) => _delegate.exists(path);

  @override
  Future<void> createParentDirectory(String path) =>
      _delegate.createParentDirectory(path);

  @override
  Future<List<int>> readBytes(String path) => _delegate.readBytes(path);

  @override
  Future<String> readString(String path) => _delegate.readString(path);

  @override
  Future<List<String>> listSiblingPaths(String directoryPath) =>
      _delegate.listSiblingPaths(directoryPath);

  @override
  Future<void> writeStringFlush(String path, String content) async {
    if (path.endsWith(atomicTransactionJournalTempSuffix)) {
      _journalTempWriteCount++;
      if (failSecondJournalWrite && _journalTempWriteCount >= 2) {
        // Simulate interrupted / truncated write to temporary journal file.
        await _delegate.writeStringFlush(path, '{"version": 1, "phase":');
        throw FileSystemException('Injected interrupted journal update', path);
      }
    }
    await _delegate.writeStringFlush(path, content);
  }

  @override
  Future<void> rename(String fromPath, String toPath) async {
    final isTempToTarget =
        fromPath.endsWith('.tmp') && !toPath.endsWith('.bak');
    if (isTempToTarget && failTempToTargetRename) {
      throw FileSystemException('Injected swap failure', toPath);
    }
    await _delegate.rename(fromPath, toPath);
  }

  @override
  Future<void> delete(String path) async {
    if (path.endsWith('.bak') && failBackupCleanup) {
      throw FileSystemException('Injected backup cleanup lock', path);
    }
    await _delegate.delete(path);
  }
}

void main() {
  late Directory tempDir;
  late Directory outsideDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'elysium_journal_sec_test_',
    );
    outsideDir = await Directory.systemTemp.createTemp(
      'elysium_journal_outside_',
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
    if (await outsideDir.exists()) {
      await outsideDir.delete(recursive: true);
    }
  });

  String join(Directory dir, String name) =>
      '${dir.path}${Platform.pathSeparator}$name';

  Map<String, Object?> makeValidJournalMap({
    required String targetPath,
    required String txId,
    required String originalContent,
    required String newContent,
    String? tempPath,
    String? backupPath,
    Object? version = AtomicTransactionJournal.currentVersion,
    Object? phase = 'backedUp',
    Object? originalSha256,
    Object? newSha256,
    Object? newSizeBytes,
  }) {
    final origBytes = utf8.encode(originalContent);
    final newBytes = utf8.encode(newContent);
    return <String, Object?>{
      'version': version,
      'transactionId': txId,
      'targetPath': targetPath,
      'tempPath': tempPath ?? '$targetPath.$txId.tmp',
      'backupPath': backupPath ?? '$targetPath.$txId.bak',
      'originalSha256': originalSha256 ?? sha256Hex(origBytes),
      'originalSizeBytes': origBytes.length,
      'newSha256': newSha256 ?? sha256Hex(newBytes),
      'newSizeBytes': newSizeBytes ?? newBytes.length,
      'phase': phase,
      'createdAtUtc': DateTime.now().toUtc().toIso8601String(),
    };
  }

  group('Transaction journal strict validation & path-binding security', () {
    test('valid journal recovers normally and cleans up sidecars', () async {
      final target = join(tempDir, 'valid_song.lrc');
      const txId = 'tx_valid_1';
      const original = '[00:01.00]Original Valid Lyrics';
      const updated = '[00:01.00]New Uncommitted Lyrics';
      final bak = '$target.$txId.bak';
      final tmp = '$target.$txId.tmp';

      await File(bak).writeAsString(original);
      await File(tmp).writeAsString(updated);
      await File(MultiformatLyricFileIo.journalPathFor(target)).writeAsString(
        jsonEncode(
          makeValidJournalMap(
            targetPath: target,
            txId: txId,
            originalContent: original,
            newContent: updated,
          ),
        ),
        flush: true,
      );

      final io = MultiformatLyricFileIo(pathLock: PathKeyedAsyncLock());
      final result = await io.recoverFile(target);

      expect(result.recoveryPerformed, isTrue);
      expect(result.autoRecovered, isTrue);
      expect(result.manualInterventionRequired, isFalse);
      expect(result.targetVersion, AtomicTargetContentVersion.original);
      expect(await File(target).readAsString(), original);
      expect(await File(bak).exists(), isFalse);
      expect(await File(tmp).exists(), isFalse);
      expect(
        await File(MultiformatLyricFileIo.journalPathFor(target)).exists(),
        isFalse,
      );
    });

    test(
      'rejects journal whose targetPath points to another file without touching any file',
      () async {
        final target = join(tempDir, 'song_a.lrc');
        final otherFile = join(tempDir, 'song_b.lrc');
        const txId = 'tx_mismatch';
        const targetContent = '[00:01.00]Song A Intact';
        const otherContent = '[00:01.00]Song B Intact';
        const bakContent = '[00:01.00]Backup Intact';
        const tmpContent = '[00:01.00]Temp Intact';
        final bak = '$target.$txId.bak';
        final tmp = '$target.$txId.tmp';

        await File(target).writeAsString(targetContent);
        await File(otherFile).writeAsString(otherContent);
        await File(bak).writeAsString(bakContent);
        await File(tmp).writeAsString(tmpContent);

        final journalPath = MultiformatLyricFileIo.journalPathFor(target);
        await File(journalPath).writeAsString(
          jsonEncode(
            makeValidJournalMap(
              targetPath: otherFile,
              txId: txId,
              originalContent: bakContent,
              newContent: tmpContent,
              tempPath: tmp,
              backupPath: bak,
            ),
          ),
        );

        final io = MultiformatLyricFileIo(pathLock: PathKeyedAsyncLock());
        final result = await io.recoverFile(target);

        expect(result.recoveryPerformed, isFalse);
        expect(result.autoRecovered, isFalse);
        expect(result.manualInterventionRequired, isTrue);
        expect(
          result.state,
          AtomicFileTransactionState.manualInterventionRequired,
        );
        expect(await File(target).readAsString(), targetContent);
        expect(await File(otherFile).readAsString(), otherContent);
        expect(await File(bak).readAsString(), bakContent);
        expect(await File(tmp).readAsString(), tmpContent);
        expect(await File(journalPath).exists(), isTrue);
      },
    );

    test(
      'rejects journal whose tempPath points outside target directory and preserves external file',
      () async {
        final target = join(tempDir, 'song_temp_escape.lrc');
        final externalFile = join(outsideDir, 'important_user_notes.txt');
        const txId = 'tx_escape_tmp';
        const targetContent = '[00:01.00]Target Intact';
        const externalContent = 'DO NOT DELETE USER DATA';
        const bakContent = '[00:01.00]Backup Intact';
        final bak = '$target.$txId.bak';

        await File(target).writeAsString(targetContent);
        await File(externalFile).writeAsString(externalContent);
        await File(bak).writeAsString(bakContent);

        final journalPath = MultiformatLyricFileIo.journalPathFor(target);
        await File(journalPath).writeAsString(
          jsonEncode(
            makeValidJournalMap(
              targetPath: target,
              txId: txId,
              originalContent: targetContent,
              newContent: targetContent,
              tempPath: externalFile,
              backupPath: bak,
            ),
          ),
        );

        final io = MultiformatLyricFileIo(pathLock: PathKeyedAsyncLock());
        final result = await io.recoverFile(target);

        expect(result.recoveryPerformed, isFalse);
        expect(result.autoRecovered, isFalse);
        expect(result.manualInterventionRequired, isTrue);
        expect(await File(externalFile).exists(), isTrue);
        expect(await File(externalFile).readAsString(), externalContent);
        expect(await File(target).readAsString(), targetContent);
        expect(await File(bak).readAsString(), bakContent);
        expect(await File(journalPath).exists(), isTrue);
      },
    );

    test(
      'rejects journal whose backupPath points to another user data file (same dir or outside)',
      () async {
        final target = join(tempDir, 'song_bak_hijack.lrc');
        final userDataSameDir = join(tempDir, 'other_user_lyrics.lrc');
        const txId = 'tx_hijack_bak';
        const userDataContent = 'PRECIOUS USER LYRICS';
        const tmpContent = '[00:01.00]Temp Content';
        final tmp = '$target.$txId.tmp';

        await File(userDataSameDir).writeAsString(userDataContent);
        await File(tmp).writeAsString(tmpContent);

        final journalPath = MultiformatLyricFileIo.journalPathFor(target);
        await File(journalPath).writeAsString(
          jsonEncode(
            makeValidJournalMap(
              targetPath: target,
              txId: txId,
              originalContent: userDataContent,
              newContent: tmpContent,
              tempPath: tmp,
              backupPath: userDataSameDir,
            ),
          ),
        );

        final io = MultiformatLyricFileIo(pathLock: PathKeyedAsyncLock());
        final result = await io.recoverFile(target);

        expect(result.recoveryPerformed, isFalse);
        expect(result.autoRecovered, isFalse);
        expect(result.manualInterventionRequired, isTrue);
        expect(await File(target).exists(), isFalse);
        expect(await File(userDataSameDir).exists(), isTrue);
        expect(await File(userDataSameDir).readAsString(), userDataContent);
        expect(await File(tmp).readAsString(), tmpContent);
        expect(await File(journalPath).exists(), isTrue);
      },
    );

    test(
      'rejects unsupported journal version (never silently downgrades) and preserves all files',
      () async {
        final target = join(tempDir, 'song_v99.lrc');
        const txId = 'tx_v99';
        const bakContent = '[00:01.00]Backup V99';
        const tmpContent = '[00:01.00]Temp V99';
        final bak = '$target.$txId.bak';
        final tmp = '$target.$txId.tmp';

        await File(bak).writeAsString(bakContent);
        await File(tmp).writeAsString(tmpContent);

        final journalPath = MultiformatLyricFileIo.journalPathFor(target);
        await File(journalPath).writeAsString(
          jsonEncode(
            makeValidJournalMap(
              targetPath: target,
              txId: txId,
              originalContent: bakContent,
              newContent: tmpContent,
              version: 99,
            ),
          ),
        );

        final parsed = AtomicTransactionJournal.parseStrict(
          await File(journalPath).readAsString(),
        );
        expect(parsed.isValid, isFalse);
        expect(parsed.errorCode, 'unsupportedVersion');

        final io = MultiformatLyricFileIo(pathLock: PathKeyedAsyncLock());
        final result = await io.recoverFile(target);

        expect(result.recoveryPerformed, isFalse);
        expect(result.autoRecovered, isFalse);
        expect(result.manualInterventionRequired, isTrue);
        expect(await File(target).exists(), isFalse);
        expect(await File(bak).readAsString(), bakContent);
        expect(await File(tmp).readAsString(), tmpContent);
        expect(await File(journalPath).exists(), isTrue);
      },
    );

    test(
      'rejects unknown phase (never silently maps to prepared) and preserves all files',
      () async {
        final target = join(tempDir, 'song_unknown_phase.lrc');
        const txId = 'tx_phase';
        const bakContent = '[00:01.00]Backup Phase';
        const tmpContent = '[00:01.00]Temp Phase';
        final bak = '$target.$txId.bak';
        final tmp = '$target.$txId.tmp';

        await File(bak).writeAsString(bakContent);
        await File(tmp).writeAsString(tmpContent);

        final journalPath = MultiformatLyricFileIo.journalPathFor(target);
        await File(journalPath).writeAsString(
          jsonEncode(
            makeValidJournalMap(
              targetPath: target,
              txId: txId,
              originalContent: bakContent,
              newContent: tmpContent,
              phase: 'futurePhaseV2',
            ),
          ),
        );

        final parsed = AtomicTransactionJournal.parseStrict(
          await File(journalPath).readAsString(),
        );
        expect(parsed.isValid, isFalse);
        expect(parsed.errorCode, 'unknownPhase');

        final io = MultiformatLyricFileIo(pathLock: PathKeyedAsyncLock());
        final result = await io.recoverFile(target);

        expect(result.recoveryPerformed, isFalse);
        expect(result.manualInterventionRequired, isTrue);
        expect(await File(bak).readAsString(), bakContent);
        expect(await File(tmp).readAsString(), tmpContent);
        expect(await File(journalPath).exists(), isTrue);
      },
    );

    test('rejects invalid SHA-256 format and preserves all files', () async {
      final target = join(tempDir, 'song_bad_sha.lrc');
      const txId = 'tx_badsha';
      const bakContent = '[00:01.00]Backup Sha';
      const tmpContent = '[00:01.00]Temp Sha';
      final bak = '$target.$txId.bak';
      final tmp = '$target.$txId.tmp';

      await File(bak).writeAsString(bakContent);
      await File(tmp).writeAsString(tmpContent);

      final journalPath = MultiformatLyricFileIo.journalPathFor(target);
      await File(journalPath).writeAsString(
        jsonEncode(
          makeValidJournalMap(
            targetPath: target,
            txId: txId,
            originalContent: bakContent,
            newContent: tmpContent,
            originalSha256: 'NOT_A_VALID_SHA256_HEX',
          ),
        ),
      );

      final parsed = AtomicTransactionJournal.parseStrict(
        await File(journalPath).readAsString(),
      );
      expect(parsed.isValid, isFalse);
      expect(parsed.errorCode, 'invalidSha256');

      final io = MultiformatLyricFileIo(pathLock: PathKeyedAsyncLock());
      final result = await io.recoverFile(target);

      expect(result.recoveryPerformed, isFalse);
      expect(result.manualInterventionRequired, isTrue);
      expect(await File(bak).readAsString(), bakContent);
      expect(await File(tmp).readAsString(), tmpContent);
      expect(await File(journalPath).exists(), isTrue);
    });

    test(
      'rejects corrupted JSON and missing required fields while preserving all files',
      () async {
        final target = join(tempDir, 'song_corrupt.lrc');
        const targetContent = '[00:01.00]Existing Target';
        const bakContent = '[00:01.00]Existing Backup';
        final bak = '$target.tx_c.bak';
        final tmp = '$target.tx_c.tmp';
        await File(target).writeAsString(targetContent);
        await File(bak).writeAsString(bakContent);
        await File(tmp).writeAsString('[00:01.00]Temp');

        final journalPath = MultiformatLyricFileIo.journalPathFor(target);
        final io = MultiformatLyricFileIo(pathLock: PathKeyedAsyncLock());

        // Case A: Truncated / invalid JSON.
        await File(journalPath).writeAsString('{"version": 1, "targetPath":');
        final resCorrupt = await io.recoverFile(target);
        expect(resCorrupt.recoveryPerformed, isFalse);
        expect(resCorrupt.manualInterventionRequired, isTrue);
        expect(await File(target).readAsString(), targetContent);
        expect(await File(bak).readAsString(), bakContent);
        expect(await File(tmp).exists(), isTrue);
        expect(await File(journalPath).exists(), isTrue);

        // Case B: Valid JSON but missing version & newSha256.
        await File(
          journalPath,
        ).writeAsString(jsonEncode(<String, Object?>{'targetPath': target}));
        final resMissing = await io.recoverFile(target);
        expect(resMissing.recoveryPerformed, isFalse);
        expect(resMissing.manualInterventionRequired, isTrue);
        expect(await File(target).readAsString(), targetContent);
        expect(await File(bak).readAsString(), bakContent);
        expect(await File(tmp).exists(), isTrue);
        expect(await File(journalPath).exists(), isTrue);
      },
    );

    test(
      'rejects parent traversal (..) and symlink sidecars, while accepting Windows case/separator variants',
      () async {
        final target = join(tempDir, 'Track_Mixed.lrc');
        const txId = 'tx_path_rules';
        const origContent = '[00:01.00]Original';
        const newContent = '[00:01.00]Updated';
        final bak = '$target.$txId.bak';
        final tmp = '$target.$txId.tmp';

        await File(bak).writeAsString(origContent);
        await File(tmp).writeAsString(newContent);

        // 1. Parent traversal in tempPath (even via subdir/..) must be rejected.
        final traversalTemp =
            '${tempDir.path}${Platform.pathSeparator}..${Platform.pathSeparator}${outsideDir.path.split(Platform.pathSeparator).last}${Platform.pathSeparator}victim.txt';
        final outsideVictim = join(outsideDir, 'victim.txt');
        await File(outsideVictim).writeAsString('OUTSIDE VICTIM');

        final journalPath = MultiformatLyricFileIo.journalPathFor(target);
        await File(journalPath).writeAsString(
          jsonEncode(
            makeValidJournalMap(
              targetPath: target,
              txId: txId,
              originalContent: origContent,
              newContent: newContent,
              tempPath: traversalTemp,
              backupPath: bak,
            ),
          ),
        );

        final io = MultiformatLyricFileIo(pathLock: PathKeyedAsyncLock());
        final resTraversal = await io.recoverFile(target);
        expect(resTraversal.recoveryPerformed, isFalse);
        expect(resTraversal.manualInterventionRequired, isTrue);
        expect(await File(outsideVictim).readAsString(), 'OUTSIDE VICTIM');
        expect(await File(bak).readAsString(), origContent);
        expect(await File(tmp).readAsString(), newContent);
        expect(await File(journalPath).exists(), isTrue);

        // 2. Symlink check at sidecar path must be rejected deterministically.
        final validJournal = AtomicTransactionJournal.parseStrict(
          jsonEncode(
            makeValidJournalMap(
              targetPath: target,
              txId: txId,
              originalContent: origContent,
              newContent: newContent,
            ),
          ),
        ).journal!;

        final symlinkCheck = validJournal.validateBindingForTarget(
          target,
          pathLock: PathKeyedAsyncLock(),
          isWindows: Platform.isWindows,
          pathSafetyProbe: (p) => p == bak
              ? AtomicPathSafetyProbe.symbolicLink
              : AtomicPathSafetyProbe.safeEntity,
        );
        expect(symlinkCheck.isValid, isFalse);
        expect(symlinkCheck.errorCode, 'symlinkEscape');

        // 3. Windows case-insensitivity and separator variants ('/' vs '\').
        final winLock = PathKeyedAsyncLock(
          isWindowsOverride: () => true,
          currentDirectoryProvider: () => r'C:\Workspace',
          resolveExistingParentSymlinks: false,
        );
        final winJournal = AtomicTransactionJournal(
          transactionId: 'TxWin1',
          targetPath: r'C:\Music\Lyrics\Song_One.LRC',
          tempPath: 'c:/music/lyrics/song_one.lrc.txwin1.tmp',
          backupPath: r'C:\MUSIC\LYRICS\SONG_ONE.LRC.TXWIN1.BAK',
          originalSha256: sha256Hex(utf8.encode(origContent)),
          originalSizeBytes: origContent.length,
          newSha256: sha256Hex(utf8.encode(newContent)),
          newSizeBytes: newContent.length,
          phase: AtomicTransactionPhase.backedUp,
          createdAtUtc: DateTime.now().toUtc().toIso8601String(),
        );
        final winCheck = winJournal.validateBindingForTarget(
          'C:/Music/Lyrics/song_one.lrc',
          pathLock: winLock,
          isWindows: true,
          pathSafetyProbe: (_) => AtomicPathSafetyProbe.safeEntity,
        );
        expect(winCheck.isValid, isTrue, reason: winCheck.errorReason);

        // 4. POSIX case difference must be rejected when isWindows == false.
        final posixLock = PathKeyedAsyncLock(
          isWindowsOverride: () => false,
          currentDirectoryProvider: () => '/tmp',
          resolveExistingParentSymlinks: false,
        );
        final posixJournal = AtomicTransactionJournal(
          transactionId: 'txPosix',
          targetPath: '/tmp/Song.lrc',
          tempPath: '/tmp/Song.lrc.txPosix.tmp',
          backupPath: '/tmp/Song.lrc.txPosix.bak',
          originalSha256: sha256Hex(utf8.encode(origContent)),
          originalSizeBytes: origContent.length,
          newSha256: sha256Hex(utf8.encode(newContent)),
          newSizeBytes: newContent.length,
          phase: AtomicTransactionPhase.backedUp,
          createdAtUtc: DateTime.now().toUtc().toIso8601String(),
        );
        final posixMismatch = posixJournal.validateBindingForTarget(
          '/tmp/song.lrc',
          pathLock: posixLock,
          isWindows: false,
          pathSafetyProbe: (_) => AtomicPathSafetyProbe.safeEntity,
        );
        expect(posixMismatch.isValid, isFalse);
        expect(posixMismatch.errorCode, 'targetPathMismatch');
      },
    );
  });

  group('Original/new digest & size metadata consistency (P0)', () {
    test(
      'accepts originalSha256=null and originalSizeBytes=null as valid new-file journal, '
      'but refuses to auto-restore an unverified backup',
      () async {
        final target = join(tempDir, 'new_file_tx.lrc');
        const txId = 'tx_newfile';
        const newContent = '[00:01.00]Brand New File';
        const mysteryBakContent = '[00:01.00]Unverified Backup File';
        final bak = '$target.$txId.bak';
        final tmp = '$target.$txId.tmp';

        await File(bak).writeAsString(mysteryBakContent);
        await File(tmp).writeAsString(newContent);

        final journalMap = makeValidJournalMap(
          targetPath: target,
          txId: txId,
          originalContent: '',
          newContent: newContent,
        );
        journalMap['originalSha256'] = null;
        journalMap['originalSizeBytes'] = null;

        final journalRaw = jsonEncode(journalMap);
        final parsed = AtomicTransactionJournal.parseStrict(journalRaw);
        expect(parsed.isValid, isTrue, reason: parsed.errorReason);
        expect(parsed.journal!.originalSha256, isNull);
        expect(parsed.journal!.originalSizeBytes, isNull);

        final journalPath = MultiformatLyricFileIo.journalPathFor(target);
        await File(journalPath).writeAsString(journalRaw, flush: true);

        // Even though the journal parses as a valid new-file transaction,
        // recovery MUST NOT blindly restore a backup without original digest!
        final io = MultiformatLyricFileIo(pathLock: PathKeyedAsyncLock());
        final inspection = await io.inspectRecoveryState(target);
        expect(inspection.manualInterventionRequired, isTrue);

        final result = await io.recoverFile(target);
        expect(result.recoveryPerformed, isFalse);
        expect(result.autoRecovered, isFalse);
        expect(result.manualInterventionRequired, isTrue);
        expect(
          result.state,
          AtomicFileTransactionState.manualInterventionRequired,
        );
        expect(await File(target).exists(), isFalse);
        expect(await File(bak).readAsString(), mysteryBakContent);
        expect(await File(tmp).readAsString(), newContent);
        expect(await File(journalPath).readAsString(), journalRaw);
      },
    );

    test(
      'rejects originalSha256=null with originalSizeBytes=100 and preserves all files',
      () async {
        final target = join(tempDir, 'half_missing_sha.lrc');
        const txId = 'tx_half1';
        const targetContent = '[00:01.00]Target Safe';
        const bakContent = '[00:01.00]Backup Safe';
        const tmpContent = '[00:01.00]Temp Safe';
        final bak = '$target.$txId.bak';
        final tmp = '$target.$txId.tmp';

        await File(target).writeAsString(targetContent);
        await File(bak).writeAsString(bakContent);
        await File(tmp).writeAsString(tmpContent);

        final map = makeValidJournalMap(
          targetPath: target,
          txId: txId,
          originalContent: bakContent,
          newContent: tmpContent,
        );
        map['originalSha256'] = null;
        map['originalSizeBytes'] = 100;
        final raw = jsonEncode(map);

        final parsed = AtomicTransactionJournal.parseStrict(raw);
        expect(parsed.isValid, isFalse);
        expect(parsed.errorCode, 'inconsistentOriginalMetadata');

        final journalPath = MultiformatLyricFileIo.journalPathFor(target);
        await File(journalPath).writeAsString(raw, flush: true);

        final io = MultiformatLyricFileIo(pathLock: PathKeyedAsyncLock());
        final result = await io.recoverFile(target);
        expect(result.recoveryPerformed, isFalse);
        expect(result.manualInterventionRequired, isTrue);
        expect(await File(target).readAsString(), targetContent);
        expect(await File(bak).readAsString(), bakContent);
        expect(await File(tmp).readAsString(), tmpContent);
        expect(await File(journalPath).readAsString(), raw);
      },
    );

    test(
      'rejects valid originalSha256 with originalSizeBytes=null and preserves all files',
      () async {
        final target = join(tempDir, 'half_missing_size.lrc');
        const txId = 'tx_half2';
        const bakContent = '[00:01.00]Backup Safe 2';
        const tmpContent = '[00:01.00]Temp Safe 2';
        final bak = '$target.$txId.bak';
        final tmp = '$target.$txId.tmp';

        await File(bak).writeAsString(bakContent);
        await File(tmp).writeAsString(tmpContent);

        final map = makeValidJournalMap(
          targetPath: target,
          txId: txId,
          originalContent: bakContent,
          newContent: tmpContent,
        );
        map['originalSizeBytes'] = null;
        final raw = jsonEncode(map);

        final parsed = AtomicTransactionJournal.parseStrict(raw);
        expect(parsed.isValid, isFalse);
        expect(parsed.errorCode, 'inconsistentOriginalMetadata');

        final journalPath = MultiformatLyricFileIo.journalPathFor(target);
        await File(journalPath).writeAsString(raw, flush: true);

        final io = MultiformatLyricFileIo(pathLock: PathKeyedAsyncLock());
        final result = await io.recoverFile(target);
        expect(result.recoveryPerformed, isFalse);
        expect(result.manualInterventionRequired, isTrue);
        expect(await File(target).exists(), isFalse);
        expect(await File(bak).readAsString(), bakContent);
        expect(await File(tmp).readAsString(), tmpContent);
        expect(await File(journalPath).readAsString(), raw);
      },
    );

    test(
      'rejects negative originalSizeBytes (-1) and inconsistent newSha256/newSizeBytes while preserving all files',
      () async {
        final target = join(tempDir, 'neg_size.lrc');
        const txId = 'tx_neg';
        const bakContent = '[00:01.00]Backup Neg';
        const tmpContent = '[00:01.00]Temp Neg';
        final bak = '$target.$txId.bak';
        final tmp = '$target.$txId.tmp';

        await File(bak).writeAsString(bakContent);
        await File(tmp).writeAsString(tmpContent);

        final negMap = makeValidJournalMap(
          targetPath: target,
          txId: txId,
          originalContent: bakContent,
          newContent: tmpContent,
        );
        negMap['originalSizeBytes'] = -1;
        final negRaw = jsonEncode(negMap);

        final negParsed = AtomicTransactionJournal.parseStrict(negRaw);
        expect(negParsed.isValid, isFalse);
        expect(negParsed.errorCode, 'invalidSize');

        final journalPath = MultiformatLyricFileIo.journalPathFor(target);
        await File(journalPath).writeAsString(negRaw, flush: true);

        final io = MultiformatLyricFileIo(pathLock: PathKeyedAsyncLock());
        final negResult = await io.recoverFile(target);
        expect(negResult.recoveryPerformed, isFalse);
        expect(negResult.manualInterventionRequired, isTrue);
        expect(await File(bak).readAsString(), bakContent);
        expect(await File(tmp).readAsString(), tmpContent);
        expect(await File(journalPath).readAsString(), negRaw);

        // Inconsistent newSizeBytes=0 with non-empty newSha256 must also fail.
        final badNewMap = makeValidJournalMap(
          targetPath: target,
          txId: txId,
          originalContent: bakContent,
          newContent: tmpContent,
          newSizeBytes: 0,
        );
        final badNewParsed = AtomicTransactionJournal.parseStrict(
          jsonEncode(badNewMap),
        );
        expect(badNewParsed.isValid, isFalse);
        expect(badNewParsed.errorCode, 'inconsistentNewMetadata');
      },
    );
  });

  group('Fail-closed symlink & path safety probe (P1)', () {
    test(
      'defaultPathSafetyProbe distinguishes regular file, directory, notFound, and unverifiable paths on real filesystem',
      () async {
        final existingFile = join(tempDir, 'regular.lrc');
        await File(existingFile).writeAsString('[00:01.00]Regular');
        final missingFile = join(tempDir, 'does_not_exist.tmp');

        expect(
          AtomicTransactionJournal.defaultPathSafetyProbe(existingFile),
          AtomicPathSafetyProbe.safeEntity,
        );
        expect(
          AtomicTransactionJournal.defaultPathSafetyProbe(tempDir.path),
          AtomicPathSafetyProbe.safeEntity,
        );
        expect(
          AtomicTransactionJournal.defaultPathSafetyProbe(missingFile),
          AtomicPathSafetyProbe.notFound,
        );
        // Embedded NUL causes FileSystemEntity.typeSync to throw -> fail-closed.
        expect(
          AtomicTransactionJournal.defaultPathSafetyProbe(
            '${tempDir.path}${Platform.pathSeparator}bad\u0000name.lrc',
          ),
          AtomicPathSafetyProbe.unverifiable,
        );
      },
    );

    test(
      'normal recovery succeeds when tempPath is legitimately notFound on real filesystem',
      () async {
        final target = join(tempDir, 'notfound_tmp_ok.lrc');
        const txId = 'tx_nf_ok';
        const original = '[00:01.00]Restorable Original';
        const updated = '[00:01.00]Updated Content';
        final bak = '$target.$txId.bak';
        // Intentionally do NOT create tempPath (notFound must not false-fail).

        await File(bak).writeAsString(original);
        await File(MultiformatLyricFileIo.journalPathFor(target)).writeAsString(
          jsonEncode(
            makeValidJournalMap(
              targetPath: target,
              txId: txId,
              originalContent: original,
              newContent: updated,
            ),
          ),
          flush: true,
        );

        final io = MultiformatLyricFileIo(pathLock: PathKeyedAsyncLock());
        final result = await io.recoverFile(target);
        expect(result.autoRecovered, isTrue);
        expect(result.manualInterventionRequired, isFalse);
        expect(await File(target).readAsString(), original);
        expect(await File(bak).exists(), isFalse);
      },
    );

    test(
      'fails closed when pathSafetyProbe returns unverifiable or throws for backupPath, tempPath, or parent directory without modifying any file',
      () async {
        final target = join(tempDir, 'fail_closed_probe.lrc');
        const txId = 'tx_fc';
        const original = '[00:01.00]Protected Original';
        const updated = '[00:01.00]Protected Temp';
        final bak = '$target.$txId.bak';
        final tmp = '$target.$txId.tmp';

        await File(bak).writeAsString(original);
        await File(tmp).writeAsString(updated);
        final journalPath = MultiformatLyricFileIo.journalPathFor(target);
        final journalRaw = jsonEncode(
          makeValidJournalMap(
            targetPath: target,
            txId: txId,
            originalContent: original,
            newContent: updated,
          ),
        );
        await File(journalPath).writeAsString(journalRaw, flush: true);

        // Case 1: probe returns unverifiable on backupPath.
        final ioUnverifiableBak = MultiformatLyricFileIo(
          pathLock: PathKeyedAsyncLock(),
          pathSafetyProbe: (p) => p == bak
              ? AtomicPathSafetyProbe.unverifiable
              : AtomicTransactionJournal.defaultPathSafetyProbe(p),
        );
        final resBak = await ioUnverifiableBak.recoverFile(target);
        expect(resBak.recoveryPerformed, isFalse);
        expect(resBak.autoRecovered, isFalse);
        expect(resBak.manualInterventionRequired, isTrue);
        expect(
          resBak.state,
          AtomicFileTransactionState.manualInterventionRequired,
        );
        expect(await File(target).exists(), isFalse);
        expect(await File(bak).readAsString(), original);
        expect(await File(tmp).readAsString(), updated);
        expect(await File(journalPath).readAsString(), journalRaw);

        // Case 2: probe throws FileSystemException on tempPath -> fail-closed.
        final ioThrowingTemp = MultiformatLyricFileIo(
          pathLock: PathKeyedAsyncLock(),
          pathSafetyProbe: (p) {
            if (p == tmp) {
              throw FileSystemException('Injected permission denied', p);
            }
            return AtomicTransactionJournal.defaultPathSafetyProbe(p);
          },
        );
        final resTmp = await ioThrowingTemp.recoverFile(target);
        expect(resTmp.recoveryPerformed, isFalse);
        expect(resTmp.manualInterventionRequired, isTrue);
        expect(await File(target).exists(), isFalse);
        expect(await File(bak).readAsString(), original);
        expect(await File(tmp).readAsString(), updated);
        expect(await File(journalPath).readAsString(), journalRaw);

        // Case 3: probe returns unverifiable on parent directory -> fail-closed.
        final parentPath = File(target).parent.path;
        final ioUnverifiableParent = MultiformatLyricFileIo(
          pathLock: PathKeyedAsyncLock(),
          pathSafetyProbe: (p) => p == parentPath
              ? AtomicPathSafetyProbe.unverifiable
              : AtomicTransactionJournal.defaultPathSafetyProbe(p),
        );
        final resParent = await ioUnverifiableParent.recoverFile(target);
        expect(resParent.recoveryPerformed, isFalse);
        expect(resParent.manualInterventionRequired, isTrue);
        expect(await File(target).exists(), isFalse);
        expect(await File(bak).readAsString(), original);
        expect(await File(tmp).readAsString(), updated);
        expect(await File(journalPath).readAsString(), journalRaw);
      },
    );
  });

  group('Journal update lifecycle safety & backup-cleanup recovery', () {
    test(
      'interrupted journal update preserves previous valid journal without truncation',
      () async {
        final target = join(tempDir, 'journal_safe_update.lrc');
        const original = '[00:01.00]Original Before Interrupted Update';
        await File(target).writeAsString(original);

        final ops = _JournalUpdateFaultOps(
          failSecondJournalWrite: true,
          failTempToTargetRename: true,
        );
        final io = MultiformatLyricFileIo(
          fileOps: ops,
          pathLock: PathKeyedAsyncLock(),
          windowsReplacer: const UnsupportedWindowsFileReplacer(),
        );

        // Even though the backedUp journal update fails mid-write with
        // truncated JSON into .jtmp, the original prepared journal remains
        // valid and rollback succeeds cleanly!
        AtomicFileTransactionException? caught;
        try {
          await io.writeRawAtomically(path: target, content: '[00:01.00]New');
        } on AtomicFileTransactionException catch (e) {
          caught = e;
        }

        expect(caught, isNotNull);
        expect(
          caught!.state,
          AtomicFileTransactionState.replaceFailedRolledBack,
        );
        expect(await File(target).readAsString(), original);

        // No leftover .jtmp files remain on disk.
        final leftovers = tempDir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith(atomicTransactionJournalTempSuffix))
            .toList();
        expect(leftovers, isEmpty);
      },
    );

    test(
      'failed post-commit backup cleanup retains committed journal so later recoverFile cleans up idempotently',
      () async {
        final target = join(tempDir, 'bak_cleanup_retain.lrc');
        const original = '[00:01.00]Old Lyrics';
        const updated = '[00:01.00]Committed New Lyrics';
        await File(target).writeAsString(original);

        final ops = _JournalUpdateFaultOps(failBackupCleanup: true);
        final io = MultiformatLyricFileIo(
          fileOps: ops,
          pathLock: PathKeyedAsyncLock(),
          windowsReplacer: const UnsupportedWindowsFileReplacer(),
        );

        await io.writeRawAtomically(path: target, content: updated);
        expect(await File(target).readAsString(), updated);

        final journalPath = MultiformatLyricFileIo.journalPathFor(target);
        expect(await File(journalPath).exists(), isTrue);
        final parsed = AtomicTransactionJournal.parseStrict(
          await File(journalPath).readAsString(),
        );
        expect(parsed.isValid, isTrue);
        expect(parsed.journal!.phase, AtomicTransactionPhase.committed);

        // While backup is still locked, recoverFile keeps journal and stays safe.
        final firstRecover = await io.recoverFile(target);
        expect(firstRecover.targetVersion, AtomicTargetContentVersion.updated);
        expect(firstRecover.backupExists, isTrue);
        expect(firstRecover.manualInterventionRequired, isFalse);
        expect(await File(journalPath).exists(), isTrue);

        // Once lock clears, recoverFile cleans up both backup and journal.
        ops.failBackupCleanup = false;
        final secondRecover = await io.recoverFile(target);
        expect(secondRecover.autoRecovered, isTrue);
        expect(secondRecover.backupExists, isFalse);
        expect(await File(journalPath).exists(), isFalse);
        expect(await File(target).readAsString(), updated);

        // Third run is a clean idempotent no-op.
        final thirdRecover = await io.recoverFile(target);
        expect(thirdRecover.recoveryPerformed, isFalse);
        expect(await File(target).readAsString(), updated);
      },
    );
  });
}
