import 'dart:math' as math;

import '../../../project/domain/models/lyric_document.dart';
import '../models/vocal_activity.dart';
import '../services/vocal_activity_analyzer.dart';

/// Configuration for acoustic vocal-envelope boundary snapping.
///
/// Controls how far ASR line boundaries may move to align with genuine vocal
/// onsets and offsets observed in a [VocalEnergyEnvelope] and its derived
/// [VocalActivityProfile].
class BoundarySnapConfig {
  /// Maximum shift earlier when pulling a late ASR start back to vocal onset.
  final Duration maxLeadPull;

  /// Maximum shift later when trimming silent/bleed padding before vocal onset.
  final Duration maxStartTrim;

  /// Maximum shift earlier when trimming silent tail after vocal decay.
  final Duration maxEndTrim;

  /// Maximum shift later when extending a prematurely truncated sustained note.
  final Duration maxTailExtend;

  /// Padding kept just before detected onset so plosives/breaths are not clipped.
  final Duration onsetPad;

  /// Padding kept just after detected offset so soft decays fade cleanly.
  final Duration offsetPad;

  /// Minimum line duration preserved after snapping.
  final Duration minLineDuration;

  /// Minimum gap preserved between adjacent snapped lines.
  final Duration minInterLineGap;

  /// Minimum dBFS rise across consecutive frames considered a sharp onset.
  final double onsetSlopeDb;

  /// Minimum dBFS above the profile threshold to anchor a strong vocal onset.
  final double onsetMarginDb;

  /// Maximum gap inside a line's tail before stopping tail extension.
  final Duration maxExtendBridgeGap;

  /// Whether to proportionally remap [LyricLine.words] when boundaries shift.
  final bool remapWordTimings;

  /// Whether to allow snapping even when [VocalActivityProfile.isReliable] is
  /// false (falls back to local contrast detection when true).
  final bool allowFallbackOnUnreliableProfile;

  const BoundarySnapConfig({
    this.maxLeadPull = const Duration(milliseconds: 360),
    this.maxStartTrim = const Duration(milliseconds: 600),
    this.maxEndTrim = const Duration(milliseconds: 700),
    this.maxTailExtend = const Duration(milliseconds: 420),
    this.onsetPad = const Duration(milliseconds: 45),
    this.offsetPad = const Duration(milliseconds: 65),
    this.minLineDuration = const Duration(milliseconds: 240),
    this.minInterLineGap = const Duration(milliseconds: 30),
    this.onsetSlopeDb = 4.5,
    this.onsetMarginDb = 2.0,
    this.maxExtendBridgeGap = const Duration(milliseconds: 140),
    this.remapWordTimings = true,
    this.allowFallbackOnUnreliableProfile = false,
  });

  /// Tuned for dense rock / heavy guitar mixes where vocal stems still carry
  /// moderate bleed and sustained belted endings.
  static const BoundarySnapConfig heavyRock = BoundarySnapConfig(
    maxLeadPull: Duration(milliseconds: 450),
    maxStartTrim: Duration(milliseconds: 750),
    maxEndTrim: Duration(milliseconds: 850),
    maxTailExtend: Duration(milliseconds: 520),
    onsetPad: Duration(milliseconds: 55),
    offsetPad: Duration(milliseconds: 80),
    onsetSlopeDb: 5.5,
    onsetMarginDb: 3.0,
  );

  /// Conservative snapping for clean studio pop/ballad stems.
  static const BoundarySnapConfig conservative = BoundarySnapConfig(
    maxLeadPull: Duration(milliseconds: 220),
    maxStartTrim: Duration(milliseconds: 350),
    maxEndTrim: Duration(milliseconds: 400),
    maxTailExtend: Duration(milliseconds: 250),
    onsetPad: Duration(milliseconds: 40),
    offsetPad: Duration(milliseconds: 50),
    onsetSlopeDb: 4.0,
    onsetMarginDb: 1.5,
  );
}

/// Reason describing how one boundary (start or end) was handled.
enum BoundarySnapAction {
  /// Kept unchanged because existing timestamp already matches vocal energy.
  unchanged,

  /// Pulled start earlier to capture a clipped vocal onset.
  pulledEarlierToOnset,

  /// Trimmed leading silence/bleed to tighten a sluggish start.
  trimmedLeadingSilence,

  /// Trimmed trailing silence after the vocal decayed.
  trimmedTrailingSilence,

