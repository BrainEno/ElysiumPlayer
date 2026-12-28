import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/models/vocal_check_record.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_span_rerecognition.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/high_quality_transcription_service.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/transcription_service.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/vocal_gap_filler.dart';

class _StubTranscriptionService implements TranscriptionService {
  final List<LyricLine> lines;
  final String engine;
  final _progress = StreamController<TranscriptionProgress>.broadcast();

  _StubTranscriptionService(this.lines, {this.engine = 'stub'});

  @override
  Stream<TranscriptionProgress> get progressStream => _progress.stream;

  @override
  bool get isRunning => false;

  @override
  Future<TranscriptionResult> transcribe(TranscriptionRequest request) async {
    return TranscriptionResult(
      lyrics: LyricDocument(
        language: request.config.language,
        lines: lines,
        metadata: {'engine': engine},
      ),
      normalizedAudioPath: 'normalized.wav',
      rawJsonPath: 'result.json',
      detectedLanguage: request.config.language,
    );
  }

  @override
  Future<void> cancel() async {}

  @override
  Future<void> dispose() async => _progress.close();
}

LyricLine _line(
  String text,
  int startMs,
  int endMs, {
  int confidence = 90,
  LyricConfidenceSource source = LyricConfidenceSource.model,
}) {
  return LyricLine(
    text: text,
    startTime: Duration(milliseconds: startMs),
    endTime: Duration(milliseconds: endMs),
    confidence: confidence,
    confidenceSource: source,
  );
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('fusion_timeline_reg_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('Phase 5A: VocalGapFiller CER regression guards', () {
    test(
      'drops adjacent-line bleed duplicates while preserving genuine missed lines and distant choruses',
      () async {
        const gap1 = LyricVocalCheckSpan(
          Duration(milliseconds: 5500),
          Duration(milliseconds: 9000),
        );
        const gap2 = LyricVocalCheckSpan(
          Duration(milliseconds: 22000),
          Duration(milliseconds: 25500),
        );
        final record = const LyricVocalCheckRecord(
          uncoveredSpans: [gap1, gap2],
        );
        final draft = LyricDocument(
          language: 'en',
          lines: [
            _line('Riders on the storm', 1000, 5000),
            _line('Into this house we are born', 9500, 13500),
            _line('Like a dog without a bone', 15000, 19000),
          ],
          metadata: record.writeTo(const {}),
        );

        const filler = VocalGapFiller();
        final result = await filler.fill(
          draft,
          engines: const [LyricSpanEngine.whisper],
          recognize: ({required start, required end, required engine}) async {
            if (start < const Duration(seconds: 10)) {
              return [
                _line('Riders on the storm', 5600, 6200),
                _line('you you you you you', 6300, 7000),
                _line('Into this world we are thrown', 7100, 8800),
              ];
            }
            return [_line('Riders on the storm', 22200, 24800)];
          },
        );

        final texts = result.document.lines.map((l) => l.text).toList();
        expect(texts, [
          'Riders on the storm',
          'Into this world we are thrown',
          'Into this house we are born',
          'Like a dog without a bone',
          'Riders on the storm',
        ]);
      },
    );
  });

  group('Phase 5B: Whisper / Qwen fusion timeline overlap regression', () {
    Future<LyricDocument> fuse({
      required List<LyricLine> whisper,
      required List<LyricLine> qwen,
      String language = 'en',
    }) async {
      final service = HighQualityTranscriptionService(
        primary: _StubTranscriptionService(qwen, engine: 'qwen'),
        fallback: _StubTranscriptionService(whisper, engine: 'whisper'),
      );
      try {
        final res = await service.transcribe(
          TranscriptionRequest(
            inputAudioPath: 'dummy.wav',
            normalizedInputAudioPath: 'already-normalized.wav',
            outputDirectory: tempDir.path,
            config: TranscriptionConfig(
              mode: TranscriptionMode.highestQuality,
              engineOrder: TranscriptionEngineOrder.whisperPrimary,
              language: language,
              qwenExecutable: 'qwen3-asr',
              qwenModelPath: 'Qwen/Qwen3-ASR-0.6B',
              qwenAlignerModelPath: 'Qwen/Qwen3-ForcedAligner-0.6B',
              whisperExecutable: 'whisper-cli',
              modelPath: 'ggml-large-v3.bin',
            ),
          ),
        );
        return LyricDocument.fromJson(
          jsonDecode(jsonEncode(res.lyrics.toJson())) as Map<String, dynamic>,
        );
      } finally {
        await service.dispose();
      }
    }

    test('1. deduplicates identical lyric emitted by both engines', () async {
      final doc = await fuse(
        whisper: [_line('Riders on the storm', 1000, 4000)],
        qwen: [_line('Riders on the storm', 1050, 3950)],
      );
      expect(doc.lines, hasLength(1));
      expect(doc.lines.single.text, 'Riders on the storm');
    });

    test(
      '2. clamps grazing overlap including exact boundary equality',
      () async {
        final doc = await fuse(
          whisper: [_line('First primary lyric line', 1000, 4000)],
          qwen: [_line('Completely novel continuation phrase', 1000, 7000)],
        );
        expect(doc.lines, hasLength(2));
        expect(doc.lines[0].endTime, const Duration(milliseconds: 4000));
        expect(
          doc.lines[1].startTime,
          greaterThanOrEqualTo(doc.lines[0].endTime),
        );
      },
    );

    test(
      '3. sorts reversed secondary timestamps into chronological order',
      () async {
        final doc = await fuse(
          whisper: [_line('Middle verse line', 10000, 13000)],
          qwen: [
            _line('Late bridge line', 20000, 23000),
            _line('Early intro line', 2000, 5000),
          ],
        );
        for (var i = 1; i < doc.lines.length; i++) {
          expect(
            doc.lines[i].startTime,
            greaterThanOrEqualTo(doc.lines[i - 1].startTime),
          );
        }
        expect(doc.lines.map((l) => l.text).toList(), [
          'Early intro line',
          'Middle verse line',
          'Late bridge line',
        ]);
      },
    );

    test(
      '4. preserves rapid consecutive singing with very short gaps',
      () async {
        final doc = await fuse(
          whisper: [
            _line('Line one quick', 1000, 2000),
            _line('Line two quick', 2050, 3050),
          ],
          qwen: [
            _line('Line one quick', 1000, 2000),
            _line('Line two quick', 2050, 3050),
          ],
        );
        expect(doc.lines, hasLength(2));
        expect(doc.lines[0].endTime, lessThanOrEqualTo(doc.lines[1].startTime));
      },
    );

    test('5. preserves repeated chorus at distant timestamps', () async {
      final doc = await fuse(
        whisper: [
          _line('Love me two times baby', 10000, 14000),
          _line('Love me two times baby', 70000, 74000),
        ],
        qwen: [
          _line('Love me two times baby', 10000, 14000),
          _line('Love me two times baby', 70000, 74000),
        ],
      );
      expect(doc.lines, hasLength(2));
      expect(doc.lines[0].startTime, const Duration(seconds: 10));
      expect(doc.lines[1].startTime, const Duration(seconds: 70));
    });

    test(
      '6. preserves mixed-language Chinese + English lyrics in order',
      () async {
        final doc = await fuse(
          language: 'auto',
          whisper: [_line('夜色里 we dance tonight', 2000, 5500)],
          qwen: [
            _line('夜色里 we dance tonight', 2000, 5500),
            _line('别离开 stay with me', 7000, 10000),
          ],
        );
        expect(doc.lines, hasLength(2));
        expect(doc.lines[0].text, '夜色里 we dance tonight');
        expect(doc.lines[1].text, '别离开 stay with me');
        expect(doc.lines[0].endTime, lessThanOrEqualTo(doc.lines[1].startTime));
      },
    );

    test(
      '7. suppresses cross-boundary re-segmentation duplicate from Qwen',
      () async {
        final doc = await fuse(
          whisper: [
            _line('I walk the line', 1000, 3500),
            _line('under neon light', 3600, 6000),
          ],
          qwen: [_line('the line under neon', 2200, 5200)],
        );
        expect(doc.lines, hasLength(2));
        expect(doc.lines.map((l) => l.text).toList(), [
          'I walk the line',
          'under neon light',
        ]);
      },
    );

    test(
      '8. retains genuine Anchor-Gap secondary line without false merge',
      () async {
        final doc = await fuse(
          whisper: [
            _line('Anchor verse start', 1000, 4000),
            _line('Anchor verse end', 12000, 15000),
          ],
          qwen: [
            _line('Anchor verse start', 1000, 4000),
            _line('Hidden bridge line in gap', 6000, 9500),
            _line('Anchor verse end', 12000, 15000),
          ],
        );
        expect(doc.lines, hasLength(3));
        expect(doc.lines[1].text, 'Hidden bridge line in gap');
        expect(doc.lines[1].confidence, lessThanOrEqualTo(60));
        expect(doc.lines[0].endTime, lessThanOrEqualTo(doc.lines[1].startTime));
        expect(doc.lines[1].endTime, lessThanOrEqualTo(doc.lines[2].startTime));
      },
    );
  });
}
