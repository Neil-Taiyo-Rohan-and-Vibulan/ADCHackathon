#!/usr/bin/env python3
"""DRAFT dataset for Johnson-Whittle Hall, floor 1 (UMD bldg 435), generated from the floor plan.

Inputs read off the Residential Facilities "Small Scales - Reference Only" plan (rendered 2000 x 1545 px):
  * HALLWAYS: corridor centre-lines (the only hand-traced part).
  * ROOMS: room number, name and a point inside the room (from OCR of the plan + manual reading).
Everything else is derived automatically: each room's door node is its projection onto the nearest
hallway; the sign sits on that hallway wall; the wall direction comes from the hallway direction and the
side the room is on. The plan is NOT TO SCALE, so METERS_PER_PIXEL is an estimate until measured.

Re-run after edits:  python3 tools/dataset-drafts/johnson_whittle_floor1.py
"""
import json, math, os

MEASURED_WW_METERS = None   # length of the 1293 corridor (ww_n -> ww_s) once measured on site
CORRIDOR_HALF_WIDTH_M = 0.9 # sign wall offset from the corridor centre-line
MAX_ROOM_DISTANCE_M = 9.0   # rooms farther than this from any hallway are skipped

# --- Hallway skeleton (plan px) --------------------------------------------------------------------
P = {"ww_n": (625, 215), "ww_s": (625, 835), "w_end": (560, 835), "x1194": (1030, 835),
     "lobby": (1268, 835), "e1199": (1265, 765), "c1117": (1290, 880), "c1193": (1285, 950),
     "c1192n": (1285, 1062), "c1192": (1365, 1062), "s_end": (1365, 1255)}
HALLS = [("ww_n", "ww_s"), ("w_end", "ww_s"), ("ww_s", "x1194"), ("x1194", "lobby"), ("lobby", "e1199"),
         ("lobby", "c1117"), ("c1117", "c1193"), ("c1193", "c1192n"), ("c1192n", "c1192"), ("c1192", "s_end")]

