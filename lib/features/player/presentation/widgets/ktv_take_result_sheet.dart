import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../../../core/layout/app_responsive.dart';
import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_button_spinner.dart';
import '../../domain/models/audio_preview_state.dart';
import '../../domain/models/ktv_recording_session.dart';
import '../../domain/services/audio_preview_service.dart';
import '../../domain/services/ktv_recording_service.dart';
import '../../domain/services/mix_headroom_policy.dart';
import '../recording_time_format.dart';
import 'ktv_control_label.dart';
import 'mix_peak_stats_line.dart';
import 'playback_error_banner.dart';

enum KtvTakePreviewKind { voice, mix }

/// Answers "does this recording still exist on disk?".
///
/// Injected so widget tests can decide the answer: real file I/O never
/// completes inside the fake-async zone `testWidgets` runs in.
typedef PreviewFileProbe = Future<bool> Function(String path);

Future<bool> _fileExists(String path) async =>
    await FileSystemEntity.type(path, followLinks: false) ==
    FileSystemEntityType.file;

/// Result sheet shown right after a KTV take finishes recording.
///
/// Owns no audio hardware: playback goes through the app-scoped
/// [AudioPreviewService], which pauses the song and refuses to sound while the
/// song plays. Before that split this widget built its own `just_audio`
/// player, so a take could play over the still-running song with no single
/// pause control.
class KtvTakeResultSheet extends StatefulWidget {
  static const spanModeKey = ValueKey('ktv-result-span-mode');

  final KtvRecordingSession initialSession;
  final KtvRecordingService recordingService;
  final AudioPreviewService previewService;

  /// Full song duration when known, used to detect partial takes and offer
  /// filling unsung sections with the original vocal track.
  final Duration? songDuration;

  /// Optional fallback path to the song's original track when not yet recorded
  /// on [initialSession].
  final String? originalTrackPath;

  /// Overrides the on-disk check; production always uses [_fileExists].
  final PreviewFileProbe? previewFileExists;

  /// Optional callback to discard and delete this take from history.
  final Future<void> Function(KtvRecordingSession session)? onDiscardTake;

  const KtvTakeResultSheet({
    super.key,
    required this.initialSession,
    required this.recordingService,
    required this.previewService,
    this.songDuration,
    this.originalTrackPath,
    this.previewFileExists,
    this.onDiscardTake,
  });

  @override
  State<KtvTakeResultSheet> createState() => _KtvTakeResultSheetState();
}

class _KtvTakeResultSheetState extends State<KtvTakeResultSheet> {
  late KtvRecordingSession _session;
  late double _voiceVolume;
  late double _backingVolume;
  late KtvMixSpanMode _spanMode;
  bool _exporting = false;
  bool _discarding = false;
  StreamSubscription<AudioPreviewState>? _previewSubscription;
  KtvTakePreviewKind _previewKind = KtvTakePreviewKind.voice;
  Duration _previewPosition = Duration.zero;
  Duration _previewDuration = Duration.zero;
  bool _previewLoaded = false;
  bool _previewPlaying = false;
  String? _error;

  bool get _hasMix => _session.mixedOutputPath != null;

  String? get _resolvedOriginalTrackPath {
    final candidate = widget.originalTrackPath ?? _session.originalTrackPath;
    if (candidate == null || candidate.trim().isEmpty) return null;
    return candidate.trim();
  }

  bool get _isPartialTake {
    final total = widget.songDuration;
    if (total == null || total <= Duration.zero) return false;
    const tolerance = Duration(seconds: 2);
    final startedLate = _session.startPosition > tolerance;
    final endedEarly =
        (_session.startPosition + _session.duration) < total - tolerance;
    return startedLate || endedEarly;
  }

  bool get _showSpanModeSelector =>
      _resolvedOriginalTrackPath != null &&
      (_isPartialTake ||
          widget.songDuration == null ||
          _session.mixSpanMode == KtvMixSpanMode.fillUnsungWithOriginal);

  String? _previewPathFor(KtvTakePreviewKind kind) =>
      kind == KtvTakePreviewKind.mix
      ? _session.mixedOutputPath
      : _session.micStemPath;

  String _previewLabel(KtvTakePreviewKind kind) =>
      kind == KtvTakePreviewKind.mix ? '混音成品' : '原始人声';

