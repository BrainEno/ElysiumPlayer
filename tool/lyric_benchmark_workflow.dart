/// Reproducible three-stage lyric recognition, proofreading, and live MCP
/// round-trip benchmark CLI.
///
/// Usage:
///   dart run tool/lyric_benchmark_workflow.dart eval-song \
///     --audio `<path>` --ref `<path>` [--title `<t>`] [--artist `<a>`] \
///     [--language `<lang>`] [--settings `<transcription_settings.json>`] \
///     [--reuse-asr `<lyric_document.json>`] [--out `<dir>`] [--skip-asr]
///
///   dart run tool/lyric_benchmark_workflow.dart summarize \
///     --dir `<out_dir>` [--markdown `<report.md>`]
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:lyric_forge_ktv/core/mcp/mcp_server.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/local_lyric_file_import_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_matcher.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_query.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/agent_adjudication_tools.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/lyric_tokenizer.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/one_click_proofread_use_case.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_proposal.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_audition_window_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_draft_health_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_timeline_validator.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/reference_lyric_text_parser.dart';
import 'package:lyric_forge_ktv/features/project/data/repositories/memory_project_repository.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/high_quality_transcription_service.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/qwen3_asr_native_transcription_service.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/whisper_cpp_transcription_service.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/whisper_spoken_language_detector.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/spoken_language.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_models.dart';

const _tokenizer = LyricTokenizer();
const _maxEditCells = 12000000;

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    _printUsage();
    exitCode = 64;
    return;
  }
  final command = args.first;
  final flags = _parseFlags(args.sublist(1));
  switch (command) {
    case 'eval-song':
      await _evalSong(flags);
    case 'summarize':
      await _summarize(flags);
    default:
      stderr.writeln('Unknown subcommand: $command');
      _printUsage();
      exitCode = 64;
  }
}

void _printUsage() {
  stdout.writeln(
    'Usage:\n'
    '  dart run tool/lyric_benchmark_workflow.dart eval-song '
    '--audio <path> --ref <path> [--title <t>] [--artist <a>] '
    '[--language <lang>] [--settings <json>] [--reuse-asr <json>] '
    '[--out <dir>]\n'
    '  dart run tool/lyric_benchmark_workflow.dart summarize '
    '--dir <out_dir> [--markdown <report.md>]',
  );
}

Map<String, String> _parseFlags(List<String> args) {
  final flags = <String, String>{};
  for (var i = 0; i < args.length; i++) {
    final token = args[i];
    if (!token.startsWith('--')) continue;
    final key = token.substring(2);
    if (i + 1 < args.length && !args[i + 1].startsWith('--')) {
      flags[key] = args[++i];
    } else {
      flags[key] = 'true';
    }
  }
  return flags;
}

