# Local ASR & Vocal Separation Model Selection

> Last updated: 2026-12-22
> Scope: Technology selection for future accuracy/speed upgrades. **Current production code stays on Whisper large-v3 + Qwen3-ASR 1.7B + ForcedAligner 0.6B + HTDemucs-FT Vocals ONNX.** No Python may be added to the runtime architecture (`AGENTS.md`).

## 1. Current Baseline Stack & Observed Bottlenecks

| Component | Current Model / Runtime | Observed Role & Strengths | Observed Weaknesses (from `app.log` & real song outputs) |
| --- | --- | --- | --- |
| Primary ASR (RTX 5080 default) | `whisper.cpp` (`whisper-cli.exe`) + `ggml-large-v3.bin` | Broad 90+ language coverage, reliable segment timestamps, `--max-context 0` + `--suppress-nst` + `--split-on-word` (`whisper-lyrics-v3`) | ~124 s wall time per song on RTX 5080 without VAD; decodes silence/instrumental intros/outros; still occasionally merges 2 short clauses or mishears rare singing phrasing |
| Second-opinion ASR & Alignment | `qwen3-asr-rs` (`qwen3-asr.exe`, CUDA/BF16) + `Qwen3-ASR-1.7B` + `Qwen3-ForcedAligner-0.6B` | ~36 s wall time per song on RTX 5080; strong CJK/dialect/multilingual accuracy; provides word-level timestamps | Returns `unscored` line confidence (fixed rescue guard in `HighQualityTranscriptionService`); occasional chunk-boundary stray punctuation (`!He asked...!!!`); zero-length aligner clusters on repeated chants |
| Vocal Separation | `lyricforge-separator.exe` (ONNX Runtime DirectML) + `htdemucs_ft_vocals.onnx` | Zero-Python native Windows execution, GPU accelerated | Residual guitar/drum bleed and harmony attenuation on dense rock tracks (e.g., *Roadhouse Blues*, *Riders On The Storm*) degrade both ASR engines |

Measured `app.log` timings (2026-12-22, *My Wild Love*, RTF 0.90 total):
- `whisper-cli.exe` (`large-v3`): `124,276 ms` (77% of total time)
- `qwen3-asr.exe` (`1.7B` + `0.6B` aligner): `36,229 ms` (22% of total time)

## 2. Candidate Evaluation (No-Python Runtime Constraint)

| Candidate | Category | Key Advantage for Lyrics | Native / Zero-Python Path | Limitations / Risks | Priority |
| --- | --- | --- | --- | --- | --- |
| **Silero VAD (`ggml-silero-v5.1.2.bin`)** | Pre-ASR VAD gating | `whisper-cli.exe` **already ships with `--vad` / `--vad-model` support**; skips intros, guitar solos, and silence before decoding → cuts hallucinations & runtime significantly | Native in existing `whisper-cli.exe` (zero binary changes!) | Threshold tuning required so soft/breathy vocals (e.g., *Riders On The Storm*, *Passage Brady*) are never clipped | **P0 (Quick Win)** |
| **Mel-Band-RoFormer / BS-RoFormer (ONNX)** | Vocal Separation | State-of-the-art SDR for lead-vocal extraction over `HTDemucs-FT`; cleaner stems directly reduce CER/WER of *both* Whisper & Qwen | Exported ONNX graph loaded via existing `lyricforge-separator.exe` (ONNX Runtime DirectML/CUDA) | Larger VRAM & slower per-song separation; verify DirectML operator compatibility and ONNX license | **P1 (Highest Accuracy Lever)** |
| **Whisper `large-v3-turbo` (`ggml`)** | Primary/Fast ASR | 4–6× faster decoding than `large-v3` on `whisper.cpp` with near-`large-v3` accuracy for EN/ZH | Drop-in `ggml` model swap in `whisper-cli.exe` | Slightly weaker on low-resource languages and heavily stylized singing vs full `large-v3`; benchmark before replacing default | **P1 (Speed/Quality Option)** |
| **FireRedASR (AED / LLM)** | CJK/EN ASR | Very strong Mandarin/English robustness under heavy background music/noise interference | Requires native C++/ONNX export or `sherpa-onnx` support before shipping (no Python runtime allowed) | Immature standalone Windows CUDA/ONNX runtime packaging compared to `whisper.cpp` | **P2 (Research)** |
| **SenseVoice-Small (`sherpa-onnx`)** | Lightweight Multilingual ASR | Extremely fast CJK/EN/JA/KO/YUE decoding with built-in punctuation/event tags | Native `sherpa-onnx` C++/Dart FFI / CLI | Weaker lyric accuracy than `large-v3` / `Qwen3-ASR-1.7B`; best suited for CPU-only / mobile quick-draft tiers, not Highest Quality desktop | **P2 (Mobile/CPU Tier)** |
| **NVIDIA Parakeet-TDT 0.6B v2 / Canary-Qwen 2.5B** | Fast English/EU ASR | Extremely high RTFx and top speech-benchmark English WER; `parakeet-cli.exe` exists in the local whisper.cpp ecosystem | Native `parakeet-cli.exe` (already present in `b5130` build directory) | CTC/TDT architecture is speech-biased and struggles on stretched vowels/melisma; English/European only | **P2 (English Rap/Spoken Option)** |
| **VocalParse (Qwen-based SVT)** | Singing Voice Transcription | Specifically trained for singing voice (interleaved lyrics + MIDI pitch + note duration) | Would need `qwen3-asr-rs` / Candle/GGUF adapter porting | Current open checkpoints focus primarily on Mandarin pop; unproven on rock/English/Japanese | **P3 (Watchlist)** |

## 3. Recommended Upgrade Roadmap & Benchmark Gates

Before switching **any** default model, run `tool/lyric_benchmark_workflow.dart` across the manually verified multi-language corpus (English rock, Mandopop, Japanese, Cantonese, breathy vocals) and require:

1. **P0 — Enable Silero VAD in `whisper-cli.exe`**:
   - Ship pinned SHA-256 `ggml-silero-v5.1.2.bin` in managed runtime.
   - Gate: ≥20% lower Whisper runtime, no increase in missed lyric lines (recall delta ≥ 0.00), lower hallucination/boilerplate count.
2. **P1 — Evaluate `Mel-Band-RoFormer` ONNX vs `HTDemucs-FT`**:
   - Run identical songs through both separators + same Whisper/Qwen pipeline.
   - Gate: ≥15% relative CER/WER reduction on dense tracks without regressing quiet/breathy tracks.
3. **P1 — Add optional `whisper large-v3-turbo` profile**:
   - Offer as a "均衡快速" desktop profile while keeping `large-v3` for "最高质量" unless turbo matches or beats it on CER/WER.
4. **P2 — Evaluate `FireRedASR` & `SenseVoice-Small` via native runtimes only**:
   - Adopt only when a reproducible zero-Python Windows/macOS native binary + SHA-256 release pipeline exists.
