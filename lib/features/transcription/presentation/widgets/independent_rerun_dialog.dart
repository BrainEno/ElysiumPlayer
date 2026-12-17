import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../lyrics/domain/proofreading/independent_snapshot_comparison.dart';
import '../../../project/domain/models/lyric_document.dart';
import '../../../project/domain/models/project_manifest.dart';
import '../../../project/domain/repositories/project_repository.dart';
import '../../data/services/independent_project_rerun_service.dart';
import '../../data/services/independent_project_rerun_workflow.dart';
import '../../data/services/project_rerun_candidate_store.dart';
import '../../domain/models/transcription_models.dart';

/// Engine copy for the pick step.
abstract final class IndependentRerunStrings {
  static String engineTitle(IndependentRerunEngine engine) => switch (engine) {
    IndependentRerunEngine.qwen => 'Qwen 单独识别',
    IndependentRerunEngine.whisper => 'Whisper 单独识别',
  };

  static String engineDetail(IndependentRerunEngine engine) => switch (engine) {
    IndependentRerunEngine.qwen => '长音频模型单独过一遍；复杂咬字与长歌更稳，耗时较长。',
    IndependentRerunEngine.whisper => 'Whisper 单独过一遍；速度快，适合英文歌与清晰人声复核。',
  };

  static String phaseName(IndependentRerunPhase phase) => switch (phase) {
    IndependentRerunPhase.idle => '准备中',
    IndependentRerunPhase.preparing => '准备运行环境',
    IndependentRerunPhase.recognizing => '识别中',
    IndependentRerunPhase.saving => '保存候选版本',
  };

  static const String pickTitle = '重跑识别';
  static const String pickBody =
      '只运行一个引擎重新识别整首歌。结果先存为候选版本，'
      '逐行对比确认后才会替换当前歌词；不确认就不改动任何内容。';
  static const String reviewTitle = '候选版本对比';
  static const String applyLabel = '采用候选歌词';
  static const String keepLabel = '保留当前歌词';
}

/// 重跑识别: pick one engine (Qwen 单独 / Whisper 单独), run it over the
/// project, then review the saved candidate line by line before anything
/// replaces the current lyrics (round 68, 图1⑥).
class IndependentRerunDialog extends StatefulWidget {
  const IndependentRerunDialog({
    super.key,
    required this.repository,
    required this.workflow,
    required this.project,
  });

  final ProjectRepository repository;
  final IndependentProjectRerunWorkflow workflow;
  final ProjectManifest project;

  /// Opens the dialog. Returns true when a candidate was adopted.
  static Future<bool> show(
    BuildContext context, {
    required ProjectRepository repository,
    required IndependentProjectRerunWorkflow workflow,
    required ProjectManifest project,
  }) async {
    final adopted = await showDialog<bool>(
      context: context,
      builder: (context) => IndependentRerunDialog(
        repository: repository,
        workflow: workflow,
        project: project,
      ),
    );
    return adopted ?? false;
  }

  @override
  State<IndependentRerunDialog> createState() => _IndependentRerunDialogState();
}

enum _RerunStep { pick, running, review }

class _IndependentRerunDialogState extends State<IndependentRerunDialog> {
  _RerunStep _step = _RerunStep.pick;
  IndependentRerunEngine? _engine;
  SavedRerunCandidate? _candidate;
  List<SavedRerunCandidate> _saved = const [];
  Timer? _phaseTimer;
  String? _error;
  bool _busy = false;

  ProjectManifest get _project => widget.project;

  @override
  void initState() {
    super.initState();
    _saved = _readSaved();
  }

  /// Saved candidates of the current project. The store fails closed on
  /// corrupt metadata; show none rather than blocking the dialog.
  List<SavedRerunCandidate> _readSaved() {
    try {
      return ProjectRerunCandidateStore(widget.repository).read(_project);
    } on Object {
      return const [];
    }
  }

