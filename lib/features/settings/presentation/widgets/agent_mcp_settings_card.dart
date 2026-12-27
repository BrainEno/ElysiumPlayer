/// The 本地代理接入 card (§5.2 of `docs/lyric_proofread_judgment_plan.md`):
/// start the in-app MCP server so a local agent can read projects and drafts,
/// evaluate lyric-site candidates, and submit reasoned corrections. Every
/// commit is revision-checked and keeps one undo and a provenance record;
/// the agent judges text and row structure only — the timeline stays the
/// recording's own (D-052).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../lyrics/domain/proofreading/agent_mcp_service.dart';
import '../../../lyrics/presentation/widgets/agent_mcp_workbench_dialog.dart';
import 'settings_section_card.dart';

/// Start/stop and connection details for the local agent's MCP link.
class AgentMcpSettingsCard extends StatefulWidget {
  const AgentMcpSettingsCard({super.key, required this.service});

  final AgentMcpService service;

  @override
  State<AgentMcpSettingsCard> createState() => _AgentMcpSettingsCardState();
}

class _AgentMcpSettingsCardState extends State<AgentMcpSettingsCard> {
  bool _busy = false;
  String? _error;

  Future<void> _start() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.service.start();
      if (!mounted) return;
      setState(() {});
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _error = '启动失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _stop() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.service.stop();
      if (!mounted) return;
      setState(() {});
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _error = '停止失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    // The service is the source of truth: the workbench dialog may have
    // started or stopped it too (round 68).
    final endpoint = widget.service.endpoint;

    return SettingsSectionCard(
      icon: Icons.handyman_outlined,
      title: '本地代理接入',
      subtitle:
          '启动后，本机的 AI 助手可以通过 MCP 读取工程与草稿、评估网上候选歌词，'
          '并提出逐行修改建议。写入前会核对版本号，每次写入保留一键撤销与来源记录；'
          '只改文字与行结构，不动时间轴。',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (endpoint != null) ...[
            Text(
              widget.service.activeSessionCount > 0
                  ? '状态：运行中 · 已连接 ${widget.service.activeSessionCount} 个代理会话'
                  : '状态：运行中 · 等待本地代理连接',
              style: text.labelMedium?.copyWith(color: AppColors.accent),
            ),
            const SizedBox(height: AppSpacing.xs),
            SelectableText(
              'MCP 地址：${endpoint.endpoint}',
              style: text.bodySmall?.copyWith(color: AppColors.textSecondary),
            ),
            const SizedBox(height: AppSpacing.xs),
            SelectableText(
              '访问令牌：${endpoint.token}',
              style: text.bodySmall?.copyWith(color: AppColors.textSecondary),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '令牌只在启动时显示一次，仅接受本机连接。支持 OpenCode、Cursor、Claude Desktop / Claude Code 等本地 MCP 客户端。',
              style: text.bodySmall?.copyWith(color: AppColors.textSecondary),
            ),
          ] else
            Text(
              '服务未启动，应用不会监听任何端口。',
              style: text.bodySmall?.copyWith(color: AppColors.textSecondary),
            ),
          if (_error != null) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              _error!,
              style: text.bodySmall?.copyWith(color: AppColors.errorText),
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              if (endpoint == null)
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : _start,
                  icon: const Icon(Icons.play_arrow_outlined),
                  label: Text(_busy ? '正在启动' : '启动代理接入'),
                )
              else ...[
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : _stop,
                  icon: const Icon(Icons.stop_outlined),
                  label: Text(_busy ? '正在停止' : '停止代理接入'),
                ),
                OutlinedButton.icon(
                  onPressed: () async {
                    final live = widget.service.endpoint;
                    if (live == null) return;
                    await Clipboard.setData(
                      ClipboardData(
                        text: AgentMcpService.standardMcpConfigJson(
                          live.endpoint.toString(),
                          live.token,
                        ),
                      ),
                    );
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('已复制通用 MCP 配置')),
                    );
                  },
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  label: const Text('复制 MCP 配置'),
                ),
              ],
              OutlinedButton.icon(
                onPressed: () => AgentMcpWorkbenchDialog.show(
                  context,
                  service: widget.service,
                ),
                icon: const Icon(Icons.dashboard_outlined),
                label: const Text('打开工作台'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