  /// Extended end later to cover a sustained vocal tail.
  extendedToVocalDecay,

  /// Skipped because the line had no reliable vocal energy in its window.
  skippedNoVocalEvidence,

  /// Skipped because clamping against neighbor/min-duration prevented movement.
  skippedConstrained,
}

/// Diagnostic record for a single lyric line's acoustic snapping result.
class LineBoundarySnapRecord {
  final int lineIndex;
  final Duration originalStart;
  final Duration originalEnd;
  final Duration snappedStart;
  final Duration snappedEnd;
  final BoundarySnapAction startAction;
  final BoundarySnapAction endAction;
  final double voicedRatioBefore;
  final double voicedRatioAfter;
  final bool wordsRemapped;

  const LineBoundarySnapRecord({
    required this.lineIndex,
    required this.originalStart,
    required this.originalEnd,
    required this.snappedStart,
    required this.snappedEnd,
    required this.startAction,
    required this.endAction,
    required this.voicedRatioBefore,
    required this.voicedRatioAfter,
    required this.wordsRemapped,
  });

  Duration get startDelta => snappedStart - originalStart;
  Duration get endDelta => snappedEnd - originalEnd;

  bool get modified =>
      snappedStart != originalStart || snappedEnd != originalEnd;

  Map<String, Object?> toJson() => {
    'lineIndex': lineIndex,
    'originalStartMs': originalStart.inMilliseconds,
    'originalEndMs': originalEnd.inMilliseconds,
    'snappedStartMs': snappedStart.inMilliseconds,
    'snappedEndMs': snappedEnd.inMilliseconds,
    'startDeltaMs': startDelta.inMilliseconds,
    'endDeltaMs': endDelta.inMilliseconds,
    'startAction': startAction.name,
    'endAction': endAction.name,
    'voicedRatioBefore': _round3(voicedRatioBefore),
    'voicedRatioAfter': _round3(voicedRatioAfter),
    'wordsRemapped': wordsRemapped,
  };

  static double _round3(double v) => (v * 1000).roundToDouble() / 1000;
}

/// Output of [VocalEnvelopeBoundarySnapper.snapDocument].
class BoundarySnapResult {
  final LyricDocument document;
  final List<LineBoundarySnapRecord> records;
  final bool skippedBecauseUnreliableProfile;
  final VocalActivityUnreliability? unreliabilityReason;
  final double effectiveThresholdDb;

  const BoundarySnapResult({
    required this.document,
    required this.records,
    required this.skippedBecauseUnreliableProfile,
    required this.unreliabilityReason,
    required this.effectiveThresholdDb,
  });

  int get modifiedLineCount => records.where((r) => r.modified).length;

  int get startSnappedCount =>
      records.where((r) => r.snappedStart != r.originalStart).length;

  int get endSnappedCount =>
      records.where((r) => r.snappedEnd != r.originalEnd).length;

  double get meanAbsStartShiftMs {
    if (records.isEmpty) return 0;
    final sum = records.fold<int>(
      0,
      (acc, r) => acc + r.startDelta.inMilliseconds.abs(),
    );
    return sum / records.length;
  }

  double get meanAbsEndShiftMs {
    if (records.isEmpty) return 0;
    final sum = records.fold<int>(
      0,
      (acc, r) => acc + r.endDelta.inMilliseconds.abs(),
    );
    return sum / records.length;
  }

  double get meanVoicedRatioBefore {
    if (records.isEmpty) return 0;
    return records.fold<double>(0, (a, r) => a + r.voicedRatioBefore) /
        records.length;
  }

  double get meanVoicedRatioAfter {
    if (records.isEmpty) return 0;
    return records.fold<double>(0, (a, r) => a + r.voicedRatioAfter) /
        records.length;
  }

  Map<String, Object?> summaryJson() => {
    'totalLines': records.length,
    'modifiedLines': modifiedLineCount,
    'startSnappedCount': startSnappedCount,
    'endSnappedCount': endSnappedCount,
    'meanAbsStartShiftMs': (meanAbsStartShiftMs * 10).roundToDouble() / 10,
    'meanAbsEndShiftMs': (meanAbsEndShiftMs * 10).roundToDouble() / 10,
    'meanVoicedRatioBefore':
        (meanVoicedRatioBefore * 1000).roundToDouble() / 1000,
    'meanVoicedRatioAfter':
        (meanVoicedRatioAfter * 1000).roundToDouble() / 1000,
    'skippedBecauseUnreliableProfile': skippedBecauseUnreliableProfile,
    'unreliabilityReason': unreliabilityReason?.name,
    'effectiveThresholdDb': (effectiveThresholdDb * 10).roundToDouble() / 10,
  };
}

