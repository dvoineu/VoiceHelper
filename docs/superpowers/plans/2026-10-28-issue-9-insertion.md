# Issue #9: Safe insertion and honest outcomes

Spec: https://github.com/dvoineu/VoiceHelper/issues/9. Base: a1f1d84be641a1f09f83b973c86be106768b221c.

## Design decisions

- Capture PID/bundle, focused AX element/window, safe role/editability and selection range at dictation start, before any permission/network await. Revalidate before mutation and each keystroke batch. Never activate an old app, move focus, read a whole document or insert into a secure/noneditable/unknown target. Secure Event Input also blocks automation.
- Off-main serial AX probe with bounded messaging timeouts; immutable AX handles cross that boundary only. MainActor owns lifecycle, events and pasteboard. A stale session/lease cannot start insertion.
- Return inserted / attemptedUnverified / requiresManualCopy / failed. Methods are explicit: Paste remains the existing default; Accessibility uses a selected-text setter. Keystrokes and Cmd+V alone are never verified. Optional “Verify inserted text” defaults off, explicitly allows reading only the inserted range (bounded 64 KiB); compare caret + exact range after insertion, never mutate/read the whole document.
- CG paste requires a known editable target; content verification alone requires consent. Without safe target metadata, retain the transcript and require manual copying. No automatic retry after any attempted AX/event write. Target all keyboard events to captured PID; check both down/up construction before posting. Remaining OS focus/event race is reported honestly and covered by conservative fallback.
- Keep every pasteboard item/representation. Detect changing/incomplete snapshots before replacement. Unverified/slow paste must not restore on a timer: keep a pending snapshot and expose explicit Restore Clipboard; restore automatically only after verification. Do not overwrite a newer user copy, and block another automated paste while an earlier one is unresolved. Copy Text uses a checked transaction and preserves prior content on failure.
- Persist only outcome/reason categories with the existing session; no AX handle, PID, document text or selection metadata on disk. Optional additive fields preserve v2 compatibility. Copy stays available after every refusal/failure; recognition retry still never inserts automatically.
- Existing user request authorizes implementation of the Issue. Routine implementation choices above are agent decisions within its scope; no additional design approval gate.

## Work and verification

- [x] RED/GREEN: target/focus/permission/secure/noneditable guards; verified/unverified outcomes; failed event creation; Unicode; cancellation/late response; no retry/duplicate.
- [x] Implement AX probe and insertion boundary; optional bounded verification, before-start target capture, persisted outcome and safe HUD/Dictations copy path.
- [x] RED/GREEN pasteboard: all formats/items, snapshot/read/write/restore failure, user copying mid-operation, delayed paste, unresolved prior paste.
- [x] Interface-naming: settings consent, honest statuses, copy/restore actions and error/empty states. Update diagnostics to report outcomes truthfully.
- [x] Full XCTest/packaging, signed build; record TextEdit, browser textarea/contenteditable, code editor/Electron and secure-field attempts with verified/unverified/manual paths. Terminal physical check waived by owner; positive compatibility gaps recorded in #18/#23. Focus A→B and permission/fault regressions pass.
- [x] Independent read-only review, resolve findings, report DoD evidence, update Issue/Project, create PR with Closes #9. Merge/Done remain pending owner authorization.

## Review focus

1. AX success can still be unverified; never fall back with a second mutation after an uncertain write.
2. An await must not let focus/cancellation change the target before events or AX mutation.
3. No document value/selection content is read for target discovery; only bounded inserted-range reading after explicit consent.
4. A slow paste cannot consume a restored old clipboard; newer user data must survive cleanup.
5. Outcome persistence, RAM fallback and retry must preserve the text without creating another insertion.

## Completion ledger

- 86 XCTest with real Tiny, 4 packaging checks, signed release, native TextEdit verified and native secure refusal. Safe fallback/unverified matrix is in docs/validation/2026-10-28-issue-9.md. Terminal physical check waived by owner ("сделай сам или прими как есть"); remaining positive compatibility belongs to #18/#23.
- Fresh independent review resolved lease/cancellation, uncertainty persistence, pending clipboard/quit, cached pasteboard threading, ownership marker, nil reads and false caret acknowledgement. Only content verification or explicit user action restores pending clipboard.
- Consent revocation cancels queued document reads and is rechecked after recognition; invalid/oversized AX ranges fail conservatively. Both have regressions.
- PR publication and Issue checklist tracked in GitHub; merge/Done remain pending owner authorization.
