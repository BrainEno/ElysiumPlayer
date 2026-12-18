# [2026-12-17 17:30] Sharpen the player UI and hand proofreading to the local agent

- Scope: round 68, seven interface corrections from the user's three
  screenshots, one round: (1) mixed typefaces leak through monospace
  styles; (2) the player card's transport group hugs the left edge; (3)
  the main screen has no button that opens lyrics at all — add one icon
  button that switches 默认显示 ⇄ 滚动歌词; (4) the editor row's
  now-playing icon floats above the row instead of centring; (5) the
  proofreading menu's layout and alignment are hard to read and carry too
  many items — align the grid first, then prune to what proofreading
  really needs; (6) recognition projects gain 重跑识别 with per-engine
  buttons (Qwen 单独识别 / Whisper 单独识别) over the existing
  IndependentProjectRerunWorkflow, which until now had no user-facing
  entry at all; (7) MCP must stop being a decoration: the 本地代理
  workbench makes the agent's proofreading visible and reviewable.
  - (1) `AppTypography.applyMonospace` carries the Chinese fallback chain
    into fixed-pitch styles; the two raw `fontFamily: 'monospace'` leaks
    (transcription ready-import metadata value, lyric export preview)
    and the workbench's token/tool monospace rows go through it. Every
    Chinese label keeps one typeface (the one-font-per-label baseline
    from 2026-12-16).
  - (2) The transport bar shrink-wraps to its five buttons, so a bare bar
    in the left-aligned details Column hugs the edge; wrapping it in
    `Center` puts 上一首/后退 10 秒/播放/前进 10 秒/下一首 in the middle
    of the card. The volume row keeps its full-width slider.
  - (3) `player_lyrics_display_panel.dart` (new): `PlayerLyricsDisplayMode`
    = hidden → 默认显示 (static list, playing line marked, never moves)
    → 滚动歌词 (follows playback and keeps the playing line in view) →
    hidden. One `PlayerLyricsModeButton` on the badge row cycles it and
    shows the mode in its tooltip. Lines resolve through the paired
    lyric project (`PlaybackLyricsResolver` → `ProjectManifest.
    lyricDocument`), loaded once per queue item; tapping a line seeks to
    it. The panel sits under the player card in every non-compact layout.
  - (4) `lyric_review_row.dart` no longer pins the leading column to the
    top when the row expands; number, now-playing icon and audition
    button share the row's vertical centre line.
  - (5) The proofread menu is one aligned grid: every row a 22 px icon
    column + one-line title over a one-line explanation (both ellipsised,
    one row height), section headers on the same grid, one fixed menu
    width (372). The prune keeps 校对-essential entries visible —
    一键校对/智能校对/粘贴参考歌词/识别有人声没歌词/恢复人声检查删除的行,
    文本查找替换/整理断行, the collapsed 单项检查 submenu, 对比与回滚 —
    and tucks 仅识别这一段/打轴/逐字打谱/平移时间轴 into one collapsed
    更多工具 submenu, so expert tools stay reachable without weighing on
    the everyday menu. The settings shortcut is gone (设置页 owns it).
  - (6) `independent_rerun_dialog.dart` (new): engine pick (Qwen 单独 /
    Whisper 单独 with plain descriptions) → phase progress with cancel →
    review, comparing the saved candidate against the current lyrics
    row by row (`IndependentSnapshotComparison`). 采用候选歌词 swaps the
    lyrics through `updateProjectIfUnchanged` with the revision the
    candidate recorded, stores provenance under `independentRerunApply`,
    and keeps the original document in the candidate record — one apply
    point, reversible (D-052). 保留当前歌词 changes nothing. The two
    engine buttons live in the project detail action panel under
    重新识别歌词; `IndependentProjectRerunWorkflow` is assembled once in
    `screen_assembly.dart` and passed as `ProjectDetailDependencies.
    independentRerun` (null hides the buttons).
  - (7) The MCP workbench (`agent_mcp_workbench_dialog.dart`, new) is the
    user-facing face of the agent: server status, start/stop, connection
    URL and one-shot token with copy buttons, and an agent journal —
    `AgentAdjudicationTools` reports every write-side tool call
    (propose_corrections / apply_proposal) as an `AgentActivityRecord`
    and `AgentMcpService` keeps the last 200 newest-first, so the user
    supervises the proofreading the agent does instead of trusting a
    black box. `buildAgentMcpService` now memoises one shared service so
    the settings card and the workbench show the same server and the
    same journal. Entries: 校对 menu 本地代理校对（MCP） and the
    settings card's 打开工作台.
