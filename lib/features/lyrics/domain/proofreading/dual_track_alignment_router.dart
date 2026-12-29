import '../../../project/domain/models/lyric_document.dart';
import '../models/reference_lyric_input.dart';
import '../models/reference_lyric_line.dart';
import '../services/lyric_alignment_service.dart';
import 'forced_alignment_proofread_service.dart';
import 'lyric_anchor_gap_analyzer.dart';
import 'reference_text_sanitizer.dart';

/// Selected execution track for the overall song.
enum DualTrackRoute {
  /// Reference lyrics passed sanitization and the Anchor-Sequence coverage
  /// gate; word/segment forced alignment is the first-class primary path.
  track1ReferenceForcedAlignment,

  /// No usable reference lyrics, or Anchor-Sequence coverage fell below the
  /// structural safety gate (e.g. Live/Remix mismatch); falls back to ASR-first.
  track2AsrFirst,
}

/// Per-line disposition emitted by [DualTrackAlignmentRouter].
enum DualTrackLineDisposition {
  /// Reference line anchored cleanly and timed via forced alignment or mapped
  /// ASR timing.
  track1AnchoredReference,

  /// High-confidence ASR strongly contradicted the reference lyric
  /// ("all-web-wrong" guard); neither silently overwrites — promoted to P1
  /// conflict review.
  acousticVetoConflict,

  /// Live extra chorus, spoken intro, or divergent unanchored ASR line kept on
  /// Track 2 instead of being smeared or deleted.
  track2DivergentAsrFallback,

  /// Reference line had no ASR match (honest gap) — preserved with explicit
  /// gap timing/flag for human review instead of being silently dropped.
  honestReferenceGap,
}

class DualTrackLineDecision {
  final DualTrackLineDisposition disposition;
  final LyricLine line;
  final String? lineId;
  final int? referenceIndex;
  final int? draftIndex;
  final String? referenceText;
  final String? asrText;
  final double similarity;

  DualTrackLineDecision({
    required this.disposition,
    required this.line,
    String? lineId,
    this.referenceIndex,
    this.draftIndex,
    this.referenceText,
    this.asrText,
    required this.similarity,
  }) : lineId = lineId ?? line.id;
}

class DualTrackRoutingResult {
  final DualTrackRoute route;
  final LyricDocument document;
  final List<DualTrackLineDecision> decisions;
  final LyricAnchorGapReport? anchorGapReport;
  final double anchorCoverage;
  final int sanitizedRemovedLineCount;
  final int acousticVetoCount;
  final int track2FallbackLineCount;
  final int honestReferenceGapCount;

  DualTrackRoutingResult({
    required this.route,
    required this.document,
    required List<DualTrackLineDecision> decisions,
    this.anchorGapReport,
    required this.anchorCoverage,
    required this.sanitizedRemovedLineCount,
    required this.acousticVetoCount,
    required this.track2FallbackLineCount,
    int? honestReferenceGapCount,
  }) : decisions = List<DualTrackLineDecision>.unmodifiable(decisions),
       honestReferenceGapCount =
           honestReferenceGapCount ??
           decisions
               .where(
                 (d) =>
                     d.disposition ==
                     DualTrackLineDisposition.honestReferenceGap,
               )
               .length;
}

/// Dual-track routing gate combining:
/// 1. Reference metadata/credit sanitization (`ReferenceTextSanitizer`).
/// 2. Anchor-Sequence structural coverage gate (`LyricAnchorGapAnalyzer`) to
///    prevent Live/Remix version mismatches from collapsing timestamps.
/// 3. Acoustic Veto guard against "all-web-wrong" reference lyrics when
///    high-confidence ASR strongly disagrees.
/// 4. First-class word/segment forced alignment on verified Track 1 lines,
///    preserving both unmatched reference lines as [DualTrackLineDisposition.honestReferenceGap]
///    and unanchored Track 2 ASR lines (e.g. Live extra chorus).
class DualTrackAlignmentRouter {
  final ReferenceTextSanitizer sanitizer;
  final LyricAlignmentService lineAligner;
  final LyricAnchorGapAnalyzer anchorGapAnalyzer;

  /// Minimum ratio of reference lines that must match ASR with usable
  /// similarity to enter Track 1 forced alignment (default 60%).
  final double minAnchorCoverage;

