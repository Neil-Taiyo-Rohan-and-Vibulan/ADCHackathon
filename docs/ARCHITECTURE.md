# Architecture

## Layers
| Layer | Location | Notes |
|---|---|---|
| Pure core | `Packages/TerpFinderCore` | Models, `Geometry` (transforms, alignment), `Routing` (heap, Dijkstra, maneuvers, progress), `SignText` (OCR normalization/matching), `Dataset` (codec, checksum, validator). No UIKit/ARKit/SwiftUI. Tested with `swift test`. |
| App | `TerpFinder/` | SwiftUI views; `Probes/` is the Phase 0 AR + Vision + ARWorldMap feasibility probe. |
| Later phases | `TerpFinder/{Services,Localization,Navigation,AR,Mapper}`, `supabase/`, `tools/` | These are created when their phase starts, not before. |

The app uses one shared `ARSession`. OCR reads frames from that session at about 3 fps with only one request in flight. Every async result carries a session ID, and results from an older session are dropped. Everything runs on-device; the backend (Phase 5) only serves published datasets.

## Coordinates
- **Map frame:** metres, X right, Y up, heading measured counter-clockwise from +X. The origin is stored per floor.
- **Pixel → map:**
  - `mapX = (pixelX − originX) · mpp`
  - `mapY = (originY − pixelY) · mpp` (image Y points down)
- **ARKit world:** Y is up and the camera looks down −Z.
  - Horizontal position: `(worldX, −worldZ)`.
  - Heading: the camera forward vector (`−column2`) projected onto the horizontal plane. It is rejected when less than 50% of the vector is horizontal.
- **Alignment (map → AR):** `ar = R(θ)·map + t`, with `R = [[cos −sin],[sin cos]]`.
  - **One checkpoint:**
    - `θ = observedARHeading − knownMapHeading`
    - `t = observedAR − R·knownMap`
    - The known pose is where the user **stands**, not where the sign is.
  - **Two checkpoints:** rotation comes from the displacement between the points, translation from their centroids. Rejected if the baseline is under 3 m or the distances disagree (more than 0.75 m or 15%).
  - **3+ control points:** 2D Kabsch fit with fixed scale. Reports RMS and held-out error. Rejects clustered points and scale more than 10% off.
- **Invalidation:** a transform is only valid for the AR session it was computed in, so arrows need `LocalizationEstimate.allowsWorldArrows`.

## Routing
- Dijkstra on a binary heap.
- Neighbours are sorted so ties always resolve the same way.
- Inactive edges and edges with non-positive or non-finite weights are dropped.
- Optional policy: only verified-accessible edges.
- Same-floor only in the MVP.
- A mid-edge start respects edge direction.
- Maneuver thresholds: under 25° is straight, 25–60° is slight, 60–150° is a turn, over 150° is a U-turn.
