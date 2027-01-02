/// The app-side agent adjudication service: starts and stops the in-app MCP
/// server (§5.2 of `docs/lyric_proofread_judgment_plan.md`) and reports the
/// endpoint and one-shot token the local agent connects with. The settings
/// card drives this; the server itself binds `127.0.0.1` only.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../../../core/mcp/mcp_server.dart';
import '../../../project/domain/models/project_manifest.dart';
import '../../../project/domain/repositories/project_repository.dart';
import '../online/online_lyric_candidate.dart';
import '../online/online_lyric_matcher.dart';
import 'agent_adjudication_tools.dart';
import 'proofread_proposal.dart';
import 'subtitle_translation_mcp_tools.dart';

export 'agent_adjudication_tools.dart' show ActiveMcpProjectContext;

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
    this.preferredPort = defaultPreferredPort,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// Preferred loopback port so OpenCode configs stay stable across restarts;
  /// falls back to an ephemeral port if already occupied.
  static const int defaultPreferredPort = 38471;

  /// Ready-to-paste OpenCode 2.x `opencode.json` MCP server configuration.
  static String opencodeConfigJson(String endpoint, String token) {
    return const JsonEncoder.withIndent('  ').convert({
      r'$schema': 'https://opencode.ai/config.json',
      'mcp': {
        'servers': {
          'lyricforge-ktv': {
            'type': 'remote',
            'url': endpoint,
            'oauth': false,
            'headers': {'Authorization': 'Bearer $token'},
          },
        },
      },
    });
  }

  /// Standard Streamable HTTP `mcpServers` JSON snippet compatible with
  /// Cursor, Claude Desktop, and generic MCP clients.
  static String standardMcpConfigJson(String endpoint, String token) {
    return const JsonEncoder.withIndent('  ').convert({
      'mcpServers': {
        'lyricforge-ktv': {
          'url': endpoint,
          'headers': {'Authorization': 'Bearer $token'},
        },
      },
    });
  }

  /// One-line Claude Code CLI registration command for the live MCP server.
  static String claudeCodeCliCommand(String endpoint, String token) {
    return 'claude mcp add --transport http lyricforge-ktv "$endpoint" '
        '--header "Authorization: Bearer $token"';
  }

  final ProjectRepository repository;
  final OnlineLyricSearchService search;
  final OnlineLyricMatcher matcher;
  final int preferredPort;
  final DateTime Function() _clock;

  final StreamController<String> _projectUpdatedController =
      StreamController<String>.broadcast();

  McpServerHandle? _handle;
  ActiveMcpProjectContext? _activeProject;

  /// Emits a project ID whenever the connected agent commits changes to it.
  Stream<String> get projectUpdatedStream => _projectUpdatedController.stream;

  /// The project currently open in the lyric editor, if any.
  ActiveMcpProjectContext? get activeProject => _activeProject;

  /// Updates the active project tracked for MCP prompt binding and tools.
  void setActiveProject(ActiveMcpProjectContext? project) {
    _activeProject = project;
  }

  /// Convenience helper to track the active project from a [ProjectManifest].
  void setActiveProjectFromManifest(ProjectManifest project) {
    _activeProject = ActiveMcpProjectContext.fromManifest(project);
  }

  /// Clears the active project when the lyric editor closes. If
  /// [expectedProjectId] is provided, only clears when it matches the active
  /// project so a late `dispose` from a previous editor never clobbers a new one.
  void clearActiveProject([String? expectedProjectId]) {
    if (expectedProjectId == null ||
        _activeProject?.projectId == expectedProjectId) {
      _activeProject = null;
    }
  }

  /// The workbench journal (round 68): every write-side tool call the agent
  /// makes, newest first. The workbench dialog reads this to show the user
  /// what the agent has been doing instead of leaving MCP a black box.
  final List<AgentActivityRecord> activityLog = [];

  bool get isRunning => _handle != null;

  /// Number of currently connected local MCP client sessions.
  int get activeSessionCount => _handle?.activeSessionCount ?? 0;

  /// Timestamp of the most recent authenticated MCP request, if any.
  DateTime? get lastRequestAt => _handle?.lastRequestAt;

  /// Clears the visible workbench activity journal.
  void clearActivityLog() => activityLog.clear();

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
      activeProjectProvider: () => _activeProject,
      onActivity: _record,
      onProjectUpdated: _notifyProjectUpdated,
      clock: _clock,
    );
    final subtitleTools = SubtitleTranslationMcpTools(
      repository: repository,
      fileWriter: _atomicWriteSubtitleFile,
      activeProjectProvider: () => _activeProject,
      onActivity: _record,
      onProjectUpdated: _notifyProjectUpdated,
      clock: _clock,
    );
    final handle = await McpServer.start(
      tools: <McpTool>[...tools.tools(), ...subtitleTools.tools()],
      prompts: <McpPrompt>[...tools.prompts(), ...subtitleTools.prompts()],
      serverName: 'LyricForgeKTV',
      port: preferredPort,
      fallbackToEphemeral: true,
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

  void _notifyProjectUpdated(String projectId) {
    if (!_projectUpdatedController.isClosed) {
      _projectUpdatedController.add(projectId);
    }
  }

  /// Appends one journal line, newest first, capped at 200.
  void _record(AgentActivityRecord record) {
    activityLog.insert(0, record);
    if (activityLog.length > 200) {
      activityLog.removeRange(200, activityLog.length);
    }
  }

  Future<void> dispose() async {
    await stop();
    await _projectUpdatedController.close();
  }

  static Future<void> _atomicWriteSubtitleFile(
    String outputPath,
    String content,
  ) async {
    final target = File(outputPath);
    await target.parent.create(recursive: true);
    final temp = File('$outputPath.tmp');
    await temp.writeAsString(content, flush: true);
    if (await target.exists()) {
      await target.delete();
    }
    await temp.rename(outputPath);
  }
}
