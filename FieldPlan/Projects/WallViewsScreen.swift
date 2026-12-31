import SwiftUI
import FieldPlanCore

/// Every wall of a room drawn straight on, with the numbers a tile or cabinet
/// layout needs.
struct WallViewsScreen: View {
    let room: RoomShape
    let level: LevelGeometry
    let projectName: String

    var body: some View {
        let walls = WallElevation.compute(room: room, in: level)
        ScrollView {
            VStack(spacing: 20) {
                if walls.isEmpty {
                    ContentUnavailableView("No Walls", systemImage: "square.dashed",
                                           description: Text("This room has no walls on the plan yet."))
                }
                ForEach(walls) { wall in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(wall.name).font(.headline)
                            Spacer()
                            Text("\(SettingsStore.shared.formatter.area(wall.netArea)) net")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        WallDrawing(wall: wall, formatter: SettingsStore.shared.formatter)
                            .aspectRatio(WallDrawing.aspect(wall), contentMode: .fit)
                    }
                    .padding()
                    .background(RoundedRectangle(cornerRadius: AppTheme.corner).fill(Color(.secondarySystemGroupedBackground)))
                }
                Text("Drawn as you see each wall standing inside the room. Check with a tape before cutting or ordering.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("\(room.name) Walls")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !walls.isEmpty, let image = sheet(walls) {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: image, preview: SharePreview("\(room.name) walls", image: image))
                }
            }
        }
    }

    /// All the walls on one white sheet, for a text to the tile setter.
    @MainActor
    private func sheet(_ walls: [WallElevation]) -> Image? {
        let formatter = SettingsStore.shared.formatter
        let renderer = ImageRenderer(content:
            VStack(alignment: .leading, spacing: 24) {
                Text("\(projectName) — \(room.name)").font(.title2.weight(.bold))
                ForEach(walls) { wall in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(wall.name).font(.headline)
                        WallDrawing(wall: wall, formatter: formatter)
                            .frame(width: 700, height: 700 / WallDrawing.aspect(wall))
                    }
                }
            }
            .padding(32)
            .background(Color.white)
            .environment(\.colorScheme, .light))
        renderer.scale = 2
        return renderer.uiImage.map(Image.init(uiImage:))
    }
}

struct WallDrawing: View {
    let wall: WallElevation
    let formatter: UnitFormatter

    private static let sideMargin: CGFloat = 0.10
    private static let laneCount: CGFloat = 2

    /// Width over height of the whole drawing, dimension lanes included.
    static func aspect(_ wall: WallElevation) -> CGFloat {
        CGFloat(max(0.9, min(2.6, wall.length / (wall.height + 0.9))))
    }

