import 'dart:convert';
import 'dart:io';

import 'package:charset/charset.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/discover/data/services/file_collector_wishlist_store.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/collector_wishlist_store.dart';

void main() {
  group('FileCollectorWishlistStore reliability & concurrency', () {
    test(
      'serializes concurrent imports so zero wishlist items are lost',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('wl_concurrent_');
        addTearDown(() => tempDir.delete(recursive: true));

        final storePath = '${tempDir.path}/wishlist.json';
        final store = FileCollectorWishlistStore(
          filePathResolver: () async => storePath,
        );

        await Future.wait(
          List<Future<void>>.generate(
            12,
            (i) => store.importText('Artist $i - Release $i'),
          ),
        );

        final loaded = await store.loadItems();
        expect(loaded, hasLength(12));

        // Verify persistence survives a fresh store instance (simulated restart).
        final restartedStore = FileCollectorWishlistStore(
          filePathResolver: () async => storePath,
        );
        final afterRestart = await restartedStore.loadItems();
        expect(afterRestart, hasLength(12));

        // Duplicate import is idempotent.
        await restartedStore.importText('Artist 0 - Release 0');
        expect(await restartedStore.loadItems(), hasLength(12));

        // Remove one item and verify persistence.
        await restartedStore.removeItem(afterRestart.first.id);
        expect(await restartedStore.loadItems(), hasLength(11));

        // Clear and verify persistence.
        await restartedStore.clear();
        expect(await restartedStore.loadItems(), isEmpty);
      },
    );

    test(
      'throws diagnostic CollectorWishlistStorageException on corrupt JSON instead of silently returning empty',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('wl_corrupt_');
        addTearDown(() => tempDir.delete(recursive: true));

        final storePath = '${tempDir.path}/wishlist.json';
        final store = FileCollectorWishlistStore(
          filePathResolver: () async => storePath,
        );

        await File(storePath).writeAsString('{broken json!!!');
        await expectLater(
          store.loadItems,
          throwsA(
            isA<CollectorWishlistStorageException>().having(
              (e) => e.message,
              'message',
              contains('JSON 格式损坏'),
            ),
          ),
        );

        await File(storePath).writeAsString('{"not": "a list"}');
        await expectLater(
          store.loadItems,
          throwsA(
            isA<CollectorWishlistStorageException>().having(
              (e) => e.message,
              'message',
              contains('顶层结构无效'),
            ),
          ),
        );
      },
    );

    test(
      'recovers automatically from .bak if primary wishlist file is missing after interrupted swap',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('wl_backup_');
        addTearDown(() => tempDir.delete(recursive: true));

        final storePath = '${tempDir.path}/wishlist.json';
        final backupFile = File('$storePath.bak');
        await backupFile.writeAsString(
          jsonEncode(<Map<String, Object?>>[
            <String, Object?>{
              'id': 'wl:eno::ambient 1',
              'title': 'Ambient 1',
              'artist': 'Brian Eno',
              'album': 'Ambient 1',
              'year': '1978',
              'tags': <String>['Ambient'],
              'source': 'csv',
              'addedAt': '2026-01-01T00:00:00.000Z',
            },
          ]),
        );

        final store = FileCollectorWishlistStore(
          filePathResolver: () async => storePath,
        );
        final recovered = await store.loadItems();
        expect(recovered, hasLength(1));
        expect(recovered.first.title, 'Ambient 1');
        expect(await File(storePath).exists(), isTrue);
      },
    );

    test(
      'decodes UTF-8, UTF-8 BOM, GBK, Shift-JIS, and handles garbled bytes safely',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('wl_charset_');
        addTearDown(() => tempDir.delete(recursive: true));

        // 1. UTF-8 with BOM
        final utf8BomBytes = <int>[
          0xEF,
          0xBB,
          0xBF,
          ...utf8.encode('标题,艺人\n万能青年旅店,万能青年旅店\n'),
        ];
        expect(
          FileCollectorWishlistStore.decodeTextBytes(utf8BomBytes),
          contains('万能青年旅店'),
        );

        // 2. GBK Chinese CSV
        final gbkBytes = gbk.encode('标题,艺人,年份\n万里长城永不倒,叶振棠,1981\n');
        final gbkDecoded = FileCollectorWishlistStore.decodeTextBytes(gbkBytes);
        expect(gbkDecoded, contains('叶振棠'));

        // 3. Shift-JIS Japanese CSV (with Hiragana/Katakana)
        final sjisBytes = shiftJis.encode(
          'タイトル,アーティスト\n風の谷のナウシカ,久石譲\nニューウェーブ,非常階段\n',
        );
        final sjisDecoded = FileCollectorWishlistStore.decodeTextBytes(
          sjisBytes,
        );
        expect(sjisDecoded, contains('風の谷のナウシカ'));
        expect(sjisDecoded, contains('ニューウェーブ'));

        // 4. Garbled / invalid byte sequence does not crash.
        final garbled = <int>[0xFF, 0xFE, 0x00, 0xD8, 0x80, 0x81, 0x99];
        expect(
          () => FileCollectorWishlistStore.decodeTextBytes(garbled),
          returnsNormally,
        );

        // End-to-end importFile with GBK file
        final gbkFile = File('${tempDir.path}/cn_gbk.csv');
        await gbkFile.writeAsBytes(gbkBytes);
        final store = FileCollectorWishlistStore(
          filePathResolver: () async => '${tempDir.path}/store.json',
        );
        final imported = await store.importFile(gbkFile.path);
        expect(imported.items, hasLength(1));
        expect(imported.items.first.artist, '叶振棠');
      },
    );
  });
}
