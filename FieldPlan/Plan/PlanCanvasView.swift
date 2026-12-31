import SwiftUI
import FieldPlanCore

/// Interactive plan canvas: pan, pinch zoom, two-finger rotate, tap and
/// drag callbacks in plan space. Shared by the viewer and the editor.
struct PlanCanvasView: View {
    let scene: PlanScene
    var visibleLayers: Set<PlanLayerKind>? = nil
    var overlay: [PlanPrimitive] = []
    /// Tap in plan coordinates (meters) + current tolerance in meters.
    var onTap: ((Vec2, Double) -> Void)? = nil
    /// Element drag support. Called with phase; return true to consume the
    /// gesture (element move) or false to let the canvas pan instead.
    var onDragStart: ((Vec2, Double) -> Bool)? = nil
    var onDragChanged: ((Vec2) -> Void)? = nil
    var onDragEnded: ((Vec2) -> Void)? = nil
    /// A second finger landed: the gesture was a pinch all along, so whatever
    /// the first finger moved goes back.
    var onDragCancelled: (() -> Void)? = nil
    var showGrid = false

    @Environment(\.colorScheme) private var colorScheme
    /// Where the user has moved the plan to; only read once `userMoved`.
    @State private var transform = PlanViewTransform()
    @State private var userMoved = false
    /// The drawing the view is fitted to until then.
    @State private var fitted: Rect2? = nil
    @State private var baseScale: CGFloat? = nil
    @State private var baseRotation: CGFloat? = nil
    @State private var basePan: CGPoint? = nil
    @State private var dragConsumed: Bool? = nil
    @State private var dragCancelled = false

    /// Tap tolerance: 22 pt converted to meters at the current zoom.
    private func tolerance(_ view: PlanViewTransform) -> Double {
        Double(22 / max(view.scale, 1))
    }

    var body: some View {
        GeometryReader { geo in
            let view = current(in: geo.size)
            Canvas { context, size in
                if showGrid {
                    drawGrid(context: context, size: size, transform: view)
                }
                PlanSceneRenderer.draw(
                    scene, in: context,
                    transform: view,
                    visibleLayers: visibleLayers,
                    dark: colorScheme == .dark,
                    overlay: overlay)
            }
            .background(Color(colorScheme == .dark ? .black : .systemBackground))
            .contentShape(Rectangle())
            .gesture(combinedGesture(in: geo.size))
            .onTapGesture { location in
                onTap?(view.toPlan(location), tolerance(view))
            }
            .onTapGesture(count: 2) {
                userMoved = false
                fitted = scene.bounds
            }
            .onAppear { fitted = fitBounds }
            .onChange(of: scene.bounds) { _, _ in fitted = fitBounds }
            .onChange(of: geo.size) { oldSize, newSize in
                guard userMoved else { return }
                // Keep what was in the middle in the middle.
                transform.offset.x += (newSize.width - oldSize.width) / 2
                transform.offset.y += (newSize.height - oldSize.height) / 2
                transform.viewCenter = CGPoint(x: newSize.width / 2, y: newSize.height / 2)
            }
        }
        .clipped()
    }

    /// Until the user moves it the plan is fitted to the space there is, worked
    /// out at every draw. It is not set from appear and change events: a screen
    /// sliding in, with a plan still being read from disk, can lose those, and
    /// then the plan opens off the edge.
    private func current(in size: CGSize) -> PlanViewTransform {
        userMoved ? transform : PlanViewTransform.fitting(bounds: fitBounds, in: size)
    }

    /// Small changes, like a wall being edited, do not re-fit the view.
    private var fitBounds: Rect2 {
        let bounds = scene.bounds
        guard let last = fitted, !last.isNull, !bounds.isNull else { return bounds }
        let span = max(last.width, last.height)
        guard span > 0.01 else { return bounds }
        let grew = max(bounds.width, bounds.height) / span
        let moved = bounds.center.distance(to: last.center) > span / 2
        return grew > 1.5 || grew < 0.6 || moved ? bounds : last
    }

    /// The view belongs to the user from the first touch that moves something.
    private func takeOver(in size: CGSize) {
        guard !userMoved else { return }
        transform = current(in: size)
        userMoved = true
    }

    // MARK: - Gestures

