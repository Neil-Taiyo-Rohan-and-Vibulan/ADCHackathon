# Progress

## 2026-12-08: pivot to camera-free tracking
- Removed ARKit, RealityKit, Vision, sign OCR, wall/two-sign/turn calibration, the Phase 0 probe and the
  checkpoint/zone/spatial-map/reference-image data. Field tests showed AR calibration pointing 45–90° off.
- New: step detection + compass (phone flat) + hallway-graph map matching + corner snapping + compass
  self-correction (see ARCHITECTURE.md). Home screen: Building, Starting room, Destination.
- J-W floor 1 scale now from a measured corridor (west wing 159.8 ft on the UMD Facilities plan tool).
- Core tests: 30/30 on the Mac host. Not yet tested walking in the building.
- **Next:** Johnson-Whittle floor 6 dataset — needs the floor 6 plan with room numbers (the FM measurements
  give the corridor lengths: 159.8, 128.5, 60.5, 94.4 ft). Then a walking test.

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

**Human device tests (2026-12-05, iPhone 17 Pro, iOS ?, build 8df949f; reported by Neil)**
| Test | Result | Notes |
|---|---|---|
| P1 sign OCR (printed S101) | PASS | Confirmed checkpoint. Real-sign accuracy not yet measured. |
| P2 arrow anchoring | PASS | Arrows held position. Floor vs. floating not recorded. |
| P3 same-phone relocalization | FAIL → fix pending retest | Status said "marker NOT seen". Cause: race in the probe (map saved before the marker was registered; result decided before the restored anchor arrived). Fixed; needs a retest. |
| P4 cross-device relocalization | NOT RUN | Needs a second phone. |
| P5 interruption | PASS | Arrows hidden and status showed calibration stale. |

Not measured yet: OCR time, relocalization time.

**Next task (after approval):** Phase 1–2. Repository abstraction (bundled/cached), manual localization flow, 2D floor-plan view with the route drawn on it, and the navigation state machine with tests.

**Open blockers:** none for coding. Pushing needs GitHub authentication (`brew install gh && gh auth login`) and the user's approval.
