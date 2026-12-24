import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/asr_evidence_audio_verifier.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/asr_process_supervisor.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/high_quality_transcription_service.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/asr_engine_run_record.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/independent_asr_evidence.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/fusion_timing_evidence.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_degradation.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/transcription_service.dart';

void main() {
  group('HighQualityTranscriptionService', () {
    late Directory tempDirectory;

    setUp(() async {
      tempDirectory = await Directory.systemTemp.createTemp('lyric_forge_asr_');
    });

    tearDown(() async {
      if (await tempDirectory.exists()) {
        await tempDirectory.delete(recursive: true);
      }
    });

    test(
      'fusion timing snapshots distinguish replacement, additions and repeated chorus in either engine order',
      () async {
        for (final order in TranscriptionEngineOrder.values) {
          final primaryLines = <LyricLine>[
            const LyricLine(
              text: 'hello hello hello hello',
              startTime: Duration(seconds: 1),
              endTime: Duration(seconds: 4),
              confidence: 35,
            ),
            const LyricLine(
              text: '副歌 🎵',
              startTime: Duration(seconds: 10),
              endTime: Duration(seconds: 12),
              confidence: 90,
            ),
            const LyricLine(
              text: '副歌 🎵',
              startTime: Duration(seconds: 20),
              endTime: Duration(seconds: 22),
              confidence: 90,
            ),
          ];
          final secondaryLines = <LyricLine>[
            const LyricLine(
              text: 'yellow submarine',
              startTime: Duration(milliseconds: 1100),
              endTime: Duration(milliseconds: 3900),
              confidence: 92,
            ),
            const LyricLine(
              text: 'new lyric',
              startTime: Duration(seconds: 6),
              endTime: Duration(seconds: 7),
              confidence: 92,
            ),
            const LyricLine(
              text: '副歌 🎵',
              startTime: Duration(seconds: 10),
              endTime: Duration(seconds: 12),
              confidence: 90,
            ),
            const LyricLine(
              text: '副歌 🎵',
              startTime: Duration(seconds: 20),
              endTime: Duration(seconds: 22),
              confidence: 90,
            ),
          ];
          final qwenPrimary = order == TranscriptionEngineOrder.qwenPrimary;
          final service = HighQualityTranscriptionService(
            primary: _FakeTranscriptionService(
              result: _resultLines(qwenPrimary ? primaryLines : secondaryLines),
            ),
            fallback: _FakeTranscriptionService(
              result: _resultLines(qwenPrimary ? secondaryLines : primaryLines),
            ),
          );
          try {
            final result = await service.transcribe(
              _request(tempDirectory.path, engineOrder: order),
            );
            final document = LyricDocument.fromJson(
              jsonDecode(jsonEncode(result.lyrics.toJson()))
                  as Map<String, dynamic>,
            );
            expect(document.lines.map((l) => l.text), [
              'yellow submarine',
              'new lyric',
              '副歌 🎵',
              '副歌 🎵',
            ]);
            final changed = FusionTimingEvidence.forLine(document, 0)!;
            expect(changed['primaryTextChanged'], isTrue);
            expect(changed['needsRealignment'], isTrue);
            expect(
              changed['timedTextHash'],
              FusionTimingEvidence.textHash(primaryLines[0].text),
            );
            expect(
              changed['finalTextHash'],
              FusionTimingEvidence.textHash('yellow submarine'),
            );
            expect(changed['alignedTextHash'], isNull);
            final inserted = FusionTimingEvidence.forLine(document, 1)!;
            expect(inserted['secondaryOnly'], isTrue);
            expect(inserted['primaryTextChanged'], isNull);
            expect(inserted['needsRealignment'], isTrue);
            for (final index in [2, 3]) {
              final evidence = FusionTimingEvidence.forLine(document, index)!;
              expect(evidence['primaryTextChanged'], isFalse);
              expect(evidence['needsRealignment'], isFalse);
              expect(
                evidence['finalTextHash'],
                FusionTimingEvidence.textHash('副歌 🎵'),
              );
            }
            final edited = document.copyWith(
              lines: [...document.lines]
                ..[0] = document.lines[0].copyWith(text: 'human edit'),
            );
            expect(FusionTimingEvidence.forLine(edited, 0), isNull);
            final retimed = document.copyWith(
              lines: [...document.lines]
                ..[2] = document.lines[2].copyWith(
                  startTime: const Duration(seconds: 11),
                ),
            );
            expect(FusionTimingEvidence.forLine(retimed, 2), isNull);
            expect(
              FusionTimingEvidence.forLine(
                document.copyWith(lines: document.lines.reversed.toList()),
                0,
              ),
              isNull,
            );
          } finally {
            await service.dispose();
          }
        }
      },
    );

    test('source hashes bind evidence to the selected audio bytes', () async {
      final input = File('${tempDirectory.path}/source.wav');
      final bytes = List<int>.filled(128, 3);
      const lyric = LyricLine(
        text: 'hello',
        startTime: Duration.zero,
        endTime: Duration(seconds: 1),
      );
      for (final order in TranscriptionEngineOrder.values) {
        await input.writeAsBytes(bytes);
        final service = HighQualityTranscriptionService(
          primary: _FakeTranscriptionService(result: _result(lyric)),
          fallback: _FakeTranscriptionService(result: _result(lyric)),
          processSupervisor: AsrProcessSupervisor(
            startProcess: (_, args) async {
              await File(args.last).writeAsBytes(List<int>.filled(128, 9));
              final process = _FakeProcess();
              Timer.run(() => process.finish(0));
              return process;
            },
          ),
        );
        try {
          final result = await service.transcribe(
            _request(
              tempDirectory.path,
              engineOrder: order,
              includeNormalizedInput: false,
              inputAudioPath: input.path,
            ),
          );
          final raw =
              result.lyrics.metadata[IndependentAsrEvidence.metadataKey];
          final evidence = IndependentAsrEvidence.tryParse(raw);
          expect(
            evidence?.sourceAudioSha256,
            await hashAsrAudioFile(input.path),
          );
          expect(
            await const AsrEvidenceAudioVerifier().verify(
              rawEvidence: raw,
              currentAudioPath: input.path,
            ),
            AsrEvidenceAudioStatus.audioMatches,
          );
          await input.writeAsBytes(List<int>.filled(128, 4));
          expect(
            await const AsrEvidenceAudioVerifier().verify(
              rawEvidence: raw,
              currentAudioPath: input.path,
            ),
            AsrEvidenceAudioStatus.audioChanged,
          );
        } finally {
          await service.dispose();
        }
      }
    });

    test(
      'source replacement or deletion during recognition stays unverified',
      () async {
        const lyric = LyricLine(
          text: 'hello',
          startTime: Duration.zero,
          endTime: Duration(seconds: 1),
        );
        for (final order in TranscriptionEngineOrder.values) {
          for (final delete in [false, true]) {
            final input = File('${tempDirectory.path}/mutable.wav');
            await input.writeAsBytes(List<int>.filled(128, 3));
            final service = HighQualityTranscriptionService(
              primary: _FakeTranscriptionService(
                result: _result(lyric),
                onTranscribe: () async {
                  if (delete) {
                    await input.delete();
                  } else {
                    await input.writeAsBytes(List<int>.filled(128, 4));
                  }
                },
              ),
              fallback: _FakeTranscriptionService(result: _result(lyric)),
              processSupervisor: AsrProcessSupervisor(
                startProcess: (_, args) async {
                  await File(args.last).writeAsBytes(List<int>.filled(128, 9));
                  final process = _FakeProcess();
                  Timer.run(() => process.finish(0));
                  return process;
                },
              ),
            );
            try {
              final result = await service.transcribe(
                _request(
                  tempDirectory.path,
                  engineOrder: order,
                  includeNormalizedInput: false,
                  inputAudioPath: input.path,
                ),
              );
              final raw =
                  result.lyrics.metadata[IndependentAsrEvidence.metadataKey];
              expect(
                IndependentAsrEvidence.tryParse(raw)?.sourceAudioSha256,
                isNull,
              );
              expect(
                await const AsrEvidenceAudioVerifier().verify(
                  rawEvidence: raw,
                  currentAudioPath: input.path,
                ),
                AsrEvidenceAudioStatus.unverified,
              );
            } finally {
              await service.dispose();
            }
          }
        }
      },
    );

    test(
      'shared normalized audio changed during recognition is unverified',
      () async {
        const lyric = LyricLine(
          text: 'hello',
          startTime: Duration.zero,
          endTime: Duration(seconds: 1),
        );
        for (final order in TranscriptionEngineOrder.values) {
          final input = File('${tempDirectory.path}/source.wav');
          await input.writeAsBytes(List<int>.filled(128, 3));
          final service = HighQualityTranscriptionService(
            primary: _FakeTranscriptionService(
              result: _result(lyric),
              onTranscribe: () async {
                await File(
                  '${tempDirectory.path}/high_quality_shared_input.wav',
                ).writeAsBytes(List<int>.filled(128, 5));
              },
            ),
            fallback: _FakeTranscriptionService(result: _result(lyric)),
            processSupervisor: AsrProcessSupervisor(
              startProcess: (_, args) async {
                await File(args.last).writeAsBytes(List<int>.filled(128, 9));
                final process = _FakeProcess();
                Timer.run(() => process.finish(0));
                return process;
              },
            ),
          );
          try {
            final result = await service.transcribe(
              _request(
                tempDirectory.path,
                engineOrder: order,
                includeNormalizedInput: false,
                inputAudioPath: input.path,
              ),
            );
            final raw =
                result.lyrics.metadata[IndependentAsrEvidence.metadataKey];
            expect(
              IndependentAsrEvidence.tryParse(raw)?.sourceAudioSha256,
              isNull,
            );
          } finally {
            await service.dispose();
          }
        }
      },
    );

    test(
      'caller-supplied normalized input or preparer cannot prove source',
      () async {
        final input = File('${tempDirectory.path}/source.wav');
        await input.writeAsBytes(List<int>.filled(128, 3));
        const lyric = LyricLine(
          text: 'hello',
          startTime: Duration.zero,
          endTime: Duration(seconds: 1),
        );
        for (final providedWav in [false, true]) {
          final service = HighQualityTranscriptionService(
            primary: _FakeTranscriptionService(result: _result(lyric)),
            fallback: _FakeTranscriptionService(result: _result(lyric)),
            sharedAudioPreparer: providedWav
                ? null
                : (_) async => 'external.wav',
          );
          try {
            final result = await service.transcribe(
              _request(
                tempDirectory.path,
                includeNormalizedInput: providedWav,
                inputAudioPath: input.path,
              ),
            );
            final raw =
                result.lyrics.metadata[IndependentAsrEvidence.metadataKey];
            expect(
              IndependentAsrEvidence.tryParse(raw)?.sourceAudioSha256,
              isNull,
            );
          } finally {
            await service.dispose();
          }
        }
      },
    );

    test(
      'captures both pre-fusion transcripts for either engine order',
      () async {
        final qwenLines = <LyricLine>[
          const LyricLine(
            text: '错误',
            startTime: Duration(seconds: 1),
            endTime: Duration(seconds: 3),
            confidence: 35,
          ),
          const LyricLine(
            text: '重复的副歌',
            startTime: Duration(seconds: 10),
            endTime: Duration(seconds: 12),
            confidence: 90,
          ),
          const LyricLine(
            text: '重复的副歌',
            startTime: Duration(seconds: 20),
            endTime: Duration(seconds: 22),
            confidence: 90,
          ),
        ];
        final whisperLines = <LyricLine>[
          const LyricLine(
            text: '完整歌词',
            startTime: Duration(milliseconds: 1100),
            endTime: Duration(milliseconds: 3100),
            confidence: 95,
            confidenceSource: LyricConfidenceSource.heuristic,
          ),
          const LyricLine(
            text: '重复的副歌',
            startTime: Duration(seconds: 10),
            endTime: Duration(seconds: 12),
            confidence: 50,
            confidenceSource: LyricConfidenceSource.unscored,
          ),
        ];
        for (final order in TranscriptionEngineOrder.values) {
          final qwen = _resultLines(qwenLines);
          final whisper = _resultLines(whisperLines);
          final service = HighQualityTranscriptionService(
            primary: _FakeTranscriptionService(result: qwen),
            fallback: _FakeTranscriptionService(result: whisper),
          );
          try {
            final result = await service.transcribe(
              _request(tempDirectory.path, engineOrder: order),
            );
            final raw =
                result.lyrics.metadata[IndependentAsrEvidence.metadataKey];
            expect(raw, isNotNull);
            final encoded = jsonEncode(raw);
            expect(encoded, isNot(contains('rawJsonPath')));
            expect(encoded, isNot(contains(tempDirectory.path)));
            final evidence = IndependentAsrEvidence.tryParse(
              jsonDecode(encoded),
            );
            expect(evidence, isNotNull);
            // The snapshots survive the same document JSON round trip used by
            // project persistence, without relying on transient raw files.
            final restored = LyricDocument.fromJson(
              jsonDecode(jsonEncode(result.lyrics.toJson()))
                  as Map<String, dynamic>,
            );
            final restoredEvidence = IndependentAsrEvidence.tryParse(
              restored.metadata[IndependentAsrEvidence.metadataKey],
            );
            expect(restoredEvidence?.toJson(), evidence?.toJson());
            final primary = order == TranscriptionEngineOrder.qwenPrimary
                ? qwenLines
                : whisperLines;
            final secondary = order == TranscriptionEngineOrder.qwenPrimary
                ? whisperLines
                : qwenLines;
            expect(
              evidence!.primary.lines.map((line) => line.toJson()).toList(),
              primary.map((line) => line.toJson()).toList(),
            );
            expect(
              evidence.secondary.lines.map((line) => line.toJson()).toList(),
              secondary.map((line) => line.toJson()).toList(),
            );
            expect(
              evidence.primary.engine,
              startsWith(
                order == TranscriptionEngineOrder.qwenPrimary
                    ? 'qwen3-asr-'
                    : 'whisper.cpp-',
              ),
            );
            expect(
              evidence.secondary.engine,
              startsWith(
                order == TranscriptionEngineOrder.qwenPrimary
                    ? 'whisper.cpp-'
                    : 'qwen3-asr-',
              ),
            );
            expect(evidence.capturedAtUtc.isUtc, isTrue);
            expect(
              () => evidence.primary.lines.clear(),
              throwsUnsupportedError,
            );
          } finally {
            await service.dispose();
          }
        }
      },
    );

    test(
      'does not retain stale evidence on degraded or incomplete results',
      () async {
        final stale = TranscriptionResult(
          lyrics: const LyricDocument(
            language: 'en',
            lines: [
              LyricLine(
                text: 'existing',
                startTime: Duration.zero,
                endTime: Duration(seconds: 2),
              ),
            ],
            metadata: {
              IndependentAsrEvidence.metadataKey: {'stale': true},
            },
          ),
          normalizedAudioPath: 'normalized.wav',
          rawJsonPath: 'raw.json',
          detectedLanguage: 'en',
        );
        for (final order in TranscriptionEngineOrder.values) {
          final qwen = _FakeTranscriptionService(
            result: order == TranscriptionEngineOrder.qwenPrimary
                ? stale
                : null,
            error: order == TranscriptionEngineOrder.whisperPrimary
                ? const TranscriptionException('Qwen failure')
                : null,
          );
          final whisper = _FakeTranscriptionService(
            result: order == TranscriptionEngineOrder.whisperPrimary
                ? stale
                : null,
            error: order == TranscriptionEngineOrder.qwenPrimary
                ? const TranscriptionException('Whisper failure')
                : null,
          );
          final service = HighQualityTranscriptionService(
            primary: qwen,
            fallback: whisper,
          );
          try {
            final result = await service.transcribe(
              _request(tempDirectory.path, engineOrder: order),
            );
            expect(result.lyrics.metadata['fallbackStatus'], 'failed');
            expect(
              result.lyrics.metadata,
              isNot(contains(IndependentAsrEvidence.metadataKey)),
            );
          } finally {
            await service.dispose();
          }
        }
        final incomplete = HighQualityTranscriptionService(
          primary: _FakeTranscriptionService(result: stale),
          fallback: _FakeTranscriptionService(result: _resultLines([])),
        );
        try {
          final result = await incomplete.transcribe(
            _request(tempDirectory.path),
          );
          expect(
            result.lyrics.metadata,
            isNot(contains(IndependentAsrEvidence.metadataKey)),
          );
        } finally {
          await incomplete.dispose();
        }
      },
    );

    test(
      'highlight limit never truncates evidence or automatic replacements',
      () async {
        final original = <LyricLine>[
          for (var i = 0; i < 30; i++)
            LyricLine(
              text: 'broken $i broken',
              startTime: Duration(seconds: i * 4),
              endTime: Duration(seconds: i * 4 + 2),
              confidence: 35,
            ),
        ];
        final alternative = <LyricLine>[
          for (var i = 0; i < 30; i++)
            LyricLine(
              text: 'wonderful song $i',
              startTime: Duration(seconds: i * 4),
              endTime: Duration(seconds: i * 4 + 2),
              confidence: 95,
            ),
        ];
        for (final order in TranscriptionEngineOrder.values) {
          List<String>? previous;
          for (final limit in [8, 20]) {
            final qwen = order == TranscriptionEngineOrder.qwenPrimary
                ? original
                : alternative;
            final whisper = order == TranscriptionEngineOrder.whisperPrimary
                ? original
                : alternative;
            final service = HighQualityTranscriptionService(
              primary: _FakeTranscriptionService(result: _resultLines(qwen)),
              fallback: _FakeTranscriptionService(
                result: _resultLines(whisper),
              ),
            );
            try {
              final result = await service.transcribe(
                _request(
                  tempDirectory.path,
                  engineOrder: order,
                  maxFallbackSegments: limit,
                ),
              );
              final metadata = result.lyrics.metadata;
              final texts = result.lyrics.lines
                  .map((line) => line.text)
                  .toList();
              expect(
                texts,
                alternative.map((line) => line.text).toList(),
                reason: '$order, limit $limit',
              );
              if (previous != null) expect(texts, previous);
              previous = texts;
              expect(metadata['fallbackCandidateCount'], 30);
              expect(metadata['fallbackAppliedCount'], 30);
              expect(metadata['fallbackHighlightLimit'], limit);
              final candidates = metadata['fallbackCandidates'] as List;
              expect(candidates, hasLength(30));
              expect(
                candidates.map((entry) => (entry as Map)['lineIndex']).toSet(),
                Set<int>.from(List.generate(30, (i) => i)),
              );
            } finally {
              await service.dispose();
            }
          }
        }
      },
    );

    test(
      'shares one prepared WAV with both engines in either engine order',
      () async {
        for (final engineOrder in [
          TranscriptionEngineOrder.qwenPrimary,
          TranscriptionEngineOrder.whisperPrimary,
        ]) {
          final primary = _FakeTranscriptionService(
            result: _result(
              LyricLine(
                text: 'primary lyric',
                startTime: const Duration(seconds: 1),
                endTime: const Duration(seconds: 2),
                confidence: 80,
              ),
            ),
          );
          final fallback = _FakeTranscriptionService(
            result: _result(
              LyricLine(
                text: 'secondary lyric',
                startTime: const Duration(seconds: 3),
                endTime: const Duration(seconds: 4),
                confidence: 90,
              ),
            ),
          );
          var prepareCount = 0;
          final service = HighQualityTranscriptionService(
            primary: primary,
            fallback: fallback,
            sharedAudioPreparer: (request) async {
              prepareCount++;
              expect(request.inputAudioPath, 'unused-by-fake.wav');
              return 'generated-shared.wav';
            },
          );

          try {
            await service.transcribe(
              _request(
                tempDirectory.path,
                engineOrder: engineOrder,
                includeNormalizedInput: false,
              ),
            );

            expect(prepareCount, 1, reason: 'engine order: $engineOrder');
            expect(
              primary.requests.single.normalizedInputAudioPath,
              'generated-shared.wav',
              reason: 'primary engine order: $engineOrder',
            );
            expect(
              fallback.requests.single.normalizedInputAudioPath,
              'generated-shared.wav',
              reason: 'fallback engine order: $engineOrder',
            );
          } finally {
            await service.dispose();
          }
        }
      },
    );

    test(
      'matches Korean rows without duplicates in either engine order',
      () async {
        for (final engineOrder in [
          TranscriptionEngineOrder.qwenPrimary,
          TranscriptionEngineOrder.whisperPrimary,
        ]) {
          final koreanLine = LyricLine(
            text: '오늘도 너를 기다려',
            startTime: const Duration(seconds: 4),
            endTime: const Duration(seconds: 7),
            confidence: 90,
          );
          final service = HighQualityTranscriptionService(
            primary: _FakeTranscriptionService(result: _result(koreanLine)),
            fallback: _FakeTranscriptionService(result: _result(koreanLine)),
          );

          try {
            final result = await service.transcribe(
              _request(tempDirectory.path, engineOrder: engineOrder),
            );
            expect(result.lyrics.lines.map((line) => line.text).toList(), [
              koreanLine.text,
            ], reason: 'engine order: $engineOrder');
            expect(
              result.lyrics.metadata['secondaryOnlyLineCount'],
              0,
              reason: 'engine order: $engineOrder',
            );
          } finally {
            await service.dispose();
          }
        }
      },
    );

    test(
      'matches multilingual rows without duplicates in either engine order',
      () async {
        const qwenTexts = [
          'Café olé',
          'Tiếng Việt',
          'こんにちは世界',
          'γειά σου',
          'привет мир',
          '你好世界',
        ];
        const whisperTexts = [
          'Cafe ole',
          'Tieng Viet',
          'こんにちは世界',
          'γειά σου',
          'привет мир',
          '你好世界',
        ];

        for (final engineOrder in [
          TranscriptionEngineOrder.qwenPrimary,
          TranscriptionEngineOrder.whisperPrimary,
        ]) {
          final qwenLines = [
            for (var index = 0; index < qwenTexts.length; index++)
              LyricLine(
                text: qwenTexts[index],
                startTime: Duration(seconds: index * 4 + 1),
                endTime: Duration(seconds: index * 4 + 3),
                confidence: 90,
              ),
          ];
          final whisperLines = [
            for (var index = 0; index < whisperTexts.length; index++)
              LyricLine(
                text: whisperTexts[index],
                startTime: Duration(seconds: index * 4 + 1),
                endTime: Duration(seconds: index * 4 + 3),
                confidence: 90,
              ),
          ];
          final service = HighQualityTranscriptionService(
            primary: _FakeTranscriptionService(result: _resultLines(qwenLines)),
            fallback: _FakeTranscriptionService(
              result: _resultLines(whisperLines),
            ),
          );

          try {
            final result = await service.transcribe(
              _request(tempDirectory.path, engineOrder: engineOrder),
            );
            final primaryTexts =
                engineOrder == TranscriptionEngineOrder.qwenPrimary
                ? qwenTexts
                : whisperTexts;

            expect(
              result.lyrics.lines.map((line) => line.text).toList(),
              primaryTexts,
              reason: 'engine order: $engineOrder',
            );
            expect(
              result.lyrics.metadata['secondaryOnlyLineCount'],
              0,
              reason: 'engine order: $engineOrder',
            );
            expect(
              result.lyrics.metadata['fallbackCandidateCount'],
              0,
              reason: 'engine order: $engineOrder',
            );
          } finally {
            await service.dispose();
          }
        }
      },
    );

    test('matches polytonic Greek in either engine order', () async {
      const text = '\u1f97';
      final line = LyricLine(
        text: text,
        startTime: const Duration(seconds: 10),
        endTime: const Duration(seconds: 13),
        confidence: 90,
      );

      for (final engineOrder in [
        TranscriptionEngineOrder.qwenPrimary,
        TranscriptionEngineOrder.whisperPrimary,
      ]) {
        final service = HighQualityTranscriptionService(
          primary: _FakeTranscriptionService(result: _result(line)),
          fallback: _FakeTranscriptionService(result: _result(line)),
        );

        try {
          final result = await service.transcribe(
            _request(tempDirectory.path, engineOrder: engineOrder),
          );

          expect(result.lyrics.lines.single.text, text);
          expect(result.lyrics.metadata['secondaryOnlyLineCount'], 0);
          expect(result.lyrics.metadata['fallbackCandidateCount'], 0);
        } finally {
          await service.dispose();
        }
      }
    });

    test('matches Latin Extended-E rows in either engine order', () async {
      const text = '\uab30\uab31';
      final line = LyricLine(
        text: text,
        startTime: const Duration(seconds: 10),
        endTime: const Duration(seconds: 13),
        confidence: 90,
      );

      for (final engineOrder in [
        TranscriptionEngineOrder.qwenPrimary,
        TranscriptionEngineOrder.whisperPrimary,
      ]) {
        final service = HighQualityTranscriptionService(
          primary: _FakeTranscriptionService(result: _result(line)),
          fallback: _FakeTranscriptionService(result: _result(line)),
        );

        try {
          final result = await service.transcribe(
            _request(tempDirectory.path, engineOrder: engineOrder),
          );

          expect(result.lyrics.lines.single.text, text);
          expect(result.lyrics.metadata['secondaryOnlyLineCount'], 0);
          expect(result.lyrics.metadata['fallbackCandidateCount'], 0);
        } finally {
          await service.dispose();
        }
      }
    });

    test('matches Latin Extended-C rows in either engine order', () async {
      const text = '\u2c65\u2c66';
      final line = LyricLine(
        text: text,
        startTime: const Duration(seconds: 10),
        endTime: const Duration(seconds: 13),
        confidence: 90,
      );

      for (final engineOrder in [
        TranscriptionEngineOrder.qwenPrimary,
        TranscriptionEngineOrder.whisperPrimary,
      ]) {
        final service = HighQualityTranscriptionService(
          primary: _FakeTranscriptionService(result: _result(line)),
          fallback: _FakeTranscriptionService(result: _result(line)),
        );

        try {
          final result = await service.transcribe(
            _request(tempDirectory.path, engineOrder: engineOrder),
          );

          expect(result.lyrics.lines.single.text, text);
          expect(result.lyrics.metadata['secondaryOnlyLineCount'], 0);
          expect(result.lyrics.metadata['fallbackCandidateCount'], 0);
        } finally {
          await service.dispose();
        }
      }
    });

    test('matches Latin Extended-D rows in either engine order', () async {
      const text = '\ua723\ua725';
      final line = LyricLine(
        text: text,
        startTime: const Duration(seconds: 10),
        endTime: const Duration(seconds: 13),
        confidence: 90,
      );

      for (final engineOrder in [
        TranscriptionEngineOrder.qwenPrimary,
        TranscriptionEngineOrder.whisperPrimary,
      ]) {
        final service = HighQualityTranscriptionService(
          primary: _FakeTranscriptionService(result: _result(line)),
          fallback: _FakeTranscriptionService(result: _result(line)),
        );

        try {
          final result = await service.transcribe(
            _request(tempDirectory.path, engineOrder: engineOrder),
          );

          expect(result.lyrics.lines.single.text, text);
          expect(result.lyrics.metadata['secondaryOnlyLineCount'], 0);
          expect(result.lyrics.metadata['fallbackCandidateCount'], 0);
        } finally {
          await service.dispose();
        }
      }
    });

    test('matches Cyrillic extension rows in either engine order', () async {
      const texts = [
        '\u0501\u0503',
        '\u1c80\u1c81',
        '\u0430\u2de0',
        '\ua641\ua643',
        '\u{1e030}\u{1e031}',
      ];

      for (final engineOrder in [
        TranscriptionEngineOrder.qwenPrimary,
        TranscriptionEngineOrder.whisperPrimary,
      ]) {
        final lines = [
          for (var index = 0; index < texts.length; index++)
            LyricLine(
              text: texts[index],
              startTime: Duration(seconds: index * 4 + 1),
              endTime: Duration(seconds: index * 4 + 3),
              confidence: 90,
            ),
        ];
        final service = HighQualityTranscriptionService(
          primary: _FakeTranscriptionService(result: _resultLines(lines)),
          fallback: _FakeTranscriptionService(result: _resultLines(lines)),
        );

        try {
          final result = await service.transcribe(
            _request(tempDirectory.path, engineOrder: engineOrder),
          );

          expect(
            result.lyrics.lines.map((line) => line.text).toList(),
            texts,
            reason: 'engine order: $engineOrder',
          );
          expect(result.lyrics.metadata['secondaryOnlyLineCount'], 0);
          expect(result.lyrics.metadata['fallbackCandidateCount'], 0);
        } finally {
          await service.dispose();
        }
      }
    });

    test('matches supplementary CJK rows in either engine order', () async {
      const text = '\u{20000}\u{20001}';
      final line = LyricLine(
        text: text,
        startTime: const Duration(seconds: 10),
        endTime: const Duration(seconds: 13),
        confidence: 90,
      );

      for (final engineOrder in [
        TranscriptionEngineOrder.qwenPrimary,
        TranscriptionEngineOrder.whisperPrimary,
      ]) {
        final service = HighQualityTranscriptionService(
          primary: _FakeTranscriptionService(result: _result(line)),
          fallback: _FakeTranscriptionService(result: _result(line)),
        );

        try {
          final result = await service.transcribe(
            _request(tempDirectory.path, engineOrder: engineOrder),
          );

          expect(result.lyrics.lines.single.text, text);
          expect(result.lyrics.metadata['secondaryOnlyLineCount'], 0);
          expect(result.lyrics.metadata['fallbackCandidateCount'], 0);
        } finally {
          await service.dispose();
        }
      }
    });

    test(
      'matches canonically decomposed Vietnamese in either engine order',
      () async {
        const qwenText = 'Tiếng Việt';
        const whisperText = 'Tie\u0302\u0301ng Vie\u0323\u0302t';
        final qwenLine = LyricLine(
          text: qwenText,
          startTime: const Duration(seconds: 10),
          endTime: const Duration(seconds: 13),
          confidence: 90,
        );
        final whisperLine = LyricLine(
          text: whisperText,
          startTime: const Duration(seconds: 10),
          endTime: const Duration(seconds: 13),
          confidence: 90,
        );

        for (final engineOrder in [
          TranscriptionEngineOrder.qwenPrimary,
          TranscriptionEngineOrder.whisperPrimary,
        ]) {
          final service = HighQualityTranscriptionService(
            primary: _FakeTranscriptionService(result: _result(qwenLine)),
            fallback: _FakeTranscriptionService(result: _result(whisperLine)),
          );

          try {
            final result = await service.transcribe(
              _request(tempDirectory.path, engineOrder: engineOrder),
            );
            final primaryText =
                engineOrder == TranscriptionEngineOrder.qwenPrimary
                ? qwenText
                : whisperText;

            expect(result.lyrics.lines.single.text, primaryText);
            expect(result.lyrics.metadata['secondaryOnlyLineCount'], 0);
            expect(result.lyrics.metadata['fallbackCandidateCount'], 0);
          } finally {
            await service.dispose();
          }
        }
      },
    );

    test(
      'surfaces distinct Chinese hypotheses for review in either engine order',
      () async {
        const qwenText = '春风又绿江南岸';
        const whisperText = '月落乌啼霜满天';
        const start = Duration(seconds: 10);
        const end = Duration(seconds: 13);

        for (final engineOrder in [
          TranscriptionEngineOrder.qwenPrimary,
          TranscriptionEngineOrder.whisperPrimary,
        ]) {
          final qwenLine = LyricLine(
            text: qwenText,
            startTime: start,
            endTime: end,
            confidence: 92,
          );
          final whisperLine = LyricLine(
            text: whisperText,
            startTime: start,
            endTime: end,
            confidence: 92,
          );
          final service = HighQualityTranscriptionService(
            primary: _FakeTranscriptionService(result: _result(qwenLine)),
            fallback: _FakeTranscriptionService(result: _result(whisperLine)),
          );

          try {
            final result = await service.transcribe(
              _request(tempDirectory.path, engineOrder: engineOrder),
            );
            final qwenIsPrimary =
                engineOrder == TranscriptionEngineOrder.qwenPrimary;
            final metadata = result.lyrics.metadata;
            final candidates = metadata['fallbackCandidates'] as List;
            final candidate = Map<String, dynamic>.from(
              candidates.single as Map,
            );

            expect(
              result.lyrics.lines.single.text,
              qwenIsPrimary ? qwenText : whisperText,
              reason: 'engine order: $engineOrder',
            );
            expect(metadata['fallbackAppliedCount'], 0);
            expect(metadata['fallbackCandidateCount'], 1);
            expect(metadata['secondaryOnlyLineCount'], 0);
            expect(
              candidate['primaryText'],
              qwenIsPrimary ? qwenText : whisperText,
            );
            expect(
              candidate['alternativeText'],
              qwenIsPrimary ? whisperText : qwenText,
            );
            expect(candidate['similarity'], lessThan(0.80));
            expect(candidate['reason'], 'engine_disagreement_review');
          } finally {
            await service.dispose();
          }
        }
      },
    );

    test(
      'surfaces distinct Korean hypotheses for review in either engine order',
      () async {
        const qwenText = '오늘은 비가 내려요';
        const whisperText = '별빛 아래 춤을 춰요';
        const start = Duration(seconds: 10);
        const end = Duration(seconds: 13);

        for (final engineOrder in [
          TranscriptionEngineOrder.qwenPrimary,
          TranscriptionEngineOrder.whisperPrimary,
        ]) {
          final qwenLine = LyricLine(
            text: qwenText,
            startTime: start,
            endTime: end,
            confidence: 92,
          );
          final whisperLine = LyricLine(
            text: whisperText,
            startTime: start,
            endTime: end,
            confidence: 92,
          );
          final service = HighQualityTranscriptionService(
            primary: _FakeTranscriptionService(result: _result(qwenLine)),
            fallback: _FakeTranscriptionService(result: _result(whisperLine)),
          );

          try {
            final result = await service.transcribe(
              _request(tempDirectory.path, engineOrder: engineOrder),
            );
            final qwenIsPrimary =
                engineOrder == TranscriptionEngineOrder.qwenPrimary;
            final metadata = result.lyrics.metadata;
            final candidates = metadata['fallbackCandidates'] as List;
            final candidate = Map<String, dynamic>.from(
              candidates.single as Map,
            );

            expect(
              result.lyrics.lines.single.text,
              qwenIsPrimary ? qwenText : whisperText,
              reason: 'engine order: $engineOrder',
            );
            expect(metadata['fallbackAppliedCount'], 0);
            expect(metadata['fallbackCandidateCount'], 1);
            expect(metadata['secondaryOnlyLineCount'], 0);
            expect(
              candidate['primaryText'],
              qwenIsPrimary ? qwenText : whisperText,
            );
            expect(
              candidate['alternativeText'],
              qwenIsPrimary ? whisperText : qwenText,
            );
            expect(candidate['similarity'], lessThan(0.80));
            expect(candidate['reason'], 'engine_disagreement_review');
          } finally {
            await service.dispose();
          }
        }
      },
    );

    test(
      'does not match empty-normalized rows in either engine order',
      () async {
        final qwenLine = LyricLine(
          text: '!? 🎵',
          startTime: const Duration(seconds: 10),
          endTime: const Duration(seconds: 13),
          confidence: 92,
        );
        final whisperLine = LyricLine(
          text: '♪',
          startTime: const Duration(seconds: 10),
          endTime: const Duration(seconds: 13),
          confidence: 92,
        );

        for (final engineOrder in [
          TranscriptionEngineOrder.qwenPrimary,
          TranscriptionEngineOrder.whisperPrimary,
        ]) {
          final service = HighQualityTranscriptionService(
            primary: _FakeTranscriptionService(result: _result(qwenLine)),
            fallback: _FakeTranscriptionService(result: _result(whisperLine)),
          );

          try {
            final result = await service.transcribe(
              _request(tempDirectory.path, engineOrder: engineOrder),
            );
            final qwenIsPrimary =
                engineOrder == TranscriptionEngineOrder.qwenPrimary;

            expect(
              result.lyrics.lines.map((line) => line.text).toList(),
              qwenIsPrimary ? ['!? 🎵', '♪'] : ['♪', '!? 🎵'],
              reason: 'engine order: $engineOrder',
            );
            expect(
              result.lyrics.metadata['secondaryOnlyLineCount'],
              1,
              reason: 'empty normalized text is not a match',
            );
            expect(result.lyrics.metadata['fallbackCandidateCount'], 0);
          } finally {
            await service.dispose();
          }
        }
      },
    );

    test('keeps Korean-only secondary rows in either engine order', () async {
      final commonLine = LyricLine(
        text: '오늘도 너를 기다려',
        startTime: const Duration(seconds: 4),
        endTime: const Duration(seconds: 7),
        confidence: 92,
      );
      final secondaryOnlyLine = LyricLine(
        text: '저 멀리 별을 보며 노래해',
        startTime: const Duration(seconds: 12),
        endTime: const Duration(seconds: 15),
        confidence: 92,
      );

      for (final engineOrder in [
        TranscriptionEngineOrder.qwenPrimary,
        TranscriptionEngineOrder.whisperPrimary,
      ]) {
        final qwenLines = <LyricLine>[commonLine];
        final whisperLines = <LyricLine>[commonLine];
        if (engineOrder == TranscriptionEngineOrder.qwenPrimary) {
          whisperLines.add(secondaryOnlyLine);
        } else {
          qwenLines.add(secondaryOnlyLine);
        }
        final service = HighQualityTranscriptionService(
          primary: _FakeTranscriptionService(result: _resultLines(qwenLines)),
          fallback: _FakeTranscriptionService(
            result: _resultLines(whisperLines),
          ),
        );

        try {
          final result = await service.transcribe(
            _request(tempDirectory.path, engineOrder: engineOrder),
          );
          final lines = result.lyrics.lines;
          expect(lines, hasLength(2));
          expect(lines[0].text, commonLine.text);
          expect(lines[1].text, secondaryOnlyLine.text);
          expect(result.lyrics.metadata['secondaryOnlyLineCount'], 1);
          final secondaryOnlyIndices =
              result.lyrics.metadata['secondaryOnlyLineIndices'] as List;
          expect(secondaryOnlyIndices, hasLength(1));
          expect(secondaryOnlyIndices.single, 1);
          expect(lines[1].confidence, 60);
          expect(lines[1].confidenceSource, LyricConfidenceSource.heuristic);
        } finally {
          await service.dispose();
        }
      }
    });

    test(
      'inserts Whisper-only lines as reviewable rows and remaps candidates',
      () async {
        final primaryResult = _resultLines([
          LyricLine(
            text: 'opening verse',
            startTime: const Duration(seconds: 1),
            endTime: const Duration(seconds: 3),
            confidence: 92,
          ),
          LyricLine(
            text: 'hello hello hello hello',
            startTime: const Duration(seconds: 10),
            endTime: const Duration(seconds: 12),
            confidence: 35,
          ),
        ]);
        final fallbackResult = _resultLines([
          LyricLine(
            text: 'opening verse',
            startTime: const Duration(milliseconds: 1100),
            endTime: const Duration(milliseconds: 2900),
            confidence: 92,
          ),
          LyricLine(
            text: 'missing lyric line',
            startTime: const Duration(seconds: 5),
            endTime: const Duration(seconds: 6),
            confidence: 92,
          ),
          LyricLine(
            text: 'yellow submarine',
            startTime: const Duration(milliseconds: 10100),
            endTime: const Duration(milliseconds: 11900),
            confidence: 92,
          ),
        ]);
        final service = HighQualityTranscriptionService(
          primary: _FakeTranscriptionService(result: primaryResult),
          fallback: _FakeTranscriptionService(result: fallbackResult),
        );

        final result = await service.transcribe(_request(tempDirectory.path));
        final lines = result.lyrics.lines;
        final metadata = result.lyrics.metadata;
        final candidates = metadata['fallbackCandidates'] as List;
        final candidate = Map<String, dynamic>.from(candidates.single as Map);

        expect(lines.map((line) => line.text).toList(), [
          'opening verse',
          'missing lyric line',
          'yellow submarine',
        ]);
        expect(lines[1].confidence, 60);
        expect(lines[0].startTime, const Duration(seconds: 1));
        expect(lines[1].startTime, const Duration(seconds: 5));
        expect(lines[2].startTime, const Duration(seconds: 10));
        expect(metadata['secondaryOnlyLineCount'], 1);
        expect(metadata['secondaryOnlyLineIndices'], [1]);
        // The replacement candidate originally referenced primary row 2. Its
        // index must move when a new secondary-only row is inserted before it.
        expect(candidate['lineIndex'], 2);
        expect(lines[2].text, 'yellow submarine');

        await service.dispose();
      },
    );

    test(
      'keeps Whisper primary output and inserts Qwen-only review rows',
      () async {
        final qwenResult = _resultLines([
          LyricLine(
            text: 'opening verse',
            startTime: const Duration(milliseconds: 1100),
            endTime: const Duration(milliseconds: 2900),
            confidence: 92,
          ),
          LyricLine(
            text: 'Qwen heard another line',
            startTime: const Duration(seconds: 5),
            endTime: const Duration(seconds: 6),
            confidence: 92,
          ),
          LyricLine(
            text: 'closing verse',
            startTime: const Duration(milliseconds: 10100),
            endTime: const Duration(milliseconds: 11900),
            confidence: 92,
          ),
        ]);
        final whisperResult = _resultLines([
          LyricLine(
            text: 'opening verse',
            startTime: const Duration(seconds: 1),
            endTime: const Duration(seconds: 3),
            confidence: 92,
          ),
          LyricLine(
            text: 'closing verse',
            startTime: const Duration(seconds: 10),
            endTime: const Duration(seconds: 12),
            confidence: 92,
          ),
        ]);
        final service = HighQualityTranscriptionService(
          primary: _FakeTranscriptionService(result: qwenResult),
          fallback: _FakeTranscriptionService(result: whisperResult),
        );

        final result = await service.transcribe(
          _request(
            tempDirectory.path,
            engineOrder: TranscriptionEngineOrder.whisperPrimary,
          ),
        );

        expect(result.lyrics.lines.map((line) => line.text).toList(), [
          'opening verse',
          'Qwen heard another line',
          'closing verse',
        ]);
        expect(result.lyrics.lines[1].confidence, 60);
        expect(result.lyrics.metadata['primaryEngine'], 'whisper.cpp-large-v3');
        expect(result.lyrics.metadata['secondaryOnlyLineCount'], 1);
        expect(result.lyrics.metadata['secondaryOnlyLineIndices'], [1]);

        await service.dispose();
      },
    );

    test('reports configured model identities in fusion metadata', () async {
      final service = HighQualityTranscriptionService(
        primary: _FakeTranscriptionService(
          result: _result(
            LyricLine(
              text: 'hello world',
              startTime: const Duration(seconds: 1),
              endTime: const Duration(seconds: 2),
              confidence: 80,
            ),
          ),
        ),
        fallback: _FakeTranscriptionService(
          result: _result(
            LyricLine(
              text: 'hello world',
              startTime: const Duration(seconds: 1),
              endTime: const Duration(seconds: 2),
              confidence: 90,
            ),
          ),
        ),
      );

      final result = await service.transcribe(
        _request(
          tempDirectory.path,
          qwenModelPath: 'Qwen/Qwen3-ASR-0.6B',
          qwenAlignerModelPath: 'Qwen/Qwen3-ForcedAligner-1.5B',
          whisperModelPath: r'D:\models\ggml-medium.bin',
        ),
      );

      expect(result.lyrics.metadata['primaryEngine'], 'qwen3-asr-0.6b');
      expect(
        result.lyrics.metadata['alignmentEngine'],
        'qwen3-forced-aligner-1.5b',
      );
      expect(result.lyrics.metadata['fallbackEngine'], 'whisper.cpp-medium');

      await service.dispose();
    });

    test('keeps Qwen result when Whisper second opinion fails', () async {
      final primaryResult = _result(
        LyricLine(
          text: '你好世界',
          startTime: const Duration(seconds: 1),
          endTime: const Duration(seconds: 3),
          confidence: 92,
        ),
      );

      final service = HighQualityTranscriptionService(
        primary: _FakeTranscriptionService(result: primaryResult),
        fallback: _FakeTranscriptionService(
          error: const TranscriptionException('Whisper unavailable'),
        ),
      );

      final result = await service.transcribe(_request(tempDirectory.path));

      expect(result.lyrics.lines.single.text, '你好世界');
      expect(result.lyrics.metadata['fallbackStatus'], 'failed');
      expect(
        result.lyrics.metadata['fallbackError'],
        contains('Whisper unavailable'),
      );

      await service.dispose();
    });

    test(
      'replaces only clearly weak Qwen text and preserves Qwen timing',
      () async {
        final primaryResult = _result(
          LyricLine(
            text: 'hello hello hello hello',
            startTime: const Duration(seconds: 10),
            endTime: const Duration(seconds: 13),
            confidence: 35,
          ),
        );

        final fallbackResult = _result(
          LyricLine(
            text: 'yellow submarine',
            startTime: const Duration(milliseconds: 10100),
            endTime: const Duration(milliseconds: 12900),
            confidence: 92,
          ),
        );

        final service = HighQualityTranscriptionService(
          primary: _FakeTranscriptionService(result: primaryResult),
          fallback: _FakeTranscriptionService(result: fallbackResult),
        );

        final result = await service.transcribe(_request(tempDirectory.path));

        final line = result.lyrics.lines.single;
        expect(line.text, 'yellow submarine');
        expect(line.startTime, const Duration(seconds: 10));
        expect(line.endTime, const Duration(seconds: 13));
        expect(result.lyrics.metadata['fallbackStatus'], 'completed');
        expect(result.lyrics.metadata['fallbackAppliedCount'], 1);

        await service.dispose();
      },
    );
    test(
      'does not auto-replace when either confidence is unscored or heuristic',
      () async {
        final scenarios =
            <(LyricConfidenceSource, int, LyricConfidenceSource, int)>[
              (
                LyricConfidenceSource.unscored,
                25,
                LyricConfidenceSource.unscored,
                50,
              ),
              (
                LyricConfidenceSource.unscored,
                25,
                LyricConfidenceSource.model,
                92,
              ),
              (
                LyricConfidenceSource.model,
                35,
                LyricConfidenceSource.unscored,
                50,
              ),
              (
                LyricConfidenceSource.heuristic,
                25,
                LyricConfidenceSource.model,
                92,
              ),
              (
                LyricConfidenceSource.model,
                35,
                LyricConfidenceSource.heuristic,
                50,
              ),
            ];

        for (final engineOrder in [
          TranscriptionEngineOrder.qwenPrimary,
          TranscriptionEngineOrder.whisperPrimary,
        ]) {
          final qwenIsPrimary =
              engineOrder == TranscriptionEngineOrder.qwenPrimary;
          for (final scenario in scenarios) {
            final qwen = LyricLine(
              text: qwenIsPrimary
                  ? 'hello hello hello hello'
                  : 'yellow submarine',
              startTime: const Duration(seconds: 10),
              endTime: const Duration(seconds: 13),
              confidence: qwenIsPrimary ? scenario.$2 : scenario.$4,
              confidenceSource: qwenIsPrimary ? scenario.$1 : scenario.$3,
            );
            final whisper = LyricLine(
              text: qwenIsPrimary
                  ? 'yellow submarine'
                  : 'hello hello hello hello',
              startTime: const Duration(milliseconds: 10100),
              endTime: const Duration(milliseconds: 12900),
              confidence: qwenIsPrimary ? scenario.$4 : scenario.$2,
              confidenceSource: qwenIsPrimary ? scenario.$3 : scenario.$1,
            );
            final service = HighQualityTranscriptionService(
              primary: _FakeTranscriptionService(result: _result(qwen)),
              fallback: _FakeTranscriptionService(result: _result(whisper)),
            );

            try {
              final result = await service.transcribe(
                _request(tempDirectory.path, engineOrder: engineOrder),
              );
              final primaryText = qwenIsPrimary ? qwen.text : whisper.text;
              final isIntentionalUnscoredQwenRescue =
                  !qwenIsPrimary &&
                  scenario.$1 == LyricConfidenceSource.model &&
                  scenario.$3 == LyricConfidenceSource.unscored;
              if (isIntentionalUnscoredQwenRescue) {
                expect(
                  result.lyrics.lines.single.text,
                  qwen.text,
                  reason:
                      'unscored Qwen rescues model-scored looping Whisper line',
                );
                expect(result.lyrics.lines.single.confidence, 65);
                expect(
                  result.lyrics.lines.single.confidenceSource,
                  LyricConfidenceSource.heuristic,
                );
                expect(result.lyrics.metadata['fallbackAppliedCount'], 1);
                continue;
              }
              expect(
                result.lyrics.lines.single.text,
                primaryText,
                reason:
                    'order=$engineOrder, sources=${scenario.$1}/${scenario.$3}',
              );
              expect(result.lyrics.metadata['fallbackAppliedCount'], 0);
              expect(result.lyrics.metadata['fallbackCandidateCount'], 1);
              final candidates =
                  result.lyrics.metadata['fallbackCandidates'] as List;
              expect(
                (candidates.single as Map)['reason'],
                'engine_disagreement_review',
              );
            } finally {
              await service.dispose();
            }
          }
        }
      },
    );

    test(
      'surfaces Ashin versus passion as a review candidate without auto-applying',
      () async {
        final primaryResult = _result(
          LyricLine(
            text: 'Ashin lady',
            startTime: const Duration(seconds: 10),
            endTime: const Duration(seconds: 13),
            confidence: 92,
          ),
        );
        final fallbackResult = _result(
          LyricLine(
            text: 'passion lady',
            startTime: const Duration(milliseconds: 10100),
            endTime: const Duration(milliseconds: 12900),
            confidence: 92,
          ),
        );
        final service = HighQualityTranscriptionService(
          primary: _FakeTranscriptionService(result: primaryResult),
          fallback: _FakeTranscriptionService(result: fallbackResult),
        );

        final result = await service.transcribe(_request(tempDirectory.path));
        final metadata = result.lyrics.metadata;
        final candidates = metadata['fallbackCandidates'] as List;
        final candidate = Map<String, dynamic>.from(candidates.single as Map);

        expect(result.lyrics.lines.single.text, 'Ashin lady');
        expect(metadata['fallbackCandidateCount'], 1);
        expect(metadata['fallbackAppliedCount'], 0);
        expect(candidate['alternativeText'], 'passion lady');
        expect(candidate['reason'], 'engine_disagreement_review');
        expect(candidate['similarity'], closeTo(8 / 11, 0.001));

        await service.dispose();
      },
    );

    test('surfaces the same disagreement when Whisper is primary', () async {
      final whisperResult = _result(
        LyricLine(
          text: 'passion lady',
          startTime: const Duration(seconds: 10),
          endTime: const Duration(seconds: 13),
          confidence: 92,
        ),
      );
      final qwenResult = _result(
        LyricLine(
          text: 'Ashin lady',
          startTime: const Duration(milliseconds: 10100),
          endTime: const Duration(milliseconds: 12900),
          confidence: 92,
        ),
      );
      final service = HighQualityTranscriptionService(
        primary: _FakeTranscriptionService(result: qwenResult),
        fallback: _FakeTranscriptionService(result: whisperResult),
      );

      final result = await service.transcribe(
        _request(
          tempDirectory.path,
          engineOrder: TranscriptionEngineOrder.whisperPrimary,
        ),
      );
      final metadata = result.lyrics.metadata;
      final candidates = metadata['fallbackCandidates'] as List;
      final candidate = Map<String, dynamic>.from(candidates.single as Map);

      expect(result.lyrics.lines.single.text, 'passion lady');
      expect(metadata['fallbackCandidateCount'], 1);
      expect(metadata['fallbackAppliedCount'], 0);
      expect(candidate['alternativeText'], 'Ashin lady');
      expect(candidate['reason'], 'engine_disagreement_review');

      await service.dispose();
    });

    test('uses Whisper primary and Qwen second opinion on Intel Mac', () async {
      final qwenResult = _result(
        LyricLine(
          text: 'yellow submarine',
          startTime: const Duration(milliseconds: 10100),
          endTime: const Duration(milliseconds: 12900),
          confidence: 92,
        ),
      );

      final whisperResult = _result(
        LyricLine(
          text: 'hello hello hello hello',
          startTime: const Duration(seconds: 10),
          endTime: const Duration(seconds: 13),
          confidence: 35,
        ),
      );

      final service = HighQualityTranscriptionService(
        primary: _FakeTranscriptionService(result: qwenResult),
        fallback: _FakeTranscriptionService(result: whisperResult),
      );

      final result = await service.transcribe(
        _request(
          tempDirectory.path,
          engineOrder: TranscriptionEngineOrder.whisperPrimary,
        ),
      );

      final line = result.lyrics.lines.single;
      expect(line.text, 'yellow submarine');
      expect(line.startTime, const Duration(seconds: 10));
      expect(line.endTime, const Duration(seconds: 13));
      expect(result.lyrics.metadata['primaryEngine'], 'whisper.cpp-large-v3');
      expect(result.lyrics.metadata['fallbackEngine'], 'qwen3-asr-0.6b');
      expect(result.lyrics.metadata['fallbackAppliedCount'], 1);

      await service.dispose();
    });
    test(
      'shared secondary segment stays review-only for both engine orders',
      () async {
        for (final engineOrder in TranscriptionEngineOrder.values) {
          for (final confidence in [35, 95]) {
            final split = [
              LyricLine(
                id: 'a',
                text: 'we are',
                startTime: const Duration(seconds: 10),
                endTime: const Duration(seconds: 12),
                confidence: confidence,
              ),
              LyricLine(
                id: 'b',
                text: 'here now',
                startTime: const Duration(seconds: 11),
                endTime: const Duration(seconds: 13),
                confidence: confidence,
              ),
            ];
            const combined = LyricLine(
              text: 'we are here now',
              startTime: Duration(seconds: 10),
              endTime: Duration(seconds: 13),
              confidence: 92,
            );
            final qwenIsPrimary =
                engineOrder == TranscriptionEngineOrder.qwenPrimary;
            final service = HighQualityTranscriptionService(
              primary: _FakeTranscriptionService(
                result: _resultLines(qwenIsPrimary ? split : [combined]),
              ),
              fallback: _FakeTranscriptionService(
                result: _resultLines(qwenIsPrimary ? [combined] : split),
              ),
            );
            try {
              final result = await service.transcribe(
                _request(tempDirectory.path, engineOrder: engineOrder),
              );
              expect(result.lyrics.lines.map((line) => line.text), [
                'we are',
                'here now',
              ]);
              expect(result.lyrics.lines.map((line) => line.id), ['a', 'b']);
              expect(result.lyrics.lines.map((line) => line.confidence), [
                confidence,
                confidence,
              ]);
              expect(
                result.lyrics.lines.map((line) => line.startTime),
                split.map((line) => line.startTime),
              );
              expect(
                result.lyrics.lines.map((line) => line.endTime),
                split.map((line) => line.endTime),
              );
              for (var i = 0; i < 2; i++) {
                final evidence = FusionTimingEvidence.forLine(
                  result.lyrics,
                  i,
                )!;
                expect(evidence['primaryTextChanged'], isFalse);
                expect(evidence['needsRealignment'], isFalse);
                expect(
                  evidence['timedTextHash'],
                  FusionTimingEvidence.textHash(split[i].text),
                );
              }
              expect(result.lyrics.metadata['fallbackAppliedCount'], 0);
              expect(result.lyrics.metadata['secondaryOnlyLineCount'], 0);
              final candidates =
                  result.lyrics.metadata['fallbackCandidates'] as List;
              expect(candidates, hasLength(2));
              expect(candidates.map((c) => c['lineIndex']).toSet(), {0, 1});
              for (final candidate in candidates) {
                expect(candidate['sharedSecondaryAcrossPrimaryLines'], isTrue);
                expect(candidate['secondarySegments'], [
                  {
                    'sourceIndex': 0,
                    'text': combined.text,
                    'startMs': 10000,
                    'endMs': 13000,
                  },
                ]);
                expect(
                  candidate['reason'],
                  'shared_secondary_spans_multiple_primary_lines',
                );
                expect(candidate['alternativeText'], combined.text);
                expect(
                  candidate['selected'],
                  qwenIsPrimary ? 'qwen' : 'whisper',
                );
              }
            } finally {
              await service.dispose();
            }
          }
        }
      },
    );

    test('preserves a novel secondary lyric inside an overlapping primary segment '
        'for both engine orders', () async {
      final fullLine = LyricLine(
        text: 'we are dancing through the night',
        startTime: const Duration(seconds: 10),
        endTime: const Duration(seconds: 14),
        confidence: 92,
      );
      final secondaryLines = [
        LyricLine(
          text: 'we are dancing',
          startTime: const Duration(seconds: 10),
          endTime: const Duration(milliseconds: 11700),
          confidence: 92,
        ),
        LyricLine(
          text: 'sing a little song',
          startTime: const Duration(milliseconds: 11900),
          endTime: const Duration(milliseconds: 12300),
          confidence: 92,
        ),
        LyricLine(
          text: 'dancing',
          startTime: const Duration(milliseconds: 12350),
          endTime: const Duration(milliseconds: 12700),
          confidence: 92,
        ),
        LyricLine(
          text: 'through the night',
          startTime: const Duration(milliseconds: 12700),
          endTime: const Duration(milliseconds: 13900),
          confidence: 92,
        ),
      ];

      for (final engineOrder in [
        TranscriptionEngineOrder.qwenPrimary,
        TranscriptionEngineOrder.whisperPrimary,
      ]) {
        final qwenLines = engineOrder == TranscriptionEngineOrder.qwenPrimary
            ? [fullLine]
            : secondaryLines;
        final whisperLines = engineOrder == TranscriptionEngineOrder.qwenPrimary
            ? secondaryLines
            : [fullLine];
        final service = HighQualityTranscriptionService(
          primary: _FakeTranscriptionService(result: _resultLines(qwenLines)),
          fallback: _FakeTranscriptionService(
            result: _resultLines(whisperLines),
          ),
        );

        try {
          final result = await service.transcribe(
            _request(tempDirectory.path, engineOrder: engineOrder),
          );
          final lines = result.lyrics.lines;
          // Only the genuinely novel line survives. The other three secondary
          // rows restate words already inside the primary line and sit inside
          // its time span, so keeping them would duplicate lyrics the user can
          // already read -- including "dancing", which is a single word of the
          // primary line.
          expect(lines.map((line) => line.text).toList(), [
            fullLine.text,
            'sing a little song',
          ], reason: 'engine order: $engineOrder');
          expect(
            lines[1].confidence,
            60,
            reason: 'novel secondary lines must stay review-only',
          );
          expect(result.lyrics.metadata['secondaryOnlyLineCount'], 1);
          expect(result.lyrics.metadata['secondaryOnlyLineIndices'], [1]);
          // The engines genuinely disagree here: the primary covers the whole
          // line while the secondary splits it, so one review candidate is
          // raised. A review candidate is not an inserted row: the merged text
          // stays exactly the primary line.
          expect(result.lyrics.metadata['fallbackCandidateCount'], 1);
          if (engineOrder == TranscriptionEngineOrder.qwenPrimary) {
            final candidate =
                (result.lyrics.metadata['fallbackCandidates'] as List).single
                    as Map;
            expect(candidate['secondarySegments'], [
              {
                'sourceIndex': 0,
                'text': 'we are dancing',
                'startMs': 10000,
                'endMs': 11700,
              },
              {
                'sourceIndex': 2,
                'text': 'dancing',
                'startMs': 12350,
                'endMs': 12700,
              },
              {
                'sourceIndex': 3,
                'text': 'through the night',
                'startMs': 12700,
                'endMs': 13900,
              },
            ]);
          }
          expect(lines.map((line) => line.text).toSet(), hasLength(2));
        } finally {
          await service.dispose();
        }
      }
    });
    test(
      'never duplicates lyrics when the second engine segments more finely',
      () async {
        // Regression for the fusion defect: a finer-grained second engine used
        // to have its fragments inserted as extra rows whenever its timestamps
        // did not match a proportional text-position estimate. Real singers do
        // not pace text linearly, so that estimate rejected genuine fragments
        // and flooded the document with restated words.
        const lyrics = <String>[
          'we are dancing through the night',
          'sing a little song for me',
          'the morning light is breaking',
          'hold my hand and follow',
        ];
        const primarySeconds = 12;
        const fragmentSeconds = 3;

        final primaryLines = <LyricLine>[
          for (var i = 0; i < lyrics.length; i++)
            LyricLine(
              text: lyrics[i],
              startTime: Duration(seconds: i * primarySeconds),
              endTime: Duration(seconds: (i + 1) * primarySeconds),
              confidence: 95,
            ),
        ];
        final secondaryLines = <LyricLine>[];
        for (var i = 0; i < lyrics.length; i++) {
          final words = lyrics[i].split(' ');
          final perLine = primarySeconds ~/ fragmentSeconds;
          final chunk = (words.length / perLine).ceil();
          for (var k = 0; k < perLine; k++) {
            final from = (k * chunk).clamp(0, words.length);
            final to = ((k + 1) * chunk).clamp(0, words.length);
            if (from >= to) continue;
            secondaryLines.add(
              LyricLine(
                text: words.sublist(from, to).join(' '),
                startTime: Duration(
                  seconds: i * primarySeconds + k * fragmentSeconds,
                ),
                endTime: Duration(
                  seconds: i * primarySeconds + (k + 1) * fragmentSeconds,
                ),
                confidence: 95,
              ),
            );
          }
        }

        for (final engineOrder in [
          TranscriptionEngineOrder.qwenPrimary,
          TranscriptionEngineOrder.whisperPrimary,
        ]) {
          // The service field names are engine-bound: `primary` always runs the
          // Qwen engine and `fallback` always runs Whisper. `engineOrder` only
          // decides which document is authoritative.
          final service = HighQualityTranscriptionService(
            primary: _FakeTranscriptionService(
              result: _resultLines(secondaryLines),
            ),
            fallback: _FakeTranscriptionService(
              result: _resultLines(primaryLines),
            ),
          );

          try {
            final result = await service.transcribe(
              _request(tempDirectory.path, engineOrder: engineOrder),
            );
            final lines = result.lyrics.lines;
            final authoritative =
                engineOrder == TranscriptionEngineOrder.whisperPrimary
                ? primaryLines
                : secondaryLines;
            expect(
              lines.length,
              authoritative.length,
              reason:
                  'a finer-grained second engine must not add rows '
                  '(engine order: $engineOrder)',
            );
            expect(
              result.lyrics.metadata['secondaryOnlyLineCount'],
              0,
              reason: 'engine order: $engineOrder',
            );
            for (final line in lines) {
              expect(line.text.trim(), isNotEmpty);
            }
          } finally {
            await service.dispose();
          }
        }
      },
    );
    test(
      'still keeps a genuinely new line that only the second engine heard',
      () async {
        // The counterpart guard: the fix must not silence real lyrics. This
        // ad-lib shares no words with the primary line, so it is not a
        // re-segmentation and must survive as a review row.
        final primary = LyricLine(
          text: 'we are dancing through the night',
          startTime: const Duration(seconds: 10),
          endTime: const Duration(seconds: 20),
          confidence: 92,
        );
        final adLib = LyricLine(
          text: 'oh yeah sing it',
          startTime: const Duration(seconds: 13),
          endTime: const Duration(seconds: 15),
          confidence: 92,
        );
        final service = HighQualityTranscriptionService(
          primary: _FakeTranscriptionService(
            result: _resultLines(<LyricLine>[primary]),
          ),
          fallback: _FakeTranscriptionService(
            result: _resultLines(<LyricLine>[adLib]),
          ),
        );

        try {
          final result = await service.transcribe(_request(tempDirectory.path));
          final lines = result.lyrics.lines;
          expect(lines.map((line) => line.text).toList(), <String>[
            primary.text,
            adLib.text,
          ]);
          expect(lines[1].confidence, 60);
          expect(result.lyrics.metadata['secondaryOnlyLineCount'], 1);
        } finally {
          await service.dispose();
        }
      },
    );
    test(
      'normalization timeout is an environment failure and removes partial WAV',
      () async {
        final input = File(
          '${tempDirectory.path}${Platform.pathSeparator}source.wav',
        );
        await input.writeAsBytes(List<int>.filled(128, 1));
        final process = _FakeProcess();
        final service = HighQualityTranscriptionService(
          primary: _FakeTranscriptionService(result: _resultLines([])),
          fallback: _FakeTranscriptionService(result: _resultLines([])),
          sharedAudioTimeoutForFile: (_) async =>
              const Duration(milliseconds: 20),
          processSupervisor: AsrProcessSupervisor(
            startProcess: (_, arguments) async {
              await File(arguments.last).writeAsBytes(List<int>.filled(128, 0));
              return process;
            },
            terminationGrace: const Duration(milliseconds: 5),
            streamDrainGrace: const Duration(milliseconds: 5),
          ),
        );
        final outputPath =
            '${tempDirectory.path}${Platform.pathSeparator}'
            'high_quality_shared_input.wav';

        await expectLater(
          service.transcribe(
            _request(
              tempDirectory.path,
              includeNormalizedInput: false,
              inputAudioPath: input.path,
            ),
          ),
          throwsA(
            isA<TranscriptionException>()
                .having(
                  (error) => error.kind,
                  'failure kind',
                  TranscriptionFailureKind.environment,
                )
                .having((error) => error.message, 'message', contains('超时')),
          ),
        );

        expect(await File(outputPath).exists(), isFalse);
        expect(process.killSignals, contains(ProcessSignal.sigterm));
        await service.dispose();
      },
    );

    test(
      'cancelling shared normalization escalates and removes partial WAV',
      () async {
        final input = File(
          '${tempDirectory.path}${Platform.pathSeparator}source.wav',
        );
        await input.writeAsBytes(List<int>.filled(128, 1));
        final process = _FakeProcess(killOnSigterm: false, killOnSigkill: true);
        final started = Completer<void>();
        final primary = _FakeTranscriptionService(result: _resultLines([]));
        final fallback = _FakeTranscriptionService(result: _resultLines([]));
        final service = HighQualityTranscriptionService(
          primary: primary,
          fallback: fallback,
          sharedAudioTimeoutForFile: (_) async => const Duration(minutes: 1),
          processSupervisor: AsrProcessSupervisor(
            startProcess: (_, arguments) async {
              await File(arguments.last).writeAsBytes(List<int>.filled(128, 0));
              if (!started.isCompleted) started.complete();
              return process;
            },
            terminationGrace: const Duration(milliseconds: 10),
            streamDrainGrace: const Duration(milliseconds: 10),
          ),
        );
        final outputPath =
            '${tempDirectory.path}${Platform.pathSeparator}'
            'high_quality_shared_input.wav';
        final running = service.transcribe(
          _request(
            tempDirectory.path,
            includeNormalizedInput: false,
            inputAudioPath: input.path,
          ),
        );
        await started.future.timeout(const Duration(seconds: 1));
        await Future<void>.delayed(const Duration(milliseconds: 5));

        await service.cancel();

        await expectLater(
          running,
          throwsA(
            isA<TranscriptionException>().having(
              (error) => error.kind,
              'kind',
              TranscriptionFailureKind.cancelled,
            ),
          ),
        );
        expect(await File(outputPath).exists(), isFalse);
        expect(process.killSignals, contains(ProcessSignal.sigterm));
        expect(process.killSignals, contains(ProcessSignal.sigkill));
        expect(primary.requests, isEmpty);
        expect(fallback.requests, isEmpty);
        await service.dispose();
      },
    );
  });

  group('HighQualityTranscriptionService degradation', () {
    late Directory tempDirectory;

    setUp(() async {
      tempDirectory = await Directory.systemTemp.createTemp('lyric_forge_deg_');
    });

    tearDown(() async {
      if (await tempDirectory.exists()) {
        await tempDirectory.delete(recursive: true);
      }
    });

    test('runs Whisper and records why when Qwen is not configured', () async {
      final whisper = _FakeTranscriptionService(
        result: _result(
          LyricLine(
            text: 'whisper draft',
            startTime: const Duration(seconds: 1),
            endTime: const Duration(seconds: 3),
          ),
        ),
      );
      final qwen = _FakeTranscriptionService(
        error: const TranscriptionException('should not be called'),
      );
      final service = HighQualityTranscriptionService(
        primary: qwen,
        fallback: whisper,
      );

      final result = await service.transcribe(
        _request(tempDirectory.path, qwenExecutable: ''),
      );

      expect(result.lyrics.lines.single.text, 'whisper draft');
      expect(qwen.requests, isEmpty, reason: 'Qwen is not configured');
      expect(whisper.requests, hasLength(1));
      expect(
        whisper.requests.single.config.mode,
        TranscriptionMode.whisperOnly,
        reason: 'the delegate must not think it is running dual-engine',
      );
      final metadata = result.lyrics.metadata;
      expect(metadata[TranscriptionQualityMetadata.degradedKey], isTrue);
      expect(
        TranscriptionQualityMetadata.reasonOf(metadata),
        TranscriptionDegradationReason.qwenNotConfigured,
      );
      expect(metadata['primaryEngine'], contains('whisper'));
      expect(metadata['fallbackStatus'], 'degraded');
      // A degraded draft is still a draft the editor must review.
      expect(
        TranscriptionQualityMetadata.explanationOf(metadata),
        contains('Whisper'),
      );

      await service.dispose();
    });

    test('degrades to Whisper when Qwen fails at run time', () async {
      final qwen = _FakeTranscriptionService(
        error: const TranscriptionException.environment('CUDA 显存不足'),
      );
      final whisper = _FakeTranscriptionService(
        result: _result(
          LyricLine(
            text: 'recovered draft',
            startTime: const Duration(seconds: 2),
            endTime: const Duration(seconds: 4),
          ),
        ),
      );
      final service = HighQualityTranscriptionService(
        primary: qwen,
        fallback: whisper,
        sharedAudioPreparer: (request) async => 'generated-shared.wav',
      );

      final result = await service.transcribe(
        _request(tempDirectory.path, includeNormalizedInput: false),
      );

      expect(result.lyrics.lines.single.text, 'recovered draft');
      expect(
        TranscriptionQualityMetadata.reasonOf(result.lyrics.metadata),
        TranscriptionDegradationReason.qwenUnavailable,
      );
      // The real cause has to survive: "degraded" alone is not actionable.
      expect(
        TranscriptionQualityMetadata.explanationOf(result.lyrics.metadata),
        contains('CUDA 显存不足'),
      );
      // The prepared audio is reused instead of normalized twice.
      expect(
        whisper.requests.single.normalizedInputAudioPath,
        'generated-shared.wav',
      );

      await service.dispose();
    });

    test('does not degrade when the audio itself is unusable', () async {
      final qwen = _FakeTranscriptionService(
        error: const TranscriptionException.input('待识别音频文件不存在'),
      );
      final whisper = _FakeTranscriptionService(
        result: _result(
          LyricLine(
            text: 'unreachable',
            startTime: Duration.zero,
            endTime: const Duration(seconds: 1),
          ),
        ),
      );
      final service = HighQualityTranscriptionService(
        primary: qwen,
        fallback: whisper,
      );

      await expectLater(
        service.transcribe(_request(tempDirectory.path)),
        throwsA(
          isA<TranscriptionException>().having(
            (error) => error.kind,
            'kind',
            TranscriptionFailureKind.input,
          ),
        ),
      );
      // Whisper would fail on the same input; running it burns time to produce
      // an identical complaint.
      expect(whisper.requests, isEmpty);

      await service.dispose();
    });

    test('does not degrade on cancellation', () async {
      final qwen = _FakeTranscriptionService(
        error: const TranscriptionException.cancelled('歌词识别已取消'),
      );
      final whisper = _FakeTranscriptionService(
        result: _result(
          LyricLine(
            text: 'unreachable',
            startTime: Duration.zero,
            endTime: const Duration(seconds: 1),
          ),
        ),
      );
      final service = HighQualityTranscriptionService(
        primary: qwen,
        fallback: whisper,
      );

      await expectLater(
        service.transcribe(_request(tempDirectory.path)),
        throwsA(
          isA<TranscriptionException>().having(
            (error) => error.kind,
            'kind',
            TranscriptionFailureKind.cancelled,
          ),
        ),
      );
      expect(whisper.requests, isEmpty);

      await service.dispose();
    });

    for (final order in TranscriptionEngineOrder.values) {
      for (final cancelPrimary in [true, false]) {
        test(
          '$order propagates cancellation from ${cancelPrimary ? "primary" : "secondary"}',
          () async {
            const cancellation = TranscriptionException.cancelled(
              'arbitrary cancellation wording',
            );
            final success = _resultLines([]);
            final qwenIsCancelled =
                (order == TranscriptionEngineOrder.qwenPrimary) ==
                cancelPrimary;
            final qwen = _FakeTranscriptionService(
              result: success,
              emitTerminal: true,
              error: qwenIsCancelled ? cancellation : null,
            );
            final whisper = _FakeTranscriptionService(
              result: success,
              emitTerminal: true,
              error: qwenIsCancelled ? null : cancellation,
            );
            final service = HighQualityTranscriptionService(
              primary: qwen,
              fallback: whisper,
            );
            final events = <TranscriptionProgress>[];
            final subscription = service.progressStream.listen(events.add);
            await expectLater(
              service.transcribe(
                _request(tempDirectory.path, engineOrder: order),
              ),
              throwsA(same(cancellation)),
            );
            await Future<void>.delayed(Duration.zero);
            expect(
              qwen.requests.length,
              qwenIsCancelled || !cancelPrimary ? 1 : 0,
            );
            expect(
              whisper.requests.length,
              !qwenIsCancelled || !cancelPrimary ? 1 : 0,
            );
            expect(events.last.stage, TranscriptionStage.cancelled);
            expect(
              events.where(
                (e) =>
                    e.stage == TranscriptionStage.completed ||
                    e.stage == TranscriptionStage.failed,
              ),
              isEmpty,
            );
            await subscription.cancel();
            await service.dispose();
          },
        );
      }
    }

    test(
      'cancellation during degraded Whisper keeps its original exception',
      () async {
        const cancellation = TranscriptionException.cancelled(
          'stop during degradation',
        );
        final qwen = _FakeTranscriptionService(
          error: const TranscriptionException.environment('unavailable'),
        );
        final whisper = _FakeTranscriptionService(error: cancellation);
        final service = HighQualityTranscriptionService(
          primary: qwen,
          fallback: whisper,
        );
        await expectLater(
          service.transcribe(_request(tempDirectory.path)),
          throwsA(same(cancellation)),
        );
        expect(qwen.requests, hasLength(1));
        expect(whisper.requests, hasLength(1));
        await service.dispose();
      },
    );

    test(
      'unknown error with cancellation copy is an ordinary degradation',
      () async {
        final qwen = _FakeTranscriptionService(
          error: const TranscriptionException('歌词识别已取消'),
        );
        final whisper = _FakeTranscriptionService(result: _resultLines([]));
        final service = HighQualityTranscriptionService(
          primary: qwen,
          fallback: whisper,
        );
        final result = await service.transcribe(_request(tempDirectory.path));
        expect(qwen.requests, hasLength(1));
        expect(whisper.requests, hasLength(1));
        expect(
          result.lyrics.metadata[TranscriptionQualityMetadata.degradedKey],
          isTrue,
        );
        await service.dispose();
      },
    );

    test('reports both engines when the degraded run also fails', () async {
      final qwen = _FakeTranscriptionService(
        error: const TranscriptionException.environment('Qwen runtime 崩溃'),
      );
      final whisper = _FakeTranscriptionService(
        error: const TranscriptionException.environment('Whisper runtime 缺失'),
      );
      final service = HighQualityTranscriptionService(
        primary: qwen,
        fallback: whisper,
      );

      await expectLater(
        service.transcribe(_request(tempDirectory.path)),
        throwsA(
          isA<TranscriptionException>()
              .having(
                (error) => error.kind,
                'kind',
                TranscriptionFailureKind.environment,
              )
              .having(
                (error) => error.toString(),
                'message',
                allOf(
                  contains('Qwen runtime 崩溃'),
                  contains('Whisper runtime 缺失'),
                ),
              ),
        ),
      );

      await service.dispose();
    });

    test(
      'a missing Whisper baseline is a blocking environment error',
      () async {
        final service = HighQualityTranscriptionService(
          primary: _FakeTranscriptionService(
            error: const TranscriptionException('unused'),
          ),
          fallback: _FakeTranscriptionService(
            error: const TranscriptionException('unused'),
          ),
        );

        await expectLater(
          service.transcribe(
            _request(tempDirectory.path, whisperConfigured: false),
          ),
          throwsA(
            isA<TranscriptionException>().having(
              (error) => error.kind,
              'kind',
              TranscriptionFailureKind.environment,
            ),
          ),
        );

        await service.dispose();
      },
    );
  });

  group('engine run ledger and serial residency', () {
    late Directory tempDirectory;

    setUp(() async {
      tempDirectory = await Directory.systemTemp.createTemp('lyric_forge_asr_');
    });

    tearDown(() async {
      if (await tempDirectory.exists()) {
        await tempDirectory.delete(recursive: true);
      }
    });

    const lyric = LyricLine(
      text: 'hello',
      startTime: Duration.zero,
      endTime: Duration(seconds: 1),
    );

    test('second-opinion run is completed evidence, never SKIPPED', () async {
      final qwenEngine = _FakeRuntimeEngine(
        'fake-qwen',
        result: _result(lyric),
      );
      final whisperEngine = _FakeRuntimeEngine(
        'fake-whisper',
        result: _result(lyric),
      );
      final service = HighQualityTranscriptionService(
        primary: qwenEngine,
        fallback: whisperEngine,
      );
      try {
        final result = await service.transcribe(_request(tempDirectory.path));
        final runs = AsrEngineRunRecorder.parseAll(
          result.lyrics.metadata[AsrEngineRunRecord.metadataKey],
        );
        final byId = {for (final run in runs) run.engine: run};
        expect(byId['fake-qwen']!.status, AsrEngineRunStatus.completed);
        expect(byId['fake-qwen']!.participatedInFusion, isTrue);
        expect(byId['fake-qwen']!.exitCode, 0);
        expect(byId['fake-whisper']!.status, AsrEngineRunStatus.completed);
        expect(byId['fake-whisper']!.participatedInFusion, isTrue);
        expect(byId['fake-whisper']!.detail, contains('second opinion'));
        expect(service.lastEngineRuns, hasLength(2));
      } finally {
        await service.dispose();
      }
    });

    test('cold-load time lands in the ledger apart from inference', () async {
      final qwenEngine = _FakeRuntimeEngine(
        'fake-qwen',
        result: _result(lyric),
        loadMs: 840,
      );
      final whisperEngine = _FakeRuntimeEngine(
        'fake-whisper',
        result: _result(lyric),
      );
      final service = HighQualityTranscriptionService(
        primary: qwenEngine,
        fallback: whisperEngine,
      );
      try {
        final result = await service.transcribe(_request(tempDirectory.path));
        final runs = AsrEngineRunRecorder.parseAll(
          result.lyrics.metadata[AsrEngineRunRecord.metadataKey],
        );
        final byId = {for (final run in runs) run.engine: run};
        expect(byId['fake-qwen']!.loadMs, 840);
        expect(byId['fake-whisper']!.loadMs, isNull);
      } finally {
        await service.dispose();
      }
    });

    test('primary releases before the second engine starts', () async {
      final order = <String>[];
      final qwenEngine = _FakeRuntimeEngine(
        'fake-qwen',
        result: _result(lyric),
        onTranscribe: () async {
          order.add('qwen-run');
        },
      );
      final whisperEngine = _FakeRuntimeEngine(
        'fake-whisper',
        result: _result(lyric),
        onTranscribe: () async {
          order.add('whisper-run');
          expect(qwenEngine.released, isTrue);
        },
      );
      final service = HighQualityTranscriptionService(
        primary: qwenEngine,
        fallback: whisperEngine,
      );
      try {
        await service.transcribe(_request(tempDirectory.path));
        expect(order, ['qwen-run', 'whisper-run']);
        expect(qwenEngine.releaseCalls, 1);
        expect(whisperEngine.releaseCalls, 1);
        expect(whisperEngine.released, isTrue);
      } finally {
        await service.dispose();
      }
    });

    test('degraded runs keep the failed engine evidence', () async {
      final qwenEngine = _FakeRuntimeEngine('fake-qwen');
      final whisperEngine = _FakeRuntimeEngine(
        'fake-whisper',
        result: _result(lyric),
        onTranscribe: () async {
          expect(qwenEngine.released, isTrue);
        },
      );
      final service = HighQualityTranscriptionService(
        primary: qwenEngine,
        fallback: whisperEngine,
      );
      try {
        final result = await service.transcribe(_request(tempDirectory.path));
        final runs = AsrEngineRunRecorder.parseAll(
          result.lyrics.metadata[AsrEngineRunRecord.metadataKey],
        );
        final byId = {for (final run in runs) run.engine: run};
        expect(byId['fake-qwen']!.status, AsrEngineRunStatus.failed);
        expect(byId['fake-qwen']!.triggeredFallback, isTrue);
        expect(byId['fake-qwen']!.detail, contains('Fake result'));
        expect(byId['fake-whisper']!.status, AsrEngineRunStatus.completed);
        expect(byId['fake-whisper']!.detail, contains('degraded'));
      } finally {
        await service.dispose();
      }
    });

    test('whisper-only mode records the primary engine as SKIPPED', () async {
      final qwenEngine = _FakeRuntimeEngine('fake-qwen');
      final whisperEngine = _FakeRuntimeEngine(
        'fake-whisper',
        result: _result(lyric),
      );
      final service = HighQualityTranscriptionService(
        primary: qwenEngine,
        fallback: whisperEngine,
      );
      try {
        final result = await service.transcribe(
          _request(tempDirectory.path, mode: TranscriptionMode.whisperOnly),
        );
        final runs = AsrEngineRunRecorder.parseAll(
          result.lyrics.metadata[AsrEngineRunRecord.metadataKey],
        );
        final byId = {for (final run in runs) run.engine: run};
        expect(byId['fake-qwen']!.status, AsrEngineRunStatus.skipped);
        expect(byId['fake-qwen']!.skipReason, contains('whisperOnly'));
        expect(byId['fake-whisper']!.status, AsrEngineRunStatus.completed);
      } finally {
        await service.dispose();
      }
    });

    group('secondary containment and grazing overlap guards', () {
      test(
        'drops contained fuzzy duplicate, competing hypothesis, and short stub',
        () async {
          final whisperLines = [
            const LyricLine(
              startTime: Duration(milliseconds: 144730),
              endTime: Duration(milliseconds: 152490),
              text: 'Moonlight drive baby Moonlight drive',
            ),
            const LyricLine(
              startTime: Duration(milliseconds: 174560),
              endTime: Duration(milliseconds: 189840),
              text:
                  'When I woke up this morning I got myself a beer '
                  'The future is uncertain and the end is always near',
            ),
          ];
          final qwenLines = [
            const LyricLine(
              startTime: Duration(milliseconds: 147520),
              endTime: Duration(milliseconds: 151240),
              text: 'Moonlight dry',
            ),
            const LyricLine(
              startTime: Duration(milliseconds: 181920),
              endTime: Duration(milliseconds: 187730),
              text: 'Let the future come soon The end is always near Let it',
            ),
            const LyricLine(
              startTime: Duration(milliseconds: 187730),
              endTime: Duration(milliseconds: 188400),
              text: 'roll',
            ),
          ];

          final service = HighQualityTranscriptionService(
            primary: _FakeTranscriptionService(result: _resultLines(qwenLines)),
            fallback: _FakeTranscriptionService(
              result: _resultLines(whisperLines),
            ),
          );
          try {
            final result = await service.transcribe(
              _request(
                tempDirectory.path,
                engineOrder: TranscriptionEngineOrder.whisperPrimary,
              ),
            );
            expect(result.lyrics.lines.map((l) => l.text).toList(), [
              'Moonlight drive baby Moonlight drive',
              'When I woke up this morning I got myself a beer '
                  'The future is uncertain and the end is always near',
            ]);
          } finally {
            await service.dispose();
          }
        },
      );

      test(
        'clamps grazing secondary boundary without dropping novel text or nested ad-libs',
        () async {
          final whisperLines = [
            const LyricLine(
              startTime: Duration(milliseconds: 0),
              endTime: Duration(milliseconds: 6960),
              text: 'Ladies and gentlemen from Los Angeles',
            ),
            const LyricLine(
              startTime: Duration(milliseconds: 30000),
              endTime: Duration(milliseconds: 40000),
              text: 'Yeah we are going to the roadhouse',
            ),
          ];
          final qwenLines = [
            const LyricLine(
              startTime: Duration(milliseconds: 5600),
              endTime: Duration(milliseconds: 27760),
              text: 'Keep your eyes on the road your hands upon the wheel',
              words: [
                LyricWordTiming(
                  text: 'Keep',
                  start: Duration(milliseconds: 5600),
                  end: Duration(milliseconds: 6200),
                ),
                LyricWordTiming(
                  text: 'your',
                  start: Duration(milliseconds: 6200),
                  end: Duration(milliseconds: 7200),
                ),
                LyricWordTiming(
                  text: 'wheel',
                  start: Duration(milliseconds: 26800),
                  end: Duration(milliseconds: 27760),
                ),
              ],
            ),
            // Wholly nested but genuinely novel ad-lib: should still be kept.
            const LyricLine(
              startTime: Duration(milliseconds: 33000),
              endTime: Duration(milliseconds: 35500),
              text: 'sing a little song',
            ),
          ];

          final service = HighQualityTranscriptionService(
            primary: _FakeTranscriptionService(result: _resultLines(qwenLines)),
            fallback: _FakeTranscriptionService(
              result: _resultLines(whisperLines),
            ),
          );
          try {
            final result = await service.transcribe(
              _request(
                tempDirectory.path,
                engineOrder: TranscriptionEngineOrder.whisperPrimary,
              ),
            );
            final texts = result.lyrics.lines.map((l) => l.text).toList();
            expect(
              texts,
              contains('Keep your eyes on the road your hands upon the wheel'),
            );
            expect(texts, contains('sing a little song'));

            final clamped = result.lyrics.lines.firstWhere(
              (l) => l.text.startsWith('Keep your eyes'),
            );
            expect(clamped.startTime, const Duration(milliseconds: 6960));
            expect(clamped.endTime, const Duration(milliseconds: 27760));
            for (final w in clamped.words) {
              expect(w.start >= clamped.startTime, isTrue);
              expect(w.end <= clamped.endTime, isTrue);
            }
          } finally {
            await service.dispose();
          }
        },
      );
    });
  });
}

