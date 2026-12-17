import 'dart:convert';
import 'dart:io';

import 'package:uuid/uuid.dart';

import '../../../project/domain/models/project_manifest.dart';
import '../../../project/domain/repositories/project_repository.dart';
import '../../domain/models/independent_rerun_models.dart';
import '../../domain/models/transcription_models.dart';
import 'asr_evidence_audio_verifier.dart';
import 'project_transcription_input.dart';

export '../../domain/models/independent_rerun_models.dart';

/// Stores a bounded list in the existing project manifest. Invalid or unknown
/// metadata fails closed; no item is ever silently replaced or evicted.
class ProjectRerunCandidateStore {
  static const metadataKey = 'independentRerunCandidates';
  static const schemaVersion = 1;
  static const maxCandidates = 5;
  static const maxRecordBytes = 512 * 1024;

  final ProjectRepository _projects;
  ProjectRerunCandidateStore(this._projects);

  /// An absent store is empty; corrupt/unknown data is an error, not empty.
  List<SavedRerunCandidate> read(ProjectManifest project) {
    if (!project.metadata.containsKey(metadataKey)) return const [];
    final raw = project.metadata[metadataKey];
    if (raw is! Map ||
        raw['schemaVersion'] != schemaVersion ||
        raw['items'] is! List) {
      throw const FormatException(
        'Invalid or unsupported rerun candidate store',
      );
    }
    final items = raw['items'] as List;
    if (items.length > maxCandidates)
      throw const FormatException('Too many rerun candidates');
    final result = <SavedRerunCandidate>[];
    final ids = <String>{};
    for (final item in items) {
      final record = SavedRerunCandidate.tryParse(item);
      if (record == null ||
          record.pair.projectId != project.id ||
          !ids.add(record.id)) {
        throw const FormatException('Invalid rerun candidate');
      }
      result.add(record);
    }
    return List.unmodifiable(result);
  }

  /// Compares the complete stored baseline, including manual-edit metadata.
  /// Revision alone is insufficient because saving the pair increments it.
  static bool matchesBaseline(
    ProjectManifest project,
    IndependentRerunCandidate pair,
  ) =>
      project.lyricDocument != null &&
      _sameJson(project.lyricDocument!.toJson(), pair.original.toJson());

  Future<SavedRerunCandidate> save(IndependentRerunCandidate pair) async {
    final project = await _projects.getProjectById(pair.projectId);
    if (project == null ||
        project.revision != pair.projectRevision ||
        !matchesBaseline(project, pair)) {
      throw const TranscriptionException.input('工程或原始歌词已变化，候选未保存');
    }
    final previous = read(project);
    if (previous.length >= maxCandidates) {
      throw const TranscriptionException.input('候选版本已达到上限，未覆盖任何版本');
    }
    final selectedPath = await resolveProjectTranscriptionInput(project);
    if (selectedPath != pair.inputAudioPath) {
      throw const TranscriptionException.input('工程选用音轨已变化，候选未保存');
    }
    try {
      if (await hashAsrAudioFile(selectedPath) != pair.inputAudioSha256) {
        throw const TranscriptionException.input('工程音频已变化，候选未保存');
      }
    } on FileSystemException {
      throw const TranscriptionException.input('工程音频无法读取，候选未保存');
    } on AsrAudioChangedDuringHashException {
      throw const TranscriptionException.input('工程音频正在变化，候选未保存');
    }
    if (await resolveProjectTranscriptionInput(project) != selectedPath) {
      throw const TranscriptionException.input('工程选用音轨已变化，候选未保存');
    }
    final record = SavedRerunCandidate(
      id: const Uuid().v4(),
      savedAtUtc: DateTime.now().toUtc(),
      pair: pair,
    );
    final encoded = jsonEncode(record.toJson());
    if (utf8.encode(encoded).length > maxRecordBytes) {
      throw const TranscriptionException.input('候选版本过大，未保存');
    }
    if (SavedRerunCandidate.tryParse(jsonDecode(encoded)) == null) {
      throw const TranscriptionException.input('候选版本格式无效，未保存');
    }
    // Keep original raw records, including unknown fields, rather than rewriting
    // them through an older decoder. CAS rejects concurrent project changes.
    final raw = project.metadata[metadataKey];
    final container = raw == null
        ? <String, dynamic>{'schemaVersion': schemaVersion}
        : Map<String, dynamic>.from(raw as Map);
    final existing = raw == null
        ? <dynamic>[]
        : List<dynamic>.of((raw as Map)['items'] as List);
    container['items'] = [...existing, jsonDecode(encoded)];
    final metadata = Map<String, dynamic>.from(project.metadata)
      ..[metadataKey] = container;
    try {
      await _projects.updateProjectIfUnchanged(
        project.copyWith(metadata: metadata),
        expectedRevision: pair.projectRevision,
      );
    } on ProjectUpdateConflictException {
      throw const TranscriptionException.input('保存期间工程已变化，候选未保存');
    }
    return record;
  }

  /// Removes one saved candidate (round 68): the store caps at five, so a
  /// reviewable candidate must be discardable or later reruns get stuck at
  /// the limit. Revision-guarded like every other write.
  Future<void> discard({
    required ProjectManifest project,
    required String candidateId,
  }) async {
    final raw = project.metadata[metadataKey];
    if (raw is! Map || raw['schemaVersion'] != schemaVersion) {
      throw const FormatException(
        'Invalid or unsupported rerun candidate store',
      );
    }
    final items = List<dynamic>.of(raw['items'] as List);
    final kept = [
      for (final item in items)
        if (item is Map && item['id'] != candidateId) item,
    ];
    if (kept.length == items.length) {
      throw const TranscriptionException.input('候选版本不存在，未删除');
    }
    final container = <String, dynamic>{
      'schemaVersion': schemaVersion,
      'items': kept,
    };
    final metadata = Map<String, dynamic>.from(project.metadata)
      ..[metadataKey] = container;
    try {
      await _projects.updateProjectIfUnchanged(
        project.copyWith(metadata: metadata),
        expectedRevision: project.revision,
      );
    } on ProjectUpdateConflictException {
      throw const TranscriptionException.input('删除期间工程已变化，候选未删除');
    }
  }
}

bool _sameJson(Object? a, Object? b) {
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    return a.keys.every(
      (key) => b.containsKey(key) && _sameJson(a[key], b[key]),
    );
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_sameJson(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}