Future<void> _evalSong(Map<String, String> flags) async {
  final audioPath = flags['audio'];
  final refPath = flags['ref'];
  if (audioPath == null || refPath == null) {
    stderr.writeln('Missing required --audio or --ref');
    exitCode = 64;
    return;
  }
  final audioFile = File(audioPath);
  final refFile = File(refPath);
  if (!await audioFile.exists()) {
    stderr.writeln('Audio file not found: $audioPath');
    exitCode = 66;
    return;
  }
  if (!await refFile.exists()) {
    stderr.writeln('Reference lyric file not found: $refPath');
    exitCode = 66;
    return;
  }

  final fileName = audioFile.uri.pathSegments.last;
  final defaultTitle = fileName.replaceFirst(RegExp(r'\.[^.]+$'), '');
  final title = flags['title'] ?? defaultTitle;
  final artist = flags['artist'] ?? '';
  final language = flags['language'] ?? 'en';
  final slug = _slug(title);
  final outDir = Directory(flags['out'] ?? 'benchmark_out');
  await outDir.create(recursive: true);
  final songDir = Directory('${outDir.path}${Platform.pathSeparator}$slug');
  await songDir.create(recursive: true);

  final audioBytes = await audioFile.readAsBytes();
  final audioSha256 = sha256.convert(audioBytes).toString();
  final refText = await refFile.readAsString();
  final parser = ReferenceLyricTextParser(LocalLyricFileImportService());
  final parsedRef = parser.parsePasted(refText, title: title, artist: artist);
  final refPlain = parsedRef.lines.map((l) => l.text).join('\n');

  final stopwatch = Stopwatch()..start();
  LyricDocument rawDoc;
  Duration? audioDuration;
  String asrSource = 'fresh';
  int asrElapsedMs = 0;

  final reusePath = flags['reuse-asr'];
  if (reusePath != null) {
    final jsonMap =
        jsonDecode(await File(reusePath).readAsString())
            as Map<String, dynamic>;
    rawDoc = LyricDocument.fromJson(jsonMap);
    asrSource = 'reused:$reusePath';
  } else {
    final settingsPath = flags['settings'];
    if (settingsPath == null || !await File(settingsPath).exists()) {
      stderr.writeln('Missing valid --settings <transcription_settings.json>');
      exitCode = 66;
      return;
    }
    final settingsJson =
        jsonDecode(await File(settingsPath).readAsString())
            as Map<String, dynamic>;
    var config = TranscriptionConfig.fromJson(settingsJson);
    if (language.isNotEmpty) {
      config = config.copyWith(language: language);
    }
    audioDuration = await _probeDuration(config.ffmpegExecutable, audioPath);
    final asrDir = Directory('${songDir.path}${Platform.pathSeparator}asr');
    await asrDir.create(recursive: true);
    final asrWatch = Stopwatch()..start();
    final hints = RecognitionHints(songTitle: title, artist: artist);
    if (SpokenLanguagePolicy.isAuto(config.language) &&
        config.isWhisperConfigured) {
      stdout.writeln(
        '[language-probe] Detecting sung language from vocal windows...',
      );
      final detector = WhisperSpokenLanguageDetector();
      final resolution = await detector.detect(
        TranscriptionRequest(
          inputAudioPath: audioPath,
          outputDirectory: asrDir.path,
          config: config,
          recognitionHints: hints,
        ),
      );
      if (resolution.source != SpokenLanguageSource.unresolved &&
          !SpokenLanguagePolicy.isAuto(resolution.language)) {
        stdout.writeln(
          '[language-probe] Resolved language: ${resolution.language} '
          '(source=${resolution.source.name}, '
          'probes=${resolution.probes.length})',
        );
        config = config.copyWith(language: resolution.language);
      } else {
        stdout.writeln(
          '[language-probe] Unresolved (${resolution.source.name}); '
          'keeping language=${config.language}',
        );
      }
    }
    final service = HighQualityTranscriptionService(
      primary: Qwen3AsrNativeTranscriptionService(),
      fallback: WhisperCppTranscriptionService(),
    );
    final sub = service.progressStream.listen((p) {
      stdout.writeln(
        '[${p.stage.name} ${(p.progress * 100).toStringAsFixed(0)}%] ${p.message}',
      );
    });
    try {
      final result = await service.transcribe(
        TranscriptionRequest(
          inputAudioPath: audioPath,
          outputDirectory: asrDir.path,
          config: config,
          recognitionHints: hints,
        ),
      );
      rawDoc = result.lyrics;
      asrElapsedMs = asrWatch.elapsedMilliseconds;
    } finally {
      await sub.cancel();
      await service.dispose();
    }
    await File(
      '${songDir.path}${Platform.pathSeparator}raw_asr.json',
    ).writeAsString(
      const JsonEncoder.withIndent('  ').convert(rawDoc.toJson()),
    );
  }

  if (audioDuration == null && flags['settings'] != null) {
    final settingsFile = File(flags['settings']!);
    if (await settingsFile.exists()) {
      final settingsJson =
          jsonDecode(await settingsFile.readAsString()) as Map<String, dynamic>;
      final ffmpeg = settingsJson['ffmpegExecutable']?.toString() ?? 'ffmpeg';
      audioDuration = await _probeDuration(ffmpeg, audioPath);
    }
  }
  if (audioDuration == null && rawDoc.lines.isNotEmpty) {
    audioDuration = rawDoc.lines.last.endTime;
  }

  // Stage 1: Raw ASR metrics.
  final rawMetrics = _evaluateDocument(
    doc: rawDoc,
    referenceText: refPlain,
    audioDuration: audioDuration,
  );

  // Stage 2: One-Click Proofread metrics.
  final matcher = OnlineLyricMatcher(parser: parser);
  final candidate = OnlineLyricCandidate(
    source: OnlineLyricSourceKind.lrclib,
    sourceId: 'benchmark-ref',
    title: title,
    artist: artist,
    duration: audioDuration,
    lyricText: refText,
  );
  final query = OnlineLyricQuery(
    title: title,
    artist: artist,
    duration: audioDuration,
  );
  final match = matcher.evaluate(
    draft: rawDoc,
    candidate: candidate,
    query: query,
  );
  final pass = const OneClickProofreadUseCase().build(
    draft: rawDoc,
    reference: match,
    audioDuration: audioDuration,
    highConfidenceOnly: match != null && !match.accepted,
    appliedAt: DateTime.now().toUtc(),
  );
  final proofreadMetrics = _evaluateDocument(
    doc: pass.document,
    referenceText: refPlain,
    audioDuration: audioDuration,
  );

  // Stage 3: Live loopback MCP round-trip verification.
  final mcpResult = await _runMcpRoundTrip(
    title: title,
    artist: artist,
    audioPath: audioPath,
    audioDuration: audioDuration,
    rawDoc: rawDoc,
    refText: refText,
    matcher: matcher,
  );
  final mcpDoc = mcpResult.finalDocument;
  final mcpMetrics = _evaluateDocument(
    doc: mcpDoc,
    referenceText: refPlain,
    audioDuration: audioDuration,
  );

  stopwatch.stop();
  final report = <String, dynamic>{
    'schemaVersion': 1,
    'title': title,
    'artist': artist,
    'language': language,
    'audioPath': audioPath,
    'audioSha256': audioSha256,
    'audioDurationMs': audioDuration?.inMilliseconds,
    'asrSource': asrSource,
    'asrElapsedMs': asrElapsedMs,
    'totalElapsedMs': stopwatch.elapsedMilliseconds,
    'referenceLineCount': parsedRef.lines.length,
    'referenceTimed': parsedRef.timed,
    'referenceMatch': match == null
        ? null
        : <String, dynamic>{
            'accepted': match.accepted,
            'draftCoverage': _round4(match.draftCoverage),
            'referenceCoverage': _round4(match.referenceCoverage),
            'timingDropped': match.timingDropped,
          },
    'stages': <String, dynamic>{
      'rawAsr': rawMetrics,
      'oneClickProofread': <String, dynamic>{
        ...proofreadMetrics,
        'correctedLines': pass.correctedLines,
        'insertedLines': pass.insertedLines,
        'removedLines': pass.removedLines,
        'timelineFixes': pass.timelineFixes,
        'uncertainLines': pass.uncertainLines,
      },
      'mcpAutoProofread': <String, dynamic>{
        ...mcpMetrics,
        'roundTripOk': mcpResult.ok,
        'toolCount': mcpResult.toolCount,
        'hasBackup': mcpResult.hasBackup,
        'hasProvenance': mcpResult.hasProvenance,
        'timelineIssueCount': mcpResult.timelineIssueCount,
      },
    },
  };

  final outFile = File(
    '${songDir.path}${Platform.pathSeparator}$slug.benchmark.json',
  );
  await outFile.writeAsString(
    const JsonEncoder.withIndent('  ').convert(report),
  );
  stdout.writeln(
    'DONE $title | Raw CER=${_pct(rawMetrics['cerFolded'])} WER=${_pct(rawMetrics['wer'])} '
    '| Proofread CER=${_pct(proofreadMetrics['cerFolded'])} WER=${_pct(proofreadMetrics['wer'])} '
    '| MCP CER=${_pct(mcpMetrics['cerFolded'])} Issues=${mcpResult.timelineIssueCount} '
    '| Audition=${_pct(mcpMetrics['auditionableRatio'])} '
    '| Report: ${outFile.path}',
  );
}

