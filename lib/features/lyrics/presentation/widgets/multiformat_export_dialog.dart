import 'package:flutter/material.dart';

import '../../../../core/theme/app_typography.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../project/domain/models/lyric_document.dart';
import '../../domain/formats/karaoke_word_timing_polisher.dart';
import '../../domain/formats/lyric_format_codec.dart';

/// User-selected export configuration returned by [MultiformatExportDialog].
class MultiformatExportRequest {
  final LyricFileFormat format;
  final bool includeWordTimings;
  final bool polishWordTimings;
  final bool applyGlobalOffset;
  final String serializedPreview;

  const MultiformatExportRequest({
    required this.format,
    required this.includeWordTimings,
    required this.polishWordTimings,
    required this.applyGlobalOffset,
    required this.serializedPreview,
  });
}

/// Interactive multi-format lyric & karaoke export dialog with live preview
/// and karaoke word-timing readiness diagnostics.
class MultiformatExportDialog extends StatefulWidget {
  final LyricDocument document;
  final LyricFileFormat initialFormat;
  final LyricFormatRegistry registry;
  final KaraokeWordTimingPolisher polisher;

  const MultiformatExportDialog({
    super.key,
    required this.document,
    this.initialFormat = LyricFileFormat.enhancedLrc,
    this.registry = const LyricFormatRegistry(),
    this.polisher = const KaraokeWordTimingPolisher(),
  });

  static const Key previewBoxKey = Key('multiformat_export_preview_box');
  static const Key exportConfirmKey = Key('multiformat_export_confirm_btn');
  static const Key polishToggleKey = Key('multiformat_export_polish_toggle');

  @override
  State<MultiformatExportDialog> createState() =>
      _MultiformatExportDialogState();
}

class _MultiformatExportDialogState extends State<MultiformatExportDialog> {
  late LyricFileFormat _selectedFormat;
  bool _includeWordTimings = true;
  bool _polishWordTimings = false;
  bool _applyGlobalOffset = false;

  @override
  void initState() {
    super.initState();
    _selectedFormat = widget.initialFormat;
  }

  LyricDocument get _effectiveDocument => _polishWordTimings
      ? widget.polisher.polish(widget.document).document
      : widget.document;

  String _buildPreview(LyricDocument doc) {
    final full = widget.registry
        .codecFor(_selectedFormat)
        .serialize(
          doc,
          options: LyricSerializeOptions(
            includeWordTimings:
                _includeWordTimings && _selectedFormat.supportsWordTiming,
            applyGlobalOffset: _applyGlobalOffset,
          ),
        );
    final lines = full.split('\n');
    if (lines.length <= 24) return full;
    return '${lines.take(24).join('\n')}\n... (${lines.length - 24} more lines)';
  }

  @override
  Widget build(BuildContext context) {
    final effectiveDoc = _effectiveDocument;
    final validation = widget.polisher.validate(effectiveDoc);
    final preview = _buildPreview(effectiveDoc);
    final colorScheme = Theme.of(context).colorScheme;

    return AlertDialog(
      title: const Text('导出多格式歌词 / 卡拉OK字幕'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final fmt in LyricFileFormat.values)
                    ChoiceChip(
                      key: Key('format_chip_${fmt.name}'),
                      label: Text(
                        '${fmt.displayName} (${fmt.defaultExtension})',
                      ),
                      selected: _selectedFormat == fmt,
                      onSelected: (_) {
                        setState(() {
                          _selectedFormat = fmt;
                        });
                      },
                    ),
                ],
              ),
              const SizedBox(height: 12),
              _ValidationSummaryRow(report: validation),
              const SizedBox(height: 8),
              if (_selectedFormat.supportsWordTiming)
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('包含逐字卡拉OK时间轴'),
                  value: _includeWordTimings,
                  onChanged: (v) => setState(() => _includeWordTimings = v),
                ),
              if (_selectedFormat.supportsWordTiming && _includeWordTimings)
                SwitchListTile(
                  key: MultiformatExportDialog.polishToggleKey,
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('自动补全与平滑逐字时间轴'),
                  subtitle: const Text('为缺失逐字时间轴的行按音节权重补全，并消除重叠'),
                  value: _polishWordTimings,
                  onChanged: (v) => setState(() => _polishWordTimings = v),
                ),
              if (widget.document.globalOffset != null &&
                  widget.document.globalOffset != Duration.zero)
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('将全局偏移烘焙进时间戳'),
                  value: _applyGlobalOffset,
                  onChanged: (v) => setState(() => _applyGlobalOffset = v),
                ),
              const SizedBox(height: 8),
              Text('实时预览', style: Theme.of(context).textTheme.labelMedium),
              const SizedBox(height: 4),
              Container(
                key: MultiformatExportDialog.previewBoxKey,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusMedium),
                ),
                constraints: const BoxConstraints(maxHeight: 220),
                child: SingleChildScrollView(
                  child: SelectableText(
                    preview,
                    style: AppTypography.applyMonospace(
                      Theme.of(context).textTheme.bodySmall ??
                          const TextStyle(),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: MultiformatExportDialog.exportConfirmKey,
          onPressed: () {
            final fullText = widget.registry
                .codecFor(_selectedFormat)
                .serialize(
                  effectiveDoc,
                  options: LyricSerializeOptions(
                    includeWordTimings:
                        _includeWordTimings &&
                        _selectedFormat.supportsWordTiming,
                    applyGlobalOffset: _applyGlobalOffset,
                  ),
                );
            Navigator.of(context).pop(
              MultiformatExportRequest(
                format: _selectedFormat,
                includeWordTimings:
                    _includeWordTimings && _selectedFormat.supportsWordTiming,
                polishWordTimings: _polishWordTimings,
                applyGlobalOffset: _applyGlobalOffset,
                serializedPreview: fullText,
              ),
            );
          },
          child: Text('导出 ${_selectedFormat.defaultExtension}'),
        ),
      ],
    );
  }
}

class _ValidationSummaryRow extends StatelessWidget {
  final KaraokeValidationReport report;

  const _ValidationSummaryRow({required this.report});

  @override
  Widget build(BuildContext context) {
    final ready = report.isKaraokeReady;
    return Row(
      children: [
        Icon(ready ? Icons.check_circle_outline : Icons.info_outline, size: 16),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            ready
                ? '逐字时间轴就绪：${report.linesWithWordTiming}/${report.totalLines} 行 (${report.totalWords} 词)'
                : '逐字覆盖：${report.linesWithWordTiming}/${report.totalLines} 行'
                      '${report.overlappingWordPairs > 0 ? ' · ${report.overlappingWordPairs} 处重叠' : ''}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ],
    );
  }
}