/// Engine fake exposing the runtime-control surface, so lifecycle tests can
/// observe releases, exit codes and engine names.
class _FakeRuntimeEngine
    implements TranscriptionService, AsrEngineRuntimeControl {
  _FakeRuntimeEngine(
    this.engineName, {
    this.result,
    this.onTranscribe,
    this.loadMs,
  });

  @override
  final String engineName;

  final TranscriptionResult? result;
  final Future<void> Function()? onTranscribe;

  /// Cold-load duration reported through the runtime-control surface, as a
  /// real engine would after booting its resident model.
  final int? loadMs;

  final List<TranscriptionRequest> requests = [];
  int releaseCalls = 0;
  bool released = false;

  final StreamController<TranscriptionProgress> _progressController =
      StreamController<TranscriptionProgress>.broadcast();

  @override
  bool get isRunning => false;

  @override
  Stream<TranscriptionProgress> get progressStream =>
      _progressController.stream;

  @override
  Future<TranscriptionResult> transcribe(TranscriptionRequest request) async {
    requests.add(request);
    if (onTranscribe != null) await onTranscribe!();
    final value = result;
    if (value == null) {
      throw const TranscriptionException('Fake result not configured');
    }
    return value;
  }

  @override
  int? get lastProcessExitCode => 0;

  @override
  int? get lastLoadMs => loadMs;

  @override
  Future<void> releaseEngineResources() async {
    releaseCalls++;
    released = true;
  }

  @override
  Future<void> cancel() async {}

  @override
  Future<void> dispose() async {
    await _progressController.close();
  }
}

