import Foundation

// MARK: - Wall elevations
//
// Each side of a room drawn straight on, as you see it standing inside:
// where the doors and windows are, what stands against the wall, and how far
// everything is from the corners. Tile, cabinets and trim are laid out from
// this drawing, not from the plan.

public struct WallElevation: Hashable, Identifiable, Sendable {

    /// A rectangle on the wall. `x` is from the left corner as seen from
    /// inside the room, `y` from the floor; metres.
    public struct Box: Hashable, Identifiable, Sendable {
        public enum Kind: Hashable, Sendable { case door, window, opening, fixture }
        public var id: UUID
        public var kind: Kind
        public var label: String
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double
        public var status: ChangeStatus
    }

    public var id: Int
    /// "Wall A", going clockwise from the first side of the room.
    public var name: String
    public var length: Double
    /// Tallest part of the wall.
    public var height: Double
    /// Height along the wall where it changes: (from the left corner, height).
    public var profile: [(x: Double, height: Double)]
    public var boxes: [Box]
    /// Net area, openings taken out.
    public var netArea: Double

    public static func == (a: WallElevation, b: WallElevation) -> Bool {
        a.id == b.id && a.length == b.length && a.height == b.height && a.boxes == b.boxes
    }
    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(length)
        hasher.combine(boxes)
    }

    /// Positions along the floor worth dimensioning: corners and the edges of
    /// every door, window and fixture, left to right.
    public var stations: [Double] {
        var out: [Double] = []
        for x in ([0, length] + boxes.flatMap { [$0.x, $0.x + $0.width] }).sorted() {
            if let last = out.last, x - last < 0.02 { continue }
            out.append(min(max(x, 0), length))
        }
        return out
    }

    public static func compute(
        room: RoomShape, in level: LevelGeometry, phase: ConstructionPhase = .finished
    ) -> [WallElevation] {
        let faces = RoomFaces.compute(room: room, in: level, phase: phase).faces.filter { !$0.isFreestanding }
        // Stretches of one straight side, even over two wall records, are one
        // wall to the person tiling it.
        var sides: [[RoomFace]] = []
        for face in faces where face.length > 0.01 {
            if let last = sides.last?.last, last.end.distance(to: face.start) < 0.01,
               (last.end - last.start).normalized.cross((face.end - face.start).normalized).magnitude < 0.02 {
                sides[sides.count - 1].append(face)
            } else {
                sides.append([face])
            }
        }
        if sides.count > 1, let first = sides.first?.first, let last = sides.last?.last,
           last.end.distance(to: first.start) < 0.01,
           (last.end - last.start).normalized.cross((first.end - first.start).normalized).magnitude < 0.02 {
            sides[0] = sides.removeLast() + sides[0]
        }

        let fixtures = level.fixtures.filter {
            phase.includes($0.changeStatus) && $0.category != .custom
                && ($0.roomID == room.id || ($0.roomID == nil && GeometryOps.polygonContains(room.polygon, $0.center)))
        }
        // The outline runs counter-clockwise; people read a room clockwise.
        return sides.reversed().enumerated().map { index, side in
            elevation(index: index, side: side, fixtures: fixtures)
        }
    }

    private static func elevation(index: Int, side: [RoomFace], fixtures: [FixtureItem]) -> WallElevation {
        let start = side[0].start
        let end = side[side.count - 1].end
        let length = start.distance(to: end)
        let along = (end - start).normalized
        let inward = along.perpendicular
        // With the room on the left of the outline, facing the wall puts the
        // outline's end on the left hand.
        func fromLeft(_ t: Double, _ width: Double) -> Double { length - t - width }

        var boxes: [Box] = []
        var seen: Set<UUID> = []
        var profile: [(x: Double, height: Double)] = []
        for face in side {
            let t = (face.start - start).dot(along)
            profile.append((fromLeft(t, face.length), face.height))
            for cut in face.openings {
                let kind: Box.Kind = cut.opening.kind == .window ? .window : cut.opening.kind == .door ? .door : .opening
                let box = Box(
                    id: cut.opening.id, kind: kind, label: cut.opening.label ?? cut.opening.kind.displayName,
                    x: fromLeft(t + cut.offset, cut.width), y: cut.bottom,
                    width: cut.width, height: max(0, cut.top - cut.bottom), status: cut.opening.changeStatus)
                if seen.insert(cut.opening.id).inserted { boxes.append(box) }
            }
        }
        let tallest = side.map(\.height).max() ?? 0
        for fixture in fixtures {
            let near = fixture.corners.filter { abs(($0 - start).dot(inward)) < 0.2 }
            guard near.count >= 2 else { continue }
            let ts = fixture.corners.map { ($0 - start).dot(along) }
            let from = max(0, ts.min() ?? 0), to = min(length, ts.max() ?? 0)
            guard to - from > 0.1 else { continue }
            let extent = FixtureMounting.extent(of: fixture)
            let bottom = max(0, extent.bottom), top = min(extent.top, max(tallest, extent.bottom + 0.05))
            boxes.append(Box(
                id: fixture.id, kind: .fixture, label: fixture.displayName,
                x: fromLeft(from, to - from), y: bottom, width: to - from, height: max(0.02, top - bottom),
                status: fixture.changeStatus))
        }
        return WallElevation(
            id: index, name: "Wall \(letter(index))", length: length, height: tallest,
            profile: profile.sorted { $0.x < $1.x }, boxes: boxes,
            netArea: side.reduce(0) { $0 + $1.netArea })
    }

    /// A…Z, then AA, AB…
    static func letter(_ index: Int) -> String {
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        return index < 26 ? String(letters[index]) : String(letters[index / 26 - 1]) + String(letters[index % 26])
    }
}
