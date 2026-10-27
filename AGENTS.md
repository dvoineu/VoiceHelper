# VoiceHelper agent instructions

Repository: https://github.com/dvoineu/VoiceHelper
Project: https://github.com/users/dvoineu/projects/20

## Required development workflow

1. Before changing code, configuration, or documentation, find or create a GitHub Issue in this repository. Track bugs, feature requests, refactors, and unresolved project questions in Issues. Record the scope and acceptance criteria; update an existing matching Issue instead of duplicating it.
2. Add the Issue to the VoiceHelper Project. Use `Todo` for queued work, `In Progress` while implementing or reviewing, and `Done` after the linked PR is merged and verified. Close questions with the decision recorded in the Issue.
3. Make changes on an Issue branch: `fix/<number>-<slug>`, `feat/<number>-<slug>`, or `chore/<number>-<slug>`. Keep `main` as the integration branch; never push commits directly to `main`.
4. Run checks appropriate to the change and review the diff for credentials, recordings, models, and generated artifacts before committing. Include verification results and remaining limitations in the PR.
5. Push the branch and open a pull request targeting `main`. Use `Closes #<number>` when the PR completes the Issue, or `Refs #<number>` for partial work. All changes, including agent instructions and workflow configuration, go through a PR. Merge only with user authorization and passing applicable checks; creating a PR does not authorize merging it.
6. Record newly discovered out-of-scope work in separate Issues and add them to the Project. If GitHub is unavailable, report the blocker and preserve local work for the same Issue/PR workflow when access returns.

The initial source import predates this workflow. Branch protection availability depends on the GitHub plan; these rules apply even when server-side enforcement is unavailable.

## Interface naming

When creating, changing, or reviewing user-facing UI, use the global `interface-naming` skill before finalizing feature names, navigation labels, section titles, settings, buttons, toggles, alerts, paywalls, onboarding, empty states, destructive actions, or other visible text.
