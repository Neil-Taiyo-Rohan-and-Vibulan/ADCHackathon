import SwiftUI
import UIKit
import TerpFinderCore

/// Google Maps-style floor plan: route, turn arrow, destination pin and the user's position on the route.
/// `follow` keeps the map centred on the user; panning turns it off. `headingUp` rotates the map so
/// the walking direction points up (otherwise map +Y is up).
struct FloorMapView: View {
    @ObservedObject var session: NavigationSession
    @Binding var follow: Bool
    @Binding var headingUp: Bool

    @State private var image: UIImage?
    @State private var zoom: Double?
    @State private var freeCenter = Vec2.zero
    @State private var freeRotation = 0.0
    @State private var baseZoom: Double?
    @State private var baseCenter: Vec2?

    private let zoomRange = 3.0...80.0

    var body: some View {
        GeometryReader { geo in
            let vp = viewport(size: geo.size)
            Canvas { ctx, size in draw(ctx, size: size, vp: vp) }
                .background(Color(hex: 0x1B1C1F))
                .contentShape(Rectangle())
                .gesture(panGesture(size: geo.size).simultaneously(with: pinchGesture(size: geo.size)))
                .onAppear { loadImage(); if zoom == nil { zoom = MapViewport.zoom(fittingMeters: 25, screenWidth: geo.size.width) } }
                .onChange(of: session.floor?.id) { _, _ in image = nil; loadImage() }   // new floor on a multi-floor trip
                .onChange(of: session.userMapPosition) { _, p in if follow, let p { freeCenter = p } }
                .onChange(of: session.userMapHeading) { _, h in
                    if follow, headingUp, let h { freeRotation = MapViewport.headingUpRotation(forMapHeading: h) }
                }
                .onChange(of: headingUp) { _, up in
                    if up, let h = session.userMapHeading { freeRotation = MapViewport.headingUpRotation(forMapHeading: h) }
                }
        }
        .accessibilityLabel("Floor map")
    }

    // MARK: Viewport

    private func viewport(size: CGSize) -> MapViewport {
        let z = zoom ?? MapViewport.zoom(fittingMeters: 25, screenWidth: max(size.width, 1))
        var center = freeCenter
        var rotation = 0.0
        if follow {
            if let p = session.userMapPosition { center = p }
            if headingUp, let h = session.userMapHeading {
                rotation = MapViewport.headingUpRotation(forMapHeading: h)
                // Like Google Maps: keep the user low on the screen so more of the route ahead is visible.
                center = center + Vec2.unit(heading: h) * (0.2 * Double(size.height) / z)
            } else if headingUp { rotation = freeRotation }
        } else if headingUp {
            rotation = freeRotation
        }
        return MapViewport(center: center, zoom: z, rotation: rotation, screenWidth: size.width, screenHeight: size.height)
    }

    // MARK: Gestures

