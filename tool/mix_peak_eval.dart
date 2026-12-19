// KTV 混音峰值评估门（round 70，P1「把音频质量从断言变成可重复的门」）。
//
// 用法： dart run tool/mix_peak_eval.dart [--ffmpeg /path/to/ffmpeg] [--keep dir]
//
// 对每个合成夹具 × {旧链, 默认限幅链} 真渲染一次，实测输出样点的峰值、
// 削波样点与最长削波段，打印一张表。退出码非零当且仅当：
//   * 默认政策在任一夹具上超出峰值预算（导出防削波失效），或
//   * 应当削波的夹具在旧链下没有削波（夹具或链已失真，回归不再可信）。
//
// 夹具是确定性合成的（Pcm16ToneBuilder），唯一外部参与者是 FFmpeg，
// 渲染的正是应用所发布的混音链。测量本身是纯 Dart（Pcm16WavReader +
// AudioPeakAnalyzer），不经过任何滤波器字符串的猜测。

import 'dart:convert';
import 'dart:io';

import 'package:lyric_forge_ktv/features/player/data/services/export_peak_verifier.dart';
import 'package:lyric_forge_ktv/features/player/data/services/local_ktv_recording_service.dart';
import 'package:lyric_forge_ktv/features/player/data/services/pcm16_tone_builder.dart';
import 'package:lyric_forge_ktv/features/player/data/services/pcm16_wav_reader.dart';
import 'package:lyric_forge_ktv/features/player/domain/models/ktv_recording_session.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/audio_peak_analysis.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/mix_headroom_policy.dart';
import 'package:lyric_forge_ktv/features/player/domain/services/mix_reference_model.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/audio_asset.dart';

