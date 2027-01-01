import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app/app.dart';
import 'app/app_services.dart';
import 'core/diagnostics/app_logger.dart';
import 'core/persistence/ios_sandbox_path_relocator.dart';
import 'features/player/data/services/mobile_system_media_session.dart';

/// Process bootstrap: build the services, then run the app.
///
/// Everything else moved in Phase 4.2 — the widget tree lives in `lib/app/app.dart`
/// and the routing table in `lib/app/app_router.dart`, so this file no longer
/// imports a screen.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  _registerBundledDataLicenses();

  // Reinstalls and updates on iOS rotate the sandbox container UUID. Relocate
  // any persisted absolute paths inside our JSON stores before repositories
  // start reading them so imported music, playlists, and covers stay valid.
  try {
    final migrated = await IosSandboxPathRelocator.migrateIfNeeded();
    if (migrated > 0) {
      appLog.info(
        'persistence',
        'Relocated stale iOS sandbox container paths in $migrated store(s)',
      );
    }
  } catch (error, stackTrace) {
    appLog.warning(
      'persistence',
      'iOS sandbox path relocation failed',
      error: error,
      stackTrace: stackTrace,
    );
  }

  final services = AppServices.instance;
  services.initialize();
  // Crash handlers and the file log attach synchronously here; reading the
  // saved verbosity finishes in the background.
  unawaited(services.diagnostics.start());

  // The first Flutter frame must never depend on an optional native media
  // integration. AudioService/AVAudioSession can take time to initialise on a
  // physical iPhone (or fail because of a transient platform-channel issue).
  // Waiting here used to leave iOS sitting on the native white launch view with
  // no Flutter frame. Render the app first, then attach lock-screen/background
  // controls as a best-effort enhancement.
  runApp(ElysiumPlayerApp(services: services));
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(_initializeMobileMediaSessionAfterLaunch(services));
  });
}

Future<void> _initializeMobileMediaSessionAfterLaunch(
  AppServices services,
) async {
  try {
    await initializeMobileSystemMediaSession(
      playbackSession: services.playbackSessionService,
      audioPlayer: services.audioPlayerService,
    );
  } catch (error, stackTrace) {
    // Playback itself continues to work through just_audio. Failing to attach
    // system media controls must not blank or terminate the whole application.
    appLog.warning(
      'player',
      'Mobile system media session initialization failed',
      error: error,
      stackTrace: stackTrace,
    );
  }
}

/// Data files bundled without a Dart package carry their notices here, so the
/// license page lists them next to the package licenses.
void _registerBundledDataLicenses() {
  LicenseRegistry.addLicense(() async* {
    final text = await rootBundle.loadString('third_party/opencc/LICENSE');
    yield LicenseEntryWithLineBreaks(const [
      'OpenCC (Chinese script tables)',
    ], text);
  });
}
