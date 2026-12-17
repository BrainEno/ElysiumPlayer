import 'dart:convert';

import '../../../project/domain/models/lyric_document.dart';

/// Engines that can be rerun alone on an existing recognition project
/// (round 68, 重跑识别). The domain keeps the vocabulary so presentation can
/// name an engine without reaching the data layer.
enum IndependentRerunEngine { qwen, whisper }

/// Review lifecycle of one independent rerun run.
enum IndependentRerunPhase { idle, preparing, recognizing, saving }

/// An ephemeral pair for review, not a saved project version or an apply token.
/// Documents are decoded afresh so mutations by a caller do not alter snapshots.
class IndependentRerunCandidate {
  final String projectId;
  final int projectRevision;
  final IndependentRerunEngine engine;
  final String inputAudioPath;
  final String inputAudioSha256;

  /// Configuration identifiers only; they do not prove model file contents.
  final String modelReference;
  final String? alignerReference;
  final String requestedLanguage;
  final String detectedLanguage;
  final String _originalJson;
  final String _candidateJson;

  IndependentRerunCandidate({
    required this.projectId,
    required this.projectRevision,
    required this.engine,
    required this.inputAudioPath,
    required this.inputAudioSha256,
    required this.modelReference,
    required this.alignerReference,
    required this.requestedLanguage,
    required this.detectedLanguage,
    required LyricDocument original,
    required LyricDocument candidate,
  }) : _originalJson = jsonEncode(original.toJson()),
       _candidateJson = jsonEncode(candidate.toJson());

  LyricDocument get original =>
      LyricDocument.fromJson(jsonDecode(_originalJson) as Map<String, dynamic>);
  LyricDocument get candidate => LyricDocument.fromJson(
    jsonDecode(_candidateJson) as Map<String, dynamic>,
  );
}

/// A saved pair is a review artifact, not permission to replace project lyrics.
class SavedRerunCandidate {
  final String id;
  final DateTime savedAtUtc;
  final IndependentRerunCandidate pair;

  const SavedRerunCandidate({
    required this.id,
    required this.savedAtUtc,
    required this.pair,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'savedAtUtc': savedAtUtc.toIso8601String(),
    'projectId': pair.projectId,
    'projectRevision': pair.projectRevision,
    'engine': pair.engine.name,
    'inputAudioPath': pair.inputAudioPath,
    'inputAudioSha256': pair.inputAudioSha256,
    'modelReference': pair.modelReference,
    'alignerReference': pair.alignerReference,
    'requestedLanguage': pair.requestedLanguage,
    'detectedLanguage': pair.detectedLanguage,
    'original': pair.original.toJson(),
    'candidate': pair.candidate.toJson(),
  };

  static SavedRerunCandidate? tryParse(Object? raw) {
    if (raw is! Map ||
        raw['id'] is! String ||
        (raw['id'] as String).trim().isEmpty ||
        raw['savedAtUtc'] is! String ||
        raw['projectId'] is! String ||
        (raw['projectId'] as String).trim().isEmpty ||
        raw['projectRevision'] is! int ||
        (raw['projectRevision'] as int) < 0 ||
        raw['engine'] is! String ||
        !IndependentRerunEngine.values.asNameMap().containsKey(raw['engine']) ||
        raw['inputAudioPath'] is! String ||
        (raw['inputAudioPath'] as String).trim().isEmpty ||
        raw['inputAudioSha256'] is! String ||
        !RegExp(
          r'^[0-9a-f]{64}$',
        ).hasMatch(raw['inputAudioSha256'] as String) ||
        raw['modelReference'] is! String ||
        (raw['modelReference'] as String).trim().isEmpty ||
        (raw['alignerReference'] != null &&
            raw['alignerReference'] is! String) ||
        raw['requestedLanguage'] is! String ||
        raw['detectedLanguage'] is! String)
      return null;
    final savedAt = DateTime.tryParse(raw['savedAtUtc'] as String);
    if (savedAt == null || !savedAt.isUtc) return null;
    try {
      final original = _parseDocument(raw['original']);
      final candidate = _parseDocument(raw['candidate']);
      if (original == null || candidate == null || candidate.lines.isEmpty)
        return null;
      return SavedRerunCandidate(
        id: raw['id'] as String,
        savedAtUtc: savedAt,
        pair: IndependentRerunCandidate(
          projectId: raw['projectId'] as String,
          projectRevision: raw['projectRevision'] as int,
          engine: IndependentRerunEngine.values.asNameMap()[raw['engine']]!,
          inputAudioPath: raw['inputAudioPath'] as String,
          inputAudioSha256: raw['inputAudioSha256'] as String,
          modelReference: raw['modelReference'] as String,
          alignerReference: raw['alignerReference'] as String?,
          requestedLanguage: raw['requestedLanguage'] as String,
          detectedLanguage: raw['detectedLanguage'] as String,
          original: original,
          candidate: candidate,
        ),
      );
    } catch (_) {
      return null;
    }
  }

  static LyricDocument? _parseDocument(Object? value) {
    if (value is! Map ||
        value['language'] is! String ||
        value['lines'] is! List ||
        (value['globalOffset'] != null && value['globalOffset'] is! int) ||
        value['metadata'] is! Map)
      return null;
    for (final line in value['lines'] as List) {
      if (line is! Map ||
          line['text'] is! String ||
          line['startTime'] is! int ||
          line['endTime'] is! int ||
          line['isChorus'] is! bool ||
          line['confidence'] is! int ||
          line['confidenceSource'] is! String ||
          !LyricConfidenceSource.values.asNameMap().containsKey(
            line['confidenceSource'],
          ) ||
          (line['id'] != null && line['id'] is! String))
        return null;
    }
    // Round-trip validates JSON-compatible metadata and all lyric line fields.
    final json = jsonDecode(jsonEncode(value)) as Map<String, dynamic>;
    return LyricDocument.fromJson(json);
  }
}