    var body: some View {
        Canvas { context, size in
            let ink = Color.primary, quiet = Color.secondary
            let lane: CGFloat = 22
            let left: CGFloat = 46, right: CGFloat = 10, top: CGFloat = 8
            let bottom = lane * Self.laneCount + 6
            let scale = min((size.width - left - right) / CGFloat(max(wall.length, 0.1)),
                            (size.height - top - bottom) / CGFloat(max(wall.height, 0.1)))
            let origin = CGPoint(x: left + ((size.width - left - right) - CGFloat(wall.length) * scale) / 2,
                                 y: size.height - bottom)
            func at(_ x: Double, _ y: Double) -> CGPoint {
                CGPoint(x: origin.x + CGFloat(x) * scale, y: origin.y - CGFloat(y) * scale)
            }

            // The wall itself, stepped where its height changes.
            var outline = Path()
            outline.move(to: at(0, 0))
            for (i, part) in wall.profile.enumerated() {
                let end = i + 1 < wall.profile.count ? wall.profile[i + 1].x : wall.length
                outline.addLine(to: at(part.x, part.height))
                outline.addLine(to: at(end, part.height))
            }
            outline.addLine(to: at(wall.length, 0))
            outline.closeSubpath()
            context.fill(outline, with: .color(ink.opacity(0.04)))
            context.stroke(outline, with: .color(ink), lineWidth: 1.6)

            for box in wall.boxes.sorted(by: { ($0.kind == .fixture ? 1 : 0) < ($1.kind == .fixture ? 1 : 0) }) {
                let corner = at(box.x, box.y + box.height)
                let rect = CGRect(x: corner.x, y: corner.y, width: CGFloat(box.width) * scale, height: CGFloat(box.height) * scale)
                let tint: Color = box.status == .new ? .blue : box.kind == .fixture ? quiet : ink
                if box.kind == .fixture {
                    context.fill(Path(rect), with: .color(tint.opacity(0.12)))
                    context.stroke(Path(rect), with: .color(tint), style: StrokeStyle(lineWidth: 0.8, dash: [4, 3]))
                } else {
                    context.fill(Path(rect), with: .color(Color(.systemBackground)))
                    context.stroke(Path(rect), with: .color(tint), lineWidth: 1.2)
                    if box.kind == .window {
                        var cross = Path()
                        cross.move(to: CGPoint(x: rect.midX, y: rect.minY)); cross.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
                        cross.move(to: CGPoint(x: rect.minX, y: rect.midY)); cross.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
                        context.stroke(cross, with: .color(tint.opacity(0.5)), lineWidth: 0.6)
                    }
                }
                // Name, and for openings the size and the sill: what gets ordered.
                var words = [box.label]
                if box.kind != .fixture {
                    words.append("\(formatter.length(box.width)) × \(formatter.length(box.height))")
                    if box.kind == .window { words.append("sill \(formatter.length(box.y))") }
                }
                for count in stride(from: words.count, to: 0, by: -1) {
                    let text = context.resolve(Text(words.prefix(count).joined(separator: "\n")).font(.system(size: 9)).foregroundColor(tint))
                    let fit = text.measure(in: CGSize(width: 400, height: 200))
                    if fit.width < rect.width - 4 && fit.height < rect.height - 2 {
                        context.draw(text, at: CGPoint(x: rect.midX, y: rect.midY))
                        break
                    }
                }
            }

            // Height, up the left side.
            dimension(context, from: CGPoint(x: origin.x - 16, y: origin.y), to: CGPoint(x: origin.x - 16, y: at(0, wall.height).y),
                      text: formatter.length(wall.height), vertical: true)
            // Stations, then the whole length.
            let stations = wall.stations
            if stations.count > 2 {
                for (a, b) in zip(stations, stations.dropFirst()) {
                    dimension(context, from: CGPoint(x: at(a, 0).x, y: origin.y + lane * 0.6),
                              to: CGPoint(x: at(b, 0).x, y: origin.y + lane * 0.6), text: formatter.length(b - a), vertical: false)
                }
            }
            dimension(context, from: CGPoint(x: at(0, 0).x, y: origin.y + lane * 1.7),
                      to: CGPoint(x: at(wall.length, 0).x, y: origin.y + lane * 1.7), text: formatter.length(wall.length), vertical: false)
        }
        .accessibilityElement()
        .accessibilityLabel(spoken)
    }

    private func dimension(_ context: GraphicsContext, from: CGPoint, to: CGPoint, text: String, vertical: Bool) {
        var line = Path()
        line.move(to: from); line.addLine(to: to)
        for p in [from, to] {
            line.move(to: CGPoint(x: p.x - 3, y: p.y + 3)); line.addLine(to: CGPoint(x: p.x + 3, y: p.y - 3))
        }
        context.stroke(line, with: .color(.secondary), lineWidth: 0.7)
        let label = context.resolve(Text(text).font(.system(size: 9, weight: .medium)).foregroundColor(.primary))
        let size = label.measure(in: CGSize(width: 200, height: 40))
        let middle = CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
        let room = vertical ? abs(to.y - from.y) : abs(to.x - from.x)
        // A number that does not fit its gap is left off: two overlapping
        // numbers read as a third, wrong one.
        guard size.width + 4 < room else { return }
        var copy = context
        copy.translateBy(x: middle.x, y: middle.y)
        if vertical { copy.rotate(by: .degrees(-90)) }
        copy.fill(Path(CGRect(x: -size.width / 2 - 2, y: -size.height / 2, width: size.width + 4, height: size.height)),
                  with: .color(Color(.systemBackground)))
        copy.draw(label, at: .zero)
    }

    private var spoken: String {
        let things = wall.boxes.map { "\($0.label), \(formatter.length($0.width)) wide, \(formatter.length($0.x)) from the left" }
        return "\(wall.name), \(formatter.length(wall.length)) long, \(formatter.length(wall.height)) high. " + things.joined(separator: ". ")
    }
}
