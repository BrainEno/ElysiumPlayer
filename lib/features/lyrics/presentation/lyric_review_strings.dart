import '../domain/proofreading/forced_alignment_language.dart';
import '../domain/proofreading/proofread_result.dart';
import '../domain/proofreading/proofread_review_proposal.dart';
import '../domain/proofreading/project_proofread_evidence.dart';
import '../domain/proofreading/reference_forced_alignment_planner.dart';
import '../domain/proofreading/reference_alignment_audio_guard.dart';
import '../domain/proofreading/reference_alignment_timing_applier.dart';
import '../domain/proofreading/reference_timing_audition_planner.dart';
import 'controllers/reference_timing_audition_coordinator.dart';
import '../domain/proofreading/proofread_strategy_selector.dart';
import '../domain/models/lyric_review_queue.dart';
import '../domain/services/lyric_review_priority_service.dart';

/// Centralised user-visible strings for lyric review and line audition.
abstract final class LyricReviewStrings {
  static const String auditionPlayTooltip = '播放/继续本行试听';
  static const String auditionPauseTooltip = '暂停本行试听';
  static const String auditionInvalidStart = '这一行的有效开始时间或结束时间无效，无法试听。';
  static const String auditionErrorPrefix = '无法试听当前歌词行：';
  static const String auditionLineUnavailable = '当前歌词行或工程音频不可用，无法试听。';
  static const String loopCurrentLineLabel = '循环本行';
  static const String loopCurrentLineHelp =
      '打开后，本行播放到结束时间会回到试听起点；没有有效结束时间的行无法自动循环。';
  static const String loopCurrentLineEnabled = '已开启循环本行';
  static const String loopCurrentLineDisabled = '已关闭循环本行';
  static const String droppedReferenceItemReason = '未找到可靠参考匹配；默认排除，可勾选恢复';

  static String referenceReason(LyricProofreadReferenceReason reason) {
    return switch (reason) {
      LyricProofreadReferenceReason.lowConfidenceAlignment => '对齐置信度低',
      LyricProofreadReferenceReason.ambiguousAlignment => '对齐存在歧义',
      LyricProofreadReferenceReason.structuralMismatch => '行结构不匹配',
      LyricProofreadReferenceReason.referenceTimestamp => '参考时间戳',
      LyricProofreadReferenceReason.mappedAsrTiming => '沿用 ASR 时间',
      LyricProofreadReferenceReason.interpolatedTiming => '插值时间需复核',
      LyricProofreadReferenceReason.estimatedTailTiming => '尾部估算时间需复核',
      LyricProofreadReferenceReason.timelineAdjusted => '时间轴已调整，需复核',
      LyricProofreadReferenceReason.protectedLine => '手动编辑保护',
      LyricProofreadReferenceReason.referenceImportWarning => '参考输入含警告',
    };
  }

  static String proofreadReason(ProofreadReason reason) {
    return switch (reason) {
      ProofreadReason.asrAgreement => 'ASR 一致',
      ProofreadReason.asrDisagreement => 'ASR 不一致',
      ProofreadReason.asrComparisonUnavailable => '缺少可比较的歌词文本',
      ProofreadReason.lowConfidence => '置信度低',
      ProofreadReason.referenceCorrection => '参考文本纠正',
      ProofreadReason.ambiguousAlignment => '对齐存在歧义',
      ProofreadReason.structuralMismatch => '行结构不匹配',
      ProofreadReason.repeatedSegment => '疑似重复片段',
      ProofreadReason.suspectedHallucination => '疑似未演唱内容',
      ProofreadReason.missingReferenceLine => '参考歌词缺行',
      ProofreadReason.interpolatedTiming => '插值时间需复核',
      ProofreadReason.estimatedTiming => '估算时间需复核',
      ProofreadReason.timingAdjusted => '时间轴已调整',
      ProofreadReason.timingConflict => '时间轴冲突',
      ProofreadReason.protectedLine => '手动编辑保护',
      ProofreadReason.importWarning => '导入含警告',
      ProofreadReason.noTimingEvidence => '缺乏时间证据',
      ProofreadReason.lineBreakSplit => '本行疑似被错误合并，建议按停顿拆为两行',
      ProofreadReason.fragmentMerge => '与相邻行间隔很短，建议合并为一行',
    };
  }

  static String alignmentHint(
    LyricProofreadAlignmentHint hint, {
    required int wordCount,
  }) {
    return switch (hint) {
      LyricProofreadAlignmentHint.wordTimingAvailable => '词级对齐 $wordCount 词',
      LyricProofreadAlignmentHint.wordTimingMissing => '缺少词级对齐证据',
    };
  }

