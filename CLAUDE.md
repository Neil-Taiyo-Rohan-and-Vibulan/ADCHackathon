# TerpFinder: Claude instructions

Native iOS 17+ indoor navigation for one verified floor (Toll Physics). Full spec: `SPECIFICATION.md` (read only the sections you need).

- **Status and next task:** `docs/PROGRESS.md` (update it at every phase gate).
- **Layout:** `Packages/TerpFinderCore` holds pure Swift code with no UIKit, ARKit or SwiftUI: models, routing, geometry, OCR text matching, dataset validation. `TerpFinder/` is the iOS app, which handles UI, AR and Vision.
- **Tests:** `./scripts/test.sh`. Core tests run on the macOS host with `swift test`. Never claim simulator or AR results the environment didn't actually produce.
- **Coordinates:** `docs/ARCHITECTURE.md#coordinates`. The convention is `arPoint = R(theta)*mapPoint + t`, with AR horizontal = (x, -z).
- **Data contract:** `docs/DATA_FORMAT.md`. Change `Models.swift`, the docs and the fixture together.
- **Never:**
  - invent real Physics Building rooms or layout
  - commit signing team IDs, keys or captures
  - push or merge to main without the user's approval
- **Agents:** `.claude/agents/` (max 2 active; see AGENTS.md).
