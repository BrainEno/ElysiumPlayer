import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/discover/data/services/default_album_archive_import_service.dart';
import 'package:lyric_forge_ktv/features/discover/data/services/pure_dart_zip_reader.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/embedded_audio_metadata.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/local_media_library_entry.dart';
import 'package:lyric_forge_ktv/features/player/domain/repositories/local_media_library_repository.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/embedded_audio_metadata_reader.dart';

void main() {
  group('PureDartZipReader', () {
    test('decodes Store and Deflate entries and verifies CRC-32', () {
      final rawText = utf8.encode('FLAC-MOCK-PAYLOAD-' * 32);
      final zipBytes = _buildZip(<_ZipSpec>[
        _ZipSpec(name: '01_stored.flac', bytes: rawText, deflate: false),
        _ZipSpec(name: '02_deflated.mp3', bytes: rawText, deflate: true),
      ]);

      final entries = PureDartZipReader.decodeBytes(zipBytes);
      expect(entries, hasLength(2));
      expect(entries[0].name, '01_stored.flac');
      expect(entries[0].bytes, rawText);
      expect(entries[1].name, '02_deflated.mp3');
      expect(entries[1].bytes, rawText);
    });

    test('rejects unsafe Zip-Slip relative and absolute paths', () {
      expect(
        PureDartZipReader.isSafeRelativeEntryPath('../escape.flac'),
        isFalse,
      );
      expect(
        PureDartZipReader.isSafeRelativeEntryPath('dir/../../escape.mp3'),
        isFalse,
      );
      expect(PureDartZipReader.isSafeRelativeEntryPath('/etc/passwd'), isFalse);
      expect(
        PureDartZipReader.isSafeRelativeEntryPath(r'C:\evil.mp3'),
        isFalse,
      );
      expect(
        PureDartZipReader.isSafeRelativeEntryPath('Album/01 Track.flac'),
        isTrue,
      );
    });
  });

  group('DefaultAlbumArchiveImportService', () {
    test(
      'unpacks Bandcamp-style zip, detects cover art, blocks zip-slip, skips __MACOSX, and registers tracks',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('album_zip_');
        addTearDown(() => tempDir.delete(recursive: true));

        final flacBytes = utf8.encode('fLaC${'A' * 64}');
        final mp3Bytes = utf8.encode('ID3${'B' * 64}');
        final coverBytes = <int>[0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4];

        final zipBytes = _buildZip(<_ZipSpec>[
          _ZipSpec(
            name: 'Hijokaidan - Zouroku No Kibyo - 01 Noise Tape.flac',
            bytes: flacBytes,
            deflate: true,
          ),
          _ZipSpec(
            name: '02 - Feedback Study.mp3',
            bytes: mp3Bytes,
            deflate: false,
          ),
          _ZipSpec(name: 'cover.jpg', bytes: coverBytes, deflate: false),
          _ZipSpec(
            name: '__MACOSX/._01 Noise Tape.flac',
            bytes: flacBytes,
            deflate: false,
          ),
          _ZipSpec(
            name: '../escaped_evil.flac',
            bytes: flacBytes,
            deflate: false,
          ),
        ]);

        final zipFile = File(
          '${tempDir.path}/Hijokaidan - Zouroku No Kibyo.zip',
        );
        await zipFile.writeAsBytes(zipBytes);

        final library = _RecordingLibraryRepository();
        final service = DefaultAlbumArchiveImportService(
          extractRootResolver: () async => '${tempDir.path}/imported',
          localLibrary: library,
          metadataReader: _FakeEmbeddedMetadataReader(),
        );

        final report = await service.importZipArchive(zipFile.path);

        expect(report.tracks, hasLength(2));
        expect(report.coverImagePath, isNotNull);
        expect(await File(report.coverImagePath!).exists(), isTrue);
        expect(report.rejectedUnsafePathCount, 1);
        expect(library.addedPaths, hasLength(2));

        // First track uses embedded metadata override when present.
        expect(report.tracks.first.title, 'Noise Tape (Tagged)');
        expect(report.tracks.first.artist, 'Hijokaidan');
        expect(report.tracks.first.hasEmbeddedMetadata, isTrue);

        // Second track falls back to filename + zip archive artist/album.
        expect(report.tracks.last.title, 'Feedback Study');
        expect(report.tracks.last.trackNumber, 2);
        expect(report.tracks.last.artist, 'Hijokaidan');
        expect(report.tracks.last.album, 'Zouroku No Kibyo');
      },
    );
  });
}