  static String projectEvidenceUnavailable(
    ProjectProofreadEvidenceStatus status,
  ) => switch (status) {
    ProjectProofreadEvidenceStatus.available => '工程证据可用。',
    ProjectProofreadEvidenceStatus.chunkAuditOnly => '分片原始快照仅供只读审阅。',
    ProjectProofreadEvidenceStatus.auditOnly => '原始双引擎快照仅供查看，不能用于当前歌词的独立一致性判断。',
    ProjectProofreadEvidenceStatus.projectChanged => '工程已在其他位置更新，请刷新后重试。',
    ProjectProofreadEvidenceStatus.missingEvidence =>
      '工程没有完整的独立双引擎快照；可改为粘贴第二份转写稿。',
    ProjectProofreadEvidenceStatus.invalidEvidence =>
      '工程中的独立转写快照无效或不支持；可改为粘贴第二份转写稿。',
    ProjectProofreadEvidenceStatus.unverifiedAudio =>
      '快照缺少音频校验信息，不能自动复用；可改为粘贴第二份转写稿。',
    ProjectProofreadEvidenceStatus.audioUnavailable => '识别音频不可读取，无法验证工程快照。',
    ProjectProofreadEvidenceStatus.audioChanged => '识别音频与快照不一致，不能复用工程证据。',
    ProjectProofreadEvidenceStatus.audioSelectionChanged =>
      '校验期间工程识别音源发生变化，请重试。',
    ProjectProofreadEvidenceStatus.draftChanged =>
      '当前歌词与独立主引擎原稿不完全一致，不能把第二稿作为独立共识；可改用手动复核。',
    ProjectProofreadEvidenceStatus.unsupportedOffsets =>
      '歌词或转写快照带有偏移，暂不能安全比较工程证据。',
  };

  /// Reference timing is separate from the editable proposal and is never applied.
  static String referenceAlignmentSummary(ReferenceForcedAlignmentPlan plan) {
    final detail = switch (plan.status) {
      ReferenceForcedAlignmentStatus.ready =>
        '已生成 ${plan.proposals.length} 行参考文本对齐证据。仅显式勾选的行可采纳；对齐结果不保证准确。',
      ReferenceForcedAlignmentStatus.noUsableLyrics => '参考歌词没有可用于对齐的行。',
      ReferenceForcedAlignmentStatus.invalidReference => '参考歌词格式不适合对齐。',
      ReferenceForcedAlignmentStatus.referenceLimitExceeded => '参考歌词超过对齐安全限制。',
      ReferenceForcedAlignmentStatus.invalidAudio => '音频、语言或时长不可用于对齐。',
      ReferenceForcedAlignmentStatus.alignmentUnavailable =>
        'ForcedAligner 不可用或运行失败。',
      ReferenceForcedAlignmentStatus.spanLimitExceeded => '对齐响应超过安全限制。',
      ReferenceForcedAlignmentStatus.invalidSpan => '对齐响应包含无效、重叠或超出音频范围的片段。',
      ReferenceForcedAlignmentStatus.textMismatch => '对齐片段与参考歌词不匹配或跨行。',
      ReferenceForcedAlignmentStatus.incompleteAlignment => '对齐结果不完整。',
      ReferenceForcedAlignmentStatus.extraSpans => '对齐结果包含多余片段。',
    };
    if (plan.isReady) return detail;
    final location = [
      if (plan.referenceIndex != null) '参考第 ${plan.referenceIndex! + 1} 行',
      if (plan.spanIndex != null) '片段位置 ${plan.spanIndex! + 1}',
    ].join('，');
    return '参考文本 ForcedAligner 未生成时间证据：$detail${location.isEmpty ? '' : '（$location）'} 已保留普通参考校对提案。';
  }

  static String referenceAlignmentAudioStatus(
    ReferenceAlignmentAudioStatus status,
  ) => switch (status) {
    ReferenceAlignmentAudioStatus.matches => '音源已通过时点校验；这不是文件锁，也不保证对齐准确。',
    ReferenceAlignmentAudioStatus.projectChanged => '工程在校对期间发生变化，请刷新后重试。',
    ReferenceAlignmentAudioStatus.audioSelectionChanged => '工程对齐音源已变更，请重新生成。',
    ReferenceAlignmentAudioStatus.audioChanged => '对齐音频内容已变化，请重新生成。',
    ReferenceAlignmentAudioStatus.audioUnavailable => '无法读取对齐音频，请检查音源后重试。',
  };

