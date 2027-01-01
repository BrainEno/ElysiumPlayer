import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Rewrites stale iOS app-sandbox container UUIDs persisted inside local JSON
/// stores.
///
/// On iOS (both Simulator and physical devices), reinstalling or updating an
/// app rotates its sandbox container UUID under
/// `.../Containers/Data/Application/<UUID>/`. Any absolute file paths saved
/// before the reinstall then fail existence checks and appear as missing even
/// though the files are still inside the new container.
class IosSandboxPathRelocator {
  IosSandboxPathRelocator._();

  static final RegExp _containerRootPattern = RegExp(
    r'^(.*?/Containers/Data/Application/)([0-9A-Fa-f-]+)(?:/|$)',
  );

  static final RegExp _embeddedContainerPathPattern = RegExp(
    r'(/[^\s"\\]*?/Containers/Data/Application/)([0-9A-Fa-f-]+)',
  );

  static const List<String> _dataJsonFiles = <String>[
    'media_library.json',
    'media_metadata.json',
    'library_collections.json',
    'play_history.json',
    'playback_session.json',
    'projects.json',
    'media_transfer_queue.json',
  ];

  /// Migrates stale container paths inside the app's `LyricForge/Data/` JSON
  /// files on iOS. Returns the number of files updated.
  static Future<int> migrateIfNeeded({
    Directory? supportDirectoryOverride,
    bool forceRunForTest = false,
  }) async {
    if (!forceRunForTest && (kIsWeb || !Platform.isIOS)) {
      return 0;
    }

    final supportDir =
        supportDirectoryOverride ?? await getApplicationSupportDirectory();
    final containerMatch = _containerRootPattern.firstMatch(supportDir.path);
    if (containerMatch == null) {
      return 0;
    }
    final currentPrefix = containerMatch.group(1)!;
    final currentUuid = containerMatch.group(2)!;
    final dataDir = Directory(
      '${supportDir.path}${Platform.pathSeparator}LyricForge${Platform.pathSeparator}Data',
    );
    if (!await dataDir.exists()) {
      return 0;
    }

    var updatedFiles = 0;
    for (final fileName in _dataJsonFiles) {
      final file = File('${dataDir.path}${Platform.pathSeparator}$fileName');
      if (!await file.exists()) continue;
      final changed = await _relocateFile(
        file,
        currentPrefix: currentPrefix,
        currentUuid: currentUuid,
      );
      if (changed) {
        updatedFiles++;
      }
    }
    return updatedFiles;
  }

  /// Rewrites any string values in [source] whose container prefix matches
  /// [currentPrefix] with a stale UUID.
  static Object? relocateJsonValue(
    Object? source, {
    required String currentPrefix,
    required String currentUuid,
  }) {
    if (source is String) {
      return _relocateString(
        source,
        currentPrefix: currentPrefix,
        currentUuid: currentUuid,
      );
    }
    if (source is List) {
      return source
          .map(
            (item) => relocateJsonValue(
              item,
              currentPrefix: currentPrefix,
              currentUuid: currentUuid,
            ),
          )
          .toList(growable: false);
    }
    if (source is Map) {
      final result = <String, Object?>{};
      source.forEach((key, value) {
        final nextKey = key is String
            ? _relocateString(
                key,
                currentPrefix: currentPrefix,
                currentUuid: currentUuid,
              )
            : key.toString();
        result[nextKey] = relocateJsonValue(
          value,
          currentPrefix: currentPrefix,
          currentUuid: currentUuid,
        );
      });
      return result;
    }
    return source;
  }

  static String _relocateString(
    String value, {
    required String currentPrefix,
    required String currentUuid,
  }) {
    if (!value.contains('/Containers/Data/Application/')) {
      return value;
    }
    return value.replaceAllMapped(_embeddedContainerPathPattern, (match) {
      final prefix = match.group(1)!;
      final uuid = match.group(2)!;
      if (uuid == currentUuid) return match.group(0)!;
      if (prefix != currentPrefix) return match.group(0)!;
      return '$currentPrefix$currentUuid';
    });
  }

  static Future<bool> _relocateFile(
    File file, {
    required String currentPrefix,
    required String currentUuid,
  }) async {
    final originalText = await file.readAsString();
    if (!originalText.contains('/Containers/Data/Application/')) {
      return false;
    }
    final decoded = jsonDecode(originalText);
    final relocated = relocateJsonValue(
      decoded,
      currentPrefix: currentPrefix,
      currentUuid: currentUuid,
    );
    final nextText = const JsonEncoder.withIndent('  ').convert(relocated);
    final normalizedOriginal = const JsonEncoder.withIndent(
      '  ',
    ).convert(decoded);
    if (nextText == normalizedOriginal) {
      return false;
    }
    final tmp = File('${file.path}.relocate.tmp');
    await tmp.writeAsString('$nextText\n', flush: true);
    await tmp.rename(file.path);
    return true;
  }
}
