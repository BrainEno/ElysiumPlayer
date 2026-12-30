import '../core/onboarding/getting_started_store.dart';
import '../features/lyrics/domain/online/source_health.dart';
import '../features/lyrics/presentation/widgets/online_lyric_diagnostics_dialog.dart';
import '../features/player/presentation/widgets/library_lyrics_link_text.dart';
import '../features/search/presentation/widgets/keyboard_shortcuts_panel.dart';
import '../features/settings/presentation/settings_screen_dependencies.dart';
import '../features/transcription/presentation/transcription_screen_dependencies.dart';
import 'agent_mcp_assembly.dart';
import 'app_services.dart';
import 'online_lyric_diagnostics_assembly.dart';

TranscriptionConfigDialogDependencies
assembleTranscriptionConfigDialogDependencies(AppServices services) {
  return TranscriptionConfigDialogDependencies(
    profileResolver: services.transcriptionProfileResolver,
    downloadConnectionChecker: services.asrDownloadConnectionChecker,
    downloadProxyStore: services.transcriptionDownloadProxyStore,
  );
}

AsrRuntimeSetupDependencies assembleAsrRuntimeSetupDependencies(
  AppServices services,
) {
  return AsrRuntimeSetupDependencies(
    asrRuntimeManager: services.asrRuntimeManager,
    asrStoragePreflightService: services.asrStoragePreflightService,
    asrManagedStorageService: services.asrManagedStorageService,
    transcriptionSettingsStore: services.transcriptionSettingsStore,
    configDialogDependencies: assembleTranscriptionConfigDialogDependencies(
      services,
    ),
  );
}

SettingsScreenDependencies assembleSettingsScreenDependencies(
  AppServices services,
) {
  return SettingsScreenDependencies(
    asrRuntimeSetupDependencies: assembleAsrRuntimeSetupDependencies(services),
    smokeTestService: services.asrEndToEndSmokeTestService,
    diagnostics: services.diagnostics,
    libraryFolder: services.libraryFolderSettings,
    findLibraryLyrics: () async {
      final pass = await services.libraryLyricsAutoLinker.linkAll();
      return LibraryLyricsLinkText.summary(pass);
    },
    countAutoPairedLyrics: services.libraryLyricsAutoLinker.autoPairedCount,
    appearance: services.appearance,
    agentMcp: buildAgentMcpService(services),
    showGettingStarted: () =>
        showGettingStartedAgain(services.gettingStartedStore),
    openOnlineLyricDiagnostics: (context) => showOnlineLyricDiagnosticsDialog(
      context,
      diagnostics: buildOnlineLyricDiagnostics(),
    ),
    onlineLyricDiagnosticsSummary: () =>
        buildOnlineLyricDiagnostics().quickSummary(),
    openKeyboardShortcuts: showKeyboardShortcuts,
  );
}
