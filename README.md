<div align="center">

# Elysium Player

**Local-first music player, keyboard-driven lyric proofreading studio, built-in MCP AI workbench, dual-engine ASR + KTV studio, and encrypted LAN Media Hub — built with Flutter.**

<p>
  <a href="https://github.com/BrainEno/ElysiumPlayer/releases"><img src="https://img.shields.io/github/v/release/BrainEno/ElysiumPlayer?include_prereleases&style=flat-square&color=0F766E" alt="Latest Release" /></a>
  <img src="https://img.shields.io/badge/Flutter-3.47.7-02569B?style=flat-square&logo=flutter&logoColor=white" alt="Flutter 3.47.7" />
  <img src="https://img.shields.io/badge/Platform-Windows%20%7C%20macOS%20%7C%20Linux%20%7C%20Android%20%7C%20iOS-4B5563?style=flat-square" alt="Cross-platform" />
  <img src="https://img.shields.io/badge/MCP-Streamable%20HTTP-7C3AED?style=flat-square" alt="MCP Streamable HTTP" />
  <img src="https://img.shields.io/badge/ASR-Whisper.cpp%20%2B%20Qwen3--ASR-412991?style=flat-square" alt="Whisper.cpp + Qwen3-ASR" />
  <a href="LICENSE"><img src="https://img.shields.io/github/license/BrainEno/ElysiumPlayer?style=flat-square&color=181717" alt="License" /></a>
</p>

<p>
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p>
  <a href="#why-elysium-player">Why Elysium</a> ·
  <a href="#built-in-mcp-ai-proofreading-workbench">MCP Workbench</a> ·
  <a href="#keyboard-first-lyric-studio">Lyric Studio</a> ·
  <a href="#downloads--platforms">Downloads</a> ·
  <a href="#build-from-source">Build</a> ·
  <a href="#security--trust-boundaries">Security</a> ·
  <a href="#development-and-tests">Development</a>
</p>

</div>

Elysium Player is built for personal music collectors and lyric perfectionists who want full ownership of their audio library, synchronized lyrics, and vocal stems. It pairs an offline-first cross-platform player with a desktop-grade lyric production suite: dual-engine local ASR (Whisper.cpp + Qwen3-ASR + ForcedAligner), an in-app **MCP (Model Context Protocol)** server for AI-assisted proofreading, keyboard-first auditioning, KTV practice/recording, and fingerprint-pinned LAN sync to mobile.

## Product Preview

<p align="center">
  <img src="docs/images/elysium-player-overview.png" alt="Elysium Player desktop music player and iPhone Media Hub pairing interface" width="100%" />
</p>

<p align="center"><em>Actual application screen — a debug/demo capture of desktop playback and synchronized lyrics alongside the mobile Media Hub.</em></p>

---

## Why Elysium Player

- **Local-first music library & playback** — Import local audio (FLAC, MP3, WAV, M4A, AAC, OGG), browse metadata and artwork, manage queues, favorites, playlists, and resume listening without any cloud account or subscription.
- **Keyboard-first lyric studio & instant audition** — Proofread synchronized lyrics at speed with risk-ranked review queues, line-level audition loops, ±100 ms start/end timing nudges, vocal/original stem toggling, and manual-edit protection.
- **Built-in Local MCP AI Proofreading Workbench** — Connect OpenCode, Cursor, Claude Desktop, or Claude Code directly to Elysium Player over loopback Streamable HTTP (`127.0.0.1`). Agents inspect risk queues, search/evaluate online lyrics, preview diffs, apply text/structure fixes with revision checks, and roll back via single-slot undo — while preserving your audio timeline and manual edits.
- **Dual-engine local ASR & vocal separation** — Desktop workflows combine Whisper.cpp and Qwen3-ASR with Qwen ForcedAligner, backed by FFmpeg audio normalization and automatic `htdemucs` vocal/accompaniment stem separation on Windows x64.
- **KTV practice & recording studio** — Switch seamlessly between original mix and accompaniment stems, monitor and record microphone input on supported desktop setups, manage take history, and export mixes/projects.
- **Encrypted desktop-to-mobile Media Hub** — Pair your phone over a private LAN or Tailscale using certificate fingerprint pinning and Bearer auth to stream or transfer tracks between desktop and mobile.

---

## Built-in MCP AI Proofreading Workbench

Elysium Player ships an embedded **MCP Streamable HTTP** server (`127.0.0.1` loopback only, fresh one-shot Bearer token per start, constant-time token verification, live session counter, and an interactive activity journal).

