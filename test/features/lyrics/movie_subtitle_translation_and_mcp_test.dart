import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/formats/lyric_format_codec.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/subtitle_translation_mcp_tools.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/movie_subtitle_translation_service.dart';
import 'package:lyric_forge_ktv/features/project/data/repositories/memory_project_repository.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/movie_subtitle_models.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';

void main() {
  LyricDocument sampleDoc() => const LyricDocument(
    language: 'cs',
    lines: <LyricLine>[
      LyricLine(
        id: 'sub-0001',
        startTime: Duration(seconds: 1),
        endTime: Duration(seconds: 3),
        text: 'Všechno je zkažené.',
      ),
      LyricLine(
        id: 'sub-0002',
        startTime: Duration(seconds: 4),
        endTime: Duration(seconds: 6),
        text: 'Tak budeme taky zkažené.',
      ),
      LyricLine(
        id: 'sub-0003',
        startTime: Duration(seconds: 7),
        endTime: Duration(seconds: 9),
        text: 'Dobře, pojďme!',
      ),
    ],
  );

  group('LyricLine.translation backward compatibility', () {
    test(
      'omits translation in JSON when null and round-trips when populated',
      () {
        const plain = LyricLine(
          id: 'sub-0001',
          startTime: Duration(seconds: 1),
          endTime: Duration(seconds: 2),
          text: 'Bonjour',
        );
        expect(plain.toJson().containsKey('translation'), isFalse);

        final translated = plain.copyWith(translation: '你好');
        final json = translated.toJson();
        expect(json['translation'], '你好');
        expect(LyricLine.fromJson(json).translation, '你好');
        expect(translated.copyWith(clearTranslation: true).translation, isNull);
      },
    );
  });

  group('MovieSubtitleTranslationService', () {
    test('exports numbered timestamp-free batches with glossary prompt', () {
      final batches = MovieSubtitleTranslationService.exportTranslationBatches(
        sampleDoc(),
        batchSize: 10,
        sourceLanguage: 'cs',
        glossary: const SubtitleGlossary(
          filmTitle: '雏菊 (Sedmikrásky)',
          director: 'Věra Chytilová',
          year: '1966',
          terms: <String, String>{'Marie': '玛丽'},
        ),
      );
      expect(batches, hasLength(1));
      expect(batches.first.promptText, contains('雏菊 (Sedmikrásky)'));
      expect(batches.first.promptText, contains('Marie -> 玛丽'));
      expect(batches.first.linesText, contains('[0001] Všechno je zkažené.'));
      expect(batches.first.linesText, isNot(contains('-->')));
    });

    test(
      'parses pasted numbered translations without altering timestamps or source text',
      () {
        const pasted = '''
[0001] 一切都腐烂了。
0002. 那我们也一起堕落吧。
[0099] 多余越界行
''';
        final report =
            MovieSubtitleTranslationService.parseAndBackfillTranslations(
              sampleDoc(),
              pasted,
            );
        expect(report.matchedCount, 2);
        expect(report.missingIndices, <int>[3]);
        expect(report.extraIndices, <int>[99]);
        expect(report.updatedDocument.lines[0].translation, '一切都腐烂了。');
        expect(report.updatedDocument.lines[0].text, 'Všechno je zkažené.');
        expect(
          report.updatedDocument.lines[0].startTime,
          const Duration(seconds: 1),
        );
        expect(report.updatedDocument.lines[1].translation, '那我们也一起堕落吧。');
        expect(report.updatedDocument.lines[2].translation, isNull);
      },
    );

    test(
      'serializes all 4 export modes in SRT and VTT and suggests sibling path',
      () {
        final doc = sampleDoc().copyWith(
          lines: <LyricLine>[
            sampleDoc().lines[0].copyWith(translation: '一切都腐烂了。'),
            sampleDoc().lines[1].copyWith(translation: '那我们也一起堕落吧。'),
          ],
        );

        final bilingualSrt = MovieSubtitleTranslationService.serializeSubtitle(
          doc,
          format: LyricFileFormat.srt,
          mode: MovieSubtitleExportMode.bilingualTranslatedTop,
        );
        expect(bilingualSrt, contains('一切都腐烂了。\nVšechno je zkažené.'));
        expect(bilingualSrt, contains('00:00:01,000 --> 00:00:03,000'));

        final zhOnlyVtt = MovieSubtitleTranslationService.serializeSubtitle(
          doc,
          format: LyricFileFormat.vtt,
          mode: MovieSubtitleExportMode.translatedOnly,
        );
        expect(zhOnlyVtt, startsWith('WEBVTT'));
        expect(zhOnlyVtt, contains('一切都腐烂了。'));
        expect(zhOnlyVtt, isNot(contains('Všechno je zkažené.')));

        final origOnly = MovieSubtitleTranslationService.serializeSubtitle(
          doc,
          format: LyricFileFormat.srt,
          mode: MovieSubtitleExportMode.originalOnly,
        );
        expect(origOnly, contains('Všechno je zkažené.'));
        expect(origOnly, isNot(contains('一切都腐烂了。')));

        final suggested = MovieSubtitleTranslationService.suggestOutputPath(
          sourceVideoPath: '/movies/Sedmikrasky.1966.mkv',
          format: LyricFileFormat.srt,
          mode: MovieSubtitleExportMode.bilingualTranslatedTop,
          targetLanguage: 'zh',
        );
        expect(suggested, '/movies/Sedmikrasky.1966.zh-bilingual.srt');
      },
    );
  });

  group('SubtitleTranslationMcpTools end-to-end', () {
    late MemoryProjectRepository repo;
    late Map<String, String> writtenFiles;
    late List<String> updatedProjectIds;
    late SubtitleTranslationMcpTools mcpTools;
    late ProjectManifest project;

    setUp(() async {
      repo = MemoryProjectRepository();
      writtenFiles = <String, String>{};
      updatedProjectIds = <String>[];
      final created = await repo.createProject(name: 'Sedmikrásky');
      const meta = MovieSubtitleProjectMetadata(
        sourceVideoPath: '/movies/Sedmikrasky.1966.mkv',
        sourceLanguage: 'cs',
        targetLanguage: 'zh',
      );
      project = await repo.updateProject(
        created.copyWith(
          lyricDocument: sampleDoc(),
          metadata: meta.mergeIntoProjectMetadata(created.metadata),
        ),
      );
      mcpTools = SubtitleTranslationMcpTools(
        repository: repo,
        fileWriter: (path, content) async {
          writtenFiles[path] = content;
        },
        onProjectUpdated: updatedProjectIds.add,
      );
    });

    Future<Map<String, dynamic>> callTool(
      String name,
      Map<String, dynamic> args,
    ) async {
      final tool = mcpTools.tools().firstWhere((t) => t.name == name);
      return await tool.handler(args);
    }

    test(
      'runs full MCP loop: status -> glossary -> batch -> apply -> revision guard -> export',
      () async {
        // 1. Check initial status
        final status0 = await callTool('get_subtitle_translation_status', {
          'projectId': project.id,
        });
        expect(status0['totalLines'], 3);
        expect(status0['translatedLines'], 0);
        expect(status0['untranslatedLines'], 3);

        // 2. Set glossary
        final glossaryRes = await callTool('set_subtitle_glossary', {
          'projectId': project.id,
          'filmTitle': '雏菊',
          'director': 'Věra Chytilová',
          'glossary': {'Marie': '玛丽'},
        });
        final revAfterGlossary = glossaryRes['revision'] as int;
        expect(revAfterGlossary, greaterThan(project.revision));

        // 3. Read batch 1 (lines 1..2)
        final batch1 = await callTool('get_subtitle_batch', {
          'projectId': project.id,
          'offset': 0,
          'limit': 2,
        });
        expect((batch1['lines'] as List), hasLength(2));
        expect((batch1['glossary'] as Map)['filmTitle'], '雏菊');

        // 4. Revision guard rejects stale revision
        await expectLater(
          () => callTool('apply_subtitle_translations', {
            'projectId': project.id,
            'expectedRevision': project.revision, // stale
            'translations': [
              {'lineId': 'sub-0001', 'translation': '一切都腐烂了。'},
            ],
          }),
          throwsStateError,
        );

        // 5. Apply translations for lines 1..2 with current revision
        final apply1 = await callTool('apply_subtitle_translations', {
          'projectId': project.id,
          'expectedRevision': revAfterGlossary,
          'translations': [
            {'lineId': 'sub-0001', 'translation': '一切都腐烂了。'},
            {'lineId': 'sub-0002', 'translation': '那我们也一起堕落吧。'},
          ],
        });
        expect(apply1['appliedCount'], 2);
        expect(apply1['translatedLines'], 2);
        expect(apply1['untranslatedLines'], 1);
        final revAfterApply1 = apply1['revision'] as int;

        // 6. Read remaining batch with contextBefore=2
        final batch2 = await callTool('get_subtitle_batch', {
          'projectId': project.id,
          'offset': 2,
          'limit': 10,
          'contextBefore': 2,
        });
        expect((batch2['contextBefore'] as List), hasLength(2));
        expect(
          ((batch2['contextBefore'] as List).first as Map)['translation'],
          '一切都腐烂了。',
        );
        expect((batch2['lines'] as List), hasLength(1));

        // 7. Apply final line & verify timestamps/original text untouched
        final apply2 = await callTool('apply_subtitle_translations', {
          'projectId': project.id,
          'expectedRevision': revAfterApply1,
          'translations': [
            {'lineId': 'sub-0003', 'translation': '好吧，走吧！'},
          ],
        });
        expect(apply2['untranslatedLines'], 0);

        final persisted = await repo.getProjectById(project.id);
        expect(persisted!.lyricDocument!.lines[0].text, 'Všechno je zkažené.');
        expect(
          persisted.lyricDocument!.lines[0].startTime,
          const Duration(seconds: 1),
        );
        expect(
          persisted.metadata.containsKey(
            SubtitleTranslationMcpTools.undoSnapshotMetadataKey,
          ),
          isTrue,
        );

        // 8. Export bilingual SRT via MCP
        final exportRes = await callTool('export_subtitle_file', {
          'projectId': project.id,
          'format': 'srt',
          'mode': 'bilingual_translated_top',
        });
        expect(
          exportRes['outputPath'],
          '/movies/Sedmikrasky.1966.zh-bilingual.srt',
        );
        expect(
          writtenFiles['/movies/Sedmikrasky.1966.zh-bilingual.srt'],
          contains('好吧，走吧！\nDobře, pojďme!'),
        );
        expect(updatedProjectIds, contains(project.id));

        // 9. Verify translate_movie_subtitles prompt exists and resolves
        final prompt = mcpTools.prompts().firstWhere(
          (p) => p.name == 'translate_movie_subtitles',
        );
        final promptResult = await prompt.handler({'projectId': project.id});
        final messages = promptResult['messages'] as List;
        expect(messages, isNotEmpty);
        final firstText =
            ((messages.first as Map)['content'] as Map)['text'] as String;
        expect(firstText, contains('get_subtitle_batch'));
        expect(firstText, contains(project.id));
      },
    );
  });
}
