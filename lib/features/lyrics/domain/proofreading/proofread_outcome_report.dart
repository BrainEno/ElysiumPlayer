import '../online/online_lyric_candidate.dart';
import '../online/source_health.dart';
import 'auto_proofread_service.dart';
import 'proofread_outcome_journal.dart';

/// The content-free wording of the 联网歌词源自检与校对落点 surface (round 69).
///
/// One place builds the copyable summary, the dialog rows and the
/// diagnostics-report wording, so the three surfaces can never disagree
/// about what was measured. Everything here is counts, states and
/// latency — never song titles, lyrics or audio.
abstract final class ProofreadOutcomeReport {
  static const String privacyLine = '不含歌曲与歌词内容';

  static String landingLabel(ProofreadRunLanding landing) => switch (landing) {
    ProofreadRunLanding.applied => '已应用',
    ProofreadRunLanding.appliedHighConfidenceOnly => '仅应用高置信',
    ProofreadRunLanding.nothingToDo => '无事可做',
    ProofreadRunLanding.cancelled => '用户取消',
    ProofreadRunLanding.pasted => '转粘贴参考',
    ProofreadRunLanding.error => '运行出错',
    ProofreadRunLanding.abandoned => '中途放弃',
  };

  static String statusLabel(AutoProofreadLyricStatus status) =>
      switch (status) {
        AutoProofreadLyricStatus.applied => '匹配并应用',
        AutoProofreadLyricStatus.searchUnavailable => '联网未启用',
        AutoProofreadLyricStatus.noTitle => '无歌名可搜',
        AutoProofreadLyricStatus.offline => '站点无响应',
        AutoProofreadLyricStatus.notFound => '找不到歌词',
        AutoProofreadLyricStatus.noMatch => '对不上号',
        AutoProofreadLyricStatus.rejected => '拒绝应用',
      };

  /// One source's line in the summary: state, latency, candidates and the
  /// availability over the saved history.
  static String sourceLine({
    required SourceProbeResult result,
    required SourceHealthTrend trend,
  }) {
    final detail = result.ok
        ? '${result.latency.inMilliseconds}ms，${result.candidateCount} 份候选'
        : '失败：${result.failure ?? '未知原因'}';
    final availability = trend.availability;
    final trendText = availability == null
        ? ''
        : '，可用率 ${(availability * 100).toStringAsFixed(0)}%';
    return '  ${result.kind.label}：${result.ok ? '正常' : '异常'}，'
        '$detail$trendText';
  }

  /// The copyable, pastable-into-an-issue summary. Shared with tests so the
  /// export stays exactly what the dialog promises.
  static String summary({
    required SourceHealthSnapshot? snapshot,
    required List<SourceHealthSnapshot> snapshots,
    required ProofreadOutcomeStats stats,
  }) {
    final buffer = StringBuffer('联网歌词源自检与校对落点（$privacyLine）\n');
    if (snapshot == null) {
      buffer.writeln('来源自检：还没有跑过。');
    } else {
      buffer.writeln('来源自检 ${snapshot.checkedAtUtc.toIso8601String()}：');
      for (final result in snapshot.results) {
        buffer.writeln(
          sourceLine(
            result: result,
            trend: SourceHealthTrend.fromSnapshots(result.kind, snapshots),
          ),
        );
      }
    }
    buffer
      ..writeln()
      ..writeln('一键校对落点（共 ${stats.totalRuns} 轮）：');
    for (final landing in ProofreadRunLanding.values) {
      final count = stats.landings[landing] ?? 0;
      if (count == 0) continue;
      buffer.writeln('  ${landingLabel(landing)}：$count');
    }
    for (final status in AutoProofreadLyricStatus.values) {
      final count = stats.statuses[status] ?? 0;
      if (count == 0) continue;
      buffer.writeln('  状态「${statusLabel(status)}」：$count');
    }
    buffer
      ..writeln(
        '  合计改正 ${stats.correctedLines} 行 / 补全 ${stats.insertedLines} 行 / '
        '置信确认 ${stats.verifiedLines} 行 / 灰区接受 ${stats.greyAccepted} 条',
      )
      ..writeln(
        '  灰区未决 ${stats.uncertainLines} 行；来源失败 ${stats.runsWithSourceFailures} 轮',
      );
    final failures = stats.sourceFailureCounts();
    if (failures.isNotEmpty) {
      final weakest = failures.entries
          .map((entry) => '${entry.key} ${entry.value} 次')
          .join('，');
      buffer.writeln('  失败排行：$weakest');
    }
    return buffer.toString();
  }

  /// The compact per-record line of 最近记录.
  static String recordLine(ProofreadRunRecord record) {
    final at = record.at.toLocal();
    final stamp =
        '${at.month.toString().padLeft(2, '0')}-${at.day.toString().padLeft(2, '0')} '
        '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
    final status = record.status;
    return '$stamp · ${landingLabel(record.landing)}'
        '${status == null ? '' : ' · ${statusLabel(status)}'}'
        ' · 改 ${record.correctedLines} 补 ${record.insertedLines}'
        '${record.greyAccepted > 0 ? ' 灰 ${record.greyAccepted}' : ''}'
        '${record.failedSources.isEmpty ? '' : ' · 来源失败 ${record.failedSources.join('/')}'}';
  }

  /// The one-line teaser for the settings card: how the sources are and how
  /// the landings add up, without opening anything.
  static String quickLine({
    required SourceHealthSnapshot? snapshot,
    required ProofreadOutcomeStats stats,
  }) {
    final probeText = snapshot == null
        ? '自检还没跑过'
        : '自检 ${snapshot.healthyCount}/${snapshot.results.length} 源正常';
    final outcomeText = stats.totalRuns == 0
        ? '校对还没有记录'
        : '校对 ${stats.totalRuns} 轮（应用 ${stats.appliedRuns}）';
    return '$probeText · $outcomeText';
  }

  /// One source's history as 「○●●○」 over the last [window] probes, oldest
  /// first — the shape of a source's week at a glance.
  static String historyMarks(
    OnlineLyricSourceKind kind,
    List<SourceHealthSnapshot> snapshots, {
    int window = 8,
  }) {
    final marks = <String>[];
    for (final snapshot in snapshots.reversed.take(window)) {
      final result = snapshot.resultOf(kind);
      if (result == null) continue;
      marks.add(result.ok ? '●' : '○');
    }
    return marks.reversed.join();
  }
}
