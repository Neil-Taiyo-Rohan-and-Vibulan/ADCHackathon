# Mapping guide (human survey)

Code can't replace a physical survey. Steps for one floor:

1. **Permission:**
   - Confirm the floor's public corridors are open to students.
   - Get permission to use any floor-plan PDF; it's only a starting point.
   - Skip restricted areas, people, and sensitive material.
2. **Scale:** measure at least 2 long straight distances with a tape or laser and check them against the plan. Record the metres-per-pixel value and the origin pixel.
3. **Graph:**
   - Put a node at every intersection, corner, doorway, entrance, stair and elevator.
   - Walk every edge to confirm it's walkable, and note doors and restrictions.
   - Leave unverified paths out.
4. **Rooms and signs:**
   - Photograph-free survey: write down each sign's exact text. Room numbers are strings, so keep leading zeros.
   - For each checkpoint, mark where a person **stands** to scan (about 1.5 m from the sign) and the direction they face.
5. **Zones:** split the floor into overlapping corridor and lobby polygons. Map one zone first (Phase 6).
6. **Review:** a second person checks every number against the floor before the data goes into a release.

The browser floor-plan editor (Phase 5) will produce this as JSON; until then, record it in a spreadsheet.
