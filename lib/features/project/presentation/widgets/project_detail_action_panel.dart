import 'package:flutter/material.dart';

import '../../../../core/layout/app_responsive.dart';
import '../../../../core/navigation/routes.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_button_spinner.dart';
import '../../../transcription/domain/models/spoken_language.dart';
import '../../domain/models/project_manifest.dart';
import 'project_audio_sources_section.dart';
import 'project_detail_cards.dart';
import 'project_sung_language_selector.dart';

/// 下一步: the button for what to do now, then recognition, the sung
/// language, the audio sources and the recognition settings (D-074).
class ProjectDetailActionPanel extends StatelessWidget {
  final ProjectManifest project;
  final bool isDesktop;
  final bool isTranscribing;
  final bool isImportingStem;
  final bool isImportingVocal;
  final bool audioSourcesExpanded;
  final ValueChanged<bool> onAudioSourcesExpandedChanged;
  final VoidCallback onImportAccompaniment;
  final VoidCallback onImportVocal;
  final AccompanimentGenerationView generation;
  final VoidCallback onTranscribe;
  final ValueChanged<String?>? onSungLanguageChanged;
  final VoidCallback onCancelTranscription;
  final VoidCallback onConfigureTranscription;
  final VoidCallback onOpenEditor;

  /// Runs 导出歌词 and records the exported stage (D-089); null hides the
  /// button.
  final VoidCallback? onExport;

  /// Links this project's lyrics directly to its backing song (#606); null
  /// hides the button.
  final VoidCallback? onApplyToSong;
  final bool isApplyingToSong;

  static const applyToSongKey = ValueKey('project_detail_apply_to_song');

  /// First-class online-lyrics match & preview when the project has no lyrics.
  final VoidCallback? onFetchOnlineLyrics;

  /// Imports a local lyric file (LRC/TXT/etc.) when the project has no lyrics.
  final VoidCallback? onImportLyricsFile;

  /// 重跑识别 engine buttons (round 68): run one engine, review a candidate.
  /// Null hides both.
  final VoidCallback? onRerunQwen;
  final VoidCallback? onRerunWhisper;

  /// Saved rerun candidates waiting for review; shown in the hint line.
  final int rerunCandidateCount;

  const ProjectDetailActionPanel({
    super.key,
    required this.project,
    required this.isDesktop,
    required this.isTranscribing,
    required this.isImportingStem,
    required this.isImportingVocal,
    required this.audioSourcesExpanded,
    required this.onAudioSourcesExpandedChanged,
    required this.onImportAccompaniment,
    required this.onImportVocal,
    required this.generation,
    required this.onTranscribe,
    required this.onSungLanguageChanged,
    required this.onCancelTranscription,
    required this.onConfigureTranscription,
    required this.onOpenEditor,
    this.onExport,
    this.onApplyToSong,
    this.isApplyingToSong = false,
    this.onFetchOnlineLyrics,
    this.onImportLyricsFile,
    this.onRerunQwen,
    this.onRerunWhisper,
    this.rerunCandidateCount = 0,
  });