TranscriptionRequest _request(
  String outputDirectory, {
  TranscriptionEngineOrder engineOrder = TranscriptionEngineOrder.qwenPrimary,
  TranscriptionMode mode = TranscriptionMode.highestQuality,
  String? qwenModelPath,
  String? qwenAlignerModelPath,
  String? whisperModelPath,
  String qwenExecutable = 'qwen3-asr',
  bool whisperConfigured = true,
  bool includeNormalizedInput = true,
  String inputAudioPath = 'unused-by-fake.wav',
  int maxFallbackSegments = 20,
}) {
  return TranscriptionRequest(
    inputAudioPath: inputAudioPath,
    normalizedInputAudioPath: includeNormalizedInput
        ? 'already-normalized.wav'
        : null,
    outputDirectory: outputDirectory,
    config: TranscriptionConfig(
      mode: mode,
      engineOrder: engineOrder,
      maxFallbackSegments: maxFallbackSegments,
      qwenExecutable: qwenExecutable,
      qwenModelPath:
          qwenModelPath ??
          (engineOrder == TranscriptionEngineOrder.whisperPrimary
              ? 'Qwen/Qwen3-ASR-0.6B'
              : 'Qwen/Qwen3-ASR-1.7B'),
      qwenAlignerModelPath:
          qwenAlignerModelPath ?? 'Qwen/Qwen3-ForcedAligner-0.6B',
      whisperExecutable: whisperConfigured ? 'whisper-cli' : '',
      modelPath: whisperConfigured
          ? (whisperModelPath ?? 'ggml-large-v3.bin')
          : '',
    ),
  );
}