Future<
  ({
    bool ok,
    int toolCount,
    bool hasBackup,
    bool hasProvenance,
    int timelineIssueCount,
    LyricDocument finalDocument,
  })
>
_runMcpRoundTrip({
  required String title,
  required String artist,
  required String audioPath,
  required Duration? audioDuration,
  required LyricDocument rawDoc,
  required String refText,
  required OnlineLyricMatcher matcher,
}) async {
  final repo = MemoryProjectRepository();
  final now = DateTime.now().toUtc();
  final project = ProjectManifest(
    id: 'bench-proj',
    name: title,
    artist: artist.isEmpty ? null : artist,
    createdAt: now,
    updatedAt: now,
    audioAsset: AudioAsset(
      originalPath: audioPath,
      format: 'mp3',
      duration: audioDuration,
    ),
    lyricDocument: rawDoc,
  );
  await repo.restoreProject(project);

  final tools = AgentAdjudicationTools(
    repository: repo,
    search: OnlineLyricSearchService(sources: const []),
    matcher: matcher,
    proofreadApplier: const ProofreadProposalApplier(),
    clock: () => now,
  );
  final handle = await McpServer.start(tools: tools.tools(), port: 0);
  try {
    final init = await _mcpPost(handle, '', {
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
      'params': {'protocolVersion': McpServer.protocolVersion},
    });
    final session = init['sessionId'] as String;
    final listRes = await _mcpPost(handle, session, {
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/list',
    });
    final toolList = (listRes['body']['result']['tools'] as List);
    await _mcpCall(handle, session, 3, 'list_projects', {});
    final draftRes = await _mcpCall(handle, session, 4, 'get_draft', {
      'projectId': 'bench-proj',
    });
    final rev = draftRes['revision'] as int;
    await _mcpCall(handle, session, 5, 'evaluate_reference_lyrics', {
      'projectId': 'bench-proj',
      'referenceText': refText,
      'title': title,
      'artist': artist,
      'source': 'benchmark-web',
    });
    final autoRes =
        await _mcpCall(handle, session, 6, 'auto_proofread_project', {
          'projectId': 'bench-proj',
          'actor': 'mcp:benchmark-opencode',
          'expectedRevision': rev,
          'referenceText': refText,
          'allowLowCoverageReplace': true,
        });
    final after = await repo.getProjectById('bench-proj');
    final finalDoc = after?.lyricDocument ?? rawDoc;
    final hasBackup = finalDoc.metadata.containsKey('referenceAlignmentBackup');
    final hasProv = finalDoc.metadata.containsKey(
      kProofreadProposalProvenanceKey,
    );
    final issues = (autoRes['timelineIssueCount'] as int?) ?? -1;
    return (
      ok: autoRes['projectId'] == 'bench-proj',
      toolCount: toolList.length,
      hasBackup: hasBackup,
      hasProvenance: hasProv,
      timelineIssueCount: issues,
      finalDocument: finalDoc,
    );
  } finally {
    await handle.close();
  }
}