  @override
  void initState() {
    super.initState();
    _session = widget.initialSession;
    _voiceVolume = 1.0;
    _backingVolume = _session.backingVolume;
    _spanMode = _session.mixSpanMode;
    _previewKind = _hasMix ? KtvTakePreviewKind.mix : KtvTakePreviewKind.voice;
    _previewDuration = _session.duration;
    // Takes exported before peak measurement existed get their verdict
    // the moment the sheet opens — the mix file is never touched.
    if (_session.mixedOutputPath != null && _session.mixPeakStats == null) {
      unawaited(_remeasureExistingMix());
    }
    unawaited(_loadPreferredPolicy());
    _previewSubscription = widget.previewService.stateStream.listen((preview) {
      if (!mounted) return;
      setState(() {
        _previewPosition = preview.position;
        final duration = preview.duration;
        if (duration != null) _previewDuration = duration;
        _previewPlaying = preview.isPlaying;
      });
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_loadPreview(_previewKind));
    });
  }

  Future<void> _loadPreview(
    KtvTakePreviewKind kind, {
    bool autoPlay = false,
  }) async {
    final previewPath = _previewPathFor(kind);
    final exists = widget.previewFileExists ?? _fileExists;
    if (previewPath == null || !await exists(previewPath)) {
      if (mounted) {
        setState(() {
          _previewLoaded = false;
          _previewPlaying = false;
          _error = '${_previewLabel(kind)}文件不存在或不可用';
        });
      }
      return;
    }
    try {
      final duration = await widget.previewService.loadFile(previewPath);
      if (!mounted) return;
      setState(() {
        _previewKind = kind;
        _previewLoaded = true;
        _previewPlaying = false;
        _previewPosition = Duration.zero;
        _previewDuration = duration ?? _session.duration;
        _error = null;
      });
      if (autoPlay) unawaited(widget.previewService.play());
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _previewLoaded = false;
        _previewPlaying = false;
        _error = '加载${_previewLabel(kind)}失败：$error';
      });
    }
  }

  Future<void> _togglePreview() async {
    if (_exporting) return;
    if (!_previewLoaded) {
      await _loadPreview(_previewKind, autoPlay: true);
      return;
    }
    try {
      if (_previewPlaying) {
        await widget.previewService.pause();
        return;
      }
      if (_previewDuration > Duration.zero &&
          _previewPosition >= _previewDuration) {
        await widget.previewService.seek(Duration.zero);
      }
      unawaited(widget.previewService.play());
    } catch (error) {
      if (mounted) setState(() => _error = '试听失败：$error');
    }
  }

  Future<void> _seekPreview(double milliseconds) async {
    if (!_previewLoaded || _exporting) return;
    try {
      await widget.previewService.seek(
        Duration(milliseconds: milliseconds.round()),
      );
    } catch (error) {
      if (mounted) setState(() => _error = '调整试听进度失败：$error');
    }
  }

  @override
  void dispose() {
    unawaited(_previewSubscription?.cancel() ?? Future.value());
    // The audition service outlives this sheet, so dismissing the sheet has to
    // stop the take explicitly; there is no player disposal to fall back on.
    unawaited(widget.previewService.stop());
    super.dispose();
  }

  /// 导出保护：默认稳妥（限幅 −1 dB）；旧链留给想听原始叠加的人 A/B。
  MixHeadroomPolicy _policy = MixHeadroomPolicy.defaultPolicy;

  Future<void> _loadPreferredPolicy() async {
    try {
      final policy = await widget.recordingService.preferredExportPolicy();
      if (!mounted) return;
      setState(() => _policy = policy);
    } on Object {
      // 读不到偏好就用安全默认值。
    }
  }

  Future<void> _remeasureExistingMix() async {
    try {
      final updated = await widget.recordingService.remeasureMix(_session);
      if (!mounted) return;
      setState(() => _session = updated);
    } on Object {
      // 补测失败只是没有判语，绝不打断这条录音的任何操作。
    }
  }

  Future<void> _exportMix() async {
    if (_exporting || !_session.alignmentReliable) return;
    if (_previewLoaded) {
      if (_previewKind == KtvTakePreviewKind.mix) {
        await _loadPreview(KtvTakePreviewKind.voice);
      } else {
        await widget.previewService.pause();
      }
    }
    if (!mounted) return;
    setState(() {
      _exporting = true;
      _error = null;
    });
    try {
      final resolvedOriginal = _resolvedOriginalTrackPath;
      final exportSession = _session.copyWith(
        mixSpanMode: resolvedOriginal == null
            ? KtvMixSpanMode.recordedOnly
            : _spanMode,
        originalTrackPath: resolvedOriginal,
      );
      final exported = await widget.recordingService.exportMix(
        exportSession,
        voiceVolume: _voiceVolume,
        backingVolume: _backingVolume,
        policy: _policy,
      );
      if (!mounted) return;
      setState(() {
        _session = exported;
        _exporting = false;
      });
      await _loadPreview(KtvTakePreviewKind.mix);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _exporting = false;
        _error = error.toString();
      });
    }
  }

  Future<void> _discardTake() async {
    final onDiscard = widget.onDiscardTake;
    if (onDiscard == null || _discarding || _exporting) return;
    setState(() {
      _discarding = true;
      _error = null;
    });
    try {
      await widget.previewService.stop();
      await onDiscard(_session);
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _discarding = false;
        _error = '舍弃录音失败：$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final spec = AppResponsive.of(context);
    final maxPreviewMs = _previewDuration.inMilliseconds > 0
        ? _previewDuration.inMilliseconds
        : 1;
    final previewMs = _previewPosition.inMilliseconds
        .clamp(0, maxPreviewMs)
        .toDouble();
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        spec.pageGutter,
        AppSpacing.sm,
        spec.pageGutter,
        AppSpacing.xxl,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    _session.alignmentReliable
                        ? Icons.check_circle_rounded
                        : Icons.warning_amber_rounded,
                    color: _session.alignmentReliable
                        ? AppColors.accent
                        : AppColors.warning,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      _session.displayName?.trim().isNotEmpty == true
                          ? _session.displayName!
                          : 'KTV 录音已保存',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                '人声 stem（${formatRecordingTime(_session.duration)}）',
                style: Theme.of(context).textTheme.labelLarge,
              ),
              if (_isPartialTake) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  '已录制 ${formatRecordingTime(_session.duration)} / 歌曲总长 ${formatRecordingTime(widget.songDuration!)}，可直接保留已唱片段，或导出时用原唱填充未唱部分。',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.xs),
              SelectableText(
                _session.micStemPath,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: AppColors.textSecondary),
              ),
              if (!_session.alignmentReliable) ...[
                const SizedBox(height: AppSpacing.md),
                Text(
                  _session.alignmentIssue ??
                      '播放时间轴在录音中发生变化，已保留人声 stem，但自动混音已禁用。',
                  style: Theme.of(
                    context,
                  ).textTheme.bodyMedium?.copyWith(color: AppColors.warning),
                ),
              ],
              if (_hasMix) ...[
                const SizedBox(height: AppSpacing.md),
                Text('混音成品', style: Theme.of(context).textTheme.labelLarge),
                const SizedBox(height: AppSpacing.xs),
                SelectableText(
                  _session.mixedOutputPath!,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.lg),
              Text(
                '试听版本',
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.xs,
                children: [
                  ChoiceChip(
                    label: const Text('原始人声'),
                    selected: _previewKind == KtvTakePreviewKind.voice,
                    onSelected: _exporting
                        ? null
                        : (selected) {
                            if (selected) {
                              unawaited(_loadPreview(KtvTakePreviewKind.voice));
                            }
                          },
                  ),
                  if (_hasMix)
                    ChoiceChip(
                      label: const Text('混音成品'),
                      selected: _previewKind == KtvTakePreviewKind.mix,
                      onSelected: _exporting
                          ? null
                          : (selected) {
                              if (selected) {
                                unawaited(_loadPreview(KtvTakePreviewKind.mix));
                              }
                            },
                    ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              Slider(
                value: previewMs,
                min: 0,
                max: maxPreviewMs.toDouble(),
                onChanged: !_previewLoaded || _exporting
                    ? null
                    : (value) => unawaited(_seekPreview(value)),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(formatRecordingTime(_previewPosition)),
                  Text(formatRecordingTime(_previewDuration)),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              OutlinedButton.icon(
                onPressed: _exporting ? null : _togglePreview,
                icon: Icon(
                  _previewPlaying
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                ),
                label: Text(
                  _previewPlaying
                      ? '暂停${_previewLabel(_previewKind)}'
                      : '播放${_previewLabel(_previewKind)}',
                ),
              ),
              if (!_hasMix) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  '导出混音后，可在这里直接切换试听原始人声和混音成品。',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: AppColors.textTertiary,
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.lg),
              KtvControlLabel(
                title: '导出人声音量',
                value: '${(_voiceVolume * 100).round()}%',
              ),
              Slider(
                value: _voiceVolume,
                min: 0,
                max: 2,
                divisions: 20,
                onChanged: _exporting
                    ? null
                    : (value) => setState(() => _voiceVolume = value),
              ),
              KtvControlLabel(
                title: '导出伴奏音量',
                value: '${(_backingVolume * 100).round()}%',
              ),
              Slider(
                value: _backingVolume,
                min: 0,
                max: 1,
                divisions: 20,
                onChanged: _exporting
                    ? null
                    : (value) => setState(() => _backingVolume = value),
              ),
              if (_showSpanModeSelector) ...[
                const SizedBox(height: AppSpacing.sm),
                KtvControlLabel(
                  title: '未唱部分处理',
                  value: _spanMode == KtvMixSpanMode.fillUnsungWithOriginal
                      ? '用原唱填充'
                      : '仅保留已唱',
                ),
                SegmentedButton<KtvMixSpanMode>(
                  key: KtvTakeResultSheet.spanModeKey,
                  segments: const [
                    ButtonSegment(
                      value: KtvMixSpanMode.recordedOnly,
                      label: Text('仅保留已唱片段'),
                    ),
                    ButtonSegment(
                      value: KtvMixSpanMode.fillUnsungWithOriginal,
                      label: Text('用原唱填充未唱部分'),
                    ),
                  ],
                  selected: {_spanMode},
                  onSelectionChanged: _exporting
                      ? null
                      : (selection) {
                          setState(() => _spanMode = selection.first);
                        },
                ),
              ],
              const SizedBox(height: AppSpacing.sm),
              KtvControlLabel(
                title: '导出保护',
                value: _policy.useLimiter ? '稳妥（限幅）' : '旧链（不限幅）',
              ),
              SegmentedButton<MixHeadroomPolicy>(
                segments: const [
                  ButtonSegment(
                    value: MixHeadroomPolicy.defaultPolicy,
                    label: Text('稳妥（限幅 −1 dB）'),
                  ),
                  ButtonSegment(
                    value: MixHeadroomPolicy.legacy,
                    label: Text('旧链（不限幅）'),
                  ),
                ],
                selected: {_policy},
                onSelectionChanged: _exporting
                    ? null
                    : (selection) {
                        final chosen = selection.first;
                        setState(() => _policy = chosen);
                        unawaited(
                          widget.recordingService.setPreferredExportPolicy(
                            chosen,
                          ),
                        );
                      },
              ),
              if (_error != null) ...[
                const SizedBox(height: AppSpacing.md),
                PlaybackErrorBanner(message: _error!),
              ],
              const SizedBox(height: AppSpacing.lg),
              FilledButton.icon(
                onPressed:
                    !_session.alignmentReliable || _exporting || _discarding
                    ? null
                    : _exportMix,
                icon: _exporting
                    ? const AppButtonSpinner()
                    : const Icon(Icons.graphic_eq_rounded),
                label: Text(
                  _session.mixedOutputPath == null ? '导出 WAV 混音' : '重新导出混音',
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Row(
                children: [
                  if (widget.onDiscardTake != null) ...[
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const ValueKey('ktv-result-discard-button'),
                        onPressed: _exporting || _discarding
                            ? null
                            : _discardTake,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.errorText,
                          side: BorderSide(
                            color: AppColors.errorText.withValues(alpha: 0.45),
                          ),
                        ),
                        icon: _discarding
                            ? const AppButtonSpinner()
                            : const Icon(
                                Icons.delete_outline_rounded,
                                size: 18,
                              ),
                        label: const Text('舍弃本次录音'),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                  ],
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const ValueKey('ktv-result-keep-button'),
                      onPressed: _exporting || _discarding
                          ? null
                          : () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.check_rounded, size: 18),
                      label: const Text('保留到演唱历史'),
                    ),
                  ),
                ],
              ),
              if (_session.mixPeakStats != null) ...[
                const SizedBox(height: AppSpacing.sm),
                MixPeakStatsLine(
                  stats: _session.mixPeakStats!,
                  policyLabel: _session.mixPolicy?.describe(),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
