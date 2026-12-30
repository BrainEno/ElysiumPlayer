import 'package:flutter/widgets.dart';

import '../../../core/diagnostics/app_diagnostics.dart';
import '../../../core/theme/app_appearance.dart';
import '../../lyrics/domain/proofreading/agent_mcp_service.dart';
import '../../player/domain/services/library_folder_settings.dart';
import '../../transcription/domain/services/asr_end_to_end_smoke_test_service.dart';
import '../../transcription/presentation/transcription_screen_dependencies.dart';

/// App-scoped collaborators used by the settings screen and its ASR sections.
class SettingsScreenDependencies {
  final AsrRuntimeSetupDependencies asrRuntimeSetupDependencies;
  final AsrEndToEndSmokeTestService smokeTestService;

  /// Logs, crash records, timings and the exportable diagnostics report.
  final AppDiagnostics diagnostics;

  /// The 曲库目录 setting (decision D-033); null hides its card.
  final LibraryFolderSettings? libraryFolder;

  /// Pairs lyric files in the library folder now and describes the result.
  final Future<String> Function()? findLibraryLyrics;

  /// Counts the songs whose lyrics the library paired on its own (D-034).
  final Future<int> Function()? countAutoPairedLyrics;

  /// The theme choice of 外观 (decision D-042); null hides the card.
  final AppAppearanceController? appearance;

  /// The 本地代理接入 MCP link (judgment plan §5.2); null hides the card.
  final AgentMcpService? agentMcp;

  /// Puts the dashboard's 开始使用 checklist back (D-070); null hides the
  /// card that offers it.
  final Future<void> Function()? showGettingStarted;

  /// Opens the 联网歌词源自检与校对落点 dialog (round 69); null hides the
  /// entry on the diagnostics card.
  final Future<void> Function(BuildContext context)? openOnlineLyricDiagnostics;

  /// The one-line teaser under that entry; null hides the line.
  final Future<String> Function()? onlineLyricDiagnosticsSummary;

  /// Opens the desktop keyboard shortcuts reference panel from Settings; null
  /// hides the card on platforms without a keyboard.
  final Future<void> Function(BuildContext context)? openKeyboardShortcuts;

  const SettingsScreenDependencies({
    required this.asrRuntimeSetupDependencies,
    required this.smokeTestService,
    required this.diagnostics,
    this.libraryFolder,
    this.findLibraryLyrics,
    this.countAutoPairedLyrics,
    this.appearance,
    this.agentMcp,
    this.showGettingStarted,
    this.openOnlineLyricDiagnostics,
    this.onlineLyricDiagnosticsSummary,
    this.openKeyboardShortcuts,
  });
}