/// Snaps ASR lyric line start/end timestamps to true vocal energy onsets and
/// offsets using a [VocalEnergyEnvelope] and [VocalActivityProfile].
///
/// Pure domain service: performs zero disk I/O and guarantees non-overlapping
/// output bounds with respect to already-processed preceding lines and upcoming
/// neighbor boundaries.
class VocalEnvelopeBoundarySnapper {
  final BoundarySnapConfig config;

  const VocalEnvelopeBoundarySnapper({
    this.config = const BoundarySnapConfig(),
  });

  /// Snaps every line in [document] against [envelope] and [profile].
  ///
  /// When [profile] is null, it is computed on the fly via
  /// [VocalActivityAnalyzer].
  BoundarySnapResult snapDocument({
    required LyricDocument document,
    required VocalEnergyEnvelope envelope,
    VocalActivityProfile? profile,
  }) {
    final resolvedProfile =
        profile ?? const VocalActivityAnalyzer().analyze(envelope);
    if (document.lines.isEmpty ||
        envelope.frameRms.isEmpty ||
        envelope.frameLength <= Duration.zero) {
      return BoundarySnapResult(
        document: document,
        records: const [],
        skippedBecauseUnreliableProfile: !resolvedProfile.isReliable,
        unreliabilityReason: resolvedProfile.unreliability,
        effectiveThresholdDb: resolvedProfile.thresholdDb,
      );
    }

    if (!resolvedProfile.isReliable &&
        !config.allowFallbackOnUnreliableProfile) {
      return BoundarySnapResult(
        document: document,
        records: [
          for (var i = 0; i < document.lines.length; i++)
            LineBoundarySnapRecord(
              lineIndex: i,
              originalStart: document.lines[i].startTime,
              originalEnd: document.lines[i].endTime,
              snappedStart: document.lines[i].startTime,
              snappedEnd: document.lines[i].endTime,
              startAction: BoundarySnapAction.skippedNoVocalEvidence,
              endAction: BoundarySnapAction.skippedNoVocalEvidence,
              voicedRatioBefore: 0,
              voicedRatioAfter: 0,
              wordsRemapped: false,
            ),
        ],
        skippedBecauseUnreliableProfile: true,
        unreliabilityReason: resolvedProfile.unreliability,
        effectiveThresholdDb: resolvedProfile.thresholdDb,
      );
    }

    final frameDb = [
      for (final rms in envelope.frameRms) VocalActivityAnalyzer.toDb(rms),
    ];
    final smoothedDb = _smooth3(frameDb);
    final effectiveThresholdDb = resolvedProfile.isReliable
        ? resolvedProfile.thresholdDb
        : _fallbackThresholdDb(smoothedDb);

    final frameUs = envelope.frameLength.inMicroseconds;
    final totalDuration = envelope.duration;
    final snappedLines = <LyricLine>[];
    final records = <LineBoundarySnapRecord>[];

    for (var i = 0; i < document.lines.length; i++) {
      final line = document.lines[i];
      final origStart = line.startTime;
      final origEnd = line.endTime > origStart
          ? line.endTime
          : origStart + config.minLineDuration;

      final prevBound = i > 0
          ? snappedLines[i - 1].endTime + config.minInterLineGap
          : Duration.zero;
      final nextStart = i + 1 < document.lines.length
          ? document.lines[i + 1].startTime
          : totalDuration;
      final nextBound = i + 1 < document.lines.length
          ? _maxDuration(
              origStart + config.minLineDuration,
              nextStart - config.minInterLineGap,
            )
          : totalDuration;

      final voicedBefore = _voicedRatio(
        smoothedDb,
        frameUs,
        origStart,
        origEnd,
        effectiveThresholdDb,
      );

      final startOutcome = _snapStart(
        smoothedDb: smoothedDb,
        frameUs: frameUs,
        totalDuration: totalDuration,
        origStart: origStart,
        origEnd: origEnd,
        minAllowedStart: prevBound,
        thresholdDb: effectiveThresholdDb,
      );

      final endOutcome = _snapEnd(
        smoothedDb: smoothedDb,
        frameUs: frameUs,
        totalDuration: totalDuration,
        snappedStart: startOutcome.time,
        origEnd: origEnd,
        maxAllowedEnd: nextBound,
        thresholdDb: effectiveThresholdDb,
      );

      var finalStart = startOutcome.time;
      var finalEnd = endOutcome.time;
      var startAction = startOutcome.action;
      var endAction = endOutcome.action;

      if (finalEnd - finalStart < config.minLineDuration) {
        finalEnd = _minDuration(
          totalDuration,
          finalStart + config.minLineDuration,
        );
        if (finalEnd > nextBound && i + 1 < document.lines.length) {
          finalEnd = nextBound;
          finalStart = _maxDuration(
            prevBound,
            finalEnd - config.minLineDuration,
          );
        }
        if (finalStart == origStart) {
          startAction = BoundarySnapAction.skippedConstrained;
        }
        if (finalEnd == origEnd) {
          endAction = BoundarySnapAction.skippedConstrained;
        }
      }

      if (finalEnd <= finalStart) {
        finalStart = origStart;
        finalEnd = origEnd;
        startAction = BoundarySnapAction.skippedConstrained;
        endAction = BoundarySnapAction.skippedConstrained;
      }

      final voicedAfter = _voicedRatio(
        smoothedDb,
        frameUs,
        finalStart,
        finalEnd,
        effectiveThresholdDb,
      );

      var updatedWords = line.words;
      var wordsRemapped = false;
      if (config.remapWordTimings &&
          line.words.isNotEmpty &&
          (finalStart != origStart || finalEnd != origEnd)) {
        updatedWords = _remapWords(
          words: line.words,
          oldStart: origStart,
          oldEnd: origEnd,
          newStart: finalStart,
          newEnd: finalEnd,
        );
        wordsRemapped = true;
      }

      snappedLines.add(
        line.copyWith(
          startTime: finalStart,
          endTime: finalEnd,
          words: updatedWords,
        ),
      );

      records.add(
        LineBoundarySnapRecord(
          lineIndex: i,
          originalStart: origStart,
          originalEnd: origEnd,
          snappedStart: finalStart,
          snappedEnd: finalEnd,
          startAction: startAction,
          endAction: endAction,
          voicedRatioBefore: voicedBefore,
          voicedRatioAfter: voicedAfter,
          wordsRemapped: wordsRemapped,
        ),
      );
    }

    return BoundarySnapResult(
      document: LyricDocument(
        language: document.language,
        lines: snappedLines,
        globalOffset: document.globalOffset,
        metadata: document.metadata,
      ),
      records: records,
      skippedBecauseUnreliableProfile: false,
      unreliabilityReason: resolvedProfile.unreliability,
      effectiveThresholdDb: effectiveThresholdDb,
    );
  }

