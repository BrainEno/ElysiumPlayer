import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../core/diagnostics/app_diagnostics.dart';
import '../core/diagnostics/diagnostics_report.dart';
import '../features/player/domain/repositories/local_media_library_repository.dart';
import '../features/player/domain/models/ktv_recording_session.dart';
import '../features/player/domain/services/audio_peak_analysis.dart';
import '../features/player/domain/services/ktv_microphone_service.dart';
import '../features/player/domain/services/ktv_take_history_store.dart';
import '../features/project/domain/repositories/project_repository.dart';
import '../features/lyrics/domain/online/online_lyric_candidate.dart';
import '../features/lyrics/domain/online/source_health.dart';
import '../features/lyrics/domain/proofreading/auto_proofread_service.dart';
import '../features/lyrics/domain/proofreading/proofread_outcome_journal.dart';
import '../features/transcription/domain/models/transcription_models.dart';
import '../features/transcription/domain/services/asr_runtime_manager.dart';
import '../features/transcription/domain/services/transcription_settings_store.dart';

/// Diagnostics live next to the rest of the app's support data, in their own
/// folder so "clear diagnostics" can never touch user content.
AppDiagnostics createAppDiagnostics() => AppDiagnostics(
  directory: () async {
    final support = await getApplicationSupportDirectory();
    return Directory('${support.path}${Platform.pathSeparator}diagnostics');
  },
);

/// Feature sections of the diagnostics report.
///
/// Each one reports state and counts only. Project names, song titles,
/// lyrics and audio never enter the report; paths are reduced by the
/// redactor (`~` instead of the home directory).
void registerAppDiagnosticsSections(
  AppDiagnostics diagnostics, {
  required TranscriptionSettingsStore settingsStore,
  required AsrRuntimeManager runtimeManager,
  required KtvMicrophoneService microphoneService,
  required ProjectRepository projectRepository,
  required LocalMediaLibraryRepository libraryRepository,
  OnlineLyricDiagnostics? onlineLyricDiagnostics,
  KtvTakeHistoryStore? ktvTakeHistoryStore,
}) {
  diagnostics
    ..registerSection(
      DiagnosticsSection(
        id: 'asr',
        title: '本地识别运行环境',
        // Inspecting checks files and may hash a model; give it time.
        timeout: const Duration(seconds: 20),
        collect: () => collectAsrDiagnostics(
          settingsStore: settingsStore,
          runtimeManager: runtimeManager,
        ),
      ),
    )
    ..registerSection(
      DiagnosticsSection(
        id: 'ktv',
        title: 'KTV 麦克风',
        collect: () async => collectKtvMicrophoneDiagnostics(microphoneService),
      ),
    );
  final takeHistory = ktvTakeHistoryStore;
  if (takeHistory != null) {
    diagnostics.registerSection(
      DiagnosticsSection(
        id: 'ktv_export_peaks',
        title: 'KTV 导出峰值',
        timeout: const Duration(seconds: 15),
        collect: () => collectKtvExportPeakDiagnostics(
          projectRepository: projectRepository,
          takeHistory: takeHistory,
        ),
      ),
    );
  }
  diagnostics..registerSection(
    DiagnosticsSection(
      id: 'library',
      title: '资料库规模',
      collect: () => collectLibraryDiagnostics(
        projectRepository: projectRepository,
        libraryRepository: libraryRepository,
      ),
    ),
  );
  final online = onlineLyricDiagnostics;
  if (online != null) {
    diagnostics
      ..registerSection(
        DiagnosticsSection(
          id: 'online_lyrics',
          title: '联网歌词源自检',
          collect: () => collectOnlineSourceDiagnostics(online),
        ),
      )
      ..registerSection(
        DiagnosticsSection(
          id: 'proofread_outcomes',
          title: '一键校对落点',
          collect: () => collectProofreadOutcomeDiagnostics(online),
        ),
      );
  }
}

