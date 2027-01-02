import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/core/media/bundled_ffmpeg_resolver.dart';

void main() {
  const macAppExecutable =
      '/Applications/ElysiumPlayer.app/Contents/MacOS/ElysiumPlayer';
  const bundledHelpersFfmpeg =
      '/Applications/ElysiumPlayer.app/Contents/Helpers/ffmpeg';
  const bundledFrameworksFfmpeg =
      '/Applications/ElysiumPlayer.app/Contents/Frameworks/ffmpeg';
  const bundledHelpersFfprobe =
      '/Applications/ElysiumPlayer.app/Contents/Helpers/ffprobe';

  group('BundledFfmpegResolver', () {
    test('derives ordered macOS bundle candidates', () {
      final candidates = BundledFfmpegResolver.macosBundledCandidates(
        'ffmpeg',
        resolvedExecutable: macAppExecutable,
      );
      expect(candidates, const <String>[
        '/Applications/ElysiumPlayer.app/Contents/Helpers/ffmpeg',
        '/Applications/ElysiumPlayer.app/Contents/Frameworks/ffmpeg',
        '/Applications/ElysiumPlayer.app/Contents/MacOS/ffmpeg',
      ]);
    });

    test('returns empty candidates outside a macOS .app bundle', () {
      expect(
        BundledFfmpegResolver.macosBundledCandidates(
          'ffmpeg',
          resolvedExecutable: '/usr/local/bin/dart',
        ),
        isEmpty,
      );
    });

    test('prefers Helpers over Frameworks and returns null on non-macOS', () {
      final existing = <String>{bundledFrameworksFfmpeg};
      expect(
        BundledFfmpegResolver.resolveBundledExecutable(
          'ffmpeg',
          resolvedExecutable: macAppExecutable,
          isMacOS: true,
          fileExists: existing.contains,
        ),
        bundledFrameworksFfmpeg,
      );

      existing.add(bundledHelpersFfmpeg);
      expect(
        BundledFfmpegResolver.resolveBundledExecutable(
          'ffmpeg',
          resolvedExecutable: macAppExecutable,
          isMacOS: true,
          fileExists: existing.contains,
        ),
        bundledHelpersFfmpeg,
      );

      expect(
        BundledFfmpegResolver.resolveBundledExecutable(
          'ffmpeg',
          resolvedExecutable: macAppExecutable,
          isMacOS: false,
          fileExists: existing.contains,
        ),
        isNull,
      );
    });

    test(
      'resolveFfmpeg prefers bundled helper over bare command and Homebrew path on macOS',
      () {
        final existing = <String>{
          bundledHelpersFfmpeg,
          '/opt/homebrew/bin/ffmpeg',
          '/usr/local/bin/ffmpeg',
        };

        expect(
          BundledFfmpegResolver.resolveFfmpeg(
            configured: null,
            resolvedExecutable: macAppExecutable,
            isMacOS: true,
            isWindows: false,
            fileExists: existing.contains,
          ),
          bundledHelpersFfmpeg,
        );

        expect(
          BundledFfmpegResolver.resolveFfmpeg(
            configured: 'ffmpeg',
            resolvedExecutable: macAppExecutable,
            isMacOS: true,
            isWindows: false,
            fileExists: existing.contains,
          ),
          bundledHelpersFfmpeg,
        );

        expect(
          BundledFfmpegResolver.resolveFfmpeg(
            configured: '/opt/homebrew/bin/ffmpeg',
            resolvedExecutable: macAppExecutable,
            isMacOS: true,
            isWindows: false,
            fileExists: existing.contains,
          ),
          bundledHelpersFfmpeg,
        );

        expect(
          BundledFfmpegResolver.resolveFfmpeg(
            configured: '/usr/local/bin/ffmpeg',
            resolvedExecutable: macAppExecutable,
            isMacOS: true,
            isWindows: false,
            fileExists: existing.contains,
          ),
          bundledHelpersFfmpeg,
        );
      },
    );

    test(
      'resolveFfmpeg preserves explicit container or custom paths and falls back cleanly',
      () {
        const containerFfmpeg =
            '/Users/test/Library/Containers/com.elysium.player/Data/ffmpeg/bin/ffmpeg';
        final existing = <String>{
          bundledHelpersFfmpeg,
          containerFfmpeg,
          '/opt/homebrew/bin/ffmpeg',
        };

        expect(
          BundledFfmpegResolver.resolveFfmpeg(
            configured: containerFfmpeg,
            resolvedExecutable: macAppExecutable,
            isMacOS: true,
            isWindows: false,
            fileExists: existing.contains,
          ),
          containerFfmpeg,
        );

        expect(
          BundledFfmpegResolver.resolveFfmpeg(
            configured: null,
            resolvedExecutable: macAppExecutable,
            isMacOS: true,
            isWindows: false,
            fileExists: (p) => p == '/opt/homebrew/bin/ffmpeg',
          ),
          '/opt/homebrew/bin/ffmpeg',
        );

        expect(
          BundledFfmpegResolver.resolveFfmpeg(
            configured: null,
            resolvedExecutable: r'C:\App\elysium.exe',
            isMacOS: false,
            isWindows: true,
            fileExists: (_) => false,
          ),
          'ffmpeg.exe',
        );
      },
    );

    test(
      'resolveFfprobe prefers bundled helper then sibling then Homebrew',
      () {
        expect(
          BundledFfmpegResolver.resolveFfprobe(
            configuredFfmpeg: '/custom/bin/ffmpeg',
            resolvedExecutable: macAppExecutable,
            isMacOS: true,
            isWindows: false,
            fileExists: (p) =>
                p == bundledHelpersFfprobe || p == '/custom/bin/ffprobe',
          ),
          bundledHelpersFfprobe,
        );

        expect(
          BundledFfmpegResolver.resolveFfprobe(
            configuredFfmpeg: '/custom/bin/ffmpeg',
            resolvedExecutable: macAppExecutable,
            isMacOS: true,
            isWindows: false,
            fileExists: (p) => p == '/custom/bin/ffprobe',
          ),
          '/custom/bin/ffprobe',
        );

        expect(
          BundledFfmpegResolver.resolveFfprobe(
            configuredFfmpeg: null,
            resolvedExecutable: macAppExecutable,
            isMacOS: true,
            isWindows: false,
            fileExists: (p) => p == '/opt/homebrew/bin/ffprobe',
          ),
          '/opt/homebrew/bin/ffprobe',
        );
      },
    );

    test(
      'isSandboxPermissionError detects EPERM and Operation not permitted',
      () {
        expect(
          BundledFfmpegResolver.isSandboxPermissionError(
            ProcessException(
              '/opt/homebrew/bin/ffmpeg',
              const <String>[],
              'Operation not permitted',
              1,
            ),
          ),
          isTrue,
        );
        expect(
          BundledFfmpegResolver.isSandboxPermissionError(
            ProcessException(
              '/opt/homebrew/bin/ffmpeg',
              const <String>[],
              '',
              1,
            ),
          ),
          isTrue,
        );
        expect(
          BundledFfmpegResolver.isSandboxPermissionError(
            ProcessException(
              '/opt/homebrew/bin/ffmpeg',
              const <String>[],
              'No such file or directory',
              2,
            ),
          ),
          isFalse,
        );
        expect(
          BundledFfmpegResolver.isSandboxPermissionError(StateError('other')),
          isFalse,
        );
      },
    );
  });
}