Future<void> main(List<String> arguments) async {
  var ffmpeg = 'ffmpeg';
  Directory? keep;
  var jsonOutput = false;
  var analyzeOnly = false;
  String? writeBaseline;
  String? compareBaseline;
  for (var i = 0; i < arguments.length; i++) {
    switch (arguments[i]) {
      case '--ffmpeg':
        ffmpeg = arguments[++i];
      case '--keep':
        keep = Directory(arguments[++i])..createSync(recursive: true);
      case '--json':
        jsonOutput = true;
      case '--analyze-only':
        analyzeOnly = true;
      case '--write-baseline':
        writeBaseline = arguments[++i];
      case '--baseline':
        compareBaseline = arguments[++i];
      case '--help':
        stdout.writeln(
          '用法: dart run tool/mix_peak_eval.dart '
          '[--ffmpeg 路径] [--keep 目录] [--json] [--analyze-only] '
          '[--write-baseline 文件] [--baseline 文件]',
        );
        return;
      default:
        stderr.writeln('未知参数：${arguments[i]}');
        exitCode = 64;
        return;
    }
  }

  if (analyzeOnly) {
    // 没有 FFmpeg 也能跑：解析参考模型直接给出每个夹具的预言，
    // 这是「旧链必削波」论证的纯 Dart 半边，任何机器可复核。
    final predictions = <Map<String, Object?>>[];
    for (final fixture in MixFixtureMatrix.cases()) {
      final predicted = MixReferenceModel.predictedRawPeak(
        fixture.backing,
        fixture.voice,
        backingVolume: fixture.backingVolume,
        voiceVolume: fixture.voiceVolume,
      );
      final clipped = MixReferenceModel.predictedClippedSamples(
        fixture.backing,
        fixture.voice,
        backingVolume: fixture.backingVolume,
        voiceVolume: fixture.voiceVolume,
      );
      predictions.add({
        'fixture': fixture.name,
        'predictedRawPeak': predicted,
        'predictedClippedSamples': clipped,
        'expectsClippingWithoutProtection':
            fixture.expectsClippingWithoutProtection,
      });
    }
    if (jsonOutput) {
      stdout.writeln(
        const JsonEncoder.withIndent('  ').convert(predictions),
      );
    } else {
      for (final row in predictions) {
        stdout.writeln(
          '${row['fixture']}: 预测裸峰 ${row['predictedRawPeak']} '
          '预测削波 ${row['predictedClippedSamples']} 点',
        );
      }
    }
    return;
  }

  final work = keep ?? Directory.systemTemp.createTempSync('mix_peak_eval_');
  final rows = <_EvalRow>[];
  var fixturesSane = true;
  var budgetHolds = true;

  for (final fixture in MixFixtureMatrix.cases()) {
    final caseDir = Directory('${work.path}${Platform.pathSeparator}${fixture.name}')
      ..createSync(recursive: true);
    final backingPath = await Pcm16ToneBuilder.writeWav(
      '${caseDir.path}${Platform.pathSeparator}backing.wav',
      fixture.backing,
    );
    final voicePath = await Pcm16ToneBuilder.writeWav(
      '${caseDir.path}${Platform.pathSeparator}voice.wav',
      fixture.voice,
    );

    for (final policy in <MixHeadroomPolicy>[
      MixHeadroomPolicy.legacy,
      MixHeadroomPolicy.defaultPolicy,
    ]) {
      final outputPath =
          '${caseDir.path}${Platform.pathSeparator}mix-${policy.useLimiter ? 'limited' : 'legacy'}.wav';
      final session = _fixtureSession(
        backingPath: backingPath,
        voicePath: voicePath,
        manifestPath: '${caseDir.path}${Platform.pathSeparator}session.json',
      );
      final args = buildKtvMixFfmpegArguments(
        session,
        outputPath: outputPath,
        voiceVolume: fixture.voiceVolume,
        backingVolume: fixture.backingVolume,
        policy: policy,
      );
      final result = await Process.run(ffmpeg, args, runInShell: false);
      if (result.exitCode != 0) {
        stderr.writeln('FFmpeg 失败（${fixture.name} / ${policy.describe()}）：');
        stderr.writeln(result.stderr);
        exitCode = 2;
        return;
      }
      final read = await Pcm16WavReader.read(outputPath);
      if (!read.ok) {
        stderr.writeln('输出不可测（${fixture.name}）：${read.failure}');
        exitCode = 2;
        return;
      }
      final stats = AudioPeakAnalyzer.analyze(
        read.data!.samples,
        channels: read.data!.channels,
        sampleRate: read.data!.sampleRate,
        ceiling: ExportPeakVerifier.budgetFor(policy),
      ).withExpectedDuration(MixFixtureMatrix.duration);
      final predicted = MixReferenceModel.predictedRawPeak(
        fixture.backing,
        fixture.voice,
        backingVolume: fixture.backingVolume,
        voiceVolume: fixture.voiceVolume,
      );
      rows.add(_EvalRow(
        fixture,
        policy,
        stats,
        predicted ?? double.nan,
      ));

      if (policy.useLimiter &&
          stats.verdict != MixPeakVerdict.withinBudget) {
        budgetHolds = false;
      }
      if (!policy.useLimiter &&
          fixture.expectsClippingWithoutProtection &&
          stats.clippedSamples == 0) {
        fixturesSane = false;
      }
      // 时长损坏同样是导出损坏：atrim/amix 不得偷走或添出时间。
      final drift = stats.durationDelta;
      if (drift != null && drift.abs() > const Duration(milliseconds: 20)) {
        budgetHolds = false;
      }
      // 参考模型与实测的 sanity：无保护链的实测样点峰不应高于解析上界。
      if (predicted != null &&
          !policy.useLimiter &&
          stats.samplePeak > predicted + 0.02) {
        fixturesSane = false;
      }
    }
  }

  if (jsonOutput) {
    stdout.writeln(
      const JsonEncoder.withIndent('  ').convert([
        for (final row in rows) row.toJson(),
      ]),
    );
  } else {
    _printTable(rows);
  }
  final payload = [
    for (final row in rows) row.toJson(),
  ];
  if (writeBaseline != null) {
    File(writeBaseline).writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(payload),
    );
    stdout.writeln('基线已写入：$writeBaseline');
  }
  if (compareBaseline != null) {
    final drift = _compareBaseline(
      File(compareBaseline).readAsStringSync(),
      payload,
    );
    if (drift.isEmpty) {
      stdout.writeln('✓ 与基线一致。');
    } else {
      for (final line in drift) {
        stderr.writeln('基线漂移：$line');
      }
      budgetHolds = false;
    }
  }
  if (!fixturesSane) {
    stderr.writeln('✗ 夹具失真：应当削波的最坏情况在旧链下没有削波。');
  }
  if (!budgetHolds) {
    stderr.writeln('✗ 默认限幅链超出峰值预算，导出防削波不成立。');
  }
  if (fixturesSane && budgetHolds) {
    stdout.writeln('✓ 默认政策守住峰值预算；夹具矩阵与旧链行为一致。');
  }
  if (keep == null) {
    try {
      work.deleteSync(recursive: true);
    } on Object {
      // 临时目录清理失败不影响评估结论。
    }
  } else {
    stdout.writeln('夹具与输出保留在：${work.path}');
  }
  if (!fixturesSane || !budgetHolds) exitCode = 1;
}

