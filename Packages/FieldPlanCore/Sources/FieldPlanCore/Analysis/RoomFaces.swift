import Foundation

// MARK: - Room faces
//
// The one place that answers "which piece of which wall does this room see?"
//
// A wall is shared: a long partition can run past three rooms, and a door in
// it opens into two of them at most. Subtracting every opening of every wall
// a room touches — which is what the quantities used to do — takes the
// bedroom door out of the bathroom's paint, too. So each side of a room is
// laid against the walls behind it, stretch by stretch, and an opening counts
// for a room only when it is on the stretch that room can see.
//
// The same walk decides what is there at all. A renovation has two honest
// answers: the property as it stands, and the property when the work is done.

/// Which state of the job a quantity describes.
public enum ConstructionPhase: String, Codable, Sendable {
    /// As it stands: everything but the proposed work.
    case existing
    /// When the work is done: everything but what is demolished.
    case finished

    public func includes(_ status: ChangeStatus) -> Bool {
        switch self {
        case .existing: return status != .new
        case .finished: return status != .demolish
        }
    }
}

/// The part of an opening that is cut out of one face.
public struct FaceOpening: Hashable, Sendable {
    public var opening: WallOpening
    public var wallID: UUID
    /// From the start of the face to the near edge of the opening (m).
    public var offset: Double
    /// Width on this face (m); less than the opening's when it runs past a corner.
    public var width: Double
    /// Bottom and top above the floor (m), clipped to the face.
    public var bottom: Double
    public var top: Double
    /// Whether the middle of the opening is on this face — true for exactly
    /// one stretch, so counting these counts doors, not pieces of doors.
    public var isCounted: Bool

    public var area: Double { width * max(0, top - bottom) }
    public var reachesFloor: Bool { opening.kind != .window && opening.sillHeight < 0.05 }
}

/// One flat, finished surface of a room: a stretch of one side with one wall
/// behind it.
public struct RoomFace: Hashable, Sendable {
    public var start: Vec2
    public var end: Vec2
    public var height: Double
    /// Nil when the plan has no wall record behind this side.
    public var wallID: UUID?
    public var wallStatus: ChangeStatus
    public var openings: [FaceOpening]
    /// Length along the floor hidden by built-ins (cabinets, tub, shower),
    /// not counting the part that is a doorway anyway.
    public var builtInLength: Double
    /// Share of length × height that is really wall: under 1 for a gable end.
    public var fill: Double = 1
    /// True for the two sides of a partition standing inside the room.
    public var isFreestanding: Bool

    public var length: Double { start.distance(to: end) }
    public var grossArea: Double { length * height * fill }
    public var openingArea: Double { openings.reduce(0) { $0 + $1.area } }
    public var netArea: Double { max(0, grossArea - openingArea) }
    public var floorOpeningWidth: Double {
        openings.filter(\.reachesFloor).reduce(0) { $0 + $1.width }
    }

    /// Net area between the floor and `limit`.
    public func netArea(upTo limit: Double) -> Double {
        // A gable loses its corners from the top, so the bottom is all there.
        let gross = min(length * min(limit, height), grossArea)
        let cut = openings.reduce(0.0) { $0 + $1.width * max(0, min($1.top, limit) - $1.bottom) }
        return max(0, gross - cut)
    }
}

public struct RoomFaces: Sendable {
    public var faces: [RoomFace]
    /// Length of the room's boundary with nothing standing on it: the open
    /// side of a kitchen, or where a wall comes out.
    public var openSideLength: Double

    /// How far a wall's centerline may be from the room's side, past half its
    /// own thickness. Room polygons follow the finished faces; older plans and
    /// hand-drawn rooms follow the centerline.
    static let reach = 0.15
    /// A room names its own walls, so those are trusted from further away.
    static let ownReach = 0.40
    /// A hole in the record shorter than this is a corner, not an open side.
    static let cornerGap = 0.30

