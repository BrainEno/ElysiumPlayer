/// Wires the 本地代理接入 MCP service (§5.2 of the judgment plan) from
/// app-scoped collaborators: the project repository for draft reads and
/// revision-guarded writes, and the same lyric-site search stack as 一键
/// 校对.
library;

import '../features/lyrics/data/services/local_lyric_file_import_service.dart';
import '../features/lyrics/data/services/local_subtitle_file_writer.dart';
import '../features/lyrics/domain/online/online_lyric_matcher.dart';
import '../features/lyrics/domain/proofreading/agent_mcp_service.dart';
import '../features/lyrics/domain/services/reference_lyric_text_parser.dart';
import 'app_services.dart';
import 'lyric_editor_assembly.dart';

/// Builds the MCP adjudication service for the settings card and the
/// editor's 本地代理校对工作台.
///
/// Both surfaces must share one service instance — and therefore one server
/// and one journal — so the workbench shows what the settings card started
/// (round 68). The first call builds it; later calls return the same one.
AgentMcpService? _shared;

AgentMcpService buildAgentMcpService(AppServices services) {
  return _shared ??= AgentMcpService(
    repository: services.projectRepository,
    search: buildOnlineLyricSearch(),
    matcher: OnlineLyricMatcher(
      parser: ReferenceLyricTextParser(LocalLyricFileImportService()),
    ),
    subtitleFileWriter: writeSubtitleFileAtomically,
  );
}