  @override
  Widget build(BuildContext context) {
    final spec = AppResponsive.of(context);
    final buttonStyle = FilledButton.styleFrom(
      minimumSize: Size.fromHeight(spec.minimumInteractiveExtent),
    );
    final outlinedStyle = OutlinedButton.styleFrom(
      minimumSize: Size.fromHeight(spec.minimumInteractiveExtent),
    );

    return ProjectDetailSurfaceCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '下一步',
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 2),
          Text(
            _nextStepText(project),
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: AppColors.textTertiary),
          ),
          const SizedBox(height: AppSpacing.md),
          if (project.hasLyrics)
            FilledButton.icon(
              style: buttonStyle,
              onPressed: onOpenEditor,
              icon: const Icon(Icons.edit_note_rounded),
              label: const Text('校对歌词'),
            )
          else if (onFetchOnlineLyrics != null) ...[
            FilledButton.icon(
              key: const ValueKey('project_detail_fetch_online_lyrics'),
              style: buttonStyle,
              onPressed:
                  isTranscribing ||
                      isImportingStem ||
                      generation.running ||
                      project.audioAsset == null
                  ? null
                  : onFetchOnlineLyrics,
              icon: const Icon(Icons.travel_explore_rounded),
              label: const Text('联网一键配词'),
            ),
            if (onImportLyricsFile != null) ...[
              const SizedBox(height: AppSpacing.sm),
              OutlinedButton.icon(
                key: const ValueKey('project_detail_import_lyrics_file'),
                style: outlinedStyle,
                onPressed: isTranscribing || isImportingStem
                    ? null
                    : onImportLyricsFile,
                icon: const Icon(Icons.file_open_outlined),
                label: const Text('导入歌词文件（LRC/TXT）'),
              ),
            ],
            if (isDesktop) ...[
              const SizedBox(height: AppSpacing.sm),
              OutlinedButton.icon(
                key: const ValueKey('project_detail_local_asr_button'),
                style: outlinedStyle,
                onPressed:
                    isTranscribing ||
                        isImportingStem ||
                        generation.running ||
                        project.audioAsset == null
                    ? null
                    : onTranscribe,
                icon: isTranscribing
                    ? const AppButtonSpinner()
                    : const Icon(Icons.auto_awesome),
                label: Text(isTranscribing ? '正在生成歌词…' : '本地语音识别（按需）'),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                '网上搜不到、仅有纯文本，或 MV / Live / 翻唱版本对不上时再使用本地识别',
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: AppColors.textTertiary),
              ),
            ],
          ] else if (isDesktop)
            FilledButton.icon(
              style: buttonStyle,
              onPressed:
                  isTranscribing ||
                      isImportingStem ||
                      generation.running ||
                      project.audioAsset == null
                  ? null
                  : onTranscribe,
              icon: isTranscribing
                  ? const AppButtonSpinner()
                  : const Icon(Icons.auto_awesome),
              label: Text(isTranscribing ? '正在生成歌词…' : '生成歌词'),
            )
          else
            const _DesktopRequiredNotice(),
          if (project.hasLyrics && onApplyToSong != null) ...[
            const SizedBox(height: AppSpacing.sm),
            FilledButton.tonalIcon(
              key: applyToSongKey,
              style: buttonStyle,
              onPressed: isApplyingToSong || project.audioAsset == null
                  ? null
                  : onApplyToSong,
              icon: isApplyingToSong
                  ? const AppButtonSpinner()
                  : const Icon(Icons.check_circle_outline_rounded),
              label: Text(
                isApplyingToSong
                    ? '正在应用到歌曲…'
                    : project.audioAsset == null
                    ? '缺少工程音频'
                    : '应用到歌曲',
              ),
            ),
          ],
          if (project.hasLyrics && onExport != null) ...[
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton.icon(
              style: outlinedStyle,
              onPressed: onExport,
              icon: const Icon(Icons.ios_share_rounded),
              label: const Text('导出歌词'),
            ),
          ],
          if (project.hasLyrics) ...[
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton.icon(
              style: outlinedStyle,
              onPressed: project.canPlay
                  ? () => Navigator.pushNamed(
                      context,
                      Routes.playerPath(project.id),
                    )
                  : null,
              icon: const Icon(Icons.play_arrow_rounded),
              label: Text(project.canPlay ? '打开播放器' : '缺少工程音频'),
            ),
          ],
          if (isDesktop && project.hasLyrics && !isTranscribing) ...[
            const SizedBox(height: AppSpacing.sm),
            TextButton.icon(
              onPressed: isImportingStem || generation.running
                  ? null
                  : onTranscribe,
              icon: const Icon(Icons.replay_rounded),
              label: const Text('重新识别歌词'),
            ),
          ],
          // 重跑识别 (round 68): one engine at a time, candidate reviewed
          // before anything is replaced.
          if (isDesktop &&
              project.hasLyrics &&
              !isTranscribing &&
              onRerunQwen != null &&
              onRerunWhisper != null) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              '重跑识别（单引擎）',
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: AppColors.textSecondary,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              rerunCandidateCount > 0
                  ? '只运行一个引擎，先出候选版本对比，确认后才替换。'
                        '当前有 $rerunCandidateCount 个候选版本待处理。'
                  : '只运行一个引擎，先出候选版本对比，确认后才替换。',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: AppColors.textTertiary),
            ),
            const SizedBox(height: AppSpacing.xs),
            OutlinedButton.icon(
              style: outlinedStyle,
              onPressed: isImportingStem || generation.running
                  ? null
                  : onRerunQwen,
              icon: const Icon(Icons.bolt_outlined),
              label: const Text('Qwen 单独识别'),
            ),
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton.icon(
              style: outlinedStyle,
              onPressed: isImportingStem || generation.running
                  ? null
                  : onRerunWhisper,
              icon: const Icon(Icons.speed_outlined),
              label: const Text('Whisper 单独识别'),
            ),
          ],
          if (isTranscribing) ...[
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton.icon(
              style: outlinedStyle,
              onPressed: onCancelTranscription,
              icon: const Icon(Icons.stop_circle_outlined),
              label: const Text('取消识别'),
            ),
          ],
          if (isDesktop && project.audioAsset != null) ...[
            const SizedBox(height: AppSpacing.md),
            ProjectSungLanguageSelector(
              value: SpokenLanguageResolution.projectChoiceOf(project.metadata),
              recognizedAs: SpokenLanguageResolution.describeProject(
                project.metadata,
              ),
              onChanged: isTranscribing ? null : onSungLanguageChanged,
            ),
          ],
          if (isDesktop && project.audioAsset != null) ...[
            const Divider(height: AppSpacing.xl),
            ProjectAudioSourcesSection(
              audio: project.audioAsset!,
              expanded: audioSourcesExpanded,
              onExpandedChanged: onAudioSourcesExpandedChanged,
              busy: isTranscribing || isImportingStem,
              isImportingStem: isImportingStem,
              isImportingVocal: isImportingVocal,
              onImportAccompaniment: onImportAccompaniment,
              onImportVocal: onImportVocal,
              generation: generation,
            ),
          ],
          if (isDesktop) ...[
            const Divider(height: AppSpacing.xl),
            TextButton.icon(
              onPressed: isTranscribing ? null : onConfigureTranscription,
              icon: const Icon(Icons.tune_rounded),
              label: const Text('识别环境与高级设置'),
            ),
          ],
        ],
      ),
    );
  }

  String _nextStepText(ProjectManifest project) {
    if (!project.hasLyrics) {
      return onFetchOnlineLyrics != null
          ? '推荐先联网一键配词，命中带时间轴歌词即可秒开同步歌词与 KTV；找不到时再用本地识别。'
          : '先生成歌词草稿，再进入逐行校对。';
    }
    if (project.currentStage.index < ProcessingStage.lyricsEdited.index) {
      return '识别已经完成，建议先校对时间轴和文本。';
    }
    if (project.canPlay) return '歌词已经校对，可以进入播放器预览 KTV 效果。';
    return '歌词已准备好，工程需要音频才能进入播放器。';
  }
}

class _DesktopRequiredNotice extends StatelessWidget {
  const _DesktopRequiredNotice();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: AppColors.info.withAlpha(18),
        borderRadius: BorderRadius.circular(AppSpacing.radiusMedium),
      ),
      child: Text(
        '本地歌词自动识别需要在桌面端完成。',
        style: Theme.of(
          context,
        ).textTheme.bodySmall?.copyWith(color: AppColors.textSecondary),
      ),
    );
  }
}
