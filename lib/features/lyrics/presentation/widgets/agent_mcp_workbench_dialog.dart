import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../domain/proofreading/agent_adjudication_tools.dart';
import '../../domain/proofreading/agent_mcp_service.dart';

/// The tools the agent drives, in the order a proofreading job uses them.
/// The workbench lists them so the user knows what the agent can and
/// cannot do before connecting one.
abstract final class AgentMcpToolCatalogue {
  static const List<(String, String)> tools = [
    ('list_projects', '列出工程：找到要核对的那首歌与当前 revision'),
    ('get_draft', '读取草稿：逐行文本、时间戳、健康诊断与双引擎候选'),
    ('get_review_queue', '按风险排序返回高优先级待核对行（低置信度 / 双引擎分歧 / 时间轴异常）'),
    ('search_online_lyrics', '搜索网上候选歌词（LRCLIB / 网易云 / 酷狗）'),
    ('evaluate_candidate', '评估已搜索候选：比对覆盖度与逐行匹配'),
    ('evaluate_reference_lyrics', '导入网页/外部查到的参考歌词并计算原位替换方案'),
    ('get_row_diff', '查看逐行字符级差异与双方时间轴'),
    ('auto_proofread_project', '全自动一键校对并落盘（原位替换、修时间轴、留撤销点）'),
    (
      'propose_corrections',
      '提交逐行决策（支持 replace/split_replace/merge_replace/keep/insert/delete）',
    ),
    ('apply_proposal', '带版本核对应用建议，并自动检验时间轴无冲突'),
    ('undo_last_proofread', '带版本核对回滚上次校对前快照（消耗单槽撤销备份）'),
  ];

  /// Ready-to-paste OpenCode 2.x `opencode.json` MCP server snippet.
  static String opencodeConfigJson(String endpoint, String token) =>
      AgentMcpService.opencodeConfigJson(endpoint, token);

  /// Standard Streamable HTTP `mcpServers` JSON snippet for Cursor / Claude Desktop.
  static String standardMcpConfigJson(String endpoint, String token) =>
      AgentMcpService.standardMcpConfigJson(endpoint, token);

  /// One-line Claude Code CLI registration command.
  static String claudeCodeCliCommand(String endpoint, String token) =>
      AgentMcpService.claudeCodeCliCommand(endpoint, token);

  /// A ready-to-paste brief that tells a local agent how to proofread a project end-to-end.
  static String brief(String endpoint, String token) {
    return '请连接 LyricForgeKTV MCP 服务 $endpoint，用令牌 Bearer $token 认证（仅本机 127.0.0.1）。'
        '任务：全自动校对歌词并直接产出可用版本（每次写入自动留撤销备份，不改手动编辑行、不手写时间戳）。'
        '步骤：1) list_projects 找到目标工程与 revision；'
        '2) get_draft 与 get_review_queue 查看草稿全貌、健康诊断与高风险待核对行；'
        '3) search_online_lyrics 找在线歌词；如未命中或在线版本疑似错词（如 LRCLIB 与识别结果冲突），请自行联网搜索该曲官方歌词原文；'
        '4) 先调用 evaluate_reference_lyrics 或 auto_proofread_project(apply: false) 预览 changes[]，确认无误后再用 apply: true（传 referenceText 或 candidateKey 与 expectedRevision）完成清理、原位替换、拆分合并替换与时间轴修复；'
        '5) 对 remainingUncertainRows 中拿得准的行（及明显的间奏幻觉），使用 propose_corrections（优先 replace / split_replace / merge_replace / delete，禁止传时间戳）+ apply_proposal 应用；'
        '6) 确认返回结果 timelineIssueCount == 0；如发现误改可用 undo_last_proofread 回滚，最后向我汇报改动摘要。';
  }
}

/// The 本地代理校对工作台 (round 68, ⑦): MCP made visible. It shows whether
/// the in-app MCP server runs, where the local agent connects with which
/// token, and a journal of everything the agent wrote — so the agent does
/// the proofreading while the user supervises instead of guessing.
class AgentMcpWorkbenchDialog extends StatefulWidget {
  const AgentMcpWorkbenchDialog({super.key, required this.service});

  final AgentMcpService service;

  static Future<void> show(
    BuildContext context, {
    required AgentMcpService service,
  }) {
    return showDialog<void>(
      context: context,
      builder: (context) => AgentMcpWorkbenchDialog(service: service),
    );
  }

  @override
  State<AgentMcpWorkbenchDialog> createState() =>
      _AgentMcpWorkbenchDialogState();
}

class _AgentMcpWorkbenchDialogState extends State<AgentMcpWorkbenchDialog> {
  bool _busy = false;
  String? _error;
  Timer? _refresh;

  @override
  void initState() {
    super.initState();
    // The agent acts from outside; poll so the journal and the status stay
    // current while the dialog is open.
    _refresh = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _refresh?.cancel();
    super.dispose();
  }

