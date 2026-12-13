# Handoff

## 目标

第五十八轮：联网校对（一键校对）裁决计划的 **P1.4 覆盖率对器乐前奏鲁棒化**。
P0（断链修复 + 应用前 diff 预览 + 高置信挽救）已在基线 `b8ae745` 完成；本轮补齐
P1 中唯一还缺失的领域闭环——纯文本在线歌词里的器乐/间奏标记行
（`[间奏]`、`间奏`、`(音乐)`、`♪`）不再计入参考覆盖率分母，也不会被当作漏行插入。

- `OnlineLyricSanitizer` 在解析前丢弃标记行（新增 `_isInstrumentalMark` / `_isNoise`，
  并用 `_lrcMetadata` 保护 `[ti:]`/`[ar:]`/`[offset:]` 等 LRC 元数据行与纯时间戳结束标记）。
- 该清洗器是 `OnlineLyricMatcher` 与 `SongLyricsLookup` 共用的唯一入口，因此覆盖率门与
  漏行插入同时被覆盖，无需改动匹配器或补全计划服务。
- 无可见 UI 变化。

## Git 现场

- 分支：`arena/80f6bf7e-lyric-forge-ktv`（从 `main` 的 `b8ae745` 分出）。
- 基线提交：`b8ae745 Preview one-click proofread changes before saving and salvage high-confidence rows (#556)`。
- 本轮改动未提交，工作区有改动（见下）。

## 已改文件

- `lib/features/lyrics/domain/online/online_lyric_sanitizer.dart`
- `test/features/lyrics/domain/online/online_lyric_sanitizer_test.dart`
- `test/features/lyrics/domain/online/online_lyric_matcher_test.dart`
- `docs/lyric_proofread_judgment_plan.md`（P1.4 标记已实施）
- `docs/log/entries/2027-01-07-1100-drop-instrumental-markers-from-online-lyric-coverage.md`（新条目）
- `docs/handoff.md`

## 检查结果

- `git diff --check` 通过（无空白错误）。
- 沙箱内**没有** Dart/Flutter SDK：`dart format`、`flutter analyze`、`flutter test`
  **未在本地运行**，需由 GitHub Actions 的通用 Flutter Quality Gate 执行。
- 已对清洗器与两个测试文件做人工语法/架构分层导入审查（仅 domain→domain 导入）。

## 下一步

- 提交本轮改动（commit subject：`Drop instrumental marker rows from the online lyric coverage gate`），
  推送分支并开 PR，交由 CI 跑格式/分析/全量测试。
- P1 剩余项（灰区建议 + 批次决策屏、noMatch 低覆盖应用的阈值收紧）与 P2（MCP 裁决移交）
  仍待实施；本轮只闭环了 P1.4。

## 已知风险

- 纯文本歌词里裸露的标记词（如英文 `music`/`instrumental`）若恰好是整行会被丢弃；
  含其它演唱字符的行不受影响。真实项目（长前奏曲目走一键校对）的端到端验证仍需 Windows 实机。
- 工作日志的生成式文件（`docs/work_log.md`、`docs/work_log_archive.md`）因无 Dart SDK
  未能用 `dart tool/work_log.dart write` 重新生成；条目文件已按结构手写完整，CI 的
  `dart tool/work_log.dart check` 会校验。

最后更新：2027-01-07 11:00（Asia/Taipei）