### Supported Clients (1-Click Copy in Workbench)

- **OpenCode 2.x** (`opencode.json` remote server snippet)
- **Cursor / Claude Desktop / generic Streamable HTTP clients** (`mcpServers` JSON)
- **Claude Code CLI** (`claude mcp add --transport http ...` one-liner)

### Exposed MCP Tools (11) & Prompt (1)

| Capability | Name | Purpose |
| --- | --- | --- |
| Discovery | `list_projects` | List local projects with stage, status, revision, and draft flag |
| Inspection | `get_draft` | Read full rows, timestamps, health diagnostics, and dual-engine alternatives |
| Prioritization | `get_review_queue` | Rank uncertain rows by risk (empty lines, low confidence, engine disagreement, timeline issues) |
| Online lookup | `search_online_lyrics` | Query LRCLIB, NetEase, and Kugou for candidate lyrics |
| Alignment | `evaluate_candidate` / `evaluate_reference_lyrics` | Score candidate coverage and compute in-place slot replacements (`replace`, `splitReplace`, `mergeReplace`) |
| Diffing | `get_row_diff` | Inspect character-level diffs and timing alignment per row |
| Automation | `auto_proofread_project` | Dry-run (`apply: false`) or apply end-to-end proofreading with timeline repair |
| Proposals | `propose_corrections` / `apply_proposal` | Submit reasoned row decisions (text/structure only; timing fields forbidden) and commit with `expectedRevision` |
| Recovery | `undo_last_proofread` | Restore the single-slot pre-write backup snapshot with optimistic revision guard |
| Built-in Prompt | `proofread_project_lyrics` | Invocable via `prompts/list` & `prompts/get` to run the full end-to-end proofreading workflow |

> **Safety guarantees:** The agent judges text and line structure only — it never overwrites timestamps directly or modifies manually edited rows. Every write requires `expectedRevision`, writes a provenance record, and stores a restorable backup snapshot.

---

## Keyboard-First Lyric Studio

Designed to cut manual proofreading time without leaving the keyboard:

| Shortcut | Action |
| --- | --- |
| `Space` | Audition / replay the active lyric line |
| `Enter` | Focus or commit inline text edit |
| `Alt+Enter` / `F9` | Confirm current line as reviewed and jump + audition next review-queue item |
| `Alt+←` / `Alt+→` | Nudge line start time by ±100 ms and immediately audition |
| `Alt+Shift+←` / `Alt+Shift+→` | Nudge line end time by ±100 ms and immediately audition |
| `Alt+V` | Toggle between vocal stem and original mix during audition |
| `Alt+R` | Jump to the next unreviewed high-risk line |

---

## Downloads & Platforms