  ({Duration time, BoundarySnapAction action}) _snapStart({
    required List<double> smoothedDb,
    required int frameUs,
    required Duration totalDuration,
    required Duration origStart,
    required Duration origEnd,
    required Duration minAllowedStart,
    required double thresholdDb,
  }) {
    final startIdx = _timeToFrame(origStart, frameUs, smoothedDb.length);
    final endIdx = _timeToFrame(origEnd, frameUs, smoothedDb.length);
    if (startIdx >= smoothedDb.length) {
      return (
        time: origStart,
        action: BoundarySnapAction.skippedNoVocalEvidence,
      );
    }

    final onsetThreshold = thresholdDb + config.onsetMarginDb;
    final currentVoiced = smoothedDb[startIdx] >= thresholdDb;

    if (currentVoiced) {
      // Check if singing actually started slightly earlier than origStart.
      final earliestTime = _maxDuration(
        minAllowedStart,
        origStart - config.maxLeadPull,
      );
      final earliestIdx = _timeToFrame(
        earliestTime,
        frameUs,
        smoothedDb.length,
      );
      var scan = startIdx;
      while (scan > earliestIdx && smoothedDb[scan - 1] >= thresholdDb) {
        scan--;
      }
      if (scan < startIdx) {
        final rawOnset = _frameToTime(scan, frameUs);
        final padded = _maxDuration(
          minAllowedStart,
          rawOnset - config.onsetPad,
        );
        if (padded < origStart &&
            origStart - padded >= const Duration(milliseconds: 25)) {
          return (
            time: padded,
            action: BoundarySnapAction.pulledEarlierToOnset,
          );
        }
      }
      return (time: origStart, action: BoundarySnapAction.unchanged);
    }

    // origStart sits in silence: scan forward inside the line to trim leading silence.
    final latestTrimTime = _minDuration(
      origEnd - config.minLineDuration,
      origStart + config.maxStartTrim,
    );
    if (latestTrimTime <= origStart) {
      return (time: origStart, action: BoundarySnapAction.skippedConstrained);
    }
    final latestIdx = math.min(
      endIdx,
      _timeToFrame(latestTrimTime, frameUs, smoothedDb.length),
    );
    int? foundIdx;
    for (var idx = startIdx + 1; idx <= latestIdx; idx++) {
      final isAbove = smoothedDb[idx] >= onsetThreshold;
      final hasRise =
          idx > 0 &&
          (smoothedDb[idx] - smoothedDb[idx - 1]) >= config.onsetSlopeDb;
      if (isAbove || (smoothedDb[idx] >= thresholdDb && hasRise)) {
        // Require at least 2 consecutive voiced frames to ignore transient clicks.
        if (idx + 1 < smoothedDb.length &&
            smoothedDb[idx + 1] >= thresholdDb - 1.5) {
          foundIdx = idx;
          break;
        }
      }
    }

    if (foundIdx == null) {
      return (
        time: origStart,
        action: BoundarySnapAction.skippedNoVocalEvidence,
      );
    }

    final snapped = _clampDuration(
      _frameToTime(foundIdx, frameUs) - config.onsetPad,
      minAllowedStart,
      latestTrimTime,
    );
    if (snapped > origStart &&
        snapped - origStart >= const Duration(milliseconds: 25)) {
      return (
        time: _minDuration(totalDuration, snapped),
        action: BoundarySnapAction.trimmedLeadingSilence,
      );
    }
    return (time: origStart, action: BoundarySnapAction.unchanged);
  }

