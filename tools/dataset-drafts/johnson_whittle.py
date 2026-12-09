#!/usr/bin/env python3
"""DRAFT dataset for Johnson-Whittle Hall, floors 5 and 6 (UMD bldg 435), generated from the floor plans.

Floors 5 and 6 share one hallway skeleton and one metre frame (the building stacks; the UMD Facilities plans show
identical corridors, the same room-number pattern 6xxx <-> 5xxx and the same measured corridor lengths 159.9/184.8/98.8 ft
vs 159.8/189/98 ft on floor 6). Every floor-6 room has a floor-5 counterpart, verified number by number against the floor-5
UMD Facilities screenshots; floor 5 has no extra rooms. The stair doors 6290<->5290 and 6190<->5190 are joined by
staircase edges (12 m, accessibility unknown). Elevators (x196/x197) are rooms only.

Floor 6 source (original docstring):

Source: Residential Facilities "Sixth Floor Plan, Small Scales - Reference Only" (15 Sept 2021), rendered with
PDFKit at 3199 x 2472 px (page rotation applied, north up). The plan is N.T.S., so the scale comes from corridor
lengths measured with the UMD Facilities floor-plan tool (6th floor):
  west corridor 159.8 ft (used), west junction -> lounge 128.5 ft, lounge -> east junction 60.5 ft (checks: both
  agree with the west-corridor scale to within ~1%).

Hand-traced: hallway centre-lines (HALLS) and a point inside each room (ROOMS). Everything else is derived: each
room's door node is its projection onto the nearest hallway, and the direction you face to read its door sign is
from the hallway toward the room (snapped perpendicular to the hallway, or along it at a hallway end).

Re-run after edits:  python3 tools/dataset-drafts/johnson_whittle.py
"""
import json, math, os

MEASURED_WW_METERS = 159.8 * 0.3048   # west corridor ww_n -> wj
MAX_ROOM_DISTANCE_M = 9.0

# --- Floor image: stitched + recoloured UMD Facilities viewer screenshots (jw_floor6_fm.png) ------------
# Registration (least squares of corridor centre-lines; see docs): FM stitched px = FM_S * plan_px + (FM_TX, FM_TY),
# then crop at (FM_CROP) and upscale by FM_UP. Node metre coordinates are still traced in plan px and do not change.
FM_S, FM_TX, FM_TY = 1.01666179, -404.49238915, -2.66086095
FM_CROP, FM_UP, FM_SIZE = (374.0, 87.0), 1.5, (2424, 3138)

# --- Hallway skeleton (plan px) --------------------------------------------------------------------
# East hallway (6194) is collinear with the middle corridor (confirmed on the UMD Facilities plan); the
# middle corridor's west end stops at 6220 (w_end moved 2 m east from the first trace).
P = {"ww_n": (962, 285), "wj": (962, 1325), "w_end": (913, 1325),
     "lounge_w": (1585, 1325), "lounge_e": (1790, 1325), "ej": (2158, 1325), "s_end": (2158, 1960)}
HALLS = [("ww_n", "wj"), ("w_end", "wj"), ("wj", "lounge_w"), ("lounge_w", "lounge_e"),
         ("lounge_e", "ej"), ("ej", "s_end")]

