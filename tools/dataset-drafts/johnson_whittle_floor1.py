#!/usr/bin/env python3
"""DRAFT dataset for Johnson-Whittle Hall, floor 1 (UMD bldg 435).

Source: Residential Facilities "Small Scales - Reference Only" first floor plan (Sept 2021),
rendered at 2000 x 1545 px. The plan is NOT TO SCALE, so METERS_PER_PIXEL is an ESTIMATE
(west-wing room pitch ~48 px assumed ~3.66 m). Positions/headings are read off the drawing and
are UNVERIFIED. Resident ("D") rooms are deliberately excluded.

To fix scale: measure the 1293 corridor between nodes ww_n and ww_s with a tape/Measure app and set
MEASURED_WW_METERS below. Then run:  python3 tools/dataset-drafts/johnson_whittle_floor1.py
"""
import json, math, os

MEASURED_WW_METERS = None          # e.g. 35.2 once measured on site
PX = {}                            # node id -> (x_px, y_px) in the 2000x1545 render
def n(i, x, y, t): PX[i] = (x, y, t)

# --- Graph (corridor centrelines) -------------------------------------------------------------
n("ww_n",   625, 215, "corner")        # north end of 1293 corridor, by 1255 lounge
n("ww_s",   625, 835, "corner")        # 1293 meets 1294 corridor
n("d1220",  578, 835, "doorway")       # 1220 study (south side)
n("d1207",  865, 835, "doorway")       # laundry (north)
n("d1206",  905, 835, "doorway")       # floor lounge (south)
n("d1201",  990, 835, "doorway")       # music room (north)
n("x1194", 1030, 835, "intersection")  # 1194 corr / elevator lobby
n("d1101", 1057, 835, "doorway")       # conference (north)
n("d1111", 1160, 835, "doorway")       # study group (north)
n("lobby", 1268, 835, "intersection")
n("e1199", 1265, 765, "entrance")      # 1199 vestibule (main entrance, north)
n("d1117", 1295, 870, "doorway")       # multi-purpose living (east)
n("c1193", 1285, 950, "hallway")
n("c1192n",1285,1062, "corner")
n("c1192", 1365,1062, "corner")
n("d1131", 1365,1110, "doorway")
n("d1133", 1365,1137, "doorway")
n("d1135", 1365,1172, "doorway")
n("d1137", 1365,1205, "doorway")
n("d1139", 1365,1250, "doorway")

EDGES = [("ww_n","ww_s"),("ww_s","d1220"),("ww_s","d1207"),("d1207","d1206"),("d1206","d1201"),
         ("d1201","x1194"),("x1194","d1101"),("d1101","d1111"),("d1111","lobby"),("lobby","e1199"),
         ("lobby","d1117"),("d1117","c1193"),("c1193","c1192n"),("c1192n","c1192"),("c1192","d1131"),
         ("d1131","d1133"),("d1133","d1135"),("d1135","d1137"),("d1137","d1139")]

N, S, E, W = math.pi/2, -math.pi/2, 0.0, math.pi
# room number, display name, node, sign-facing heading (direction you face standing in corridor)
ROOMS = [("1255","Lounge","ww_n",N),("1220","Study Room","d1220",S),("1207","Laundry","d1207",N),
         ("1206","Floor Lounge","d1206",S),("1201","Music Room","d1201",N),("1101","Conference Room","d1101",N),
         ("1111","Study Group Room","d1111",N),("1199","Main Entrance Vestibule","e1199",N),
         ("1117","Multi-Purpose Living Room","d1117",E),("1131","Office","d1131",E),("1133","Office","d1133",E),
         ("1135","Office","d1135",E),("1137","Office","d1137",E),("1139","Conference Room","d1139",E)]

def main():
    ww = math.dist(PX["ww_n"][:2], PX["ww_s"][:2])
    mpp = (MEASURED_WW_METERS / ww) if MEASURED_WW_METERS else 3.66 / 48
    ox, oy = 530.0, 1320.0
    m = lambda i: (round((PX[i][0]-ox)*mpp, 3), round((oy-PX[i][1])*mpp, 3))
    F = "jw-floor-1"
    scale_note = "measured" if MEASURED_WW_METERS else "ESTIMATED (plan is not to scale)"
    ds = {
      "schema_version": 1, "is_synthetic": False,
      "notice": f"DRAFT: positions read from a reference-only plan, scale {scale_note}. Unverified; check directions against what you see.",
      "release": {"id":"jw-draft-1","building_id":"jw","version":1,"manifest_path":"local/jw/1/manifest.json",
                  "checksum":None,"publication_status":"draft","created_at":"2026-12-06T00:00:00Z","published_at":None},
      "building": {"id":"jw","campus_code":"435","name":"Johnson-Whittle Hall"},
      "floors": [{"id":F,"building_id":"jw","floor_number":1,"display_name":"First Floor",
                  "floor_plan_path":"local/jw_floor1.png","image_width_px":2000,"image_height_px":1545,
                  "meters_per_pixel":round(mpp,6),"origin_x_px":ox,"origin_y_px":oy}],
      "nodes": [{"id":f"jw-n-{i}","floor_id":F,"x_meters":m(i)[0],"y_meters":m(i)[1],"node_type":PX[i][2]} for i in PX],
      "edges": [{"id":f"jw-e-{a}-{b}","from_node_id":f"jw-n-{a}","to_node_id":f"jw-n-{b}",
                 "weight_meters":round(math.dist(m(a),m(b)),3),"edge_type":"hallway","bidirectional":True,
                 "accessibility_status":"unknown","is_active":True} for a,b in EDGES],
      "rooms": [{"id":f"jw-r-{r}","floor_id":F,"room_number":r,"display_name":d,"doorway_node_id":f"jw-n-{nd}","is_public":True}
                for r,d,nd,_ in ROOMS],
      "checkpoints": [{"id":f"jw-c-{r}","floor_id":F,"room_id":f"jw-r-{r}","node_id":f"jw-n-{nd}","sign_text":r,
                       "normalized_sign_text":r,"scan_x_meters":m(nd)[0],"scan_y_meters":m(nd)[1],
                       "expected_heading_radians":round(h,6),"recommended_scan_distance_meters":1.5,"is_active":True}
                      for r,_,nd,h in ROOMS if r != "1199"],
      "localization_zones": [], "spatial_maps": [], "reference_images": []}
    out = os.path.join(os.path.dirname(__file__), "../../Packages/TerpFinderCore/Sources/TerpFinderCore/Resources/johnson_whittle_floor1.json")
    json.dump(ds, open(out, "w"), indent=2)
    print(f"wrote {os.path.normpath(out)}  mpp={mpp:.4f}  1293 corridor={ww*mpp:.1f} m")

if __name__ == "__main__":
    main()
