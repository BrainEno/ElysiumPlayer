import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/app_typography.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../domain/proofreading/agent_adjudication_tools.dart';
import '../../domain/proofreading/agent_mcp_service.dart';

/// The tools the agent drives, in the order a proofreading job uses them.
/// The workbench lists them so the user knows what the agent can and
/// cannot do before connecting one.
abstract final class AgentMcpToolCatalogue {
  static const List<(String, String)> tools = [
    ('get_active_project', '获取当前编辑器打开的唯一目标工程（含最新 revision 与文件名）'),
    ('list_projects', '列出工程：找到要核对的那首歌与当前 revision（当前打开工程置顶）'),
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

  /// A single condensed, ready-to-paste prompt binding the currently open
  /// project, MCP connection details, and full autonomous proofread-apply-save
  /// instructions so the user only needs to click copy once.
  static String brief(
    String endpoint,
    String token, {
    ActiveMcpProjectContext? project,
  }) {
    final buffer = StringBuffer()
      ..writeln(
        '请通过 ElysiumPlayer 本地 MCP 服务（LyricForgeKTV）全自主完成歌词智能核对、应用更改并直接保存。',
      )
      ..writeln('MCP 连接方式（仅本机 127.0.0.1）：')
      ..writeln('- URL: $endpoint')
      ..writeln('- 认证头（Header）：Authorization: Bearer $token');

    if (project != null) {
      final titleParts = <String>[
        project.name,
        if (project.artist != null && project.artist!.trim().isNotEmpty)
          project.artist!.trim(),
      ];
      buffer
        ..writeln('当前锁定目标工程（严禁操作其他历史工程）：')
        ..writeln('- 歌曲：${titleParts.join(' - ')}')
        ..writeln('- 工程 ID：${project.projectId}')
        ..writeln('- 当前 Revision：${project.revision}');
      if (project.audioFileName != null &&
          project.audioFileName!.trim().isNotEmpty) {
        buffer.writeln('- 音频文件名：${project.audioFileName!.trim()}');
      }
      if (project.projectFolderName != null &&
          project.projectFolderName!.trim().isNotEmpty) {
        buffer.writeln('- 工程目录名：${project.projectFolderName!.trim()}');
      }
      buffer
        ..writeln('执行要求（所有校对决策均由你直接做出，无需中途向我确认，直接落盘保存）：')
        ..writeln(
          '1) 仅针对 projectId="${project.projectId}" 调用 get_active_project / '
          'get_draft 与 get_review_queue，确认最新 revision 与高风险待核对行。',
        )
        ..writeln(
          '2) 调用 search_online_lyrics 检索在线参考歌词；若未命中或存在明显错词，请自行联网核查官方歌词原文。',
        )
        ..writeln(
          '3) 自主判断每行应保留、替换、拆分还是合并，直接调用 auto_proofread_project('
          'projectId: "${project.projectId}", apply: true, expectedRevision: <最新revision>, ...) '
          '或 propose_corrections + apply_proposal 直接应用更改并保存（只改文字与行结构，禁止传时间戳，不覆盖手动编辑行，自动留撤销备份）。',
        )
        ..writeln(
          '4) 确认返回结果 timelineIssueCount == 0；如发现误改立即调用 undo_last_proofread 回滚，完成后简明汇报本次修改摘要。',
        );
    } else {
      buffer
        ..writeln('执行要求（所有校对决策均由你直接做出，无需中途向我确认，直接落盘保存）：')
        ..writeln(
          '1) 先调用 get_active_project（若无打开工程再调用 list_projects）锁定目标工程 ID 与最新 revision。',
        )
        ..writeln('2) 调用 get_draft 与 get_review_queue 查看草稿全貌、健康诊断与高风险待核对行。')
        ..writeln('3) 调用 search_online_lyrics 检索在线参考歌词；若未命中或冲突，自行联网核查官方歌词原文。')
        ..writeln(
          '4) 自主做出全部校对决策，直接调用 auto_proofread_project(apply: true, expectedRevision: <最新revision>, ...) '
          '或 propose_corrections + apply_proposal 应用更改并保存（只改文字与行结构，禁止传时间戳，不覆盖手动编辑行，自动留撤销备份）。',
        )
        ..writeln(
          '5) 确认返回结果 timelineIssueCount == 0；如发现误改立即调用 undo_last_proofread 回滚，完成后简明汇报修改摘要。',
        );
    }
    return buffer.toString().trimRight();
  }
}

/// The 本地代理校对工作台 (round 68, ⑦ / simplified in #605): binds the
/// currently open lyric project and condenses song metadata, project ID, MCP
/// connection info, and autonomous proofread-apply-save instructions into one
/// single-click copyable prompt.
class AgentMcpWorkbenchDialog extends StatefulWidget {
  const AgentMcpWorkbenchDialog({
    super.key,
    required this.service,
    this.project,
  });

  final AgentMcpService service;
  final ActiveMcpProjectContext? project;