# --- Rooms: (number, name, point inside the room in plan px) -------------------------------------
L, R = 865, 1045   # west-wing room columns (left/right of the corridor)
ROOMS = [
    ("6255", "Lounge", (962, 215)), ("6290", "Stairs", (900, 260)),
    ("6253", "Single", (R, 330)), ("6251", "Single", (R, 395)), ("6250", "RA Room", (L, 395)),
    ("6247", "Bathroom", (1005, 500)), ("6249", "Bathroom", (1080, 500)),
    ("6246", "Double", (L, 515)),
    ("6244", "Double", (L, 600)), ("6245", "Double", (R, 600)),
    ("6242", "Double", (L, 680)), ("6243", "Double", (R, 680)),
    ("6240", "Double", (L, 755)), ("6241", "Double", (R, 755)),
    ("6238", "Double", (L, 835)), ("6239", "Double", (R, 835)),
    ("6236", "Double", (L, 910)), ("6237", "Double", (R, 910)),
    ("6234", "Double", (L, 985)), ("6235", "Double", (R, 985)),
    ("6232", "Double", (L, 1065)), ("6233", "Double", (R, 1065)),
    ("6230", "Double", (L, 1140)), ("6231", "Double", (R, 1140)),
    ("6229", "Bathroom", (1010, 1185)),
    ("6228", "Bathroom", (900, 1185)), ("6226", "Bathroom", (880, 1215)),
    ("6224", "ADA Bathroom", (880, 1258)), ("6222", "ADA Bathroom", (870, 1290)),
    ("6227", "Telecom", (1105, 1190)), ("6225", "CATV", (1115, 1230)),
    ("6223", "Electrical", (1030, 1240)), ("6221", "ADA Bathroom", (1000, 1290)),
    ("6220", "Study Room", (865, 1400)),
    ("6213", "Double", (1180, 1240)), ("6211", "ADA Double", (1270, 1225)), ("6211A", "ADA Bathroom", (1300, 1280)),
    ("6207", "Single", (1350, 1240)), ("6205", "Single", (1420, 1240)),
    ("6203", "Single", (1490, 1240)), ("6201", "Single", (1555, 1240)),
    ("6218", "Double", (960, 1410)), ("6216", "Double", (1040, 1410)), ("6214", "Double", (1120, 1410)),
    ("6212", "Double", (1195, 1410)), ("6210", "Double", (1270, 1410)),
    ("6208", "Single", (1350, 1410)), ("6206", "Single", (1420, 1410)),
    ("6204", "Single", (1490, 1410)), ("6202", "Single", (1555, 1410)),
    ("6101", "Floor Lounge", (1690, 1230)), ("6196", "Elevator", (1640, 1410)), ("6197", "Elevator", (1700, 1410)),
    ("6101A", "Mech Closet", (1810, 1215)), ("6105", "Telecom", (1840, 1235)),
    ("6109", "Double", (1910, 1235)), ("6111", "Double", (1985, 1235)), ("6113", "Double", (2060, 1235)),
    ("6115", "RA Room", (2130, 1235)), ("6117", "Study Room", (2210, 1235)),
    ("6108", "Laundry", (1880, 1400)), ("6110", "Trash & Recycling", (1975, 1420)), ("6122", "Housekeeping", (2020, 1450)),
    ("6112", "Electrical", (2030, 1355)), ("6118", "ADA Bathroom", (2060, 1420)),
    ("6119", "Bathroom", (2225, 1360)), ("6121", "Bathroom", (2240, 1390)),
    ("6123", "Bathroom", (2240, 1460)), ("6125", "Bathroom", (2225, 1480)), ("6124", "ADA Bathroom", (2130, 1500)),
    ("6126", "Double", (2050, 1550)), ("6127", "Double", (2245, 1550)),
    ("6128", "Double", (2050, 1625)), ("6129", "Double", (2245, 1625)),
    ("6130", "Double", (2050, 1700)), ("6131", "Double", (2245, 1700)),
    ("6132", "Single", (2050, 1775)), ("6133", "Single", (2245, 1775)),
    ("6134", "Single", (2050, 1845)), ("6135", "Single", (2245, 1845)),
    ("6190", "Stairs", (2070, 1905)), ("6137", "Single", (2245, 1920)),
    ("6139", "Lounge", (2185, 2030)),
]

FLOORS = (6, 5)   # floor 6 first: its ids (jw6-...) are unchanged
STAIRS = ("6290", "6190")   # floor-6 room numbers whose doorway nodes connect to the same room on floor 5
STAIR_WEIGHT_M = 12.0
# Floor-5 rooms confirmed visible in the floor-5 screenshots (9-14): same as floor 6 with the 6 -> 5 prefix.
def room_number(floor, num): return str(floor) + num[1:]

def build_floor(floor, mpp, ox, oy):
    pre = f"jw{floor}"
    to_m = lambda p: ((p[0] - ox) * mpp, (oy - p[1]) * mpp)
    pos = {k: to_m(v) for k, v in P.items()}
    types = {k: "corner" for k in P}
    types.update({"wj": "intersection", "ej": "intersection", "lounge_w": "corner", "lounge_e": "corner"})
    on_edge = {i: [] for i in range(len(HALLS))}
    rooms = []
    for num6, name, label_px in ROOMS:
        num = room_number(floor, num6)
        Lm = to_m(label_px)
        best = None
        for i, (a, b) in enumerate(HALLS):
            A, B = pos[a], pos[b]
            ab = (B[0] - A[0], B[1] - A[1]); l2 = ab[0] ** 2 + ab[1] ** 2
            t = max(0.0, min(1.0, ((Lm[0] - A[0]) * ab[0] + (Lm[1] - A[1]) * ab[1]) / l2))
            Q = (A[0] + ab[0] * t, A[1] + ab[1] * t)
            d = math.dist(Lm, Q)
            if best is None or d < best[0] - 1e-9: best = (d, i, t, Q)
        d, i, t, Q = best
        if d > MAX_ROOM_DISTANCE_M: print("skip (far from hallways):", num); continue
        a, b = HALLS[i]
        if t <= 1e-6 or t >= 1 - 1e-6:
            nid = a if t <= 1e-6 else b
        else:
            nid = f"door-{num}"; pos[nid] = Q; types[nid] = "doorway"; on_edge[i].append((t, nid))
        raw = math.atan2(Lm[1] - pos[nid][1], Lm[0] - pos[nid][0])
        hall = math.atan2(pos[b][1] - pos[a][1], pos[b][0] - pos[a][0])
        cands = [hall + math.pi / 2, hall - math.pi / 2] + ([hall, hall + math.pi] if nid in (a, b) else [])
        facing = min(cands, key=lambda c: abs(math.remainder(raw - c, 2 * math.pi)))
        rooms.append((num, name, nid, math.degrees(math.remainder(facing, 2 * math.pi))))
    edges = []
    for i, (a, b) in enumerate(HALLS):
        chain = [a] + [n for _, n in sorted(on_edge[i])] + [b]
        edges += [(chain[k], chain[k + 1]) for k in range(len(chain) - 1)]   # keep zero-length links
    F = f"jw-floor-{floor}"
    r3 = lambda v: round(v, 3)
    nodes = [{"id": f"{pre}-n-{k}", "floor_id": F, "x_meters": r3(v[0]), "y_meters": r3(v[1]), "node_type": types[k]}
             for k, v in pos.items()]
    eds = [{"id": f"{pre}-e-{a}-{b}", "from_node_id": f"{pre}-n-{a}", "to_node_id": f"{pre}-n-{b}",
            "weight_meters": r3(max(math.dist(pos[a], pos[b]), 0.01) + 0.001), "edge_type": "hallway",
            "bidirectional": True, "accessibility_status": "unknown", "is_active": True} for a, b in edges]
    rms = [{"id": f"{pre}-r-{n}", "floor_id": F, "room_number": n, "display_name": name,
            "doorway_node_id": f"{pre}-n-{nid}", "is_public": True, "sign_facing_degrees": round(fd, 1)}
           for n, name, nid, fd in rooms]
    return nodes, eds, rms

