import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../../../core/layout/app_capabilities.dart';
import '../../../../core/layout/app_responsive.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../lyrics/domain/formats/lyric_format_codec.dart';
import '../../../lyrics/domain/services/movie_subtitle_translation_service.dart';
import '../../../project/domain/models/lyric_document.dart';
import '../../../project/domain/models/movie_subtitle_models.dart';
import '../../../project/domain/models/project_manifest.dart';
import '../../domain/models/spoken_language.dart';
import '../../domain/models/transcription_models.dart';
import '../../domain/services/movie_subtitle_post_processor.dart';
import '../../domain/services/video_subtitle_media_gateways.dart';
import '../movie_subtitle_workshop_dependencies.dart';

/// Desktop-only Movie Subtitle Workshop (#626):
/// 1. Import a video file (.mkv/.mp4/.mov/.avi/.ts), probe audio tracks, and
///    stream-extract a 16kHz mono PCM WAV without copying the movie file.
/// 2. Run offline Whisper chunked recognition tuned for film dialogue.
/// 3. Translate via in-app MCP (zero-copy local Agent automation) or manual
///    numbered AI batches (Gemini/ChatGPT fallback).
/// 4. Export `.srt` / `.vtt` (bilingual, Chinese-only, or original-only).
class MovieSubtitleWorkshopScreen extends StatefulWidget {
  const MovieSubtitleWorkshopScreen({super.key, required this.dependencies});

  final MovieSubtitleWorkshopDependencies dependencies;

  @override
  State<MovieSubtitleWorkshopScreen> createState() =>
      _MovieSubtitleWorkshopScreenState();
}

