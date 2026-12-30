import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../../core/theme/color_tokens.dart';
import '../../../../core/theme/spacing_tokens.dart';
import '../../../../core/widgets/app_artwork.dart';
import '../../domain/models/local_playlist.dart';

/// How a playlist's visible cover was resolved.
enum PlaylistCoverSource { custom, firstTrackAlbum, generated }

/// Resolved artwork decision for a playlist.
class PlaylistCoverResolution {
  final PlaylistCoverSource source;
  final String? imagePath;

  const PlaylistCoverResolution({required this.source, this.imagePath});
}

/// Resolves the earliest added song's existing album artwork path in [playlist].
String? resolveFirstTrackArtworkPath(
  LocalPlaylist playlist,
  String? Function(String sourcePath) artworkForPath, {
  bool Function(String path)? fileExists,
}) {
  final checkExists =
      fileExists ?? (path) => !kIsWeb && File(path).existsSync();
  for (final trackPath in playlist.sourcePaths) {
    final candidate = artworkForPath(trackPath)?.trim();
    if (candidate == null || candidate.isEmpty) continue;
    if (checkExists(candidate)) return candidate;
  }
  return null;
}

/// Resolves playlist cover priority:
/// 1. User-selected custom cover image ([playlist.coverImagePath])
/// 2. Earliest added track's album cover ([firstTrackArtworkPath])
/// 3. Deterministic system-generated cover
PlaylistCoverResolution resolvePlaylistCover({
  required LocalPlaylist playlist,
  String? firstTrackArtworkPath,
  bool Function(String path)? fileExists,
}) {
  final checkExists =
      fileExists ?? (path) => !kIsWeb && File(path).existsSync();
  final custom = playlist.coverImagePath?.trim();
  if (custom != null && custom.isNotEmpty && checkExists(custom)) {
    return PlaylistCoverResolution(
      source: PlaylistCoverSource.custom,
      imagePath: custom,
    );
  }
  final first = firstTrackArtworkPath?.trim();
  if (first != null && first.isNotEmpty && checkExists(first)) {
    return PlaylistCoverResolution(
      source: PlaylistCoverSource.firstTrackAlbum,
      imagePath: first,
    );
  }
  return const PlaylistCoverResolution(source: PlaylistCoverSource.generated);
}

/// 3-tier playlist cover widget:
/// custom cover -> first added song's album cover -> system-generated artwork.
class PlaylistCoverArtwork extends StatelessWidget {
  final LocalPlaylist? playlist;
  final String? customCoverPath;
  final String? firstTrackArtworkPath;
  final String? title;
  final String? seed;
  final double? size;
  final double borderRadius;

  const PlaylistCoverArtwork({
    super.key,
    this.playlist,
    this.customCoverPath,
    this.firstTrackArtworkPath,
    this.title,
    this.seed,
    this.size,
    this.borderRadius = AppArtwork.tileRadius,
  });

  @override
  Widget build(BuildContext context) {
    final effectiveCustom = customCoverPath ?? playlist?.coverImagePath;
    final effectiveTitle = title ?? playlist?.name ?? '';
    final effectiveSeed = seed ?? playlist?.id ?? effectiveTitle;

    final file =
        AppArtwork.existingFile(effectiveCustom) ??
        AppArtwork.existingFile(firstTrackArtworkPath);

    if (file != null) {
      final artwork = AppArtwork(
        path: file.path,
        borderRadius: borderRadius,
        placeholderIcon: Icons.queue_music_rounded,
      );
      if (size != null) {
        return SizedBox.square(dimension: size, child: artwork);
      }
      return AspectRatio(aspectRatio: 1, child: artwork);
    }

    final clipped = ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: GeneratedPlaylistCover(
        title: effectiveTitle,
        seed: effectiveSeed,
        size: size,
      ),
    );

    if (size != null) {
      return SizedBox.square(dimension: size, child: clipped);
    }
    return AspectRatio(aspectRatio: 1, child: clipped);
  }
}

/// Deterministic system-generated playlist cover when neither custom artwork
/// nor an album cover from the playlist's songs is available.
class GeneratedPlaylistCover extends StatelessWidget {
  final String title;
  final String seed;
  final double? size;

  const GeneratedPlaylistCover({
    super.key,
    required this.title,
    required this.seed,
    this.size,
  });

  static int paletteIndexFor(String seed) {
    var hash = 2166136261;
    for (final unit in seed.codeUnits) {
      hash ^= unit;
      hash = (hash * 16777619) & 0x7fffffff;
    }
    return hash % AppColors.playlistCoverPalettes.length;
  }

  static String? monogramFor(String title) {
    final trimmed = title.trim();
    if (trimmed.isEmpty) return null;
    final first = String.fromCharCode(trimmed.runes.first);
    return first.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final (start, end, accent) =
        AppColors.playlistCoverPalettes[paletteIndexFor(seed)];
    final monogram = monogramFor(title);

    return LayoutBuilder(
      builder: (context, constraints) {
        final edge =
            size ??
            (constraints.biggest.shortestSide.isFinite
                ? constraints.biggest.shortestSide
                : 72.0);
        final showMonogram = monogram != null && edge >= 40;
        final iconSize = (edge * 0.42).clamp(14.0, 56.0);
        final fontSize = (edge * 0.36).clamp(16.0, 48.0);

        return Container(
          key: const ValueKey('generated-playlist-cover'),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [start, end],
            ),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Positioned(
                right: -edge * 0.22,
                bottom: -edge * 0.22,
                child: Container(
                  width: edge * 0.78,
                  height: edge * 0.78,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: accent.withAlpha(55),
                      width: (edge * 0.04).clamp(1.0, 4.0),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: -edge * 0.16,
                top: -edge * 0.16,
                child: Container(
                  width: edge * 0.56,
                  height: edge * 0.56,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: AppColors.pureWhite.withAlpha(22),
                  ),
                ),
              ),
              Center(
                child: showMonogram
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            monogram,
                            style: TextStyle(
                              color: AppColors.pureWhite,
                              fontSize: fontSize,
                              fontWeight: FontWeight.w800,
                              height: 1.0,
                              letterSpacing: -0.5,
                            ),
                          ),
                          if (edge >= 72) ...[
                            const SizedBox(height: AppSpacing.xs),
                            Icon(
                              Icons.queue_music_rounded,
                              size: (edge * 0.16).clamp(12.0, 20.0),
                              color: accent.withAlpha(210),
                            ),
                          ],
                        ],
                      )
                    : Icon(
                        Icons.queue_music_rounded,
                        size: iconSize,
                        color: AppColors.pureWhite.withAlpha(230),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}