Future<Map<String, Object?>> collectAsrDiagnostics({
  required TranscriptionSettingsStore settingsStore,
  required AsrRuntimeManager runtimeManager,
}) async {
  final config = await settingsStore.load();
  if (config == null) {
    return {'configured': false, 'installing': runtimeManager.isInstalling};
  }
  final status = await runtimeManager.inspect(config);
  final hardware = status.profile.hardware;
  return {
    'configured': true,
    'mode': config.mode.name,
    'profile': status.profile.profile.name,
    'profileLabel': status.profile.label,
    'language': config.language,
    'engineOrder': config.engineOrder.name,
    'decodingProfile': config.whisperDecodingProfile.id,
    'vocalSeparation': config.vocalSeparation.name,
    'vocalSeparationProvider': config.vocalSeparationProvider.name,
    'vocalGapFill': config.vocalGapFill.name,
    'qwenDevice': config.qwenDevice,
    'qwenDtype': config.qwenDtype,
    'ready': status.isReady,
    'baselineReady': status.isBaselineReady,
    'installing': runtimeManager.isInstalling,
    'managedRoot': status.managedRoot,
    'hardware': {
      'os': hardware.operatingSystem,
      'arch': hardware.architecture,
      if (hardware.cpuName != null) 'cpu': hardware.cpuName,
      if (hardware.gpuName != null) 'gpu': hardware.gpuName,
      if (hardware.gpuMemoryMb != null) 'gpuMemoryMb': hardware.gpuMemoryMb,
      if (hardware.systemMemoryMb != null)
        'systemMemoryMb': hardware.systemMemoryMb,
    },
    'components': [
      for (final component in status.components)
        {
          'component': component.component.name,
          'state': component.state.name,
          if (component.detail.trim().isNotEmpty) 'detail': component.detail,
        },
    ],
  };
}

Map<String, Object?> collectKtvMicrophoneDiagnostics(
  KtvMicrophoneService microphoneService,
) {
  final state = microphoneService.currentState;
  final selected = state.selectedInputDevice;
  return {
    'inputDevices': state.inputDevices.length,
    // The device label helps tell a USB interface from a built-in mic;
    // the platform id is an opaque handle and is left out.
    'selectedDevice':
        selected?.label ?? (state.inputDevices.isEmpty ? null : '系统默认'),
    'monitoring': state.isMonitoring,
    'permissionDenied': state.permissionDenied,
    'micGain': double.parse(state.micGain.toStringAsFixed(2)),
    'monitorDelayMs': state.monitorDelay.inMilliseconds,
    'engineLatencyMs': state.engineLatency?.inMilliseconds,
    if (state.error != null) 'error': state.error,
  };
}

Future<Map<String, Object?>> collectLibraryDiagnostics({
  required ProjectRepository projectRepository,
  required LocalMediaLibraryRepository libraryRepository,
}) async {
  final projects = await projectRepository.getAllProjects();
  final entries = await libraryRepository.getAll();
  final roots = await libraryRepository.getRoots();
  return {
    'projects': projects.length,
    'libraryEntries': entries.length,
    'libraryRoots': roots.length,
  };
}

/// Source self-check evidence (round 69): the last probe per source plus
/// availability over the saved history. Counts, latency and short failure
/// reasons only — the probe query is fixed public metadata.
Future<Map<String, Object?>> collectOnlineSourceDiagnostics(
  OnlineLyricDiagnostics diagnostics,
) async {
  final snapshots = await diagnostics.loadSnapshots();
  final latest = snapshots.isEmpty ? null : snapshots.first;
  return {
    'probeRuns': snapshots.length,
    if (latest != null) 'lastProbeAtUtc': latest.checkedAtUtc.toIso8601String(),
    'sources': [
      for (final kind in OnlineLyricSourceKind.values)
        _sourceHealthRow(kind, latest, snapshots),
    ],
  };
}

