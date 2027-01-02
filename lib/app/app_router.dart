import 'package:flutter/material.dart';

import '../core/diagnostics/app_logger.dart';
import '../core/navigation/playback_destination.dart';
import '../core/navigation/route_not_found_screen.dart';
import '../core/navigation/routes.dart';
import '../features/discover/presentation/screens/mobile_open_audio_discover_screen.dart';
import '../features/home/presentation/screens/dashboard_screen.dart';
import '../features/import/presentation/screens/transcription_ready_import_screen.dart';
import '../features/lyrics/presentation/screens/lyric_editor_screen.dart';
import '../features/lyrics/presentation/screens/review_inbox_screen.dart';
import '../features/player/domain/models/play_history.dart';
import '../features/player/presentation/playback_screen_dependencies.dart';
import '../features/player/presentation/screens/listen_home_screen.dart';
import '../features/player/presentation/screens/local_music_library_shell.dart';
import '../features/player/presentation/screens/mobile_lyrics_screen.dart';
import '../features/player/presentation/screens/now_playing_screen.dart';
import '../features/player/presentation/screens/player_screen.dart';
import '../features/player/presentation/screens/quick_play_screen.dart';
import '../features/project/presentation/screens/project_detail_screen.dart';
import '../features/project/presentation/screens/project_list_screen.dart';
import '../features/project/presentation/screens/project_trash_screen.dart';
import '../features/settings/presentation/screens/settings_screen.dart';
import '../features/transcription/presentation/screens/movie_subtitle_workshop_screen.dart';
import '../features/transfer/presentation/screens/desktop_media_transfer_hub_screen.dart';
import '../features/transfer/presentation/screens/media_hub_qr_scanner_screen.dart';
import '../features/transfer/presentation/screens/mobile_media_transfer_hub_screen.dart';
import '../features/transfer/presentation/screens/mobile_remote_library_shell.dart';
import 'app_services.dart';
import 'discover_assembly.dart';
import 'home_assembly.dart';
import 'local_library_assembly.dart';
import 'lyric_editor_assembly.dart';
import 'playback_assembly.dart';
import 'screen_assembly.dart';
import 'transfer_assembly.dart';
import 'transcription_assembly.dart';

/// The routing table: route name in, screen out.
///
/// This is assembly, not navigation. It was `AppRouter.onGenerateRoute`, a
/// static function that reached into the service locator for the one route that
/// needs live state (`/quick-play`). Taking [services] as a constructor argument
/// keeps that lookup explicit and lets a screen be handed exactly the
/// dependencies it declares instead of finding them itself (Phase 4.2).
class AppRouter {
  const AppRouter(this.services, {this.listeningHome = false});

  final AppServices services;

  /// Whether this is the phone: the root route is the listening home rather
  /// than the project dashboard (decision D-041), and since a phone cannot run
  /// recognition (D-058), 歌词 is [MobileLyricsScreen] and the recognition
  /// and project routes (`/dashboard`, `/import`, a project's page and its
  /// lyric editor) land on that page or on the project's player instead.
  final bool listeningHome;

  Route<dynamic> _mobileLyrics(RouteSettings settings) => _fadeRoute(
    MobileLyricsScreen(
      dependencies: assembleLocalLibraryDependencies(services),
    ),
    settings,
  );

  /// The music library is one screen with five sections; each route only
  /// differs in which section (and, for songs, which smart view) is selected.
  Widget _libraryShell(LibraryShellTarget target, {String? playlistId}) {
    return LocalMusicLibraryShell(
      initialIndex: target.index,
      initialSmartView: target.smartView,
      initialPlaylistId: playlistId,
      dependencies: assembleLocalLibraryDependencies(services),
    );
  }

