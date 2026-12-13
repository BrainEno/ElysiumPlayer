import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/one_click_proofread_preview.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  LyricLine line(String id, String text, int startMs) => LyricLine(
    id: id,
    text: text,
    startTime: Duration(milliseconds: startMs),
    endTime: Duration(milliseconds: startMs + 4000),
  );

  LyricDocument doc(List<LyricLine> lines) =>
      LyricDocument(language: 'zh', lines: lines);

  test('按行 id 找出改正、插入与删除的行', () {
    final before = doc([
      line('a', '窗外的雨停了又夏', 10000),
      line('b', '我还在等你的回答', 15000),
      line('c', '谢谢观看', 52000),
    ]);
    final after = doc([
      line('a', '窗外的雨停了又下', 10000),
      line('d', '我们说好不再分离', 30500),
      line('b', '我还在等你的回答', 15000),
    ]);
    final changes = OneClickProofreadChangeSet.diff(
      before: before,
      after: after,
    );
    expect(changes.rows, hasLength(3));
    final corrected = changes.rows.first;
    expect(corrected.kind, OneClickProofreadChangeKind.corrected);
    expect(corrected.before?.text, '窗外的雨停了又夏');
    expect(corrected.after?.text, '窗外的雨停了又下');
    expect(corrected.beforeNumber, 1);
    expect(corrected.afterNumber, 1);
    final inserted = changes.rows[1];
    expect(inserted.kind, OneClickProofreadChangeKind.inserted);
    expect(inserted.after?.text, '我们说好不再分离');
    expect(inserted.afterNumber, 2);
    final removed = changes.rows[2];
    expect(removed.kind, OneClickProofreadChangeKind.removed);
    expect(removed.before?.text, '谢谢观看');
    expect(removed.beforeNumber, 3);
  });

  test('只改时间或置信度的行不进变更集', () {
    final before = doc([line('a', '同一句歌词', 10000)]);
    final after = doc([
      (line('a', '同一句歌词', 10000)).copyWith(
        startTime: const Duration(milliseconds: 11000),
        confidence: 100,
      ),
    ]);
    final changes = OneClickProofreadChangeSet.diff(
      before: before,
      after: after,
    );
    expect(changes.isEmpty, isTrue);
  });

  test('两份文档相同则变更集为空', () {
    final document = doc([line('a', '同一句歌词', 10000)]);
    final changes = OneClickProofreadChangeSet.diff(
      before: document,
      after: document,
    );
    expect(changes.isEmpty, isTrue);
  });
}
