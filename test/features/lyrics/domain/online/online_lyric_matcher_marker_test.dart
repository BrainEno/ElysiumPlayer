import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/local_lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_matcher.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_query.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_text_cleanup_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/reference_lyric_text_parser.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

import 'online_lyric_test_support.dart';

void main() {
  final matcher = OnlineLyricMatcher(
    parser: ReferenceLyricTextParser(LocalLyricFileImportService()),
  );
  const query = OnlineLyricQuery(
    title: '灯塔',
    artist: '林小雨',
    duration: Duration(seconds: 30),
  );

  LyricDocument draftOf(List<String> texts) {
    return LyricDocument(
      language: 'zh',
      lines: [
        for (var index = 0; index < texts.length; index++)
          LyricLine(
            text: texts[index],
            startTime: Duration(seconds: 10 + index * 5),
            endTime: Duration(seconds: 13 + index * 5),
          ),
      ],
    );
  }

  test('器乐标记行不进参考覆盖率分母', () {
    const lrc =
        '[00:01.00][音乐]\n'
        '[00:02.00][间奏]\n'
        '[00:10.00]第一句歌词内容\n'
        '[00:15.00]第二句歌词内容\n'
        '[00:20.00]第三句歌词内容';
    final ranked = matcher.rank(
      draft: draftOf(const ['第一句歌词内容', '第二句歌词内容', '第三句歌词内容']),
      candidates: [candidate(lyricText: lrc)],
      query: query,
    );
    final match = ranked.first;
    // 剔除标记行后 3/3；旧行为 3/5=0.6 会跌破收词线。
    expect(match.referenceCoverage, closeTo(1.0, 0.001));
    expect(match.accepted, isTrue);
  });

  test('纯标记歌词被拒收，不产生候选', () {
    const onlyMarkers =
        '[00:01.00][音乐]\n'
        '[00:02.00][间奏]\n'
        '[00:03.00](Instrumental)';
    final ranked = matcher.rank(
      draft: draftOf(const ['第一句歌词内容', '第二句歌词内容', '第三句歌词内容']),
      candidates: [candidate(lyricText: onlyMarkers)],
      query: query,
    );
    expect(ranked, isEmpty);
  });

  test('isAnnotationOnly 认得器乐标记行', () {
    const cleanup = LyricTextCleanupService();
    expect(cleanup.isAnnotationOnly('[音乐]'), isTrue);
    expect(cleanup.isAnnotationOnly('♪♪ ♪'), isTrue);
    expect(cleanup.isAnnotationOnly('[间奏]'), isTrue);
    expect(cleanup.isAnnotationOnly('(Instrumental)'), isTrue);
    expect(cleanup.isAnnotationOnly('[音乐] 夜色'), isFalse);
    expect(cleanup.isAnnotationOnly('窗外的雨停了又下'), isFalse);
    expect(cleanup.isAnnotationOnly('[未知标注]'), isFalse);
  });
}