  Route<dynamic> onGenerateRoute(RouteSettings settings) {
    final uri = Uri.parse(settings.name ?? Routes.home);

    final section = LocalMusicLibraryShell.targetFor(uri.path);
    if (section != null) {
      final playlistId = uri.queryParameters['playlist'];
      return _fadeRoute(
        _libraryShell(section, playlistId: playlistId),
        settings,
      );
    }

    switch (uri.path) {
      case Routes.home when listeningHome:
        return _fadeRoute(
          ListenHomeScreen(
            dependencies: assembleLocalLibraryDependencies(services),
          ),
          settings,
        );

      case Routes.dashboard when listeningHome:
      case Routes.import when listeningHome:
      case Routes.review when listeningHome:
      case Routes.projects when listeningHome:
      case Routes.projectTrash when listeningHome:
      case Routes.movieSubtitleWorkshop when listeningHome:
        return _mobileLyrics(settings);

      case Routes.home:
        return _fadeRoute(_libraryShell(const LibraryShellTarget(0)), settings);

      case Routes.dashboard:
        return _fadeRoute(
          DashboardScreen(
            dependencies: assembleDashboardDependencies(services),
          ),
          settings,
        );

      case Routes.import:
        return _fadeRoute(
          TranscriptionReadyImportScreen(
            dependencies: assembleTranscriptionImportDependencies(services),
          ),
          settings,
        );

      case Routes.movieSubtitleWorkshop:
        return _fadeRoute(
          MovieSubtitleWorkshopScreen(
            dependencies: assembleMovieSubtitleWorkshopDependencies(services),
          ),
          settings,
        );

      case Routes.quickPlay:
        // The same rules the dashboard uses before it pushes, so a bare
        // `/quick-play` lands where a tap would (audit N-01).
        final history = settings.arguments is PlayHistory
            ? settings.arguments as PlayHistory
            : null;
        final current =
            services.playbackSessionService.currentState.currentItem;
        final destination = PlaybackDestination.resolve(
          hasCurrent: current != null,
          projectId: current?.projectId,
          isRemoteStream: current?.isRemoteStream ?? false,
          resumingHistory: history != null,
        );
        final screen = switch (destination) {
          PlaybackDestination.nowPlaying => NowPlayingScreen(
            dependencies: assembleNowPlayingDependencies(services),
          ),
          PlaybackDestination.library => _libraryShell(
            const LibraryShellTarget(0),
          ),
          // A local song, a resumed history entry, or a project song, which
          // the local player hands over to its project player.
          _ => QuickPlayScreen(
            initialHistory: history,
            dependencies: assembleLocalLibraryDependencies(services),
          ),
        };
        return _fadeRoute(screen, settings);

      case Routes.nowPlaying:
        final args = settings.arguments is NowPlayingRouteArgs
            ? settings.arguments as NowPlayingRouteArgs
            : const NowPlayingRouteArgs();
        return _fadeRoute(
          NowPlayingScreen(
            dependencies: assembleNowPlayingDependencies(services),
            initialShowLyrics: args.showLyrics,
          ),
          settings,
        );

      case Routes.projects:
        return _fadeRoute(
          ProjectListScreen(
            dependencies: assembleProjectListDependencies(services),
            duplicatesOnly: uri.queryParameters['duplicates'] == '1',
          ),
          settings,
        );

      case Routes.projectTrash:
        return _fadeRoute(
          ProjectTrashScreen(service: assembleProjectDeletionService(services)),
          settings,
        );

      case Routes.review:
        final deletionService = assembleProjectDeletionService(services);
        return _fadeRoute(
          ReviewInboxScreen(
            projectRepository: services.projectRepository,
            onDeleteProject: (project) async {
              await deletionService.delete(project);
              return true;
            },
          ),
          settings,
        );

      case Routes.settings:
        return _fadeRoute(
          SettingsScreen(
            dependencies: assembleSettingsScreenDependencies(services),
          ),
          settings,
        );

      case Routes.mediaSharing:
        return _fadeRoute(
          DesktopMediaTransferHubScreen(
            dependencies: assembleDesktopMediaHubDependencies(services),
          ),
          settings,
        );

      case Routes.remoteLibrary:
        return _fadeRoute(
          MobileMediaTransferHubScreen(
            dependencies: assembleMobileMediaTransferDependencies(services),
          ),
          settings,
        );

      case Routes.remoteBrowse:
        return _fadeRoute(
          MobileRemoteLibraryShell(
            dependencies: assembleMobileRemoteLibraryDependencies(services),
          ),
          settings,
        );

      case Routes.mediaHubScanner:
        return _fadeRoute(const MediaHubQrScannerScreen(), settings);

      case Routes.discover:
        return _fadeRoute(
          MobileOpenAudioDiscoverScreen(
            dependencies: assembleOpenAudioDiscoverDependencies(services),
            initialOpenPlaylistDownload:
                uri.queryParameters['action'] == 'playlist-download',
          ),
          settings,
        );

      default:
        if (uri.pathSegments.length >= 2 && uri.pathSegments[0] == 'project') {
          final projectId = uri.pathSegments[1];

          // A phone has no project page and no lyric editor (D-058): both
          // open the project's player, which shows its lyrics.
          final playerOnly =
              listeningHome &&
              (uri.pathSegments.length == 2 ||
                  (uri.pathSegments.length == 3 &&
                      uri.pathSegments[2] == 'lyrics'));
          if (playerOnly) {
            return _fadeRoute(
              PlayerScreen(
                projectId: projectId,
                dependencies: assemblePlayerScreenDependencies(services),
              ),
              settings,
            );
          }

          if (uri.pathSegments.length == 2) {
            return _fadeRoute(
              ProjectDetailScreen(
                projectId: projectId,
                dependencies: assembleProjectDetailDependencies(services),
              ),
              settings,
            );
          }

          if (uri.pathSegments.length == 3) {
            switch (uri.pathSegments[2]) {
              case 'lyrics':
                return _fadeRoute(
                  LyricEditorScreen(
                    projectId: projectId,
                    dependencies: assembleLyricEditorDependencies(services),
                  ),
                  settings,
                );
              case 'player':
                return _fadeRoute(
                  PlayerScreen(
                    projectId: projectId,
                    dependencies: assemblePlayerScreenDependencies(services),
                  ),
                  settings,
                );
            }
          }
        }

        // An unknown name used to open the dashboard silently (audit R-04);
        // say so instead, and leave a trace for bug reports.
        final requested = settings.name ?? uri.toString();
        appLog.warning('router', 'Unknown route: $requested');
        return _fadeRoute(RouteNotFoundScreen(routeName: requested), settings);
    }
  }

  static PageRoute<T> _fadeRoute<T>(Widget child, RouteSettings settings) {
    return PageRouteBuilder<T>(
      settings: settings,
      pageBuilder: (context, animation, secondaryAnimation) => child,
      transitionsBuilder: (context, animation, secondaryAnimation, child) {
        return FadeTransition(
          opacity: CurvedAnimation(parent: animation, curve: Curves.easeInOut),
          child: child,
        );
      },
      transitionDuration: const Duration(milliseconds: 200),
    );
  }
}
