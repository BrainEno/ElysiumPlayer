import '../../../project/domain/models/lyric_document.dart';

/// Filters well-known Whisper non-speech hallucinations (subtitle credits and
/// timing-anomalous polite outro stamps like 29.98 s "Thank you.").
///
/// Conservative by design:
/// - Explicit subtitle/watermark boilerplates are dropped regardless of length.
/// - Generic polite phrases ("thank you", "you", "bye") are dropped ONLY when
///   reinforced by an abnormal line span (>= 12 s) or running past the audio.
/// - Never empties the whole transcript: if every row would be dropped, the
///   original list is returned intact so `TranscriptSanity` and the
///   original-mix fallback can handle the broken audio upstream.
class WhisperHallucinationFilter {
  const WhisperHallucinationFilter();

  static const Duration anomalousDurationThreshold = Duration(seconds: 12);
  static const Duration fullWindowHallucinationThreshold = Duration(
    seconds: 26,
  );
  static const Duration pastAudioTolerance = Duration(seconds: 2);
  static const Duration nearEndTolerance = Duration(seconds: 1);

  static final RegExp _explicitBoilerplate = RegExp(
    r'(teksting\s+av\b|'
    r'subtitles?\s+(by|from)\b|'
    r'transcri(bed|ption)\s+by\b|'
    r'sous-?titres\s+(par|r[ée]alis[ée]s?)\b|'
    r'amara\.org|'
    r'mbc\s*뉴스|'
    r'谢谢观看|感谢观看|请不吝点赞|订阅我的频道|字幕由.{0,12}提供)',
    caseSensitive: false,
  );

  static final RegExp _genericOutroPhrase = RegExp(
    r'^(thank\s+you|thanks|thanks\s+for\s+watching|you|bye|bye[- ]bye|goodbye|'
    r'thank\s+you\s+for\s+watching|thank\s+you\s+very\s+much)[.!。！…\s]*$',
    caseSensitive: false,
  );

  ({List<LyricLine> lines, int removedCount}) filter(
    List<LyricLine> lines, {
    Duration? audioDuration,
  }) {
    if (lines.isEmpty) return (lines: lines, removedCount: 0);
    final kept = <LyricLine>[];
    var removed = 0;
    for (final line in lines) {
      if (_isHallucination(line, audioDuration: audioDuration)) {
        removed++;
      } else {
        kept.add(line);
      }
    }
    if (removed == 0 || kept.isEmpty) {
      return (lines: lines, removedCount: 0);
    }
    return (lines: kept, removedCount: removed);
  }

  static bool _isHallucination(LyricLine line, {Duration? audioDuration}) {
    final text = line.text.trim();
    if (text.isEmpty) return false;
    if (_explicitBoilerplate.hasMatch(text)) return true;
    final lineDuration = line.endTime - line.startTime;
    if (_isFullWindowInstrumentalHallucination(text, lineDuration)) {
      return true;
    }
    if (!_genericOutroPhrase.hasMatch(text)) return false;
    if (lineDuration >= anomalousDurationThreshold) return true;
    if (audioDuration != null && audioDuration > Duration.zero) {
      if (line.endTime > audioDuration + pastAudioTolerance) return true;
      if (line.startTime >= audioDuration - nearEndTolerance) return true;
    }
    return false;
  }

  /// Detects Whisper's classic 30 s solo/instrumental hallucination where a
  /// handful of words (e.g., "Thank you", "I'm a man of my word") gets
  /// stretched across an entire 26–30 s decoding window.
  static bool _isFullWindowInstrumentalHallucination(
    String text,
    Duration lineDuration,
  ) {
    if (lineDuration < fullWindowHallucinationThreshold) return false;
    final seconds = lineDuration.inMilliseconds / 1000.0;
    if (seconds <= 0) return false;
    final compactLen = text.replaceAll(RegExp(r'\s+'), '').runes.length;
    final words = text
        .split(RegExp(r'\s+'))
        .where((word) => word.isNotEmpty)
        .length;
    return compactLen <= 25 &&
        words <= 6 &&
        (words / seconds) < 0.25 &&
        (compactLen / seconds) < 1.2;
  }
}
