import '../../player/domain/services/audio_player_service.dart';
import '../../player/domain/services/playback_session_service.dart';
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
import '../domain/services/project_lyric_retranscription.dart';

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
  });
}