    private func combinedGesture(in size: CGSize) -> some Gesture {
        let drag = DragGesture(minimumDistance: 2)
            .onChanged { value in
                if dragCancelled { return }
                if dragConsumed == nil {
                    takeOver(in: size)
                    let planStart = transform.toPlan(value.startLocation)
                    dragConsumed = onDragStart?(planStart, tolerance(transform)) ?? false
                }
                if dragConsumed == true {
                    onDragChanged?(transform.toPlan(value.location))
                } else {
                    if basePan == nil { basePan = transform.offset }
                    // Pan in view space, honoring the current rotation.
                    let t = value.translation
                    let r = -transform.rotation
                    let dx = t.width * cos(r) - t.height * sin(r)
                    let dy = t.width * sin(r) + t.height * cos(r)
                    transform.offset = CGPoint(
                        x: (basePan?.x ?? 0) + dx,
                        y: (basePan?.y ?? 0) + dy)
                }
            }
            .onEnded { value in
                if dragConsumed == true {
                    onDragEnded?(transform.toPlan(value.location))
                }
                dragConsumed = nil
                dragCancelled = false
                basePan = nil
            }

        let zoom = MagnifyGesture()
            .onChanged { value in
                cancelElementDrag()
                takeOver(in: size)
                if baseScale == nil { baseScale = transform.scale }
                let newScale = min(max((baseScale ?? 60) * value.magnification, 4), 2000)
                // Keep the view center fixed while zooming.
                let factor = newScale / transform.scale
                transform.offset = CGPoint(
                    x: transform.viewCenter.x + (transform.offset.x - transform.viewCenter.x) * factor,
                    y: transform.viewCenter.y + (transform.offset.y - transform.viewCenter.y) * factor)
                transform.scale = newScale
            }
            .onEnded { _ in baseScale = nil }

        let rotate = RotateGesture()
            .onChanged { value in
                cancelElementDrag()
                takeOver(in: size)
                if baseRotation == nil { baseRotation = transform.rotation }
                let raw = (baseRotation ?? 0) + CGFloat(value.rotation.radians)
                // A pinch to zoom always carries a little twist with it. Snap
                // to the nearest quarter turn so the plan sits square unless
                // it is turned deliberately, instead of drifting off-axis.
                let quarter = CGFloat.pi / 2
                let nearest = (raw / quarter).rounded() * quarter
                transform.rotation = abs(raw - nearest) < 0.20 ? nearest : raw
            }
            .onEnded { _ in baseRotation = nil }

        return drag.simultaneously(with: zoom).simultaneously(with: rotate)
    }

    private func cancelElementDrag() {
        guard dragConsumed == true else { return }
        dragConsumed = false
        dragCancelled = true
        onDragCancelled?()
    }

    // MARK: - Grid

    private func drawGrid(context: GraphicsContext, size: CGSize, transform: PlanViewTransform) {
        // 1 ft grid, fading out when cells get tiny.
        let step = CGFloat(UnitConstants.metersPerFoot) * transform.scale
        guard step > 8 else { return }
        let color = Color(UIColor.systemGray.withAlphaComponent(step > 24 ? 0.22 : 0.12))

        // Grid is drawn in plan space between the visible plan corners; with
        // rotation active we simply cover the bounding plan region.
        let corners = [
            transform.toPlan(.zero),
            transform.toPlan(CGPoint(x: size.width, y: 0)),
            transform.toPlan(CGPoint(x: 0, y: size.height)),
            transform.toPlan(CGPoint(x: size.width, y: size.height)),
        ]
        let bounds = Rect2(containing: corners)
        let ft = UnitConstants.metersPerFoot
        let startX = (bounds.minX / ft).rounded(.down) * ft
        let startY = (bounds.minY / ft).rounded(.down) * ft
        var path = Path()
        var x = startX
        while x <= bounds.maxX {
            path.move(to: transform.toView(Vec2(x, bounds.minY)))
            path.addLine(to: transform.toView(Vec2(x, bounds.maxY)))
            x += ft
        }
        var y = startY
        while y <= bounds.maxY {
            path.move(to: transform.toView(Vec2(bounds.minX, y)))
            path.addLine(to: transform.toView(Vec2(bounds.maxX, y)))
            y += ft
        }
        context.stroke(path, with: .color(color), lineWidth: 0.5)
    }
}