Future<Map<String, dynamic>> _mcpCall(
  McpServerHandle handle,
  String session,
  int id,
  String name,
  Map<String, dynamic> arguments,
) async {
  final res = await _mcpPost(handle, session, {
    'jsonrpc': '2.0',
    'id': id,
    'method': 'tools/call',
    'params': {'name': name, 'arguments': arguments},
  });
  final result = res['body']['result'] as Map<String, dynamic>;
  if (result['isError'] == true) {
    throw StateError('MCP tool $name failed: ${result['content']}');
  }
  final text = ((result['content'] as List).first as Map)['text'] as String;
  return jsonDecode(text) as Map<String, dynamic>;
}

Future<Map<String, dynamic>> _mcpPost(
  McpServerHandle handle,
  String sessionId,
  Map<String, dynamic> body,
) async {
  final client = HttpClient();
  try {
    final request = await client.postUrl(handle.endpoint);
    request.headers.set('Authorization', 'Bearer ${handle.token}');
    if (sessionId.isNotEmpty) {
      request.headers.set('Mcp-Session-Id', sessionId);
    }
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(body));
    final response = await request.close();
    final text = await response.transform(utf8.decoder).join();
    return {
      'status': response.statusCode,
      'sessionId': response.headers.value('mcp-session-id') ?? sessionId,
      'body': text.isEmpty ? <String, dynamic>{} : jsonDecode(text),
    };
  } finally {
    client.close(force: true);
  }
}

