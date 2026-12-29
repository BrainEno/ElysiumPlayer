/// The seven adjudication tools an agent drives over the in-app MCP server
/// (§5.1 of `docs/lyric_proofread_judgment_plan.md`): read projects and
/// drafts, evaluate lyric-site candidates, inspect row diffs, and submit a
/// reasoned proposal that commits through a revision guard with one backup
/// and one provenance record per apply.
///
/// The agent judges text and row structure only. Decisions carry no timing,
/// so the recording keeps the timeline (D-052); rows the user edited by
/// hand are reported back as `manual-edit` and never modified.
library;

import '../../../../core/mcp/mcp_server.dart';
import '../../../project/domain/models/lyric_document.dart';
import '../../../project/domain/models/project_manifest.dart';
import '../../../project/domain/repositories/project_repository.dart';
import '../online/online_lyric_candidate.dart';
import '../online/online_lyric_matcher.dart';
import '../online/online_lyric_query.dart';
import '../services/character_diff_service.dart';
import '../services/lyric_alignment_service.dart';
import '../services/lyric_draft_health_service.dart';
import '../services/lyric_manual_edit_marker_service.dart';
import '../services/lyric_review_priority_service.dart';
import '../services/lyric_timeline_repair_planner.dart';
import '../services/lyric_timeline_validator.dart';
import '../services/reference_alignment_restore_service.dart';
import '../services/reference_slot_replacement_resolver.dart';
import '../services/reference_timeline_completion_service.dart';
import 'apply_reference_alignment_use_case.dart';
import 'lyric_anchor_gap_analyzer.dart';
import 'one_click_proofread_use_case.dart';
import 'proofread_proposal.dart';

/// Snapshot of the project currently open in the lyric editor so the local
/// MCP agent always targets the active song instead of guessing from history.
class ActiveMcpProjectContext {
  const ActiveMcpProjectContext({
    required this.projectId,
    required this.name,
    this.artist,
    this.audioFileName,
    this.projectFolderName,
    this.revision = 0,
  });

  factory ActiveMcpProjectContext.fromManifest(ProjectManifest project) {
    return ActiveMcpProjectContext(
      projectId: project.id,
      name: project.name,
      artist: project.artist,
      audioFileName: extractBaseName(project.audioAsset?.originalPath),
      projectFolderName: extractBaseName(project.projectDirectory),
      revision: project.revision,
    );
  }

  final String projectId;
  final String name;
  final String? artist;
  final String? audioFileName;
  final String? projectFolderName;
  final int revision;

  /// Pure string basename helper (keeps domain free of `dart:io`).
  static String? extractBaseName(String? rawPath) {
    if (rawPath == null) return null;
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) return null;
    final normalized = trimmed.replaceAll(r'\', '/');
    final parts = normalized.split('/').where((part) => part.isNotEmpty);
    if (parts.isEmpty) return null;
    return parts.last;
  }
}

/// One line in the workbench's agent journal (round 68): what tool ran,
/// what it did in plain words, and to which project.
class AgentActivityRecord {
  const AgentActivityRecord({
    required this.occurredAt,
    required this.tool,
    required this.summary,
    this.projectId,
  });

  final DateTime occurredAt;
  final String tool;
  final String summary;
  final String? projectId;
}

