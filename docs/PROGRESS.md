# Progress

## Phase 0: environment and feasibility (in progress, awaiting human device tests)

**Environment (verified 2026-12-05 on the Claude Mac)**
- Xcode 27.2 (27B52), Swift 6.4.2 (language mode 5), iOS 27.2 platform and iPhone simulators installed. The minimum iOS for the app is still 17.0.
- Not installed: the `gh` CLI, Codex CLI and XcodeGen.
  - The Xcode project is hand-written, and only the integration owner edits it.
  - Codex review is a manual handoff until someone authorizes it.
- Repo: `Neil-Taiyo-Rohan-and-Vibulan/ADCHackathon`, which was empty. Work is on `feature/phase0-foundation`, not pushed.

**Decisions**
- Pure logic lives in the local SwiftPM package `TerpFinderCore`, so it can be tested on the Mac host.
- Signing goes in a git-ignored `Config/Signing.local.xcconfig`, so students don't conflict.
- IDs are strings (UUIDs in Supabase; readable IDs in the synthetic fixture).
- Subagent `effort` is set from the documented frontmatter; it is left off Haiku because support is unverified.

**Automated results** (`./scripts/test.sh`)
- `swift test`: 29/29 passed.
- `xcodebuild build` (generic iOS): succeeded.
- `xcodebuild test` (iPhone simulator): 29/29 passed.

**Human tests pending:** P1–P5 in `docs/TEST_PLAN.md`. The first human test is cross-device relocalization in one corridor (P3/P4) plus OCR (P1).

**Next task (after approval):** Phase 1–2. Repository abstraction (bundled/cached), manual localization flow, 2D floor-plan view with the route drawn on it, and the navigation state machine with tests.

**Open blockers:** none for coding. Pushing needs GitHub authentication (`brew install gh && gh auth login`) and the user's approval.