- Files: core `app_typography.dart` (applyMonospace); player
  `quick_play_screen.dart` (centred transport, lyric mode state, panel
  plumbing), `player_lyrics_display_panel.dart` (new); lyrics
  `lyric_review_row.dart` (vertical centre), `lyric_proofread_menu_button.dart`
  (aligned grid, prune, agent entry), `lyric_editor_actions.dart`
  (onAgentWorkbench), `lyric_editor_dependencies.dart` (agentMcp),
  `agent_adjudication_tools.dart` (AgentActivityRecord + journal hooks),
  `agent_mcp_service.dart` (activityLog), `agent_mcp_workbench_dialog.dart`
  (new), `lyric_export_dialog.dart` (monospace fallback); transcription
  `independent_rerun_dialog.dart` (new); project
  `project_detail_dependencies.dart`, `project_detail_action_panel.dart`,
  `project_detail_content.dart`, `project_detail_screen.dart` (rerun
  buttons + dialog); settings `agent_mcp_settings_card.dart` (workbench
  entry, service as source of truth); import
  `transcription_ready_import_screen.dart` (monospace fallback); app
  `agent_mcp_assembly.dart` (shared service), `screen_assembly.dart`,
  `lyric_editor_assembly.dart`; tests
  `lyric_proofread_menu_button_test.dart` (pruned order), architecture
  `feature_dependency_baseline.dart` (two presentation edges).
- Validation:
  - 自动化测试证明: CI 台账（首轮即回填）：
    1. `50031146859` Flutter Quality Gate ❌ dart format 欠账 7 档
       （independent_rerun_dialog / project_detail_action_panel /
       player_lyrics_display_panel / quick_play_screen /
       lyric_proofread_menu_button / agent_mcp_workbench_dialog /
       app_typography）；`50031146871` KTV history ❌ analyze 硬错误
       （`AgentActivityRecord` 未引库、`AppColors` 引错 theme 库）。
    2. `50117661538` Flutter Quality Gate ❌ 7 个测试：presentation→data
       分层 ratchet、圆角字面量卫生线各 1，菜单旧断言 5（进阶工具已按
       需求收进「更多工具」）。
    3. `50122129770` Flutter Quality Gate ✅（format+analyze+全量测试+
       work_log check）；`50122129735` KTV history ✅；
       `50122129817` Transcription queue protective pause ✅。
      格式欠账按仓约走 temp 捕流字节级回灌（`arena/temp-68f` 自建格式
      流，resolve 后 dart format，与 CI 同风味），未动其他 254 档旧格式
      债；分层修复把重跑评审收进域契约 `IndependentRerunReview` +
      纯模型 `independent_rerun_models.dart`，presentation 只见 domain
      （#232 ratchet 只紧不松，未加基线）。
  - 代码审查推断: the lyric panel only reads a paired project and never
    writes; tapping seeks through the session service like every other
    surface (D-052 keeps playback local). The rerun candidate is stored
    before any review and adopted only through a revision-guarded write
    whose baseline is the recorded original — a concurrent edit refuses
    the swap instead of overwriting it. The agent journal records tool
    calls, never user text; applies already carry backup and provenance
    keys from the adjudication tools. The menu prune hides entries but
    destroys no flow: the 更多工具 submenu keeps the expert tools
    reachable. The rerun review reaches the data layer only through the
    domain contract `IndependentRerunReview`, so the #232 layering
    ratchet stays at zero violations and the candidate store keeps its
    fail-closed metadata handling behind that one seam.
- Notes: the menu's alignment fix is one fixed grid; screenshots were
  taken on a build predating the one-typeface baseline, so (1)'s leak
  fixes are the remainder, not the whole cure. 重跑识别 candidates are
  capped by `ProjectRerunCandidateStore.maxCandidates`; long-song
  completeness of a whole-file rerun stays unknown per the service's own
  contract. Windows real-device review of the new panels remains open.
- Commit: Sharpen the player UI and hand proofreading to the local agent