/// Tool implementations; [tools] hands the registry to [McpServer].
class AgentAdjudicationTools {
  AgentAdjudicationTools({
    required this.repository,
    required this.search,
    required this.matcher,
    required this.proofreadApplier,
    this.activeProjectProvider,
    this.onActivity,
    this.onProjectUpdated,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final ProjectRepository repository;
  final OnlineLyricSearchService search;
  final OnlineLyricMatcher matcher;
  final ProofreadProposalApplier proofreadApplier;

  /// Returns the project currently open in the lyric editor, if any.
  final ActiveMcpProjectContext? Function()? activeProjectProvider;

  /// Records what the agent did so the workbench can show it to the user
  /// (round 68): every write-side tool call becomes one journal line.
  final void Function(AgentActivityRecord record)? onActivity;

  /// Called with the project ID whenever a write-side tool persists changes.
  final void Function(String projectId)? onProjectUpdated;

  final DateTime Function() _clock;

  final Map<String, _SearchCache> _searches = {};
  final Map<String, _PendingProposal> _proposals = {};
  int _proposalCounter = 0;

  List<McpTool> tools() => <McpTool>[
    McpTool(
      name: 'get_active_project',
      description:
          'Return the project currently open in the lyric editor (with live '
          'revision, song metadata, and audio filename), or null if no editor '
          'is open. Always prefer this over guessing from list_projects.',
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{},
      },
      handler: _getActiveProject,
    ),
    McpTool(
      name: 'list_projects',
      description:
          'List every local project with stage, status, revision, isActive, '
          'and whether a lyric draft exists (active project sorted first).',
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{},
      },
      handler: _listProjects,
    ),
    McpTool(
      name: 'get_draft',
      description:
          'Return one project\'s draft rows: id, text, local start/end '
          'times in milliseconds, confidence, and whether the row is '
          'manually edited (such rows are never modified).',
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'projectId': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['projectId'],
      },
      handler: _getDraft,
    ),
    McpTool(
      name: 'search_online_lyrics',
      description:
          'Search the lyric sites the app knows (LRCLIB, netease, kugou) '
          'for one song and return the candidates. Pass projectId to use '
          'the project\'s title/artist, or title/artist directly.',
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'projectId': <String, dynamic>{'type': 'string'},
          'title': <String, dynamic>{'type': 'string'},
          'artist': <String, dynamic>{'type': 'string'},
          'durationMs': <String, dynamic>{'type': 'integer'},
          'includeLyrics': <String, dynamic>{
            'type': 'boolean',
            'description':
                'Defaults to true. Set false for compact metadata discovery.',
          },
        },
      },
      handler: _searchOnlineLyrics,
    ),
    McpTool(
      name: 'evaluate_candidate',
      description:
          'Match one searched candidate against the draft and return the '
          'line-level alignment: which reference rows land on which draft '
          'rows, their similarity, and what the candidate implies for '
          'insert/delete decisions. Pure evaluation; changes nothing.',
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'projectId': <String, dynamic>{'type': 'string'},
          'candidateKey': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['projectId', 'candidateKey'],
      },
      handler: _evaluateCandidate,
    ),
    McpTool(
      name: 'get_row_diff',
      description:
          'Character-level diff between one draft row and the aligned '
          'reference row, with both sides\' local times and similarity.',
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'projectId': <String, dynamic>{'type': 'string'},
          'candidateKey': <String, dynamic>{'type': 'string'},
          'referenceIndex': <String, dynamic>{'type': 'integer'},
        },
        'required': <String>['projectId', 'candidateKey', 'referenceIndex'],
      },
      handler: _getRowDiff,
    ),
    McpTool(
      name: 'evaluate_reference_lyrics',
      description:
          'Import external or web-searched reference lyrics (plain text or LRC) '
          'for a project, align against the draft, and return coverage plus '
          'in-place slot replacement plans (replace, splitReplace, mergeReplace) '
          'that avoid timeline conflicts. Caches a candidateKey for auto_proofread_project.',
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'projectId': <String, dynamic>{'type': 'string'},
          'referenceText': <String, dynamic>{'type': 'string'},
          'title': <String, dynamic>{'type': 'string'},
          'artist': <String, dynamic>{'type': 'string'},
          'source': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['projectId', 'referenceText'],
      },
      handler: _evaluateReferenceLyrics,
    ),
    McpTool(
      name: 'auto_proofread_project',
      description:
          'Run the full automated proofreading pipeline (cleanup, Chinese script '
          'unification, loop cleanup, in-place reference replacement including '
          'split/merge, and conservative timeline repair) and optionally commit '
          'with revision guard, undo backup, and provenance.',
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'projectId': <String, dynamic>{'type': 'string'},
          'actor': <String, dynamic>{'type': 'string'},
          'expectedRevision': <String, dynamic>{'type': 'integer'},
          'referenceText': <String, dynamic>{'type': 'string'},
          'candidateKey': <String, dynamic>{'type': 'string'},
          'searchOnline': <String, dynamic>{'type': 'boolean'},
          'apply': <String, dynamic>{'type': 'boolean'},
          'allowLowCoverageReplace': <String, dynamic>{'type': 'boolean'},
        },
        'required': <String>['projectId', 'actor', 'expectedRevision'],
      },
      handler: _autoProofreadProject,
    ),
    McpTool(
      name: 'propose_corrections',
      description:
          'Submit a batch of row decisions (replace/split_replace/merge_replace/'
          'keep/insert/delete) with reasons. Returns a proposalId and a validation '
          'report; nothing is written until apply_proposal. Decisions must not '
          'carry timing fields (startTimeMs/endTimeMs): such rows are rejected.',
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'projectId': <String, dynamic>{'type': 'string'},
          'actor': <String, dynamic>{'type': 'string'},
          'evidence': <String, dynamic>{'type': 'string'},
          'decisions': <String, dynamic>{
            'type': 'array',
            'items': <String, dynamic>{
              'type': 'object',
              'required': <String>['kind'],
              'properties': <String, dynamic>{
                'kind': <String, dynamic>{
                  'type': 'string',
                  'enum': <String>[
                    'replace',
                    'split_replace',
                    'merge_replace',
                    'keep',
                    'insert',
                    'delete',
                  ],
                },
                'lineId': <String, dynamic>{
                  'type': 'string',
                  'description':
                      'Target line ID for replace, split_replace, keep, or delete.',
                },
                'lineIds': <String, dynamic>{
                  'type': 'array',
                  'description':
                      'Contiguous line IDs for merge_replace (2 or more).',
                  'items': <String, dynamic>{'type': 'string'},
                },
                'anchorLineId': <String, dynamic>{
                  'type': 'string',
                  'description':
                      'For insert: line ID to insert before (omit to append at end).',
                },
                'text': <String, dynamic>{
                  'type': 'string',
                  'description':
                      'New text for replace, merge_replace, or insert.',
                },
                'texts': <String, dynamic>{
                  'type': 'array',
                  'description':
                      'Replacement lines for split_replace (2 or more).',
                  'items': <String, dynamic>{'type': 'string'},
                },
                'reason': <String, dynamic>{'type': 'string'},
              },
            },
          },
        },
        'required': <String>['projectId', 'actor', 'decisions'],
      },
      handler: _proposeCorrections,
    ),
    McpTool(
      name: 'apply_proposal',
      description:
          'Commit a validated proposal with an expected revision. Writes '
          'one backup snapshot (restorable through the app\'s undo) and '
          'one provenance record naming the actor and every reason.',
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'projectId': <String, dynamic>{'type': 'string'},
          'proposalId': <String, dynamic>{'type': 'string'},
          'expectedRevision': <String, dynamic>{'type': 'integer'},
        },
        'required': <String>['projectId', 'proposalId', 'expectedRevision'],
      },
      handler: _applyProposal,
    ),
    McpTool(
      name: 'get_review_queue',
      description:
          'Return the prioritized lyric review queue ranked by risk '
          '(empty lines, low ASR confidence, dual-engine disagreement, '
          'timeline issues) so the agent can focus on uncertain rows first.',
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'projectId': <String, dynamic>{'type': 'string'},
          'maxItems': <String, dynamic>{
            'type': 'integer',
            'description': 'Maximum items to return (default 20, max 100).',
          },
        },
        'required': <String>['projectId'],
      },
      handler: _getReviewQueue,
    ),
    McpTool(
      name: 'undo_last_proofread',
      description:
          'Restore the single-slot backup snapshot written before the last '
          'reference alignment or proposal apply, guarded by expectedRevision.',
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'projectId': <String, dynamic>{'type': 'string'},
          'expectedRevision': <String, dynamic>{'type': 'integer'},
        },
        'required': <String>['projectId', 'expectedRevision'],
      },
      handler: _undoLastProofread,
    ),
  ];

  /// Built-in MCP prompts so clients (Claude Code, Cursor, OpenCode) can invoke
  /// the end-to-end proofreading workflow without pasting instructions manually.
  List<McpPrompt> prompts() => <McpPrompt>[
    McpPrompt(
      name: 'proofread_project_lyrics',
      description:
          'End-to-end lyric proofreading workflow: inspect draft & review '
          'queue, search/evaluate reference lyrics, preview changes, apply '
          'safely with revision guard, and verify timeline health.',
      arguments: const <McpPromptArgument>[
        McpPromptArgument(
          name: 'projectId',
          description:
              'Optional target project ID. If omitted, call list_projects first.',
        ),
      ],
      handler: (arguments) async {
        final rawProjectId = arguments['projectId'] as String?;
        final active = activeProjectProvider?.call();
        if (active != null &&
            rawProjectId != null &&
            rawProjectId.trim().isNotEmpty &&
            rawProjectId.trim() != active.projectId) {
          throw StateError(
            'scope-violation: active project is locked to ${active.projectId}; '
            'refusing prompt for ${rawProjectId.trim()}',
          );
        }
        final resolvedProjectId =
            (rawProjectId != null && rawProjectId.trim().isNotEmpty)
            ? rawProjectId.trim()
            : active?.projectId;
        final String target;
        if (resolvedProjectId != null) {
          final songDesc =
              active != null && active.projectId == resolvedProjectId
              ? '（歌曲：${active.name}'
                    '${active.artist != null && active.artist!.trim().isNotEmpty ? ' - ${active.artist!.trim()}' : ''}'
                    '${active.audioFileName != null ? '，文件：${active.audioFileName}' : ''}）'
              : '';
          target =
              '唯一目标工程 ID：$resolvedProjectId$songDesc。'
              '严禁读取或修改其他历史工程。';
        } else {
          target =
              '请先调用 get_active_project（若无打开工程再调用 list_projects）锁定目标工程与当前 revision。';
        }
        return <String, dynamic>{
          'description': 'ElysiumPlayer 歌词校对标准工作流',
          'messages': <Map<String, dynamic>>[
            <String, dynamic>{
              'role': 'user',
              'content': <String, dynamic>{
                'type': 'text',
                'text':
                    '$target\n'
                    '按以下顺序全自主完成校对、决策并直接应用保存（只改文字与行结构，不手写时间戳，不改手动编辑行，无需中途询问我）：\n'
                    '1. 调用 get_draft 与 get_review_queue 查看当前工程草稿全貌、最新 revision 与高风险待核对行。\n'
                    '2. 调用 search_online_lyrics 检索在线参考歌词；如未命中或冲突，自行联网核查官方歌词。\n'
                    '3. 自行评估并做出所有修改决策，直接调用 auto_proofread_project(apply: true, expectedRevision: ...) 或 propose_corrections + apply_proposal 应用更改并保存。\n'
                    '4. 核对 timelineIssueCount == 0；如发现误改立即调用 undo_last_proofread 回滚，完成后汇报改动摘要。',
              },
            },
          ],
        };
      },
    ),
  ];

  /// Validates and locks the request to the active project when one is bound
  /// in the editor. Throws `StateError('scope-violation: ...')` if the caller
  /// attempts to bypass isolation with a missing or mismatched `projectId`.
  void _assertActiveScope(String targetProjectId) {
    final active = activeProjectProvider?.call();
    if (active != null && targetProjectId != active.projectId) {
      throw StateError(
        'scope-violation: active project is locked to ${active.projectId}; '
        'refusing operation on $targetProjectId',
      );
    }
  }

  Future<ProjectManifest> _reverifyPersistedProject(
    ProjectManifest saved,
  ) async {
    final verified = await repository.getProjectById(saved.id);
    if (verified == null) {
      throw StateError(
        'persistence-verify-failed: project ${saved.id} missing after save',
      );
    }
    if (verified.revision != saved.revision) {
      throw StateError(
        'persistence-verify-failed: expected revision ${saved.revision} '
        'but repository holds ${verified.revision}',
      );
    }
    return verified;
  }

  Future<Map<String, dynamic>> _getActiveProject(
    Map<String, dynamic> arguments,
  ) async {
    final active = activeProjectProvider?.call();
    if (active == null) {
      return <String, dynamic>{
        'hasActiveProject': false,
        'locked': false,
        'project': null,
      };
    }
    final live = await repository.getProjectById(active.projectId);
    if (live == null) {
      return <String, dynamic>{
        'hasActiveProject': false,
        'locked': false,
        'staleProjectId': active.projectId,
        'project': null,
      };
    }
    final audioFileName = ActiveMcpProjectContext.extractBaseName(
      live.audioAsset?.originalPath,
    );
    final projectFolderName = ActiveMcpProjectContext.extractBaseName(
      live.projectDirectory,
    );
    return <String, dynamic>{
      'hasActiveProject': true,
      'locked': true,
      'project': <String, dynamic>{
        'projectId': live.id,
        'name': live.name,
        if (live.artist != null && live.artist!.trim().isNotEmpty)
          'artist': live.artist,
        'audioFileName': ?audioFileName,
        'projectFolderName': ?projectFolderName,
        'revision': live.revision,
        'hasDraft': live.lyricDocument != null,
        'isActive': true,
        'stage': live.currentStage.name,
        'status': live.status.name,
        'updatedAt': live.updatedAt.toUtc().toIso8601String(),
      },
    };
  }

  Future<Map<String, dynamic>> _listProjects(
    Map<String, dynamic> arguments,
  ) async {
    final projects = List<ProjectManifest>.of(
      await repository.getAllProjects(),
    );
    final rawActiveId = activeProjectProvider?.call()?.projectId;
    String? activeId;
    if (rawActiveId != null) {
      final activeIndex = projects.indexWhere((p) => p.id == rawActiveId);
      if (activeIndex >= 0) {
        activeId = rawActiveId;
        if (activeIndex > 0) {
          final activeProject = projects.removeAt(activeIndex);
          projects.insert(0, activeProject);
        }
      }
    }
    return <String, dynamic>{
      'activeProjectId': ?activeId,
      'projects': [
        for (final project in projects)
          <String, dynamic>{
            'projectId': project.id,
            'name': project.name,
            if (project.artist != null) 'artist': project.artist,
            if (ActiveMcpProjectContext.extractBaseName(
                  project.audioAsset?.originalPath,
                ) !=
                null)
              'audioFileName': ActiveMcpProjectContext.extractBaseName(
                project.audioAsset?.originalPath,
              ),
            'stage': project.currentStage.name,
            'status': project.status.name,
            'updatedAt': project.updatedAt.toUtc().toIso8601String(),
            'revision': project.revision,
            'hasDraft': project.lyricDocument != null,
            'isActive': project.id == activeId,
          },
      ],
    };
  }

  Future<Map<String, dynamic>> _getDraft(Map<String, dynamic> arguments) async {
    final project = await _requireProject(arguments['projectId']);
    final rawDocument = project.lyricDocument;
    if (rawDocument == null) {
      throw StateError('project ${project.id} has no lyric draft');
    }
    final withIds = _ensureStableLineIds(rawDocument, project.id);
    final manual = const LyricManualEditMarkerService().restore(withIds);
    final health = const LyricDraftHealthService().analyze(withIds);
    final altByIndex = _alternativesByIndex(withIds);
    return <String, dynamic>{
      'projectId': project.id,
      'name': project.name,
      if (project.artist != null) 'artist': project.artist,
      if (project.audioAsset?.duration != null)
        'audioDurationMs': project.audioAsset!.duration!.inMilliseconds,
      'globalOffsetMs': (withIds.globalOffset ?? Duration.zero).inMilliseconds,
      'revision': project.revision,
      'language': withIds.language,
      'health': <String, dynamic>{
        'captionRows': health.captionRows,
        'loopRows': health.loopRows,
        'longLines': health.longLines,
        'fragments': health.fragments,
        'repetitionGroups': health.repetitionGroups,
        'timelineRows': health.timelineRows,
        'paceRows': health.paceRows,
      },
      'rows': [
        for (var index = 0; index < withIds.lines.length; index++)
          <String, dynamic>{
            'index': index,
            'lineId': withIds.lines[index].id,
            'text': withIds.lines[index].text,
            'startTimeMs': withIds.lines[index].startTime.inMilliseconds,
            'endTimeMs': withIds.lines[index].endTime.inMilliseconds,
            'confidence': withIds.lines[index].confidence,
            'isManual': manual.contains(withIds.lines[index].id),
            if (altByIndex[index] != null) ...altByIndex[index]!,
          },
      ],
    };
  }

  Future<Map<String, dynamic>> _searchOnlineLyrics(
    Map<String, dynamic> arguments,
  ) async {
    final String title;
    final String artist;
    final int durationMs;
    final projectRaw = arguments['projectId'];
    final titleOverride = arguments['title'];
    final artistOverride = arguments['artist'];
    final durationOverride = arguments['durationMs'];
    final active = activeProjectProvider?.call();
    ProjectManifest? scopedProject;
    if (projectRaw != null || active != null) {
      final project = await _requireProject(projectRaw);
      scopedProject = project;
      title = titleOverride is String && titleOverride.trim().isNotEmpty
          ? titleOverride.trim()
          : project.name;
      artist = artistOverride is String
          ? artistOverride.trim()
          : (project.artist ?? '');
      durationMs = durationOverride is int && durationOverride > 0
          ? durationOverride
          : (project.audioAsset?.duration?.inMilliseconds ?? 0);
    } else {
      if (titleOverride is! String || titleOverride.isEmpty) {
        throw StateError('pass projectId or a title');
      }
      title = titleOverride;
      artist = artistOverride is String ? artistOverride : '';
      durationMs = durationOverride is int ? durationOverride : 0;
    }
    final query = OnlineLyricQuery(
      title: title,
      artist: artist,
      duration: durationMs > 0 ? Duration(milliseconds: durationMs) : null,
    );
    final result = await search.search(query);
    final includeLyrics = arguments['includeLyrics'] is bool
        ? arguments['includeLyrics'] as bool
        : true;
    final deduped = <OnlineLyricCandidate>[];
    final seenLyrics = <String>{};
    var dedupedCount = 0;
    for (final candidate in result.candidates) {
      final key = candidate.lyricText.trim();
      if (key.isNotEmpty && !seenLyrics.add(key)) {
        dedupedCount++;
        continue;
      }
      deduped.add(candidate);
    }
    final cacheKey = scopedProject?.id ?? '$_adhocKey$title';
    final cached = _SearchCache(
      query: query,
      candidates: deduped,
      candidateSources: List<String?>.filled(deduped.length, null),
    );
    _searches[cacheKey] = cached;
    return <String, dynamic>{
      'query': <String, dynamic>{'title': title, 'artist': artist},
      'dedupedCount': dedupedCount,
      'candidates': [
        for (var index = 0; index < deduped.length; index++)
          _candidateJson(cached, index, includeLyrics: includeLyrics),
      ],
      'failures': [
        for (final entry in result.failures.entries)
          <String, dynamic>{'source': entry.key.label, 'reason': entry.value},
      ],
    };
  }

  Future<Map<String, dynamic>> _evaluateReferenceLyrics(
    Map<String, dynamic> arguments,
  ) async {
    final project = await _requireProject(arguments['projectId']);
    final rawDocument = project.lyricDocument;
    if (rawDocument == null) {
      throw StateError('project ${project.id} has no lyric draft');
    }
    final withIds = _ensureStableLineIds(rawDocument, project.id);
    final referenceText = arguments['referenceText'];
    if (referenceText is! String || referenceText.trim().isEmpty) {
      throw StateError('referenceText is required');
    }
    final title =
        arguments['title'] is String &&
            (arguments['title'] as String).trim().isNotEmpty
        ? (arguments['title'] as String).trim()
        : project.name;
    final artist = arguments['artist'] is String
        ? (arguments['artist'] as String).trim()
        : (project.artist ?? '');
    final sourceLabel =
        arguments['source'] is String &&
            (arguments['source'] as String).trim().isNotEmpty
        ? (arguments['source'] as String).trim()
        : 'agent-web';
    final candidate = OnlineLyricCandidate(
      source: OnlineLyricSourceKind.lrclib,
      sourceId: sourceLabel,
      title: title,
      artist: artist,
      duration: project.audioAsset?.duration,
      lyricText: referenceText,
    );
    final query = OnlineLyricQuery(
      title: title,
      artist: artist,
      duration: project.audioAsset?.duration,
    );
    final existing = _searches[project.id];
    final candidates = existing == null
        ? <OnlineLyricCandidate>[candidate]
        : <OnlineLyricCandidate>[...existing.candidates, candidate];
    final sources = existing == null
        ? <String?>[sourceLabel]
        : <String?>[...existing.candidateSources, sourceLabel];
    final candidateIndex = candidates.length - 1;
    final candidateKey = 'c$candidateIndex';
    _searches[project.id] = _SearchCache(
      query: query,
      candidates: candidates,
      candidateSources: sources,
    );

    final match = matcher.evaluate(
      draft: withIds,
      candidate: candidate,
      query: query,
    );
    if (match == null) {
      throw StateError('referenceText has no usable lyric lines');
    }
    final protected = _protectedIndices(withIds);
    final plan = const ApplyReferenceAlignmentUseCase().prepare(
      draft: withIds,
      input: match.input,
      protectedLineIndices: protected,
      audioDuration: project.audioAsset?.duration,
    );
    final completion = const ReferenceTimelineCompletionService().buildPlan(
      document: withIds,
      alignment: plan.alignment,
      audioDuration: project.audioAsset?.duration,
    );
    final resolution = const ReferenceSlotReplacementResolver().resolve(
      draft: withIds,
      alignment: plan.alignment,
      completionPlan: completion,
      protectedLineIndices: protected,
    );
    final anchorGapReport = const LyricAnchorGapAnalyzer().analyze(
      draft: withIds,
      alignment: plan.alignment,
    );

    return <String, dynamic>{
      'candidateKey': candidateKey,
      'score': match.score,
      'draftCoverage': match.draftCoverage,
      'referenceCoverage': match.referenceCoverage,
      'accepted': match.accepted,
      'timingOffsetMs': match.timingOffset?.inMilliseconds,
      'timingDropped': match.timingDropped,
      'anchorGapSummary': anchorGapReport.toSummaryJson(),
      'slotActions': [
        for (final action in resolution.actions)
          <String, dynamic>{
            'kind': action.kind.name,
            'asrLineIndices': action.asrLineIndices,
            'asrLineIds': [
              for (final idx in action.asrLineIndices)
                if (idx >= 0 && idx < withIds.lines.length)
                  withIds.lines[idx].id,
            ],
            'referenceIndices': action.referenceIndices,
            'replacementTexts': action.replacementTexts,
            'similarity': double.parse(action.similarity.toStringAsFixed(3)),
            'safeForAutoApply': action.safeForAutoApply,
            'reason': action.reason,
          },
      ],
      'conflictingMissingReferences': [
        for (final entry in plan.alignment.entries)
          if (resolution.conflictingMissingReferenceIndices.contains(
            entry.referenceIndex,
          ))
            <String, dynamic>{
              'referenceIndex': entry.referenceIndex,
              'referenceText': entry.referenceText,
            },
      ],
      'unmatchedDraftRows': [
        for (final idx in plan.alignment.unmatchedAsrIndices)
          if (!resolution.consumedAsrIndices.contains(idx))
            <String, dynamic>{
              'index': idx,
              'lineId': withIds.lines[idx].id,
              'text': withIds.lines[idx].text,
              'startTimeMs': withIds.lines[idx].startTime.inMilliseconds,
              'endTimeMs': withIds.lines[idx].endTime.inMilliseconds,
            },
      ],
    };
  }

  Future<Map<String, dynamic>> _autoProofreadProject(
    Map<String, dynamic> arguments,
  ) async {
    final project = await _requireProject(arguments['projectId']);
    final actor = arguments['actor'];
    if (actor is! String || actor.isEmpty) {
      throw StateError('actor is required for provenance');
    }
    final expected = arguments['expectedRevision'];
    if (expected is! int || expected != project.revision) {
      throw StateError(
        'revision-conflict: expected $expected but the project is at '
        '${project.revision}',
      );
    }
    final rawDocument = project.lyricDocument;
    if (rawDocument == null) {
      throw StateError('project ${project.id} has no lyric draft');
    }
    final withIds = _ensureStableLineIds(rawDocument, project.id);
    final shouldApply = arguments['apply'] is bool
        ? arguments['apply'] as bool
        : true;
    final allowLowCoverage = arguments['allowLowCoverageReplace'] is bool
        ? arguments['allowLowCoverageReplace'] as bool
        : false;
    final protected = _protectedIndices(withIds);
    final query = OnlineLyricQuery(
      title: project.name,
      artist: project.artist ?? '',
      duration: project.audioAsset?.duration,
    );

    OnlineLyricMatch? match;
    String? referenceSource;
    final referenceTextArg = arguments['referenceText'];
    final candidateKeyArg = arguments['candidateKey'];
    final searchOnlineArg = arguments['searchOnline'];
    final shouldSearch = searchOnlineArg is bool
        ? searchOnlineArg
        : (referenceTextArg == null && candidateKeyArg == null);

    if (referenceTextArg is String && referenceTextArg.trim().isNotEmpty) {
      final candidate = OnlineLyricCandidate(
        source: OnlineLyricSourceKind.lrclib,
        sourceId: 'agent-web',
        title: project.name,
        artist: project.artist ?? '',
        duration: project.audioAsset?.duration,
        lyricText: referenceTextArg,
      );
      match = matcher.evaluate(
        draft: withIds,
        candidate: candidate,
        query: query,
      );
      referenceSource = 'agent-web';
    } else if (candidateKeyArg is String && candidateKeyArg.isNotEmpty) {
      final cached = _requireSearch(project.id);
      final idx = _candidateIndexOf(candidateKeyArg);
      final candidate = cached.candidates[idx];
      match = matcher.evaluate(
        draft: withIds,
        candidate: candidate,
        query: cached.query,
      );
      referenceSource = cached.sourceLabelAt(idx);
    } else if (shouldSearch) {
      final result = await search.search(query);
      if (result.candidates.isNotEmpty) {
        final ranked = matcher.rank(
          draft: withIds,
          candidates: result.candidates,
          query: query,
        );
        if (ranked.isNotEmpty) {
          match = ranked.first;
          referenceSource = match.candidate.source.label;
        }
      }
    }

    final useLowCoverage = match != null && !match.accepted && allowLowCoverage;
    final appliedAt = _clock();
    final pass = const OneClickProofreadUseCase().build(
      draft: withIds,
      reference: match,
      protectedIndices: protected,
      audioDuration: project.audioAsset?.duration,
      highConfidenceOnly: useLowCoverage,
      appliedAt: appliedAt,
    );

    var nextDoc = pass.document;
    // Apply confident timeline repairs so output stays clean & auditionable.
    final manualIds = const LyricManualEditMarkerService().restore(nextDoc);
    final protectedAfter = <int>{
      for (var i = 0; i < nextDoc.lines.length; i++)
        if (manualIds.contains(nextDoc.lines[i].id)) i,
    };
    final repairPlan = const LyricTimelineRepairPlanner().plan(
      nextDoc,
      protectedIndices: protectedAfter,
      audioDuration: project.audioAsset?.duration,
    );
    final confidentPositions = {
      for (var i = 0; i < repairPlan.fixes.length; i++)
        if (repairPlan.fixes[i].confident) i,
    };
    var extraTimelineFixes = 0;
    if (confidentPositions.isNotEmpty) {
      extraTimelineFixes = confidentPositions.length;
      nextDoc = repairPlan.applyTo(nextDoc, confidentPositions);
    }

    final validation = const LyricTimelineValidator().validate(
      lines: nextDoc.lines,
      audioDuration: project.audioAsset?.duration,
      globalOffset: nextDoc.globalOffset ?? Duration.zero,
    );
    final changed = pass.hasChanges || extraTimelineFixes > 0;
    var newRevision = project.revision;

    if (shouldApply && changed) {
      final backup = LyricDocument(
        language: withIds.language,
        lines: withIds.lines,
        globalOffset: withIds.globalOffset,
        metadata: Map<String, dynamic>.from(withIds.metadata)
          ..remove(kReferenceAlignmentBackupKey),
      );
      final nextMetadata = Map<String, dynamic>.from(nextDoc.metadata)
        ..[kReferenceAlignmentBackupKey] = <String, dynamic>{
          'createdAt': appliedAt.toIso8601String(),
          'reason': 'agent-auto-proofread',
          'source': referenceSource ?? 'mcp',
          'format': 'auto-proofread',
          'timed': match?.input.timed ?? false,
          'referenceOffsetMs': 0,
          'lineCount': backup.lines.length,
          'document': backup.toJson(),
        }
        ..[kProofreadProposalProvenanceKey] = <String, dynamic>{
          'appliedAt': appliedAt.toIso8601String(),
          'actor': actor,
          if (referenceSource != null) 'evidence': referenceSource,
          'mode': 'auto_proofread_project',
          'correctedLines': pass.correctedLines,
          'insertedLines': pass.insertedLines,
          'removedLines': pass.removedLines,
          'timelineFixes': pass.timelineFixes + extraTimelineFixes,
        };
      _assertActiveScope(project.id);
      final ProjectManifest saved;
      try {
        saved = await repository.updateProjectIfUnchanged(
          project.copyWith(
            lyricDocument: nextDoc.copyWith(metadata: nextMetadata),
            updatedAt: appliedAt,
          ),
          expectedRevision: expected,
        );
      } on ProjectUpdateConflictException catch (conflict) {
        throw StateError(
          'revision-conflict: the project moved to '
          '${conflict.currentProject?.revision} before the auto proofread',
        );
      }
      final verified = await _reverifyPersistedProject(saved);
      newRevision = verified.revision;
      onActivity?.call(
        AgentActivityRecord(
          occurredAt: appliedAt,
          tool: 'auto_proofread_project',
          summary:
              '全自动校对：改正 ${pass.correctedLines} 行，补全 ${pass.insertedLines} 行，'
              '删除 ${pass.removedLines} 行，修时间轴 ${pass.timelineFixes + extraTimelineFixes} 处',
          projectId: verified.id,
        ),
      );
      onProjectUpdated?.call(verified.id);
    }

    final changesPreview = _diffDocuments(withIds, nextDoc);

    final remainingUncertain = <Map<String, dynamic>>[
      if (pass.suggestions != null)
        for (final s in pass.suggestions!.suggestions)
          <String, dynamic>{
            'kind': s.kind.name,
            if (s.targetLineId != null) 'lineId': s.targetLineId,
            if (s.anchorLineId != null) 'anchorLineId': s.anchorLineId,
            if (s.rowNumber != null) 'lineIndex': s.rowNumber! - 1,
            if (s.rowNumber != null) 'rowNumber': s.rowNumber,
            if (s.draftText != null) 'draftText': s.draftText,
            'suggestedText': s.proposedText,
            'similarity': double.parse(s.similarity.toStringAsFixed(3)),
            'hasTimelineConflictRisk': s.hasTimelineConflictRisk,
          },
    ];

    return <String, dynamic>{
      'changed': changed,
      'applied': shouldApply && changed,
      'projectId': project.id,
      'newRevision': newRevision,
      'usedReference': pass.usedReference,
      if (referenceSource != null) 'referenceSource': referenceSource,
      if (match != null) ...{
        'draftCoverage': double.parse(match.draftCoverage.toStringAsFixed(3)),
        'referenceCoverage': double.parse(
          match.referenceCoverage.toStringAsFixed(3),
        ),
        'referenceAccepted': match.accepted,
      },
      'correctedLines': pass.correctedLines,
      'insertedLines': pass.insertedLines,
      'verifiedLines': pass.verifiedLines,
      'cleanedLines': pass.cleanedLines,
      'removedLines': pass.removedLines,
      'loopFixes': pass.loopFixes,
      'timelineFixes': pass.timelineFixes + extraTimelineFixes,
      'changes': changesPreview,
      'timelineIssueCount': validation.issues.length,
      'timelineIssues': [
        for (final issue in validation.issues.take(20))
          <String, dynamic>{
            'lineIndex': issue.lineIndex,
            'kind': issue.type.name,
            'message': issue.message,
          },
      ],
      'remainingUncertainRows': remainingUncertain,
      'backupKey': kReferenceAlignmentBackupKey,
      'provenanceKey': kProofreadProposalProvenanceKey,
    };
  }

  Map<String, dynamic> _candidateJson(
    _SearchCache cached,
    int index, {
    bool includeLyrics = true,
  }) {
    final candidate = cached.candidates[index];
    return <String, dynamic>{
      'candidateKey': 'c$index',
      'source': cached.sourceLabelAt(index),
      'sourceId': candidate.sourceId,
      'title': candidate.title,
      'artist': candidate.artist,
      if (candidate.duration != null)
        'durationMs': candidate.duration!.inMilliseconds,
      'timed': RegExp(r'\[\d+:\d+').hasMatch(candidate.lyricText),
      'lineCount': candidate.lyricText
          .split('\n')
          .where((line) => line.trim().isNotEmpty)
          .length,
      if (includeLyrics) 'lyricText': candidate.lyricText,
    };
  }

  Future<Map<String, dynamic>> _evaluateCandidate(
    Map<String, dynamic> arguments,
  ) async {
    final project = await _requireProject(arguments['projectId']);
    final rawDocument = project.lyricDocument;
    if (rawDocument == null) {
      throw StateError('project ${project.id} has no lyric draft');
    }
    final document = _ensureStableLineIds(rawDocument, project.id);
    final cached = _requireSearch(project.id);
    final index = _candidateIndexOf(arguments['candidateKey']);
    final candidate = cached.candidates[index];
    final match = matcher.evaluate(
      draft: document,
      candidate: candidate,
      query: cached.query,
    );
    if (match == null) {
      throw StateError('candidate c$index has no usable lyric text');
    }
    final plan = const ApplyReferenceAlignmentUseCase().prepare(
      draft: document,
      input: match.input,
      protectedLineIndices: _protectedIndices(document),
    );
    return <String, dynamic>{
      'candidateKey': 'c$index',
      'score': match.score,
      'draftCoverage': match.draftCoverage,
      'referenceCoverage': match.referenceCoverage,
      'accepted': match.accepted,
      'timingOffsetMs': match.timingOffset?.inMilliseconds,
      'timingDropped': match.timingDropped,
      'rows': [
        for (final entry in plan.alignment.entries)
          <String, dynamic>{
            'referenceIndex': entry.referenceIndex,
            'referenceText': entry.referenceText,
            'asrLineIndex': entry.asrLineIndex,
            'similarity': entry.similarity,
            'ambiguous': entry.ambiguous,
            'structuralMismatch': entry.structuralMismatch,
            'status': entry.status.name,
          },
      ],
    };
  }

  Future<Map<String, dynamic>> _getRowDiff(
    Map<String, dynamic> arguments,
  ) async {
    final project = await _requireProject(arguments['projectId']);
    final rawDocument = project.lyricDocument;
    if (rawDocument == null) {
      throw StateError('project ${project.id} has no lyric draft');
    }
    final document = _ensureStableLineIds(rawDocument, project.id);
    final cached = _requireSearch(project.id);
    final index = _candidateIndexOf(arguments['candidateKey']);
    final match = matcher.evaluate(
      draft: document,
      candidate: cached.candidates[index],
      query: cached.query,
    );
    if (match == null) {
      throw StateError('candidate c$index has no usable lyric text');
    }
    final plan = const ApplyReferenceAlignmentUseCase().prepare(
      draft: document,
      input: match.input,
      protectedLineIndices: _protectedIndices(document),
    );
    final referenceIndex = arguments['referenceIndex'];
    if (referenceIndex is! int) {
      throw StateError('referenceIndex must be an integer');
    }
    LyricAlignmentEntry? entry;
    for (final candidate in plan.alignment.entries) {
      if (candidate.referenceIndex == referenceIndex) {
        entry = candidate;
        break;
      }
    }
    if (entry == null) {
      throw StateError('no aligned row for referenceIndex $referenceIndex');
    }
    final asrIndex = entry.asrLineIndex;
    final draftRow = asrIndex == null ? null : document.lines[asrIndex];
    return <String, dynamic>{
      'candidateKey': 'c$index',
      'referenceIndex': referenceIndex,
      'referenceText': entry.referenceText,
      'similarity': entry.similarity,
      'draft': draftRow == null
          ? null
          : <String, dynamic>{
              'lineId': draftRow.id,
              'text': draftRow.text,
              'startTimeMs': draftRow.startTime.inMilliseconds,
              'endTimeMs': draftRow.endTime.inMilliseconds,
            },
      'segments': [
        for (final segment in CharacterDiffService().diff(
          draftRow?.text ?? '',
          entry.referenceText,
        ))
          <String, dynamic>{'type': segment.type.name, 'text': segment.text},
      ],
    };
  }

  Future<Map<String, dynamic>> _proposeCorrections(
    Map<String, dynamic> arguments,
  ) async {
    final project = await _requireProject(arguments['projectId']);
    final actor = arguments['actor'];
    if (actor is! String || actor.isEmpty) {
      throw StateError('actor is required for provenance');
    }
    final decisionsRaw = arguments['decisions'];
    if (decisionsRaw is! List) {
      throw StateError('decisions must be an array');
    }
    final decisions = <ProofreadRowDecision>[];
    final rejected = <Map<String, dynamic>>[];
    for (var index = 0; index < decisionsRaw.length; index++) {
      final raw = decisionsRaw[index];
      final errors = <String>[];
      if (raw is! Map<String, dynamic>) {
        rejected.add(<String, dynamic>{
          'index': index,
          'error': 'decision must be an object',
        });
        continue;
      }
      final decision = ProofreadRowDecision.tryParse(raw, errors);
      if (decision == null) {
        rejected.add(<String, dynamic>{
          'index': index,
          'error': errors.join('; '),
        });
        continue;
      }
      decisions.add(decision);
    }
    final rawDocument = project.lyricDocument;
    final document = rawDocument == null
        ? null
        : _ensureStableLineIds(rawDocument, project.id);
    final manual = document == null ? const <String>{} : _manualIds(document);
    final validation = <Map<String, dynamic>>[];
    for (var index = 0; index < decisions.length; index++) {
      final decision = decisions[index];
      if (decision.kind == ProofreadDecisionKind.mergeReplace) {
        final ids = decision.lineIds ?? const <String>[];
        final missing =
            document != null && ids.any((id) => !_lineExists(document, id));
        final manualHit = ids.any(manual.contains);
        validation.add(<String, dynamic>{
          'index': index,
          'kind': decision.kind.name,
          'lineIds': ids,
          if (missing) 'error': 'missing-row',
          if (manualHit) 'error': 'manual-edit',
        });
        continue;
      }
      final lineId = decision.lineId;
      final missing =
          document != null &&
          decision.kind != ProofreadDecisionKind.insert &&
          !_lineExists(document, lineId);
      final manualHit =
          decision.kind != ProofreadDecisionKind.keep &&
          manual.contains(lineId);
      validation.add(<String, dynamic>{
        'index': index,
        'kind': decision.kind.name,
        'lineId': lineId,
        if (missing) 'error': 'missing-row',
        if (manualHit) 'error': 'manual-edit',
      });
    }
    final proposalId = 'p${++_proposalCounter}';
    _proposals[proposalId] = _PendingProposal(
      projectId: project.id,
      revision: project.revision,
      actor: actor,
      evidence: arguments['evidence'] is String
          ? arguments['evidence'] as String
          : null,
      decisions: List.unmodifiable(decisions),
    );
    onActivity?.call(
      AgentActivityRecord(
        occurredAt: _clock(),
        tool: 'propose_corrections',
        summary: '提交修改建议：${decisions.length} 条决策，等待 apply',
        projectId: project.id,
      ),
    );
    return <String, dynamic>{
      'proposalId': proposalId,
      'projectId': project.id,
      'expectedRevision': project.revision,
      'validation': validation,
      'rejected': rejected,
    };
  }

  Future<Map<String, dynamic>> _applyProposal(
    Map<String, dynamic> arguments,
  ) async {
    final project = await _requireProject(arguments['projectId']);
    final proposalId = arguments['proposalId'];
    final pending = proposalId is String ? _proposals[proposalId] : null;
    if (pending == null) {
      throw StateError('unknown proposal: $proposalId');
    }
    if (pending.projectId != project.id) {
      throw StateError('proposal $proposalId belongs to ${pending.projectId}');
    }
    final expected = arguments['expectedRevision'];
    if (expected is! int || expected != project.revision) {
      throw StateError(
        'revision-conflict: expected $expected but the project is at '
        '${project.revision}',
      );
    }
    final rawDocument = project.lyricDocument;
    if (rawDocument == null) {
      throw StateError('project ${project.id} has no lyric draft');
    }
    final document = _ensureStableLineIds(rawDocument, project.id);
    final result = proofreadApplier.apply(
      draft: document,
      backupBase: null,
      proposal: ProofreadProposal(
        actor: pending.actor,
        evidence: pending.evidence,
        decisions: pending.decisions,
      ),
      appliedAt: _clock(),
      manualLineIds: _manualIds(document),
    );
    if (!result.changed) {
      onActivity?.call(
        AgentActivityRecord(
          occurredAt: _clock(),
          tool: 'apply_proposal',
          summary: '检查建议 $proposalId：无需改动，歌词未变化',
          projectId: project.id,
        ),
      );
      return <String, dynamic>{
        'changed': false,
        'projectId': project.id,
        'revision': project.revision,
        'outcomes': [for (final outcome in result.outcomes) outcome.toJson()],
      };
    }
    var finalDoc = result.document;
    final manualIdsAfter = _manualIds(finalDoc);
    final protectedAfter = <int>{
      for (var i = 0; i < finalDoc.lines.length; i++)
        if (manualIdsAfter.contains(finalDoc.lines[i].id)) i,
    };
    final repairPlan = const LyricTimelineRepairPlanner().plan(
      finalDoc,
      protectedIndices: protectedAfter,
      audioDuration: project.audioAsset?.duration,
    );
    final confidentPositions = {
      for (var i = 0; i < repairPlan.fixes.length; i++)
        if (repairPlan.fixes[i].confident) i,
    };
    if (confidentPositions.isNotEmpty) {
      finalDoc = repairPlan.applyTo(finalDoc, confidentPositions);
    }
    final validation = const LyricTimelineValidator().validate(
      lines: finalDoc.lines,
      audioDuration: project.audioAsset?.duration,
      globalOffset: finalDoc.globalOffset ?? Duration.zero,
    );

    final updated = project.copyWith(
      lyricDocument: finalDoc,
      updatedAt: _clock(),
    );
    try {
      _assertActiveScope(project.id);
      final saved = await repository.updateProjectIfUnchanged(
        updated,
        expectedRevision: expected,
      );
      final verified = await _reverifyPersistedProject(saved);
      _proposals.remove(proposalId);
      onActivity?.call(
        AgentActivityRecord(
          occurredAt: _clock(),
          tool: 'apply_proposal',
          summary: '已应用建议 $proposalId：改动 ${result.appliedCount} 行（撤销点已留）',
          projectId: verified.id,
        ),
      );
      onProjectUpdated?.call(verified.id);
      return <String, dynamic>{
        'changed': true,
        'projectId': verified.id,
        'newRevision': verified.revision,
        'appliedCount': result.appliedCount,
        'keptCount': result.outcomes
            .where((item) => item.status == ProofreadDecisionStatus.kept)
            .length,
        'rejected': [for (final outcome in result.rejected) outcome.toJson()],
        'timelineIssueCount': validation.issues.length,
        'timelineIssues': [
          for (final issue in validation.issues.take(20))
            <String, dynamic>{
              'lineIndex': issue.lineIndex,
              'kind': issue.type.name,
              'message': issue.message,
            },
        ],
        'backupKey': kReferenceAlignmentBackupKey,
        'provenanceKey': kProofreadProposalProvenanceKey,
      };
    } on ProjectUpdateConflictException catch (conflict) {
      throw StateError(
        'revision-conflict: the project moved to '
        '${conflict.currentProject?.revision} before the apply',
      );
    }
  }

  Future<Map<String, dynamic>> _getReviewQueue(
    Map<String, dynamic> arguments,
  ) async {
    final project = await _requireProject(arguments['projectId']);
    final rawDocument = project.lyricDocument;
    if (rawDocument == null) {
      throw StateError('project ${project.id} has no lyric draft');
    }
    final maxItemsRaw = arguments['maxItems'];
    final maxItems = maxItemsRaw is int ? maxItemsRaw.clamp(1, 100) : 20;
    final withIds = _ensureStableLineIds(rawDocument, project.id);
    final manual = _manualIds(withIds);
    final altByIndex = _alternativesByIndex(withIds);
    final ranked = const LyricReviewPriorityService().rank(
      withIds,
      audioDuration: project.audioAsset?.duration,
    );
    final mustCheckCount = ranked
        .where((item) => item.urgency == LyricReviewUrgency.mustCheck)
        .length;
    final items = <Map<String, dynamic>>[];
    for (final entry in ranked.take(maxItems)) {
      final line = withIds.lines[entry.lineIndex];
      final alt = altByIndex[entry.lineIndex];
      items.add(<String, dynamic>{
        'lineIndex': entry.lineIndex,
        'lineId': line.id,
        'text': line.text,
        'startTimeMs': line.startTime.inMilliseconds,
        'endTimeMs': line.endTime.inMilliseconds,
        'confidence': line.confidence,
        'manualEdit': manual.contains(line.id),
        'score': entry.score,
        'urgency': entry.urgency.name,
        'riskLevel': entry.level.name,
        'reasons': [for (final reason in entry.reasons) reason.code.name],
        if (alt != null) 'alternativeText': alt['alternativeText'],
        if (alt != null && alt['alternativeEngine'] != null)
          'alternativeEngine': alt['alternativeEngine'],
      });
    }
    return <String, dynamic>{
      'projectId': project.id,
      'revision': project.revision,
      'totalLines': withIds.lines.length,
      'queueCount': ranked.length,
      'mustCheckCount': mustCheckCount,
      'worthCheckCount': ranked.length - mustCheckCount,
      'items': items,
    };
  }

  Future<Map<String, dynamic>> _undoLastProofread(
    Map<String, dynamic> arguments,
  ) async {
    final project = await _requireProject(arguments['projectId']);
    final expected = arguments['expectedRevision'];
    if (expected is! int) {
      throw StateError('expectedRevision must be an integer');
    }
    if (expected != project.revision) {
      throw StateError(
        'revision-conflict: expected $expected but the project is at '
        '${project.revision}',
      );
    }
    final rawDocument = project.lyricDocument;
    if (rawDocument == null) {
      throw StateError('project ${project.id} has no lyric draft');
    }
    final restored = const ReferenceAlignmentRestoreService().restore(
      rawDocument,
      now: _clock(),
    );
    switch (restored) {
      case ReferenceAlignmentRestoreFailure(:final issue):
        throw StateError('backup-unavailable: ${issue.name}');
      case ReferenceAlignmentRestoreSuccess(:final document, :final summary):
        final updated = project.copyWith(
          lyricDocument: document,
          updatedAt: _clock(),
        );
        try {
          _assertActiveScope(project.id);
          final saved = await repository.updateProjectIfUnchanged(
            updated,
            expectedRevision: expected,
          );
          final verified = await _reverifyPersistedProject(saved);
          onActivity?.call(
            AgentActivityRecord(
              occurredAt: _clock(),
              tool: 'undo_last_proofread',
              summary: '已回滚上次校对（恢复至 ${document.lines.length} 行快照）',
              projectId: verified.id,
            ),
          );
          onProjectUpdated?.call(verified.id);
          return <String, dynamic>{
            'restored': true,
            'projectId': verified.id,
            'newRevision': verified.revision,
            'lineCount': document.lines.length,
            'backupCreatedAt': summary.createdAt.toUtc().toIso8601String(),
            'backupReason': summary.reason,
          };
        } on ProjectUpdateConflictException catch (conflict) {
          throw StateError(
            'revision-conflict: the project moved to '
            '${conflict.currentProject?.revision} before the restore',
          );
        }
    }
  }

  Future<ProjectManifest> _requireProject(Object? id) async {
    final active = activeProjectProvider?.call();
    if (id is! String || id.trim().isEmpty) {
      if (active != null) {
        throw StateError(
          'scope-violation: active project is locked to ${active.projectId}; '
          'projectId is required and must match',
        );
      }
      throw StateError('projectId is required');
    }
    final normalizedId = id.trim();
    if (active != null && normalizedId != active.projectId) {
      throw StateError(
        'scope-violation: active project is locked to ${active.projectId}; '
        'refusing access to $normalizedId',
      );
    }
    final project = await repository.getProjectById(normalizedId);
    if (project == null) {
      if (active != null && normalizedId == active.projectId) {
        throw StateError(
          'active-project-missing: locked project $normalizedId no longer exists',
        );
      }
      throw StateError('unknown project: $normalizedId');
    }
    return project;
  }

  _SearchCache _requireSearch(Object? projectId) {
    final cached = _searches[projectId];
    if (cached == null) {
      throw StateError('run search_online_lyrics first');
    }
    return cached;
  }

  int _candidateIndexOf(Object? key) {
    if (key is! String || !key.startsWith('c')) {
      throw StateError('bad candidateKey: $key');
    }
    final index = int.tryParse(key.substring(1));
    if (index == null) {
      throw StateError('bad candidateKey: $key');
    }
    return index;
  }

  static String get _adhocKey => 'adhoc:';

  Set<String> _manualIds(LyricDocument document) =>
      const LyricManualEditMarkerService().restore(document);

  Set<int> _protectedIndices(LyricDocument document) {
    final manual = _manualIds(document);
    return <int>{
      for (var index = 0; index < document.lines.length; index++)
        if (manual.contains(document.lines[index].id)) index,
    };
  }

  bool _lineExists(LyricDocument document, String? lineId) {
    if (lineId == null) return false;
    for (final line in document.lines) {
      if (line.id == lineId) return true;
    }
    return false;
  }

  LyricDocument _ensureStableLineIds(LyricDocument document, String projectId) {
    var changed = false;
    final lines = <LyricLine>[];
    final used = <String>{
      for (final line in document.lines)
        if (line.id != null && line.id!.isNotEmpty) line.id!,
    };
    for (var i = 0; i < document.lines.length; i++) {
      final line = document.lines[i];
      if (line.id != null && line.id!.isNotEmpty) {
        lines.add(line);
        continue;
      }
      var candidate = 'mcp-$projectId-$i';
      var salt = 0;
      while (used.contains(candidate)) {
        salt++;
        candidate = 'mcp-$projectId-$i-$salt';
      }
      used.add(candidate);
      changed = true;
      lines.add(line.copyWith(id: candidate));
    }
    return changed ? document.copyWith(lines: lines) : document;
  }

  List<Map<String, dynamic>> _diffDocuments(
    LyricDocument before,
    LyricDocument after,
  ) {
    final beforeById = <String, (int index, LyricLine line)>{
      for (var i = 0; i < before.lines.length; i++)
        if (before.lines[i].id != null)
          before.lines[i].id!: (i, before.lines[i]),
    };
    final afterIds = <String>{
      for (final line in after.lines)
        if (line.id != null) line.id!,
    };
    final changes = <Map<String, dynamic>>[];
    for (var i = 0; i < after.lines.length; i++) {
      final line = after.lines[i];
      final id = line.id;
      final prev = id == null ? null : beforeById[id];
      if (prev == null) {
        changes.add(<String, dynamic>{
          'kind': 'added',
          'lineIndex': i,
          if (id != null) 'lineId': id,
          'afterText': line.text,
          'afterStartMs': line.startTime.inMilliseconds,
          'afterEndMs': line.endTime.inMilliseconds,
        });
        continue;
      }
      final prevLine = prev.$2;
      final textChanged = prevLine.text != line.text;
      final timingChanged =
          prevLine.startTime != line.startTime ||
          prevLine.endTime != line.endTime;
      if (textChanged || timingChanged) {
        changes.add(<String, dynamic>{
          'kind': textChanged && timingChanged
              ? 'text_and_timing'
              : textChanged
              ? 'text'
              : 'timing',
          'lineIndex': i,
          if (id != null) 'lineId': id,
          'beforeText': prevLine.text,
          'afterText': line.text,
          'beforeStartMs': prevLine.startTime.inMilliseconds,
          'beforeEndMs': prevLine.endTime.inMilliseconds,
          'afterStartMs': line.startTime.inMilliseconds,
          'afterEndMs': line.endTime.inMilliseconds,
          'beforeConfidence': prevLine.confidence,
          'afterConfidence': line.confidence,
        });
      }
    }
    for (var i = 0; i < before.lines.length; i++) {
      final line = before.lines[i];
      final id = line.id;
      if (id != null && !afterIds.contains(id)) {
        changes.add(<String, dynamic>{
          'kind': 'removed',
          'lineIndex': i,
          'lineId': id,
          'beforeText': line.text,
          'beforeStartMs': line.startTime.inMilliseconds,
          'beforeEndMs': line.endTime.inMilliseconds,
        });
      }
    }
    return changes;
  }

  Map<int, Map<String, dynamic>> _alternativesByIndex(LyricDocument document) {
    final raw = document.metadata['fallbackCandidates'];
    if (raw is! List) return const {};
    final map = <int, Map<String, dynamic>>{};
    for (final item in raw) {
      if (item is! Map) continue;
      final index = item['lineIndex'];
      final alt = item['alternativeText'];
      if (index is! int || alt is! String || alt.trim().isEmpty) continue;
      map[index] = <String, dynamic>{
        'alternativeText': alt,
        if (item['alternativeEngine'] is String)
          'alternativeEngine': item['alternativeEngine'],
      };
    }
    return map;
  }
}

class _SearchCache {
  const _SearchCache({
    required this.query,
    required this.candidates,
    this.candidateSources = const [],
  });

  final OnlineLyricQuery query;
  final List<OnlineLyricCandidate> candidates;
  final List<String?> candidateSources;

  String sourceLabelAt(int index) {
    if (index >= 0 &&
        index < candidateSources.length &&
        candidateSources[index] != null &&
        candidateSources[index]!.isNotEmpty) {
      return candidateSources[index]!;
    }
    return candidates[index].source.label;
  }
}

class _PendingProposal {
  const _PendingProposal({
    required this.projectId,
    required this.revision,
    required this.actor,
    required this.evidence,
    required this.decisions,
  });

  final String projectId;
  final int revision;
  final String actor;
  final String? evidence;
  final List<ProofreadRowDecision> decisions;
}
