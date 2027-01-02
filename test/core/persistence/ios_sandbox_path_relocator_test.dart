import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/core/persistence/ios_sandbox_path_relocator.dart';

void main() {
  group('IosSandboxPathRelocator', () {
    late Directory tempRoot;

    setUp(() {
      tempRoot = Directory.systemTemp.createTempSync('ios_relocator_test_');
    });

    tearDown(() {
      if (tempRoot.existsSync()) {
        tempRoot.deleteSync(recursive: true);
      }
    });

    test('rewrites stale container UUIDs in JSON values and map keys', () {
      const prefix = '/var/mobile/Containers/Data/Application/';
      const oldUuid = '11111111-2222-3333-4444-555555555555';
      const newUuid = 'AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE';

      final input = <String, Object?>{
        'entries': [
          {
            'sourcePath': '$prefix$oldUuid/Documents/Music/song.flac',
            'artworkPath': '$prefix$oldUuid/Library/Caches/cover.jpg',
          },
          {
            'sourcePath': '$prefix$newUuid/Documents/Music/current.mp3',
            'externalPath': '/Users/shared/other.mp3',
          },
        ],
        'byPath': {
          '$prefix$oldUuid/Documents/Music/song.flac': {
            'linkedProjectId': 'p1',
          },
        },
        'otherPrefix':
            '/other/root/Containers/Data/Application/$oldUuid/Documents/a.mp3',
      };

      final relocated =
          IosSandboxPathRelocator.relocateJsonValue(
                input,
                currentPrefix: prefix,
                currentUuid: newUuid,
              )!
              as Map<String, Object?>;

      final entries = relocated['entries']! as List<Object?>;
      final first = entries[0]! as Map<String, Object?>;
      final second = entries[1]! as Map<String, Object?>;
      final byPath = relocated['byPath']! as Map<String, Object?>;

      expect(first['sourcePath'], '$prefix$newUuid/Documents/Music/song.flac');
      expect(first['artworkPath'], '$prefix$newUuid/Library/Caches/cover.jpg');
      expect(
        second['sourcePath'],
        '$prefix$newUuid/Documents/Music/current.mp3',
      );
      expect(second['externalPath'], '/Users/shared/other.mp3');
      expect(
        byPath.containsKey('$prefix$newUuid/Documents/Music/song.flac'),
        isTrue,
      );
      expect(
        relocated['otherPrefix'],
        '/other/root/Containers/Data/Application/$oldUuid/Documents/a.mp3',
      );
    });

    test('migrates LyricForge/Data JSON stores and is idempotent', () async {
      const oldUuid = '11111111-2222-3333-4444-555555555555';
      const newUuid = 'AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE';
      final containerPrefix = '${tempRoot.path}/Containers/Data/Application/';
      final supportDir = Directory(
        '$containerPrefix$newUuid/Library/Application Support',
      );
      final dataDir = Directory('${supportDir.path}/LyricForge/Data')
        ..createSync(recursive: true);

      final libraryFile = File('${dataDir.path}/media_library.json')
        ..writeAsStringSync(
          jsonEncode({
            'entries': [
              {
                'sourcePath':
                    '$containerPrefix$oldUuid/Documents/Imported/track.m4a',
              },
            ],
          }),
        );
      final historyFile = File('${dataDir.path}/play_history.json')
        ..writeAsStringSync(
          jsonEncode({
            'items': [
              {
                'filePath':
                    '$containerPrefix$oldUuid/Documents/Imported/track.m4a',
              },
            ],
          }),
        );
      final untouchedFile = File('${dataDir.path}/projects.json')
        ..writeAsStringSync(jsonEncode({'projects': []}));

      final updatedCount = await IosSandboxPathRelocator.migrateIfNeeded(
        supportDirectoryOverride: supportDir,
        forceRunForTest: true,
      );
      expect(updatedCount, 2);

      final updatedLibrary =
          jsonDecode(libraryFile.readAsStringSync()) as Map<String, Object?>;
      final libEntry =
          (updatedLibrary['entries']! as List<Object?>).single!
              as Map<String, Object?>;
      expect(
        libEntry['sourcePath'],
        '$containerPrefix$newUuid/Documents/Imported/track.m4a',
      );

      final updatedHistory =
          jsonDecode(historyFile.readAsStringSync()) as Map<String, Object?>;
      final histItem =
          (updatedHistory['items']! as List<Object?>).single!
              as Map<String, Object?>;
      expect(
        histItem['filePath'],
        '$containerPrefix$newUuid/Documents/Imported/track.m4a',
      );
      expect(untouchedFile.readAsStringSync(), '{"projects":[]}');

      final secondPass = await IosSandboxPathRelocator.migrateIfNeeded(
        supportDirectoryOverride: supportDir,
        forceRunForTest: true,
      );
      expect(secondPass, 0);
    });

    test(
      'returns 0 when support path is not an iOS sandbox container',
      () async {
        final updated = await IosSandboxPathRelocator.migrateIfNeeded(
          supportDirectoryOverride: tempRoot,
          forceRunForTest: true,
        );
        expect(updated, 0);
      },
    );
  });
}
