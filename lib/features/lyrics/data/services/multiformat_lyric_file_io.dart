import 'dart:io';

import '../../../project/domain/models/lyric_document.dart';
import '../../domain/formats/karaoke_word_timing_polisher.dart';
import '../../domain/formats/lyric_format_codec.dart';

/// Data-layer file I/O adapter for reading, writing, and batch-converting
/// multi-format lyric files (`.lrc`, `.elrc`, `.ass`, `.srt`, `.vtt`, `.ttml`).
class MultiformatLyricFileIo {
  final LyricFormatRegistry registry;
  final KaraokeWordTimingPolisher polisher;

  const MultiformatLyricFileIo({
    this.registry = const LyricFormatRegistry(),
    this.polisher = const KaraokeWordTimingPolisher(),
  });

  /// Reads and auto-parses a lyric file from [path].
  Future<LyricParseResult> readFile(
    String path, {
    String defaultLanguage = 'und',
  }) async {
    final file = File(path);
    final raw = await file.readAsString();
    return registry.parseAuto(
      raw,
      fileName: _basename(path),
      defaultLanguage: defaultLanguage,
    );
  }

  /// Atomically serializes [document] in [format] to [path] via temp file +
  /// rename so interrupted writes never corrupt existing lyrics.
  Future<void> writeFile({
    required String path,
    required LyricDocument document,
    required LyricFileFormat format,
    LyricSerializeOptions options = const LyricSerializeOptions(),
    bool polishKaraokeWords = false,
  }) async {
    final effectiveDoc = polishKaraokeWords
        ? polisher.polish(document).document
        : document;
    final content = registry
        .codecFor(format)
        .serialize(effectiveDoc, options: options);
    final target = File(path);
    await target.parent.create(recursive: true);
    final tmp = File('$path.tmp.${DateTime.now().microsecondsSinceEpoch}');
    try {
      await tmp.writeAsString(content);
      if (await target.exists()) {
        await target.delete();
      }
      await tmp.rename(path);
    } finally {
      if (await tmp.exists()) {
        await tmp.delete();
      }
    }
  }

  /// Converts a lyric file at [sourcePath] into [targetFormat] and writes it
  /// to [destinationPath].
  Future<LyricParseResult> convertFile({
    required String sourcePath,
    required String destinationPath,
    required LyricFileFormat targetFormat,
    LyricSerializeOptions options = const LyricSerializeOptions(),
    bool polishKaraokeWords = false,
  }) async {
    final parsed = await readFile(sourcePath);
    await writeFile(
      path: destinationPath,
      document: parsed.document,
      format: targetFormat,
      options: LyricSerializeOptions(
        metadata: options.metadata ?? parsed.metadata,
        includeWordTimings: options.includeWordTimings,
        applyGlobalOffset: options.applyGlobalOffset,
        lineSeparator: options.lineSeparator,
        defaultTailDuration: options.defaultTailDuration,
      ),
      polishKaraokeWords: polishKaraokeWords,
    );
    return parsed;
  }

  static String _basename(String path) {
    final norm = path.replaceAll('\\', '/');
    final idx = norm.lastIndexOf('/');
    return idx >= 0 ? norm.substring(idx + 1) : norm;
  }
}
