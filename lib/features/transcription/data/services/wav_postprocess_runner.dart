import 'dart:io';

import '../../../project/domain/models/lyric_document.dart';
import '../../domain/models/vocal_activity.dart';
import '../../domain/postprocess/transcription_postprocess_pipeline.dart';
import 'pcm_wav_energy_reader.dart';

/// Data-layer runner that reads a 16-bit PCM WAV vocal stem from disk via
/// [PcmWavEnergyReader] and executes [TranscriptionPostprocessPipeline] on a
/// [LyricDocument].
///
/// Gracefully degrades to timeline-only sanitization + linguistic recalibration
/// when the WAV path is missing, unreadable, or not valid 16-bit PCM.
class WavPostprocessRunner {
  final PcmWavEnergyReader energyReader;

  const WavPostprocessRunner({this.energyReader = const PcmWavEnergyReader()});

  /// Runs the v2 post-processing pipeline against [document], optionally
  /// reading acoustic vocal energy from [vocalWavPath].
  ///
  /// When [runInIsolate] is true, WAV decoding runs off the main isolate via
  /// [PcmWavEnergyReader.readInIsolate] (using default reader settings).
  Future<WavPostprocessRunResult> run({
    required LyricDocument document,
    String? vocalWavPath,
    PostprocessPipelineConfig config = const PostprocessPipelineConfig(),
    Duration? audioDuration,
    bool runInIsolate = false,
  }) async {
    VocalEnergyEnvelope? envelope;
    String? envelopeWarning;
    var readElapsed = Duration.zero;

    if (vocalWavPath != null && vocalWavPath.trim().isNotEmpty) {
      final file = File(vocalWavPath);
      if (await file.exists()) {
        final sw = Stopwatch()..start();
        try {
          envelope = runInIsolate
              ? await PcmWavEnergyReader.readInIsolate(vocalWavPath)
              : await energyReader.read(vocalWavPath);
        } on FormatException catch (e) {
          envelopeWarning = 'Invalid PCM WAV format: ${e.message}';
        } on FileSystemException catch (e) {
          envelopeWarning = 'Failed to read WAV file: ${e.message}';
        } finally {
          sw.stop();
          readElapsed = sw.elapsed;
        }
      } else {
        envelopeWarning = 'Vocal WAV file does not exist: $vocalWavPath';
      }
    }

    final pipeline = TranscriptionPostprocessPipeline(config: config);
    final output = pipeline.process(
      document: document,
      vocalEnvelope: envelope,
      audioDuration: audioDuration ?? envelope?.duration,
    );

    return WavPostprocessRunResult(
      output: output,
      usedVocalWav: envelope != null,
      wavReadElapsed: readElapsed,
      envelopeWarning: envelopeWarning,
    );
  }
}

/// Result of [WavPostprocessRunner.run], combining the domain pipeline output
/// with I/O timing and graceful-degradation diagnostics.
class WavPostprocessRunResult {
  final PostprocessPipelineOutput output;
  final bool usedVocalWav;
  final Duration wavReadElapsed;
  final String? envelopeWarning;

  const WavPostprocessRunResult({
    required this.output,
    required this.usedVocalWav,
    required this.wavReadElapsed,
    required this.envelopeWarning,
  });

  LyricDocument get document => output.document;
  PostprocessPipelineReport get report => output.report;

  Map<String, Object?> toJson() => {
    'usedVocalWav': usedVocalWav,
    'wavReadElapsedMs': wavReadElapsed.inMilliseconds,
    if (envelopeWarning != null) 'envelopeWarning': envelopeWarning,
    'pipeline': report.toJson(),
  };
}
