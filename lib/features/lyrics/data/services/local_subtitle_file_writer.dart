import 'dart:io';

/// Atomically writes an exported subtitle file (`.srt` / `.vtt`) to disk.
Future<void> writeSubtitleFileAtomically(
  String outputPath,
  String content,
) async {
  final target = File(outputPath);
  await target.parent.create(recursive: true);
  final temp = File('$outputPath.tmp');
  await temp.writeAsString(content, flush: true);
  if (await target.exists()) {
    await target.delete();
  }
  await temp.rename(outputPath);
}