TranscriptionResult _result(LyricLine line) => _resultLines([line]);

TranscriptionResult _resultLines(List<LyricLine> lines) {
  return TranscriptionResult(
    lyrics: LyricDocument(
      language: 'auto',
      lines: lines,
      metadata: const {'draft': true},
    ),
    normalizedAudioPath: 'normalized.wav',
    rawJsonPath: 'result.json',
    detectedLanguage: 'auto',
  );
}

class _FakeTranscriptionService implements TranscriptionService {
  final TranscriptionResult? result;
  final TranscriptionException? error;
  final bool emitTerminal;
  final Future<void> Function()? onTranscribe;
  final List<TranscriptionRequest> requests = [];
  final StreamController<TranscriptionProgress> _progressController =
      StreamController<TranscriptionProgress>.broadcast();

  _FakeTranscriptionService({
    this.result,
    this.error,
    this.emitTerminal = false,
    this.onTranscribe,
  });

  @override
  bool get isRunning => false;

  @override
  Stream<TranscriptionProgress> get progressStream =>
      _progressController.stream;

  @override
  Future<TranscriptionResult> transcribe(TranscriptionRequest request) async {
    requests.add(request);
    if (onTranscribe != null) await onTranscribe!();
    if (emitTerminal) {
      _progressController.add(
        TranscriptionProgress(
          stage: error == null
              ? TranscriptionStage.completed
              : TranscriptionStage.failed,
          progress: 1,
          message: 'engine terminal event',
        ),
      );
    }
    final failure = error;
    if (failure != null) throw failure;

    final value = result;
    if (value == null) {
      throw const TranscriptionException('Fake result not configured');
    }
    return value;
  }

