import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../features/lyrics/data/services/online_lyric_diagnostics_service.dart';
import '../features/lyrics/domain/online/source_health.dart';
import 'lyric_editor_assembly.dart';

/// Builds the 联网歌词源自检与校对落点 facade (round 69).
///
/// One shared instance for the whole app: the settings entry, the editor's
/// 一键校对 journal and the diagnostics report sections must all see the
/// same stores (the workbench singleton lesson from round 68).
OnlineLyricDiagnosticsService? _shared;

OnlineLyricDiagnosticsService buildOnlineLyricDiagnostics() {
  return _shared ??= OnlineLyricDiagnosticsService(
    directory: () async {
      final support = await getApplicationSupportDirectory();
      return Directory(
        '${support.path}${Platform.pathSeparator}online_lyric_diagnostics',
      );
    },
    // The same source stack 一键校对 searches with; the probe only sends
    // its fixed public song metadata, never project content.
    probe: OnlineLyricSourceHealthProbe(
      sources: buildOnlineLyricSearch().sources,
    ),
  );
}
