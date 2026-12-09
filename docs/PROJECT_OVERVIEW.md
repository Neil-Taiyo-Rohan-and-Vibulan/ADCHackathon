# Room Radar: project overview

*Written 2026-12-08 for the team. Describes the code on `main` (merge of pull request #1). Some older docs (README, ARCHITECTURE) still describe earlier versions; this file is the current picture.*

---

## 1. In one sentence

Room Radar is an iPhone app that gives Google Maps-style, turn-by-turn walking directions *inside* a building. You scan the room sign next to you, pick where you want to go, and follow a red line and white turn arrows on the real floor plan, including down the stairs to another floor.

The pilot building is **Johnson-Whittle Hall, floors 5 and 6**. (The code and Xcode project are still called `TerpFinder`; only the name you see on the phone changed to Room Radar.)

---

## 2. The problem

- **GPS stops at the front door.** Apple Maps and Google Maps can get you to a building, but inside, GPS is too weak and too imprecise to tell which hallway you're in, let alone which floor.
- **Room numbers don't say where a room is.** Buildings have confusing layouts, wings added over decades, stairwells in odd places, and numbering that skips around.
- **Everyone has been lost indoors.** New students, visitors, people going to office hours or an event in an unfamiliar building wander the halls, ask strangers, and arrive late.
- **Existing indoor-positioning setups need hardware.** Bluetooth beacons, Wi-Fi fingerprinting, or UWB anchors cost money and have to be installed and maintained in every building. We want something that works with **only the phone and a floor plan**.

---

## 3. The solution: what the user does

1. **Choose a building and a destination room** on the home screen (searchable lists).
2. **Tell the app where you are.** Point the camera at the room number sign next to you; the app reads it on the phone (text recognition) and starts you at that door. Or tap "Pick room manually".
3. **Follow the map.** A dark version of the real UMD Facilities floor plan shows:
   - a **red route line** to the destination,
   - a **gold arrow marker** for you, moving as you walk,
   - a **white turn arrow** drawn on the map at each upcoming turn,
   - a **black banner** at the top: "24 m · Turn left", the room you're heading to, and metres left.
   The map rotates so the route always points up (like car navigation); a button switches to north-up.
4. **Change floors.** If the room is on another floor, the route first leads to the stairs. There, a card says **"Take the stairs down to Floor 5"** and navigation **pauses**. When the phone's barometer senses you've moved about one floor (≥ 2.2 m of height change), it switches to the Floor 5 map and continues. There's also an **"I'm on Floor 5"** button in case the barometer misses it.
5. **Arrive.** "You've arrived at 5101". If you aren't actually there yet, "Not here yet? Set my room" lets you correct your position and keep going.

Fixes you can make while walking: **Rescan sign** (read another room sign) and **I'm at…** (pick the room you're next to).

**Privacy:** everything runs on the phone. Camera frames are only analysed live and are never saved or uploaded. No account, no server calls.

---

## 4. How it works (the technical idea)

### 4.1 The building as a graph
Each floor is modelled as a **graph** laid over the floor plan:
- **Nodes** are points in the hallways: corners, intersections, and one in front of each room's door (plus staircase nodes).
- **Edges** connect nodes along hallways, with their length in metres. Two **staircase edges** connect floor 6 to floor 5.
- **Rooms** point to their doorway node.

Coordinates are in **metres** on a per-floor map (X right, Y up). Each floor plan image has a scale (metres per pixel) and an origin, so we can convert between plan pixels and real metres.

### 4.2 Routing
- **Dijkstra's shortest path** (on a binary heap) finds the route from your door node to the destination door node.
- The route is turned into **maneuvers** by the angle at each corner: straight (< 25°), slight turn (25–60°), turn (60–150°), U-turn (> 150°).
- **Multi-floor:** the route is computed across both floors at once, then `RouteLegs.split` cuts it at the staircase into one **leg per floor**. Each leg is shown on its own floor's map.

### 4.3 Tracking where you are on the route
We made one simplifying decision: **we track how far along the route you are, not your free position.** We assume you're following the route (no wrong turns, so no rerouting). That turns a hard 2D problem into a 1D one: "how many metres along the red line am I?"

Two sources feed that number:

