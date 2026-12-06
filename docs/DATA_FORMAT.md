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
- `checkpoints[]`
- `localization_zones[]`
- `spatial_maps[]`
- `reference_images[]`

Field lists follow the spec's DATABASE section.

Key rules (enforced by `DatasetValidator`):
- **IDs:** strings, unique per entity type (UUID strings in Supabase).
- **Floor scale:** `meters_per_pixel` must be greater than 0, and image size must be positive.
- **Edges:**
  - must reference existing nodes and must not be self-loops
  - weight must be positive, finite, and at least the straight-line distance minus 0.5 m
  - cross-floor edges must be `staircase` or `elevator`
- **Rooms:**
  - `room_number` is a string, so leading zeros are kept
  - it must be unique per floor after normalization
  - the doorway node must be on the same floor
- **Checkpoints:**
  - `normalized_sign_text == SignText.normalize(sign_text)`
  - the node and room must be on the same floor
  - `scan_x/y` and `expected_heading` are the user's **standing** pose
- **Zones:** at least 3 finite polygon vertices.
- **Spatial maps:** `sha256_checksum` is 64 lowercase hex characters. The transform direction is map → AR.
- **Synthetic data:** `is_synthetic: true` datasets must have names that say they are not real.

Enum values:
- `node_type`: hallway, intersection, corner, doorway, entrance, staircase, elevator
- `edge_type`: hallway, doorway, staircase, elevator, ramp
- `accessibility_status`: verified_accessible, inaccessible, unknown
- `publication_status`: draft, validated, published, retired