Map<String, dynamic> _evaluateDocument({
  required LyricDocument doc,
  required String referenceText,
  required Duration? audioDuration,
}) {
  final hypText = doc.lines.map((l) => l.text).join('\n');
  final refTokens = _tokenizer.tokenize(referenceText);
  final hypTokens = _tokenizer.tokenize(hypText);
  final refChars = refTokens.join().runes.toList();
  final hypChars = hypTokens.join().runes.toList();
  final tokenEdits = _editDistance(refTokens, hypTokens);
  final charEdits = _editDistance(refChars, hypChars);
  final wer = refTokens.isEmpty ? 0.0 : tokenEdits / refTokens.length;
  final cer = refChars.isEmpty ? 0.0 : charEdits / refChars.length;
  final f1 = _tokenF1(refTokens, hypTokens);

  final health = const LyricDraftHealthService().analyze(doc);
  final validation = const LyricTimelineValidator().validate(
    lines: doc.lines,
    audioDuration: audioDuration,
    globalOffset: doc.globalOffset ?? Duration.zero,
  );
  const windowSvc = LyricAuditionWindowService();
  var auditionable = 0;
  for (final line in doc.lines) {
    final win = windowSvc.calculate(
      lineStart: line.startTime,
      lineEnd: line.endTime,
      globalOffset: doc.globalOffset ?? Duration.zero,
      audioDuration: audioDuration,
    );
    if (win.canAudition) auditionable++;
  }
  final auditionRatio = doc.lines.isEmpty
      ? 1.0
      : auditionable / doc.lines.length;

  return <String, dynamic>{
    'lineCount': doc.lines.length,
    'refTokenCount': refTokens.length,
    'hypTokenCount': hypTokens.length,
    'cerFolded': _round4(cer),
    'wer': _round4(wer),
    'tokenF1': _round4(f1),
    'captionRows': health.captionRows,
    'loopRows': health.loopRows,
    'timelineIssues': validation.issues.length,
    'auditionableRatio': _round4(auditionRatio),
  };
}

double _tokenF1(List<String> ref, List<String> hyp) {
  if (ref.isEmpty && hyp.isEmpty) return 1.0;
  if (ref.isEmpty || hyp.isEmpty) return 0.0;
  final counts = <String, int>{};
  for (final token in ref) {
    counts[token] = (counts[token] ?? 0) + 1;
  }
  var overlap = 0;
  for (final token in hyp) {
    final left = counts[token] ?? 0;
    if (left > 0) {
      overlap++;
      counts[token] = left - 1;
    }
  }
  final precision = overlap / hyp.length;
  final recall = overlap / ref.length;
  if (precision + recall == 0) return 0.0;
  return 2 * precision * recall / (precision + recall);
}