  Future<void> _discard(SavedRerunCandidate candidate) async {
    setState(() => _busy = true);
    try {
      await ProjectRerunCandidateStore(widget.repository).discard(
        project: _project,
        candidateId: candidate.id,
      );
      if (!mounted) return;
      setState(() {
        _saved = _readSaved();
        if (_candidate?.id == candidate.id) {
          _candidate = null;
          _step = _RerunStep.pick;
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '删除候选失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _view(SavedRerunCandidate candidate) {
    setState(() {
      _candidate = candidate;
      _engine = candidate.pair.engine;
      _step = _RerunStep.review;
      _error = null;
    });
  }

  @override
  void dispose() {
    _phaseTimer?.cancel();
    super.dispose();
  }

  Future<void> _run(IndependentRerunEngine engine) async {
    setState(() {
      _engine = engine;
      _step = _RerunStep.running;
      _error = null;
      _busy = true;
    });
    _phaseTimer = Timer.periodic(const Duration(milliseconds: 300), (_) {
      if (mounted) setState(() {});
    });
    try {
      final saved = await widget.workflow.run(
        projectId: _project.id,
        engine: engine,
      );
      if (!mounted) return;
      setState(() {
        _candidate = saved;
        _saved = _readSaved();
        _step = _RerunStep.review;
      });
    } on TranscriptionException catch (error) {
      if (!mounted) return;
      if (error.kind == TranscriptionFailureKind.cancelled) {
        setState(() {
          _step = _RerunStep.pick;
          _error = '已取消重跑，未产生候选版本。';
        });
      } else {
        setState(() {
          _step = _RerunStep.pick;
          _error = error.toString();
        });
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _step = _RerunStep.pick;
        _error = '重跑失败：$error';
      });
    } finally {
      _phaseTimer?.cancel();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cancel() async {
    await widget.workflow.cancel();
    if (mounted) setState(() {});
  }

  /// Replaces the project's lyrics with the candidate, guarded by the
  /// revision the candidate was recorded against. The candidate record keeps
  /// the original document, so the swap is reversible (D-052: one apply
  /// point, provenance recorded).
  Future<void> _adopt() async {
    final candidate = _candidate;
    if (candidate == null) return;
    setState(() => _busy = true);
    try {
      final fresh = await widget.repository.getProjectById(_project.id);
      if (fresh == null || fresh.lyricDocument == null) {
        throw StateError('工程或歌词已不存在');
      }
      final originalJson = jsonEncode(fresh.lyricDocument!.toJson());
      final expectedJson = jsonEncode(candidate.pair.original.toJson());
      if (originalJson != expectedJson) {
        throw StateError('当前歌词已变化，为避免覆盖你的修改，候选未采用');
      }
      final provenance = <String, dynamic>{
        'engine': candidate.pair.engine.name,
        'candidateId': candidate.id,
        'savedAtUtc': candidate.savedAtUtc.toIso8601String(),
        'modelReference': candidate.pair.modelReference,
        'inputAudioSha256': candidate.pair.inputAudioSha256,
        'projectRevision': candidate.pair.projectRevision,
      };
      final metadata = Map<String, dynamic>.from(fresh.metadata)
        ..['independentRerunApply'] = provenance;
      final updated = fresh.copyWith(
        lyricDocument: candidate.pair.candidate,
        metadata: metadata,
      );
      await widget.repository.updateProjectIfUnchanged(
        updated,
        expectedRevision: fresh.revision,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(
        switch (_step) {
          _RerunStep.pick => IndependentRerunStrings.pickTitle,
          _RerunStep.running =>
            '${IndependentRerunStrings.engineTitle(_engine!)} · '
                '${IndependentRerunStrings.phaseName(widget.workflow.phase)}',
          _RerunStep.review => IndependentRerunStrings.reviewTitle,
        },
      ),
      content: SizedBox(
        width: 680,
        height: 480,
        child: switch (_step) {
          _RerunStep.pick => _buildPick(theme),
          _RerunStep.running => _buildRunning(theme),
          _RerunStep.review => _buildReview(theme),
        },
      ),
      actions: switch (_step) {
        _RerunStep.pick => [
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(false),
            child: const Text('关闭'),
          ),
        ],
        _RerunStep.running => [
          TextButton(
            onPressed: _busy ? _cancel : null,
            child: const Text('取消重跑'),
          ),
        ],
        _RerunStep.review => [
          TextButton(
            onPressed: _busy
                ? null
                : () => setState(() {
                    _step = _RerunStep.pick;
                    _error = null;
                  }),
            child: const Text('返回'),
          ),
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(false),
            child: const Text(IndependentRerunStrings.keepLabel),
          ),
          FilledButton(
            onPressed: _busy ? null : _adopt,
            child: const Text(IndependentRerunStrings.applyLabel),
          ),
        ],
      },
    );
  }

  Widget _buildPick(ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(IndependentRerunStrings.pickBody),
        const SizedBox(height: AppSpacing.md),
        Expanded(
          child: ListView(
            children: [
              for (final engine in IndependentRerunEngine.values) ...[
                _EngineOption(
                  engine: engine,
                  enabled: !_busy,
                  onRun: () => _run(engine),
                ),
                const SizedBox(height: AppSpacing.sm),
              ],
              if (_saved.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  '已有候选版本（${_saved.length}）',
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                for (final candidate in _saved)
                  _SavedCandidateRow(
                    candidate: candidate,
                    busy: _busy,
                    onView: () => _view(candidate),
                    onDiscard: () => _discard(candidate),
                  ),
              ],
            ],
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(_error!, style: TextStyle(color: AppColors.errorText)),
        ],
      ],
    );
  }

  Widget _buildRunning(ThemeData theme) {
    final phase = widget.workflow.phase;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const CircularProgressIndicator(),
        const SizedBox(height: AppSpacing.lg),
        Text(
          IndependentRerunStrings.phaseName(phase),
          style: theme.textTheme.titleMedium,
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          '识别整首歌需要一些时间；可以取消，取消后不保存候选版本。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: AppColors.textTertiary,
          ),
        ),
      ],
    );
  }

