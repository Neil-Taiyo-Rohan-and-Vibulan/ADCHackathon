# Test plan

## Automated (`./scripts/test.sh`)
1. `swift test` runs the core package tests on the macOS host.
2. `xcodebuild build` builds the app for a generic iOS device without signing.
3. `xcodebuild test` runs the same core tests on the first available iPhone simulator.

The simulator has no camera or ARKit tracking, so AR and OCR are only tested on real phones.

Covered so far:
- **Routing:** heap order and ties, weights, directed and disabled edges, invalid weights, start = destination, unreachable routes, mid-edge starts, accessibility and cross-floor policy, maneuvers, route progress, a performance check on a 1,600-node grid.
- **Geometry:** pixel ↔ map conversion, angle wrapping, rotation direction, transform inverse, AR projection and too-steep rejection, single checkpoint at 90°, two-checkpoint fit with short-baseline and inconsistency rejection, least squares with noise and held-out points, degenerate and scale-mismatch rejection.
- **Data:** fixture validation and routing, codec round trip, SHA-256 known answer, validator negative cases, cross-floor connector rule.
- **Signs:** normalization (leading zeros, no letter/digit substitution), whole-token matching, observation tracker (repeat count, time window, ambiguity).

## Phase 0 human device tests (record results in PROGRESS.md)
For every run, record:
- device and iOS version
- build SHA (`git rev-parse --short HEAD`)
- expected vs. actual result
- time taken
- issues

| # | Test | Steps | Pass if |
|---|---|---|---|
| P1 | Sign OCR | Open Probe and point the dashed box at a printed "S101" from about 1.5 m | "Confirmed checkpoint syn-c-s101" appears within about 5 s. Try 10 real room signs too and note the OCR text (no frames are saved). |
| P2 | Arrow anchoring | Wait for tracking: normal, tap **Arrows**, then walk past them | Arrows stay fixed on the floor and point where you were facing. Note whether they were floating or on the floor. |
| P3 | Same-phone relocalization | Walk one corridor until mapping shows mapped, tap **Save map**, **Reset**, then **Load map → This phone's** | "Relocalized in X s · marker restored ✓" within 15 s |
| P4 | Cross-device relocalization | Share the map (share icon → AirDrop) to phone B, then Load → Import file on phone B | Same as P3, on phone B |
| P5 | Interruption | Lock the phone during P2 or P3 | Arrows hide and the status says calibration is stale |

Never mark these as passed without a person actually running them.