int _editDistance<T>(List<T> a, List<T> b) {
  final n = a.length;
  final m = b.length;
  if ((n + 1) * (m + 1) > _maxEditCells) {
    throw StateError('Sequence too large for edit distance ($n x $m)');
  }
  var prev = Int32List.fromList(List.generate(m + 1, (i) => i));
  var curr = Int32List(m + 1);
  for (var i = 1; i <= n; i++) {
    curr[0] = i;
    for (var j = 1; j <= m; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      var best = prev[j - 1] + cost;
      final del = prev[j] + 1;
      final ins = curr[j - 1] + 1;
      if (del < best) best = del;
      if (ins < best) best = ins;
      curr[j] = best;
    }
    final tmp = prev;
    prev = curr;
    curr = tmp;
  }
  return prev[m];
}

Future<Duration?> _probeDuration(String ffmpeg, String audioPath) async {
  try {
    final ffprobe = ffmpeg.toLowerCase().endsWith('ffmpeg.exe')
        ? '${ffmpeg.substring(0, ffmpeg.length - 10)}ffprobe.exe'
        : 'ffprobe';
    final res = await Process.run(ffprobe, [
      '-v',
      'error',
      '-show_entries',
      'format=duration',
      '-of',
      'default=noprint_wrappers=1:nokey=1',
      audioPath,
    ]);
    if (res.exitCode != 0) return null;
    final seconds = double.tryParse(res.stdout.toString().trim());
    if (seconds == null || seconds <= 0) return null;
    return Duration(milliseconds: (seconds * 1000).round());
  } catch (_) {
    return null;
  }
}

Future<void> _summarize(Map<String, String> flags) async {
  final dirPath = flags['dir'];
  if (dirPath == null) {
    stderr.writeln('Missing --dir');
    exitCode = 64;
    return;
  }
  final dir = Directory(dirPath);
  if (!await dir.exists()) {
    stderr.writeln('Directory not found: $dirPath');
    exitCode = 66;
    return;
  }
  final files =
      dir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.benchmark.json'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  final buf = StringBuffer()
    ..writeln('# LyricForgeKTV Benchmark Summary')
    ..writeln()
    ..writeln(
      '| Song | Raw CER | Raw WER | Raw F1 | Proofread CER | Proofread WER | MCP CER | MCP WER | MCP F1 | Timeline Issues (Raw → MCP) | Auditionable % | ASR Time |',
    )
    ..writeln(
      '| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :---: | ---: | ---: |',
    );
  for (final file in files) {
    final data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    final stages = data['stages'] as Map<String, dynamic>;
    final raw = stages['rawAsr'] as Map<String, dynamic>;
    final pr = stages['oneClickProofread'] as Map<String, dynamic>;
    final mcp = stages['mcpAutoProofread'] as Map<String, dynamic>;
    final sec = ((data['asrElapsedMs'] as num? ?? 0) / 1000).toStringAsFixed(1);
    buf.writeln(
      '| ${data['title']} '
      '| ${_pct(raw['cerFolded'])} '
      '| ${_pct(raw['wer'])} '
      '| ${_pct(raw['tokenF1'])} '
      '| ${_pct(pr['cerFolded'])} '
      '| ${_pct(pr['wer'])} '
      '| ${_pct(mcp['cerFolded'])} '
      '| ${_pct(mcp['wer'])} '
      '| ${_pct(mcp['tokenF1'])} '
      '| ${raw['timelineIssues']} → ${mcp['timelineIssueCount']} '
      '| ${_pct(mcp['auditionableRatio'])} '
      '| ${sec}s |',
    );
  }
  final markdown = buf.toString();
  stdout.write(markdown);
  final outMd = flags['markdown'];
  if (outMd != null) {
    await File(outMd).writeAsString(markdown);
  }
}

String _slug(String input) => input
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
    .replaceAll(RegExp(r'^_+|_+$'), '');

double _round4(double value) => (value * 10000).round() / 10000;

String _pct(dynamic value) {
  if (value is! num) return 'n/a';
  return '${(value * 100).toStringAsFixed(1)}%';
}