  Widget _buildReview(ThemeData theme) {
    final candidate = _candidate;
    if (candidate == null) return const SizedBox.shrink();
    final pair = candidate.pair;
    final comparison = const IndependentSnapshotComparison().compare(
      primary: pair.original,
      secondary: pair.candidate,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${IndependentRerunStrings.engineTitle(pair.engine)} · '
          '识别语言 ${pair.detectedLanguage} · '
          '模型 ${pair.modelReference}',
          style: theme.textTheme.labelMedium?.copyWith(
            color: AppColors.textSecondary,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          '下面是当前歌词与候选歌词的逐行对比。'
          '${IndependentRerunStrings.applyLabel}后才替换，'
          '${IndependentRerunStrings.keepLabel}则什么都不改。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: AppColors.textTertiary,
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(_error!, style: TextStyle(color: AppColors.errorText)),
        ],
        const SizedBox(height: AppSpacing.sm),
        Expanded(
          child: comparison.limitExceeded
              ? Center(
                  child: Text(
                    '歌词超出安全比较限制；请分别查看两份歌词后再决定。',
                    style: theme.textTheme.bodyMedium,
                  ),
                )
              : ListView.builder(
                  itemCount: comparison.rows.length,
                  itemBuilder: (context, index) =>
                      _ComparisonRow(row: comparison.rows[index]),
                ),
        ),
      ],
    );
  }
}

class _EngineOption extends StatelessWidget {
  const _EngineOption({
    required this.engine,
    required this.enabled,
    required this.onRun,
  });

  final IndependentRerunEngine engine;
  final bool enabled;
  final VoidCallback onRun;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton(
        onPressed: enabled ? onRun : null,
        style: OutlinedButton.styleFrom(
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.all(AppSpacing.md),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              IndependentRerunStrings.engineTitle(engine),
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              IndependentRerunStrings.engineDetail(engine),
              style: theme.textTheme.bodySmall?.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ComparisonRow extends StatelessWidget {
  const _ComparisonRow({required this.row});

  final SnapshotComparisonRow row;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (label, color) = switch (row.kind) {
      SnapshotComparisonKind.exactText => ('原文相同', AppColors.textTertiary),
      SnapshotComparisonKind.differentText => ('原文不同', AppColors.accent),
      SnapshotComparisonKind.primaryOnly => (
        '仅当前歌词有',
        AppColors.textSecondary,
      ),
      SnapshotComparisonKind.secondaryOnly => ('仅候选有', AppColors.warning),
      SnapshotComparisonKind.ambiguousOverlap => ('关系有歧义', AppColors.warning),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.sm),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppSpacing.radiusSmall),
          border: Border.all(color: AppColors.borderMuted),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(
                color: color,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (row.primary != null)
              Text(
                '当前 ${_fmt(row.primary!.startTime)}–${_fmt(row.primary!.endTime)}：'
                '${row.primary!.text}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall,
              ),
            if (row.secondary != null)
              Text(
                '候选 ${_fmt(row.secondary!.startTime)}–${_fmt(row.secondary!.endTime)}：'
                '${row.secondary!.text}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: AppColors.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One saved candidate on the pick step: review it again or discard it so
/// the bounded store never blocks later reruns.
class _SavedCandidateRow extends StatelessWidget {
  const _SavedCandidateRow({
    required this.candidate,
    required this.busy,
    required this.onView,
    required this.onDiscard,
  });

  final SavedRerunCandidate candidate;
  final bool busy;
  final VoidCallback onView;
  final VoidCallback onDiscard;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final when = candidate.savedAtUtc.toLocal();
    final stamp =
        '${when.month.toString().padLeft(2, '0')}-'
        '${when.day.toString().padLeft(2, '0')} '
        '${when.hour.toString().padLeft(2, '0')}:'
        '${when.minute.toString().padLeft(2, '0')}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: AppSpacing.xs,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppSpacing.radiusSmall),
          border: Border.all(color: AppColors.borderMuted),
        ),
        child: Row(
          children: [
            Icon(Icons.history_rounded, size: 16, color: AppColors.textTertiary),
            const SizedBox(width: AppSpacing.xs),
            Expanded(
              child: Text(
                '${IndependentRerunStrings.engineTitle(candidate.pair.engine)} · '
                '$stamp · ${candidate.pair.candidate.lines.length} 行',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall,
              ),
            ),
            TextButton(
              onPressed: busy ? null : onView,
              child: const Text('查看对比'),
            ),
            TextButton(
              onPressed: busy ? null : onDiscard,
              child: const Text('删除'),
            ),
          ],
        ),
      ),
    );
  }
}

String _fmt(Duration time) {
  final minutes = time.inMinutes;
  final seconds = time.inSeconds % 60;
  final tenths = (time.inMilliseconds % 1000) ~/ 100;
  return '$minutes:${seconds.toString().padLeft(2, '0')}.$tenths';
}