  static String referenceTimingApplyFailure(
    ReferenceTimingApplyFailure reason,
  ) => switch (reason) {
    ReferenceTimingApplyFailure.wrongStrategy => '当前策略不支持采纳参考对齐时间。',
    ReferenceTimingApplyFailure.unknownSelection ||
    ReferenceTimingApplyFailure.duplicateProposal ||
    ReferenceTimingApplyFailure.ambiguousLineIdentity => '复核行无法安全对应，请重新生成提案。',
    ReferenceTimingApplyFailure.missingEvidence => '所选行缺少对齐证据，请重新生成提案。',
    ReferenceTimingApplyFailure.protectedLine => '受保护行不能采纳对齐时间。',
    ReferenceTimingApplyFailure.unacceptedInsertion => '请先采纳新增参考行，再采纳其时间。',
    ReferenceTimingApplyFailure.textMismatch => '实际保留的歌词与对齐文本不同，请先采纳对应参考文字。',
    ReferenceTimingApplyFailure.offsetChanged =>
      '普通提案会重置整体偏移并影响其他行，无法安全应用；请先调整整体偏移。',
    ReferenceTimingApplyFailure.negativeStoredTime => '整体偏移使该行的存储时间为负；请先调整偏移。',
    ReferenceTimingApplyFailure.invalidInterval => '对齐时间范围无效，请重新生成。',
  };

  static String referenceTimingPreviewFailure(
    ReferenceTimingPreviewResult result,
  ) {
    switch (result.status) {
      case ReferenceTimingPreviewStatus.busy:
        return '正在检查另一段试听，请稍候。';
      case ReferenceTimingPreviewStatus.closed:
        return '复核页面已关闭。';
      case ReferenceTimingPreviewStatus.staleEditor:
        return '歌词已变化，请重新生成对齐证据。';
      case ReferenceTimingPreviewStatus.audioCheckFailed:
        return result.audioStatus == null
            ? '音源校验失败。'
            : referenceAlignmentAudioStatus(result.audioStatus!);
      case ReferenceTimingPreviewStatus.invalidPlayback:
        return switch (result.playbackFailure) {
          ReferenceTimingAuditionFailure.wrongProject =>
            '播放器未加载当前工程；请关闭复核并先加载工程音频。',
          ReferenceTimingAuditionFailure.remoteSource =>
            '当前是远程音源，请切换到对齐使用的本地音源。',
          ReferenceTimingAuditionFailure.sourceLoading => '播放器正在加载音源，请稍候重试。',
          ReferenceTimingAuditionFailure.sourceUnavailable =>
            '无法确认播放器当前音源，请先加载对齐使用的音频。',
          ReferenceTimingAuditionFailure.wrongAudio =>
            '播放器音源与对齐音源不同；请关闭复核并切换至对应音源。',
          ReferenceTimingAuditionFailure.invalidEvidence => '参考对齐时间无效。',
          ReferenceTimingAuditionFailure.beyondAudioDuration =>
            '参考对齐时间超出当前音频时长。',
          null => '无法验证当前播放音源。',
        };
      case ReferenceTimingPreviewStatus.playbackFailed:
        return result.error ?? '播放器无法开始试听。';
      case ReferenceTimingPreviewStatus.started:
      case ReferenceTimingPreviewStatus.resumed:
      case ReferenceTimingPreviewStatus.paused:
        return '';
    }
  }

  static const forcedAlignmentBusy = '识别资源正忙，请等待其他任务结束后重试。';

  static String forcedAlignmentLanguageError(
    ForcedAlignmentLanguageResolutionException error,
  ) => '无法从工程语言“${error.language}”确定 ForcedAligner 语言；请将工程语言设为中文、英文或日文。';

