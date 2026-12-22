# Lyric Recognition & Proofreading Benchmark Workflow

A reproducible three-stage CLI benchmark for measuring recognition accuracy,
one-click proofreading quality, timeline safety, auditionability, and live MCP
agent automation end-to-end.

## Stages Measured per Song

1. **Raw ASR** — Direct output from `HighQualityTranscriptionService`
   (`whisper-cli.exe` + `qwen3-asr.exe`), or a previously captured
   `LyricDocument` JSON via `--reuse-asr`.
2. **One-Click Proofread** — `OnlineLyricMatcher` + `OneClickProofreadUseCase`
   (including mechanical cleanup, loop check, time-anchored slot replacement,
   split/merge replacement, and conservative timeline repair).
3. **Live Loopback MCP Round-Trip** — Starts an in-process `McpServer` on
   `127.0.0.1`, connects via real HTTP POST JSON-RPC (`initialize` →
   `tools/list` → `list_projects` → `get_draft` → `evaluate_reference_lyrics` →
   `auto_proofread_project`), and verifies backup snapshot, provenance record,
   and `timelineIssueCount == 0`.

## Metrics

- **CER (folded)**: Script-folded character error rate against the reference lyrics.
- **WER**: Token/word error rate using the shared `LyricTokenizer`.
- **Token F1**: Bag-of-tokens precision/recall harmonic mean.
- **Timeline Issues**: Count reported by `LyricTimelineValidator`.
- **Auditionable Ratio**: Fraction of lines where `LyricAuditionWindowService`
  allows bounded single-line audition (`canAudition == true`).

## Usage

### Single song (fresh ASR)

```powershell
dart run tool/lyric_benchmark_workflow.dart eval-song `
  --audio "D:\music\My Wild Love.mp3" `
  --ref "C:\path\to\refs\my_wild_love.txt" `
  --title "My Wild Love" `
  --artist "The Doors" `
  --language en `
  --settings "$env:APPDATA\BrainEno\Elysium Player\transcription_settings.json" `
  --out "C:\path\to\benchmark\out"
```

### Single song (reuse saved `LyricDocument` JSON)

```powershell
dart run tool/lyric_benchmark_workflow.dart eval-song `
  --audio "D:\music\My Wild Love.mp3" `
  --ref "C:\path\to\refs\my_wild_love.txt" `
  --reuse-asr "C:\path\to\saved_raw_asr.json" `
  --out "C:\path\to\benchmark\out"
```

### Summarize all songs into Markdown

```powershell
dart run tool/lyric_benchmark_workflow.dart summarize `
  --dir "C:\path\to\benchmark\out" `
  --markdown "C:\path\to\benchmark\report.md"
```
