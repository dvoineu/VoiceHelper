# Issue #7: Cancellation and deadlines

**Goal:** cancel every existing dictation stage without stale insertion; bound provider waits and application shutdown.

**Spec:** https://github.com/dvoineu/VoiceHelper/issues/7

**Architecture:** session ownership remains on MainActor. Transports own their deadlines and cancel exactly once. Whisper keeps all C context operations on its serial queue; a lock-protected job signal bridges task cancellation to native abort callbacks. Shutdown signals jobs immediately, drains asynchronously, and uses `_exit` after a three-second grace period if native code cannot return safely.

**Constraints:** macOS 13+, existing SwiftPM architecture, no credentials/audio in fixtures or reports. Existing recovery/history and target-verification issues remain separate. An already dispatched paste cannot be retracted; cancelling typing stops the remaining characters and reports possible partial insertion.

## Work and verification

- [x] Reproduce cancellation during transcription and before Deepgram finish; watch regression tests fail.
- [x] Add session-owned recognizer/processor/insertion seams; invalidate ownership before cancelling tasks; test 100 cancel/restart cycles, late replies, mic permission, processing and pre-insertion races.
- [x] Make keystroke insertion asynchronous/cancellable with Unicode boundaries; keep atomic paste semantics and clipboard restoration.
- [x] Implement HTTP connection-progress (15 s), idle (30 s), overall (120 s) deadlines and preserve CancellationError. Test hanging connection, stalled response and periodic progress exceeding overall budget.
- [x] Implement Deepgram connection (15 s), I/O idle (30 s), session overall (1800 s), finalization (5 s) deadlines; task cancellation closes transport/continuation once. Observe failures while recording.
- [x] Implement queued/active Whisper cancellation and overall deadline (180 s), using encoder/ggml abort callbacks. Keep job/callback data alive until the native call returns. Pin the existing dependency revision used to validate this ABI.
- [x] Make application termination asynchronous with a three-second forced-exit fallback; test repeated quit, native drain and uncooperative worker paths.
- [x] Run regression/packaging suites, real local-model cancellation and restart, local HTTP/WebSocket fault fixtures, signed bundle/settings UI smoke, and fresh whole-branch review.
- [x] Physical global Esc verification: owner confirmed recording and recognition cancellation in this task (“Проверил: обе стадии отменяются”).
- [x] Publish evidence and completed checkboxes in Issue #7; open a PR with Closes #7: https://github.com/dvoineu/VoiceHelper/pull/30 (ready for review after owner confirmation). Merge-dependent DoD remains pending until the owner authorizes merge.

## Review focus

- Cancellation before a continuation is installed and after it completes must never resume twice.
- An old task's defer/error/progress must not reset a new recording or stream.
- Timeout must stop underlying work, including queued native jobs, rather than merely abandoning an await.
- Native callback pointers must remain valid after Swift waiter cancellation; free only on the inference queue.
- Shutdown and typing must not block the main run loop; force-exit skips C++ destructors when a worker fails to drain.

## Progress / decisions

- Baseline d8736d8: cancel ignores transcribing; Esc disabled during recognition; HTTP 300 s; native inference only checks cancellation before queueing; quit synchronously waits for the C worker.
- Work uses the existing clean checkout on an Issue branch so the installed native build/model test assets can be reused. Implementation is performed in this session; a separate final reviewer checks the full diff.
- Postprocessing currently has no user-facing implementation. A default identity processing boundary permits cancellation verification without introducing the separate text-cleanup feature.
- Signed-process QA exposed a modal-loop hang missed by unit-only review. Added RED/GREEN coverage for a watchdog that remains armed after native drain; reply delivery now uses AppKit modal run-loop modes and acknowledges only at willTerminate.
- Final evidence: docs/validation/2026-10-27-issue-7.md (37 XCTest, 4 packaging, real Tiny/Large cancel/reuse and signed microphone/quit smokes). Physical Esc is now confirmed; review/merge and Project Done remain tracked in Issue #7.