    public static func compute(
        room: RoomShape, in level: LevelGeometry, phase: ConstructionPhase = .finished
    ) -> RoomFaces {
        let polygon = GeometryOps.counterClockwise(room.polygon)
        guard polygon.count >= 3 else { return RoomFaces(faces: [], openSideLength: 0) }

        let own = Set(room.wallIDs)
        let ceiling = resolvedCeiling(room: room, level: level)
        let builtIns = builtInFootprints(room: room, level: level, phase: phase)

        // A room with no walls on record (drawn by hand, or typed in) is
        // still a room with walls: its outline at its ceiling height.
        let ownWalls = level.walls(for: room)
        if ownWalls.isEmpty {
            let height = ceiling.height ?? 0
            var faces: [RoomFace] = []
            for i in polygon.indices {
                let a = polygon[i], b = polygon[(i + 1) % polygon.count]
                faces.append(RoomFace(
                    start: a, end: b, height: height, wallID: nil, wallStatus: .existing, openings: [],
                    builtInLength: covered(from: a, to: b, by: builtIns, excluding: []), isFreestanding: false))
            }
            return RoomFaces(faces: faces, openSideLength: 0)
        }

        var faces: [RoomFace] = []
        var open = 0.0
        var used: Set<UUID> = []

        for i in polygon.indices {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            let length = a.distance(to: b)
            guard length > 1e-6 else { continue }
            let direction = (b - a) / length

            let behind = level.walls.compactMap { wall -> Backing? in
                Backing(wall: wall, along: a, direction: direction, length: length, isOwn: own.contains(wall.id))
            }
            for stretch in stretches(length: length, behind: behind, phase: phase) {
                guard let backing = stretch.backing else {
                    open += stretch.to - stretch.from
                    continue
                }
                let wall = backing.wall
                used.insert(wall.id)
                let height = faceHeight(
                    wall: wall, ceiling: ceiling, inward: direction.perpendicular,
                    from: a + direction * stretch.from, to: a + direction * stretch.to)
                var cuts: [FaceOpening] = []
                for opening in wall.openings where phase.includes(opening.changeStatus) {
                    let one = (wall.point(atOffset: opening.startOffset) - a).dot(direction)
                    let two = (wall.point(atOffset: opening.endOffset) - a).dot(direction)
                    let from = max(min(one, two), stretch.from)
                    let to = min(max(one, two), stretch.to)
                    guard to - from > 1e-6 else { continue }
                    let middle = (one + two) / 2
                    let bottom = opening.kind == .door ? 0 : max(0, opening.sillHeight)
                    cuts.append(FaceOpening(
                        opening: opening, wallID: wall.id, offset: from - stretch.from, width: to - from,
                        bottom: min(bottom, height), top: min(bottom + opening.height, height),
                        isCounted: middle >= stretch.from && middle < stretch.to))
                }
                let start = a + direction * stretch.from
                let end = a + direction * stretch.to
                let doorways = cuts.filter(\.reachesFloor).map { ($0.offset, $0.offset + $0.width) }
                faces.append(RoomFace(
                    start: start, end: end, height: height, wallID: wall.id, wallStatus: wall.changeStatus,
                    openings: cuts,
                    builtInLength: covered(from: start, to: end, by: builtIns, excluding: doorways),
                    fill: wall.profileFill, isFreestanding: false))
            }
        }

        // A partition standing inside the room — usually a new wall that has
        // not been turned into a room division — is finished on both sides.
        for wall in level.walls where phase.includes(wall.changeStatus) && !used.contains(wall.id) {
            guard wall.length > 0.2, GeometryOps.polygonContains(polygon, wall.midpoint) else { continue }
            let clearance = GeometryOps.distanceToPolygonBoundary(polygon, wall.midpoint)
            guard clearance > wall.thickness / 2 + reach else { continue }
            // Around a closet or a stair standing in the middle of the room,
            // only the outside of each wall belongs to this room.
            let core = (room.holes ?? []).first {
                GeometryOps.distanceToPolygonBoundary($0, wall.midpoint) < wall.thickness / 2 + reach
            }
            let side = wall.direction.perpendicular * (wall.thickness / 2)
            for (index, offset) in [side, side * -1].enumerated() {
                if let core, GeometryOps.polygonContains(core, wall.midpoint + offset.normalized * (wall.thickness / 2 + reach)) { continue }
                let height = faceHeight(wall: wall, ceiling: ceiling, inward: offset, from: wall.start, to: wall.end)
                let cuts = wall.openings.filter { phase.includes($0.changeStatus) }.map { opening -> FaceOpening in
                    let bottom = opening.kind == .door ? 0 : max(0, opening.sillHeight)
                    return FaceOpening(
                        opening: opening, wallID: wall.id, offset: max(0, opening.startOffset),
                        width: min(opening.width, wall.length),
                        bottom: min(bottom, height), top: min(bottom + opening.height, height),
                        isCounted: index == 0 || core != nil)
                }
                faces.append(RoomFace(
                    start: wall.start + offset, end: wall.end + offset, height: height,
                    wallID: wall.id, wallStatus: wall.changeStatus, openings: cuts,
                    builtInLength: 0, fill: wall.profileFill, isFreestanding: true))
            }
        }
        return RoomFaces(faces: faces, openSideLength: open)
    }