/// 与旧基线逐项对照：峰值漂移超过 0.5 dB 或削波计数变化都算回归。
/// 这就是 P1 说的「可重复的门」的持久形态。
List<String> _compareBaseline(
  String baselineJson,
  List<Map<String, Object?>> current,
) {
  final drift = <String>[];
  final List<Object?> baseline;
  try {
    final decoded = jsonDecode(baselineJson);
    if (decoded is! List) return ['基线格式不对'];
    baseline = decoded;
  } on Object catch (error) {
    return ['基线无法解析：$error'];
  }
  if (baseline.length != current.length) {
    return ['用例数量不同：基线 ${baseline.length} vs 当前 ${current.length}'];
  }
  for (var i = 0; i < current.length; i++) {
    final before = baseline[i] as Map<String, dynamic>;
    final after = current[i];
    final name = after['fixture'];
    if (before['fixture'] != name) {
      drift.add('$name: 用例顺序或命名变了');
      continue;
    }
    final beforePeak = (before['samplePeak'] as num?)?.toDouble() ?? 0;
    final afterPeak = (after['samplePeak'] as num?)?.toDouble() ?? 0;
    final beforeDb = MixPeakStats.toDbfs(beforePeak);
    final afterDb = MixPeakStats.toDbfs(afterPeak);
    if ((afterDb - beforeDb).abs() > 0.5) {
      drift.add(
        '$name / ${after['policy']}: 峰值漂移 '
        '${beforeDb.toStringAsFixed(2)} → ${afterDb.toStringAsFixed(2)} dBFS',
      );
    }
    if (before['clippedSamples'] != after['clippedSamples']) {
      drift.add(
        '$name / ${after['policy']}: 削波计数 '
        '${before['clippedSamples']} → ${after['clippedSamples']}',
      );
    }
  }
  return drift;
}

class _EvalRow {
  final MixFixtureCase fixture;
  final MixHeadroomPolicy policy;
  final MixPeakStats stats;
  final double predictedRawPeak;

  const _EvalRow(this.fixture, this.policy, this.stats, this.predictedRawPeak);

  Map<String, Object?> toJson() => {
    'fixture': fixture.name,
    'policy': policy.describe(),
    'predictedRawPeak': predictedRawPeak,
    'samplePeak': stats.samplePeak,
    'interSamplePeak': stats.interSamplePeak,
    'clippedSamples': stats.clippedSamples,
    'longestClipRun': stats.longestClipRun,
    'durationDeltaUs': stats.durationDelta?.inMicroseconds,
    'verdict': stats.verdict.name,
  };
}

KtvRecordingSession _fixtureSession({
  required String backingPath,
  required String voicePath,
  required String manifestPath,
}) {
  return KtvRecordingSession(
    id: 'eval',
    projectId: 'eval',
    startedAt: DateTime.utc(2026, 1, 1),
    backingSource: AudioSourceType.instrumental,
    backingPath: backingPath,
    startPosition: Duration.zero,
    duration: MixFixtureMatrix.duration,
    micStemPath: voicePath,
    manifestPath: manifestPath,
    backingVolume: 1.0,
    monitorMicGain: 1.0,
  );
}

void _printTable(List<_EvalRow> rows) {
  const columns = <String>[
    '夹具',
    '链',
    '峰值 dBFS',
    '间峰 dBFS',
    'RMS dBFS',
    '削波点',
    '最长削波',
    '判定',
  ];
  final widths = List<int>.generate(columns.length, (i) => columns[i].length);
  final cells = <List<String>>[];
  for (final row in rows) {
    final stats = row.stats;
    final values = <String>[
      row.fixture.name,
      row.policy.useLimiter
          ? '限幅${row.policy.ceilingDbfs.toStringAsFixed(1)}dB'
          : '旧链',
      MixPeakStats.toDbfs(stats.samplePeak).toStringAsFixed(2),
      MixPeakStats.toDbfs(stats.interSamplePeak).toStringAsFixed(2),
      MixPeakStats.toDbfs(stats.rms).toStringAsFixed(2),
      '${stats.clippedSamples}',
      '${stats.longestClipRun}',
      switch (stats.verdict) {
        MixPeakVerdict.withinBudget => 'OK',
        MixPeakVerdict.overBudget => '超预算',
        MixPeakVerdict.unmeasured => '未测量',
      },
    ];
    for (var i = 0; i < values.length; i++) {
      if (values[i].length > widths[i]) widths[i] = values[i].length;
    }
    cells.add(values);
  }
  String line(List<String> values) => [
    for (var i = 0; i < values.length; i++) values[i].padRight(widths[i]),
  ].join('  ');
  stdout.writeln(line(columns));
  stdout.writeln([for (final w in widths) '-' * w].join('  '));
  for (final values in cells) {
    stdout.writeln(line(values));
  }
}
