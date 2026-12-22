import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/models/reference_lyric_input.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_matcher.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_query.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/auto_proofread_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/one_click_proofread_use_case.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/widgets/auto_proofread_dialogs.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  testWidgets('在线歌词被判定为 rejected 时仍提供直接采用在线歌词选项', (tester) async {
    const candidate = OnlineLyricCandidate(
      source: OnlineLyricSourceKind.lrclib,
      sourceId: 'rh-1',
      title: 'Roadhouse Blues',
      artist: 'The Doors',
      lyricText:
          '[00:10.00]Keep your eyes on the road\n'
          '[00:14.00]Your hand upon the wheel\n',
    );
    const outcome = AutoProofreadOutcome(
      result: OneClickProofreadResult(
        document: LyricDocument(language: 'en', lines: []),
        reference: null,
        referenceRejected: true,
      ),
      lyricStatus: AutoProofreadLyricStatus.rejected,
      query: OnlineLyricQuery(title: 'Roadhouse Blues', artist: 'The Doors'),
      bestCandidate: OnlineLyricMatch(
        candidate: candidate,
        input: ReferenceLyricInput(lines: [], timed: true, format: 'lrc'),
        score: 0.72,
        draftCoverage: 0.12,
        referenceCoverage: 0.10,
        accepted: false,
      ),
    );

    AutoProofreadFallback? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                picked = await showAutoProofreadFallbackDialog(
                  context,
                  outcome: outcome,
                );
              },
              child: const Text('打开弹窗'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开弹窗'));
    await tester.pumpAndSettle();

    expect(find.textContaining('差异过大'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('auto_proofread_adopt_online_button')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey('auto_proofread_adopt_online_button')),
    );
    await tester.pumpAndSettle();
    expect(picked, isA<AutoProofreadAdoptOnline>());
  });
}