Map<String, Object?> _sourceHealthRow(
  OnlineLyricSourceKind kind,
  SourceHealthSnapshot? latest,
  List<SourceHealthSnapshot> snapshots,
) {
  final trend = SourceHealthTrend.fromSnapshots(kind, snapshots);
  final result = latest?.resultOf(kind);
  return {
    'kind': kind.name,
    if (result != null) 'ok': result.ok,
    if (result != null) 'latencyMs': result.latency.inMilliseconds,
    if (result != null) 'candidateCount': result.candidateCount,
    if (result != null && result.failure != null) 'failure': result.failure,
    if (trend.availability != null)
      'availability': double.parse(trend.availability!.toStringAsFixed(3)),
  };
}

/// 一键校对 landing evidence (round 69): the distribution the judgment
/// plan asks for before tuning its thresholds. Numbers and state names
/// only, never song metadata.
Future<Map<String, Object?>> collectProofreadOutcomeDiagnostics(
  OnlineLyricDiagnostics diagnostics,
) async {
  final records = await diagnostics.loadOutcomes();
  final stats = ProofreadOutcomeStats.fromRecords(records);
  return {
    'totalRuns': stats.totalRuns,
    'landings': {
      for (final landing in ProofreadRunLanding.values)
        if ((stats.landings[landing] ?? 0) > 0)
          landing.name: stats.landings[landing],
    },
    'statuses': {
      for (final status in AutoProofreadLyricStatus.values)
        if ((stats.statuses[status] ?? 0) > 0)
          status.name: stats.statuses[status],
    },
    'correctedLines': stats.correctedLines,
    'insertedLines': stats.insertedLines,
    'verifiedLines': stats.verifiedLines,
    'cleanedLines': stats.cleanedLines,
    'uncertainLines': stats.uncertainLines,
    'greyAccepted': stats.greyAccepted,
    'greyDropped': stats.greyDropped,
    'runsWithSourceFailures': stats.runsWithSourceFailures,
  };
}

/// KTV export-peak evidence (round 70): how rendered mixes land against
/// their peak budget. Counts and dB numbers only — never take names,
/// paths, lyrics or audio.
Future<Map<String, Object?>> collectKtvExportPeakDiagnostics({
  required ProjectRepository projectRepository,
  required KtvTakeHistoryStore takeHistory,
}) async {
  final projects = await projectRepository.getAllProjects();
  var exportedTakes = 0;
  var unmeasuredTakes = 0;
  var clippedTakes = 0;
  var worstPeakDb = 0.0;
  double? worstPeak;
  final verdicts = <String, int>{};
  final policies = <String, int>{};
  for (final project in projects) {
    final List<KtvRecordingSession> takes;
    try {
      takes = await takeHistory.listProject(project);
    } on Object {
      // One unreadable project never blocks the rest of the evidence.
      continue;
    }
    for (final take in takes) {
      final stats = take.mixPeakStats;
      if (stats == null) continue;
      exportedTakes += 1;
      verdicts[stats.verdict.name] = (verdicts[stats.verdict.name] ?? 0) + 1;
      if (stats.verdict == MixPeakVerdict.unmeasured) unmeasuredTakes += 1;
      if (stats.clippedSamples > 0) clippedTakes += 1;
      if (stats.measuredFrames > 0) {
        final peakDb = MixPeakStats.toDbfs(stats.interSamplePeak);
        if (worstPeak == null || peakDb < worstPeak) {
          worstPeak = peakDb;
          worstPeakDb = peakDb;
        }
      }
      final policy = take.mixPolicy;
      final label = policy?.describe() ?? '未记录';
      policies[label] = (policies[label] ?? 0) + 1;
    }
  }
  return {
    'exportedTakes': exportedTakes,
    'unmeasuredTakes': unmeasuredTakes,
    'clippedTakes': clippedTakes,
    if (worstPeak != null)
      'worstInterSamplePeakDbfs': double.parse(worstPeakDb.toStringAsFixed(2)),
    'verdicts': verdicts,
    'policies': policies,
  };
}
