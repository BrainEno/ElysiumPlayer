import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/models/reference_lyric_input.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/models/reference_lyric_line.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/chorus_and_phonetic_proofreader.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/dual_track_alignment_router.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/forced_alignment_proofread_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_strategy_selector.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/run_proofread_use_case.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/vocal_separation_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/firered_asr_chunk_planner.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/vocal_separation_planner.dart';

Future<List<ForcedAlignedSpan>> _noopForcedAlignmentRunner({
  required String audioPath,
  required String text,
  required String language,
  required Duration audioDuration,
}) async => const [];

class _FakeFireRedExecutor implements FireRedAsrChunkExecutor {
  final List<FireRedAsrEnhancementChunk> executedChunks = [];

  @override
  bool get isAvailable => true;

  @override
  String get unavailableReason => '';

  @override
  Future<FireRedAsrChunkTranscript?> transcribeChunk({
    required String audioPath,
    required FireRedAsrEnhancementChunk chunk,
  }) async {
    executedChunks.add(chunk);
    return FireRedAsrChunkTranscript(
      chunk: chunk,
      text: '实测片段转写结果',
      confidence: 92,
    );
  }
}

void main() {
  group('PR #601 Rework: Dual-track safety & production wiring', () {
    test(
      '1. Unmatched reference lines without ASR or forced alignment are preserved as honestReferenceGap instead of silently dropped',
      () {
        final draft = LyricDocument(
          language: 'zh',
          lines: const [
            LyricLine(
              id: 'l1',
              text: '夜色慢慢落下',
              startTime: Duration(seconds: 0),
              endTime: Duration(seconds: 4),
              confidence: 95,
            ),
            LyricLine(
              id: 'l2',
              text: '街灯照亮归途',
              startTime: Duration(seconds: 4),
              endTime: Duration(seconds: 8),
              confidence: 95,
            ),
            // Ref line index 2 ("风吹过安静的桥") was missed by ASR completely
            LyricLine(
              id: 'l4',
              text: '我们终将重逢',
              startTime: Duration(seconds: 14),
              endTime: Duration(seconds: 18),
              confidence: 95,
            ),
          ],
        );
        final reference = ReferenceLyricInput(
          format: 'txt',
          timed: false,
          title: 'Test',
          artist: 'Artist',
          lines: const [
            ReferenceLyricLine(text: '夜色慢慢落下'),
            ReferenceLyricLine(text: '街灯照亮归途'),
            ReferenceLyricLine(text: '风吹过安静的桥'),
            ReferenceLyricLine(text: '我们终将重逢'),
          ],
        );

        final routing = const DualTrackAlignmentRouter().route(
          asrDraft: draft,
          reference: reference,
        );

        expect(routing.route, DualTrackRoute.track1ReferenceForcedAlignment);
        expect(routing.honestReferenceGapCount, 1);
        final gapDecision = routing.decisions.singleWhere(
          (d) => d.disposition == DualTrackLineDisposition.honestReferenceGap,
        );
        expect(gapDecision.line.text, '风吹过安静的桥');
        expect(gapDecision.line.confidence, 0);
        expect(
          gapDecision.line.confidenceSource,
          LyricConfidenceSource.unscored,
        );
        expect(
          gapDecision.line.startTime >= const Duration(seconds: 8) &&
              gapDecision.line.endTime <= const Duration(seconds: 14),
          isTrue,
        );
        expect(
          routing.document.lines.map((l) => l.text).toList(),
          contains('风吹过安静的桥'),
        );
      },
    );

    test(
      '2. CrossChorusConsistencyRepairer keeps original target confidence, records donorConfidence, and supports reversible revertAll',
      () {
        final doc = LyricDocument(
          language: 'zh',
          lines: const [
            LyricLine(
              id: 'c1',
              text: '在星河之下再次相遇',
              startTime: Duration(seconds: 10),
              endTime: Duration(seconds: 15),
              confidence: 96,
            ),
            LyricLine(
              id: 'c2',
              text: '在星河之下在次相遇',
              startTime: Duration(seconds: 40),
              endTime: Duration(seconds: 45),
              confidence: 62,
            ),
          ],
        );

        final repaired = const CrossChorusConsistencyRepairer().repair(doc);
        expect(repaired.corrections, hasLength(1));
        final c = repaired.corrections.single;
        expect(c.lineId, 'c2');
        expect(c.beforeText, '在星河之下在次相遇');
        expect(c.afterText, '在星河之下再次相遇');
        expect(c.donorConfidence, 96);
        expect(c.applied, isTrue);

        // Target line confidence must NOT be inflated to donor's 96.
        expect(repaired.document.lines[1].text, '在星河之下再次相遇');
        expect(repaired.document.lines[1].confidence, 62);

        // Reordering lines must NOT break revert by stable lineId!
        final reordered = LyricDocument(
          language: 'zh',
          lines: [repaired.document.lines[1], repaired.document.lines[0]],
        );
        expect(c.resolveCurrentIndex(reordered), 0);
        final reverted = repaired.revertAll(reordered);
        expect(reverted.lines[0].id, 'c2');
        expect(reverted.lines[0].text, '在星河之下在次相遇');
        expect(reverted.lines[1].text, '在星河之下再次相遇');
      },
    );

    test(
      '3. PhoneticConstrainedProofreader removes risky poetic rules and defaults to suggestion-only (autoApply=false)',
      () {
        const riskyRules = ['风尘里', '夜落', '留连', '向往是', '再见一面试', '人海茫茫在'];
        for (final risky in riskyRules) {
          expect(
            PhoneticConstrainedProofreader.defaultHomophoneRules.containsKey(
              risky,
            ),
            isFalse,
            reason: 'Risky context-dependent rule "$risky" must be removed',
          );
        }

        final doc = LyricDocument(
          language: 'zh',
          lines: const [
            LyricLine(
              id: 'p1',
              text: '我在风尘里留连夜落',
              startTime: Duration(seconds: 0),
              endTime: Duration(seconds: 4),
              confidence: 65,
            ),
            LyricLine(
              id: 'p2',
              text: '我们以经在次出发',
              startTime: Duration(seconds: 5),
              endTime: Duration(seconds: 9),
              confidence: 70,
            ),
          ],
        );

        final suggestionOnly = const PhoneticConstrainedProofreader().repair(
          doc,
        );
        // Risky poetic line untouched
        expect(suggestionOnly.document.lines[0].text, '我在风尘里留连夜落');
        // Unambiguous typo produces a suggestion without mutating doc by default
        expect(suggestionOnly.document.lines[1].text, '我们以经在次出发');
        expect(suggestionOnly.corrections, hasLength(1));
        expect(suggestionOnly.corrections.single.applied, isFalse);
        expect(suggestionOnly.corrections.single.afterText, '我们已经再次出发');

        // Explicit autoApply opt-in mutates and can be reverted
        final applied = const PhoneticConstrainedProofreader(
          autoApply: true,
        ).repair(doc);
        expect(applied.document.lines[1].text, '我们已经再次出发');
        expect(applied.corrections.single.applied, isTrue);
        expect(applied.revertAll().lines[1].text, '我们以经在次出发');
      },
    );

    test(
      '4. RunProofreadUseCase wires dualTrackRouting, corrections, and stable lineId focusedReviewQueue into production',
      () async {
        final useCase = RunProofreadUseCase(runner: _noopForcedAlignmentRunner);
        final draft = LyricDocument(
          language: 'zh',
          lines: const [
            LyricLine(
              id: 'line-a',
              text: '在星河之下再次相遇',
              startTime: Duration(seconds: 0),
              endTime: Duration(seconds: 4),
              confidence: 96,
            ),
            LyricLine(
              id: 'line-b',
              text: '我们以经走过长夜',
              startTime: Duration(seconds: 20),
              endTime: Duration(seconds: 24),
              confidence: 70,
            ),
            LyricLine(
              id: 'line-c',
              text: '在星河之下在次相遇',
              startTime: Duration(seconds: 35),
              endTime: Duration(seconds: 40),
              confidence: 60,
            ),
          ],
        );

        final result = await useCase.build(
          draft: draft,
          strategy: LyricSourceStrategy.asrFirst,
        );

        expect(result.dualTrackRouting, isNotNull);
        expect(result.dualTrackRouting!.route, DualTrackRoute.track2AsrFirst);
        expect(result.proofreadCorrections, isNotEmpty);
        expect(result.focusedReviewQueue, isNotEmpty);
        expect(
          result.focusedReviewQueue.every((item) => item.lineId != null),
          isTrue,
        );
        // Verify stable lineId resolution after reordering
        final reordered = LyricDocument(
          language: 'zh',
          lines: draft.lines.reversed.toList(),
        );
        final targetItem = result.focusedReviewQueue.firstWhere(
          (i) => i.lineId == 'line-b',
        );
        expect(targetItem.resolveCurrentIndex(reordered), 1);
      },
    );

    test(
      '5. FireRedAsrEnhancementRunner reports unavailable honestly by default and executes bounded chunks when executor is available',
      () async {
        final doc = LyricDocument(
          language: 'zh',
          lines: const [
            LyricLine(
              id: 'f1',
              text: '低置信中文片段',
              startTime: Duration(seconds: 10),
              endTime: Duration(seconds: 16),
              confidence: 58,
            ),
          ],
        );

        // Default honest unavailable fallback
        final unavailableRes = await const FireRedAsrEnhancementRunner().run(
          audioPath: '/tmp/song.wav',
          document: doc,
        );
        expect(unavailableRes.status, FireRedEnhancementStatus.unavailable);
        expect(unavailableRes.plannedChunks, hasLength(1));
        expect(unavailableRes.transcripts, isEmpty);

        // Executable backend
        final fakeExecutor = _FakeFireRedExecutor();
        final executedRes = await FireRedAsrEnhancementRunner(
          executor: fakeExecutor,
        ).run(audioPath: '/tmp/song.wav', document: doc);
        expect(executedRes.status, FireRedEnhancementStatus.executed);
        expect(fakeExecutor.executedChunks, hasLength(1));
        expect(executedRes.transcripts.single.text, '实测片段转写结果');
      },
    );

    test(
      '6. VocalSeparationPlanner honestly falls back from RoFormer to htdemucs when RoFormer backend is unavailable',
      () {
        const planner = VocalSeparationPlanner();
        final audio = AudioAsset(
          originalPath: '/tmp/track.flac',
          format: 'flac',
          duration: const Duration(minutes: 3),
        );
        final facts = VocalSeparationFacts(
          sourceExists: true,
          sourceBytes: 123456,
          sourceModified: DateTime.utc(2026, 1, 1),
          vocalFileExists: false,
        );

        final plan = planner.plan(
          audio: audio,
          preference: VocalSeparationPreference.automatic,
          platformSupported: true,
          separatorRevision: 'v1',
          facts: facts,
          modelFamily: VocalSeparationModelFamily.bsRoformer,
          backendAvailability:
              VocalSeparationBackendAvailability.bundledHtdemucsOnly,
        );

        expect(plan.action, VocalSeparationAction.run);
        expect(plan.modelResolution, isNotNull);
        expect(
          plan.modelResolution!.requestedFamily,
          VocalSeparationModelFamily.bsRoformer,
        );
        expect(
          plan.modelResolution!.effectiveFamily,
          VocalSeparationModelFamily.htdemucs,
        );
        expect(plan.modelResolution!.didFallback, isTrue);
        expect(plan.modelResolution!.fallbackReason, contains('bsRoformer'));
      },
    );
  });
}
