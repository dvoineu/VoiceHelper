# Security Policy

Frazia handles sensitive macOS capabilities — Microphone access, Accessibility text insertion, macOS Keychain storage, local model downloads, and built-in software updates — so security reports are taken seriously.

## Supported Versions

| Version | macOS | Security Updates |
| --- | --- | --- |
| `1.2.x` (latest) | macOS 15+ (Apple Silicon) | Supported |
| `1.1 (11)` | macOS 13–14 (Apple Silicon) | Legacy maintenance only |
| `< 1.1 (11)` | — | Unsupported |

## Reporting a Vulnerability

**Please do not report security vulnerabilities through public GitHub Issues or Discussions.**

Instead, use GitHub's built-in **Private Vulnerability Reporting**:

- **[Report a vulnerability privately](https://github.com/dvoineu/VoiceHelper/security/advisories/new)**

When submitting a report, please include:

- A clear description of the vulnerability and potential impact.
- Step-by-step reproduction instructions or a minimal proof of concept.
- Affected Frazia version, macOS version, and Mac architecture.
- Any suggested fix or mitigation (optional).

Please remove personal API keys, voice recordings, and private dictated text from logs or attachments before sending.

## Security Architecture & Boundaries

Frazia is designed around these core invariants — regressions against any of them are treated as security-relevant bugs:

- **Offline & RAM-only by default:** Local recognition modes do not transmit audio over the network. With **Save dictations → Off — memory only**, audio lives in RAM only during recognition and is discarded immediately afterward.
- **Encrypted optional History:** When History saving (24 h / 7 d) is explicitly enabled, recordings and transcripts are encrypted with **AES-GCM** using a key stored only in your macOS Keychain (`0700`/`0600` permissions, excluded from backups).
- **Secure input & focus guard:** Frazia refuses automatic text insertion when macOS Secure Input is active (password fields) or when the target window/field changes mid-dictation.
- **Verified app updates:** Sparkle 2 updates require **both** a valid Ed25519 signature (`SUPublicEDKey`) **and** strict Apple Developer ID Designated Requirement verification matching the running bundle's identifier and Team ID before replacing `Frazia.app`.
- **Verified model downloads:** All local speech and text-cleanup models download from immutable pinned Hugging Face commits with file-size and SHA-256 verification.
- **No sensitive data in analytics:** Official builds never include speech, recognized text, clipboard contents, target app names, URLs, error strings, or credentials in PostHog events (see [docs/analytics-contract.md](docs/analytics-contract.md)).