  /// Minimum ASR confidence required to trigger an Acoustic Veto against a
  /// conflicting reference line.
  final int acousticVetoMinConfidence;

  /// Maximum text similarity below which a high-confidence ASR line vetoes a
  /// reference replacement instead of silently accepting it.
  final double acousticVetoMaxSimilarity;

  const DualTrackAlignmentRouter({
    this.sanitizer = const ReferenceTextSanitizer(),
    this.lineAligner = const LyricAlignmentService(),
    this.anchorGapAnalyzer = const LyricAnchorGapAnalyzer(),
    this.minAnchorCoverage = 0.60,
    this.acousticVetoMinConfidence = 90,
    this.acousticVetoMaxSimilarity = 0.35,
  });

  DualTrackRoutingResult route({
    required LyricDocument asrDraft,
    ReferenceLyricInput? reference,
    List<ForcedAlignedSpan> forcedAlignedSpans = const [],
  }) {
    if (reference == null || reference.lines.isEmpty) {
      return _fallbackToTrack2(asrDraft, removedCount: 0, coverage: 0);
    }

    final sanitized = sanitizer.sanitize(
      reference.lines.map((l) => l.text).join('\n'),
      title: reference.title,
      artist: reference.artist,
    );
    final removedIndices = sanitized.removed
        .map((r) => r.originalIndex)
        .toSet();

    final cleanRefs = <ReferenceLyricLine>[];
    var extraRemovedCount = 0;
    var cleanCursor = 0;
    for (var i = 0; i < reference.lines.length; i++) {
      if (removedIndices.contains(i) ||
          reference.lines[i].text.trim().isEmpty) {
        continue;
      }
      final candidateText = sanitized.lines[cleanCursor++];
      if (_isCreditOrMetadataLine(candidateText)) {
        extraRemovedCount++;
        continue;
      }
      final orig = reference.lines[i];
      cleanRefs.add(
        ReferenceLyricLine(
          text: candidateText,
          startTime: orig.startTime,
          endTime: orig.endTime,
        ),
      );
    }
    final totalRemovedCount = removedIndices.length + extraRemovedCount;

    if (cleanRefs.isEmpty) {
      return _fallbackToTrack2(
        asrDraft,
        removedCount: totalRemovedCount,
        coverage: 0,
      );
    }

    final alignment = lineAligner.align(
      document: asrDraft,
      referenceLines: cleanRefs,
    );
    final gapReport = anchorGapAnalyzer.analyze(
      draft: asrDraft,
      alignment: alignment,
    );

    final matchedGoodCount = alignment.entries
        .where((e) => e.asrLineIndex != null && e.similarity >= 0.45)
        .length;
    final coverage = matchedGoodCount / cleanRefs.length;

    if (coverage < minAnchorCoverage) {
      return _fallbackToTrack2(
        asrDraft,
        removedCount: totalRemovedCount,
        coverage: coverage,
        gapReport: gapReport,
      );
    }

    // Index optional forced alignment spans by normalized text for first-class
    // Track 1 timing application.
    final alignedByNorm = <String, List<ForcedAlignedSpan>>{};
    for (final span in forcedAlignedSpans) {
      final key = _norm(span.text);
      if (key.isEmpty) continue;
      alignedByNorm.putIfAbsent(key, () => <ForcedAlignedSpan>[]).add(span);
    }
    final consumedAligned = <String, int>{};

    ForcedAlignedSpan? nextAlignedFor(String text) {
      final key = _norm(text);
      final bucket = alignedByNorm[key];
      if (bucket == null || bucket.isEmpty) return null;
      final idx = consumedAligned[key] ?? 0;
      if (idx >= bucket.length) return null;
      consumedAligned[key] = idx + 1;
      return bucket[idx];
    }

    final decisions = <DualTrackLineDecision>[];
    final matchedAsrIndices = <int>{};
    final unmatchedRefEntries =
        <({int refIndex, ReferenceLyricLine refLine, double similarity})>[];
    var vetoCount = 0;
    var fallbackCount = 0;

    // Pre-compute anchored timings per reference index so unmatched reference
    // lines without forced-aligned spans can receive honest interpolated
    // placeholder timing rather than being silently dropped.
    final anchoredTimingByRefIndex = <int, ({Duration start, Duration end})>{};

    for (final entry in alignment.entries) {
      final refLine = cleanRefs[entry.referenceIndex];
      final asrIdx = entry.asrLineIndex;
      if (asrIdx == null) {
        final fa = nextAlignedFor(refLine.text);
        if (fa != null) {
          final lineId = 'dt-gap-${entry.referenceIndex}';
          anchoredTimingByRefIndex[entry.referenceIndex] = (
            start: fa.start,
            end: fa.end,
          );
          decisions.add(
            DualTrackLineDecision(
              disposition: DualTrackLineDisposition.honestReferenceGap,
              line: LyricLine(
                id: lineId,
                text: refLine.text,
                startTime: fa.start,
                endTime: fa.end,
                confidence: 85,
                confidenceSource: LyricConfidenceSource.model,
              ),
              lineId: lineId,
              referenceIndex: entry.referenceIndex,
              referenceText: refLine.text,
              similarity: entry.similarity,
            ),
          );
        } else {
          unmatchedRefEntries.add((
            refIndex: entry.referenceIndex,
            refLine: refLine,
            similarity: entry.similarity,
          ));
        }
        continue;
      }

      matchedAsrIndices.add(asrIdx);
      final asrLine = asrDraft.lines[asrIdx];
      final lineId = asrLine.id ?? 'dt-asr-$asrIdx';
      final fa = nextAlignedFor(refLine.text);
      final start = fa?.start ?? refLine.startTime ?? asrLine.startTime;
      final end = fa?.end ?? refLine.endTime ?? asrLine.endTime;
      final safeEnd = end > start ? end : asrLine.endTime;
      anchoredTimingByRefIndex[entry.referenceIndex] = (
        start: start,
        end: safeEnd,
      );

      final asrConf = asrLine.confidence;
      final triggersAcousticVeto =
          asrConf >= acousticVetoMinConfidence &&
          entry.similarity < acousticVetoMaxSimilarity &&
          _norm(asrLine.text) != _norm(refLine.text);

      if (triggersAcousticVeto) {
        vetoCount++;
        // Keep the high-confidence sung ASR text until human adjudicates so
        // an "all-web-wrong" online lyric never silently corrupts the song.
        decisions.add(
          DualTrackLineDecision(
            disposition: DualTrackLineDisposition.acousticVetoConflict,
            line: asrLine.copyWith(id: lineId),
            lineId: lineId,
            referenceIndex: entry.referenceIndex,
            draftIndex: asrIdx,
            referenceText: refLine.text,
            asrText: asrLine.text,
            similarity: entry.similarity,
          ),
        );
      } else {
        decisions.add(
          DualTrackLineDecision(
            disposition: DualTrackLineDisposition.track1AnchoredReference,
            line: LyricLine(
              id: lineId,
              text: refLine.text,
              startTime: start,
              endTime: safeEnd,
              isChorus: asrLine.isChorus,
              confidence: fa != null ? 98 : 95,
              confidenceSource: LyricConfidenceSource.model,
              words: asrLine.words,
            ),
            lineId: lineId,
            referenceIndex: entry.referenceIndex,
            draftIndex: asrIdx,
            referenceText: refLine.text,
            asrText: asrLine.text,
            similarity: entry.similarity,
          ),
        );
      }
    }

    // Track unmatched reference lines so an unanchored high-confidence ASR line
    // occupying the exact same slot between anchors is recognized as an
    // Acoustic Veto conflict ("all-web-wrong" guard) rather than a plain extra.
    final unmatchedRefIndices = <int>[
      for (final item in unmatchedRefEntries) item.refIndex,
    ];
    final consumedUnmatchedRefs = <int>{};

    // Preserve unanchored extra ASR lines (e.g. Live extra chorus or spoken
    // intro) on Track 2 when they have meaningful confidence and do not overlap
    // an already anchored Track 1 line.
    for (var i = 0; i < asrDraft.lines.length; i++) {
      if (matchedAsrIndices.contains(i)) continue;
      final extra = asrDraft.lines[i];
      if (extra.confidence < 75) continue;
      final overlapsTrack1 = decisions.any(
        (d) =>
            d.line.startTime < extra.endTime &&
            d.line.endTime > extra.startTime,
      );
      if (overlapsTrack1) continue;

      int? conflictingRefIdx;
      if (extra.confidence >= acousticVetoMinConfidence) {
        for (final refIdx in unmatchedRefIndices) {
          if (consumedUnmatchedRefs.contains(refIdx)) continue;
          if ((refIdx - i).abs() <= 1 && refIdx < cleanRefs.length) {
            conflictingRefIdx = refIdx;
            consumedUnmatchedRefs.add(refIdx);
            break;
          }
        }
      }

      final lineId = extra.id ?? 'dt-asr-$i';
      if (conflictingRefIdx != null) {
        vetoCount++;
        decisions.add(
          DualTrackLineDecision(
            disposition: DualTrackLineDisposition.acousticVetoConflict,
            line: extra.copyWith(id: lineId),
            lineId: lineId,
            referenceIndex: conflictingRefIdx,
            draftIndex: i,
            referenceText: cleanRefs[conflictingRefIdx].text,
            asrText: extra.text,
            similarity: 0,
          ),
        );
      } else {
        fallbackCount++;
        decisions.add(
          DualTrackLineDecision(
            disposition: DualTrackLineDisposition.track2DivergentAsrFallback,
            line: extra.copyWith(id: lineId),
            lineId: lineId,
            draftIndex: i,
            asrText: extra.text,
            similarity: 0,
          ),
        );
      }
    }

    // Never silently drop remaining unmatched reference lines that had neither
    // ASR match nor forced-aligned span: preserve them as honestReferenceGap
    // with interpolated timing and unscored 0 confidence for review.
    for (final item in unmatchedRefEntries) {
      if (consumedUnmatchedRefs.contains(item.refIndex)) continue;
      final span = _interpolateGapTiming(
        refIndex: item.refIndex,
        refLine: item.refLine,
        anchoredTimingByRefIndex: anchoredTimingByRefIndex,
      );
      final lineId = 'dt-gap-${item.refIndex}';
      decisions.add(
        DualTrackLineDecision(
          disposition: DualTrackLineDisposition.honestReferenceGap,
          line: LyricLine(
            id: lineId,
            text: item.refLine.text,
            startTime: span.start,
            endTime: span.end,
            confidence: 0,
            confidenceSource: LyricConfidenceSource.unscored,
          ),
          lineId: lineId,
          referenceIndex: item.refIndex,
          referenceText: item.refLine.text,
          similarity: item.similarity,
        ),
      );
    }

    decisions.sort((a, b) {
      final timeCmp = a.line.startTime.compareTo(b.line.startTime);
      if (timeCmp != 0) return timeCmp;
      final aRef = a.referenceIndex ?? 1 << 30;
      final bRef = b.referenceIndex ?? 1 << 30;
      return aRef.compareTo(bRef);
    });

    final gapCount = decisions
        .where(
          (d) => d.disposition == DualTrackLineDisposition.honestReferenceGap,
        )
        .length;

    final routedDoc = LyricDocument(
      language: asrDraft.language,
      lines: [for (final d in decisions) d.line],
      metadata: {
        ...asrDraft.metadata,
        'dualTrackRoute': DualTrackRoute.track1ReferenceForcedAlignment.name,
        'anchorCoverage': double.parse(coverage.toStringAsFixed(4)),
        'acousticVetoCount': vetoCount,
        'track2FallbackLineCount': fallbackCount,
        'honestReferenceGapCount': gapCount,
      },
      globalOffset: asrDraft.globalOffset,
    );

    return DualTrackRoutingResult(
      route: DualTrackRoute.track1ReferenceForcedAlignment,
      document: routedDoc,
      decisions: decisions,
      anchorGapReport: gapReport,
      anchorCoverage: coverage,
      sanitizedRemovedLineCount: totalRemovedCount,
      acousticVetoCount: vetoCount,
      track2FallbackLineCount: fallbackCount,
      honestReferenceGapCount: gapCount,
    );
  }

