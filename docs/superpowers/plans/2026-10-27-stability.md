# VoiceHelper stability implementation plan

> **For agentic workers:** Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Fix the ten findings from the review, brand the app, rebuild it, and verify its lifecycle and transcription.

**Architecture:** Preserve the SwiftPM executable; use an AppKit NSApplication/NSStatusItem lifecycle and hosted SwiftUI settings/HUD. Make asynchronous session ownership explicit, serialize the streaming transport, and add narrow injectable boundaries for regression tests. Keep models and existing user preferences intact.

**Tech Stack:** Swift 5 language mode, macOS 13+, SwiftPM, XCTest, AVFoundation, whisper.cpp.

**Spec:** The review and user's explicit instruction to implement all findings in this chat.

## Global constraints

- Canonical visible name: VoiceHelper; apply interface-naming to new messages.
- macOS 13 minimum for both Swift and native libraries.
- No changes to API keys, permissions, downloaded models, or external services for tests.
- Preserve the previous app until the new bundle is built and signed successfully.
- No Git repository exists; retain a source backup in /tmp instead of commits/worktrees.

## Review focus

- Cancelled startup must not start a microphone or overwrite a new session.
- Final audio and server errors must survive stream completion in order.
- Clipboard items and all representations must survive insertion.
- Failed downloads, cancelled downloads, and failed key updates must preserve valid data.
- App termination must release the Whisper context before native Metal teardown.

## Tasks

- [x] 1. Add permanent regression tests; run existing review reproductions red before changing behavior.
- [x] 2. Repair recording ownership, final audio delivery, stream ordering/errors/timeouts, and Whisper shutdown.
- [x] 3. Preserve pasteboard data; validate downloads; update Keychain atomically; expose shortcut/save/download errors.
- [x] 4. Add VoiceHelper menu title, accessible labels, reliable settings/reopen behavior, and a generated native app icon.
- [x] 5. Repair signing fallback, align deployment targets, and stage/verify the bundle before replacing the previous build.
- [x] 6. Run the full regression suite and release build, test real local inference and orderly exit, inspect the bundle and GUI.

## Execution ledger

- Authorized implementation follows the concrete findings in the prior review; no additional approval gate is needed.
- Backup: /tmp/voicehelper-before-fixes-20261027.
- Prior review reproductions: /tmp/voicehelper-review (four failing runtime tests plus signing fallback).

- Task 1–5: complete. Added XCTest and packaging regressions; rebuilt and signed the staged app.
- Ruling: Disable optional ggml BLAS to retain macOS 13.0 compatibility (its Accelerate calls require 13.3); Metal and CPU backends remain enabled.
- Found and fixed an additional CWhisper relative-header defect exposed by importing the executable from tests.
- Real local test reproduced Metal teardown abort. A synchronous final cleanup fence prevents repeated AppKit termination requests from overtaking queued context release; autorelease pools drain native temporary resources.
- Verification so far: 10 XCTest cases, 3 packaging cases, 3 real Tiny-model transcription/exit cycles pass.

- Task 6: complete. 13 strict-concurrency XCTest cases and 3 packaging regressions pass. Three Tiny and one selected Large v3 Turbo real transcription/exit cycles pass with model release confirmed.
- Runtime discovery: prior status item visibility was persisted false. SwiftUI scene restoration also exposed an AppGraph update loop. Replaced that scene lifecycle with an NSStatusItem using stable autosaveName VoiceHelper, explicit visibility, a real Edit menu, and a single hosted settings window.
- Deferred termination caused a lost reply on the native run loop; synchronous serialized Whisper shutdown now completes before returning terminateNow.
- Independent review findings addressed: overlapping clipboard ownership, pending clipboard restoration on quit, late inference after shutdown, and standard editing key equivalents.
- GUI checked: app icon/title, all four settings tabs, Cmd+A/paste in a non-secret field; original model/provider restored. Permissions and API keys were not changed. Idle UI process sampled at 0.0% CPU after more than two minutes.
- Final evidence logs: /tmp/voicehelper-review/final-build.log, final-tests.log, final-smoke-0.log through final-smoke-2.log, large-turbo-smoke.log.

- Final hardware smoke: --record-test captured microphone samples for 350 ms, discarded them, and exited 0. CUA synthetic global shortcuts did not exercise Carbon, so this signed-bundle diagnostic covers the physical audio engine directly.
- Final GUI: native settings reopened successfully via Finder; final signature verified. Added --record-test for future hardware checks.
