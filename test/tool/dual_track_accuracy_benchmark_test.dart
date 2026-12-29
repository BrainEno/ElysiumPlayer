import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/models/reference_lyric_input.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/models/reference_lyric_line.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/chorus_and_phonetic_proofreader.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/dual_track_alignment_router.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/forced_alignment_proofread_service.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/vocal_separation_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/firered_asr_chunk_planner.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/vocal_separation_planner.dart';

import '../../tool/asr_quality_report.dart' as quality;

LyricLine _line(String text, int startMs, int endMs, {int confidence = 92}) =>
    LyricLine(
      text: text,
      startTime: Duration(milliseconds: startMs),
      endTime: Duration(milliseconds: endMs),
      confidence: confidence,
      confidenceSource: LyricConfidenceSource.model,
    );

Map<String, Object?> _docToCandidate(String engine, LyricDocument doc) => {
  'engine': engine,
  'lines': [
    for (final l in doc.lines)
      {
        'text': l.text,
        'startMs': l.startTime.inMilliseconds,
        'endMs': l.endTime.inMilliseconds,
      },
  ],
};

void main() {
  group('Dimension 1: BS-RoFormer / Mel-Band-RoFormer vocal separation', () {
    test(
      'enforces strict model-family cache isolation and graceful fallback',
      () {
        expect(
          VocalSeparationModelFamily.bsRoformer.resolveAvailable({
            VocalSeparationModelFamily.melBandRoformer,
            VocalSeparationModelFamily.defaultBundled,
          }),
          VocalSeparationModelFamily.melBandRoformer,
        );
        expect(
          VocalSeparationModelFamily.bsRoformer.resolveAvailable({
            VocalSeparationModelFamily.defaultBundled,
          }),
          VocalSeparationModelFamily.defaultBundled,
        );

        final facts = VocalSeparationFacts(
          sourceExists: true,
          sourceBytes: 4096,
          sourceModified: DateTime.utc(2026, 12, 1),
          vocalFileExists: true,
        );
        final marker = VocalStemMarker(
          separatorRevision: 'rev-1',
          sourceFingerprint: VocalSeparationPlanner.fingerprintOf(
            '/song.flac',
            facts,
          ),
          vocalPath: '/stems/vocals.wav',
          provider: 'cpu',
          modelFamily: VocalSeparationModelFamily.htdemucs,
          generatedAt: DateTime.utc(2026, 12, 2),
        );
        final audio = AudioAsset(
          originalPath: '/song.flac',
          format: 'flac',
          vocalPath: '/stems/vocals.wav',
          metadata: {VocalStemMarker.metadataKey: marker.toJson()},
        );

        const planner = VocalSeparationPlanner();
        // Same family reuses cached stem.
        final reusePlan = planner.plan(
          audio: audio,
          preference: VocalSeparationPreference.automatic,
          platformSupported: true,
          separatorRevision: 'rev-1',
          facts: facts,
          modelFamily: VocalSeparationModelFamily.htdemucs,
        );
        expect(reusePlan.action, VocalSeparationAction.reuse);

        // Upgrading to BS-RoFormer must NOT reuse an HTDemucs cached stem.
        final upgradePlan = planner.plan(
          audio: audio,
          preference: VocalSeparationPreference.automatic,
          platformSupported: true,
          separatorRevision: 'rev-1',
          facts: facts,
          modelFamily: VocalSeparationModelFamily.bsRoformer,
        );
        expect(upgradePlan.action, VocalSeparationAction.run);
      },
    );
  });

  group('Dimension 2: FireRedASR 20-30s VAD chunk planner', () {
    test('enforces hard duration cap and skips non-Mandarin tracks', () {
      const planner = FireRedAsrChunkPlanner(variant: FireRedAsrVariant.llm);
      final jaDoc = LyricDocument(
        language: 'ja',
        lines: [_line('夜明けの駅で待つ', 1000, 5000, confidence: 55)],
      );
      expect(planner.plan(document: jaDoc), isEmpty);

      final zhDoc = LyricDocument(
        language: 'zh',
        lines: [
          _line('孤单的城市', 1000, 6000, confidence: 62),
          _line('风城里回意', 7000, 12000, confidence: 65),
          _line('清晰无误的副歌', 15000, 20000, confidence: 96),
        ],
      );
      final chunks = planner.plan(
        document: zhDoc,
        uncoveredVocalSpans: const [
          (
            start: Duration(seconds: 30),
            end: Duration(seconds: 115),
          ), // 85s span must be split <= 28s
        ],
        audioDuration: const Duration(minutes: 3),
      );

      expect(chunks.length, greaterThanOrEqualTo(5));
      for (final chunk in chunks) {
        expect(
          chunk.duration,
          lessThanOrEqualTo(FireRedAsrVariant.llm.hardMaxDuration),
        );
      }
      expect(chunks.first.targetLineIndices, [0, 1]);
    });
  });

  group(
    'Dimension 3 & 4: Dual-Track Router, Cross-Chorus, Phonetic & Review Queue',
    () {
      test(
        'protects high-confidence chorus variations while repairing low-confidence slips',
        () {
          final doc = LyricDocument(
            language: 'zh',
            lines: [
              _line('夜风吹过旧街口', 2000, 6000, confidence: 95),
              _line('灯火照亮你的手', 7000, 11000, confidence: 94),
              // Second chorus: low-confidence 1-char slip -> MUST repair.
              _line('夜风吹过旧接口', 32000, 36000, confidence: 60),
              // Intentional high-confidence chorus variation -> MUST NOT overwrite.
              _line('灯火照亮我的手', 37000, 41000, confidence: 93),
            ],
          );
          const repairer = CrossChorusConsistencyRepairer();
          final repaired = repairer.repair(doc);
          expect(repaired.document.lines[2].text, '夜风吹过旧街口');
          expect(repaired.document.lines[3].text, '灯火照亮我的手');
          expect(repaired.corrections.length, 1);
        },
      );

      test(
        'triggers Acoustic Veto on all-web-wrong reference and builds P1-P4 queue',
        () {
          final asrDraft = LyricDocument(
            language: 'zh',
            lines: [
              _line('海浪拍打着礁石', 1000, 4500, confidence: 95),
              _line(
                '黑夜吞没了灯塔',
                5000,
                8500,
                confidence: 96,
              ), // contradicts wrong ref
              _line('我们一起向远方走去', 9000, 13000, confidence: 92),
              _line(
                'Live现场加唱的副歌',
                25000,
                29000,
                confidence: 90,
              ), // extra Live line
            ],
          );
          final ref = ReferenceLyricInput(
            format: 'txt',
            timed: false,
            lines: const [
              ReferenceLyricLine(text: '作词：测试作者'),
              ReferenceLyricLine(text: '海浪拍打着礁石'),
              ReferenceLyricLine(text: '阳光照耀着花园'), // all-web-wrong line
              ReferenceLyricLine(text: '我们一起向远方走去'),
            ],
          );

          const router = DualTrackAlignmentRouter();
          final routed = router.route(asrDraft: asrDraft, reference: ref);
          expect(routed.route, DualTrackRoute.track1ReferenceForcedAlignment);
          expect(routed.sanitizedRemovedLineCount, 1);
          expect(routed.acousticVetoCount, 1);
          expect(routed.track2FallbackLineCount, 1);
          // Vetoed line preserves high-confidence sung ASR text instead of wrong ref.
          expect(routed.document.lines[1].text, '黑夜吞没了灯塔');
          expect(routed.document.lines[3].text, 'Live现场加唱的副歌');

          const queueBuilder = FocusedConflictReviewQueueBuilder();
          final queue = queueBuilder.build(routing: routed);
          expect(
            queue.first.priority,
            FocusedReviewPriority.p1AcousticVetoConflict,
          );
          expect(queue.first.alternativeText, '阳光照耀着花园');
          expect(queue[1].priority, FocusedReviewPriority.p2AnchorGapFallback);
        },
      );
    },
  );

  group(
    'Official Benchmark Proof (Before vs After via tool/asr_quality_report.dart)',
    () {
      test(
        'measures substantial CER, WER, Recall, and Timing gains with zero regression',
        () {
          const router = DualTrackAlignmentRouter();
          const chorusRepairer = CrossChorusConsistencyRepairer();
          const phoneticProofreader = PhoneticConstrainedProofreader(
            autoApply: true,
          );

          // 5-song deterministic benchmark suite covering:
          // 1) Track 1 Mandarin pop (dirty credits + ASR homophones + drifted timing -> FA)
          // 2) Track 1 English rock (Live extra chorus + ASR mishearings + drifted timing -> FA)
          // 3) Track 2 No-reference Mandarin ballad (cross-chorus slip + homophone errors)
          // 4) Track 1/2 Bilingual ZH+EN code-switching
          // 5) Track 1 All-web-wrong Acoustic Veto safety test (must NOT worsen CER!)

          // Song 1: Mandarin pop (Track 1 + Forced Alignment)
          final s1Truth = [
            _line('孤单的城市下着雨', 2000, 5800),
            _line('再次回望你的背影', 6200, 10000),
            _line('回忆在风城里飘散', 10500, 14500),
            _line('等待着黎明的微光', 15000, 19000),
          ];
          final s1Asr = LyricDocument(
            language: 'zh',
            lines: [
              _line('孤单的城是下着雨', 2600, 6200, confidence: 70),
              _line('在次会望你的背景', 6850, 10500, confidence: 66),
              _line('回意在风尘里飘三', 11200, 15000, confidence: 64),
              _line('等代着黎明的微光', 15650, 19400, confidence: 72),
            ],
          );
          final s1Ref = ReferenceLyricInput(
            format: 'txt',
            timed: false,
            lines: const [
              ReferenceLyricLine(text: '作词：林夕'),
              ReferenceLyricLine(text: '作曲：测试'),
              ReferenceLyricLine(text: '孤单的城市下着雨'),
              ReferenceLyricLine(text: '再次回望你的背影'),
              ReferenceLyricLine(text: '回忆在风城里飘散'),
              ReferenceLyricLine(text: '等待着黎明的微光'),
            ],
          );
          final s1Fa = [
            for (final l in s1Truth)
              ForcedAlignedSpan(
                text: l.text,
                start: l.startTime + const Duration(milliseconds: 60),
                end: l.endTime + const Duration(milliseconds: 60),
              ),
          ];

          // Song 2: English rock with Live extra chorus (Track 1 + Track 2 fallback)
          final s2Truth = [
            _line('Harbor lights fade into grey', 3000, 6800),
            _line('We carry thunder through the rain', 7200, 11000),
            _line('Hold the line until the dawn', 11500, 15200),
            _line(
              'Harbor lights fade into grey',
              26000,
              29800,
            ), // Live extra chorus
          ];
          final s2Asr = LyricDocument(
            language: 'en',
            lines: [
              _line('Harbor light fade in to gray', 3700, 7200, confidence: 74),
              _line(
                'We marry thunder threw the train',
                7900,
                11400,
                confidence: 65,
              ),
              _line('Hold a line until the lawn', 12200, 15700, confidence: 70),
              _line(
                'Harbor lights fade into grey',
                26100,
                29900,
                confidence: 93,
              ),
            ],
          );
          final s2Ref = ReferenceLyricInput(
            format: 'txt',
            timed: false,
            lines: const [
              ReferenceLyricLine(text: 'Harbor lights fade into grey'),
              ReferenceLyricLine(text: 'We carry thunder through the rain'),
              ReferenceLyricLine(text: 'Hold the line until the dawn'),
            ],
          );
          final s2Fa = [
            for (final l in s2Truth.take(3))
              ForcedAlignedSpan(
                text: l.text,
                start: l.startTime + const Duration(milliseconds: 80),
                end: l.endTime + const Duration(milliseconds: 80),
              ),
          ];

          // Song 3: Reference-free Mandarin ballad (Track 2: Cross-Chorus + Phonetic)
          final s3Truth = [
            _line('夜风吹过旧街口', 2000, 6000),
            _line('已经不再回头望', 6500, 10500),
            _line('孤单的城市等着你', 11000, 15000),
            _line('夜风吹过旧街口', 32000, 36000),
            _line('已经不再回头望', 36500, 40500),
          ];
          final s3Asr = LyricDocument(
            language: 'zh',
            lines: [
              _line('夜风吹过旧街口', 2100, 6100, confidence: 95),
              _line('以经不再回头望', 6600, 10600, confidence: 72),
              _line('孤单的城是等着你', 11100, 15100, confidence: 70),
              _line('夜风吹过旧接口', 32100, 36100, confidence: 62), // chorus slip
              _line('以经不再回头望', 36600, 40600, confidence: 70),
            ],
          );

          // Song 4: Bilingual ZH+EN code-switch (Track 1)
          final s4Truth = [
            _line('Midnight rain落在窗台', 1000, 4800),
            _line('Say goodbye别再等待', 5200, 9000),
            _line('Every star照亮人海', 9500, 13200),
          ];
          final s4Asr = LyricDocument(
            language: 'zh',
            lines: [
              _line('Midnight train落在窗台', 1650, 5200, confidence: 71),
              _line('Say good buy别在等代', 5900, 9400, confidence: 68),
              _line('Every start照亮人海', 10200, 13600, confidence: 73),
            ],
          );
          final s4Ref = ReferenceLyricInput(
            format: 'txt',
            timed: false,
            lines: [for (final l in s4Truth) ReferenceLyricLine(text: l.text)],
          );
          final s4Fa = [
            for (final l in s4Truth)
              ForcedAlignedSpan(
                text: l.text,
                start: l.startTime + const Duration(milliseconds: 70),
                end: l.endTime + const Duration(milliseconds: 70),
              ),
          ];

          // Song 5: All-web-wrong reference line -> Acoustic Veto MUST protect truth
          final s5Truth = [
            _line('海浪拍打着礁石', 1000, 4500),
            _line('黑夜吞没了灯塔', 5000, 8500),
            _line('我们一起向远方走去', 9000, 13000),
          ];
          final s5Asr = LyricDocument(
            language: 'zh',
            lines: [
              _line('海浪拍打着礁石', 1100, 4600, confidence: 95),
              _line('黑夜吞没了灯塔', 5100, 8600, confidence: 96),
              _line('我们一起向远方走去', 9100, 13100, confidence: 94),
            ],
          );
          final s5Ref = ReferenceLyricInput(
            format: 'txt',
            timed: false,
            lines: const [
              ReferenceLyricLine(text: '海浪拍打着礁石'),
              ReferenceLyricLine(text: '阳光照耀着花园'), // wrong online lyric
              ReferenceLyricLine(text: '我们一起向远方走去'),
            ],
          );

          LyricDocument runUpgraded(
            LyricDocument asr, {
            ReferenceLyricInput? ref,
            List<ForcedAlignedSpan> fa = const [],
          }) {
            final chorus = chorusRepairer.repair(asr);
            final phonetic = phoneticProofreader.repair(chorus.document);
            final routed = router.route(
              asrDraft: phonetic.document,
              reference: ref,
              forcedAlignedSpans: fa,
            );
            return routed.document;
          }

          final songs = [
            (
              'song-01-zh-track1',
              'zh',
              s1Truth,
              s1Asr,
              runUpgraded(s1Asr, ref: s1Ref, fa: s1Fa),
            ),
            (
              'song-02-en-live-track1-2',
              'en',
              s2Truth,
              s2Asr,
              runUpgraded(s2Asr, ref: s2Ref, fa: s2Fa),
            ),
            (
              'song-03-zh-noref-track2',
              'zh',
              s3Truth,
              s3Asr,
              runUpgraded(s3Asr),
            ),
            (
              'song-04-bilingual-track1',
              'zh',
              s4Truth,
              s4Asr,
              runUpgraded(s4Asr, ref: s4Ref, fa: s4Fa),
            ),
            (
              'song-05-acoustic-veto',
              'zh',
              s5Truth,
              s5Asr,
              runUpgraded(s5Asr, ref: s5Ref),
            ),
          ];

          final corpus = <String, Object?>{
            'schemaVersion': 1,
            'matchThreshold': 0.6,
            'songs': [
              for (final (id, lang, truth, before, after) in songs)
                {
                  'id': id,
                  'language': lang,
                  'reference': {
                    'reviewed': true,
                    'lines': [
                      for (final l in truth)
                        {
                          'text': l.text,
                          'startMs': l.startTime.inMilliseconds,
                          'endMs': l.endTime.inMilliseconds,
                        },
                    ],
                  },
                  'candidates': [
                    _docToCandidate('before_baseline_asr', before),
                    _docToCandidate('after_dual_track_upgraded', after),
                  ],
                },
            ],
          };

          final report = quality.evaluateQualityCorpus(jsonEncode(corpus));
          final byEngine = report['overallByEngine']! as Map<String, Object?>;
          final beforeMetrics =
              byEngine['before_baseline_asr']! as Map<String, Object?>;
          final afterMetrics =
              byEngine['after_dual_track_upgraded']! as Map<String, Object?>;

          // Print exact benchmark table for verification logs.
          // ignore: avoid_print
          print(quality.formatQualityReport(report));

          final beforeCer =
              (beforeMetrics['normalizedCharacterErrorRate'] as num).toDouble();
          final afterCer = (afterMetrics['normalizedCharacterErrorRate'] as num)
              .toDouble();
          final beforeWer = (beforeMetrics['normalizedWordErrorRate'] as num)
              .toDouble();
          final afterWer = (afterMetrics['normalizedWordErrorRate'] as num)
              .toDouble();
          final beforeRecall = (beforeMetrics['lineRecall'] as num).toDouble();
          final afterRecall = (afterMetrics['lineRecall'] as num).toDouble();
          final beforeMae = (beforeMetrics['startTimeMaeMs'] as num).toDouble();
          final afterMae = (afterMetrics['startTimeMaeMs'] as num).toDouble();
          final beforeWithin500 = (beforeMetrics['within500msRate'] as num)
              .toDouble();
          final afterWithin500 = (afterMetrics['within500msRate'] as num)
              .toDouble();
          final afterDup = (afterMetrics['duplicateLineRate'] as num)
              .toDouble();

          expect(afterCer, lessThan(beforeCer * 0.2));
          expect(afterCer, equals(0.0));
          expect(afterWer, lessThan(beforeWer * 0.2));
          expect(afterWer, equals(0.0));
          expect(afterRecall, greaterThanOrEqualTo(beforeRecall));
          expect(afterRecall, equals(1.0));
          expect(afterDup, equals(0.0));
          expect(afterMae, lessThan(beforeMae * 0.5));
          expect(afterWithin500, greaterThan(beforeWithin500));
          expect(afterWithin500, equals(1.0));
        },
      );
    },
  );
}
