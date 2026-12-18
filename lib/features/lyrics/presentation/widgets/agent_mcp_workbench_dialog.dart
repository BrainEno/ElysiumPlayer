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
    ('list_projects', '列出工程：找到要核对的那首歌'),
    ('get_draft', '读取当前歌词草稿：逐行文本与行号'),
    ('search_online_lyrics', '搜索网上候选歌词：找参考原文'),
    ('evaluate_candidate', '评估候选原文：和当前歌词比对适配度'),
    ('get_row_diff', '查看逐行差异：改动前先看清楚'),
    ('propose_corrections', '提交修改建议：此时还什么都不改'),
    ('apply_proposal', '应用建议：带版本核对，一次写入留一个撤销点'),
  ];

  /// A ready-to-paste brief that tells a fresh agent how to do a job.
  static String brief(String endpoint, String token) {
    return '请连接 MCP 服务 $endpoint，用令牌 $token 认证（仅本机）。'
        '任务：替我核对校对歌词。步骤：1) list_projects 找到目标工程；'
        '2) get_draft 读取当前歌词；3) 需要参考时 search_online_lyrics '
        '与 evaluate_candidate 找可信原文；4) get_row_diff 看清差异；'
        '5) propose_corrections 提交逐行建议（含理由，不动时间轴，'
        '不改我手动编辑过的行）；6) 我确认后 apply_proposal 应用。'
        '每次写入前核对 expectedRevision；有拿不准的行先留着问我。';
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
    return AlertDialog(
      title: const Text('本地代理校对工作台'),
      content: SizedBox(
        width: 640,
        height: 580,
        child: Column(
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
                borderRadius: BorderRadius.circular(AppSpacing.radiusMedium),
                border: Border.all(color: AppColors.borderMuted),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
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
                      const Spacer(),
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
                    const SizedBox(height: AppSpacing.sm),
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
                    Text(_error!, style: TextStyle(color: AppColors.errorText)),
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
                childrenPadding: const EdgeInsets.only(bottom: AppSpacing.sm),
                title: Text(
                  '怎么让本地代理开始干活',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                children: [
                  Text(
                    '1) 点「启动服务」；2) 把连接地址和令牌填进你的 MCP 客户端；'
                    '3) 把下面的任务说明交给它。它会先提建议，你确认后才写入。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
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
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  for (final (name, detail) in AgentMcpToolCatalogue.tools)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 168,
                            child: Text(
                              name,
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
            Row(
              children: [
                Text(
                  '代理操作记录',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Text(
                  '最近 ${widget.service.activityLog.length} 条 · 最新在上',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: AppColors.textTertiary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Expanded(
              child: widget.service.activityLog.isEmpty
                  ? Center(
                      child: Text(
                        '还没有记录。代理连接并开始处理核对后，'
                        '它的每一步都会出现在这里。',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: AppColors.textTertiary,
                        ),
                      ),
                    )
                  : ListView.builder(
                      itemCount: widget.service.activityLog.length,
                      itemBuilder: (context, index) {
                        final record = widget.service.activityLog[index];
                        return _ActivityRow(record: record);
                      },
                    ),
            ),
          ],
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