    // MARK: Heights

    /// A ceiling height somebody measured outranks the scanner's wall height:
    /// typing 8'-4" off a laser has to move the paint, not just the label.
    private static func resolvedCeiling(
        room: RoomShape, level: LevelGeometry
    ) -> (height: Double?, isMeasured: Bool) {
        let measured: Set<MeasurementSource> = [.manualEntry, .laserVerified, .arMeasured, .edited]
        if let h = room.ceilingHeight, h > 0 {
            return (h, measured.contains(room.ceilingHeightSource))
        }
        return (level.walls(for: room).map(\.height).max(), false)
    }

    /// Height of the wall on this room's side of it. Two rooms can share a
    /// wall under different ceilings, and the scan saw each one.
    private static func faceHeight(
        wall: Wall, ceiling: (height: Double?, isMeasured: Bool), inward: Vec2, from: Vec2, to: Vec2
    ) -> Double {
        var seen = wall.height
        let faces = wall.scannedFaces ?? []
        // A height typed over the scan's outranks the scan.
        if let tallest = faces.map(\.height).max(), abs(tallest - wall.height) < 0.01 {
            let along = (to - from).normalized
            let length = from.distance(to: to)
            var widest = 0.05
            for face in faces where (face.midpoint - wall.start).dot(inward.normalized) >= -0.005 {
                let s = (face.start - from).dot(along), e = (face.end - from).dot(along)
                let shared = min(length, max(s, e)) - max(0, min(s, e))
                if shared > widest { (widest, seen) = (shared, face.height) }
            }
        }
        guard ceiling.isMeasured, let height = ceiling.height else { return seen }
        // A knee wall or a half wall stays the height it was found at.
        return seen < height * 0.8 ? seen : height
    }

    // MARK: What stands behind a side

    private struct Backing {
        var wall: Wall
        var from: Double
        var to: Double
        var gap: Double

        init?(wall: Wall, along origin: Vec2, direction: Vec2, length: Double, isOwn: Bool) {
            guard wall.length > 1e-6 else { return nil }
            // Within ten degrees of the side.
            guard abs(wall.direction.cross(direction)) < 0.174 else { return nil }
            let s = (wall.start - origin).dot(direction)
            let e = (wall.end - origin).dot(direction)
            let from = max(0, min(s, e)), to = min(length, max(s, e))
            guard to - from > 1e-6 else { return nil }
            let middle = origin + direction * ((from + to) / 2)
            let gap = GeometryOps.distanceToSegment(middle, wall.start, wall.end)
            let limit = isOwn
                ? max(RoomFaces.ownReach, wall.thickness / 2 + RoomFaces.reach)
                : wall.thickness / 2 + RoomFaces.reach
            guard gap <= limit else { return nil }
            // The walls of the room next door are parallel too; a wall that
            // stands inside this room is not behind this side.
            let inward = (wall.midpoint - origin).dot(direction.perpendicular)
            guard isOwn || inward <= wall.thickness / 2 + 0.03 else { return nil }
            self.wall = wall
            self.from = from
            self.to = to
            self.gap = gap
        }
    }

