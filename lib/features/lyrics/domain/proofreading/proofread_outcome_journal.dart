import 'auto_proofread_service.dart';

/// Where one 一键校对 run landed, after search results and user decisions.
///
/// The judgment plan (docs/lyric_proofread_judgment_plan.md) asks for the
/// landing distribution (applied / noMatch / rejected …) before its P1
/// thresholds are tuned; this vocabulary is that measurement. It records
/// counts and states only — never song titles, lyrics or audio.
enum ProofreadRunLanding {
  /// The preview was confirmed and the safe corrections were applied.
  applied,

  /// The noMatch fallback salvage ("仅应用高置信改动") was applied.
  appliedHighConfidenceOnly,

  /// The pass found nothing to change (offline clean-up already clean).
  nothingToDo,

  /// The user cancelled at the fallback or the preview dialog.
  cancelled,

  /// The fallback handed the run to the paste-a-lyric flow instead.
  pasted,

  /// The run threw; the screen showed the P0 failure message.
  error,

  /// Guards returned early: the document changed or the editor closed.
  abandoned,
}

/// One content-free record of a finished 一键校对 run.
class ProofreadRunRecord {
  final DateTime at;
  final ProofreadRunLanding landing;

  /// The search-side status of the run; null when the run never got far
  /// enough to classify (error, abandoned guards).
  final AutoProofreadLyricStatus? status;

  // What the pass changed (or would have changed): sums of line counts.
  final int correctedLines;
  final int insertedLines;
  final int verifiedLines;
  final int cleanedLines;
  final int scriptFixes;
  final int removedLines;
  final int loopFixes;

  /// Grey-zone rows the pass could not settle.
  final int uncertainLines;

  /// P1 batch decision results, when the grey-zone batch ran.
  final int greyAccepted;
  final int greyDropped;

  /// True when the run handed the user to the per-row review.
  final bool openedReferenceReview;

  /// Match evidence numbers of the closest candidate, if any.
  final double? bestDraftCoverage;
  final double? bestReferenceCoverage;

  /// Source names that failed while searching (kinds, not content).
  final List<String> failedSources;

  const ProofreadRunRecord({
    required this.at,
    required this.landing,
    required this.status,
    this.correctedLines = 0,
    this.insertedLines = 0,
    this.verifiedLines = 0,
    this.cleanedLines = 0,
    this.scriptFixes = 0,
    this.removedLines = 0,
    this.loopFixes = 0,
    this.uncertainLines = 0,
    this.greyAccepted = 0,
    this.greyDropped = 0,
    this.openedReferenceReview = false,
    this.bestDraftCoverage,
    this.bestReferenceCoverage,
    this.failedSources = const [],
  });

  Map<String, Object?> toJson() => {
    'at': at.toUtc().toIso8601String(),
    'landing': landing.name,
    if (status != null) 'status': status!.name,
    'correctedLines': correctedLines,
    'insertedLines': insertedLines,
    'verifiedLines': verifiedLines,
    'cleanedLines': cleanedLines,
    'scriptFixes': scriptFixes,
    'removedLines': removedLines,
    'loopFixes': loopFixes,
    'uncertainLines': uncertainLines,
    'greyAccepted': greyAccepted,
    'greyDropped': greyDropped,
    'openedReferenceReview': openedReferenceReview,
    if (bestDraftCoverage != null) 'bestDraftCoverage': bestDraftCoverage,
    if (bestReferenceCoverage != null)
      'bestReferenceCoverage': bestReferenceCoverage,
    'failedSources': failedSources,
  };

  static ProofreadRunRecord? tryParse(Object? raw) {
    if (raw is! Map ||
        raw['at'] is! String ||
        raw['landing'] is! String ||
        (raw['status'] != null && raw['status'] is! String) ||
        raw['openedReferenceReview'] is! bool ||
        raw['failedSources'] is! List)
      return null;
    final at = DateTime.tryParse(raw['at'] as String);
    if (at == null || !at.isUtc) return null;
    final landing = ProofreadRunLanding.values.asNameMap()[raw['landing']];
    if (landing == null) return null;
    AutoProofreadLyricStatus? status;
    if (raw['status'] != null) {
      status = AutoProofreadLyricStatus.values.asNameMap()[raw['status']];
      if (status == null) return null;
    }
    const countKeys = [
      'correctedLines',
      'insertedLines',
      'verifiedLines',
      'cleanedLines',
      'scriptFixes',
      'removedLines',
      'loopFixes',
      'uncertainLines',
      'greyAccepted',
      'greyDropped',
    ];
    final counts = <String, int>{};
    for (final key in countKeys) {
      final value = raw[key];
      if (value is! int || value < 0) return null;
      counts[key] = value;
    }
    double? readRatio(String key) {
      final value = raw[key];
      if (value == null) return null;
      if (value is! num) return null;
      final ratio = value.toDouble();
      if (ratio.isNaN || ratio < 0) return null;
      return ratio;
    }

    final failedSources = <String>[];
    for (final item in raw['failedSources'] as List) {
      if (item is! String || item.trim().isEmpty) return null;
      failedSources.add(item);
    }
    return ProofreadRunRecord(
      at: at,
      landing: landing,
      status: status,
      correctedLines: counts['correctedLines']!,
      insertedLines: counts['insertedLines']!,
      verifiedLines: counts['verifiedLines']!,
      cleanedLines: counts['cleanedLines']!,
      scriptFixes: counts['scriptFixes']!,
      removedLines: counts['removedLines']!,
      loopFixes: counts['loopFixes']!,
      uncertainLines: counts['uncertainLines']!,
      greyAccepted: counts['greyAccepted']!,
      greyDropped: counts['greyDropped']!,
      openedReferenceReview: raw['openedReferenceReview'] as bool,
      bestDraftCoverage: readRatio('bestDraftCoverage'),
      bestReferenceCoverage: readRatio('bestReferenceCoverage'),
      failedSources: List.unmodifiable(failedSources),
    );
  }
}

