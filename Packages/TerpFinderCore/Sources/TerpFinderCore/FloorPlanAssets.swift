import Foundation

/// Bundled floor-plan images. A floor's image is the package resource named by the last path component of
/// its `floor_plan_path` (e.g. "jw_floor6_plan.png"). Map <-> image pixels: `floor.scale` (FloorPlanScale).
public enum FloorPlanAssets {
    public static func imageURL(for floor: Floor) -> URL? {
        let name = (floor.floorPlanPath as NSString).lastPathComponent
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        return Bundle.module.url(forResource: base, withExtension: ext.isEmpty ? "png" : ext)
    }
}