  ({Duration time, BoundarySnapAction action}) _snapEnd({
    required List<double> smoothedDb,
    required int frameUs,
    required Duration totalDuration,
    required Duration snappedStart,
    required Duration origEnd,
    required Duration maxAllowedEnd,
    required double thresholdDb,
  }) {
    final startIdx = _timeToFrame(snappedStart, frameUs, smoothedDb.length);
    final endIdx = _timeToFrame(origEnd, frameUs, smoothedDb.length);
    if (endIdx <= startIdx || endIdx >= smoothedDb.length) {
      return (time: origEnd, action: BoundarySnapAction.skippedNoVocalEvidence);
    }

    final currentVoiced = smoothedDb[endIdx] >= thresholdDb;

    if (currentVoiced) {
      // Singing is still active at origEnd: extend forward until decay.
      final latestTime = _minDuration(
        _minDuration(totalDuration, maxAllowedEnd),
        origEnd + config.maxTailExtend,
      );
      final latestIdx = _timeToFrame(latestTime, frameUs, smoothedDb.length);
      final maxBridgeFrames = math.max(
        1,
        (config.maxExtendBridgeGap.inMicroseconds / frameUs).round(),
      );

      var lastVoiced = endIdx;
      var silentStreak = 0;
      for (var idx = endIdx + 1; idx <= latestIdx; idx++) {
        if (smoothedDb[idx] >= thresholdDb) {
          lastVoiced = idx;
          silentStreak = 0;
        } else {
          silentStreak++;
          if (silentStreak > maxBridgeFrames) break;
        }
      }

      if (lastVoiced > endIdx) {
        final extended = _clampDuration(
          _frameToTime(lastVoiced + 1, frameUs) + config.offsetPad,
          origEnd,
          latestTime,
        );
        if (extended > origEnd &&
            extended - origEnd >= const Duration(milliseconds: 25)) {
          return (
            time: extended,
            action: BoundarySnapAction.extendedToVocalDecay,
          );
        }
      }
      return (time: origEnd, action: BoundarySnapAction.unchanged);
    }

    // origEnd sits in silence: scan backward to trim dead tail.
    final earliestTrimTime = _maxDuration(
      snappedStart + config.minLineDuration,
      origEnd - config.maxEndTrim,
    );
    if (earliestTrimTime >= origEnd) {
      return (time: origEnd, action: BoundarySnapAction.skippedConstrained);
    }
    final earliestIdx = math.max(
      startIdx,
      _timeToFrame(earliestTrimTime, frameUs, smoothedDb.length),
    );
    int? lastVoiced;
    for (var idx = endIdx - 1; idx >= earliestIdx; idx--) {
      if (smoothedDb[idx] >= thresholdDb) {
        if (idx > 0 && smoothedDb[idx - 1] >= thresholdDb - 1.5) {
          lastVoiced = idx;
          break;
        }
      }
    }

    if (lastVoiced == null) {
      return (time: origEnd, action: BoundarySnapAction.skippedNoVocalEvidence);
    }

    final trimmed = _clampDuration(
      _frameToTime(lastVoiced + 1, frameUs) + config.offsetPad,
      earliestTrimTime,
      origEnd,
    );
    if (trimmed < origEnd &&
        origEnd - trimmed >= const Duration(milliseconds: 25)) {
      return (time: trimmed, action: BoundarySnapAction.trimmedTrailingSilence);
    }
    return (time: origEnd, action: BoundarySnapAction.unchanged);
  }

