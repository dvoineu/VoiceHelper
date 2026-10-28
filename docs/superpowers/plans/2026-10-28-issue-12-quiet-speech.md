# Issue 12: speech detection without silent data loss

> **For agentic workers:** Use superpowers:executing-plans inline; one fresh whole-branch reviewer before PR.

**Goal:** Preserve quiet speech/valid bracketed text, bound false positives on non-speech, and keep audio recoverable on empty/uncertain recognition.
**Spec:** https://github.com/dvoineu/VoiceHelper/issues/12. A focused reproducible corpus supplies the subset of #5 needed here; #5's full release/model benchmark remains open.
**Architecture:** Bundled, hash-checked Silero VAD v6.2.0 (MIT, official whisper.cpp GGML conversion) analyzes relative-level-normalized 16kHz PCM on a bounded serial queue. Energy is diagnostic, not an absolute speech gate. Native work checks cancellation between ≤1.024s audio blocks; uncertain assessment reaches ASR but never auto-inserts. Results/errors keep original audio until a nonempty accepted text checkpoint. No new session schema.
**Tech stack:** Existing SwiftPM/macOS13+/CWhisper/CryptoKit; no remote runtime calls for VAD.

## Global constraints / decisions
- Reuse the clean current checkout on fix/12-quiet-speech; main remains integration only.
- Do not add personal recordings or generated corpus audio to Git. Store text/recipes/hashes and aggregate/anonymous outputs; speech synthesized locally using installed Milena/Samantha/Whisper voices. Synthetic whisper is not a physical human-whisper test.
- Pin VAD repository revision 9ffd54a1e1ee413ddf265af9913beaf518d1639b, SHA256 2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987, MIT notice. The intentional ~864KiB public model is a runtime resource, not a personal ASR model.
- Detector output: speech / nonSpeech / uncertain. A short/failed/missing detector is uncertain; never classify uncertainty as silence. Known local marker only [BLANK_AUDIO] after trimming; preserve [TODO], [MUSIC], inline markers and cloud literal text.
- Start policy to validate before finalizing: normalize detector peak to0.5; speech probability≥0.5 for≥3 consecutive32ms frames; nonSpeech only maxProbability<0.1 with at least250ms audio; remaining cases uncertain. No ASR gain change until measurements justify it. Weak-signal diagnostics use original peak<0.01, never discard on that alone.
- Operational budgets: two admitted analyses maximum, bounded16,384-frame normalization buffer, CPU-only1thread, cancellation check each block; ≤2s added processing for600s PCM and p95≤100ms for ≤10s fixtures on declared Mac. Publish failures/adjustments rather than claiming universal accuracy.
- Off stays memory-only. Original PCM survives empty ASR, known blank marker and empty postprocessor output; uncertain text remains reviewable/copyable with audio, no automatic insertion. Keep #7 cancellation, #8 recovery and #11 budgets intact.
- UI uses interface-naming. Project In Progress until authorized merge; PR Closes#12 does not authorize merging.

## Review focus
1. Live Deepgram may already have final text while local assessment is quiet/uncertain; do not lose it or issue a second paid recognition.
2. Known/unknown bracket markers, whitespace-only results and postprocessor-empty text must not delete PCM or insert hallucinations.
3. Missing/corrupt bundled VAD must fall back to explicit review, never fatal Bundle.module lookup or silent success.
4. Cancellation/timeout/quit while VAD owns native state must neither free in use nor queue unlimited PCM.
5. Saved retries retain UUID/config/privacy, legacy schema2 rows load, and valid accepted results still release Off audio normally.

## Task 1: reproduce and preserve empty results
Files: AppState.swift, DictationLibrary.swift, SessionStore.swift, DictationSession.swift, DictationsView.swift; SpeechRecoveryTests.swift.
- [x] Write behavior tests for empty/whitespace, [BLANK_AUDIO], empty processor, Off/durable retry and no insert; watch failures against existing code.
- [x] Add typed speech failure/review codes and keep-audio checkpoint option; reject empty ASR before save, keep original audio through postprocessing, persist actionable status.
- [x] Run targeted recovery/cancellation tests; expected all pass, raw successful text/copy and PCM preserved on refusal. Commit.

## Task 2: detector, model resource and provider policy
Files: SpeechDetector.swift, SpeechRecognition.swift, WhisperModel.swift, WhisperLocalTranscriber.swift, AppState.swift, Package.swift, build.sh, Tests/packaging_test.py; SpeechDetectionTests.swift.
- [x] Failing behavioral tests: low-amplitude speech reaches actual provider boundary, nonSpeech refuses with retained audio, uncertain text requires review, short phrases not silently discarded, bracketed text survives; cancellation/queue admission.
- [x] Bundle pinned MIT model; support packaged .app and SwiftPM tests without dev-path fallback in packaged apps. Hash-check before C load, CPU1thread, serial bounded analysis with per-block cancellation.
- [x] Remove absolute peak gate and generic bracket strip; apply local-only known marker policy centrally; integrate both injected/real recognizers through one pipeline without double Deepgram request.
- [x] Tests pass; package resource availability/corruption/missing behavior and cancellation tested. Commit.

## Task 3: corpus and measured policy
Files: Tests/speech_corpus.py, Tests/VoiceHelperTests/SpeechCorpusTests.swift, Tests/Fixtures/speech-corpus.json; docs/validation/2026-10-28-issue-12.md.
- [x] Generate versioned anonymized RU/EN/mixed and synthetic whisper fixtures at gains1/.1/.01/.001, pauses/noise/short words; deterministic silence/noise/click/beep controls. Separate calibration and held-out bases. Audio only in /tmp or ignored scratch.
- [x] Run pinned baseline and candidate with actual Tiny/Large; record original ASR output, gate outcome, automatic/review/refused action, WER/CER, false-negative/false-positive rates and measured ASR/added/composed latency (not two end-to-end runs; no separate cold/warm release qualification). No private cloud keys or paid audio tests; protocol fixtures validate cloud pass-through/policy.
- [x] Choose final thresholds from calibration; publish holdout results (including failures) and detector CPU/RAM/cancel/600s bound. Do not redefine raw-ASR hallucination counts as insertion counts.
- [x] Update Issue12 acceptance evidence and #5 reusable-corpus note without closing #5. Commit.

## Task 4: verification, review and PR
- [x] Full regression with both real ASR models; applicable sanitizer/cancel/resource and packaging checks; release rebuild/signature/native microphone/UI status/copy/retry smoke. Natural human quiet/whisper qualification remains pending and blocks ready-for-review status.
- [x] Fresh independent whole-branch review; fix important findings with reproducing tests and a final green suite. Record remaining hardware/cloud qualifications honestly in linked Issues.
- [x] Publish validation and checked DoD for performed work only. Push Issue branch and create/attach PR Closes#12; keep Issue/Project In Progress awaiting owner merge. Draft [PR #35](https://github.com/dvoineu/VoiceHelper/pull/35) created; natural human quiet/whisper manual case remains unchecked in Issue/PR.
