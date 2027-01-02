/// Built-in MCP tools and prompt for full-auto desktop movie subtitle
/// translation (#626).
///
/// Registered alongside [AgentAdjudicationTools] in [AgentMcpService] so any
/// connected local agent (OpenCode, Claude Code, Cursor, etc.) can:
/// 1. Check translation progress (`get_subtitle_translation_status`)
/// 2. Save film metadata & glossary (`set_subtitle_glossary`)
/// 3. Read dialogue batches with read-only preceding context (`get_subtitle_batch`)
/// 4. Write translations by `lineId` with optimistic `expectedRevision` locking,
///    undo snapshot, and live `projectUpdatedStream` refresh (`apply_subtitle_translations`)
/// 5. Export final Chinese or bilingual `.srt` / `.vtt` (`export_subtitle_file`)
library;

import '../../../../core/mcp/mcp_server.dart';
import '../../../project/domain/models/lyric_document.dart';
import '../../../project/domain/models/movie_subtitle_models.dart';
import '../../../project/domain/models/project_manifest.dart';
import '../../../project/domain/repositories/project_repository.dart';
import '../formats/lyric_format_codec.dart';
import '../services/movie_subtitle_translation_service.dart';
import 'agent_adjudication_tools.dart';

/// Callback that atomically persists exported subtitle text to [outputPath].
typedef SubtitleFileWriter =
    Future<void> Function(String outputPath, String content);

