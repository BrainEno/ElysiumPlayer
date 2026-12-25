import 'waveform_timeline_model.dart';

/// Domain contract for loading a downsampled [WaveformEnvelope] from an audio
/// file (typically a PCM WAV vocal stem or normalized audio track).
///
/// Implemented in the data layer by `WavWaveformExtractor.extractFromFile`.
typedef AudioWaveformLoader = Future<WaveformEnvelope> Function(String wavPath);