    private struct Stretch {
        var from: Double
        var to: Double
        var backing: Backing?
    }

    /// Splits a side into stretches, each with the nearest standing wall
    /// behind it. Where only a demolished wall stood, the side is open.
    private static func stretches(length: Double, behind: [Backing], phase: ConstructionPhase) -> [Stretch] {
        let standing = behind.filter { phase.includes($0.wall.changeStatus) }
        let removed = behind.filter { !phase.includes($0.wall.changeStatus) }
        var cuts: [Double] = [0, length]
        for b in standing + removed { cuts += [b.from, b.to] }
        cuts.sort()

        var raw: [Stretch] = []
        var gone: [Bool] = []
        for (from, to) in zip(cuts, cuts.dropFirst()) where to - from > 1e-6 {
            let mid = (from + to) / 2
            let backing = standing.filter { $0.from <= mid && $0.to >= mid }.min { $0.gap < $1.gap }
            raw.append(Stretch(from: from, to: to, backing: backing))
            gone.append(backing == nil && removed.contains { $0.from <= mid && $0.to >= mid })
        }
        // Corner gaps take the wall beside them.
        for i in raw.indices where raw[i].backing == nil && !gone[i] && raw[i].to - raw[i].from < cornerGap {
            if i > 0, let left = raw[i - 1].backing {
                raw[i].backing = left
            } else if i + 1 < raw.count, let right = raw[i + 1].backing {
                raw[i].backing = right
            }
        }
        // Join neighbours that share a wall.
        var joined: [Stretch] = []
        for stretch in raw {
            if let last = joined.last, last.backing?.wall.id == stretch.backing?.wall.id {
                joined[joined.count - 1].to = stretch.to
            } else {
                joined.append(stretch)
            }
        }
        return joined
    }

    // MARK: Built-ins

    /// Things trim stops at rather than runs behind.
    static let builtInCategories: Set<FixtureCategory> = [
        .cabinetBase, .vanity, .bathtub, .shower, .fireplace, .dishwasher, .stove, .oven,
    ]

    private static func builtInFootprints(
        room: RoomShape, level: LevelGeometry, phase: ConstructionPhase
    ) -> [[Vec2]] {
        level.fixtures.filter { fixture in
            builtInCategories.contains(fixture.category)
                && phase.includes(fixture.changeStatus)
                && (fixture.roomID == room.id
                    || (fixture.roomID == nil && GeometryOps.polygonContains(room.polygon, fixture.center)))
        }.map(\.corners)
    }

    /// Length of the segment a→b with a built-in standing against it.
    private static func covered(
        from a: Vec2, to b: Vec2, by footprints: [[Vec2]], excluding doorways: [(Double, Double)]
    ) -> Double {
        let length = a.distance(to: b)
        guard length > 1e-6 else { return 0 }
        let direction = (b - a) / length
        let inward = direction.perpendicular
        var spans: [(Double, Double)] = []
        for corners in footprints {
            // "Against the wall" is a back within 15 cm of it.
            let near = corners.filter { abs(($0 - a).dot(inward)) < 0.15 }
            guard near.count >= 2 else { continue }
            let along = near.map { ($0 - a).dot(direction) }
            let from = max(0, along.min() ?? 0), to = min(length, along.max() ?? 0)
            if to - from > 0.05 { spans.append((from, to)) }
        }
        var total = 0.0
        var reached = 0.0
        for span in spans.sorted(by: { $0.0 < $1.0 }) {
            let from = max(span.0, reached)
            guard span.1 > from else { continue }
            total += span.1 - from
            for door in doorways {
                total -= max(0, min(span.1, door.1) - max(from, door.0))
            }
            reached = span.1
        }
        return max(0, total)
    }
}
