import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/high_quality_transcription_service.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/qwen_timestamp_parser.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/transcription_service.dart';

void main() {
  test(
    'strips stray chunk-boundary exclamation artifacts without losing words',
    () {
      const parser = QwenTimestampParser();
      final result = parser.parse({
        'timestamps': {
          'items': [
            {'text': '!He', 'start': 1.0, 'end': 1.5},
            {'text': 'asked', 'start': 1.5, 'end': 2.0},
            {'text': 'her!!!', 'start': 2.0, 'end': 2.5},
          ],
        },
      });
      expect(result.wordLines, hasLength(1));
      expect(result.wordLines.first.text, 'He asked her');
      expect(result.wordLines.first.words, hasLength(3));
    },
  );

  test('keeps a single trailing exclamation mark intact', () {
    const parser = QwenTimestampParser();
    final result = parser.parse({
      'timestamps': {
        'items': [
          {'text': 'Hey', 'start': 1.0, 'end': 1.5},
          {'text': 'now!', 'start': 1.5, 'end': 2.0},
        ],
      },
    });
    expect(result.wordLines, hasLength(1));
    expect(result.wordLines.first.text, 'Hey now!');
  });

  group('unscored Qwen rescue in whisperPrimary mode', () {
    late Directory directory;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('qwen_rescue_test');
    });

    tearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
    });

    TranscriptionRequest buildRequest() => TranscriptionRequest(
      inputAudioPath: 'unused.wav',
      normalizedInputAudioPath: 'already-normalized.wav',
      outputDirectory: directory.path,
      config: const TranscriptionConfig(
        mode: TranscriptionMode.highestQuality,
        engineOrder: TranscriptionEngineOrder.whisperPrimary,
        qwenExecutable: 'qwen3-asr',
        qwenModelPath: 'Qwen/Qwen3-ASR-1.7B',
        qwenAlignerModelPath: 'Qwen/Qwen3-ForcedAligner-0.6B',
        whisperExecutable: 'whisper-cli',
        modelPath: 'ggml-large-v3.bin',
      ),
    );

    test('rescues looping Whisper line using unscored Qwen text', () async {
      final service = HighQualityTranscriptionService(
        primary: _FakeEngine([
          const LyricLine(
            text: 'My wild love went riding through the rain',
            startTime: Duration(seconds: 1),
            endTime: Duration(seconds: 5),
            confidence: 0,
            confidenceSource: LyricConfidenceSource.heuristic,
          ),
        ]),
        fallback: _FakeEngine([
          const LyricLine(
            text: 'riding riding riding riding riding riding',
            startTime: Duration(seconds: 1),
            endTime: Duration(seconds: 5),
            confidence: 72,
            confidenceSource: LyricConfidenceSource.model,
          ),
        ]),
      );
      try {
        final result = await service.transcribe(buildRequest());
        expect(result.lyrics.lines, hasLength(1));
        expect(
          result.lyrics.lines.first.text,
          'My wild love went riding through the rain',
        );
        expect(result.lyrics.lines.first.confidence, 65);
        expect(
          result.lyrics.lines.first.confidenceSource,
          LyricConfidenceSource.heuristic,
        );
      } finally {
        await service.dispose();
      }
    });

    test(
      'rescues low-confidence Whisper line using unscored Qwen text',
      () async {
        final service = HighQualityTranscriptionService(
          primary: _FakeEngine([
            const LyricLine(
              text: 'She rode to the edge of the river',
              startTime: Duration(seconds: 10),
              endTime: Duration(seconds: 14),
              confidence: 0,
              confidenceSource: LyricConfidenceSource.heuristic,
            ),
          ]),
          fallback: _FakeEngine([
            const LyricLine(
              text: 'she row to the hedge of a fever',
              startTime: Duration(seconds: 10),
              endTime: Duration(seconds: 14),
              confidence: 35,
              confidenceSource: LyricConfidenceSource.model,
            ),
          ]),
        );
        try {
          final result = await service.transcribe(buildRequest());
          expect(result.lyrics.lines, hasLength(1));
          expect(
            result.lyrics.lines.first.text,
            'She rode to the edge of the river',
          );
          expect(result.lyrics.lines.first.confidence, 65);
          expect(
            result.lyrics.lines.first.confidenceSource,
            LyricConfidenceSource.heuristic,
          );
        } finally {
          await service.dispose();
        }
      },
    );

    test(
      'suppresses fuzzy overlapping duplicate and tiny fragment secondaryOnly lines',
      () async {
        final service = HighQualityTranscriptionService(
          primary: _FakeEngine([
            // My Wild Love real overlapping duplicate
            const LyricLine(
              text: 'Now my love is crazy She screams like a bird',
              startTime: Duration(milliseconds: 106091),
              endTime: Duration(milliseconds: 114411),
              confidence: 0,
              confidenceSource: LyricConfidenceSource.heuristic,
            ),
            // Passage Brady tiny stub
            const LyricLine(
              text: "I'm",
              startTime: Duration(milliseconds: 145240),
              endTime: Duration(milliseconds: 145400),
              confidence: 0,
              confidenceSource: LyricConfidenceSource.heuristic,
            ),
            // Genuine missing line in an empty gap — MUST be preserved!
            const LyricLine(
              text: 'Every silver cloud is turning dark',
              startTime: Duration(milliseconds: 160000),
              endTime: Duration(milliseconds: 163500),
              confidence: 0,
              confidenceSource: LyricConfidenceSource.heuristic,
            ),
          ]),
          fallback: _FakeEngine([
            const LyricLine(
              text: 'Now our love is crazy',
              startTime: Duration(milliseconds: 106020),
              endTime: Duration(milliseconds: 110260),
              confidence: 88,
              confidenceSource: LyricConfidenceSource.model,
            ),
            const LyricLine(
              text: 'she screams like a bird she moans like a cat',
              startTime: Duration(milliseconds: 110260),
              endTime: Duration(milliseconds: 116000),
              confidence: 85,
              confidenceSource: LyricConfidenceSource.model,
            ),
            const LyricLine(
              text: "I'm falling into you",
              startTime: Duration(milliseconds: 144500),
              endTime: Duration(milliseconds: 148000),
              confidence: 82,
              confidenceSource: LyricConfidenceSource.model,
            ),
          ]),
        );
        try {
          final result = await service.transcribe(buildRequest());
          final texts = result.lyrics.lines.map((l) => l.text).toList();
          expect(
            texts,
            isNot(contains('Now my love is crazy She screams like a bird')),
          );
          expect(texts, isNot(contains("I'm")));
          expect(texts, contains('Every silver cloud is turning dark'));
        } finally {
          await service.dispose();
        }
      },
    );
  });
}

class _FakeEngine implements TranscriptionService {
  _FakeEngine(this.lines);

  final List<LyricLine> lines;
  final _progress = StreamController<TranscriptionProgress>.broadcast();

  @override
  bool get isRunning => false;

  @override
  Stream<TranscriptionProgress> get progressStream => _progress.stream;

  @override
  Future<TranscriptionResult> transcribe(TranscriptionRequest request) async {
    return TranscriptionResult(
      lyrics: LyricDocument(
        language: 'en',
        lines: lines,
        metadata: const {'draft': true},
      ),
      normalizedAudioPath: 'normalized.wav',
      rawJsonPath: 'result.json',
      detectedLanguage: 'en',
    );
  }

  @override
  Future<void> cancel() async {}

  @override
  Future<void> dispose() => _progress.close();
}