  Future<void> _toggle() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (widget.service.isRunning) {
        await widget.service.stop();
      } else {
        await widget.service.start();
      }
    } catch (error) {
      if (mounted) setState(() => _error = '操作失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copy(String label, String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('已复制$label')));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final running = widget.service.isRunning;
    final endpoint = widget.service.endpoint;
    final viewport = MediaQuery.sizeOf(context);
    final dialogWidth = (viewport.width - 64).clamp(280.0, 640.0);
    final maxDialogHeight = (viewport.height - 210).clamp(150.0, 620.0);
    final toolNameWidth = dialogWidth < 460 ? 128.0 : 168.0;
    final logEntries = widget.service.activityLog;
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      title: const Text('本地代理校对工作台'),
      content: SizedBox(
        width: dialogWidth,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxDialogHeight),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '本地 AI 代理通过 MCP 连接本应用，替你执行核对校对：读取工程与歌词、'
                  '比对参考歌词、提交修改建议，并在应用时留下撤销点与来源记录。'
                  '你在这里看它的状态和它做过的一切。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                // Status and connection.
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(AppSpacing.md),
                  decoration: BoxDecoration(
                    color: AppColors.bgBase,
                    borderRadius: BorderRadius.circular(
                      AppSpacing.radiusMedium,
                    ),
                    border: Border.all(color: AppColors.borderMuted),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: AppSpacing.sm,
                        runSpacing: AppSpacing.xs,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                running
                                    ? Icons.check_circle_rounded
                                    : Icons.radio_button_unchecked_rounded,
                                size: 18,
                                color: running
                                    ? AppColors.accent
                                    : AppColors.textTertiary,
                              ),
                              const SizedBox(width: AppSpacing.xs),
                              Text(
                                running ? 'MCP 服务运行中' : 'MCP 服务未启动',
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                          FilledButton.tonalIcon(
                            onPressed: _busy ? null : _toggle,
                            icon: _busy
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : Icon(
                                    running
                                        ? Icons.stop_rounded
                                        : Icons.play_arrow_rounded,
                                  ),
                            label: Text(running ? '停止' : '启动服务'),
                          ),
                        ],
                      ),
                      if (endpoint != null) ...[
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          widget.service.activeSessionCount > 0
                              ? '已连接 ${widget.service.activeSessionCount} 个代理会话 · 仅本机 127.0.0.1'
                              : '等待本地代理连接 · 仅本机 127.0.0.1',
                          key: const ValueKey('agent_mcp_session_status'),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: widget.service.activeSessionCount > 0
                                ? AppColors.accent
                                : AppColors.textTertiary,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        _ConnectionRow(
                          label: '连接地址',
                          value: endpoint.endpoint.toString(),
                          onCopy: () {
                            final live = widget.service.endpoint;
                            if (live == null) return;
                            _copy('连接地址', live.endpoint.toString());
                          },
                        ),
                        _ConnectionRow(
                          label: '一次性令牌',
                          value: endpoint.token,
                          onCopy: () {
                            final live = widget.service.endpoint;
                            if (live == null) return;
                            _copy('令牌', live.token);
                          },
                        ),
                      ],
                      if (_error != null) ...[
                        const SizedBox(height: AppSpacing.sm),
                        Text(
                          _error!,
                          style: TextStyle(color: AppColors.errorText),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                // How to hand the work to an agent, and exactly what it can do.
                Theme(
                  data: theme.copyWith(
                    dividerColor: Colors.transparent,
                    listTileTheme: const ListTileThemeData(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                  child: ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: const EdgeInsets.only(
                      bottom: AppSpacing.sm,
                    ),
                    title: Text(
                      '怎么让本地代理开始干活',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    children: [
                      Text(
                        '1) 点「启动服务」；2) 按你的客户端复制对应配置（OpenCode / Cursor / Claude Desktop / Claude Code）；'
                        '3) 直接调用内置提示词 proofread_project_lyrics，或粘贴「复制任务说明」让代理自动核对校对。',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      Wrap(
                        spacing: AppSpacing.sm,
                        runSpacing: AppSpacing.xs,
                        children: [
                          OutlinedButton.icon(
                            key: const ValueKey(
                              'agent_mcp_copy_opencode_config',
                            ),
                            onPressed: endpoint == null
                                ? null
                                : () {
                                    final live = widget.service.endpoint;
                                    if (live == null) return;
                                    _copy(
                                      'OpenCode 配置',
                                      AgentMcpToolCatalogue.opencodeConfigJson(
                                        live.endpoint.toString(),
                                        live.token,
                                      ),
                                    );
                                  },
                            icon: const Icon(Icons.code_rounded, size: 16),
                            label: const Text('复制 OpenCode 配置'),
                          ),
                          OutlinedButton.icon(
                            key: const ValueKey(
                              'agent_mcp_copy_standard_config',
                            ),
                            onPressed: endpoint == null
                                ? null
                                : () {
                                    final live = widget.service.endpoint;
                                    if (live == null) return;
                                    _copy(
                                      '通用 MCP 配置',
                                      AgentMcpToolCatalogue.standardMcpConfigJson(
                                        live.endpoint.toString(),
                                        live.token,
                                      ),
                                    );
                                  },
                            icon: const Icon(Icons.tune_rounded, size: 16),
                            label: const Text('复制通用 MCP 配置'),
                          ),
                          OutlinedButton.icon(
                            key: const ValueKey('agent_mcp_copy_claude_cli'),
                            onPressed: endpoint == null
                                ? null
                                : () {
                                    final live = widget.service.endpoint;
                                    if (live == null) return;
                                    _copy(
                                      'Claude 命令',
                                      AgentMcpToolCatalogue.claudeCodeCliCommand(
                                        live.endpoint.toString(),
                                        live.token,
                                      ),
                                    );
                                  },
                            icon: const Icon(Icons.terminal_rounded, size: 16),
                            label: const Text('复制 Claude 命令'),
                          ),
                          OutlinedButton.icon(
                            onPressed: endpoint == null
                                ? null
                                : () {
                                    // Re-read the live endpoint inside the callback:
                                    // the copy must reflect what the server shows now.
                                    final live = widget.service.endpoint;
                                    if (live == null) return;
                                    _copy(
                                      '任务说明',
                                      AgentMcpToolCatalogue.brief(
                                        live.endpoint.toString(),
                                        live.token,
                                      ),
                                    );
                                  },
                            icon: const Icon(Icons.copy_all_outlined, size: 16),
                            label: const Text('复制任务说明'),
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      for (final (name, detail) in AgentMcpToolCatalogue.tools)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: toolNameWidth,
                                child: Text(
                                  name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTypography.applyMonospace(
                                    theme.textTheme.labelSmall!.copyWith(
                                      color: AppColors.accent,
                                    ),
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  detail,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                const Divider(height: AppSpacing.md),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.xs,
                  children: [
                    Text(
                      '代理操作记录',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '最近 ${logEntries.length} 条 · 最新在上',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: AppColors.textTertiary,
                      ),
                    ),
                    if (logEntries.isNotEmpty)
                      TextButton(
                        key: const ValueKey('agent_mcp_clear_log'),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: () {
                          widget.service.clearActivityLog();
                          setState(() {});
                        },
                        child: const Text('清空记录'),
                      ),
                  ],
                ),
                const SizedBox(height: AppSpacing.xs),
                Container(
                  width: double.infinity,
                  constraints: const BoxConstraints(
                    minHeight: 88,
                    maxHeight: 200,
                  ),
                  padding: const EdgeInsets.all(AppSpacing.sm),
                  decoration: BoxDecoration(
                    color: AppColors.bgBase,
                    borderRadius: BorderRadius.circular(
                      AppSpacing.radiusMedium,
                    ),
                    border: Border.all(color: AppColors.borderMuted),
                  ),
                  child: logEntries.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: AppSpacing.md,
                            ),
                            child: Text(
                              '还没有记录。代理连接并开始处理核对后，'
                              '它的每一步都会出现在这里。',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: AppColors.textTertiary,
                              ),
                            ),
                          ),
                        )
                      : logEntries.length <= 6
                      ? ListView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: logEntries.length,
                          itemBuilder: (context, index) =>
                              _ActivityRow(record: logEntries[index]),
                        )
                      : SizedBox(
                          height: 180,
                          child: ListView.builder(
                            itemCount: logEntries.length,
                            itemBuilder: (context, index) =>
                                _ActivityRow(record: logEntries[index]),
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

class _ConnectionRow extends StatelessWidget {
  const _ConnectionRow({
    required this.label,
    required this.value,
    required this.onCopy,
  });

  final String label;
  final String value;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xs),
      child: Row(
        children: [
          SizedBox(
            width: 88,
            child: Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(
                color: AppColors.textTertiary,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.applyMonospace(
                theme.textTheme.bodySmall!.copyWith(),
              ),
            ),
          ),
          IconButton(
            tooltip: '复制$label',
            onPressed: onCopy,
            icon: const Icon(Icons.copy_rounded, size: 16),
          ),
        ],
      ),
    );
  }
}

class _ActivityRow extends StatelessWidget {
  const _ActivityRow({required this.record});

  final AgentActivityRecord record;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final time =
        '${record.occurredAt.hour.toString().padLeft(2, '0')}:'
        '${record.occurredAt.minute.toString().padLeft(2, '0')}:'
        '${record.occurredAt.second.toString().padLeft(2, '0')}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 58,
            child: Text(
              time,
              style: theme.textTheme.labelSmall?.copyWith(
                color: AppColors.textTertiary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          SizedBox(
            width: 132,
            child: Text(
              record.tool,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.applyMonospace(
                theme.textTheme.labelSmall!.copyWith(color: AppColors.accent),
              ),
            ),
          ),
          Expanded(
            child: Text(
              record.summary,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}
