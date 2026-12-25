import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import '../../../project/domain/models/lyric_document.dart';
import '../../domain/formats/lyric_format_codec.dart';
import '../../domain/services/lyric_file_export_service.dart';
import '../../domain/services/multiformat_lyric_export_service.dart';
import 'local_lyric_file_export_service.dart';
import 'multiformat_export_recovery_registry.dart';
import 'multiformat_lyric_file_io.dart';

/// Prompts the user for a target save path (injectable for tests).
typedef SaveFilePathPicker =
    Future<String?> Function({
      required String dialogTitle,
      required String fileName,
      required String? initialDirectory,
      required List<String> allowedExtensions,
      Uint8List? bytes,
    });

/// Diagnostic callback for recording non-fatal recovery issues without
/// swallowing failures silently.
typedef MultiformatRecoveryDiagnosticHandler =
    void Function(String message, {Object? error, StackTrace? stackTrace});

/// Lists direct child entries of [directoryPath] without following symlinks
/// (injectable for fault-injection tests such as permission errors).
typedef DirectoryEntriesLister =
    Future<List<FileSystemEntity>> Function(String directoryPath);

/// Desktop & mobile implementation of [MultiformatLyricExportService] backed
/// by [MultiformatLyricFileIo] (per-path keyed lock, SHA-256 verification,
/// transaction journal, and Win32 `ReplaceFileW` on Windows).
///
/// Startup recovery covers:
/// 1. The configured [initialDirectory] (and bounded immediate subdirectories
///    up to [maxSubdirectoryDepth], never following symbolic links), and
/// 2. Every custom desktop export directory persisted in [recoveryRegistry]
///    prior to executing an atomic write.
///
/// Untrusted, relative, root, traversal, or symlinked paths are rejected
/// fail-closed before any directory enumeration or file recovery runs.
class LocalMultiformatLyricExportService
    implements MultiformatLyricExportService {
  static const int defaultMaxSubdirectoryDepth = 2;

  final MultiformatLyricFileIo fileIo;
  final Future<String?> Function()? initialDirectory;
  final SaveFilePathPicker? pickSavePath;
  final MultiformatExportRecoveryRegistry? recoveryRegistry;
  final int maxSubdirectoryDepth;
  final AtomicPathSafetyProbeFn? pathSafetyProbe;
  final MultiformatRecoveryDiagnosticHandler? onDiagnostic;
  final DirectoryEntriesLister? listDirectoryEntries;

  Future<MultiformatRecoveryReport>? _inFlightRecovery;
  MultiformatRecoveryReport? _lastRecoveryReport;

  LocalMultiformatLyricExportService({
    this.fileIo = const MultiformatLyricFileIo(),
    this.initialDirectory,
    this.pickSavePath,
    this.recoveryRegistry,
    this.maxSubdirectoryDepth = defaultMaxSubdirectoryDepth,
    this.pathSafetyProbe,
    this.onDiagnostic,
    this.listDirectoryEntries,
  });

  /// Most recent recovery report produced by [recoverPendingTransactions] or
  /// [recoverPendingTransactionsWithReport], if any.
  MultiformatRecoveryReport? get lastRecoveryReport => _lastRecoveryReport;

  Future<String?> _resolveInitialDirectory() async {
    final resolve = initialDirectory;
    if (resolve == null) return null;
    try {
      final path = await resolve();
      if (path == null || path.trim().isEmpty) return null;
      return path;
    } on Exception catch (error, stackTrace) {
      onDiagnostic?.call(
        'Failed to resolve initial export directory.',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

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
    try {
      final folder = await _resolveInitialDirectory();
      final pickerInitialDir =
          (folder != null && await Directory(folder).exists()) ? folder : null;
      final extension = format.defaultExtension.replaceFirst(
        RegExp(r'^\.'),
        '',
      );
      final fileName = LocalLyricFileExportService.normalizedFileName(
        suggestedFileName,
        extension,
      );
      final baseMeta = LyricFormatMetadata.fromDocument(document);
      final options = LyricSerializeOptions(
        includeWordTimings: includeWordTimings && format.supportsWordTiming,
        applyGlobalOffset: applyGlobalOffset,
        metadata: LyricFormatMetadata(
          title: title ?? baseMeta.title,
          artist: artist ?? baseMeta.artist,
          album: album ?? baseMeta.album,
          author: baseMeta.author,
          language: baseMeta.language,
          offset: baseMeta.offset,
          extraTags: baseMeta.extraTags,
        ),
      );

      final isDesktop =
          Platform.isWindows || Platform.isMacOS || Platform.isLinux;
      final picker = pickSavePath ?? _defaultPickSavePath;

      // On desktop, omit `bytes` from the save picker so the file is written
      // exclusively through MultiformatLyricFileIo's crash-safe atomic path.
      Uint8List? mobileBytes;
      if (!isDesktop) {
        final effectiveDoc = polishWordTimings
            ? fileIo.polisher.polish(document).document
            : document;
        final content = fileIo.registry
            .codecFor(format)
            .serialize(effectiveDoc, options: options);
        mobileBytes = Uint8List.fromList(utf8.encode(content));
      }

      final chosenPath = await picker(
        dialogTitle: '导出 ${format.displayName}',
        fileName: fileName,
        initialDirectory: pickerInitialDir,
        allowedExtensions: [extension],
        bytes: mobileBytes,
      );
      if (chosenPath == null || chosenPath.trim().isEmpty) return null;

      if (isDesktop) {
        await _registerExportDirectoryBeforeWrite(chosenPath);
        await fileIo.writeFile(
          path: chosenPath,
          document: document,
          format: format,
          options: options,
          polishKaraokeWords: polishWordTimings,
        );
      }

      return MultiformatExportResult(
        outputPath: chosenPath,
        format: format,
        lineCount: document.lines.length,
        polishedWordTimings: polishWordTimings,
      );
    } on LyricExportException {
      rethrow;
    } catch (error) {
      throw LyricExportException('导出 ${format.displayName} 失败', cause: error);
    }
  }

  Future<void> _registerExportDirectoryBeforeWrite(String targetPath) async {
    final registry = recoveryRegistry;
    if (registry == null) return;
    final parentDir = File(targetPath).parent.path;
    try {
      await registry.registerDirectory(parentDir);
    } catch (error, stackTrace) {
      onDiagnostic?.call(
        'Failed to persist export recovery directory "$parentDir" before write.',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  Future<int> recoverPendingTransactions() async {
    final report = await recoverPendingTransactionsWithReport();
    return report.recoveredCount;
  }

  @override
  Future<MultiformatRecoveryReport> recoverPendingTransactionsWithReport() {
    final existing = _inFlightRecovery;
    if (existing != null) return existing;
    final run = _runRecoveryPass();
    _inFlightRecovery = run;
    return run.whenComplete(() {
      if (identical(_inFlightRecovery, run)) {
        _inFlightRecovery = null;
      }
    });
  }

  Future<MultiformatRecoveryReport> _runRecoveryPass() async {
    final isWindows = fileIo.fileOps.isWindows;
    final candidates = <String>[];
    String? defaultDirKey;

    final defaultDir = await _resolveInitialDirectory();
    if (defaultDir != null) {
      candidates.add(defaultDir);
      defaultDirKey = fileIo.pathLock.normalizeKey(
        defaultDir,
        isWindows: isWindows,
      );
    }

    final registry = recoveryRegistry;
    final failures = <MultiformatRecoveryFailure>[];
    if (registry != null) {
      try {
        candidates.addAll(await registry.loadDirectories());
      } catch (error, stackTrace) {
        failures.add(
          MultiformatRecoveryFailure(
            path: '<recovery-registry>',
            reason: 'Failed to load recovery registry: $error',
          ),
        );
        onDiagnostic?.call(
          'Failed to load multi-format export recovery registry.',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }

    final seenKeys = <String>{};
    final scannedDirectories = <String>[];
    final skippedDirectories = <String>[];
    final manualInterventionTargets = <String>[];
    final prunableRegistryKeys = <String>{};
    var recoveredCount = 0;

    for (final rawDir in candidates) {
      final check =
          MultiformatExportRecoveryRegistry.validateTrustedDirectoryPath(
            rawDir,
            pathLock: fileIo.pathLock,
            isWindows: isWindows,
            pathSafetyProbe: pathSafetyProbe,
          );
      final normalizedFallback = fileIo.pathLock.normalizeKey(
        rawDir,
        isWindows: isWindows,
      );
      if (!check.isValid) {
        skippedDirectories.add(rawDir);
        if (normalizedFallback.isNotEmpty &&
            normalizedFallback != defaultDirKey) {
          // Prune stale/invalid entries from registry so they do not linger.
          prunableRegistryKeys.add(normalizedFallback);
        }
        onDiagnostic?.call(
          'Skipped candidate recovery directory "$rawDir": ${check.reason}',
        );
        continue;
      }

      final rootKey = check.normalizedKey!;
      if (!seenKeys.add(rootKey)) continue;

      final rootOutcome = await _scanDirectoryTree(
        rootDir: rawDir,
        isWindows: isWindows,
        seenKeys: seenKeys,
        scannedDirectories: scannedDirectories,
        skippedDirectories: skippedDirectories,
        manualInterventionTargets: manualInterventionTargets,
        failures: failures,
      );
      recoveredCount += rootOutcome.recoveredCount;

      if (rootKey != defaultDirKey &&
          !rootOutcome.hasFailure &&
          !rootOutcome.hasManualIntervention &&
          !rootOutcome.hasRemainingJournal) {
        prunableRegistryKeys.add(rootKey);
      }
    }

    if (registry != null && prunableRegistryKeys.isNotEmpty) {
      try {
        await registry.pruneByNormalizedKeys(prunableRegistryKeys);
      } catch (error, stackTrace) {
        onDiagnostic?.call(
          'Failed to prune clean entries from export recovery registry.',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }

    final report = MultiformatRecoveryReport(
      recoveredCount: recoveredCount,
      scannedDirectories: List.unmodifiable(scannedDirectories),
      skippedDirectories: List.unmodifiable(skippedDirectories),
      manualInterventionTargets: List.unmodifiable(manualInterventionTargets),
      failures: List.unmodifiable(failures),
    );
    _lastRecoveryReport = report;
    return report;
  }

  Future<
    ({
      int recoveredCount,
      bool hasFailure,
      bool hasManualIntervention,
      bool hasRemainingJournal,
    })
  >
  _scanDirectoryTree({
    required String rootDir,
    required bool isWindows,
    required Set<String> seenKeys,
    required List<String> scannedDirectories,
    required List<String> skippedDirectories,
    required List<String> manualInterventionTargets,
    required List<MultiformatRecoveryFailure> failures,
  }) async {
    var recoveredCount = 0;
    var hasFailure = false;
    var hasManualIntervention = false;
    var hasRemainingJournal = false;

    final queue = <({String path, int depth})>[(path: rootDir, depth: 0)];
    final lister = listDirectoryEntries ?? _defaultListDirectoryEntries;

    while (queue.isNotEmpty) {
      final current = queue.removeAt(0);
      final List<FileSystemEntity> entries;
      try {
        entries = await lister(current.path);
      } catch (error, stackTrace) {
        hasFailure = true;
        failures.add(
          MultiformatRecoveryFailure(
            path: current.path,
            reason: 'Unable to list directory: $error',
          ),
        );
        onDiagnostic?.call(
          'Failed to list recovery directory "${current.path}".',
          error: error,
          stackTrace: stackTrace,
        );
        continue;
      }

      scannedDirectories.add(current.path);

      for (final entity in entries) {
        if (entity is Link) {
          skippedDirectories.add(entity.path);
          continue;
        }
        if (entity is Directory) {
          if (current.depth >= maxSubdirectoryDepth) continue;
          final baseName = _basename(entity.path);
          if (baseName.startsWith('.')) continue;
          final subCheck =
              MultiformatExportRecoveryRegistry.validateTrustedDirectoryPath(
                entity.path,
                pathLock: fileIo.pathLock,
                isWindows: isWindows,
                pathSafetyProbe: pathSafetyProbe,
              );
          if (!subCheck.isValid) {
            skippedDirectories.add(entity.path);
            continue;
          }
          if (seenKeys.add(subCheck.normalizedKey!)) {
            queue.add((path: entity.path, depth: current.depth + 1));
          }
          continue;
        }

        if (entity is File &&
            entity.path.endsWith(atomicTransactionJournalSuffix)) {
          final targetPath = entity.path.substring(
            0,
            entity.path.length - atomicTransactionJournalSuffix.length,
          );
          try {
            final result = await fileIo.recoverFile(targetPath);
            if (result.recoveryPerformed) {
              recoveredCount++;
            }
            if (result.manualInterventionRequired) {
              hasManualIntervention = true;
              manualInterventionTargets.add(targetPath);
              onDiagnostic?.call(
                'Manual intervention required for "$targetPath": ${result.summary}',
              );
            }
            if (await File(entity.path).exists()) {
              hasRemainingJournal = true;
            }
          } catch (error, stackTrace) {
            hasFailure = true;
            failures.add(
              MultiformatRecoveryFailure(
                path: targetPath,
                reason: 'Recovery failed: $error',
              ),
            );
            onDiagnostic?.call(
              'Failed to recover pending transaction for "$targetPath".',
              error: error,
              stackTrace: stackTrace,
            );
          }
        }
      }
    }

    return (
      recoveredCount: recoveredCount,
      hasFailure: hasFailure,
      hasManualIntervention: hasManualIntervention,
      hasRemainingJournal: hasRemainingJournal,
    );
  }

  static Future<List<FileSystemEntity>> _defaultListDirectoryEntries(
    String directoryPath,
  ) {
    return Directory(directoryPath).list(followLinks: false).toList();
  }

  static String _basename(String path) {
    final norm = path.replaceAll('\\', '/');
    final idx = norm.lastIndexOf('/');
    return idx >= 0 ? norm.substring(idx + 1) : norm;
  }

  static Future<String?> _defaultPickSavePath({
    required String dialogTitle,
    required String fileName,
    required String? initialDirectory,
    required List<String> allowedExtensions,
    Uint8List? bytes,
  }) {
    return FilePicker.platform.saveFile(
      dialogTitle: dialogTitle,
      fileName: fileName,
      initialDirectory: initialDirectory,
      type: FileType.custom,
      allowedExtensions: allowedExtensions,
      bytes: bytes,
    );
  }
}
