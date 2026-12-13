import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';
import 'package:lyric_forge_ktv/features/project/presentation/widgets/project_audio_sources_section.dart';
import 'package:lyric_forge_ktv/features/project/presentation/widgets/project_detail_action_panel.dart';

ProjectManifest _project() => ProjectManifest(
  id: 'project',
  name: '夜航',
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
  currentStage: ProcessingStage.lyricsEdited,
  lyricDocument: const LyricDocument(
    language: 'zh',
    lines: [
      LyricLine(
        text: '夜航',
        startTime: Duration.zero,
        endTime: Duration(seconds: 2),
      ),
    ],
  ),
);

Widget _panel({required VoidCallback? onExport}) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: ProjectDetailActionPanel(
        project: _project(),
        isDesktop: true,
        isTranscribing: false,
        isImportingStem: false,
        isImportingVocal: false,
        audioSourcesExpanded: false,
        onAudioSourcesExpandedChanged: (_) {},
        onImportAccompaniment: () {},
        onImportVocal: () {},
        generation: AccompanimentGenerationView.none,
        onTranscribe: () {},
        onSungLanguageChanged: (_) {},
        onCancelTranscription: () {},
        onConfigureTranscription: () {},
        onOpenEditor: () {},
        onExport: onExport,
      ),
    ),
  ),
);

void main() {
  testWidgets('导出歌词按钮调用注入的导出动作 (D-089)', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var calls = 0;
    await tester.pumpWidget(_panel(onExport: () => calls++));

    await tester.tap(find.text('导出歌词'));
    await tester.pump();

    expect(calls, 1);
  });

  testWidgets('没有导出动作时不显示导出歌词', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_panel(onExport: null));

    expect(find.text('导出歌词'), findsNothing);
  });
}
