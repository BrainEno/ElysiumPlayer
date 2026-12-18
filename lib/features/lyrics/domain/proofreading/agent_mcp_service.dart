/// The app-side agent adjudication service: starts and stops the in-app MCP
/// server (§5.2 of `docs/lyric_proofread_judgment_plan.md`) and reports the
/// endpoint and one-shot token the local agent connects with. The settings
/// card drives this; the server itself binds `127.0.0.1` only.
library;

import '../../../../core/mcp/mcp_server.dart';
import '../../../project/domain/repositories/project_repository.dart';
import '../online/online_lyric_candidate.dart';
import '../online/online_lyric_matcher.dart';
import 'agent_adjudication_tools.dart';
import 'proofread_proposal.dart';

/// Where the agent connects, and with what token.
class AgentMcpEndpoint {
  const AgentMcpEndpoint({required this.endpoint, required this.token});

  final Uri endpoint;
  final String token;
}

/// Owns one MCP server instance at a time.
class AgentMcpService {
  AgentMcpService({
    required this.repository,
    required this.search,
    required this.matcher,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final ProjectRepository repository;
  final OnlineLyricSearchService search;
  final OnlineLyricMatcher matcher;
  final DateTime Function() _clock;

  McpServerHandle? _handle;

  /// The workbench journal (round 68): every write-side tool call the agent
  /// makes, newest first. The workbench dialog reads this to show the user
  /// what the agent has been doing instead of leaving MCP a black box.
  final List<AgentActivityRecord> activityLog = [];

  bool get isRunning => _handle != null;

  AgentMcpEndpoint? get endpoint {
    final handle = _handle;
    if (handle == null) return null;
    return AgentMcpEndpoint(endpoint: handle.endpoint, token: handle.token);
  }

  /// Starts the server; a running instance is returned as-is.
  Future<AgentMcpEndpoint> start() async {
    final running = endpoint;
    if (running != null) return running;
    final tools = AgentAdjudicationTools(
      repository: repository,
      search: search,
      matcher: matcher,
      proofreadApplier: const ProofreadProposalApplier(),
      onActivity: _record,
      clock: _clock,
    );
    final handle = await McpServer.start(
      tools: tools.tools(),
      serverName: 'LyricForgeKTV',
    );
    _handle = handle;
    _record(
      AgentActivityRecord(
        occurredAt: _clock(),
        tool: 'mcp_server',
        summary: 'MCP 服务已启动，等待本地代理连接',
      ),
    );
    return AgentMcpEndpoint(endpoint: handle.endpoint, token: handle.token);
  }

  Future<void> stop() async {
    final handle = _handle;
    _handle = null;
    await handle?.close();
    _record(
      AgentActivityRecord(
        occurredAt: _clock(),
        tool: 'mcp_server',
        summary: 'MCP 服务已停止',
      ),
    );
  }

  /// Appends one journal line, newest first, capped at 200.
  void _record(AgentActivityRecord record) {
    activityLog.insert(0, record);
    if (activityLog.length > 200) {
      activityLog.removeRange(200, activityLog.length);
    }
  }
}
