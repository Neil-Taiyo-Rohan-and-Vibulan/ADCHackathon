# Architecture

## Layers
| Layer | Location | Notes |
|---|---|---|
| Pure core | `Packages/TerpFinderCore` | Models, `Geometry` (Vec2, pixel↔map), `Routing` (heap, Dijkstra, maneuvers, progress), `Tracking` (step detector, compass model, hallway-graph tracker), `Navigation` (catalog, planner, arrow guidance), `Dataset` (codec, checksum, validator). No UIKit/CoreMotion/SwiftUI. Tested with `swift test`. |
| App | `TerpFinder/` | SwiftUI. `Navigation/NavigationSession` reads CoreMotion (device motion at 50 Hz, `xMagneticNorthZVertical`) and drives the core tracker; `NavigationView` is the Find My-style arrow. |

The camera (AVFoundation + Vision OCR, no ARKit) is used only at the start, to read the door sign of the room you're next to (`SignScanner`).

## Position tracking (phone held flat)
1. **Start:** the camera reads the door sign of the room you're next to (`RoomSignMatcher`: whole-token match, the same
   number read twice within 2.5 s, ambiguous reads ignored). The tracker starts at its doorway node. The camera's
   compass heading at that moment (`CompassMath`, from gravity + magnetic field) and the room's `sign_facing_degrees`
   set the compass (`CompassModel.fromSign`), unless that disagrees with the expected value by more than 45°
   (an oblique read). "Pick room manually" is the fallback.
2. **Steps:** vertical acceleration (user acceleration projected on gravity) → peak detector → one step of 0.7 m.
3. **Heading:** top-of-phone compass heading via `CompassMath` (degrees clockwise from magnetic north) → map heading via `CompassModel`
   (`mapHeading = northMapHeading − compass`).
4. **Map matching:** each step moves the user along the current hallway edge (if the heading is within 50° of it),
   through junctions onto the best-aligned corridor, and never off the graph.
5. **Corner snap:** a heading that fits no direction of the current hallway jumps to a junction within 4 m whose
   corridor fits — this is how stride-length errors are corrected.
6. **Compass self-correction:** steps within 25° of a hallway ≥ 3 m long nudge `northMapHeading` toward the hallway
   direction (gain 0.1, capped at ±50° total). The learned value is saved per floor.
7. **Routing:** the route is recomputed from the tracked position after every step (automatic rerouting).
8. **Manual fixes:** "Rescan sign" (position + compass), "I'm at…" (position), and "Align" (point the phone at a door
   down the first hallway to set the compass in one tap).

## Coordinates
- **Map frame:** metres, X right, Y up, heading measured counter-clockwise from +X. The origin is stored per floor.
- **Pixel → map:** `mapX = (pixelX − originX) · mpp`, `mapY = (originY − pixelY) · mpp` (image Y points down).
- **Arrow:** relative bearing = target heading − phone map heading; positive = turn left; drawn with `.rotationEffect(.radians(−bearing))`.

## Routing
- Dijkstra on a binary heap; neighbours sorted so ties resolve the same way.
- Inactive edges and non-positive/non-finite weights are dropped. Optional verified-accessible-only policy.
- Same-floor only. A mid-edge start respects edge direction.
- Maneuvers: under 25° straight, 25–60° slight, 60–150° turn, over 150° U-turn.