  static String proofreadExplanation(LyricProofreadExplanation explanation) {
    return switch (explanation.code) {
      LyricProofreadExplanationCode.automaticReferenceCoverage =>
        '自动策略计算参考文本覆盖率 '
            '${explanation.referenceCoveragePercent!}%。',
      LyricProofreadExplanationCode.referenceFirstGuidance =>
        '参考优先会以参考行组织提案；低置信、歧义、插值时间和结构差异保持琥珀色。',
      LyricProofreadExplanationCode.referenceAlignmentBudgetExceeded =>
        '词级对齐达到计算预算上限，覆盖率不能作为完整证据。',
      LyricProofreadExplanationCode.referenceInputWarnings =>
        '参考输入包含 ${explanation.referenceWarningCount!} 条冲突或警告，相关行会要求复核。',
      LyricProofreadExplanationCode.secondaryTranscriptIgnoredByReference =>
        '本次选择了参考歌词优先，第二份 ASR 转写稿未参与本次复核。',
      LyricProofreadExplanationCode.referenceIgnoredByAsr =>
        '本次 ASR 优先未用参考歌词替换草稿文字或时间；在自动策略中仅用于覆盖率判断。',
      LyricProofreadExplanationCode.automaticFallbackToAsr =>
        '自动策略因参考文本覆盖率低于 25% 而退回 ASR 优先。',
      LyricProofreadExplanationCode.missingSecondaryTranscript =>
        '未提供第二份 ASR 转写稿，因此只标记当前草稿风险。',
      LyricProofreadExplanationCode.secondaryTranscriptEvidence =>
        '已将第二份带时间戳的转写稿作为独立证据；文本分歧仍需逐行复核。',
      LyricProofreadExplanationCode.asrFirstConservativeTiming =>
        'ASR 优先阶段不会猜测新时间或改写现有歌词；没有可证明的变更时，应用按钮会保持禁用。',
      LyricProofreadExplanationCode.forcedAlignmentEvidenceAvailable =>
        'ForcedAligner 已提供词级时间证据；这些证据仅供复核，不会直接写入歌词时间戳。',
      LyricProofreadExplanationCode.forcedAlignmentUnavailable =>
        'ForcedAligner 强制对齐不可用；已保留现有歌词文字和时间戳，请手动复核时间。',
      LyricProofreadExplanationCode.forcedAlignmentDiagnosticsMissing =>
        'ForcedAligner 强制对齐已完成，但未返回逐行诊断；请手动复核时间。',
    };
  }

  static String proofreadExplanations(
    Iterable<LyricProofreadExplanation> explanations,
  ) => explanations.map(proofreadExplanation).join(' ');

  static String proofreadSummary(LyricProofreadReviewSummary summary) {
    final strategyLabel = switch (summary.effectiveStrategy) {
      LyricSourceStrategy.referenceFirst => '参考歌词优先',
      LyricSourceStrategy.asrFirst => '识别结果优先',
      LyricSourceStrategy.auto => '自动选择',
    };
    return [
      '策略：$strategyLabel',
      if (summary.referenceCoverage != null)
        '参考覆盖率 ${(summary.referenceCoverage! * 100).round()}%',
      '绿色 ${summary.greenCount}',
      '琥珀色 ${summary.amberCount}',
      '受保护 ${summary.lockedCount}',
      '灰色 ${summary.droppedCount}',
    ].join(' · ');
  }

  static String priorityReason(LyricReviewPriorityReason reason) {
    return switch (reason.code) {
      LyricReviewPriorityReasonCode.emptyLyrics => '歌词为空',
      LyricReviewPriorityReasonCode.confidenceExtremelyLow =>
        '识别置信度极低（${reason.confidence!}）',
      LyricReviewPriorityReasonCode.confidenceVeryLow =>
        '识别置信度很低（${reason.confidence!}）',
      LyricReviewPriorityReasonCode.confidenceLow =>
        '识别置信度偏低（${reason.confidence!}）',
      LyricReviewPriorityReasonCode.confidenceBelowThreshold =>
        '识别置信度低于复核阈值（${reason.confidence!}）',
      LyricReviewPriorityReasonCode.enginesDifferGreatly => '双引擎结果差异很大',
      LyricReviewPriorityReasonCode.enginesDifferClearly => '双引擎结果存在明显分歧',
      LyricReviewPriorityReasonCode.enginesHaveDifferentCandidates =>
        '双引擎存在不同候选',
      LyricReviewPriorityReasonCode.secondaryOnlySuggestion =>
        '仅备用引擎识别到这一行，建议试听后决定是否补入',
      LyricReviewPriorityReasonCode.vocalGapFillInserted =>
        '识别时按人声自动补上的漏句，建议试听确认',
      LyricReviewPriorityReasonCode.repeatedWords => '出现连续重复词，建议确认是否为识别重复',
      LyricReviewPriorityReasonCode.unusuallyLongText => '单行文本异常偏长，可能包含多句歌词',
      LyricReviewPriorityReasonCode.longTextWithShortInterval =>
        '歌词文本较长但显示区间极短',
      LyricReviewPriorityReasonCode.intervalOverTwentySeconds =>
        '单行持续时间超过 20 秒',
      LyricReviewPriorityReasonCode.negativeStart => '开始时间为负',
      LyricReviewPriorityReasonCode.negativeEffectiveStart => '叠加全局偏移后开始时间为负',
      LyricReviewPriorityReasonCode.invalidTimeInterval => '歌词时间区间无效',
      LyricReviewPriorityReasonCode.nonMonotonicStart => '歌词顺序与时间顺序不一致',
      LyricReviewPriorityReasonCode.duplicateStart => '与上一行开始时间重复',
      LyricReviewPriorityReasonCode.overlapsPrevious => '与上一行时间重叠',
      LyricReviewPriorityReasonCode.overlapsNext => '与下一行时间重叠',
      LyricReviewPriorityReasonCode.extremelyShortGap => '与下一行之间的间隔极短',
      LyricReviewPriorityReasonCode.startBeyondAudio => '开始时间超出音频长度',
      LyricReviewPriorityReasonCode.endBeyondAudio => '结束时间超出音频长度',
    };
  }
}

