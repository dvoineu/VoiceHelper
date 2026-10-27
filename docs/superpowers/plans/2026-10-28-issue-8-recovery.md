# Issue #8: Durable dictations and recovery

Spec: https://github.com/dvoineu/VoiceHelper/issues/8
Base: bbc4b5d01269077c25b25b0c8e7b2a7cedcd39bf

## Design and scope

- Add a serial SessionStore, independent of MainActor and the audio render thread. Store immutable redacted recognition settings, authenticated audio frames and atomic session state. Scan per-session directories instead of trusting a single global index. Keep a previous state checkpoint and recover authenticated journal prefixes after interrupted writes.
- Encrypt persisted metadata/text/audio with AES-GCM using a random device-only Keychain key. Never persist API keys, URL credentials/query/fragment or raw server errors. Restrict directory/files to 0700/0600 and exclude recovery data from backup. Keychain read errors must not silently replace the key.
- Saving defaults to Off (RAM only, until quit). Explicit modes: audio/text for 24 h; or text for 7 d with audio for 24 h. Deletion/shorter retention is explicit in UI. Existing histories are not silently removed to admit new work: purge expired entries, enforce a 256 MiB store budget and 64 MiB/session audio limit, surface errors and retain a bounded RAM fallback for copy.
- Journal converted 16-bit PCM on a bounded writer queue, coalesced for approximately one-second durable checkpoints; stop flushes the tail before recognition. A crash restores only complete authenticated frames and marks the dictation interrupted. A damaged mutable manifest falls back to the immutable header/previous checkpoint; future schemas are preserved and reported.
- Save raw/processed transcript before any insertion attempt. Storage failure preserves an explicitly unsaved in-memory result with Copy Text, rather than silently discarding it. Off mode performs no filesystem/Keychain writes.
- Add Dictations in Settings and the menu. List saved/unsaved entries, status, actual provider/model/endpoint, transcript and actions: Recognize Again, Copy Text, Delete Dictation. Retry requires explicit confirmation for a cloud request, uses original settings and current provider key, updates the same UUID, rejects concurrent retry and never inserts old text automatically.
- Preserve Issue #7 session generation/cancellation semantics. Recording cancellation discards the draft; recognition cancellation preserves recoverable audio according to policy; cancellation during typing preserves the completed text. Shutdown drains pending persistence alongside native cleanup under the existing three-second watchdog.
- This implements only the history/retention prerequisites of #4; broader privacy controls, diagnostics/export and provider security remain separate Issues.

## Work / checks

- [x] RED/GREEN SessionStore: atomic checkpoints, fresh-instance recovery, partial journal frames, corrupt metadata, schema v1 migration/future-schema preservation, missing/locked key, permissions and encryption.
- [x] RED/GREEN retention/quota/deletion: disabled mode writes nothing; TTL applies after restart/policy change; disk-full/fault boundaries preserve the last good checkpoint and RAM copy path.
- [x] Integrate bounded PCM journaling and lifecycle ownership, including stop/cancel/quit. Test late callbacks, storage failures, pipeline error/cancellation and shutdown drain.
- [x] Integrate same-session retry with configuration snapshot/current credentials, explicit cloud confirmation, no duplication/no automatic insertion; test 401/429/503/offline/insertion failures.
- [x] Add Dictations UI and retention controls with interface-naming, empty/error/unsaved states, keyboard access and explicit deletion consequences.
- [x] Process-level crash/restart and 60-second public-fixture failure → restart → retry; validate zero automatic retries, same UUID and preserved result. Signed bundle/GUI/hardware smoke and full existing regression suite.
- [x] Fresh independent read-only review, resolve findings, publish verification report. Issue/PR publication is tracked in GitHub with Closes #8; merge-dependent DoD stays pending until owner authorization.

## Review focus

- Audio callback must not wait for crypto, disk, Keychain or MainActor; bounded pending bytes and explicit checkpoint failure.
- A cancelled/deleted/expired session cannot be resurrected by a queued append or late retry response.
- Disk failure/partial write must preserve prior committed audio/text and an honest unsaved result.
- Startup never auto-sends recovered speech, never auto-pastes, and never replaces a missing/unavailable encryption key.
- Cancellation, shutdown, retention changes and duplicate retry must preserve session ownership and drain ordering.

## Execution ledger

- Initial code has only in-memory recording/results; no session store or recovery UI. #4 is open, so the minimal privacy prerequisites above are included without closing its broader scope.
- Use existing clean checkout on an Issue branch to reuse native build/model assets. Implement in this session; a fresh reviewer will inspect the final diff.

- Completed: encrypted store, lifecycle checkpoints and leases, bounded audio journal, explicit retry/UI, retention/delete, 64 regressions including real Tiny and subprocess SIGKILL, 4 packaging checks, signed build, GUI/microphone and manual 60 s offline/restart/retry. See docs/validation/2026-10-28-issue-8.md. Fresh reviewer findings were fixed and regression-tested.