class _MovieSubtitleWorkshopScreenState
    extends State<MovieSubtitleWorkshopScreen> {
  final TextEditingController _filmTitleController = TextEditingController();
  final TextEditingController _directorController = TextEditingController();
  final TextEditingController _yearController = TextEditingController();
  final TextEditingController _customLangController = TextEditingController();
  final TextEditingController _manualPasteController = TextEditingController();

  List<ProjectManifest> _subtitleProjects = const <ProjectManifest>[];
  ProjectManifest? _activeProject;

  String? _selectedVideoPath;
  VideoProbeResult? _probeResult;
  VideoAudioTrack? _selectedTrack;
  String _selectedLanguage = 'auto';

  bool _isProbing = false;
  bool _isProcessing = false;
  double _progress = 0.0;
  String _statusMessage = '';
  String? _errorMessage;

  int _translationTabIndex = 0; // 0 = MCP, 1 = Manual Pack
  int _selectedBatchIndex = 0;
  SubtitleBackfillReport? _lastBackfillReport;

  MovieSubtitleExportMode _exportMode =
      MovieSubtitleExportMode.bilingualTranslatedTop;
  LyricFileFormat _exportFormat = LyricFileFormat.srt;

  VideoAudioExtractionCancelToken? _extractCancelToken;
  StreamSubscription<TranscriptionProgress>? _asrProgressSub;
  StreamSubscription<String>? _mcpUpdateSub;

  @override
  void initState() {
    super.initState();
    _loadExistingProjects();
    _mcpUpdateSub = widget.dependencies.agentMcpService.projectUpdatedStream
        .listen(_onMcpProjectUpdated);
  }

  @override
  void dispose() {
    _asrProgressSub?.cancel();
    _mcpUpdateSub?.cancel();
    final activeId = _activeProject?.id;
    if (activeId != null) {
      widget.dependencies.agentMcpService.clearActiveProject(activeId);
    }
    _filmTitleController.dispose();
    _directorController.dispose();
    _yearController.dispose();
    _customLangController.dispose();
    _manualPasteController.dispose();
    super.dispose();
  }

  Future<void> _loadExistingProjects() async {
    try {
      final all = await widget.dependencies.projectRepository.getAllProjects();
      final movieProjects = all
          .where(
            (p) =>
                MovieSubtitleProjectMetadata.isMovieSubtitleProject(p.metadata),
          )
          .toList();
      if (!mounted) return;
      setState(() {
        _subtitleProjects = movieProjects;
      });
    } on Object {
      // Keep workshop usable even if existing project listing fails.
    }
  }

  Future<void> _onMcpProjectUpdated(String projectId) async {
    if (_activeProject?.id != projectId) return;
    final reloaded = await widget.dependencies.projectRepository.getProjectById(
      projectId,
    );
    if (!mounted || reloaded == null) return;
    setState(() {
      _activeProject = reloaded;
      _syncFormFromProject(reloaded);
    });
  }

  void _selectProject(ProjectManifest project) {
    setState(() {
      _activeProject = project;
      _selectedBatchIndex = 0;
      _lastBackfillReport = null;
      _errorMessage = null;
      _syncFormFromProject(project);
    });
    widget.dependencies.agentMcpService.setActiveProjectFromManifest(project);
  }

  void _syncFormFromProject(ProjectManifest project) {
    final meta = MovieSubtitleProjectMetadata.fromProjectMetadata(
      project.metadata,
    );
    _selectedVideoPath = meta.sourceVideoPath;
    _filmTitleController.text = meta.glossary.filmTitle ?? project.name;
    _directorController.text = meta.glossary.director ?? '';
    _yearController.text = meta.glossary.year ?? '';
    final lang =
        meta.sourceLanguage ?? project.lyricDocument?.language ?? 'auto';
    if (SpokenLanguagePolicy.cinemaSelectableLanguages.contains(lang)) {
      _selectedLanguage = lang;
      _customLangController.clear();
    } else {
      _selectedLanguage = 'custom';
      _customLangController.text = lang;
    }
  }

  String get _effectiveSourceLanguage {
    if (_selectedLanguage == 'custom') {
      final custom = SpokenLanguagePolicy.normalizeIsoLanguage(
        _customLangController.text,
      );
      return custom ?? 'auto';
    }
    return _selectedLanguage;
  }

  Future<void> _pickVideoFile() async {
    final picked = await FilePicker.platform.pickFiles(
      dialogTitle: '选择冷门电影或长视频文件',
      type: FileType.custom,
      allowedExtensions: kSupportedMovieVideoExtensions,
    );
    final videoPath = picked?.files.single.path;
    if (videoPath == null || videoPath.trim().isEmpty) return;

    setState(() {
      _selectedVideoPath = videoPath;
      _probeResult = null;
      _selectedTrack = null;
      _isProbing = true;
      _errorMessage = null;
      _filmTitleController.text = _stemFromPath(videoPath);
    });

    try {
      final baseConfig = await _loadEffectiveBaseConfig();
      final result = await widget.dependencies.videoProbeService.probe(
        videoPath,
        ffmpegExecutable: baseConfig.ffmpegExecutable,
      );
      if (!mounted) return;
      final preferred = result.preferredTrack;
      setState(() {
        _probeResult = result;
        _selectedTrack = preferred;
        _isProbing = false;
        final trackLang = preferred?.language;
        if (trackLang != null &&
            SpokenLanguagePolicy.cinemaSelectableLanguages.contains(
              trackLang,
            )) {
          _selectedLanguage = trackLang;
          _customLangController.clear();
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isProbing = false;
        _errorMessage = '探测音轨失败：$error';
      });
    }
  }

  Future<TranscriptionConfig> _loadEffectiveBaseConfig() async {
    final saved = await widget.dependencies.transcriptionSettingsStore.load();
    final base =
        saved ??
        const TranscriptionConfig(
          mode: TranscriptionMode.whisperOnly,
          profilePreference: TranscriptionProfilePreference.automatic,
          qwenExecutable: 'qwen3-asr',
          whisperExecutable: 'whisper-cli',
          modelPath: '',
        );
    final resolved = await widget.dependencies.transcriptionProfileResolver
        .resolve(base);
    return resolved.config;
  }

  Future<void> _extractAndRecognize() async {
    final videoPath = _selectedVideoPath?.trim() ?? '';
    if (videoPath.isEmpty) {
      _showSnack('请先选择一个视频文件');
      return;
    }

    setState(() {
      _isProcessing = true;
      _progress = 0.02;
      _statusMessage = '正在准备电影字幕工程...';
      _errorMessage = null;
    });

    final cancelToken = VideoAudioExtractionCancelToken();
    _extractCancelToken = cancelToken;

    try {
      final baseConfig = await _loadEffectiveBaseConfig();
      final movieConfig = MovieSubtitlePostProcessor.buildMovieDialogueConfig(
        baseConfig,
        language: _effectiveSourceLanguage,
      );
      if (movieConfig.modelPath.trim().isEmpty) {
        throw StateError('尚未配置本地 Whisper 模型，请先前往「设置 › 语音识别」下载或指定模型路径。');
      }

      final title = _filmTitleController.text.trim().isEmpty
          ? _stemFromPath(videoPath)
          : _filmTitleController.text.trim();

      var project = await widget.dependencies.projectRepository.createProject(
        name: title,
        artist: _directorController.text.trim().isEmpty
            ? null
            : _directorController.text.trim(),
      );

      final workDir = await _resolveWorkingDir(project);
      final wavPath =
          '$workDir${Platform.pathSeparator}extracted_dialogue_16k.wav';

      setState(() {
        _statusMessage = '正在流式提取 16kHz 单声道对白音轨...';
        _progress = 0.05;
      });

      final extractedWavPath = await widget.dependencies.videoAudioExtractor
          .extractToPath(
            videoPath: videoPath,
            outputWavPath: wavPath,
            ffmpegExecutable: movieConfig.ffmpegExecutable,
            track: _selectedTrack,
            totalDuration: _probeResult?.duration,
            cancelToken: cancelToken,
            onProgress: (p) {
              if (!mounted) return;
              setState(() {
                _progress = 0.05 + p.progress * 0.25;
                _statusMessage = p.message;
              });
            },
          );

      if (cancelToken.isCancelled) {
        throw StateError('已取消电影音轨提取');
      }

      setState(() {
        _statusMessage = '正在运行离线 Whisper 电影对白分段识别...';
        _progress = 0.30;
      });

      _asrProgressSub?.cancel();
      _asrProgressSub = widget.dependencies.transcriptionService.progressStream
          .listen((event) {
            if (!mounted) return;
            setState(() {
              _progress = 0.30 + event.displayFraction * 0.65;
              _statusMessage = event.message.isEmpty
                  ? '正在识别电影对白...'
                  : event.message;
            });
          });

      final asrResult = await widget.dependencies.transcriptionService
          .transcribe(
            TranscriptionRequest(
              inputAudioPath: extractedWavPath,
              normalizedInputAudioPath: extractedWavPath,
              outputDirectory: workDir,
              config: movieConfig,
            ),
          );

      final normalizedLines = MovieSubtitlePostProcessor.normalize(
        asrResult.lyrics.lines,
      );
      final doc = MovieSubtitleTranslationService.ensureLineIds(
        LyricDocument(
          lines: normalizedLines,
          language: _effectiveSourceLanguage,
        ),
      );

      final meta = MovieSubtitleProjectMetadata(
        sourceVideoPath: videoPath,
        audioTrackIndex: _selectedTrack?.streamIndex,
        audioTrackLabel: _selectedTrack?.displayLabel,
        sourceLanguage: _effectiveSourceLanguage,
        targetLanguage: 'zh',
        glossary: SubtitleGlossary(
          filmTitle: title,
          director: _directorController.text.trim().isEmpty
              ? null
              : _directorController.text.trim(),
          year: _yearController.text.trim().isEmpty
              ? null
              : _yearController.text.trim(),
        ),
      );

      project = await widget.dependencies.projectRepository.updateProject(
        project.copyWith(
          updatedAt: DateTime.now(),
          currentStage: ProcessingStage.transcriptionComplete,
          lyricDocument: doc,
          metadata: meta.mergeIntoProjectMetadata(project.metadata),
        ),
      );

      widget.dependencies.agentMcpService.setActiveProjectFromManifest(project);
      await _loadExistingProjects();

      if (!mounted) return;
      setState(() {
        _activeProject = project;
        _isProcessing = false;
        _progress = 1.0;
        _statusMessage = '识别完成，共生成 ${doc.lines.length} 行对白字幕。';
        _selectedBatchIndex = 0;
        _lastBackfillReport = null;
      });
      _showSnack('已识别 ${doc.lines.length} 行电影对白，现在可交给 MCP Agent 或手动翻译');
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isProcessing = false;
        _errorMessage = '处理失败：$error';
      });
    } finally {
      await _asrProgressSub?.cancel();
      _asrProgressSub = null;
      _extractCancelToken = null;
    }
  }

  Future<void> _cancelProcessing() async {
    _extractCancelToken?.cancel();
    if (widget.dependencies.transcriptionService.isRunning) {
      await widget.dependencies.transcriptionService.cancel();
    }
    if (!mounted) return;
    setState(() {
      _statusMessage = '正在取消...';
    });
  }

  Future<String> _resolveWorkingDir(ProjectManifest project) async {
    final existing = project.projectDirectory?.trim();
    if (existing != null && existing.isNotEmpty) {
      await Directory(existing).create(recursive: true);
      return existing;
    }
    final temp = await getTemporaryDirectory();
    final dir = Directory(
      '${temp.path}${Platform.pathSeparator}elysium_movie_sub_${project.id}',
    );
    await dir.create(recursive: true);
    return dir.path;
  }

  Future<void> _startMcpServer() async {
    try {
      await widget.dependencies.agentMcpService.start();
      final active = _activeProject;
      if (active != null) {
        widget.dependencies.agentMcpService.setActiveProjectFromManifest(
          active,
        );
      }
      if (!mounted) return;
      setState(() {});
      _showSnack('本机 MCP 服务已启动，等待 Agent 连接');
    } catch (error) {
      _showSnack('启动 MCP 服务失败：$error');
    }
  }

  Future<void> _copyAgentPrompt() async {
    final project = _activeProject;
    if (project == null) return;
    final meta = MovieSubtitleProjectMetadata.fromProjectMetadata(
      project.metadata,
    );
    final filmName = meta.glossary.filmTitle ?? project.name;
    final prompt =
        '请连接 Elysium Player 的 MCP 服务（lyricforge-ktv），'
        '使用 translate_movie_subtitles 工作流将电影《$filmName》（projectId: ${project.id}）'
        '的全部未译字幕分批翻译为自然流畅的简体中文。\n'
        '步骤：\n'
        '1. 调用 get_subtitle_translation_status(projectId="${project.id}") 查看总行数与术语表；\n'
        '2. 如有需要，调用 set_subtitle_glossary 写入固定人物译名和时代风格；\n'
        '3. 循环调用 get_subtitle_batch(projectId="${project.id}", offset=..., limit=80, contextBefore=10) '
        '并调用 apply_subtitle_translations 逐批写回（带最新 expectedRevision）；\n'
        '4. 全部翻译完成后，调用 export_subtitle_file(projectId="${project.id}", format="srt", mode="bilingual_translated_top") 导出双语字幕。';
    await Clipboard.setData(ClipboardData(text: prompt));
    _showSnack('已复制 MCP Agent 全自动翻译指令，直接粘贴给 OpenCode / Claude Code 即可');
  }

  Future<void> _backfillManualBatch(SubtitleTranslationBatch batch) async {
    final project = _activeProject;
    final doc = project?.lyricDocument;
    if (project == null || doc == null) return;
    final pasted = _manualPasteController.text.trim();
    if (pasted.isEmpty) {
      _showSnack('请先粘贴 AI 返回的带编号译文');
      return;
    }

    final report = MovieSubtitleTranslationService.parseAndBackfillTranslations(
      doc,
      pasted,
      expectedStartIndex: batch.startIndex,
      expectedEndIndex: batch.endIndex,
    );
    if (report.matchedCount == 0) {
      _showSnack('未识别到 `[0001] 译文` 格式的行，请检查粘贴内容');
      return;
    }

    final saved = await widget.dependencies.projectRepository.updateProject(
      project.copyWith(
        updatedAt: DateTime.now(),
        lyricDocument: report.updatedDocument,
      ),
    );
    widget.dependencies.agentMcpService.setActiveProjectFromManifest(saved);
    if (!mounted) return;
    setState(() {
      _activeProject = saved;
      _lastBackfillReport = report;
      _manualPasteController.clear();
    });
    _showSnack(
      '已回填 ${report.matchedCount} 行译文'
      '${report.missingIndices.isEmpty ? '' : '（缺失 ${report.missingIndices.length} 行）'}',
    );
  }

  Future<void> _exportSubtitle({required bool saveAs}) async {
    final project = _activeProject;
    final doc = project?.lyricDocument;
    if (project == null || doc == null || doc.lines.isEmpty) {
      _showSnack('当前没有可导出的字幕');
      return;
    }
    final meta = MovieSubtitleProjectMetadata.fromProjectMetadata(
      project.metadata,
    );
    final suggested = MovieSubtitleTranslationService.suggestOutputPath(
      sourceVideoPath: meta.sourceVideoPath,
      projectDirectory: project.projectDirectory,
      fallbackBaseName: project.name,
      format: _exportFormat,
      mode: _exportMode,
      targetLanguage: meta.targetLanguage,
    );

    String? outputPath;
    if (saveAs || suggested == null) {
      outputPath = await FilePicker.platform.saveFile(
        dialogTitle: '导出电影字幕',
        fileName: suggested == null
            ? '${project.name}.${_exportFormat.name}'
            : _basenameFromPath(suggested),
        type: FileType.custom,
        allowedExtensions: <String>[_exportFormat.name],
      );
    } else {
      outputPath = suggested;
    }
    if (outputPath == null || outputPath.trim().isEmpty) return;

    try {
      final content = MovieSubtitleTranslationService.serializeSubtitle(
        doc,
        format: _exportFormat,
        mode: _exportMode,
      );
      final target = File(outputPath);
      await target.parent.create(recursive: true);
      final temp = File('$outputPath.tmp');
      await temp.writeAsString(content, flush: true);
      if (await target.exists()) {
        await target.delete();
      }
      await temp.rename(outputPath);

      final updated = await widget.dependencies.projectRepository.updateProject(
        project.copyWith(
          updatedAt: DateTime.now(),
          currentStage: ProcessingStage.exported,
          metadata: meta
              .copyWith(lastExportPath: outputPath)
              .mergeIntoProjectMetadata(project.metadata),
        ),
      );
      if (!mounted) return;
      setState(() {
        _activeProject = updated;
      });
      _showSnack('已导出字幕：$outputPath');
    } catch (error) {
      _showSnack('导出失败：$error');
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final layout = AppResponsive.of(context);
    final theme = Theme.of(context);

    if (!AppCapabilities.lyricWorkbench) {
      return Scaffold(
        backgroundColor: AppColors.bgBase,
        appBar: AppBar(title: const Text('电影字幕工坊')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: Text(
              '电影字幕提取、离线语音识别与 MCP 自动翻译仅支持桌面端（macOS / Windows / Linux）。',
              style: theme.textTheme.bodyLarge?.copyWith(
                color: AppColors.textSecondary,
              ),
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }

    final doc = _activeProject?.lyricDocument;
    final status = doc == null
        ? null
        : MovieSubtitleTranslationService.computeStatus(doc);

    return Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppBar(
        backgroundColor: AppColors.bgBase,
        title: const Text('电影字幕工坊'),
        actions: [
          if (_subtitleProjects.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: AppSpacing.md),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value:
                      _subtitleProjects.any((p) => p.id == _activeProject?.id)
                      ? _activeProject!.id
                      : null,
                  hint: Text(
                    '切换已有电影工程',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  dropdownColor: AppColors.bgElevated,
                  items: [
                    for (final p in _subtitleProjects)
                      DropdownMenuItem(value: p.id, child: Text(p.name)),
                  ],
                  onChanged: (id) {
                    if (id == null) return;
                    final match = _subtitleProjects.where((p) => p.id == id);
                    if (match.isNotEmpty) _selectProject(match.first);
                  },
                ),
              ),
            ),
        ],
      ),
      body: SingleChildScrollView(
        padding: EdgeInsets.symmetric(
          horizontal: layout.pageGutter,
          vertical: AppSpacing.md,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: layout.contentMaxWidth),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildImportAndRecognizeCard(theme),
                const SizedBox(height: AppSpacing.lg),
                if (doc != null && status != null) ...[
                  _buildTranslationCard(theme, doc, status),
                  const SizedBox(height: AppSpacing.lg),
                  _buildPreviewAndExportCard(theme, doc),
                  const SizedBox(height: AppSpacing.xxl),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildImportAndRecognizeCard(ThemeData theme) {
    final trackItems = _probeResult?.audioTracks ?? const <VideoAudioTrack>[];
    return _WorkshopCard(
      title: '1. 导入电影视频与离线语音识别',
      subtitle: '桌面端流式提取 16kHz 单声道对白，跳过音乐人声分离，直接调用 Whisper 分段识别。',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: _isProcessing ? null : _pickVideoFile,
                icon: const Icon(Icons.movie_creation_outlined, size: 18),
                label: const Text('选择视频文件'),
              ),
              if (_selectedVideoPath != null)
                Text(
                  _basenameFromPath(_selectedVideoPath!),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: AppColors.textPrimary,
                  ),
                ),
              if (_isProbing)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
          if (trackItems.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            DropdownButtonFormField<int>(
              initialValue: _selectedTrack?.streamIndex,
              decoration: const InputDecoration(
                labelText: '选择音轨',
                border: OutlineInputBorder(),
              ),
              items: [
                for (final t in trackItems)
                  DropdownMenuItem(
                    value: t.streamIndex,
                    child: Text(t.displayLabel),
                  ),
              ],
              onChanged: _isProcessing
                  ? null
                  : (index) {
                      if (index == null) return;
                      setState(() {
                        _selectedTrack = trackItems.firstWhere(
                          (t) => t.streamIndex == index,
                        );
                      });
                    },
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.md,
            runSpacing: AppSpacing.md,
            children: [
              SizedBox(
                width: 240,
                child: TextField(
                  controller: _filmTitleController,
                  enabled: !_isProcessing,
                  decoration: const InputDecoration(
                    labelText: '影片名称',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              SizedBox(
                width: 180,
                child: TextField(
                  controller: _directorController,
                  enabled: !_isProcessing,
                  decoration: const InputDecoration(
                    labelText: '导演（可选）',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              SizedBox(
                width: 120,
                child: TextField(
                  controller: _yearController,
                  enabled: !_isProcessing,
                  decoration: const InputDecoration(
                    labelText: '年代（可选）',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              SizedBox(
                width: 200,
                child: DropdownButtonFormField<String>(
                  initialValue: _selectedLanguage,
                  decoration: const InputDecoration(
                    labelText: '原声语种',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    for (final code
                        in SpokenLanguagePolicy.cinemaSelectableLanguages)
                      DropdownMenuItem(
                        value: code,
                        child: Text(SpokenLanguagePolicy.label(code)),
                      ),
                    const DropdownMenuItem(
                      value: 'custom',
                      child: Text('自定义 ISO 代码...'),
                    ),
                  ],
                  onChanged: _isProcessing
                      ? null
                      : (value) {
                          if (value == null) return;
                          setState(() => _selectedLanguage = value);
                        },
                ),
              ),
              if (_selectedLanguage == 'custom')
                SizedBox(
                  width: 160,
                  child: TextField(
                    controller: _customLangController,
                    enabled: !_isProcessing,
                    decoration: const InputDecoration(
                      labelText: 'ISO 代码（如 sk/el）',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              FilledButton.icon(
                onPressed: _isProcessing || _selectedVideoPath == null
                    ? null
                    : _extractAndRecognize,
                icon: const Icon(Icons.subtitles_outlined, size: 18),
                label: const Text('提取音轨并识别对白'),
              ),
              if (_isProcessing) ...[
                const SizedBox(width: AppSpacing.sm),
                OutlinedButton.icon(
                  onPressed: _cancelProcessing,
                  icon: const Icon(Icons.stop_rounded, size: 18),
                  label: const Text('取消'),
                ),
              ],
            ],
          ),
          if (_isProcessing || _statusMessage.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            LinearProgressIndicator(value: _isProcessing ? _progress : 1.0),
            const SizedBox(height: AppSpacing.xs),
            Text(
              _statusMessage,
              style: theme.textTheme.bodySmall?.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
          ],
          if (_errorMessage != null) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              _errorMessage!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: AppColors.errorText,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTranslationCard(
    ThemeData theme,
    LyricDocument doc,
    SubtitleTranslationStatus status,
  ) {
    final mcp = widget.dependencies.agentMcpService;
    final meta = MovieSubtitleProjectMetadata.fromProjectMetadata(
      _activeProject!.metadata,
    );
    final batches = MovieSubtitleTranslationService.exportTranslationBatches(
      doc,
      glossary: meta.glossary,
      sourceLanguage: meta.sourceLanguage ?? 'auto',
      targetLanguage: meta.targetLanguage,
    );
    final safeBatchIndex = batches.isEmpty
        ? 0
        : _selectedBatchIndex.clamp(0, batches.length - 1);

    return _WorkshopCard(
      title: '2. 翻译电影对白（已译 ${status.translatedLines} / ${status.totalLines} 行）',
      subtitle: '推荐使用本机 MCP 自动驱动 Agent 分批翻译；也可导出编号文本包手动交给网页版 Gemini / ChatGPT。',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LinearProgressIndicator(value: status.progress),
          const SizedBox(height: AppSpacing.md),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(
                value: 0,
                icon: Icon(Icons.hub_outlined, size: 18),
                label: Text('MCP 全自动翻译'),
              ),
              ButtonSegment(
                value: 1,
                icon: Icon(Icons.content_paste_go_rounded, size: 18),
                label: Text('手动 AI 翻译包'),
              ),
            ],
            selected: <int>{_translationTabIndex},
            onSelectionChanged: (set) {
              setState(() => _translationTabIndex = set.first);
            },
          ),
          const SizedBox(height: AppSpacing.md),
          if (_translationTabIndex == 0) ...[
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Chip(
                  avatar: Icon(
                    mcp.isRunning
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 16,
                    color: mcp.isRunning
                        ? AppColors.success
                        : AppColors.textSecondary,
                  ),
                  label: Text(
                    mcp.isRunning
                        ? 'MCP 已运行 (${mcp.endpoint?.endpoint})'
                        : 'MCP 服务未启动',
                  ),
                ),
                if (!mcp.isRunning)
                  FilledButton.icon(
                    onPressed: _startMcpServer,
                    icon: const Icon(Icons.play_arrow_rounded, size: 18),
                    label: const Text('启动本机 MCP 服务'),
                  ),
                OutlinedButton.icon(
                  onPressed: _copyAgentPrompt,
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  label: const Text('复制 Agent 自动翻译指令'),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '当前工程已绑定为 MCP 活跃工程（ID: ${_activeProject!.id}）。'
              '本地 Agent 调用 apply_subtitle_translations 写入译文后，页面进度与预览会自动实时刷新。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
          ] else if (batches.isNotEmpty) ...[
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                DropdownButton<int>(
                  value: safeBatchIndex,
                  dropdownColor: AppColors.bgElevated,
                  items: [
                    for (final b in batches)
                      DropdownMenuItem(
                        value: b.batchIndex,
                        child: Text(
                          '第 ${b.batchIndex + 1}/${b.totalBatches} 批（第 ${b.startIndex}–${b.endIndex} 行）',
                        ),
                      ),
                  ],
                  onChanged: (idx) {
                    if (idx != null) setState(() => _selectedBatchIndex = idx);
                  },
                ),
                OutlinedButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(
                      ClipboardData(
                        text: batches[safeBatchIndex].fullClipboardPayload,
                      ),
                    );
                    _showSnack('已复制第 ${safeBatchIndex + 1} 批提示词与编号对白');
                  },
                  icon: const Icon(Icons.copy_all_rounded, size: 18),
                  label: const Text('复制本批提示词 + 原文'),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              controller: _manualPasteController,
              maxLines: 6,
              decoration: const InputDecoration(
                labelText: '粘贴 AI 返回的译文（每行保留 [0001] 编号）',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            FilledButton.icon(
              onPressed: () => _backfillManualBatch(batches[safeBatchIndex]),
              icon: const Icon(Icons.playlist_add_check_rounded, size: 18),
              label: const Text('校验并回填本批译文'),
            ),
            if (_lastBackfillReport != null) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(
                '上次校验：匹配 ${_lastBackfillReport!.matchedCount} 行'
                '，缺行 ${_lastBackfillReport!.missingIndices.length}'
                '，越界 ${_lastBackfillReport!.extraIndices.length}'
                '，超长提醒 ${_lastBackfillReport!.longLineWarnings.length}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildPreviewAndExportCard(ThemeData theme, LyricDocument doc) {
    final previewCount = doc.lines.length > 200 ? 200 : doc.lines.length;
    return _WorkshopCard(
      title: '3. 字幕预览与导出（共 ${doc.lines.length} 行）',
      subtitle: '时间轴在翻译过程中始终锁定，导出文件默认与原视频同名同目录，播放器可直接自动加载。',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              for (final mode in MovieSubtitleExportMode.values)
                ChoiceChip(
                  label: Text(mode.displayLabel),
                  selected: _exportMode == mode,
                  onSelected: (_) => setState(() => _exportMode = mode),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ChoiceChip(
                label: const Text('.srt'),
                selected: _exportFormat == LyricFileFormat.srt,
                onSelected: (_) =>
                    setState(() => _exportFormat = LyricFileFormat.srt),
              ),
              ChoiceChip(
                label: const Text('.vtt'),
                selected: _exportFormat == LyricFileFormat.vtt,
                onSelected: (_) =>
                    setState(() => _exportFormat = LyricFileFormat.vtt),
              ),
              const SizedBox(width: AppSpacing.sm),
              FilledButton.icon(
                onPressed: () => _exportSubtitle(saveAs: false),
                icon: const Icon(Icons.download_done_rounded, size: 18),
                label: const Text('导出到视频同目录'),
              ),
              OutlinedButton.icon(
                onPressed: () => _exportSubtitle(saveAs: true),
                icon: const Icon(Icons.save_as_outlined, size: 18),
                label: const Text('另存为...'),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Container(
            height: 320,
            decoration: BoxDecoration(
              color: AppColors.bgSurface,
              borderRadius: BorderRadius.circular(AppSpacing.radiusMedium),
              border: Border.all(color: AppColors.borderSubtle),
            ),
            child: ListView.separated(
              padding: const EdgeInsets.all(AppSpacing.sm),
              itemCount: previewCount,
              separatorBuilder: (_, _) =>
                  Divider(height: 1, color: AppColors.borderSubtle),
              itemBuilder: (context, index) {
                final line = doc.lines[index];
                final trans = line.translation?.trim() ?? '';
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${line.id ?? '#${index + 1}'}  '
                        '${_formatDuration(line.startTime)} → ${_formatDuration(line.endTime)}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: AppColors.textTertiary,
                        ),
                      ),
                      if (trans.isNotEmpty)
                        Text(
                          trans,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: AppColors.textPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      Text(
                        line.text,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: trans.isNotEmpty
                              ? AppColors.textSecondary
                              : AppColors.textPrimary,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  static String _formatDuration(Duration d) {
    final hours = d.inHours.toString().padLeft(2, '0');
    final minutes = (d.inMinutes % 60).toString().padLeft(2, '0');
    final seconds = (d.inSeconds % 60).toString().padLeft(2, '0');
    final millis = (d.inMilliseconds % 1000).toString().padLeft(3, '0');
    return '$hours:$minutes:$seconds,$millis';
  }

  static String _basenameFromPath(String path) {
    final normalized = path.replaceAll(r'\', '/');
    final idx = normalized.lastIndexOf('/');
    return idx >= 0 ? normalized.substring(idx + 1) : normalized;
  }

  static String _stemFromPath(String path) {
    final base = _basenameFromPath(path);
    final dot = base.lastIndexOf('.');
    return dot > 0 ? base.substring(0, dot) : base;
  }
}

class _WorkshopCard extends StatelessWidget {
  const _WorkshopCard({
    required this.title,
    required this.subtitle,
    required this.child,
  });

  final String title;
  final String subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(AppSpacing.cardPadding),
      decoration: BoxDecoration(
        color: AppColors.bgElevated,
        borderRadius: BorderRadius.circular(AppSpacing.radiusLarge),
        border: Border.all(color: AppColors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: theme.textTheme.titleMedium?.copyWith(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            subtitle,
            style: theme.textTheme.bodySmall?.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          child,
        ],
      ),
    );
  }
}
