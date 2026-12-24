# Contributing to Frazia

Thank you for your interest in contributing to **Frazia**! Contributions, bug reports, translations, and ideas are welcome in both **English** and **Russian**.

## Ways to Contribute

- **Ask questions or share ideas:** start a thread in [GitHub Discussions](https://github.com/dvoineu/VoiceHelper/discussions).
- **Report a bug or propose a feature:** open an [Issue](https://github.com/dvoineu/VoiceHelper/issues/new/choose) using the matching template.
- **Report a security vulnerability:** use [Private Vulnerability Reporting](SECURITY.md) — never post exploits or credentials publicly.
- **Submit code or documentation:** follow the Pull Request workflow below.

## Local Setup

See the **[Development Guide](docs/DEVELOPMENT.md)** for full build instructions, project layout, tests, and diagnostic launch flags.

Quick start on macOS 15+ (Apple Silicon, Xcode with Swift 6.2, `cmake`):

```bash
git clone https://github.com/dvoineu/VoiceHelper.git
cd VoiceHelper
./build.sh
open 'build/Frazia Dev.app'
```

`./build.sh` creates an isolated `build/Frazia Dev.app` (`dev.voicehelper.VoiceHelper.dev`) that never overwrites `/Applications/Frazia.app`, keeps production Accessibility permissions intact, and disables analytics.

## Pull Request Workflow

1. **Start with an Issue:** find an existing [Issue](https://github.com/dvoineu/VoiceHelper/issues) or open a new one describing the scope and acceptance criteria before making changes.
2. **Work on a dedicated branch:** branch off `main` using `fix/<issue>-<slug>`, `feat/<issue>-<slug>`, or `chore/<issue>-<slug>`.
3. **Keep changes focused:** follow existing Swift/SwiftUI conventions and avoid bundling unrelated refactors.
4. **Run checks before committing:**
   ```bash
   swift build --build-tests -c debug
   python3 -B Scripts/run-tests.py
   python3 -B Tests/test_driver_test.py
   python3 Tests/packaging_test.py
   python3 Tests/site_test.py
   node Tests/site_analytics_test.mjs
   ```
5. **Audit your diff:** make sure no credentials, API keys, voice recordings, downloaded models, or local `build/` artifacts are included.
6. **Open a Pull Request targeting `main`:** reference the Issue (`Closes #<number>` or `Refs #<number>`) and include your verification results and any remaining limitations.

For repository-specific rules followed by maintainers and coding agents, see [AGENTS.md](AGENTS.md).
