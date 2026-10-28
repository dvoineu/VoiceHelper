# Issue 11: bounded dictation resources

> **For agentic workers:** Use superpowers:executing-plans. Implement inline, with one fresh whole-branch reviewer at the end.

**Goal:** Bound capture, HTTP/WebSocket transport and cached native model lifetime without silent truncation or changing memory-only privacy.
**Architecture:** Keep bounded PCM for local inference; generate HTTP multipart through a bounded stream pair, never a plaintext spool file. Reserve WebSocket bytes before dispatch, including in-flight sends. All native model load/free/inference stays on its serial queue.
**Tech Stack:** SwiftPM, AVFoundation, URLSession, Dispatch, whisper.cpp; macOS 13+.
**Spec:** https://github.com/dvoineu/VoiceHelper/issues/11 (acceptance criteria and DoD).

## Global Constraints
- Existing cancellation, recovery, insertion and retention semantics must hold. No new dependencies, raw audio files, secrets or content logs.
- Capture: 600 seconds / 9,600,000 mono Float32 frames (38.4 MB payload); max converted block 65,536 frames. At the boundary, stop with an explicit interrupted status and preserve the captured prefix for manual recovery; never recognize/insert automatically.
- WebSocket: at most 512 KiB admitted audio, including dispatcher closures and in-flight send; max individual chunk 64 KiB, oldest unacknowledged audio age 5 seconds. No waiting for network on audio thread. A terminal failure is reported once.
- HTTP: 64 KiB stream transfer buffer plus 32 KiB encoding chunks, no full WAV/multipart materialization; bound decoded response to 1 MiB. Regeneration for a body replay cancels the previous producer. Reject cross-origin redirects.
- Model: unload after 300 seconds of idle or warning/critical memory pressure, on the same serial queue as inference; never free an active native context. At most two admitted inference jobs; shutdown rejects new jobs.
- UI copy uses interface-naming. Project stays In Progress until authorized merge and verification.

## Review Focus
- Limit arriving simultaneously with Stop must remain an interruption with complete accepted prefix (Task 1).
- Network send never completes / callback arrives after abort; byte reservations and age timer must remain bounded and cannot become success (Task 2).
- HTTP consumer stops reading during stream generation; cancellation must terminate producer and keep audio off disk (Task 3).
- Pressure/idle eviction racing queued/cancelled inference or shutdown must never free in use or double free (Task 4).
- Older saved recordings above the new capture budget remain manually recoverable; retry/file input must not create unlimited transport queues (Tasks 2–4).

## Task 1: capture budget and recovery
**Files:** AudioCaptureEngine.swift, AudioRecorder.swift, AudioDeviceManager.swift; ResourceBudgetTests.swift, AudioLifecycleTests.swift.
**Interfaces:** AudioCaptureBuffer init gains maxSamples default 9,600,000; AudioRecorder injects same budget. AudioInterruption gains recordingLimit. Existing Recording and SessionStore interfaces remain.
- [ ] Add failing tests: exact/crossed boundary, many subsequent blocks, source converter tail capped, single notification, cancel/restart; AppState prefix retained and no ASR/insertion in Off and encrypted retention.
- [ ] Run filtered tests: expected boundary assertions fail before implementation.
- [ ] Implement bounded append/drain, reserve fixed PCM capacity; cap conversion allocation. Add precise limit message using existing recovery guidance.
- [ ] Filtered tests pass; capture 30-minute-equivalent input stops at 10 minutes and later blocks allocate no growing buffer.
- [ ] Commit `fix: bound dictation capture and preserve limit recovery`.

## Task 2: WebSocket admission and age
**Files:** DeepgramStream.swift, ResourceLimits.swift; StreamResourceTests.swift; AppState.swift/DictationLibrary.swift for error identity.
**Interfaces:** StreamQueueLimits(maxBytes:maxChunkBytes:maxAge:), stream pendingAudioBytes diagnostic; ResourceLimitError.streamBacklog.
- [ ] Add failing tests with stalled transport: pre-dispatch admission, in-flight counted, oversize, age despite receive keepalives, concurrent flood, late completion after close, recovery/new stream.
- [ ] Verify RED, implement admission lock + terminal latch + oldest timer, verify GREEN.
- [ ] Ensure non-live replay waits for bounded send acknowledgement or fails explicitly; it cannot silently lose audio.
- [ ] Commit `fix: bound streaming audio backlog and send age`.

## Task 3: bounded HTTP multipart stream
**Files:** MultipartAudioBody.swift, OpenAITranscriber.swift; MultipartAudioTests.swift, HTTPDeadlineTests.swift.
**Interfaces:** MultipartAudioBody stores immutable shared samples plus small headers; makeStream returns input and cancellable producer. HTTP operation owns/cancels producer on every terminal path.
- [ ] Failing tests for byte-exact WAV/multipart, partial reads, max chunk allocation, cancellation while consumer stalled, response limit, Unicode/HTTP errors/deadlines.
- [ ] Verify RED, implement stream pair + producer run loop and delegate body regeneration; keep original deadline ownership and no plaintext disk writes; GREEN.
- [ ] Real localhost HTTP upload verifies complete body and cancellation, not just URLProtocol mocks.
- [ ] Commit `fix: stream multipart audio within a bounded memory budget`.

## Task 4: safe model cache eviction and job admission
**Files:** WhisperLocalTranscriber.swift; ModelLifetimeTests.swift, WhisperCancellationTests.swift.
**Interfaces:** injectable model backend (load/infer/free) owned by WhisperEngine queue, idleTimeout default 300, handleMemoryPressure() queues release; pending jobs bounded to 2 before retaining queued PCM.
- [ ] Failing deterministic tests: load once across nearby inferences; idle release/reload; pressure cannot free active backend; switch, cancellation, failed load and shutdown; admission overflow releases waiter immediately.
- [ ] Verify RED; implement queue-owned eviction timer, memory-pressure source and bounded admission; GREEN.
- [ ] Run real Tiny and Large v3 Turbo public JFK inference, pressure unload/reload, cancellation recovery; applicable sanitizer stress.
- [ ] Commit `fix: release idle models safely and bound inference admission`.

## Task 5: measurement, packaging and final review
**Files:** Tests/VoiceHelperTests/ResourceSoakTests.swift; docs/validation/2026-10-28-issue-11.md, README.md.
- [ ] Record baseline and post-change generated PCM 1/10/30 minute equivalents plus paced soak where practical: RSS, payload/queue/encoder budgets, CPU/thermal and post-error reuse. Clearly distinguish accelerated audio duration from elapsed time. No claim of minimum hardware validation on this 36 GiB Mac.
- [ ] Full regression suite with real Tiny, packaging tests, release app build/signature, native microphone smoke and UI error/recovery checks.
- [ ] Fresh reviewer inspects whole branch against Issue and plan; reproduce and fix important findings with regression tests.
- [ ] Update Issue acceptance/DoD honestly with evidence/limitations, push branch and create PR linking Issue. Do not merge or mark Done.
