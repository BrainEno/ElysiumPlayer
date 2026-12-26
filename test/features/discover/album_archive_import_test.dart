import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/discover/data/services/default_album_archive_import_service.dart';
import 'package:lyric_forge_ktv/features/discover/data/services/pure_dart_zip_reader.dart';
import 'package:lyric_forge_ktv/features/discover/domain/services/album_archive_import_service.dart';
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

    test(
      'rejects unsafe Zip-Slip, UNC, Windows reserved, control chars, and excessive depth/length paths',
      () {
        expect(
          PureDartZipReader.isSafeRelativeEntryPath('../escape.flac'),
          isFalse,
        );
        expect(
          PureDartZipReader.isSafeRelativeEntryPath('dir/../../escape.mp3'),
          isFalse,
        );
        expect(
          PureDartZipReader.isSafeRelativeEntryPath('/etc/passwd'),
          isFalse,
        );
        expect(
          PureDartZipReader.isSafeRelativeEntryPath(r'C:\evil.mp3'),
          isFalse,
        );
        expect(
          PureDartZipReader.isSafeRelativeEntryPath(r'\\server\share\a.flac'),
          isFalse,
        );
        expect(
          PureDartZipReader.isSafeRelativeEntryPath('//server/share/a.flac'),
          isFalse,
        );
        expect(
          PureDartZipReader.isSafeRelativeEntryPath('Album/CON.flac'),
          isFalse,
        );
        expect(
          PureDartZipReader.isSafeRelativeEntryPath('Album/nul.mp3'),
          isFalse,
        );
        expect(
          PureDartZipReader.isSafeRelativeEntryPath('Album/bad\x00name.flac'),
          isFalse,
        );
        expect(
          PureDartZipReader.isSafeRelativeEntryPath(
            'a/b/c/d/e/f/g/h/i/too_deep.flac',
            maxDirectoryDepth: 8,
          ),
          isFalse,
        );
        expect(
          PureDartZipReader.isSafeRelativeEntryPath(
            '${'a' * 260}.flac',
            maxFileNameLength: 255,
          ),
          isFalse,
        );
        expect(
          PureDartZipReader.isSafeRelativeEntryPath('Album/01 Track.flac'),
          isTrue,
        );
      },
    );

    test('rejects ZIP bomb exceeding compression ratio before extraction', () {
      // 128 KiB of zeros compresses to ~140 bytes (~900x ratio).
      final bombPayload = Uint8List(128 * 1024);
      final zipBytes = _buildZip(<_ZipSpec>[
        _ZipSpec(name: 'bomb.flac', bytes: bombPayload, deflate: true),
      ]);

      expect(
        () => PureDartZipReader.decodeBytes(
          zipBytes,
          limits: const ZipReadLimits(maxCompressionRatio: 50.0),
        ),
        throwsA(isA<ZipLimitException>()),
      );
    });

    test(
      'enforces maxArchiveBytes, maxEntryCount, maxEntryUncompressedBytes, and maxTotalUncompressedBytes',
      () {
        final payload = List<int>.generate(2048, (i) => i % 251);
        final zipBytes = _buildZip(<_ZipSpec>[
          _ZipSpec(name: '01.flac', bytes: payload, deflate: false),
          _ZipSpec(name: '02.flac', bytes: payload, deflate: false),
          _ZipSpec(name: '03.flac', bytes: payload, deflate: false),
        ]);

        expect(
          () => PureDartZipReader.decodeBytes(
            zipBytes,
            limits: const ZipReadLimits(maxArchiveBytes: 512),
          ),
          throwsA(isA<ZipLimitException>()),
        );
        expect(
          () => PureDartZipReader.decodeBytes(
            zipBytes,
            limits: const ZipReadLimits(maxEntryCount: 2),
          ),
          throwsA(isA<ZipLimitException>()),
        );
        expect(
          () => PureDartZipReader.decodeBytes(
            zipBytes,
            limits: const ZipReadLimits(maxEntryUncompressedBytes: 1024),
          ),
          throwsA(isA<ZipLimitException>()),
        );
        expect(
          () => PureDartZipReader.decodeBytes(
            zipBytes,
            limits: const ZipReadLimits(maxTotalUncompressedBytes: 4096),
          ),
          throwsA(isA<ZipLimitException>()),
        );
      },
    );

    test(
      'rejects encrypted ZIP, multi-disk ZIP, ZIP64, unsupported method, bad CRC, and LFH mismatch',
      () {
        final payload = utf8.encode('fLaC-test-audio-data-1234567890');

        // Encrypted flag (bit 0)
        final encryptedZip = _buildZip(<_ZipSpec>[
          _ZipSpec(name: '01.flac', bytes: payload, deflate: false, flags: 0x1),
        ]);
        expect(
          () => PureDartZipReader.decodeBytes(encryptedZip),
          throwsA(isA<ZipEncryptedException>()),
        );

        // Multi-disk ZIP (diskNumber = 1)
        final multiDiskZip = _buildZip(<_ZipSpec>[
          _ZipSpec(name: '01.flac', bytes: payload, deflate: false),
        ], eocdDiskNumber: 1);
        expect(
          () => PureDartZipReader.decodeBytes(multiDiskZip),
          throwsUnsupportedError,
        );

        // ZIP64 sentinel
        final zip64 = _buildZip(<_ZipSpec>[
          _ZipSpec(name: '01.flac', bytes: payload, deflate: false),
        ], forceZip64Sentinel: true);
        expect(
          () => PureDartZipReader.decodeBytes(zip64),
          throwsUnsupportedError,
        );

        // Unsupported compression method (12 = BZIP2)
        final unsupportedMethodZip = _buildZip(<_ZipSpec>[
          _ZipSpec(
            name: '01.flac',
            bytes: payload,
            deflate: false,
            overrideMethod: 12,
          ),
        ]);
        expect(
          () => PureDartZipReader.decodeBytes(unsupportedMethodZip),
          throwsUnsupportedError,
        );

        // Corrupted CRC-32
        final badCrcZip = _buildZip(<_ZipSpec>[
          _ZipSpec(
            name: '01.flac',
            bytes: payload,
            deflate: false,
            overrideCrc: 0xDEADBEEF,
          ),
        ]);
        expect(
          () => PureDartZipReader.decodeBytes(badCrcZip),
          throwsFormatException,
        );

        // Local File Header filename mismatch vs Central Directory
        final lfhMismatchZip = _buildZip(<_ZipSpec>[
          _ZipSpec(
            name: '01.flac',
            localHeaderName: '99.flac',
            bytes: payload,
            deflate: false,
          ),
        ]);
        expect(
          () => PureDartZipReader.decodeBytes(lfhMismatchZip),
          throwsFormatException,
        );

        // EOCD trailing garbage (invalid comment length)
        final validZip = _buildZip(<_ZipSpec>[
          _ZipSpec(name: '01.flac', bytes: payload, deflate: false),
        ]);
        final trailingGarbage = Uint8List.fromList(<int>[
          ...validZip,
          0xAA,
          0xBB,
          0xCC,
        ]);
        expect(
          () => PureDartZipReader.decodeBytes(trailingGarbage),
          throwsFormatException,
        );
      },
    );

    test(
      'aborts mid-stream when deflate payload exceeds declared uncompressed size',
      () {
        final realData = Uint8List.fromList(List<int>.filled(4096, 65));
        final zipBytes = _buildZip(<_ZipSpec>[
          _ZipSpec(
            name: 'lying_bomb.flac',
            bytes: realData,
            deflate: true,
            overrideUncompressedSize: 16,
          ),
        ]);
        expect(
          () => PureDartZipReader.decodeBytes(zipBytes),
          throwsFormatException,
        );
      },
    );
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

    test(
      'preserves multi-disc directory structure, blocks symlinks, and never overwrites existing user files on repeat import',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('album_multi_');
        addTearDown(() => tempDir.delete(recursive: true));

        final disc1Audio = utf8.encode('fLaC-DISC1-TRACK1');
        final disc2Audio = utf8.encode('fLaC-DISC2-TRACK1');
        final disc1Cover = <int>[0xFF, 0xD8, 0xFF, 0xE0, 1, 1, 1, 1];
        final disc2Cover = <int>[0xFF, 0xD8, 0xFF, 0xE0, 2, 2, 2, 2];

        final zipBytes = _buildZip(<_ZipSpec>[
          _ZipSpec(name: 'Disc 1/01.flac', bytes: disc1Audio, deflate: true),
          _ZipSpec(name: 'Disc 2/01.flac', bytes: disc2Audio, deflate: true),
          _ZipSpec(name: 'Disc 1/cover.jpg', bytes: disc1Cover, deflate: false),
          _ZipSpec(name: 'Disc 2/cover.jpg', bytes: disc2Cover, deflate: false),
          _ZipSpec(
            name: 'link_to_secret.flac',
            bytes: utf8.encode('/etc/passwd'),
            deflate: false,
            isUnixSymlink: true,
          ),
        ]);

        final zipFile = File('${tempDir.path}/Double Album.zip');
        await zipFile.writeAsBytes(zipBytes);

        final importRoot = '${tempDir.path}/imported';
        final library = _RecordingLibraryRepository();
        final service = DefaultAlbumArchiveImportService(
          extractRootResolver: () async => importRoot,
          localLibrary: library,
        );

        final first = await service.importZipArchive(zipFile.path);
        expect(first.tracks, hasLength(2));
        expect(first.rejectedSymlinkCount, 1);
        expect(first.tracks[0].relativePath, 'Disc 1/01.flac');
        expect(first.tracks[1].relativePath, 'Disc 2/01.flac');
        expect(await File(first.tracks[0].filePath).readAsBytes(), disc1Audio);
        expect(await File(first.tracks[1].filePath).readAsBytes(), disc2Audio);
        expect(
          await File('${first.outputDirectory}/Disc 1/cover.jpg').readAsBytes(),
          disc1Cover,
        );
        expect(
          await File('${first.outputDirectory}/Disc 2/cover.jpg').readAsBytes(),
          disc2Cover,
        );

        // Mutate a file in the first import directory to prove repeat import
        // does not overwrite existing user files.
        final sentinel = utf8.encode('USER-MODIFIED-FILE');
        await File(first.tracks[0].filePath).writeAsBytes(sentinel);

        final second = await service.importZipArchive(zipFile.path);
        expect(second.outputDirectory, isNot(equals(first.outputDirectory)));
        expect(second.outputDirectory, endsWith('Double Album (2)'));
        expect(await File(first.tracks[0].filePath).readAsBytes(), sentinel);
        expect(await File(second.tracks[0].filePath).readAsBytes(), disc1Audio);
      },
    );

    test(
      'cleans up staging on mid-import corruption and rolls back committed files if library registration fails',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('album_atomic_');
        addTearDown(() => tempDir.delete(recursive: true));

        final importRoot = '${tempDir.path}/imported';

        // Case 1: Second track has corrupted CRC -> staging deleted, no output dir.
        final corruptZip = _buildZip(<_ZipSpec>[
          _ZipSpec(
            name: '01_ok.flac',
            bytes: utf8.encode('fLaC-OK'),
            deflate: false,
          ),
          _ZipSpec(
            name: '02_bad.flac',
            bytes: utf8.encode('fLaC-BAD'),
            deflate: false,
            overrideCrc: 0x12345678,
          ),
        ]);
        final corruptFile = File('${tempDir.path}/Corrupt Album.zip');
        await corruptFile.writeAsBytes(corruptZip);

        final okLibrary = _RecordingLibraryRepository();
        final corruptService = DefaultAlbumArchiveImportService(
          extractRootResolver: () async => importRoot,
          localLibrary: okLibrary,
        );

        await expectLater(
          () => corruptService.importZipArchive(corruptFile.path),
          throwsA(
            isA<AlbumArchiveImportException>().having(
              (e) => e.code,
              'code',
              AlbumArchiveImportErrorCode.invalidArchive,
            ),
          ),
        );
        expect(okLibrary.addedPaths, isEmpty);
        final leftoversAfterCorrupt = Directory(importRoot).existsSync()
            ? Directory(importRoot).listSync()
            : <FileSystemEntity>[];
        expect(leftoversAfterCorrupt, isEmpty);

        // Case 2: Library registration throws -> committed directory is rolled back.
        final validZip = _buildZip(<_ZipSpec>[
          _ZipSpec(
            name: '01_ok.flac',
            bytes: utf8.encode('fLaC-OK'),
            deflate: false,
          ),
        ]);
        final validFile = File('${tempDir.path}/Rollback Album.zip');
        await validFile.writeAsBytes(validZip);

        final failingLibrary = _RecordingLibraryRepository(
          failOnAddPaths: true,
        );
        final rollbackService = DefaultAlbumArchiveImportService(
          extractRootResolver: () async => importRoot,
          localLibrary: failingLibrary,
        );

        await expectLater(
          () => rollbackService.importZipArchive(validFile.path),
          throwsA(
            isA<AlbumArchiveImportException>()
                .having(
                  (e) => e.code,
                  'code',
                  AlbumArchiveImportErrorCode.libraryRegistrationFailed,
                )
                .having((e) => e.cleanupCompleted, 'cleanupCompleted', isTrue),
          ),
        );
        expect(Directory(importRoot).listSync(), isEmpty);

        // Case 3: Cooperative cancellation cleans up staging cleanly.
        final cancelToken = AlbumArchiveImportCancellationToken()..cancel();
        await expectLater(
          () => corruptService.importZipArchive(
            validFile.path,
            cancelToken: cancelToken,
          ),
          throwsA(
            isA<AlbumArchiveImportException>().having(
              (e) => e.code,
              'code',
              AlbumArchiveImportErrorCode.cancelled,
            ),
          ),
        );
        expect(Directory(importRoot).listSync(), isEmpty);
      },
    );
  });
}

