import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/mix_headroom_policy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/audio_preview_state.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/ktv_recording_session.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_peak_analysis.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_preview_service.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/ktv_recording_service.dart';
import 'package:lyric_forge_ktv/features/player/presentation/widgets/ktv_take_result_sheet.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/project_manifest.dart';

void main() {
  const stemPath = '/recordings/take-1/voice.wav';
  const mixPath = '/recordings/take-1/mix.wav';

  late _FakePreviewService preview;
  late List<String> log;

  setUp(() {
    log = <String>[];
    preview = _FakePreviewService(log);
  });

  Future<void> pumpSheet(
    WidgetTester tester, {
    KtvRecordingSession? session,
    KtvRecordingService? recordingService,
    PreviewFileProbe? probe,
    Duration? songDuration,
    String? originalTrackPath,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: KtvTakeResultSheet(
            initialSession: session ?? _session(),
            recordingService: recordingService ?? _FakeRecordingService(),
            previewService: preview,
            songDuration: songDuration,
            originalTrackPath: originalTrackPath,
            previewFileExists: probe ?? (path) async => true,
          ),
        ),
      ),
    );
    // One frame for the post-frame load, one turn for the file probe.
    await tester.pump();
    await tester.pump();
  }

  testWidgets('试听通过试听服务加载原始人声，不自己建播放器', (tester) async {
    await pumpSheet(tester);

    expect(preview.loaded, <String>[stemPath]);
    expect(find.text('人声 stem（00:12）'), findsOneWidget);
    expect(find.text('播放原始人声'), findsOneWidget);
  });

  testWidgets('有混音成品时默认试听混音，切回原始人声会重新加载', (tester) async {
    await pumpSheet(tester, session: _session(mixedOutputPath: mixPath));

    expect(preview.loaded, <String>[mixPath]);
    expect(find.text('播放混音成品'), findsOneWidget);

    await tester.tap(find.text('原始人声'));
    await tester.pump();
    await tester.pump();

    expect(preview.loaded, <String>[mixPath, stemPath]);
    expect(find.text('播放原始人声'), findsOneWidget);
  });

  testWidgets('播放与暂停按钮驱动试听服务，并跟随服务状态', (tester) async {
    await pumpSheet(tester);

    await tester.tap(find.text('播放原始人声'));
    await tester.pump();
    expect(log, contains('play'));

    preview.emit(const AudioPreviewState.idle().copyWith(isPlaying: true));
    await tester.pump();
    expect(find.text('暂停原始人声'), findsOneWidget);

    await tester.tap(find.text('暂停原始人声'));
    await tester.pump();
    expect(log, contains('pause'));
  });

  testWidgets('文件不存在时说明原因且不调用试听服务', (tester) async {
    await pumpSheet(tester, probe: (path) async => false);

    expect(preview.loaded, isEmpty);
    expect(find.text('原始人声文件不存在或不可用'), findsOneWidget);
  });

  testWidgets('导出混音后自动切到混音成品', (tester) async {
    final recordingService = _FakeRecordingService(
      exported: _session(mixedOutputPath: mixPath),
    );
    await pumpSheet(tester, recordingService: recordingService);

    await tester.ensureVisible(find.text('导出 WAV 混音'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导出 WAV 混音'));
    await tester.pump();
    await tester.pump();
    await tester.pump();

    expect(recordingService.exportCount, 1);
    expect(preview.loaded, <String>[stemPath, mixPath]);
    expect(find.text('重新导出混音'), findsOneWidget);
  });

  testWidgets('关闭试听面板时停止试听', (tester) async {
    await pumpSheet(tester);

    await tester.pumpWidget(const SizedBox());

    expect(log, contains('stop'));
  });

  testWidgets('导出完成后显示峰值判语与链来源', (tester) async {
    final stats = const MixPeakStats(
      verdict: MixPeakVerdict.overBudget,
      samplePeak: 1.0,
      interSamplePeak: 1.0,
      rms: 0.5,
      clippedSamples: 12,
      longestClipRun: 3,
      measuredFrames: 48000,
    );
    await pumpSheet(
      tester,
      session: _session(
        mixedOutputPath: mixPath,
        mixPeakStats: stats,
        mixPolicy: MixHeadroomPolicy.legacy,
      ),
    );

    expect(find.textContaining('削波 12 点'), findsOneWidget);
    expect(find.textContaining('不限幅（旧链）'), findsOneWidget);
  });

  testWidgets('老 take 打开即补测，判语出现且音频不被重导', (tester) async {
    final measured = _session(mixedOutputPath: mixPath).copyWith(
      mixPeakStats: const MixPeakStats(
        verdict: MixPeakVerdict.withinBudget,
        samplePeak: 0.7,
        interSamplePeak: 0.71,
        rms: 0.3,
        clippedSamples: 0,
        longestClipRun: 0,
        measuredFrames: 48000,
      ),
      mixPolicy: MixHeadroomPolicy.defaultPolicy,
    );
    final service = _FakeRecordingService(remeasured: measured);
    await pumpSheet(
      tester,
      session: _session(mixedOutputPath: mixPath),
      recordingService: service,
    );
    await tester.pump();

    expect(find.textContaining('无削波'), findsOneWidget);
    expect(find.textContaining('限幅 -1.0 dB'), findsOneWidget);
    expect(service.exportCount, 0);
  });

  testWidgets('导出保护可切换并记入偏好', (tester) async {
    final service = _FakeRecordingService();
    await pumpSheet(tester, recordingService: service);

    expect(find.textContaining('稳妥（限幅 −1 dB）'), findsOneWidget);
    await tester.ensureVisible(find.text('旧链（不限幅）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('旧链（不限幅）'));
    await tester.pump();

    expect(service.savedPolicies, [MixHeadroomPolicy.legacy]);
  });

  testWidgets('未唱完歌曲时可选择仅保留已唱片段或用原唱填充未唱部分', (tester) async {
    final service = _FakeRecordingService(
      exported: _session(mixedOutputPath: mixPath),
    );
    await pumpSheet(
      tester,
      session: _session(duration: const Duration(seconds: 45)),
      recordingService: service,
      songDuration: const Duration(minutes: 3),
      originalTrackPath: '/projects/project-1/original.mp3',
    );

    expect(find.textContaining('已录制 00:45 / 歌曲总长 03:00'), findsOneWidget);
    expect(find.byKey(KtvTakeResultSheet.spanModeKey), findsOneWidget);

    await tester.ensureVisible(find.text('用原唱填充未唱部分'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('用原唱填充未唱部分'));
    await tester.pump();

    await tester.ensureVisible(find.text('导出 WAV 混音'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导出 WAV 混音'));
    await tester.pump();
    await tester.pump();
    await tester.pump();

    expect(service.exportCount, 1);
    expect(
      service.lastExportedSession?.mixSpanMode,
      KtvMixSpanMode.fillUnsungWithOriginal,
    );
    expect(
      service.lastExportedSession?.originalTrackPath,
      '/projects/project-1/original.mp3',
    );
  });
}

KtvRecordingSession _session({
  String? mixedOutputPath,
  Duration duration = const Duration(seconds: 12),
  MixPeakStats? mixPeakStats,
  MixHeadroomPolicy? mixPolicy,
}) {
  return KtvRecordingSession(
    id: 'take-1',
    projectId: 'project-1',
    startedAt: DateTime(2026, 11, 3),
    backingSource: AudioSourceType.instrumental,
    backingPath: '/projects/project-1/instrumental.wav',
    startPosition: Duration.zero,
    duration: duration,
    micStemPath: '/recordings/take-1/voice.wav',
    manifestPath: '/recordings/take-1/take.json',
    mixedOutputPath: mixedOutputPath,
    backingVolume: 0.6,
    monitorMicGain: 1.0,
    mixPeakStats: mixPeakStats,
    mixPolicy: mixPolicy,
  );
}

class _FakePreviewService implements AudioPreviewService {
  _FakePreviewService(this.log);

  final List<String> log;
  final List<String> loaded = <String>[];
  final StreamController<AudioPreviewState> _controller =
      StreamController<AudioPreviewState>.broadcast();
  AudioPreviewState _state = const AudioPreviewState.idle();

  void emit(AudioPreviewState state) {
    _state = state;
    _controller.add(state);
  }

  @override
  AudioPreviewState get currentState => _state;

  @override
  Stream<AudioPreviewState> get stateStream => _controller.stream;

  @override
  Future<Duration?> loadFile(String path) async {
    loaded.add(path);
    log.add('load:$path');
    _state = _state.copyWith(isLoaded: true, isPlaying: false);
    return const Duration(seconds: 12);
  }

  @override
  Future<void> play() async => log.add('play');

  @override
  Future<void> pause() async => log.add('pause');

  @override
  Future<void> stop() async => log.add('stop');

  @override
  Future<void> seek(Duration position) async => log.add('seek');

  @override
  Future<void> dispose() async {
    if (!_controller.isClosed) await _controller.close();
  }
}

class _FakeRecordingService implements KtvRecordingService {
  _FakeRecordingService({
    KtvRecordingSession? exported,
    KtvRecordingSession? remeasured,
  }) : _exported = exported,
       _remeasured = remeasured;

  final KtvRecordingSession? _exported;
  final KtvRecordingSession? _remeasured;
  int exportCount = 0;
  KtvRecordingSession? lastExportedSession;
  final List<MixHeadroomPolicy> savedPolicies = [];

  @override
  Future<void> setPreferredExportPolicy(MixHeadroomPolicy policy) async {
    savedPolicies.add(policy);
  }

  @override
  Stream<KtvRecordingState> get stateStream =>
      const Stream<KtvRecordingState>.empty();

  @override
  KtvRecordingState get currentState => const KtvRecordingState();

  @override
  Future<void> startRecording(ProjectManifest project) async {}

  @override
  Future<KtvRecordingSession?> stopRecording() async => null;

  @override
  Future<KtvRecordingSession> exportMix(
    KtvRecordingSession session, {
    double voiceVolume = 1.0,
    double? backingVolume,
    MixHeadroomPolicy policy = MixHeadroomPolicy.defaultPolicy,
  }) async {
    exportCount += 1;
    lastExportedSession = session;
    return _exported ?? session;
  }

  @override
  Future<MixHeadroomPolicy> preferredExportPolicy() async =>
      MixHeadroomPolicy.defaultPolicy;

  @override
  Future<KtvRecordingSession> remeasureMix(KtvRecordingSession session) async =>
      _remeasured ?? session;

  @override
  Future<void> dispose() async {}
}
