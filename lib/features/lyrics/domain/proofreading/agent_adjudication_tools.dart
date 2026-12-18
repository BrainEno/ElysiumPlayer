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
import '../services/lyric_manual_edit_marker_service.dart';
import '../services/reference_alignment_restore_service.dart';
import 'apply_reference_alignment_use_case.dart';
import 'proofread_proposal.dart';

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
    this.onActivity,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final ProjectRepository repository;
  final OnlineLyricSearchService search;
  final OnlineLyricMatcher matcher;
  final ProofreadProposalApplier proofreadApplier;

  /// Records what the agent did so the workbench can show it to the user
  /// (round 68): every write-side tool call becomes one journal line.
  final void Function(AgentActivityRecord record)? onActivity;

  final DateTime Function() _clock;

  final Map<String, _SearchCache> _searches = {};
  final Map<String, _PendingProposal> _proposals = {};
  int _proposalCounter = 0;

  List<McpTool> tools() => <McpTool>[
    McpTool(
      name: 'list_projects',
      description:
          'List every local project with stage, status, revision, and '
          'whether a lyric draft exists.',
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
      name: 'propose_corrections',
      description:
          'Submit a batch of row decisions (replace/keep/insert/delete) '
          'with reasons. Returns a proposalId and a validation report; '
          'nothing is written until apply_proposal. Decisions must not '
          'carry timing: the recording keeps the timeline.',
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
              'properties': <String, dynamic>{
                'kind': <String, dynamic>{
                  'type': 'string',
                  'enum': <String>['replace', 'keep', 'insert', 'delete'],
                },
                'lineId': <String, dynamic>{'type': 'string'},
                'anchorLineId': <String, dynamic>{'type': 'string'},
                'text': <String, dynamic>{'type': 'string'},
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
  ];

  Future<Map<String, dynamic>> _listProjects(
    Map<String, dynamic> arguments,
  ) async {
    final projects = await repository.getAllProjects();
    return <String, dynamic>{
      'projects': [
        for (final project in projects)
          <String, dynamic>{
            'projectId': project.id,
            'name': project.name,
            if (project.artist != null) 'artist': project.artist,
            'stage': project.currentStage.name,
            'status': project.status.name,
            'updatedAt': project.updatedAt.toIso8601String(),
            'revision': project.revision,
            'hasDraft': project.lyricDocument != null,
          },
      ],
    };
  }

  Future<Map<String, dynamic>> _getDraft(Map<String, dynamic> arguments) async {
    final project = await _requireProject(arguments['projectId']);
    final document = project.lyricDocument;
    if (document == null) {
      throw StateError('project ${project.id} has no lyric draft');
    }
    final withIds = const LyricManualEditMarkerService().assignMissingLineIds(
      document,
    );
    final manual = const LyricManualEditMarkerService().restore(withIds);
    return <String, dynamic>{
      'projectId': project.id,
      'revision': project.revision,
      'language': withIds.language,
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
    if (projectRaw != null) {
      final project = await _requireProject(projectRaw);
      title = project.name;
      artist = project.artist ?? '';
      durationMs = project.audioAsset?.duration?.inMilliseconds ?? 0;
    } else {
      final titleRaw = arguments['title'];
      final artistRaw = arguments['artist'];
      if (titleRaw is! String || titleRaw.isEmpty) {
        throw StateError('pass projectId or a title');
      }
      title = titleRaw;
      artist = artistRaw is String ? artistRaw : '';
      durationMs = arguments['durationMs'] is int
          ? arguments['durationMs'] as int
          : 0;
    }
    final query = OnlineLyricQuery(
      title: title,
      artist: artist,
      duration: durationMs > 0 ? Duration(milliseconds: durationMs) : null,
    );
    final result = await search.search(query);
    final cacheKey = projectRaw is String ? projectRaw : '$_adhocKey$title';
    final cached = _SearchCache(
      query: query,
      candidates: List.of(result.candidates),
    );
    _searches[cacheKey] = cached;
    return <String, dynamic>{
      'query': <String, dynamic>{'title': title, 'artist': artist},
      'candidates': [
        for (var index = 0; index < result.candidates.length; index++)
          _candidateJson(cached, index),
      ],
      'failures': [
        for (final entry in result.failures.entries)
          <String, dynamic>{'source': entry.key.label, 'reason': entry.value},
      ],
    };
  }

  Map<String, dynamic> _candidateJson(_SearchCache cached, int index) {
    final candidate = cached.candidates[index];
    return <String, dynamic>{
      'candidateKey': 'c$index',
      'source': candidate.source.label,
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
      'lyricText': candidate.lyricText,
    };
  }

  Future<Map<String, dynamic>> _evaluateCandidate(
    Map<String, dynamic> arguments,
  ) async {
    final project = await _requireProject(arguments['projectId']);
    final document = project.lyricDocument;
    if (document == null) {
      throw StateError('project ${project.id} has no lyric draft');
    }
    final cached = _requireSearch(arguments['projectId']);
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
    final document = project.lyricDocument;
    if (document == null) {
      throw StateError('project ${project.id} has no lyric draft');
    }
    final cached = _requireSearch(arguments['projectId']);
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
    final withIds = const LyricManualEditMarkerService().assignMissingLineIds(
      document,
    );
    final asrIndex = entry.asrLineIndex;
    final draftRow = asrIndex == null ? null : withIds.lines[asrIndex];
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
    final document = project.lyricDocument;
    final manual = document == null ? const <String>{} : _manualIds(document);
    final validation = <Map<String, dynamic>>[];
    for (var index = 0; index < decisions.length; index++) {
      final decision = decisions[index];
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
    final document = project.lyricDocument;
    if (document == null) {
      throw StateError('project ${project.id} has no lyric draft');
    }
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
    final updated = project.copyWith(
      lyricDocument: result.document,
      updatedAt: _clock(),
    );
    try {
      final saved = await repository.updateProjectIfUnchanged(
        updated,
        expectedRevision: expected,
      );
      _proposals.remove(proposalId);
      onActivity?.call(
        AgentActivityRecord(
          occurredAt: _clock(),
          tool: 'apply_proposal',
          summary: '已应用建议 $proposalId：改动 ${result.appliedCount} 行（撤销点已留）',
          projectId: saved.id,
        ),
      );
      return <String, dynamic>{
        'changed': true,
        'projectId': saved.id,
        'newRevision': saved.revision,
        'appliedCount': result.appliedCount,
        'keptCount': result.outcomes
            .where((item) => item.status == ProofreadDecisionStatus.kept)
            .length,
        'rejected': [for (final outcome in result.rejected) outcome.toJson()],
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

  Future<ProjectManifest> _requireProject(Object? id) async {
    if (id is! String || id.isEmpty) {
      throw StateError('projectId is required');
    }
    final project = await repository.getProjectById(id);
    if (project == null) {
      throw StateError('unknown project: $id');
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
}

class _SearchCache {
  const _SearchCache({required this.query, required this.candidates});

  final OnlineLyricQuery query;
  final List<OnlineLyricCandidate> candidates;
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
