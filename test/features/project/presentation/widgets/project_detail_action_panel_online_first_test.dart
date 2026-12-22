import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';
import 'package:lyric_forge_ktv/features/project/presentation/widgets/project_audio_sources_section.dart';
import 'package:lyric_forge_ktv/features/project/presentation/widgets/project_detail_action_panel.dart';

ProjectManifest _emptyProject() => ProjectManifest(
  id: 'p-online-first',
  name: 'The Doors - Roadhouse Blues',
  artist: 'The Doors',
  createdAt: DateTime(2026, 12, 22),
  updatedAt: DateTime(2026, 12, 22),
  audioAsset: const AudioAsset(
    originalPath: r'C:\tmp\roadhouse.flac',
    format: 'flac',
    duration: Duration(minutes: 4),
  ),
);

Widget _panel({
  required ProjectManifest project,
  VoidCallback? onFetchOnlineLyrics,
  VoidCallback? onImportLyricsFile,
  VoidCallback? onTranscribe,
}) {
  return MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: ProjectDetailActionPanel(
          project: project,
          isDesktop: true,
          isTranscribing: false,
          isImportingStem: false,
          isImportingVocal: false,
          audioSourcesExpanded: false,
          onAudioSourcesExpandedChanged: (_) {},
          onImportAccompaniment: () {},
          onImportVocal: () {},
          generation: const AccompanimentGenerationView(
            running: false,
            progress: 0,
            message: '',
          ),
          onTranscribe: onTranscribe ?? () {},
          onSungLanguageChanged: (_) {},
          onCancelTranscription: () {},
          onConfigureTranscription: () {},
          onOpenEditor: () {},
          onFetchOnlineLyrics: onFetchOnlineLyrics,
          onImportLyricsFile: onImportLyricsFile,
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('无歌词工程优先展示联网一键配词与导入文件，本地 ASR 降级为按需次级按钮', (tester) async {
    var online = 0;
    var importFile = 0;
    var asr = 0;

    await tester.pumpWidget(
      _panel(
        project: _emptyProject(),
        onFetchOnlineLyrics: () => online++,
        onImportLyricsFile: () => importFile++,
        onTranscribe: () => asr++,
      ),
    );

    expect(find.text('联网一键配词'), findsOneWidget);
    expect(find.text('导入歌词文件（LRC/TXT）'), findsOneWidget);
    expect(find.text('本地语音识别（按需）'), findsOneWidget);
    expect(find.text('生成歌词'), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey('project_detail_fetch_online_lyrics')),
    );
    await tester.tap(
      find.byKey(const ValueKey('project_detail_import_lyrics_file')),
    );
    await tester.tap(
      find.byKey(const ValueKey('project_detail_local_asr_button')),
    );
    expect(online, 1);
    expect(importFile, 1);
    expect(asr, 1);
  });

  testWidgets('未注入联网配词回调时保留原有生成歌词主按钮', (tester) async {
    await tester.pumpWidget(_panel(project: _emptyProject()));

    expect(find.text('生成歌词'), findsOneWidget);
    expect(find.text('联网一键配词'), findsNothing);
  });
}