1. **ARKit (main source, on device).** ARKit (Apple's augmented reality framework) uses the camera and motion sensors to measure how the phone moves through space, in metres. `ARRouteTracker`:
   - waits until you've walked about **2 m in a straight line**, then works out how ARKit's direction lines up with the route's first hallway,
   - after that, **projects** each ARKit position onto the route to get "metres along" (only looking a short window around where you were, so it can't jump to a far-away part of the route),
   - keeps refining the alignment as you walk, and
   - handles **walking backwards**: progress goes *down*, so "metres left" goes *up*.
2. **Steps + gyroscope (fallback).** If ARKit loses tracking (dark hallway, camera covered, very fast motion), the app counts steps (≈ 0.7 m each, from the accelerometer) and detects turns with the gyroscope. A detected turn **snaps** you to the nearest upcoming corner, which corrects drift from wrong step lengths. When ARKit recovers, it re-anchors where you are.

The compass is **not used** for navigation any more; indoors it was too unreliable (steel, wiring, and electronics bend the magnetic field).

### 4.4 Stairs
When you reach the end of a leg that exits by stairs, ARKit is stopped and the **barometer** (`CMAltimeter`, measures air-pressure height change) is started. A change of ≥ 2.2 m (about one floor) starts the next leg on the next floor's map. The "I'm on Floor N" button does the same manually.

### 4.5 The map
`FloorMapView` draws everything with SwiftUI `Canvas`: the floor plan image (UMD Facilities plans, recoloured to a dark palette), the route line, the turn arrow, your marker, and the destination pin. `MapViewport` handles the camera (route-up or north-up, follow the user, zoom).

### 4.6 Simulator demo mode
The iOS Simulator has no camera, ARKit, or motion sensors, so in the simulator the app **walks the route by itself** on a timer (one step every 0.5 s, stairs finish after a few seconds). That's how we demo and test the flow on a Mac.

---

## 5. Tech stack

| Area | What we use |
|---|---|
| Platform | Native iOS app, **iOS 17+**, iPhone |
| Language | **Swift** (Swift 6 toolchain, language mode 5) |
| UI | **SwiftUI** (map drawn with `Canvas`) |
| Position tracking | **ARKit** world tracking (distance + direction) |
| Fallback tracking | **CoreMotion**: device motion at 50 Hz for steps and gyro turns; **CMAltimeter** (barometer) for floor changes |
| Start-sign reading | **AVFoundation** camera + **Vision** text recognition (OCR), on-device |
| Core logic | **TerpFinderCore**, a pure-Swift package (Swift Package Manager) with no UI or sensor code: models, geometry, routing, trackers, dataset validation |
| Data | Versioned **JSON** building datasets bundled in the app; floor plan **PNG** images |
| Data prep tooling | **Python** scripts (`tools/dataset-drafts/johnson_whittle.py`) that trace corridors and rooms from the Facilities plans and generate the JSON |
| Tests | **XCTest** / `swift test`, run with `./scripts/test.sh` (61 tests) |
| Build | **Xcode** project (`TerpFinder.xcodeproj`) |
| Source control | **Git + GitHub** (`Neil-Taiyo-Rohan-and-Vibulan/ADCHackathon`), branches + pull requests |
| Planned backend | **Supabase** (Postgres + Storage) to publish building data without an app update; **not built yet** |

No paid APIs, no server, no extra hardware in the building.

---

## 6. Code layout

```
Packages/TerpFinderCore/            pure Swift, unit-tested on the Mac
  Sources/TerpFinderCore/
    Models.swift          Building, Floor, NavigationNode, NavigationEdge, Room, BuildingRelease, BuildingDataset
    Geometry.swift        Vec2, pixel <-> metre conversion
    Routing.swift         graph, heap, Dijkstra, maneuvers
    RouteLegs.swift       split a multi-floor route into per-floor legs
    RouteFollower.swift   step/gyro progress along a route, turn snapping
    ARRouteTracker.swift  ARKit position -> metres along the route
    Tracking.swift        step detector (+ older compass tracker, unused now)
    StartScan.swift       matching OCR text to room numbers
    MapViewport.swift     map camera maths
    FloorPlanAssets.swift finds each floor's plan image
    Dataset.swift         JSON decoding, checksum, validator
    Resources/            johnson_whittle.json, jw_floor5_fm.png, jw_floor6_fm.png, synthetic_building.json
  Tests/                  the 61 tests

TerpFinder/                          the iOS app
  App/TerpFinderApp.swift            app entry, UMD colours
  App/Assets.xcassets                app icon
  Views/HomeView.swift               building + destination pickers
  Navigation/NavigationSession.swift the brain: sensors, ARKit, legs, stairs, published UI state
  Navigation/NavigationView.swift    banner, buttons, stairs/arrival cards
  Navigation/FloorMapView.swift      the map
  Navigation/SignScanner.swift       camera + OCR for the start sign

tools/dataset-drafts/johnson_whittle.py  generates the Johnson-Whittle dataset
docs/                                    data format, mapping guide, test plan, team setup, progress
```

---

## 7. Data model ("database schema")

A building is one **BuildingDataset** JSON file:

- **Building**: id, campus_code, name, address, latitude, longitude
- **Floor** (belongs to a building): floor_number, display_name, floor_plan_path, image width/height (px), meters_per_pixel, origin_x_px / origin_y_px
- **NavigationNode** (belongs to a floor): x_meters, y_meters, node_type (hallway, intersection, corner, doorway, entrance, staircase, elevator)
- **NavigationEdge** (connects two nodes): weight_meters, edge_type (hallway, doorway, staircase, elevator, ramp), bidirectional, accessibility_status, is_active. Only staircase/elevator edges may connect two floors.
- **Room** (belongs to a floor): room_number (a string, so "0101" keeps its zero), display_name, doorway_node_id, is_public
- **BuildingRelease**: version, checksum, publication_status (draft, validated, published, retired), so only checked versions get published

A **validator** rejects bad data: duplicate room numbers on a floor, edges to missing nodes, zero/negative distances, cross-floor edges that aren't stairs/elevators, and so on.

**Johnson-Whittle pilot data:** 2 floors, 166 nodes, 166 edges (164 hallway + 2 staircase), 166 rooms.

How we made it: we took the UMD Facilities floor plans for floors 5 and 6, set the scale from corridor lengths we measured in person, traced hallway centre-lines, and placed a doorway node for each room. It is labelled **DRAFT** in the app because door positions are approximate.

The schema was designed for **Supabase** (IDs become UUIDs, files go to Supabase Storage, the app downloads and caches published releases). Today the data ships inside the app, which also means it works fully offline.

---

## 8. How we got here (decisions and what didn't work)

Useful context so nobody re-tries a dead end:

1. **AR with saved spatial maps and wall calibration** (first approach). Aligning ARKit to the floor plan from walls kept giving rotation errors; the arrow pointed the wrong way. Dropped.
2. **Compass + step counting + snapping to hallways.** No camera needed, but in testing the arrow **randomly pointed the wrong way and turned too fast** (indoor magnetic interference), and **walking backwards still counted as progress**.
3. **Google Maps-style route following** (current). Instead of finding your free position, we only track progress along the route, show the plan with a route line, and use white turn arrows. The compass was removed.
4. **ARKit for distance and direction along the route** (current). ARKit is now used only to measure *movement*, not to recognise the building, which is much simpler and fixes the backwards-walking problem. Steps + gyro remain as the fallback.
5. **Multi-floor** with a stairs pause, and the **Room Radar** rename and icon.

---

## 9. Status and honest limitations

**Works / verified:**
- 61 core tests pass.
- Simulator demo: a full trip 6109 (floor 6) → stairs card → auto-continue on floor 5 → turn arrows; same-floor trip 5109 → 5101 arrives.
- Builds and installs on an iPhone 17 Pro.

**Not verified yet:**
- **ARKit tracking on a real walk** in the building.
- **Barometer stairs detection** on real stairs (it may not trigger every time; the "I'm on Floor N" button is the backup).

**Known limitations:**
- Assumes you follow the route: no rerouting if you take a wrong turn (use "I'm at…" or "Rescan sign" to fix).
- Only Johnson-Whittle floors 5 and 6, and the data is a draft (door positions approximate).
- ARKit needs light and a camera that can see; holding the phone flat against your chest or in a pocket will fall back to step counting.
- Not for emergency use; it does not detect obstacles.

---

## 10. Running it

- On a Mac: open `TerpFinder.xcodeproj` in Xcode, choose an iPhone simulator, press ▶. In the simulator the route walks itself.
- On your iPhone: follow `docs/TEAM_SETUP.md` (signing file, Developer Mode), but clone/check out **`main`**, not the old branch named there.
- Tests: `./scripts/test.sh`.

## 11. What's next (ideas)

- A real walk test, then tune ARKit alignment and the stairs threshold.
- More floors and buildings; elevator and accessible-only routing (the data already has `accessibility_status`).
- Rerouting when you leave the route.
- A 3D hallway view with the red line on the floor (from video or the Facilities plans).
- Publishing building data through Supabase so new buildings don't need an app update.