Prebuilt binaries for Windows, macOS, iOS, and Android are published on the [**Releases**](https://github.com/BrainEno/ElysiumPlayer/releases) page with SHA-256 checksums.

| Platform | Release Artifact | Capabilities & Notes |
| --- | --- | --- |
| **Windows x64** | `ElysiumPlayer-<tag>-windows-x64-setup.exe` | Full player, lyric studio, MCP workbench, KTV studio, automatic `htdemucs` vocal separation, and Whisper.cpp + Qwen3-ASR (CUDA supported). |
| **macOS** | `ElysiumPlayer-<tag>-macos.dmg` | Full local player, lyric studio, MCP workbench, and supported desktop production workflows. |
| **Android** | `ElysiumPlayer-<tag>-android.apk` | Mobile player, library, synced lyrics, and LAN Media Hub sync. |
| **iOS** | `ElysiumPlayer-<tag>-ios-unsigned.ipa` | Mobile player, library, synced lyrics, and LAN Media Hub sync (unsigned IPA for sideloading / re-signing). |
| **Linux** | Build from source | Local playback and library (depends on installed audio backend libraries). |

---

## Build from source

1. Install Flutter **3.47.7** (pinned in [`.fvmrc`](.fvmrc)) so the bundled Dart SDK matches CI formatting.
2. Verify platform toolchains with `flutter doctor -v`.
3. Clone and restore packages:

   ```bash
   git clone https://github.com/BrainEno/ElysiumPlayer.git
   cd ElysiumPlayer
   flutter --version
   flutter pub get
   ```

4. Launch on your target device:

   ```bash
   flutter devices
   flutter run -d macos # or windows / linux / android / ios
   ```

### Platform Build Commands

```bash
# Desktop
flutter build windows --release
flutter build macos --release
flutter build linux --release

# Android (Windows helper writes APK + SHA-256 to release/android)
.\scripts\build_android_apk.ps1 -Mode release

# iOS (macOS with Xcode & CocoaPods)
cd ios && pod install && cd ..
flutter build ios --no-codesign
```

When opening the iOS project in Xcode, always open `ios/Runner.xcworkspace` rather than `Runner.xcodeproj`.

---

## Local ASR Requirements

Transcription and alignment runtimes and model weights are separate from everyday music playback. Use the in-app runtime setup flow on supported desktop platforms and allow sufficient disk space for models and normalized audio. Model downloads require internet access; inference runs locally once installed.

**Highest Quality** mode combines a full-song Whisper transcript with a Qwen3-ASR second opinion and forced alignment. Recognition output is always treated as a reviewable draft — never blindly assumed to be ground truth.

---

## Security & Trust Boundaries

### Media Hub Security

Media Hub sharing remains off until you explicitly confirm the sharing scope. Pairing pins the desktop's HTTPS certificate fingerprint, requests require Bearer authorization, and listeners bind only to detected private-LAN or Tailscale IPv4 addresses. Do not expose Media Hub to untrusted public networks. Incoming uploads validate audio filename extensions (`MP3`, `FLAC`, `WAV`, `M4A`, `AAC`, `OGG`); only pair with devices you trust.

### Local ASR Runtime Trust Boundary

The desktop app runs Qwen3-ASR and ForcedAligner in a child native process (`qwen3-asr serve`) over loopback HTTP:

- **Trusted caller:** Only the Elysium Player process that spawned the runtime. Other local processes, browser pages, and remote peers are untrusted.
- **Session authentication:** Each launch generates a fresh 256-bit secret via `Random.secure()` passed over **stdin** (`--lyricforge-session-stdin`) — never via CLI flags, env vars, URLs, or disk. Every request carries an HMAC-SHA256 signature over method, path, timestamp (±120 s), nonce, and body SHA-256.
- **Server identity & port ownership:** Every response is HMAC-signed by the runtime. The runtime binds `127.0.0.1:0` directly (`SO_EXCLUSIVEADDRUSE` on Windows; no `SO_REUSEPORT` on macOS/Linux) and fails closed if identity proof is missing or invalid.
- **Credential lifecycle:** The secret stays strictly in memory, is zeroed on close/failure/dispose, and EOF on stdin terminates the child process. Requires `asr-runtime-v3` (`tool/patches/qwen3-asr-session-auth.patch`).

---

## Development and Tests

Read [`CONTRIBUTING.md`](CONTRIBUTING.md) and [`AGENTS.md`](AGENTS.md) before opening a pull request.

```bash
flutter analyze --no-pub --no-fatal-infos lib test
flutter test
dart tool/work_log.dart check
```

### Project Layout

- `lib/features/` — Feature modules split into `presentation`, `domain`, and `data` layers.
- `lib/core/` — Shared infrastructure, design system tokens, responsive layout, and embedded MCP server (`lib/core/mcp/`).
- `packages/` — Maintained local plugin integrations/forks.
- `scripts/` — Build, quality-gate, and release verification helpers.
- `docs/` — Architecture, environment setup, work log, and engineering decisions ([`docs/INDEX.md`](docs/INDEX.md)).

---

## Scope and Limitations

Elysium Player is an actively developed open-source project. Automatic transcription and alignment are review aids and can miss words or misplace timestamps. Verify native audio, microphone latency, device pairing, and packaged ASR runtimes on your target machine before long recording sessions.

On Windows x64, lyric recognition first separates the lead vocal automatically (the fine-tuned htdemucs vocals model on ONNX Runtime, DirectML GPU with a CPU fallback); the separator is downloaded on first use, can be switched off in the recognition settings, and falls back to the original mix when it fails. The separated vocal is linked to the project and reused. The same separation writes the accompaniment (the mix without the lead vocal); it becomes the project's KTV accompaniment when the project has none of its own, and project details can generate it without recognising lyrics. Other platforms cannot separate yet. On desktop, project details can import an existing accompaniment file or an existing vocal stem into app storage; an imported vocal stem always takes precedence over automatic separation. The accompaniment can be used for KTV playback; the vocal stem is preferred for transcription and forced alignment. Choose tracks aligned with the original song: the app does not synchronize or verify their contents. The referenced file must be accessible for playback; otherwise use the original mix. If that project is already playing, switch to another song and reopen the project player to load the new track.

## License

Distributed under the [MIT License](LICENSE). Third-party dependencies and local plugin integrations retain their respective licenses.