class _ZipSpec {
  final String name;
  final String? localHeaderName;
  final List<int> bytes;
  final bool deflate;
  final int flags;
  final int? overrideMethod;
  final int? overrideCrc;
  final int? overrideUncompressedSize;
  final bool isUnixSymlink;

  const _ZipSpec({
    required this.name,
    this.localHeaderName,
    required this.bytes,
    required this.deflate,
    this.flags = 0x0800,
    this.overrideMethod,
    this.overrideCrc,
    this.overrideUncompressedSize,
    this.isUnixSymlink = false,
  });
}

Uint8List _buildZip(
  List<_ZipSpec> specs, {
  int eocdDiskNumber = 0,
  bool forceZip64Sentinel = false,
}) {
  final out = BytesBuilder();
  final centralDir = BytesBuilder();
  final encoder = ZLibEncoder(raw: true);

  for (final spec in specs) {
    final cdNameBytes = utf8.encode(spec.name);
    final lfhNameBytes = utf8.encode(spec.localHeaderName ?? spec.name);
    final crc = spec.overrideCrc ?? PureDartZipReader.computeCrc32(spec.bytes);
    final payload = spec.deflate ? encoder.convert(spec.bytes) : spec.bytes;
    final method = spec.overrideMethod ?? (spec.deflate ? 8 : 0);
    final uncompSize = spec.overrideUncompressedSize ?? spec.bytes.length;
    final localOffset = out.length;

    // Local file header (30 bytes + name + payload).
    final lfh = ByteData(30)
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, spec.flags, Endian.little)
      ..setUint16(8, method, Endian.little)
      ..setUint32(14, crc, Endian.little)
      ..setUint32(18, payload.length, Endian.little)
      ..setUint32(22, uncompSize, Endian.little)
      ..setUint16(26, lfhNameBytes.length, Endian.little)
      ..setUint16(28, 0, Endian.little);
    out.add(lfh.buffer.asUint8List());
    out.add(lfhNameBytes);
    out.add(payload);

    final versionMadeBy = spec.isUnixSymlink ? (3 << 8) | 20 : 20;
    final externalAttr = spec.isUnixSymlink ? (0xA1FF << 16) : 0;

    // Central directory header (46 bytes + name).
    final cdh = ByteData(46)
      ..setUint32(0, 0x02014b50, Endian.little)
      ..setUint16(4, versionMadeBy, Endian.little)
      ..setUint16(6, 20, Endian.little)
      ..setUint16(8, spec.flags, Endian.little)
      ..setUint16(10, method, Endian.little)
      ..setUint32(16, crc, Endian.little)
      ..setUint32(20, payload.length, Endian.little)
      ..setUint32(24, uncompSize, Endian.little)
      ..setUint16(28, cdNameBytes.length, Endian.little)
      ..setUint32(38, externalAttr, Endian.little)
      ..setUint32(42, localOffset, Endian.little);
    centralDir.add(cdh.buffer.asUint8List());
    centralDir.add(cdNameBytes);
  }

  final cdOffset = out.length;
  final cdBytes = centralDir.toBytes();
  out.add(cdBytes);

  // End of Central Directory (22 bytes).
  final eocd = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint16(4, eocdDiskNumber, Endian.little)
    ..setUint16(6, eocdDiskNumber, Endian.little)
    ..setUint16(8, forceZip64Sentinel ? 0xFFFF : specs.length, Endian.little)
    ..setUint16(10, forceZip64Sentinel ? 0xFFFF : specs.length, Endian.little)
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
  final bool failOnAddPaths;

  _RecordingLibraryRepository({this.failOnAddPaths = false});

  @override
  Future<List<LocalMediaLibraryEntry>> addPaths(Iterable<String> paths) async {
    if (failOnAddPaths) {
      throw StateError('Simulated local library write error');
    }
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