# --- Rooms: (number, name, point inside the room in plan px) -------------------------------------
ROOMS = [
    ("1255", "Lounge", (645, 139)), ("1253", "Single", (667, 216)), ("1251", "Single", (667, 261)),
    ("1250", "RA Room", (570, 260)),
    *[(str(n), "Double", (563, 312 + (1246 - n) // 2 * 48.5)) for n in range(1246, 1229, -2)],
    *[(str(n), "Double", (684, 365 + (1245 - n) // 2 * 47.9)) for n in range(1245, 1230, -2)],
    ("1220", "Study Room", (564, 865)), ("1218", "Double", (617, 893)), ("1214", "Staff Apartment", (683, 903)),
    ("1213", "Double", (745, 775)), ("1211", "ADA Bath", (800, 762)),
    ("1207", "Laundry", (862, 790)), ("1205", "Trash & Recycling", (900, 790)), ("1203", "Main Security", (940, 790)),
    ("1201", "Music Room", (990, 790)), ("1206", "Floor Lounge", (905, 880)), ("1197", "Elevator", (1062, 885)),
    ("1101", "Conference Room", (1059, 780)), ("1111", "Study Group Room", (1162, 780)),
    ("1112", "Service Desk", (1200, 885)), ("1199", "Main Entrance", (1265, 745)),
    ("1117", "Multi-Purpose Living Room", (1375, 800)),
    ("1127", "Kitchen", (1430, 1055)), ("1134", "Office", (1300, 1155)),
    ("1131", "Office", (1420, 1110)), ("1133", "Office", (1420, 1137)), ("1135", "Office", (1420, 1170)),
    ("1137", "Office", (1420, 1205)), ("1139", "Conference Room", (1390, 1265)),
    # Remaining numbered rooms (leader-line labels: positions are the room interiors, approximate).
    ("1290", "Stairs", (580, 180)), ("1249", "Bathroom", (680, 320)),
    ("1228", "Bathroom", (580, 748)), ("1226", "Bathroom", (585, 770)), ("1224", "ADA Bathroom", (548, 797)),
    ("1222", "ADA Bathroom", (548, 845)), ("1221", "ADA Bathroom", (640, 805)), ("1223", "Electrical", (650, 785)),
    ("1227", "Security", (705, 745)), ("1225", "CATV", (720, 765)), ("1211A", "ADA Bathroom", (820, 800)),
    ("1204", "Electrical", (995, 925)), ("1206A", "CATV", (960, 915)), ("1196", "Elevator", (1040, 905)),
    ("1110", "CD/RD Workroom", (1130, 870)), ("1114", "Package Room", (1215, 920)), ("1116", "Cart Storage", (1245, 905)),
    ("1117A", "M/P Storage", (1322, 985)), ("1119", "ADA Toilet", (1395, 965)), ("1121", "ADA Toilet", (1395, 1005)),
    ("1125", "Unisex/Family Toilet", (1395, 1045)), ("1126", "Housekeeping", (1290, 1080)),
    ("1128", "ADA Toilet", (1310, 1075)), ("1132", "ADA Toilet/Shower", (1310, 1105)), ("1190", "Stairs", (1320, 1225)),
]

def main():
    ww = math.dist(P["ww_n"], P["ww_s"])
    mpp = (MEASURED_WW_METERS / ww) if MEASURED_WW_METERS else 3.66 / 48
    ox, oy = 530.0, 1320.0
    to_m = lambda p: ((p[0] - ox) * mpp, (oy - p[1]) * mpp)
    pos = {k: to_m(v) for k, v in P.items()}
    types = {k: "corner" for k in P}
    types.update({"x1194": "intersection", "lobby": "intersection", "e1199": "entrance"})

    # Attach each room to its nearest hallway point.
    on_edge = {i: [] for i in range(len(HALLS))}   # edge index -> [(t, node id)]
    rooms, checkpoints = [], []
    for num, name, label_px in ROOMS:
        L = to_m(label_px)
        best = None
        for i, (a, b) in enumerate(HALLS):
            A, B = pos[a], pos[b]
            ab = (B[0] - A[0], B[1] - A[1]); l2 = ab[0] ** 2 + ab[1] ** 2
            t = max(0.0, min(1.0, ((L[0] - A[0]) * ab[0] + (L[1] - A[1]) * ab[1]) / l2))
            Q = (A[0] + ab[0] * t, A[1] + ab[1] * t)
            d = math.dist(L, Q)
            if best is None or d < best[0]: best = (d, i, t, Q)
        d, i, t, Q = best
        if d > MAX_ROOM_DISTANCE_M: print("skip (far from hallways):", num); continue
        a, b = HALLS[i]
        if t <= 1e-6 or t >= 1 - 1e-6:
            nid = a if t <= 1e-6 else b                           # room at a hallway end
        else:
            nid = f"door-{num}"; pos[nid] = Q; types[nid] = "doorway"; on_edge[i].append((t, nid))
        # Facing = from the corridor toward the room, snapped to the hallway's perpendicular (or axis at ends).
        raw = math.atan2(L[1] - pos[nid][1], L[0] - pos[nid][0])
        hall = math.atan2(pos[b][1] - pos[a][1], pos[b][0] - pos[a][0])
        cands = [hall + math.pi / 2, hall - math.pi / 2] + ([hall, hall + math.pi] if nid in (a, b) else [])
        facing = min(cands, key=lambda c: abs(math.remainder(raw - c, 2 * math.pi)))
        facing = math.remainder(facing, 2 * math.pi)
        sign = (pos[nid][0] + math.cos(facing) * CORRIDOR_HALF_WIDTH_M, pos[nid][1] + math.sin(facing) * CORRIDOR_HALF_WIDTH_M)
        rooms.append((num, name, nid))
        checkpoints.append((num, nid, facing, sign))

    # Split hallway edges at door nodes.
    edges = []
    for i, (a, b) in enumerate(HALLS):
        chain = [a] + [n for _, n in sorted(on_edge[i])] + [b]
        # Keep every link, even zero-length ones (two doors at the same spot), or the hallway splits.
        edges += [(chain[k], chain[k + 1]) for k in range(len(chain) - 1)]

    F = "jw-floor-1"
    r3 = lambda v: round(v, 3)
    scale_note = "measured" if MEASURED_WW_METERS else "ESTIMATED (plan is not to scale)"
    ds = {
      "schema_version": 1, "is_synthetic": False,
      "notice": f"DRAFT generated from a reference-only floor plan; scale {scale_note}. Check directions against what you see.",
      "release": {"id": "jw-draft-2", "building_id": "jw", "version": 2, "manifest_path": "local/jw/2/manifest.json",
                  "checksum": None, "publication_status": "draft", "created_at": "2026-12-06T00:00:00Z", "published_at": None},
      "building": {"id": "jw", "campus_code": "435", "name": "Johnson-Whittle Hall"},
      "floors": [{"id": F, "building_id": "jw", "floor_number": 1, "display_name": "First Floor",
                  "floor_plan_path": "local/jw_floor1.png", "image_width_px": 2000, "image_height_px": 1545,
                  "meters_per_pixel": round(mpp, 6), "origin_x_px": ox, "origin_y_px": oy}],
      "nodes": [{"id": f"jw-n-{k}", "floor_id": F, "x_meters": r3(v[0]), "y_meters": r3(v[1]), "node_type": types[k]}
                for k, v in pos.items()],
      "edges": [{"id": f"jw-e-{a}-{b}", "from_node_id": f"jw-n-{a}", "to_node_id": f"jw-n-{b}",
                 "weight_meters": r3(max(math.dist(pos[a], pos[b]), 0.01) + 0.001), "edge_type": "hallway", "bidirectional": True,
                 "accessibility_status": "unknown", "is_active": True} for a, b in edges],
      "rooms": [{"id": f"jw-r-{n}", "floor_id": F, "room_number": n, "display_name": name,
                 "doorway_node_id": f"jw-n-{nid}", "is_public": True} for n, name, nid in rooms],
      "checkpoints": [{"id": f"jw-c-{n}", "floor_id": F, "room_id": f"jw-r-{n}", "node_id": f"jw-n-{nid}",
                       "sign_text": n, "normalized_sign_text": n,
                       "scan_x_meters": r3(pos[nid][0]), "scan_y_meters": r3(pos[nid][1]),
                       "sign_x_meters": r3(s[0]), "sign_y_meters": r3(s[1]),
                       "expected_heading_radians": round(f, 6), "recommended_scan_distance_meters": 1.5, "is_active": True}
                      for n, nid, f, s in checkpoints],
      "localization_zones": [], "spatial_maps": [], "reference_images": []}
    out = os.path.join(os.path.dirname(__file__),
                       "../../Packages/TerpFinderCore/Sources/TerpFinderCore/Resources/johnson_whittle_floor1.json")
    json.dump(ds, open(out, "w"), indent=2)
    print(f"{len(rooms)} rooms/signs, {len(pos)} nodes, {len(edges)} edges, mpp={mpp:.4f}, 1293 corridor={ww * mpp:.1f} m")

if __name__ == "__main__":
    main()