  ({Duration start, Duration end}) _interpolateGapTiming({
    required int refIndex,
    required ReferenceLyricLine refLine,
    required Map<int, ({Duration start, Duration end})>
    anchoredTimingByRefIndex,
  }) {
    if (refLine.startTime != null) {
      final start = refLine.startTime!;
      final end = (refLine.endTime != null && refLine.endTime! > start)
          ? refLine.endTime!
          : start + const Duration(seconds: 3);
      return (start: start, end: end);
    }

    int? prevIdx;
    int? nextIdx;
    for (final key in anchoredTimingByRefIndex.keys) {
      if (key < refIndex && (prevIdx == null || key > prevIdx)) {
        prevIdx = key;
      }
      if (key > refIndex && (nextIdx == null || key < nextIdx)) {
        nextIdx = key;
      }
    }

    if (prevIdx != null && nextIdx != null) {
      final prevEnd = anchoredTimingByRefIndex[prevIdx]!.end;
      final nextStart = anchoredTimingByRefIndex[nextIdx]!.start;
      final steps = nextIdx - prevIdx;
      final offsetSteps = refIndex - prevIdx;
      if (nextStart > prevEnd && steps > 0) {
        final totalMs = (nextStart - prevEnd).inMilliseconds;
        final sliceMs = (totalMs / steps).round().clamp(250, 3000);
        final start =
            prevEnd + Duration(milliseconds: sliceMs * (offsetSteps - 1));
        final candidateEnd = start + Duration(milliseconds: sliceMs);
        final end = candidateEnd <= nextStart ? candidateEnd : nextStart;
        return (
          start: start,
          end: end > start ? end : start + const Duration(milliseconds: 500),
        );
      }
      return (start: prevEnd, end: prevEnd + const Duration(seconds: 2));
    }

    if (prevIdx != null) {
      final prevEnd = anchoredTimingByRefIndex[prevIdx]!.end;
      final start = prevEnd + Duration(seconds: (refIndex - prevIdx - 1) * 2);
      return (start: start, end: start + const Duration(seconds: 2));
    }

    if (nextIdx != null) {
      final nextStart = anchoredTimingByRefIndex[nextIdx]!.start;
      final delta = Duration(seconds: (nextIdx - refIndex) * 2);
      final start = nextStart > delta ? nextStart - delta : Duration.zero;
      final end = start + const Duration(seconds: 2);
      return (
        start: start,
        end: end <= nextStart && end > start
            ? end
            : start + const Duration(milliseconds: 500),
      );
    }

    final fallbackStart = Duration(seconds: refIndex * 3);
    return (
      start: fallbackStart,
      end: fallbackStart + const Duration(seconds: 3),
    );
  }

