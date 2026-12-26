import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/discover/data/services/default_user_resource_import_service.dart';
import 'package:lyric_forge_ktv/features/discover/domain/models/open_audio_models.dart';
import 'package:lyric_forge_ktv/features/discover/domain/torrent/bencode_codec.dart';
import 'package:lyric_forge_ktv/features/discover/domain/torrent/magnet_uri_parser.dart';
import 'package:lyric_forge_ktv/features/discover/domain/torrent/torrent_file_parser.dart';
import 'package:lyric_forge_ktv/features/transfer/domain/services/bittorrent_engine_adapter.dart';

void main() {
  group('MagnetUriParser', () {
    test('parses 40-char hex BTIH with dn, repeated trackers, xl, and ws', () {
      final magnet = MagnetUriParser.parse(
        'magnet:?xt=urn:btih:ABCDEF0123456789ABCDEF0123456789ABCDEF01'
        '&dn=Free+Jazz+Bootleg'
        '&tr=udp%3A%2F%2Ftracker.one%3A6969'
        '&tr=https%3A%2F%2Ftracker.two%2Fannounce'
        '&xl=52428800'
        '&ws=https%3A%2F%2Fcdn.example.org%2Fbootleg.flac',
      );
      expect(magnet.infoHash, 'abcdef0123456789abcdef0123456789abcdef01');
      expect(magnet.displayName, 'Free Jazz Bootleg');
      expect(magnet.trackers, hasLength(2));
      expect(magnet.exactLength, 52428800);
      expect(
        magnet.webSeeds.single.toString(),
        'https://cdn.example.org/bootleg.flac',
      );
    });

    test('normalizes 32-char Base32 BTIH to lowercase 40-char hex', () {
      // 32 'A' chars in RFC 4648 Base32 decode to 20 zero bytes.
      final magnet = MagnetUriParser.parse(
        'magnet:?xt=urn:btih:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
      );
      expect(magnet.infoHash, '0000000000000000000000000000000000000000');
    });

    test('rejects invalid magnet URI without valid BTIH', () {
      expect(
        () => MagnetUriParser.parse('magnet:?dn=NoHash'),
        throwsFormatException,
      );
    });
  });

  group('BencodeCodec & TorrentFileParser', () {
    test(
      'parses multi-file .torrent, calculates exact SHA-1 infoHash, and filters audioFiles',
      () {
        final infoDict = <String, Object>{
          'name': 'Underground_Tape_1983',
          'piece length': 16384,
          'pieces': Uint8List(40), // 2 pieces
          'files': <Object>[
            <String, Object>{
              'length': 123456,
              'path': <Object>['01_noise.mp3'],
            },
            <String, Object>{
              'length': 456789,
              'path': <Object>['bonus', '02_improv.flac'],
            },
            <String, Object>{
              'length': 2048,
              'path': <Object>['liner_notes.txt'],
            },
          ],
        };
        final expectedHash = sha1
            .convert(BencodeCodec.encode(infoDict))
            .toString();
        final torrentBytes = BencodeCodec.encode(<String, Object>{
          'announce': 'udp://tracker.open.example:6969/announce',
          'announce-list': <Object>[
            <Object>['https://tracker2.example/announce'],
          ],
          'url-list': <Object>['https://mirror.example.org/tapes/'],
          'comment': 'Archival cassette transfer',
          'info': infoDict,
        });

        final meta = TorrentFileParser.parseBytes(torrentBytes);
        expect(meta.infoHash, expectedHash);
        expect(meta.name, 'Underground_Tape_1983');
        expect(meta.isMultiFile, isTrue);
        expect(meta.files, hasLength(3));
        expect(meta.audioFiles, hasLength(2));
        expect(meta.audioFiles.map((f) => f.fileName).toList(), [
          '01_noise.mp3',
          '02_improv.flac',
        ]);
        expect(meta.totalBytes, 123456 + 456789 + 2048);
        expect(meta.pieceCount, 2);
        expect(meta.trackers, hasLength(2));
        expect(meta.webSeeds, hasLength(1));
        expect(meta.magnetUri, startsWith('magnet:?xt=urn:btih:$expectedHash'));
      },
    );
  });

  group('DefaultUserResourceImportService', () {
    final importer = DefaultUserResourceImportService();

    test(
      'imports multi-line manifest with direct audio URL, Dropbox, Google Drive, Magnet, and unresolved link',
      () async {
        final result = await importer.importFromText('''
# Comment line
https://archive.org/download/demo/track01.mp3
https://www.dropbox.com/s/abc123/session.flac?dl=0
https://drive.google.com/file/d/FILE_ID_999/view?usp=sharing
magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=Tape+Set
https://obscure-blog.example.org/album-page
''');

        expect(result.items, hasLength(5));
        expect(result.items[0].isDownloadableHttp, isTrue);
        expect(result.items[0].kind, MusicResourceKind.audioFile);

        expect(result.items[1].kind, MusicResourceKind.networkShare);
        expect(result.items[1].downloadUri?.queryParameters['dl'], '1');

        expect(result.items[2].kind, MusicResourceKind.networkShare);
        expect(
          result.items[2].downloadUri.toString(),
          'https://drive.google.com/uc?export=download&id=FILE_ID_999',
        );

        expect(result.items[3].kind, MusicResourceKind.magnet);
        expect(
          result.items[3].magnetMetadata?.infoHash,
          '0123456789abcdef0123456789abcdef01234567',
        );

        expect(result.items[4].needsManualAttachment, isTrue);
        expect(
          result.items[4].originalUri.toString(),
          'https://obscure-blog.example.org/album-page',
        );
      },
    );

    test(
      'parses M3U8 playlist with EXTINF metadata and local/HTTP entries',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('m3u_import_');
        addTearDown(() => tempDir.delete(recursive: true));
        final localTrack = File('${tempDir.path}/local_cut.wav');
        await localTrack.writeAsBytes(const <int>[1, 2, 3, 4]);

        final result = await importer.importM3uContent('''
#EXTM3U
#EXTINF:245,Noise Improv Live
https://cdn.example.org/noise_improv.mp3
#EXTINF:120,Local Cut
local_cut.wav
''', baseDirectory: tempDir.path);

        expect(result.items, hasLength(2));
        expect(result.items[0].title, 'Noise Improv Live');
        expect(result.items[0].duration, const Duration(seconds: 245));
        expect(result.items[0].isDownloadableHttp, isTrue);

        expect(result.items[1].title, 'Local Cut');
        expect(result.items[1].localPath, localTrack.path);
        expect(result.items[1].needsManualAttachment, isFalse);
      },
    );

    test(
      'imports local directory recursively filtering only supported audio files',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('dir_import_');
        addTearDown(() => tempDir.delete(recursive: true));
        final sub = Directory('${tempDir.path}/disc1')..createSync();
        await File('${sub.path}/a.flac').writeAsBytes(const <int>[1, 2, 3]);
        await File('${sub.path}/b.txt').writeAsString('ignore');

        final result = await importer.importLocalDirectory(tempDir.path);
        expect(result.items, hasLength(1));
        expect(result.items.single.format, 'flac');
      },
    );
  });

  test(
    'UnavailableBitTorrentEngineAdapter reports honest capability and throws UnsupportedError',
    () {
      const adapter = UnavailableBitTorrentEngineAdapter();
      final cap = adapter.checkCapability();
      expect(cap.supportsMetadataParsing, isTrue);
      expect(cap.supportsFileSelection, isTrue);
      expect(cap.supportsSwarmDownload, isFalse);
      expect(cap.supportsDht, isFalse);
      expect(
        () => adapter.startTorrentDownload(
          infoHash: '0123456789abcdef0123456789abcdef01234567',
          destinationDir: '/tmp',
        ),
        throwsUnsupportedError,
      );
    },
  );
}
