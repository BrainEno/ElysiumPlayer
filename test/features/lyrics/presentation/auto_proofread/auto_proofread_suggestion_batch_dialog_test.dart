import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/one_click_proofread_suggestions.dart';
import 'package:lyric_forge_ktv/features/lyrics/presentation/auto_proofread/auto_proofread_suggestion_batch_dialog.dart';

void main() {
  const batch = ProofreadSuggestionBatch([
    ProofreadSuggestion(
      key: 'r2',
      kind: ProofreadSuggestionKind.correction,
      referenceIndex: 2,
      proposedText: '城市的灯一盏盏亮起',
      similarity: 0.78,
      draftText: '城池的灯一盏盏亮光',
      rowNumber: 3,
      startTime: Duration(milliseconds: 20000),
    ),
    ProofreadSuggestion(
      key: 'm4',
      kind: ProofreadSuggestionKind.insertion,
      referenceIndex: 4,
      proposedText: '我们说好不再分离',
      similarity: 0,
    ),
  ]);

  Future<void> openDialog(
    WidgetTester tester,
    Completer<Set<String>?> completer, {
    int leftover = 0,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              return Center(
                child: TextButton(
                  key: const Key('opener'),
                  onPressed: () async {
                    final pending = showAutoProofreadSuggestionBatchDialog(
                      context,
                      suggestions: batch,
                      leftoverReviewCount: leftover,
                    );
                    completer.complete(await pending);
                  },
                  child: const Text('open'),
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('opener')));
    await tester.pumpAndSettle();
  }

  CheckboxListTile rowOf(WidgetTester tester, int index) {
    return tester.widget<CheckboxListTile>(
      find.byKey(Key('auto_proofread_suggestion_batch_row_$index')),
    );
  }

  testWidgets('批次屏默认全选，接受并保存返回全部键', (tester) async {
    final completer = Completer<Set<String>?>();
    await openDialog(tester, completer);
    expect(find.text('灰区建议'), findsOneWidget);
    expect(rowOf(tester, 0).value, isTrue);
    expect(rowOf(tester, 1).value, isTrue);
    expect(find.textContaining('一盏盏亮', findRichText: true), findsOneWidget);
    expect(find.textContaining('补在末尾'), findsOneWidget);
    await tester.tap(
      find.byKey(const Key('auto_proofread_suggestion_batch_apply')),
    );
    await tester.pumpAndSettle();
    expect(await completer.future, {'r2', 'm4'});
  });

  testWidgets('逐条否决：取消勾选后只应用其余', (tester) async {
    final completer = Completer<Set<String>?>();
    await openDialog(tester, completer);
    await tester.tap(
      find.byKey(const Key('auto_proofread_suggestion_batch_row_0')),
    );
    await tester.pumpAndSettle();
    expect(rowOf(tester, 0).value, isFalse);
    await tester.tap(
      find.byKey(const Key('auto_proofread_suggestion_batch_apply')),
    );
    await tester.pumpAndSettle();
    expect(await completer.future, {'m4'});
  });

  testWidgets('全部接受返回全部键，暂不处理返回空', (tester) async {
    final accepted = Completer<Set<String>?>();
    await openDialog(tester, accepted);
    await tester.tap(
      find.byKey(const Key('auto_proofread_suggestion_batch_accept_all')),
    );
    await tester.pumpAndSettle();
    expect(await accepted.future, {'r2', 'm4'});

    final dismissed = Completer<Set<String>?>();
    await openDialog(tester, dismissed);
    await tester.tap(
      find.byKey(const Key('auto_proofread_suggestion_batch_dismiss')),
    );
    await tester.pumpAndSettle();
    expect(await dismissed.future, isNull);
  });

  testWidgets('副题提示未列入本屏的剩余行', (tester) async {
    final completer = Completer<Set<String>?>();
    await openDialog(tester, completer, leftover: 1);
    expect(find.textContaining('另有 1 行未列入本屏'), findsOneWidget);
    await tester.tap(
      find.byKey(const Key('auto_proofread_suggestion_batch_dismiss')),
    );
    await tester.pumpAndSettle();
    await completer.future;
  });
}