class SubtitleTranslationMcpTools {
  SubtitleTranslationMcpTools({
    required this.repository,
    required this.fileWriter,
    this.activeProjectProvider,
    this.onActivity,
    this.onProjectUpdated,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  static const String undoSnapshotMetadataKey = 'subtitleUndoSnapshot';

  final ProjectRepository repository;
  final SubtitleFileWriter fileWriter;
  final ActiveMcpProjectContext? Function()? activeProjectProvider;
  final void Function(AgentActivityRecord record)? onActivity;
  final void Function(String projectId)? onProjectUpdated;
  final DateTime Function() _clock;

  List<McpTool> tools() => <McpTool>[
    McpTool(
      name: 'get_subtitle_batch',
      description:
          'Read a batch of movie subtitle lines (default 120 lines) with '
          'lineId, start/end milliseconds, originalText, current translation, '
          'film glossary, and optional read-only contextBefore lines.',
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'projectId': <String, dynamic>{'type': 'string'},
          'offset': <String, dynamic>{
            'type': 'integer',
            'description': '0-based line offset (default 0).',
          },
          'limit': <String, dynamic>{
            'type': 'integer',
            'description': 'Batch size 1..300 (default 120).',
          },
          'contextBefore': <String, dynamic>{
            'type': 'integer',
            'description':
                'Number of preceding lines included read-only for continuity (0..20, default 5).',
          },
        },
        'required': <String>['projectId'],
      },
      handler: _getSubtitleBatch,
    ),
    McpTool(
      name: 'set_subtitle_glossary',
      description:
          'Store film title, director, year, character/term glossary, and '
          'style notes in project metadata so all translation batches stay '
          'consistent.',
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'projectId': <String, dynamic>{'type': 'string'},
          'filmTitle': <String, dynamic>{'type': 'string'},
          'director': <String, dynamic>{'type': 'string'},
          'year': <String, dynamic>{'type': 'string'},
          'sourceLanguage': <String, dynamic>{'type': 'string'},
          'targetLanguage': <String, dynamic>{'type': 'string'},
          'glossary': <String, dynamic>{
            'type': 'object',
            'additionalProperties': <String, dynamic>{'type': 'string'},
          },
          'styleNotes': <String, dynamic>{'type': 'string'},
          'expectedRevision': <String, dynamic>{'type': 'integer'},
        },
        'required': <String>['projectId'],
      },
      handler: _setSubtitleGlossary,
    ),
    McpTool(
      name: 'apply_subtitle_translations',
      description:
          'Apply a batch of line translations matched by lineId. Strictly '
          'preserves original dialogue text and timestamps, enforces '
          'expectedRevision optimistic concurrency, saves an undo snapshot, '
          'and refreshes the desktop UI live.',
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'projectId': <String, dynamic>{'type': 'string'},
          'targetLanguage': <String, dynamic>{
            'type': 'string',
            'description': 'Target language code (default "zh").',
          },
          'actor': <String, dynamic>{
            'type': 'string',
            'description': 'Agent identifier recorded in activity log.',
          },
          'expectedRevision': <String, dynamic>{'type': 'integer'},
          'translations': <String, dynamic>{
            'type': 'array',
            'items': <String, dynamic>{
              'type': 'object',
              'properties': <String, dynamic>{
                'lineId': <String, dynamic>{'type': 'string'},
                'translation': <String, dynamic>{'type': 'string'},
              },
              'required': <String>['lineId', 'translation'],
            },
          },
        },
        'required': <String>['projectId', 'expectedRevision', 'translations'],
      },
      handler: _applySubtitleTranslations,
    ),
    McpTool(
      name: 'get_subtitle_translation_status',
      description:
          'Return total line count, translated count, untranslated lineId '
          'ranges, current revision, glossary, and sourceVideoPath for '
          'resumable movie subtitle translation.',
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'projectId': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['projectId'],
      },
      handler: _getSubtitleTranslationStatus,
    ),
    McpTool(
      name: 'export_subtitle_file',
      description:
          'Export the movie subtitle project to .srt or .vtt in Chinese-only '
          'or bilingual layout. Defaults to saving alongside sourceVideoPath.',
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'projectId': <String, dynamic>{'type': 'string'},
          'format': <String, dynamic>{
            'type': 'string',
            'enum': <String>['srt', 'vtt'],
          },
          'mode': <String, dynamic>{
            'type': 'string',
            'enum': <String>[
              'bilingual_translated_top',
              'bilingual_original_top',
              'translated_only',
              'original_only',
            ],
          },
          'outputPath': <String, dynamic>{
            'type': 'string',
            'description':
                'Optional output file path. Defaults to sibling of sourceVideoPath.',
          },
        },
        'required': <String>['projectId'],
      },
      handler: _exportSubtitleFile,
    ),
  ];

  List<McpPrompt> prompts() => <McpPrompt>[
    McpPrompt(
      name: 'translate_movie_subtitles',
      description:
          'Full-auto desktop movie subtitle translation loop: inspect status, '
          'establish glossary, translate in batches with preceding context, '
          'apply with revision guard, verify zero untranslated lines, and '
          'export final .srt/.vtt.',
      arguments: const <McpPromptArgument>[
        McpPromptArgument(
          name: 'projectId',
          description:
              'Target movie subtitle project ID. If omitted, call get_active_project or list_projects first.',
        ),
        McpPromptArgument(
          name: 'targetLanguage',
          description: 'Target language code (default: zh).',
        ),
        McpPromptArgument(
          name: 'exportMode',
          description:
              'Export mode: bilingual_translated_top (default), bilingual_original_top, translated_only, or original_only.',
        ),
      ],
      handler: (arguments) async {
        final rawProjectId = arguments['projectId']?.toString().trim();
        final active = activeProjectProvider?.call();
        final resolvedId = (rawProjectId != null && rawProjectId.isNotEmpty)
            ? rawProjectId
            : active?.projectId;
        final targetLanguage =
            (arguments['targetLanguage']?.toString().trim().isNotEmpty ?? false)
            ? arguments['targetLanguage'].toString().trim()
            : 'zh';
        final exportMode =
            (arguments['exportMode']?.toString().trim().isNotEmpty ?? false)
            ? arguments['exportMode'].toString().trim()
            : 'bilingual_translated_top';

        final target = resolvedId != null
            ? '唯一目标电影字幕工程 ID：$resolvedId。'
            : '请先调用 get_active_project 或 list_projects 锁定电影字幕工程 ID。';

        return <String, dynamic>{
          'description': 'ElysiumPlayer 电影字幕全自动翻译工作流',
          'messages': <Map<String, dynamic>>[
            <String, dynamic>{
              'role': 'user',
              'content': <String, dynamic>{
                'type': 'text',
                'text':
                    '$target\n'
                    '目标语言：$targetLanguage；导出模式：$exportMode。\n'
                    '请按以下闭环全自动完成整部电影的字幕翻译并导出（无需中途询问，严格不修改原文与时间轴）：\n'
                    '1. 调用 get_subtitle_translation_status 获取总行数、当前 revision、未翻译区间与影片元数据。\n'
                    '2. 如尚无术语表，先读取首批对白并调用 set_subtitle_glossary 固定片名、导演、人物译名与口吻风格。\n'
                    '3. 循环调用 get_subtitle_batch(offset, limit: 120, contextBefore: 5) 获取待译批次，逐行译为自然流畅的电影字幕，并立即调用 apply_subtitle_translations(expectedRevision: 最新 revision) 持久化（每次提交后更新 revision）。\n'
                    '4. 再次调用 get_subtitle_translation_status 确认 untranslatedLines == 0。\n'
                    '5. 调用 export_subtitle_file(format: "srt", mode: "$exportMode") 导出最终字幕文件，并汇报翻译行数、术语表摘要与导出路径。',
              },
            },
          ],
        };
      },
    ),
  ];

  Future<Map<String, dynamic>> _getSubtitleBatch(
    Map<String, dynamic> args,
  ) async {
    final projectId = _requireString(args, 'projectId');
    final project = await _requireSubtitleProject(projectId);
    final doc = MovieSubtitleTranslationService.ensureLineIds(
      project.lyricDocument!,
    );
    final total = doc.lines.length;
    final offset = (_asInt(args['offset']) ?? 0).clamp(0, total);
    final limit = (_asInt(args['limit']) ?? 120).clamp(1, 300);
    final contextCount = (_asInt(args['contextBefore']) ?? 5).clamp(0, 20);
    final end = (offset + limit).clamp(0, total);

    final contextStart = (offset - contextCount).clamp(0, offset);
    final contextLines = <Map<String, dynamic>>[
      for (var i = contextStart; i < offset; i++)
        _serializeLine(doc.lines[i], i + 1),
    ];
    final batchLines = <Map<String, dynamic>>[
      for (var i = offset; i < end; i++) _serializeLine(doc.lines[i], i + 1),
    ];

    final subtitleMeta = MovieSubtitleProjectMetadata.fromProjectMetadata(
      project.metadata,
    );

    return <String, dynamic>{
      'projectId': project.id,
      'projectName': project.name,
      'revision': project.revision,
      'totalLines': total,
      'offset': offset,
      'limit': limit,
      'returnedCount': batchLines.length,
      'hasMore': end < total,
      'nextOffset': end < total ? end : null,
      'sourceLanguage': subtitleMeta.sourceLanguage ?? doc.language,
      'targetLanguage': subtitleMeta.targetLanguage,
      'glossary': subtitleMeta.glossary.toJson(),
      'contextBefore': contextLines,
      'lines': batchLines,
    };
  }

  Future<Map<String, dynamic>> _setSubtitleGlossary(
    Map<String, dynamic> args,
  ) async {
    final projectId = _requireString(args, 'projectId');
    final project = await _requireProject(projectId);
    final expectedRevision = _asInt(args['expectedRevision']);
    if (expectedRevision != null && expectedRevision != project.revision) {
      throw StateError(
        'revision-mismatch: expected $expectedRevision, '
        'current is ${project.revision}',
      );
    }

    final existingMeta = MovieSubtitleProjectMetadata.fromProjectMetadata(
      project.metadata,
    );
    final mergedTerms = <String, String>{...existingMeta.glossary.terms};
    final rawGlossary = args['glossary'];
    if (rawGlossary is Map) {
      for (final entry in rawGlossary.entries) {
        final k = entry.key.toString().trim();
        final v = entry.value?.toString().trim() ?? '';
        if (k.isNotEmpty && v.isNotEmpty) {
          mergedTerms[k] = v;
        }
      }
    }

    final nextGlossary = existingMeta.glossary.copyWith(
      filmTitle: _optionalString(args['filmTitle']),
      director: _optionalString(args['director']),
      year: _optionalString(args['year']),
      terms: Map<String, String>.unmodifiable(mergedTerms),
      styleNotes: _optionalString(args['styleNotes']),
    );
    final nextMeta = existingMeta.copyWith(
      sourceLanguage: _optionalString(args['sourceLanguage']),
      targetLanguage: _optionalString(args['targetLanguage']),
      glossary: nextGlossary,
    );

    final updated = project.copyWith(
      updatedAt: _clock(),
      metadata: nextMeta.mergeIntoProjectMetadata(project.metadata),
    );
    final saved = await repository.updateProject(updated);
    final verified = await _reverifyPersistedProject(saved);

    onActivity?.call(
      AgentActivityRecord(
        occurredAt: _clock(),
        tool: 'set_subtitle_glossary',
        projectId: projectId,
        summary: '更新电影字幕术语表（${mergedTerms.length} 条术语）',
      ),
    );
    onProjectUpdated?.call(projectId);

    return <String, dynamic>{
      'projectId': verified.id,
      'revision': verified.revision,
      'glossary': nextGlossary.toJson(),
    };
  }

  Future<Map<String, dynamic>> _applySubtitleTranslations(
    Map<String, dynamic> args,
  ) async {
    final projectId = _requireString(args, 'projectId');
    final expectedRevision = _asInt(args['expectedRevision']);
    if (expectedRevision == null) {
      throw ArgumentError('expectedRevision is required');
    }
    final rawTranslations = args['translations'];
    if (rawTranslations is! List || rawTranslations.isEmpty) {
      throw ArgumentError('translations must be a non-empty array');
    }

    final project = await _requireSubtitleProject(projectId);
    if (project.revision != expectedRevision) {
      throw StateError(
        'revision-mismatch: expected $expectedRevision, '
        'current is ${project.revision}',
      );
    }

    final doc = MovieSubtitleTranslationService.ensureLineIds(
      project.lyricDocument!,
    );
    final translationById = <String, String>{};
    for (final item in rawTranslations) {
      if (item is! Map) continue;
      final lineId = item['lineId']?.toString().trim() ?? '';
      final text = item['translation']?.toString().trim() ?? '';
      if (lineId.isNotEmpty && text.isNotEmpty) {
        translationById[lineId] = text;
      }
    }
    if (translationById.isEmpty) {
      throw ArgumentError('No valid {lineId, translation} entries provided');
    }

    // Save undo snapshot before mutating.
    final undoSnapshot = <String, dynamic>{
      'savedAt': _clock().toIso8601String(),
      'revision': project.revision,
      'translations': <String, String?>{
        for (final line in doc.lines)
          if (line.id != null) line.id!: line.translation,
      },
    };

    final appliedIds = <String>{};
    final updatedLines = <LyricLine>[];
    for (final line in doc.lines) {
      final id = line.id!;
      final nextTrans = translationById[id];
      if (nextTrans != null) {
        appliedIds.add(id);
        // Strictly update ONLY translation; text, startTime, endTime untouched.
        updatedLines.add(line.copyWith(translation: nextTrans));
      } else {
        updatedLines.add(line);
      }
    }

    final unknownIds = translationById.keys
        .where((id) => !appliedIds.contains(id))
        .toList();

    final targetLanguage =
        _optionalString(args['targetLanguage']) ??
        MovieSubtitleProjectMetadata.fromProjectMetadata(
          project.metadata,
        ).targetLanguage;
    final subtitleMeta = MovieSubtitleProjectMetadata.fromProjectMetadata(
      project.metadata,
    ).copyWith(targetLanguage: targetLanguage);

    final nextDoc = doc.copyWith(lines: updatedLines);
    final nextMetadata = <String, dynamic>{
      ...subtitleMeta.mergeIntoProjectMetadata(project.metadata),
      undoSnapshotMetadataKey: undoSnapshot,
    };

    final updatedProject = project.copyWith(
      updatedAt: _clock(),
      lyricDocument: nextDoc,
      metadata: nextMetadata,
    );
    final ProjectManifest saved;
    try {
      saved = await repository.updateProjectIfUnchanged(
        updatedProject,
        expectedRevision: expectedRevision,
      );
    } on ProjectUpdateConflictException catch (e) {
      throw StateError(
        'revision-mismatch: expected $expectedRevision, '
        'current is ${e.currentProject?.revision ?? 'unknown'}',
      );
    }
    final verified = await _reverifyPersistedProject(saved);
    final status = MovieSubtitleTranslationService.computeStatus(nextDoc);
    final actor = _optionalString(args['actor']) ?? 'mcp-agent';

    onActivity?.call(
      AgentActivityRecord(
        occurredAt: _clock(),
        tool: 'apply_subtitle_translations',
        projectId: projectId,
        summary:
            '$actor 写入 ${appliedIds.length} 行译文（总进度 ${status.translatedLines}/${status.totalLines}）',
      ),
    );
    onProjectUpdated?.call(projectId);

    return <String, dynamic>{
      'projectId': verified.id,
      'revision': verified.revision,
      'appliedCount': appliedIds.length,
      'unknownLineIds': unknownIds,
      'translatedLines': status.translatedLines,
      'totalLines': status.totalLines,
      'untranslatedLines': status.untranslatedLines,
    };
  }

  Future<Map<String, dynamic>> _getSubtitleTranslationStatus(
    Map<String, dynamic> args,
  ) async {
    final projectId = _requireString(args, 'projectId');
    final project = await _requireSubtitleProject(projectId);
    final doc = MovieSubtitleTranslationService.ensureLineIds(
      project.lyricDocument!,
    );
    final status = MovieSubtitleTranslationService.computeStatus(doc);
    final subtitleMeta = MovieSubtitleProjectMetadata.fromProjectMetadata(
      project.metadata,
    );

    return <String, dynamic>{
      'projectId': project.id,
      'projectName': project.name,
      'revision': project.revision,
      'totalLines': status.totalLines,
      'translatedLines': status.translatedLines,
      'untranslatedLines': status.untranslatedLines,
      'progressPercent': double.parse(
        (status.progress * 100).toStringAsFixed(1),
      ),
      'untranslatedRanges': [
        for (final r in status.untranslatedRanges) r.toJson(),
      ],
      'sourceLanguage': subtitleMeta.sourceLanguage ?? doc.language,
      'targetLanguage': subtitleMeta.targetLanguage,
      'sourceVideoPath': subtitleMeta.sourceVideoPath,
      'glossary': subtitleMeta.glossary.toJson(),
    };
  }

  Future<Map<String, dynamic>> _exportSubtitleFile(
    Map<String, dynamic> args,
  ) async {
    final projectId = _requireString(args, 'projectId');
    final project = await _requireSubtitleProject(projectId);
    final doc = project.lyricDocument!;
    final subtitleMeta = MovieSubtitleProjectMetadata.fromProjectMetadata(
      project.metadata,
    );

    final formatRaw = _optionalString(args['format'])?.toLowerCase() ?? 'srt';
    final format = formatRaw == 'vtt'
        ? LyricFileFormat.vtt
        : LyricFileFormat.srt;
    final mode = MovieSubtitleExportModeX.fromWireValue(
      _optionalString(args['mode']),
    );

    final outputPath =
        _optionalString(args['outputPath']) ??
        MovieSubtitleTranslationService.suggestOutputPath(
          sourceVideoPath: subtitleMeta.sourceVideoPath,
          projectDirectory: project.projectDirectory,
          fallbackBaseName: project.name,
          format: format,
          mode: mode,
          targetLanguage: subtitleMeta.targetLanguage,
        );
    if (outputPath == null || outputPath.isEmpty) {
      throw ArgumentError(
        'outputPath is required when project has no sourceVideoPath or projectDirectory',
      );
    }

    final content = MovieSubtitleTranslationService.serializeSubtitle(
      doc,
      format: format,
      mode: mode,
    );
    await fileWriter(outputPath, content);

    final nextMeta = subtitleMeta.copyWith(lastExportPath: outputPath);
    final updated = project.copyWith(
      updatedAt: _clock(),
      currentStage: ProcessingStage.exported,
      metadata: nextMeta.mergeIntoProjectMetadata(project.metadata),
    );
    final saved = await repository.updateProject(updated);
    final verified = await _reverifyPersistedProject(saved);

    onActivity?.call(
      AgentActivityRecord(
        occurredAt: _clock(),
        tool: 'export_subtitle_file',
        projectId: projectId,
        summary: '导出 ${mode.displayLabel} 字幕（.${format.name}）至 $outputPath',
      ),
    );
    onProjectUpdated?.call(projectId);

    return <String, dynamic>{
      'projectId': verified.id,
      'revision': verified.revision,
      'format': format.name,
      'mode': mode.wireValue,
      'outputPath': outputPath,
      'lineCount': doc.lines.length,
    };
  }

  Future<ProjectManifest> _requireProject(String projectId) async {
    final active = activeProjectProvider?.call();
    if (active != null && active.projectId != projectId) {
      throw StateError(
        'scope-violation: active project is locked to ${active.projectId}; '
        'refusing operation on $projectId',
      );
    }
    final project = await repository.getProjectById(projectId);
    if (project == null) {
      throw StateError('not-found: project $projectId does not exist');
    }
    return project;
  }

  Future<ProjectManifest> _requireSubtitleProject(String projectId) async {
    final project = await _requireProject(projectId);
    if (project.lyricDocument == null || project.lyricDocument!.lines.isEmpty) {
      throw StateError(
        'no-subtitles: project $projectId has no recognized subtitle lines',
      );
    }
    return project;
  }

  Future<ProjectManifest> _reverifyPersistedProject(
    ProjectManifest saved,
  ) async {
    final verified = await repository.getProjectById(saved.id);
    if (verified == null || verified.revision != saved.revision) {
      throw StateError(
        'persistence-verify-failed: expected revision ${saved.revision} '
        'for project ${saved.id}',
      );
    }
    return verified;
  }

  static Map<String, dynamic> _serializeLine(
    LyricLine line,
    int oneBasedIndex,
  ) {
    return <String, dynamic>{
      'lineId':
          line.id ??
          MovieSubtitleTranslationService.formatLineId(oneBasedIndex),
      'index': oneBasedIndex,
      'startMs': line.startTime.inMilliseconds,
      'endMs': line.endTime.inMilliseconds,
      'originalText': line.text,
      'translation': line.translation,
    };
  }

  static String _requireString(Map<String, dynamic> args, String key) {
    final value = args[key]?.toString().trim() ?? '';
    if (value.isEmpty) {
      throw ArgumentError('$key is required');
    }
    return value;
  }

  static String? _optionalString(Object? raw) {
    final value = raw?.toString().trim();
    return value == null || value.isEmpty ? null : value;
  }

  static int? _asInt(Object? raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return int.tryParse(raw?.toString() ?? '');
  }
}
