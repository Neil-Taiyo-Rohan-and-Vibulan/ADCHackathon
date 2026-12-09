# Data format (schema_version 1)

A release is a single JSON `BuildingDataset`. Keys are snake_case and dates are ISO-8601. The Swift source of truth is `Packages/TerpFinderCore/Sources/TerpFinderCore/Models.swift`, and the example is `Resources/synthetic_building.json`.

Top-level keys:
- `schema_version`
- `is_synthetic`
- `release`
- `building`
- `floors[]`
- `nodes[]`
- `edges[]`
- `rooms[]`
- `notice` (optional warning shown in the UI)

Rooms may carry `sign_facing_degrees` (optional): the map heading you face when reading the room's door sign
from the hallway (hallway → room). Used to set the compass from the start scan.

Floors may also carry `magnetic_north_map_heading_degrees` (optional): the map heading of magnetic north,
degrees counter-clockwise from +X. When absent the app assumes a north-up plan (101°: 90° plus Maryland's
~11° west declination) and corrects the rest while the user walks.

(2026-12-08: sign checkpoints, localization zones, spatial maps and reference images were removed with
ARKit. Old files that still contain those keys decode fine; the keys are ignored.)

Key rules (enforced by `DatasetValidator`):
- **IDs:** strings, unique per entity type (UUID strings in Supabase).
- **Floor scale:** `meters_per_pixel` must be greater than 0, and image size must be positive.
- **Edges:**
  - must reference existing nodes and must not be self-loops
  - weight must be positive, finite, and at least the straight-line distance minus 0.5 m
  - cross-floor edges must be `staircase` or `elevator`
- **Rooms:**
  - `room_number` is a string, so leading zeros are kept
  - it must be unique per floor (case-insensitive)
  - the doorway node must be on the same floor
- **Synthetic data:** `is_synthetic: true` datasets must have names that say they are not real.

Enum values:
- `node_type`: hallway, intersection, corner, doorway, entrance, staircase, elevator
- `edge_type`: hallway, doorway, staircase, elevator, ramp
- `accessibility_status`: verified_accessible, inaccessible, unknown
- `publication_status`: draft, validated, published, retired
