import '../../../project/domain/models/lyric_document.dart';
import '../online/online_lyric_candidate.dart';
import '../online/online_lyric_matcher.dart';
import '../online/online_lyric_query.dart';
import 'one_click_proofread_suggestions.dart';
import 'one_click_proofread_use_case.dart';
import 'proofread_suggestion_batch_applier.dart';

/// Why 一键校对 ran without an online lyric.
enum AutoProofreadLyricStatus {
  /// A lyric matched the recording and corrected the draft.
  applied,

  /// Online search is not configured (tests, or turned off).
  searchUnavailable,

  /// The project has no usable song title to search for.
  noTitle,

  /// Every lyric site failed: usually no network.
  offline,

  /// The sites answered, but with no lyric for this title.
  notFound,

  /// Lyrics were found, but none matched what was recognised (another song
  /// with the same title, or a recording too different to trust).
  noMatch,

  /// A lyric matched, but applying it would have broken the timeline.
  rejected,
}

/// Everything one 一键校对 run found and did.
class AutoProofreadOutcome {
  final OneClickProofreadResult result;
  final AutoProofreadLyricStatus lyricStatus;
  final OnlineLyricQuery query;

  /// The best candidate, matched or not; shown when nothing was applied so
  /// the user can see what was considered.
  final OnlineLyricMatch? bestCandidate;

  /// Sites that failed, with a short reason.
  final Map<OnlineLyricSourceKind, String> failures;

  const AutoProofreadOutcome({
    required this.result,
    required this.lyricStatus,
    required this.query,
    this.bestCandidate,
    this.failures = const {},
  });

  bool get usedOnlineLyric => lyricStatus == AutoProofreadLyricStatus.applied;
}

/// 一键校对: find the song's lyric online, judge it against the draft, then
/// apply every safe correction in one pass ([OneClickProofreadUseCase]).
///
/// Without a network or a matching lyric the clean-up steps still run, so
/// the button always does something useful.
class AutoProofreadService {
  final OnlineLyricSearchService? search;
  final OnlineLyricMatcher matcher;
  final OneClickProofreadUseCase useCase;

  const AutoProofreadService({
    required this.search,
    required this.matcher,
    this.useCase = const OneClickProofreadUseCase(),
  });

  /// Whether a lyric can be searched for at all.
  bool get canSearch => search != null;

  /// The search derived from the project's name, artist and audio length.
  static OnlineLyricQuery queryFor({
    required String projectName,
    String? artist,
    Duration? audioDuration,
  }) => OnlineLyricQuery.fromProject(
    name: projectName,
    artist: artist,
    duration: audioDuration,
  );

  /// Searches every source for [query] and judges the results against
  /// [draft].
  Future<
    ({
      AutoProofreadLyricStatus status,
      OnlineLyricMatch? best,
      Map<OnlineLyricSourceKind, String> failures,
    })
  >
  findLyric({
    required LyricDocument draft,
    required OnlineLyricQuery query,
  }) async {
    const noFailures = <OnlineLyricSourceKind, String>{};
    final searchService = search;
    if (searchService == null) {
      return (
        status: AutoProofreadLyricStatus.searchUnavailable,
        best: null,
        failures: noFailures,
      );
    }
    if (!query.isSearchable) {
      return (
        status: AutoProofreadLyricStatus.noTitle,
        best: null,
        failures: noFailures,
      );
    }
    final found = await searchService.search(query);
    if (found.allSourcesFailed) {
      return (
        status: AutoProofreadLyricStatus.offline,
        best: null,
        failures: found.failures,
      );
    }
    final ranked = matcher.rank(
      draft: draft,
      candidates: found.candidates,
      query: query,
    );
    if (ranked.isEmpty) {
      return (
        status: AutoProofreadLyricStatus.notFound,
        best: null,
        failures: found.failures,
      );
    }
    final best = ranked.first;
    return (
      status: best.accepted
          ? AutoProofreadLyricStatus.applied
          : AutoProofreadLyricStatus.noMatch,
      best: best,
      failures: found.failures,
    );
  }

  Future<AutoProofreadOutcome> run({
    required LyricDocument draft,
    required OnlineLyricQuery query,
    Set<int> protectedIndices = const {},
    required DateTime appliedAt,
  }) async {
    final lyric = await findLyric(draft: draft, query: query);
    final reference = lyric.status == AutoProofreadLyricStatus.applied
        ? lyric.best
        : null;
    final result = useCase.build(
      draft: draft,
      reference: reference,
      protectedIndices: protectedIndices,
      audioDuration: query.duration,
      appliedAt: appliedAt,
    );
    return AutoProofreadOutcome(
      result: result,
      lyricStatus: result.referenceRejected
          ? AutoProofreadLyricStatus.rejected
          : lyric.status,
      query: query,
      bestCandidate: lyric.best,
      failures: lyric.failures,
    );
  }

  /// The fallback path of 一键校对: [best] failed the coverage gate, but the
  /// user chose to keep whatever it proves confidently. Rows it matches
  /// above the auto-replace threshold are corrected, nothing is inserted,
  /// and the result keeps the noMatch status so the summaries say so.
  AutoProofreadOutcome applyHighConfidenceOnly({
    required LyricDocument draft,
    required OnlineLyricQuery query,
    required OnlineLyricMatch best,
    Set<int> protectedIndices = const {},
    required DateTime appliedAt,
    Map<OnlineLyricSourceKind, String> failures = const {},
  }) {
    final result = useCase.build(
      draft: draft,
      reference: best,
      protectedIndices: protectedIndices,
      audioDuration: query.duration,
      appliedAt: appliedAt,
      highConfidenceOnly: true,
    );
    return AutoProofreadOutcome(
      result: result,
      lyricStatus: result.referenceRejected
          ? AutoProofreadLyricStatus.rejected
          : AutoProofreadLyricStatus.noMatch,
      query: query,
      bestCandidate: best,
      failures: failures,
    );
  }

  /// The batch-decision follow-up of 一键校对 (P1 of the judgment plan),
  /// batch-screen adoption of the shared propose/apply primitives (D-095):
  /// the user accepted some grey-zone suggestions; they compile into
  /// `ProofreadRowDecision`s and land through `ProofreadProposalApplier` —
  /// the same apply path an MCP agent's decisions take. One undo restores
  /// both passes ([backupBase] is the pre-proofread document).
  ProofreadSuggestionApplyResult applySuggestionBatch({
    required LyricDocument draft,
    required LyricDocument? backupBase,
    required ProofreadSuggestionBatch batch,
    required Set<String> acceptedKeys,
    Set<String> manualLineIds = const {},
    required DateTime appliedAt,
    String? evidence,
  }) {
    return const ProofreadSuggestionBatchApplier().apply(
      draft: draft,
      backupBase: backupBase,
      batch: batch,
      acceptedKeys: acceptedKeys,
      manualLineIds: manualLineIds,
      appliedAt: appliedAt,
      evidence: evidence,
    );
  }
}