/// The words of the single 建议复核 filter and its row badges (D-068).
///
/// The editor used to offer 全部 / 待复核 / 低置信度 in a menu, print `优先 52`
/// on each queued row, and explain the queue in three different tooltips. One
/// filter and two plain tiers replace all of that: the reasons that used to be
/// a separate filter (a low engine score) are now one line of the summary.
abstract final class LyricSuggestedReviewStrings {
  static const String label = '建议复核';

  /// The filter chip, e.g. `建议复核 5`.
  static String chip(int count) => '$label $count';

  static String urgency(LyricReviewUrgency urgency) => switch (urgency) {
    LyricReviewUrgency.mustCheck => '必看',
    LyricReviewUrgency.worthCheck => '留意',
  };

  static String reasonKind(LyricReviewReasonKind kind) => switch (kind) {
    LyricReviewReasonKind.emptyText => '空歌词',
    LyricReviewReasonKind.timing => '时间轴异常',
    LyricReviewReasonKind.enginesDisagree => '双引擎分歧',
    LyricReviewReasonKind.lowConfidence => '置信度低',
    LyricReviewReasonKind.insertedLine => '补入的行',
    LyricReviewReasonKind.suspiciousText => '文本可疑',
  };

  /// `12（必看 5）`, or just `12` when nothing is 必看 (D-069).
  static String countWithMustCheck(int pending, int mustCheck) =>
      mustCheck > 0 ? '$pending（${mustCheckLabel(mustCheck)}）' : '$pending';

  /// `必看 5`.
  static String mustCheckLabel(int count) =>
      '${urgency(LyricReviewUrgency.mustCheck)} $count';

  /// `必看 2 · 留意 3`, leaving out an empty tier.
  static String tiers(LyricReviewQueue queue) => [
    if (queue.mustCheckCount > 0)
      '${urgency(LyricReviewUrgency.mustCheck)} ${queue.mustCheckCount}',
    if (queue.worthCheckCount > 0)
      '${urgency(LyricReviewUrgency.worthCheck)} ${queue.worthCheckCount}',
  ].join(' · ');

  /// `主要原因：双引擎分歧 3、时间轴异常 2、置信度低 1`, the [limit] most
  /// common kinds; null for an empty queue.
  static String? mainReasons(LyricReviewQueue queue, {int limit = 3}) {
    final counts = queue.reasonKindCounts.take(limit).toList();
    if (counts.isEmpty) return null;
    final parts = [
      for (final entry in counts) '${reasonKind(entry.kind)} ${entry.count}',
    ];
    return '主要原因：${parts.join('、')}';
  }

  static const String unscoredNote = '本稿的识别引擎没有返回分数，只按结构与时间轴证据排序';
  static const String emptyQueue = '暂未发现需要复核的行';
  static const String backToAll = '再点一次回到全部歌词';

  /// The chip's tooltip: what turning it on shows, how it is ordered, and
  /// why the rows are there.
  static String chipTooltip(LyricReviewQueue queue, {required bool selected}) {
    if (queue.isEmpty) {
      return selected ? '$emptyQueue\n$backToAll' : emptyQueue;
    }
    final reasons = mainReasons(queue);
    return [
      selected
          ? '正在只看建议复核的行；$backToAll'
          : '只看建议复核的 ${queue.needsReviewCount} 行，最要紧的排在前面',
      tiers(queue),
      ?reasons,
      if (!queue.hasAnyScore) unscoredNote,
    ].join('\n');
  }

  /// The row badge's tooltip: the tier and score, then every reason.
  static String badgeTooltip(LyricReviewPriority priority) => [
    '${urgency(priority.urgency)} · 优先级 ${priority.score}',
    ...priority.reasons.map(LyricReviewStrings.priorityReason),
  ].join('\n');

  /// How a queued row is read aloud, e.g. `建议复核，必看`.
  static String rowSemantics(LyricReviewPriority priority) =>
      '$label，${urgency(priority.urgency)}';
}
