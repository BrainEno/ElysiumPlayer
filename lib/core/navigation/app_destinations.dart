import 'package:flutter/material.dart';

import 'routes.dart';

/// The four places the app can be, as far as the user is concerned.
///
/// Before this existed the app was three disconnected worlds wired together by
/// buttons on the dashboard: the music library, the KTV/proofreading flow, and
/// device transfer. There was no persistent way to say "take me back", so the
/// only route home was the back stack — which by then could be six screens deep
/// and, after an import, was simply wrong.
///
/// Device transfer did not become a destination: it is something you do from
/// inside the library, not a place you live. It stays reachable from both the
/// library shell and the dashboard header.
/// The five top-level places on desktop, ordered player-first:
/// 音乐库 (default home) and 发现 sit at the top for everyday listening and
/// music acquisition, followed by 工程 and 校对 for lyric workbench workflows,
/// and 设置 at the bottom.
enum AppDestination { library, discover, projects, review, settings }

extension AppDestinationX on AppDestination {
  String get label => switch (this) {
    AppDestination.library => '音乐库',
    AppDestination.discover => '发现',
    AppDestination.projects => '工程',
    AppDestination.review => '校对',
    AppDestination.settings => '设置',
  };

  IconData get icon => switch (this) {
    AppDestination.library => Icons.library_music_outlined,
    AppDestination.discover => Icons.explore_outlined,
    AppDestination.projects => Icons.library_books_outlined,
    AppDestination.review => Icons.spellcheck_rounded,
    AppDestination.settings => Icons.settings_outlined,
  };

  IconData get selectedIcon => switch (this) {
    AppDestination.library => Icons.library_music_rounded,
    AppDestination.discover => Icons.explore_rounded,
    AppDestination.projects => Icons.library_books_rounded,
    AppDestination.review => Icons.fact_check_rounded,
    AppDestination.settings => Icons.settings_rounded,
  };

  /// Route to open when the destination is chosen.
  String get route => switch (this) {
    AppDestination.library => Routes.home,
    AppDestination.discover => Routes.discover,
    AppDestination.projects => Routes.dashboard,
    AppDestination.review => Routes.review,
    AppDestination.settings => Routes.settings,
  };

  /// One-sentence explanation for tooltips and accessibility labels.
  String get description => switch (this) {
    AppDestination.library => '本机的歌曲、艺人、专辑与歌单',
    AppDestination.discover => '多源音频发现、歌单导入与自动下载',
    AppDestination.projects => '歌词工程、导入歌曲与识别任务',
    AppDestination.review => '挑选需要校对的歌词',
    AppDestination.settings => '外观主题、识别环境、诊断与试识别',
  };
}

/// Which destination a route belongs to, for highlighting the right entry.
///
/// Returns null for routes that belong to none — device transfer, the
/// full-screen player, and the immersive KTV view. Those screens hide the
/// navigation entirely, so "nothing is selected" never reaches the user.
AppDestination? destinationForRoute(String? routeName) {
  if (routeName == null || routeName.isEmpty) return null;
  final path = Uri.parse(routeName).path;

  if (path == Routes.review) return AppDestination.review;
  if (path == Routes.settings) return AppDestination.settings;
  if (path == Routes.discover) return AppDestination.discover;

  if (path == Routes.home ||
      path == Routes.library ||
      path.startsWith('${Routes.library}/') ||
      path == Routes.collections ||
      path == Routes.playlists ||
      path == Routes.quickPlay ||
      path == Routes.nowPlaying) {
    return AppDestination.library;
  }

  if (path == Routes.dashboard ||
      path == Routes.import ||
      path == Routes.projects ||
      path == Routes.projectTrash ||
      path == Routes.movieSubtitleWorkshop) {
    return AppDestination.projects;
  }

  // `/project/:id` is a project; `/project/:id/lyrics` is where proofreading
  // happens, so it highlights 校对; `/project/:id/player` is listening mode, so
  // it highlights 音乐库 rather than dragging the user into 工程.
  if (path.startsWith('/project/')) {
    if (path.endsWith('/lyrics')) return AppDestination.review;
    if (path.endsWith('/player')) return AppDestination.library;
    return AppDestination.projects;
  }

  return null;
}
