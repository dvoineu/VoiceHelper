# Issue 13: responsive, recoverable keystroke insertion

> **For agentic workers:** Use superpowers:executing-plans inline; one fresh whole-branch reviewer before PR. The detailed Issue is the implementation spec; execute the user's requested fix/verification/PR without additional design-approval rounds.

**Goal:** Keep 24,000 UTF-16-unit typing responsive/cancellable, stop on target/session changes, preserve Unicode and report interrupted dispatch honestly with the full original transcript.
**Spec:** https://github.com/dvoineu/VoiceHelper/issues/13
**Architecture:** MainActor owns AppKit/pasteboard/CGEvent and one lazy UTF-16 chunk loop; existing serial AX probe supplies destination validation. A separate execution lease is revoked on cancel/quit; verification consent remains independent. Interrupted typing stores dispatch progress and reason in optional schema2 fields; dispatch never means confirmed delivery.
**Tech stack:** SwiftPM/macOS13+/Swift concurrency/CGEvent; no dependency or provider changes.

## Global constraints / decisions
- Existing #9/#7 already use Task.sleep8ms and validate target/Unicode; do not claim the original Thread.sleep bug still exists.
- Reuse clean current checkout on fix/13-responsive-typing, base main27b3fd9. No main commits, worktree or dependency copy.
- Main-thread heartbeat budget p95≤50ms/max≤100ms for24000UTF16 on declared Mac; cancellation≤500ms; no new chunks after session revocation/capture returns late. Native OS scheduling is not guaranteed by injected tests.
- Keep24-unit chunks without surrogate splits; lazy iteration and one total count. Inject only external event dispatch/pacing/capture, not typing policy.
- Interrupted typing displays Typing stopped, preserves full text, gives explicit destination/duplication guidance, never automatically resumes/replays. Counts describe sent UTF16, not actual inserted characters.
- Existing schema2 rows still load; new optional typing-progress metadata survives encrypted restart. Old readers may show generic unconfirmed state. No transcript/document-value read without existing verification consent.
- Use interface-naming; keep Issue/Project In Progress until authorized merge. Manual Esc via GUI may be unavailable; record it unchecked, never infer prior waivers apply.

## Review focus
1. Cancel/quit before first post or after a posted chunk; queued AX capture returns after a new dictation starts.
2. Same-app different window/field/document/caret, secure input/permission revoke and event creation failure after a prefix.
3. Completed dispatch while verification/storage still awaits; no confirmed-delivery claim from posted counts.
4. Durable/Off recovery, old schema2 fields absent/malformed progress, and cancellation cannot overwrite a later dictation outcome.
5. Emoji at24-unit boundary, ZWJ/combining/CRLF order, selected-range replacement and zero/one/many chunks; no clipboard regression.

## Task 1: interrupted typing outcome and single paced loop
Files: TextInjector.swift, InsertionTarget.swift; Tests/VoiceHelperTests/TypingInsertionTests.swift and existing typing tests.
- [x] RED tests against real TextInjector for target/event failure after prefix, revoked execution during suspended capture, cancel while pacing; original code must fail missing precise outcome/lease contract.
- [x] Add TypingProgress(sentUTF16,totalUTF16), InsertionOutcome.typingInterrupted(progress,reason), cancelled reason and localized honest status/guidance. Preserve existing outcome codes.
- [x] Route production insert through typeOut with lazy24-unit iterator, one total count, external pacing closure default8ms, preflight and cancellation/lease checks immediately before posting; progress callback after successful post.
- [x] GREEN targeted tests; Unicode and real production24000-unit heartbeat/cancel benchmark. Commit.

## Task 2: session lifetime and durable recovery
Files: AppState.swift, DictationLibrary.swift, DictationSession.swift, SessionStore.swift, DictationsView.swift; TypingRecoveryTests.swift.
- [x] RED real controller+store tests for cancel/restart/quit after prefix; retain full raw/processed text, stopped outcome/reason/progress, no late chunks to next target. Test old schema2 and invalid optional progress fallback.
- [x] Create/revoke per-insertion execution lease independent of verification; track progress only for the current session. Cancel/quit enqueue final interrupted outcome with existing preservation operation before releasing the session.
- [x] Persist optional progress, derive Typing stopped and existing Copy Text behavior. No automatic remainder/full replay; cancellation returns idle promptly without awaiting AX.
- [x] GREEN recovery and existing cancellation/insertion/clipboard suites. Commit.

## Task 3: final verification, review and PR
- [x] Full regression with Tiny/Large, applicable TSan, packaging, release build/signature; measured24000-unit runloop responsiveness and cancellation, public Unicode corpus/order.
- [x] GUI positive Type insertion, long input/cancel/window-switch/retained copy/status where permitted. Record unsupported physical Esc/profile conditions and link #18; no unverified checks marked passed.
- [x] Fresh whole-branch review, one RED→GREEN important-fix pass and final green suite. Record measured evidence/DoD in docs/validation/2026-10-28-issue-13.md and Issue13.
- [x] Audit diff/secrets/artifacts, push Issue branch, create/attach PR Closes#13, Project In Progress/P1/Stability; do not merge.

Published PR #37; positive native short/24000 verified by app and short by CUA, physical target change verified by interrupted outcome plus owner confirmation. Final physical Esc/Inserting/stopped/full-copy is explicitly owner-attested; no independent stopped-record snapshot. Original Paste setting restored. Broader matrix #18 and unrelated fixture cleanup #36 remain open; Issue13/PR In Progress awaiting review/authorized merge.
