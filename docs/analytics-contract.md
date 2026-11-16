# Frazia analytics contract

Issue #119; epic #118. Collection policy updated by #159 on 2026-11-16:
production website and app analytics run by default without an opt-in prompt.
This supersedes the earlier consent-gated collection policy. Reporting and
identity limitations below still apply.

Project setup observed on 2026-11-02: EU Cloud project 331823, ingest host
`https://eu.i.posthog.com`, Free plan selected with no card requested. The
project's public write-only token is available in its PostHog project settings.
Web autocapture, web vitals and session replay were verified disabled in project
settings; SDK-side defaults and heatmaps still require verification during
integration. The project had no events at the time of setup.

## Objective

Use one PostHog Cloud Free project to measure unique visitors through the ordered
funnel: website visit → DMG/ZIP download click → first app launch → first
successful non-trial dictation. A first launch is a proxy for installation; a
click does not prove that the download finished. Browser visitors and app
installations are pseudonymous identifiers, not verified people.

## Events

Names below are the proposed explicit event names. Automatic event capture and
session replay must be disabled. All events carry `schema_version` (1),
`source` (`web` or `app`) and `environment` (`production` or `test`). App
events also carry `app_version`. The SDK's distinct ID is a random browser or
installation ID, never a hardware fingerprint. Each logical app event has a
stable random event ID and original occurrence timestamp so retries can be
deduplicated. Verify the actual SDK ingestion semantics before shipping.

| Event | When | Additional allowed properties |
| --- | --- | --- |
| `site_visited` | Public landing page is viewed; exclude identity handoff | `language`, bounded `referrer_category` (`search`, `github`, `social`, `other`, `unknown`) |
| `download_clicked` | Actual DMG or ZIP link clicked, not the link to the page section | `format` (`dmg`, `zip`), `release_version` |
| `app_first_observed` | First launch observed by analytics on this installation | `install_class` (`new`, `existing`, `unknown`), `link_state` |
| `setup_outcome` | Setup completed or skipped | `outcome` (`completed`, `skipped`) |
| `setup_error` | A setup action fails, not repeated polling | bounded `stage` (`microphone`, `accessibility`, `provider`, `model`) and `error_code` (`permission_not_granted`, `tcc_reset_requested`, `rejected`, `offline`, `download_failed`) |
| `dictation_finished` | Recognition ends or is cancelled, once per operation | `context` (`trial`, `regular`), `recognition` (`success`, `empty`, `failed`, `cancelled`), `delivery` |
| `dictation_error` | A dictation operation fails | `context`, bounded `stage` and `error_code` categories; never an error message or HTTP status |

Setup errors cover an unsuccessful microphone authorization request, ungranted
Accessibility setup or explicit TCC reset during onboarding, provider check
rejection or offline result, and a local model download failure. Report a given
`stage:error_code` pair at most once while a setup window is open; do not send
raw provider responses, hostnames, model errors, install paths, bundle IDs, code
signatures, `tccutil` output, or permission polling. An open Accessibility
settings screen does not itself prove a denial: for `stage=accessibility`,
record `tcc_reset_requested` only when the user clicks **Reset & Request
Again…**, and record `permission_not_granted` only if Accessibility is still
untrusted when the user skips setup from the Accessibility step or closes the
setup window after initiating an Accessibility action (opening Accessibility
settings or requesting a TCC reset). Closing the window to resume later before
initiating an Accessibility action does not emit an error.

UTM values must be length-limited and restricted to explicitly configured
campaign values; omit unknown values rather than forwarding arbitrary input.
Do not collect arbitrary URLs, paths, query strings, referrer paths, or fragments.
No event may include speech, recognized text, clipboard contents, target app or
document, credentials, error messages, or stack traces. Inspect both explicit
properties and SDK-added defaults before release.

`recognition=success` means a non-empty result is available to the user. The
first such `regular` event is activation, including when delivery requires
manual action. Trial, empty, failure and cancellation do not activate. Map
`InsertionOutcome.inserted` to `verified`, `attemptedUnverified` to
`unverified`, `requiresManualCopy` to `manual`, `failed` to `failed`, and
`typingInterrupted` to `interrupted`. Use `not_attempted` where applicable.
Delivery is independent of recognition; never claim unverified insertion was
confirmed. Do not transmit typing progress or reason strings.

## Identity and reporting

The website and app do not share an ID automatically. Issue #122 must validate an
explicitly initiated handoff and PostHog identity merge, including events sent
before linking, without registration, IP matching or fingerprinting. A browser
handoff is a candidate, not a completed solution. Missing, rejected or ambiguous
links stay unlinked; never infer a match. Report linked, unlinked and unknown
installations and the linked share alongside the funnel. Count unique IDs per
step, not event totals, and exclude test traffic.

Classify existing installations from reliable pre-analytics local state; absence
of such evidence is not proof of a new user. Use `unknown` when classification
is ambiguous. Never classify an update of a known existing installation as new.
Define and test the exact migration evidence with #121 before implementation.
Reinstallation or clearing storage may create a new ID.
The installation ID and first-observed marker survive app restarts and updates.
Removing app data or browser storage may create a new identity and count the
same physical installation/browser again; do not interpret it as a new person.
Legacy `analytics.allowed` and `frazia-analytics-choice` values no longer gate
collection. Events from before collection began are not reconstructed.

The initial conversion window is 14 days; reporting timezone is Europe/Minsk.
Setup completion and trial success are separate diagnostics, not required
steps: someone who skips setup can still activate. D1 and D7 retention count a
subsequent successful regular dictation on the next or seventh calendar day
after activation, respectively. Exclude cohorts that have not had the complete
observation day. Preserve original timestamps for offline events.

## Collection controls and operations

The production website sends explicit visit and DMG/ZIP-click events on load
and click without a consent action. The signed production app starts observation
on normal launch and records subsequent setup, dictation and bounded errors.
Previously saved allow/decline preferences do not control the new policy.
RU/EN UI describes automatic collection; it does not claim the stable IDs are
fully anonymous. This product decision is not a legal-compliance determination.

Debug/dev builds, diagnostic arguments, CI, previews and local websites must not
send production events. Browser storage failures and network errors must not
block downloads or dictation. The app keeps a bounded persistent offline queue,
reuses event UUIDs/timestamps on retry, and cancels delivery on shutdown without
dropping queued events. No capture is backfilled for earlier onboarding.
Only the public project token may ship in clients; administrative keys must
never be embedded.

Browser/app linking still requires the explicit linking action and a matching
unexpired, single-use state. The browser must have a valid visitor ID and a
download click from the preceding 24 hours. It no longer requires an obsolete
consent flag. Homebrew/direct GitHub downloads are outside `download_clicked`.

Use the Free plan with no payment card or paid features. As stated on the
[pricing page](https://posthog.com/pricing) when this contract was drafted,
the free allowance is 1 million analytics events per month, with one year of
event retention; events over the limit on the free plan are dropped. Recheck
terms during setup. Set usage notifications and monitor volume; for example,
10,000 users emitting 50 events each would use 500,000 events per month, before
other traffic. This estimate is not a reservation or a guarantee of usage.

## Release gates

- Verify PostHog Free project access and settings with the owner; no account
  access or project setup is claimed by this draft.
- Verify SDK defaults, allowed event properties, retry deduplication and
  privacy controls using captured synthetic payloads.
- Test identity handoff with two users and unmatched cases; show coverage and
  do not label aggregate GitHub release download counts as a per-user step.
- Verify funnel and D1/D7 with controlled timestamps and mature cohorts. Record
  the first production version and date; historic activity is not reconstructed.