  static Future<void> show(
    BuildContext context, {
    required AgentMcpService service,
    ActiveMcpProjectContext? project,
  }) {
    if (project != null) {
      service.setActiveProject(project);
    }
    return showDialog<void>(
      context: context,
      builder: (context) =>
          AgentMcpWorkbenchDialog(service: service, project: project),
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

  ActiveMcpProjectContext? get _targetProject {
    final serviceActive = widget.service.activeProject;
    final explicit = widget.project;
    if (explicit == null) return serviceActive;
    if (serviceActive != null &&
        serviceActive.projectId == explicit.projectId) {
      return serviceActive;
    }
    return explicit;
  }

  @override
  void initState() {
    super.initState();
    if (widget.project != null) {
      widget.service.setActiveProject(widget.project);
    }
    if (!widget.service.isRunning) {
      unawaited(_ensureStarted());
    }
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

  Future<AgentMcpEndpoint?> _ensureStarted() async {
    final existing = widget.service.endpoint;
    if (existing != null) return existing;
    if (_busy) return null;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      return await widget.service.start();
    } catch (error) {
      if (mounted) setState(() => _error = '启动 MCP 服务失败：$error');
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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

  Future<void> _copyPrimaryPrompt() async {
    final live = widget.service.endpoint ?? await _ensureStarted();
    if (live == null) return;
    final prompt = AgentMcpToolCatalogue.brief(
      live.endpoint.toString(),
      live.token,
      project: _targetProject,
    );
    await _copy('校对 Prompt（直接发给本地代理即可）', prompt);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final running = widget.service.isRunning;
    final endpoint = widget.service.endpoint;
    final targetProject = _targetProject;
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
                  '已自动识别当前工程并浓缩为一段指令。复制后发给本地 AI 代理，'
                  '代理将自主核对、应用更改并直接保存（自动保留撤销备份）。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                if (targetProject != null) ...[
                  Container(
                    key: const ValueKey('agent_mcp_active_project_card'),
                    width: double.infinity,
                    padding: const EdgeInsets.all(AppSpacing.md),
                    decoration: BoxDecoration(
                      color: AppColors.accent.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(
                        AppSpacing.radiusMedium,
                      ),
                      border: Border.all(
                        color: AppColors.accent.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: AppSpacing.xs,
                          runSpacing: AppSpacing.xs,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Icon(
                              Icons.lock_outline_rounded,
                              size: 16,
                              color: AppColors.accent,
                            ),
                            Text(
                              '已锁定当前工程',
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: AppColors.accent,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              '· rev ${targetProject.revision}',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          targetProject.artist != null &&
                                  targetProject.artist!.trim().isNotEmpty
                              ? '${targetProject.name} — ${targetProject.artist!.trim()}'
                              : targetProject.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          [
                            'ID: ${targetProject.projectId}',
                            if (targetProject.audioFileName != null)
                              '文件: ${targetProject.audioFileName}',
                          ].join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.applyMonospace(
                            theme.textTheme.labelSmall!.copyWith(
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                ],
                // Single primary CTA: copy condensed prompt.
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: const ValueKey('agent_mcp_copy_prompt_primary'),
                    onPressed: _busy ? null : _copyPrimaryPrompt,
                    icon: _busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.content_copy_rounded, size: 18),
                    label: Text(
                      targetProject != null
                          ? '一键复制当前工程校对 Prompt'
                          : '一键复制校对 Prompt',
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                // Compact status strip.
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.sm,
                  ),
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
                                size: 16,
                                color: running
                                    ? AppColors.accent
                                    : AppColors.textTertiary,
                              ),
                              const SizedBox(width: AppSpacing.xs),
                              Text(
                                running ? 'MCP 服务运行中' : 'MCP 服务未启动',
                                style: theme.textTheme.labelLarge?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                          TextButton.icon(
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: _busy ? null : _toggle,
                            icon: Icon(
                              running
                                  ? Icons.stop_rounded
                                  : Icons.play_arrow_rounded,
                              size: 16,
                            ),
                            label: Text(running ? '停止' : '启动服务'),
                          ),
                        ],
                      ),
                      if (endpoint != null) ...[
                        const SizedBox(height: 2),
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
                      ],
                      if (_error != null) ...[
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          _error!,
                          style: TextStyle(color: AppColors.errorText),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                // Advanced / first-time client config & tool list (collapsed by default).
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
                        '首次连接可展开复制客户端配置（OpenCode / Cursor / Claude Desktop / Claude Code）；'
                        '配置完成后，每次只需点上方「一键复制校对 Prompt」发给代理即可。',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                      if (endpoint != null) ...[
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
                                    final live = widget.service.endpoint;
                                    if (live == null) return;
                                    _copy(
                                      '任务说明',
                                      AgentMcpToolCatalogue.brief(
                                        live.endpoint.toString(),
                                        live.token,
                                        project: _targetProject,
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
