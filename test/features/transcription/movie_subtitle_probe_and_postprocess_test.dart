import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/movie_subtitle_models.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/desktop_video_audio_extractor.dart';
import 'package:lyric_forge_ktv/features/transcription/data/services/video_audio_probe_service.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/spoken_language.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/models/transcription_models.dart';
import 'package:lyric_forge_ktv/features/transcription/domain/services/movie_subtitle_post_processor.dart';

void main() {
  group('SpokenLanguagePolicy movie subtitle extensions', () {
    test('normalizes ISO 639-2/B/T codes to Whisper ISO 639-1 codes', () {
      expect(SpokenLanguagePolicy.normalizeIsoLanguage('cze'), 'cs');
      expect(SpokenLanguagePolicy.normalizeIsoLanguage('ces'), 'cs');
      expect(SpokenLanguagePolicy.normalizeIsoLanguage('fre'), 'fr');
      expect(SpokenLanguagePolicy.normalizeIsoLanguage('fra'), 'fr');
      expect(SpokenLanguagePolicy.normalizeIsoLanguage('ger'), 'de');
      expect(SpokenLanguagePolicy.normalizeIsoLanguage('pol'), 'pl');
      expect(SpokenLanguagePolicy.normalizeIsoLanguage('hun'), 'hu');
      expect(SpokenLanguagePolicy.normalizeIsoLanguage('per'), 'fa');
      expect(SpokenLanguagePolicy.normalizeIsoLanguage('zh-TW'), 'zh');
      expect(SpokenLanguagePolicy.normalizeIsoLanguage('und'), isNull);
      expect(SpokenLanguagePolicy.normalizeIsoLanguage(''), isNull);
    });

    test('includes minor cinema languages in selectable list and labels', () {
      expect(
        SpokenLanguagePolicy.cinemaSelectableLanguages,
        containsAll(<String>['cs', 'fr', 'pl', 'hu', 'it', 'sv', 'fa']),
      );
      expect(SpokenLanguagePolicy.label('cs'), '捷克语');
      expect(SpokenLanguagePolicy.label('pl'), '波兰语');
      expect(SpokenLanguagePolicy.label('hu'), '匈牙利语');
      expect(SpokenLanguagePolicy.label('fa'), '波斯语');
    });
  });

  group('VideoAudioProbeService parsers', () {
    test(
      'parseFfprobeJson extracts multi-track MKV metadata and default track',
      () {
        const sampleJson = '''
{
  "streams": [
    {
      "index": 0,
      "codec_type": "video",
      "codec_name": "h264"
    },
    {
      "index": 1,
      "codec_type": "audio",
      "codec_name": "ac3",
      "channels": 2,
      "sample_rate": "48000",
      "disposition": { "default": 1 },
      "tags": { "language": "cze", "title": "Czech Original Mono" }
    },
    {
      "index": 2,
      "codec_type": "audio",
      "codec_name": "aac",
      "channels": 2,
      "sample_rate": "48000",
      "disposition": { "default": 0 },
      "tags": { "language": "eng", "title": "Director Commentary" }
    }
  ],
  "format": {
    "format_name": "matroska,webm",
    "duration": "4560.500"
  }
}
''';
        final result = VideoAudioProbeService.parseFfprobeJson(
          sampleJson,
          '/movies/Sedmikrasky.1966.mkv',
        );
        expect(result.formatName, 'matroska,webm');
        expect(result.duration, const Duration(milliseconds: 4560500));
        expect(result.audioTracks, hasLength(2));
        expect(result.preferredTrack?.streamIndex, 1);
        expect(result.preferredTrack?.language, 'cs');
        expect(result.preferredTrack?.title, 'Czech Original Mono');
        expect(result.audioTracks[1].language, 'en');
      },
    );

    test(
      'parseFfmpegStderr falls back cleanly when ffprobe is unavailable',
      () {
        const stderr = '''
Input #0, matroska,webm, from '/movies/Breathless.1960.mkv':
  Duration: 01:29:45.20, start: 0.000000, bitrate: 4200 kb/s
  Stream #0:0: Video: h264, yuv420p, 1920x1080
  Stream #0:1(fre): Audio: flac, 48000 Hz, mono, s16 (default)
  Stream #0:2(eng): Audio: aac, 48000 Hz, stereo
''';
        final result = VideoAudioProbeService.parseFfmpegStderr(
          stderr,
          '/movies/Breathless.1960.mkv',
        );
        expect(
          result.duration,
          const Duration(hours: 1, minutes: 29, seconds: 45, milliseconds: 200),
        );
        expect(result.audioTracks, hasLength(2));
        expect(result.audioTracks.first.streamIndex, 1);
        expect(result.audioTracks.first.language, 'fr');
        expect(result.audioTracks.first.isDefault, isTrue);
        expect(result.audioTracks.first.channels, 1);
        expect(result.audioTracks.first.sampleRate, 48000);
        expect(result.audioTracks[1].channels, 2);
      },
    );
  });

  group('DesktopVideoAudioExtractor helpers', () {
    test(
      'buildExtractArguments maps selected stream and outputs 16kHz mono PCM',
      () {
        const track = VideoAudioTrack(
          streamIndex: 2,
          audioTrackOrder: 1,
          codecName: 'ac3',
          language: 'cs',
        );
        final args = DesktopVideoAudioExtractor.buildExtractArguments(
          videoPath: '/movies/Daisies.mkv',
          outputWavPath: '/tmp/out.part.wav',
          track: track,
        );
        expect(args, containsAllInOrder(<String>['-i', '/movies/Daisies.mkv']));
        expect(args, containsAllInOrder(<String>['-map', '0:2']));
        expect(args, contains('-vn'));
        expect(args, containsAllInOrder(<String>['-ac', '1']));
        expect(args, containsAllInOrder(<String>['-ar', '16000']));
        expect(args, containsAllInOrder(<String>['-c:a', 'pcm_s16le']));
        expect(args, containsAllInOrder(<String>['-progress', 'pipe:1']));
        expect(args.last, '/tmp/out.part.wav');
      },
    );

    test('parseProgressLine parses Duration from out_time_us', () {
      final elapsed = DesktopVideoAudioExtractor.parseProgressLine(
        'out_time_us=1800000000',
      );
      expect(elapsed, const Duration(minutes: 30));
    });
  });

  group('MovieSubtitlePostProcessor', () {
    test(
      'buildMovieDialogueConfig disables music vocal separation and uses standard Whisper',
      () {
        const base = TranscriptionConfig(
          mode: TranscriptionMode.highestQuality,
          profilePreference: TranscriptionProfilePreference.automatic,
          qwenExecutable: 'qwen3-asr',
          whisperExecutable: 'whisper-cli',
          modelPath: '/models/ggml-large-v3.bin',
          whisperDecodingProfile: WhisperDecodingProfile.lyrics,
          language: 'auto',
        );
        final movieCfg = MovieSubtitlePostProcessor.buildMovieDialogueConfig(
          base,
          language: 'cs',
        );
        expect(movieCfg.mode, TranscriptionMode.whisperOnly);
        expect(
          movieCfg.whisperDecodingProfile,
          WhisperDecodingProfile.standard,
        );
        expect(movieCfg.vocalSeparation, VocalSeparationPreference.off);
        expect(movieCfg.vocalGapFill, VocalGapFillPreference.off);
        expect(movieCfg.language, 'cs');
      },
    );

    test(
      'normalize deduplicates boundary overlap, drops loops, splits >7s cues, and assigns sub-IDs',
      () {
        const raw = <LyricLine>[
          LyricLine(
            startTime: Duration(seconds: 1),
            endTime: Duration(seconds: 3),
            text: '  To je úplně zkažené.  ',
          ),
          // Chunk-overlap duplicate within 1.8s window
          LyricLine(
            startTime: Duration(milliseconds: 2200),
            endTime: Duration(seconds: 4),
            text: 'To je úplně zkažené.',
          ),
          // Obvious silence-loop hallucination
          LyricLine(
            startTime: Duration(seconds: 5),
            endTime: Duration(seconds: 8),
            text: 'tak tak tak tak tak tak tak',
          ),
          // Overly long (>7s) two-sentence cue to be split proportionally
          LyricLine(
            startTime: Duration(seconds: 10),
            endTime: Duration(seconds: 22),
            text:
                'Nic nemá smysl, když svět je zkažený! Tak budeme taky zkažené.',
          ),
        ];

        final normalized = MovieSubtitlePostProcessor.normalize(raw);
        expect(normalized, hasLength(3));
        expect(normalized[0].id, 'sub-0001');
        expect(normalized[0].text, 'To je úplně zkažené.');
        expect(normalized[0].endTime, const Duration(seconds: 4));

        expect(normalized[1].id, 'sub-0002');
        expect(normalized[1].text, 'Nic nemá smysl, když svět je zkažený!');
        expect(normalized[2].id, 'sub-0003');
        expect(normalized[2].text, 'Tak budeme taky zkažené.');
        expect(normalized[1].endTime <= normalized[2].startTime, isTrue);
      },
    );
  });
}
