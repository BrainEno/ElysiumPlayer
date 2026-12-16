/// User-visible strings of the remote KTV projects tab (Slice F of the
/// Media Hub plan). One class so tests can pin the source text.
abstract final class RemoteProjectsText {
  static const String title = '桌面工程';
  static const String loading = '正在读取桌面工程…';
  static const String emptyTitle = '桌面端还没有可传的工程';
  static const String emptyMessage = '在电脑上完成识别或录音的 KTV 工程会出现在这里，下载后可在本机继续编辑。';
  static const String downloadTooltip = '下载到本机';
  static const String importing = '正在下载…';
  static const String imported = '已导入本机';
  static const String importFailedPrefix = '导入失败：';
  static const String projectExists = '本机已有同 id 的工程，导入已取消（不覆盖本地工程）。';
  static const String lyricsCountLabel = '行歌词';
  static const String recordingCountLabel = '个录音';
  static const String originalLabel = '原音';
  static const String normalizedLabel = '整理音轨';
  static const String instrumentalLabel = '伴奏';
  static const String vocalsLabel = '人声';
  static const String coverLabel = '封面';
}