  @override
  Future<void> cancel() async {}

  @override
  Future<void> dispose() async {
    await _progressController.close();
  }
}

class _FakeProcess implements Process {
  final StreamController<List<int>> _stdout = StreamController<List<int>>();
  final StreamController<List<int>> _stderr = StreamController<List<int>>();
  final Completer<int> _exitCode = Completer<int>();
  final IOSink _stdin = IOSink(_DiscardingConsumer());
  final List<ProcessSignal> killSignals = <ProcessSignal>[];
  final bool killOnSigterm;
  final bool killOnSigkill;

  _FakeProcess({this.killOnSigterm = true, this.killOnSigkill = true});

  @override
  IOSink get stdin => _stdin;

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  Future<int> get exitCode => _exitCode.future;

  @override
  int get pid => 12345;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killSignals.add(signal);
    if ((signal == ProcessSignal.sigterm && killOnSigterm) ||
        (signal == ProcessSignal.sigkill && killOnSigkill)) {
      finish(137);
    }
    return true;
  }

  void finish(int code) {
    if (!_exitCode.isCompleted) _exitCode.complete(code);
    unawaited(_closeStreams());
  }

  Future<void> _closeStreams() async {
    if (!_stdout.isClosed) await _stdout.close();
    if (!_stderr.isClosed) await _stderr.close();
  }
}

class _DiscardingConsumer implements StreamConsumer<List<int>> {
  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await stream.drain<void>();
  }

  @override
  Future<void> close() async {}
}