/// Bounded journal of finished 一键校对 runs (content-free).
abstract interface class ProofreadOutcomeJournal {
  /// Appends one record; never throws at the call site (fail-closed store).
  Future<void> record(ProofreadRunRecord record);

  /// Saved records, newest first.
  Future<List<ProofreadRunRecord>> loadRecent();
}

/// Aggregated landing distribution and change totals over a run history.
class ProofreadOutcomeStats {
  final int totalRuns;
  final Map<ProofreadRunLanding, int> landings;
  final Map<AutoProofreadLyricStatus, int> statuses;
  final int correctedLines;
  final int insertedLines;
  final int verifiedLines;
  final int cleanedLines;
  final int scriptFixes;
  final int removedLines;
  final int loopFixes;
  final int uncertainLines;
  final int greyAccepted;
  final int greyDropped;
  final int runsWithSourceFailures;

  final List<ProofreadRunRecord> _records;

  const ProofreadOutcomeStats({
    required this.totalRuns,
    required this.landings,
    required this.statuses,
    required this.correctedLines,
    required this.insertedLines,
    required this.verifiedLines,
    required this.cleanedLines,
    required this.scriptFixes,
    required this.removedLines,
    required this.loopFixes,
    required this.uncertainLines,
    required this.greyAccepted,
    required this.greyDropped,
    required this.runsWithSourceFailures,
    List<ProofreadRunRecord> records = const [],
  }) : _records = records;

  factory ProofreadOutcomeStats.fromRecords(List<ProofreadRunRecord> records) {
    final landings = {for (final value in ProofreadRunLanding.values) value: 0};
    final statuses = {
      for (final value in AutoProofreadLyricStatus.values) value: 0,
    };
    var correctedLines = 0;
    var insertedLines = 0;
    var verifiedLines = 0;
    var cleanedLines = 0;
    var scriptFixes = 0;
    var removedLines = 0;
    var loopFixes = 0;
    var uncertainLines = 0;
    var greyAccepted = 0;
    var greyDropped = 0;
    var runsWithSourceFailures = 0;
    for (final record in records) {
      landings[record.landing] = (landings[record.landing] ?? 0) + 1;
      final status = record.status;
      if (status != null) statuses[status] = (statuses[status] ?? 0) + 1;
      correctedLines += record.correctedLines;
      insertedLines += record.insertedLines;
      verifiedLines += record.verifiedLines;
      cleanedLines += record.cleanedLines;
      scriptFixes += record.scriptFixes;
      removedLines += record.removedLines;
      loopFixes += record.loopFixes;
      uncertainLines += record.uncertainLines;
      greyAccepted += record.greyAccepted;
      greyDropped += record.greyDropped;
      if (record.failedSources.isNotEmpty) runsWithSourceFailures += 1;
    }
    return ProofreadOutcomeStats(
      totalRuns: records.length,
      landings: Map.unmodifiable(landings),
      statuses: Map.unmodifiable(statuses),
      correctedLines: correctedLines,
      insertedLines: insertedLines,
      verifiedLines: verifiedLines,
      cleanedLines: cleanedLines,
      scriptFixes: scriptFixes,
      removedLines: removedLines,
      loopFixes: loopFixes,
      uncertainLines: uncertainLines,
      greyAccepted: greyAccepted,
      greyDropped: greyDropped,
      runsWithSourceFailures: runsWithSourceFailures,
      records: records,
    );
  }

  /// Which sources failed most across the history: name to failed runs.
  /// Sorted by count, so the first entry is the weakest link.
  Map<String, int> sourceFailureCounts() {
    final counts = <String, int>{};
    for (final record in _records) {
      for (final source in record.failedSources) {
        counts[source] = (counts[source] ?? 0) + 1;
      }
    }
    final sorted = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return Map.unmodifiable({
      for (final entry in sorted) entry.key: entry.value,
    });
  }

  /// Runs that finished with something applied.
  int get appliedRuns =>
      (landings[ProofreadRunLanding.applied] ?? 0) +
      (landings[ProofreadRunLanding.appliedHighConfidenceOnly] ?? 0);

  /// Of all runs, how many applied changes. Null on an empty history.
  double? get appliedRate => totalRuns == 0 ? null : appliedRuns / totalRuns;

  /// Of the grey-zone batch decisions, how many suggestions were accepted.
  /// Null when nothing was ever proposed.
  double? get greyAcceptRate {
    final decided = greyAccepted + greyDropped;
    return decided == 0 ? null : greyAccepted / decided;
  }

  /// One honest verdict line for the judgment plan: what the distribution
  /// says so far, before any threshold is tuned.
  String get headline {
    if (totalRuns == 0) return '还没有一键校对的记录。';
    final rate = appliedRate ?? 0;
    final level = rate >= 0.6
        ? '多数轮次能落上'
        : rate >= 0.3
        ? '约三到六成能落上'
        : '多数轮次落空';
    return '共 $totalRuns 轮，$level（应用 $appliedRuns 轮）；'
        '来源失败 $runsWithSourceFailures 轮。';
  }
}
