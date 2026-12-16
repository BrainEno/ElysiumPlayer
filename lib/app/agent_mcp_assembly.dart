/// Wires the 本地代理接入 MCP service (§5.2 of the judgment plan) from
/// app-scoped collaborators: the project repository for draft reads and
/// revision-guarded writes, and the same lyric-site search stack as 一键
/// 校对.
library;

import '../features/lyrics/data/services/local_lyric_file_import_service.dart';
import '../features/lyrics/domain/online/online_lyric_matcher.dart';
import '../features/lyrics/domain/proofreading/agent_mcp_service.dart';
import '../features/lyrics/domain/services/reference_lyric_text_parser.dart';
import 'app_services.dart';
import 'lyric_editor_assembly.dart';

/// Builds the MCP adjudication service for the settings card.
AgentMcpService buildAgentMcpService(AppServices services) {
  return AgentMcpService(
    repository: services.projectRepository,
    search: buildOnlineLyricSearch(),
    matcher: OnlineLyricMatcher(
      parser: ReferenceLyricTextParser(LocalLyricFileImportService()),
    ),
  );
}