  DualTrackRoutingResult _fallbackToTrack2(
    LyricDocument asrDraft, {
    required int removedCount,
    required double coverage,
    LyricAnchorGapReport? gapReport,
  }) {
    final decisions = [
      for (var i = 0; i < asrDraft.lines.length; i++)
        DualTrackLineDecision(
          disposition: DualTrackLineDisposition.track2DivergentAsrFallback,
          line: asrDraft.lines[i].copyWith(
            id: asrDraft.lines[i].id ?? 'dt-asr-$i',
          ),
          lineId: asrDraft.lines[i].id ?? 'dt-asr-$i',
          draftIndex: i,
          asrText: asrDraft.lines[i].text,
          similarity: 0,
        ),
    ];
    final normalizedDoc = LyricDocument(
      language: asrDraft.language,
      lines: [for (final d in decisions) d.line],
      metadata: asrDraft.metadata,
      globalOffset: asrDraft.globalOffset,
    );
    return DualTrackRoutingResult(
      route: DualTrackRoute.track2AsrFirst,
      document: normalizedDoc,
      decisions: decisions,
      anchorGapReport: gapReport,
      anchorCoverage: coverage,
      sanitizedRemovedLineCount: removedCount,
      acousticVetoCount: 0,
      track2FallbackLineCount: asrDraft.lines.length,
      honestReferenceGapCount: 0,
    );
  }

  static final RegExp _creditLinePattern = RegExp(
    r'^\s*(?:作词|作曲|编曲|混音|母带|制作人?|演唱|原唱|翻唱|录音|和声|词|曲|'
    r'lyricist|composer|arranger|producer|mixed\s*by|vocals?)\s*[:：]',
    caseSensitive: false,
  );

  static bool _isCreditOrMetadataLine(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return true;
    return _creditLinePattern.hasMatch(trimmed);
  }

  static String _norm(String text) => text.toLowerCase().replaceAll(
    RegExp(r'[\s\p{P}\p{S}]+', unicode: true),
    '',
  );
}
