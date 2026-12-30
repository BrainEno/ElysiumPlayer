import 'package:flutter/widgets.dart';

import '../../player/domain/services/audio_player_service.dart';
import '../../player/domain/services/playback_session_service.dart';
import '../../project/domain/models/lyric_document.dart';
import '../../project/domain/models/project_manifest.dart';
import '../../project/domain/repositories/project_repository.dart';
import '../domain/online/online_lyric_candidate.dart';
import '../domain/online/song_tags.dart';
import '../domain/proofreading/agent_mcp_service.dart';
import '../domain/proofreading/forced_alignment_proofread_service.dart';
import '../domain/proofreading/proofread_outcome_journal.dart';
import '../domain/proofreading/reference_alignment_audio_guard.dart';
import '../domain/proofreading/project_proofread_evidence.dart';
import '../domain/services/lyric_file_export_service.dart';
import '../domain/services/lyric_file_import_service.dart';
import '../domain/services/lyric_span_rerecognition.dart';
import '../domain/services/multiformat_lyric_export_service.dart';
import '../domain/services/project_lyric_retranscription.dart';
import '../domain/workbench/audio_waveform_loader.dart';

/// Checks whether a local stem audio file is silent or brick-wall clipped.
typedef StemAudioCorruptionChecker = bool Function(String path);

/// What the user chose in the unified online-lyrics preview dialog from the
/// lyric editor.
enum OnlineLyricsEditorAction {
  replaceDocument,
  alignToLocalTimeline,
  fallbackToLocalAsr,
}

/// Result returned by [OnlineLyricsReplacementPicker].
class OnlineLyricsEditorSelection {
  final OnlineLyricsEditorAction action;
  final LyricDocument? document;
  final String? title;
  final String? artist;
  final String? plainText;

  const OnlineLyricsEditorSelection({
    required this.action,
    this.document,
    this.title,
    this.artist,
    this.plainText,
  });
}

/// Lets the lyric editor open the online-lyrics preview dialog to replace the
/// whole document, align the fetched words to the local ASR timeline, or fall
/// back to local ASR — without importing player UI widgets.
typedef OnlineLyricsReplacementPicker =
    Future<OnlineLyricsEditorSelection?> Function(
      BuildContext context,
      ProjectManifest project, {
      required bool hasExistingLines,
      required bool canFallbackToLocalAsr,
    });

/// Links [project]'s current lyrics to its backing audio song so the player
/// automatically scrolls this version when playing the song (#606).
typedef ProjectLyricsSongApplier =
    Future<void> Function(ProjectManifest project);

/// Deletes or moves a proofreading project to trash without touching the
/// user's original audio file.
typedef ProjectProofreadDeleter =
    Future<bool> Function(ProjectManifest project);

/// Writes a companion `.lrc` sidecar file next to the song's audio file so
/// playback keeps scrolling lyrics after a temporary proofreading project is
/// cleaned up.
typedef ProjectSidecarLrcExporter =
    Future<String?> Function(ProjectManifest project);

/// Everything `LyricEditorScreen` needs, decided outside of it.
///
/// The screen used to reach into `AppServices.instance` for five services and
/// build its own forced-alignment runner out of four more. Both meant the
/// editor could not be constructed without the whole app singleton — including
/// in a widget test — and the wiring could only be exercised by opening the
/// editor and choosing the aligner.
///
/// This object is the seam: `lib/app/lyric_editor_assembly.dart` builds it from
/// `AppServices`, and the editor only sees domain contracts.
class LyricEditorDependencies {
  final ProjectRepository projectRepository;
  final PlaybackSessionService playbackSession;
  final AudioPlayerService audioPlayer;
  final LyricFileExportService lyricFileExport;
  final LyricFileImportService lyricFileImport;

  /// Produces word-level timing evidence for the forced aligner.
  ///
  /// Not nullable: an unavailable runtime throws with a message the user can
  /// act on, which the proofread flow already reports. That keeps the "is the
  /// aligner installed" question where it can actually be answered (settings
  /// storage and runtime inspection), instead of in the editor widget.
  final ForcedAlignmentRunner forcedAlignmentRunner;

  /// Optional verified project evidence, absent on hosts without the adapter.
  final ProjectProofreadEvidenceLoader? projectProofreadEvidenceLoader;

  /// Cheap metadata-only hint for the smart proofreading options dialog. It
  /// never supplies transcripts or replaces the full verification above.
  final ProjectProofreadEvidencePreviewer? projectProofreadEvidencePreviewer;
  final ReferenceAlignmentAudioGuard? referenceAlignmentAudioGuard;

  /// Re-runs one stretch of the song (重新识别这一段); null when the app has
  /// no local recognition runtime to offer.
  final LyricSpanRecognizer? spanRecognizer;

  /// Finds the song's published lyric for 一键校对; null where the app must
  /// not go online (tests), in which case only the offline steps run.
  final OnlineLyricSearchService? onlineLyricSearch;

  /// Reads the audio file's tags so 一键校对 can still search when the
  /// project is named after a recording (D-055); null skips the tags.
  final SongTagReader? songTagReader;

  /// Where finished 一键校对 runs leave their landing record (round 69);
  /// null records nothing (tests, stripped builds).
  final ProofreadOutcomeJournal? outcomeJournal;

  /// The 本地代理校对 (MCP) service for the workbench entry in the proofread
  /// menu (round 68); null hides the entry.
  final AgentMcpService? agentMcp;

  /// Triggers a full-song local re-recognition directly from the lyric editor;
  /// null hides the action (mobile or stripped test hosts).
  final ProjectLyricRetranscriber? retranscriber;

  /// Probes local stem WAV files for corruption before audition playback so
  /// broken `dml` stems fall back to original mix and can be cleaned up.
  final StemAudioCorruptionChecker? isCorruptedStemFile;

  /// Opens online lyric lookup and preview to replace the whole document.
  final OnlineLyricsReplacementPicker? pickOnlineLyrics;

  /// Crash-safe 6-format bidirectional lyric/karaoke export service (PR #578).
  final MultiformatLyricExportService? multiformatLyricExport;

  /// Loads PCM WAV peak & vocal-activity waveform envelopes for the editor
  /// timeline canvas (PR #576).
  final AudioWaveformLoader? waveformLoader;

  /// Links this project's lyrics directly to its audio track in the library
  /// and active playback session (#606); null hides the action.
  final ProjectLyricsSongApplier? applyLyricsToSong;

  /// Moves this proofreading project to trash (never deletes the original song
  /// file); null hides the delete / post-save cleanup actions.
  final ProjectProofreadDeleter? deleteProject;

  /// Writes a `.lrc` sidecar beside the audio file before cleaning up a
  /// temporary proofreading project after applying lyrics.
  final ProjectSidecarLrcExporter? exportSidecarLrcForSong;

  const LyricEditorDependencies({
    required this.projectRepository,
    required this.playbackSession,
    required this.audioPlayer,
    required this.lyricFileExport,
    required this.lyricFileImport,
    required this.forcedAlignmentRunner,
    this.projectProofreadEvidenceLoader,
    this.projectProofreadEvidencePreviewer,
    this.referenceAlignmentAudioGuard,
    this.spanRecognizer,
    this.onlineLyricSearch,
    this.songTagReader,
    this.outcomeJournal,
    this.agentMcp,
    this.retranscriber,
    this.isCorruptedStemFile,
    this.pickOnlineLyrics,
    this.multiformatLyricExport,
    this.waveformLoader,
    this.applyLyricsToSong,
    this.deleteProject,
    this.exportSidecarLrcForSong,
  });
}