class _ZipSpec {
  final String name;
  final List<int> bytes;
  final bool deflate;

  const _ZipSpec({
    required this.name,
    required this.bytes,
    required this.deflate,
  });
}

Uint8List _buildZip(List<_ZipSpec> specs) {
  final out = BytesBuilder();
  final centralDir = BytesBuilder();
  final encoder = ZLibEncoder(raw: true);

  for (final spec in specs) {
    final nameBytes = utf8.encode(spec.name);
    final crc = PureDartZipReader.computeCrc32(spec.bytes);
    final payload = spec.deflate ? encoder.convert(spec.bytes) : spec.bytes;
    final method = spec.deflate ? 8 : 0;
    final localOffset = out.length;

    // Local file header (30 bytes + name + payload).
    final lfh = ByteData(30)
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 0x0800, Endian.little) // UTF-8
      ..setUint16(8, method, Endian.little)
      ..setUint32(14, crc, Endian.little)
      ..setUint32(18, payload.length, Endian.little)
      ..setUint32(22, spec.bytes.length, Endian.little)
      ..setUint16(26, nameBytes.length, Endian.little)
      ..setUint16(28, 0, Endian.little);
    out.add(lfh.buffer.asUint8List());
    out.add(nameBytes);
    out.add(payload);

    // Central directory header (46 bytes + name).
    final cdh = ByteData(46)
      ..setUint32(0, 0x02014b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 20, Endian.little)
      ..setUint16(8, 0x0800, Endian.little) // UTF-8
      ..setUint16(10, method, Endian.little)
      ..setUint32(16, crc, Endian.little)
      ..setUint32(20, payload.length, Endian.little)
      ..setUint32(24, spec.bytes.length, Endian.little)
      ..setUint16(28, nameBytes.length, Endian.little)
      ..setUint32(42, localOffset, Endian.little);
    centralDir.add(cdh.buffer.asUint8List());
    centralDir.add(nameBytes);
  }

  final cdOffset = out.length;
  final cdBytes = centralDir.toBytes();
  out.add(cdBytes);

  // End of Central Directory (22 bytes).
  final eocd = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint16(8, specs.length, Endian.little)
    ..setUint16(10, specs.length, Endian.little)
    ..setUint32(12, cdBytes.length, Endian.little)
    ..setUint32(16, cdOffset, Endian.little);
  out.add(eocd.buffer.asUint8List());

  return out.toBytes();
}

class _FakeEmbeddedMetadataReader implements EmbeddedAudioMetadataReader {
  @override
  Future<EmbeddedAudioMetadata> read(String sourcePath) async {
    final now = DateTime.utc(2025, 1, 1);
    if (sourcePath.endsWith('.flac')) {
      return EmbeddedAudioMetadata(
        sourcePath: sourcePath,
        sourceSizeBytes: 68,
        sourceModifiedAt: now,
        scannedAt: now,
        title: 'Noise Tape (Tagged)',
        artist: 'Hijokaidan',
        album: 'Zouroku No Kibyo',
      );
    }
    return EmbeddedAudioMetadata(
      sourcePath: sourcePath,
      sourceSizeBytes: 67,
      sourceModifiedAt: now,
      scannedAt: now,
    );
  }
}

class _RecordingLibraryRepository implements LocalMediaLibraryRepository {
  final List<String> addedPaths = <String>[];

  @override
  Future<List<LocalMediaLibraryEntry>> addPaths(Iterable<String> paths) async {
    addedPaths.addAll(paths);
    return const <LocalMediaLibraryEntry>[];
  }

  @override
  Future<void> addRoot(String rootPath) async {}

  @override
  Future<List<LocalMediaLibraryEntry>> getAll() async =>
      const <LocalMediaLibraryEntry>[];

  @override
  Future<LocalMediaLibraryEntry?> getByPath(String sourcePath) async => null;

  @override
  Future<List<String>> getRoots() async => const <String>[];

  @override
  Future<List<LocalMediaLibraryEntry>> refreshAvailability() async =>
      const <LocalMediaLibraryEntry>[];

  @override
  Future<List<LocalMediaLibraryEntry>> refreshFromRoots(
    Iterable<String> supportedExtensions,
  ) async => const <LocalMediaLibraryEntry>[];

  @override
  Future<List<LocalMediaLibraryEntry>> refreshMetadata({
    bool force = false,
  }) async => const <LocalMediaLibraryEntry>[];

  @override
  Future<void> remove(String sourcePath) async {}

  @override
  Future<void> removeMissing() async {}
}