  List<LyricWordTiming> _remapWords({
    required List<LyricWordTiming> words,
    required Duration oldStart,
    required Duration oldEnd,
    required Duration newStart,
    required Duration newEnd,
  }) {
    final oldSpanUs = (oldEnd - oldStart).inMicroseconds;
    final newSpanUs = (newEnd - newStart).inMicroseconds;
    if (oldSpanUs <= 0 || newSpanUs <= 0) return words;

    final scale = newSpanUs / oldSpanUs;
    final remapped = <LyricWordTiming>[];
    var cursorUs = newStart.inMicroseconds;
    final maxUs = newEnd.inMicroseconds;

    for (final w in words) {
      final relStart = (w.start - oldStart).inMicroseconds;
      final relEnd = (w.end - oldStart).inMicroseconds;
      var mappedStart = newStart.inMicroseconds + (relStart * scale).round();
      var mappedEnd = newStart.inMicroseconds + (relEnd * scale).round();

      mappedStart = mappedStart.clamp(cursorUs, maxUs);
      mappedEnd = mappedEnd.clamp(mappedStart, maxUs);
      cursorUs = mappedEnd;

      remapped.add(
        LyricWordTiming(
          text: w.text,
          start: Duration(microseconds: mappedStart),
          end: Duration(microseconds: mappedEnd),
        ),
      );
    }
    return remapped;
  }

  double _voicedRatio(
    List<double> smoothedDb,
    int frameUs,
    Duration start,
    Duration end,
    double thresholdDb,
  ) {
    if (end <= start || smoothedDb.isEmpty) return 0;
    final from = _timeToFrame(start, frameUs, smoothedDb.length);
    final to = _timeToFrame(end, frameUs, smoothedDb.length);
    if (to <= from) return 0;
    var voiced = 0;
    final total = to - from;
    for (var i = from; i < to; i++) {
      if (smoothedDb[i] >= thresholdDb) voiced++;
    }
    return voiced / total;
  }

  static List<double> _smooth3(List<double> db) {
    if (db.length < 3) return List<double>.of(db);
    final out = List<double>.filled(db.length, 0);
    out[0] = (db[0] * 2 + db[1]) / 3;
    for (var i = 1; i < db.length - 1; i++) {
      out[i] = (db[i - 1] + db[i] * 2 + db[i + 1]) / 4;
    }
    out[db.length - 1] = (db[db.length - 2] + db[db.length - 1] * 2) / 3;
    return out;
  }

  static double _fallbackThresholdDb(List<double> db) {
    final sorted = List<double>.of(db)..sort();
    final p90 =
        sorted[(sorted.length * 0.90).floor().clamp(0, sorted.length - 1)];
    final p20 =
        sorted[(sorted.length * 0.20).floor().clamp(0, sorted.length - 1)];
    return math.max(-55.0, p20 + (p90 - p20) * 0.35);
  }

  static int _timeToFrame(Duration t, int frameUs, int length) {
    if (t <= Duration.zero) return 0;
    return (t.inMicroseconds ~/ frameUs).clamp(0, math.max(0, length - 1));
  }

  static Duration _frameToTime(int frameIndex, int frameUs) =>
      Duration(microseconds: math.max(0, frameIndex) * frameUs);

  static Duration _maxDuration(Duration a, Duration b) => a >= b ? a : b;
  static Duration _minDuration(Duration a, Duration b) => a <= b ? a : b;
  static Duration _clampDuration(Duration v, Duration minV, Duration maxV) {
    if (maxV < minV) return minV;
    if (v < minV) return minV;
    if (v > maxV) return maxV;
    return v;
  }
}
