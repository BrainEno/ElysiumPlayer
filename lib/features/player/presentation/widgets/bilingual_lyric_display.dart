import '../../../project/domain/models/lyric_document.dart';

/// A lyric line's display text split into primary lyric and optional secondary
/// track (translation / romanization, separated by newline).
class BilingualLyricParts {
  final String primary;
  final String? secondary;

  const BilingualLyricParts({required this.primary, this.secondary});

  bool get hasSecondary => secondary != null && secondary!.isNotEmpty;
}

/// Splits a lyric line's text into its primary sung text and optional
/// secondary translation/romanization lines.
BilingualLyricParts splitBilingualLyricText(String text) {
  final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final newlineIndex = normalized.indexOf('\n');
  if (newlineIndex < 0) {
    return BilingualLyricParts(primary: normalized);
  }
  final primary = normalized.substring(0, newlineIndex).trimRight();
  final restLines = normalized
      .substring(newlineIndex + 1)
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList(growable: false);
  if (restLines.isEmpty) {
    return BilingualLyricParts(primary: primary);
  }
  return BilingualLyricParts(primary: primary, secondary: restLines.join('\n'));
}

/// Returns true when at least one lyric line carries a secondary translation
/// or romanization line.
bool hasBilingualLyricLines(Iterable<LyricLine> lines) {
  for (final line in lines) {
    if (splitBilingualLyricText(line.text).hasSecondary) {
      return true;
    }
  }
  return false;
}
