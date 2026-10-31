# Sandbox insertion probe — Issue #94

**Throwaway native experiment, not VoiceHelper and not an App Store release.**
It isolates cross-app insertion from audio capture and recognition. It posts a
known test string; it does not record audio, load models, send Return, inspect
Accessibility fields, monitor keyboard input or use sandbox exceptions.

Build from the repository root with an existing stable local signing identity:

```sh
VOICEHELPER_PROBE_SIGN_ID='your local signing identity' zsh Prototypes/SandboxInsertion/build.sh
open 'build/sandbox-insertion-prototype/VoiceHelper Sandbox Probe.app'
```

The build intentionally refuses a silent ad-hoc fallback. It also refuses to
replace an existing probe bundle: quit it and move the generated bundle aside
before rebuilding. The production `build/VoiceHelper.app` is never replaced.
The source uses AppKit/Carbon/CoreGraphics only; whisper.cpp is not required.

## Run a test

1. Use a new, disposable document in TextEdit. Do not use a live message,
   password field or shell prompt that might receive unintended text.
2. Click **Check Permissions**. The initial denied case must leave the clipboard
   unchanged. **Request Paste Permission…** uses `CGRequestPostEventAccess`;
   the user controls the permission in macOS Privacy & Security → Accessibility.
   Restart the probe after granting it, then check again.
3. Physically focus the test document and press **⌃⌥⌘V**. A short delay after
   key release allows physical modifiers to lift before Command-V is posted.
   Compare the destination text with the probe log; an event-posted message
   alone does not prove insertion.
4. The countdown is another trigger: choose an already-running test app, click
   **Focus Test App and Paste in 5 Seconds**, and ensure its disposable field
   really has foreground focus. If the target loses foreground focus the probe
   refuses. macOS may deny a background activation request.
5. Verify the visible result, then **Restore Previous Clipboard**. The previous
   clipboard is held only in memory and restored only while the probe owns the
   current pasteboard change count; a newer copy is never overwritten. No
   automatic timed restoration is used because receipt cannot be confirmed.
6. Test a held shortcut, app/field switch, cancellation, and an external clipboard
   change. Repeat with a disposable browser field, Electron editor and a safe
   Terminal test receiver that cannot execute the payload. Preserve unknown
   results as unknown; do not treat a simulated background keypress as a
   physical global-shortcut test.
7. Quit the probe when finished and revoke its test permission if no longer used.

The global shortcut path pastes at delivery-time focus. It does not return to
the field where a hypothetical dictation started. Secure Input causes a global
refusal, without trying to find its owner. Missing editable focus and paste
acceptance cannot be inspected through the removed AX APIs. Manual copying of
the test string is available for recovery.

## Boundaries

The only entitlement is `com.apple.security.app-sandbox = true`. The container
path appears in the on-screen log. Inspect both the signed bundle and the
destination; a container path alone is not sufficient validation.

This experiment does not test microphone permission, local Whisper inference,
model import, a fresh macOS user profile, all keyboard layouts or App Review.
Passing insertion tests would justify a next prototype stage, not a claim that
the existing VoiceHelper implementation can be submitted unchanged.

References: [Issue #94](https://github.com/dvoineu/VoiceHelper/issues/94),
[Apple DTS on sandbox dictation](https://developer.apple.com/forums/thread/848711),
[CGPreflightPostEventAccess](https://developer.apple.com/documentation/coregraphics/cgpreflightposteventaccess()),
[CGRequestPostEventAccess](https://developer.apple.com/documentation/coregraphics/cgrequestposteventaccess()).