def main():
    ww = math.dist(P["ww_n"], P["wj"])
    mpp = MEASURED_WW_METERS / ww
    ox, oy = 800.0, 2100.0
    floors, nodes, edges, rooms = [], [], [], []
    names = {6: "Sixth Floor", 5: "Fifth Floor"}
    for f in (5, 6):
        # Both floors' images are registered into the same frame (jw_floor6_fm.png geometry), so one mapping serves both.
        floors.append({"id": f"jw-floor-{f}", "building_id": "jw", "floor_number": f, "display_name": names[f],
                       "floor_plan_path": f"jw_floor{f}_fm.png", "image_width_px": FM_SIZE[0], "image_height_px": FM_SIZE[1],
                       "meters_per_pixel": round(mpp / (FM_S * FM_UP), 6),
                       "origin_x_px": round(FM_UP * (FM_S * ox + FM_TX - FM_CROP[0]), 2),
                       "origin_y_px": round(FM_UP * (FM_S * oy + FM_TY - FM_CROP[1]), 2)})
    by_floor = {f: build_floor(f, mpp, ox, oy) for f in (5, 6)}
    for f in (5, 6):
        n, e, r = by_floor[f]; nodes += n; edges += e; rooms += r
    # Stair connectors between the matching stair doorways.
    room_node = {r["room_number"]: r["doorway_node_id"] for r in rooms}
    for s6 in STAIRS:
        a, b = room_node[s6], room_node[room_number(5, s6)]
        edges.append({"id": f"jw-e-stairs-{s6[1:]}", "from_node_id": a, "to_node_id": b, "weight_meters": STAIR_WEIGHT_M,
                      "edge_type": "staircase", "bidirectional": True, "accessibility_status": "unknown", "is_active": True})
    ds = {
      "schema_version": 1, "is_synthetic": False,
      "notice": "DRAFT from the Residential Facilities 5th/6th floor plans; scale from measured corridors.",
      "release": {"id": "jw-draft-5", "building_id": "jw", "version": 5, "manifest_path": "local/jw/5/manifest.json",
                  "checksum": None, "publication_status": "draft", "created_at": "2026-12-08T00:00:00Z", "published_at": None},
      "building": {"id": "jw", "campus_code": "435", "name": "Johnson-Whittle Hall"},
      "floors": floors, "nodes": nodes, "edges": edges, "rooms": rooms}
    res = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../Packages/TerpFinderCore/Sources/TerpFinderCore/Resources")
    json.dump(ds, open(os.path.join(res, "johnson_whittle.json"), "w"), indent=2)
    seg = lambda a, b: math.dist(P[a], P[b]) * mpp / 0.3048
    print(f"{len(rooms)} rooms ({len(by_floor[5][2])} on floor 5, {len(by_floor[6][2])} on floor 6), {len(nodes)} nodes, "
          f"{len(edges)} edges, mpp={mpp:.4f}")
    print(f"check vs measured: wj->lounge_e {seg('wj','lounge_w') + seg('lounge_w','lounge_e'):.1f} ft (128.5), "
          f"lounge_e->ej {seg('lounge_e','ej'):.1f} ft (60.5)")

if __name__ == "__main__":
    main()