    private func panGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { g in
                if baseCenter == nil {
                    let vp = viewport(size: size)
                    baseCenter = vp.center
                    freeCenter = vp.center
                    freeRotation = vp.rotation
                    follow = false
                }
                guard let base = baseCenter else { return }
                var vp = viewport(size: size)
                vp.center = base
                let delta = Vec2(g.translation.width, -g.translation.height) / vp.zoom
                freeCenter = base - delta.rotated(by: -vp.rotation)
            }
            .onEnded { _ in baseCenter = nil }
    }

    private func pinchGesture(size: CGSize) -> some Gesture {
        MagnificationGesture()
            .onChanged { s in
                if baseZoom == nil { baseZoom = viewport(size: size).zoom }
                zoom = min(max((baseZoom ?? 10) * Double(s), zoomRange.lowerBound), zoomRange.upperBound)
            }
            .onEnded { _ in baseZoom = nil }
    }

    // MARK: Drawing

    private func loadImage() {
        guard image == nil, let floor = session.floor, let url = FloorPlanAssets.imageURL(for: floor) else { return }
        image = UIImage(contentsOfFile: url.path)
    }

    private func path(_ pts: [Vec2], _ vp: MapViewport) -> Path {
        var p = Path()
        for (i, m) in pts.enumerated() {
            let s = vp.screenPoint(for: m)
            let pt = CGPoint(x: s.x, y: s.y)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        return p
    }

    private func draw(_ ctx: GraphicsContext, size: CGSize, vp: MapViewport) {
        // 1. Floor plan image (or hallway fallback)
        if let image, let floor = session.floor, let cg = image.cgImage {
            var c = ctx
            let o = vp.screenPoint(for: .zero)
            let k = vp.zoom * floor.scale.metersPerPixel
            c.translateBy(x: o.x, y: o.y)
            c.rotate(by: .radians(-vp.rotation))
            c.scaleBy(x: k, y: k)
            let rect = CGRect(x: -floor.scale.originXPx, y: -floor.scale.originYPx,
                              width: Double(cg.width), height: Double(cg.height))
            c.draw(Image(decorative: cg, scale: 1), in: rect)
        } else {
            var p = Path()
            for seg in session.hallwaySegments where seg.count == 2 {
                let a = vp.screenPoint(for: seg[0]), b = vp.screenPoint(for: seg[1])
                p.move(to: CGPoint(x: a.x, y: a.y)); p.addLine(to: CGPoint(x: b.x, y: b.y))
            }
            ctx.stroke(p, with: .color(Color(hex: 0x3E4148)), style: StrokeStyle(lineWidth: max(6, vp.zoom * 1.5), lineCap: .round, lineJoin: .round))
        }

        // 2. Planned route (already walked / complete): thin and quiet
        if session.plannedRoutePositions.count > 1 {
            ctx.stroke(path(session.plannedRoutePositions, vp), with: .color(Color(hex: 0x8A8F98, opacity: 0.5)),
                       style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        }
        // 3. Remaining route: UMD red with a dark outline (white is reserved for turn arrows)
        if session.routePositions.count > 1 {
            let p = path(session.routePositions, vp)
            ctx.stroke(p, with: .color(Color(hex: 0x7A0C1C)), style: StrokeStyle(lineWidth: 12, lineCap: .round, lineJoin: .round))
            ctx.stroke(p, with: .color(Color.umdRed), style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
        }
        // 3b. Pure white turn arrow with black outline, drawn above the route
        if session.turnArrow.count >= 2 {
            let p = path(session.turnArrow, vp)
            let outline = Color.black.opacity(0.7)
            ctx.stroke(p, with: .color(outline), style: StrokeStyle(lineWidth: 12, lineCap: .round, lineJoin: .round))
            ctx.stroke(p, with: .color(.white), style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
            let n = session.turnArrow.count
            let a = vp.screenPoint(for: session.turnArrow[n - 2]), b = vp.screenPoint(for: session.turnArrow[n - 1])
            let dx = b.x - a.x, dy = b.y - a.y, len = max((dx * dx + dy * dy).squareRoot(), 1e-6)
            let ux = dx / len, uy = dy / len
            func head(_ k: Double) -> Path {
                var h = Path()
                h.move(to: CGPoint(x: b.x + ux * 10 * k, y: b.y + uy * 10 * k))
                h.addLine(to: CGPoint(x: b.x - ux * 8 * k - uy * 12 * k, y: b.y - uy * 8 * k + ux * 12 * k))
                h.addLine(to: CGPoint(x: b.x - ux * 8 * k + uy * 12 * k, y: b.y - uy * 8 * k - ux * 12 * k))
                h.closeSubpath()
                return h
            }
            ctx.fill(head(1.35), with: .color(outline))
            ctx.stroke(head(1.35), with: .color(outline), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
            ctx.fill(head(1.0), with: .color(.white))
        }
        // 4. Destination pin: red disc, gold inner dot, dark outline
        if let d = session.destinationPosition {
            let s = vp.screenPoint(for: d)
            let r: CGFloat = 11
            let rect = CGRect(x: s.x - r, y: s.y - r, width: 2 * r, height: 2 * r)
            ctx.fill(Path(ellipseIn: rect), with: .color(Color.umdRed))
            ctx.stroke(Path(ellipseIn: rect), with: .color(Color.black.opacity(0.85)), lineWidth: 3)
            ctx.fill(Path(ellipseIn: rect.insetBy(dx: 7, dy: 7)), with: .color(Color.umdGold))
        }
        // 5. User marker: gold navigation chevron on a translucent gold halo
        if let u = session.userMapPosition {
            let sp = vp.screenPoint(for: u)
            let c = CGPoint(x: sp.x, y: sp.y)
            let halo = Path(ellipseIn: CGRect(x: c.x - 19, y: c.y - 19, width: 38, height: 38))
            ctx.fill(halo, with: .color(Color.umdGold.opacity(0.2)))
            ctx.stroke(halo, with: .color(Color.white), lineWidth: 2)
            let a = vp.markerScreenAngle(forMapHeading: session.userMapHeading ?? 0)   // clockwise from up
            func pt(_ r: Double, _ t: Double) -> CGPoint { CGPoint(x: c.x + sin(a + t) * r, y: c.y - cos(a + t) * r) }
            var chevron = Path()
            chevron.move(to: pt(14, 0))
            chevron.addLine(to: pt(12, 2.4))
            chevron.addLine(to: pt(5, .pi))
            chevron.addLine(to: pt(12, -2.4))
            chevron.closeSubpath()
            ctx.fill(chevron, with: .color(Color.umdGold))
            ctx.stroke(chevron, with: .color(.black), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        }
    }
}
