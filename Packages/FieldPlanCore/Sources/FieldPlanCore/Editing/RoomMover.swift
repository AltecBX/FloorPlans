import Foundation

// MARK: - Moving rooms into place
//
// A second visit to a property has no idea where the first one started, so its
// rooms arrive beside the plan instead of in it. They are measured correctly;
// they are only in the wrong place. Everything here is therefore a rigid
// motion — a slide and a turn — applied to the rooms and whatever belongs to
// them alone. No wall gets longer and no room gets bigger, whatever the
// neighbours look like.

/// A slide and a turn.
public struct RigidMotion: Hashable, Sendable {
    /// Turn about the origin, radians counter-clockwise, applied first.
    public var angle: Double
    public var translation: Vec2

    public static let identity = RigidMotion(angle: 0, translation: .zero)

    public init(angle: Double, translation: Vec2) {
        self.angle = GeometryAngle.normalize(angle)
        self.translation = translation
    }

    public init(translation: Vec2) {
        self.init(angle: 0, translation: translation)
    }

    public init(rotation: Double, about pivot: Vec2) {
        self.init(angle: rotation, translation: .zero)
        translation = pivot - turned(pivot)
    }

    /// Quarter turns are exact, so a square room stays square to the page.
    private func turned(_ p: Vec2) -> Vec2 {
        let quarters = angle / (.pi / 2)
        if abs(quarters - quarters.rounded()) < 1e-12 {
            switch ((Int(quarters.rounded()) % 4) + 4) % 4 {
            case 1: return Vec2(-p.y, p.x)
            case 2: return Vec2(-p.x, -p.y)
            case 3: return Vec2(p.y, -p.x)
            default: return p
            }
        }
        return p.rotated(by: angle)
    }

    public func apply(to point: Vec2) -> Vec2 { turned(point) + translation }

    /// This motion followed by another.
    public func then(_ next: RigidMotion) -> RigidMotion {
        RigidMotion(angle: angle + next.angle, translation: next.apply(to: translation))
    }

    public var inverse: RigidMotion {
        let back = RigidMotion(angle: -angle, translation: .zero)
        return RigidMotion(angle: -angle, translation: back.apply(to: translation) * -1)
    }

    public var isIdentity: Bool { abs(angle) < 1e-12 && translation.length < 1e-12 }
}

/// What travels with a set of rooms.
public struct RoomGroup: Hashable, Sendable {
    public var roomIDs: Set<UUID>
    /// Walls that belong to these rooms and no other.
    public var wallIDs: Set<UUID>
    /// Walls shared with a room that stays. They stay with it.
    public var sharedWallIDs: Set<UUID>
    public var fixtureIDs: Set<UUID>
    public var annotationIDs: Set<UUID>
}

/// How a set of rooms settled against its neighbours.
public struct RoomSnap: Hashable, Sendable {
    public enum Fit: String, Hashable, Sendable {
        /// Both rooms use one wall: their faces are its thickness apart.
        case sharedWall
        /// Two walls standing against each other.
        case backToBack
    }

    /// The motion from where the rooms are to where they fit.
    public var motion: RigidMotion
    public var fit: Fit
    /// The wall that moved and the wall it settled against.
    public var movingWallID: UUID
    public var stayingWallID: UUID
}

public extension EditorEngine {

    // MARK: What moves

    static func roomGroup(in level: LevelGeometry, roomIDs: Set<UUID>) -> RoomGroup {
        let moving = level.rooms.filter { roomIDs.contains($0.id) }
        let staying = level.rooms.filter { !roomIDs.contains($0.id) }
        // A room's own list says whose wall is whose. Going by position would
        // call two rooms' separate walls shared the moment they touch.
        func walls(of rooms: [RoomShape]) -> Set<UUID> {
            Set(rooms.flatMap { room -> [UUID] in
                let listed = room.wallIDs + (room.holes ?? []).flatMap {
                    RoomRebuilder.wallIDs(along: $0, walls: level.walls)
                }
                return room.wallIDs.isEmpty ? RoomRebuilder.wallIDs(along: room.polygon, walls: level.walls) + listed : listed
            })
        }
        func isInside(_ p: Vec2, _ rooms: [RoomShape]) -> Bool {
            rooms.contains { GeometryOps.polygonContains($0.polygon, p) }
        }
        var ours = walls(of: moving)
        let theirs = walls(of: staying)
        // A partition standing in the middle of the floor bounds nothing but
        // goes with the floor it stands on.
        for wall in level.walls where !ours.contains(wall.id) && !theirs.contains(wall.id) && isInside(wall.midpoint, moving) {
            ours.insert(wall.id)
        }
        let known = Set(level.walls.map(\.id))
        return RoomGroup(
            roomIDs: Set(moving.map(\.id)),
            wallIDs: ours.subtracting(theirs).intersection(known),
            sharedWallIDs: ours.intersection(theirs).intersection(known),
            fixtureIDs: Set(level.fixtures.filter { fixture in
                fixture.roomID.map(roomIDs.contains) ?? isInside(fixture.center, moving)
            }.map(\.id)),
            annotationIDs: Set(level.annotations.filter { note in
                let points = note.kind == .dimension
                    ? [note.pointA, note.pointB].compactMap { $0 }
                    : [note.position]
                guard !points.isEmpty else { return false }
                let middle = points.reduce(Vec2.zero, +) / Double(points.count)
                return isInside(middle, moving) && !isInside(middle, staying)
            }.map(\.id)))
    }

    /// The rooms joined to `roomID` through walls or doorways, itself
    /// included: everything from the same visit, when a visit was placed
    /// clear of the plan.
    static func connectedRooms(to roomID: UUID, in level: LevelGeometry, gap: Double = 0.6) -> Set<UUID> {
        var found: Set<UUID> = [roomID]
        var queue = level.rooms.filter { $0.id == roomID }
        while let room = queue.popLast() {
            for other in level.rooms where !found.contains(other.id) {
                let touches = !Set(room.wallIDs).isDisjoint(with: other.wallIDs)
                    || (room.bounds.expanded(by: gap).intersects(other.bounds) && isNear(room.polygon, other.polygon, gap))
                if touches {
                    found.insert(other.id)
                    queue.append(other)
                }
            }
        }
        return found
    }

    private static func isNear(_ a: [Vec2], _ b: [Vec2], _ gap: Double) -> Bool {
        a.contains { GeometryOps.distanceToPolygonBoundary(b, $0) <= gap || GeometryOps.polygonContains(b, $0) }
            || b.contains { GeometryOps.distanceToPolygonBoundary(a, $0) <= gap || GeometryOps.polygonContains(a, $0) }
    }

    // MARK: Moving

    /// Slides and turns rooms with everything that belongs only to them:
    /// walls and their openings, cores, fixtures, notes, and the scanner's own
    /// record of the faces. Every length and area comes through unchanged.
    static func moveRooms(in level: LevelGeometry, roomIDs: Set<UUID>, by motion: RigidMotion) -> LevelGeometry {
        guard !motion.isIdentity else { return level }
        let group = roomGroup(in: level, roomIDs: roomIDs)
        guard !group.roomIDs.isEmpty else { return level }
        var result = level
        let from = level.rooms.filter { group.roomIDs.contains($0.id) }
        result.scanWarnings = level.scanWarnings?.map { warning in
            guard let location = warning.location,
                  from.contains(where: { GeometryOps.polygonContains($0.polygon, location) }) else { return warning }
            var moved = warning
            moved.location = motion.apply(to: location)
            return moved
        }
        for i in result.rooms.indices where group.roomIDs.contains(result.rooms[i].id) {
            result.rooms[i].polygon = result.rooms[i].polygon.map(motion.apply)
            result.rooms[i].holes = result.rooms[i].holes?.map { $0.map(motion.apply) }
        }
        for i in result.walls.indices where group.wallIDs.contains(result.walls[i].id) {
            result.walls[i].start = motion.apply(to: result.walls[i].start)
            result.walls[i].end = motion.apply(to: result.walls[i].end)
            result.walls[i].scannedFaces = result.walls[i].scannedFaces?.map { $0.moved(motion.apply) }
        }
        for i in result.fixtures.indices where group.fixtureIDs.contains(result.fixtures[i].id) {
            result.fixtures[i].center = motion.apply(to: result.fixtures[i].center)
            result.fixtures[i].rotation += motion.angle
        }
        for i in result.annotations.indices where group.annotationIDs.contains(result.annotations[i].id) {
            result.annotations[i].position = motion.apply(to: result.annotations[i].position)
            result.annotations[i].pointA = result.annotations[i].pointA.map(motion.apply)
            result.annotations[i].pointB = result.annotations[i].pointB.map(motion.apply)
        }
        return result
    }

    // MARK: Snapping

    /// Where the rooms would sit properly against a neighbour near where they
    /// are now: walls parallel, and either sharing one wall or back to back.
    /// Nil when nothing is close enough to be what the owner meant.
    static func snapForRooms(
        in level: LevelGeometry, roomIDs: Set<UUID>, reach: Double = 0.35, maxTurn: Double = GeometryAngle.radians(12)
    ) -> RoomSnap? {
        let group = roomGroup(in: level, roomIDs: roomIDs)
        let movingRooms = level.rooms.filter { group.roomIDs.contains($0.id) }
        let stayingRooms = level.rooms.filter { !group.roomIDs.contains($0.id) }

        struct Edge { var wall: Wall; var room: RoomShape; var a: Vec2; var b: Vec2; var offset: Double }
        func edges(of rooms: [RoomShape]) -> [Edge] {
            rooms.flatMap { room in
                RoomRebuilder.sides(of: room.polygon, walls: level.walls, own: Set(room.wallIDs)).compactMap { side in
                    guard let id = side.wallID, let wall = level.wall(withID: id), side.a.distance(to: side.b) > 0.3 else { return nil }
                    return Edge(wall: wall, room: room, a: side.a, b: side.b, offset: side.offset)
                }
            }
        }
        let ours = edges(of: movingRooms).filter { group.wallIDs.contains($0.wall.id) }
        let theirs = edges(of: stayingRooms).filter { !group.wallIDs.contains($0.wall.id) }

        var best: (cost: Double, snap: RoomSnap, along: Vec2)? = nil
        for m in ours {
            for s in theirs {
                // Two rooms either side of a wall see it running opposite ways.
                let facing = (s.a - s.b).normalized
                let mine = (m.b - m.a).normalized
                let turn = atan2(mine.cross(facing), mine.dot(facing))
                guard abs(turn) <= maxTurn else { continue }
                let square = RigidMotion(rotation: turn, about: m.a.midpoint(m.b))
                let a = square.apply(to: m.a), b = square.apply(to: m.b)
                // Overlap along the wall, or they are only on the same line.
                let from = max(min((a - s.b).dot(facing), (b - s.b).dot(facing)), 0)
                let to = min(max((a - s.b).dot(facing), (b - s.b).dot(facing)), s.a.distance(to: s.b))
                guard to - from > 0.3 else { continue }

                // Face to face distance, away from the staying room.
                let outward = facing.perpendicular
                let gap = (a - s.a).dot(outward)
                let line = { (w: Wall) in w.thicknessSource == nil }
                let single = line(s.wall) || line(m.wall) ? 0 : max(s.wall.thickness, m.wall.thickness)
                let double = (line(s.wall) ? s.wall.thickness / 2 : s.offset + s.wall.thickness / 2)
                    + (line(m.wall) ? m.wall.thickness / 2 : m.offset + m.wall.thickness / 2)
                for (fit, target) in [(RoomSnap.Fit.sharedWall, single), (.backToBack, double)] {
                    let shift = target - gap
                    guard abs(shift) <= reach else { continue }
                    // Two rooms nearly always share the wall between them;
                    // two walls side by side has to be aimed for.
                    let distance = fit == .sharedWall ? abs(shift) : abs(shift) * 2.5
                    let cost = distance + abs(turn) * 1.5 - min(to - from, 3) * 0.02
                    if best == nil || cost < best!.cost {
                        best = (cost, RoomSnap(
                            motion: square.then(RigidMotion(translation: outward * shift)),
                            fit: fit, movingWallID: m.wall.id, stayingWallID: s.wall.id), facing)
                    }
                }
            }
        }
        guard var found = best else { return nil }

        // Then slide along that wall until a cross wall lines up as well, if
        // one nearly does.
        var slide: Double? = nil
        for m in ours {
            for s in theirs where abs((s.b - s.a).normalized.dot(found.along)) < 0.05 {
                let a = found.snap.motion.apply(to: m.a), b = found.snap.motion.apply(to: m.b)
                let mine = (b - a).normalized
                guard abs(mine.dot(found.along)) < 0.05 else { continue }
                // The same side of the building, seen from two rooms in a row:
                // the faces line up. Opposite ways, they are back to back.
                guard mine.dot((s.b - s.a).normalized) > 0 else { continue }
                let shift = (s.a.midpoint(s.b) - a.midpoint(b)).dot(found.along)
                if abs(shift) <= reach * 0.6, abs(shift) < abs(slide ?? .greatestFiniteMagnitude) { slide = shift }
            }
        }
        if let slide {
            found.snap.motion = found.snap.motion.then(RigidMotion(translation: found.along * slide))
        }
        return found.snap
    }

    // MARK: Sharing walls

    /// After rooms were put in place, makes one wall of two that stand in the
    /// same spot — the partition both visits scanned from their own side. The
    /// wall that was already there stays as it is; the other room's doors move
    /// onto it unless it has them already, and wall beyond its ends is kept.
    /// Rooms keep their outlines to the last decimal.
    static func joiningWalls(in level: LevelGeometry, roomIDs: Set<UUID>) -> (level: LevelGeometry, joined: Int) {
        let group = roomGroup(in: level, roomIDs: roomIDs)
        var result = level
        var joined = 0
        for id in level.walls.map(\.id) where group.wallIDs.contains(id) {
            guard let mine = result.wall(withID: id), mine.length > 0.1 else { continue }
            let match = result.walls.filter { other in
                guard !group.wallIDs.contains(other.id), other.changeStatus == mine.changeStatus else { return false }
                let lines = abs(other.direction.cross(mine.direction)) < 0.03
                    && abs((mine.midpoint - other.start).cross(other.direction)) <= max(mine.thickness, other.thickness) / 2 + 0.02
                return lines && overlap(of: mine, with: other) > 0.3
            }.max { overlap(of: mine, with: $0) < overlap(of: mine, with: $1) }
            guard let kept = match, let target = result.walls.firstIndex(where: { $0.id == kept.id }) else { continue }

            // What sticks out past the wall that stays.
            let ends = [kept.start, kept.end].map { ($0 - mine.start).dot(mine.direction) }.sorted()
            let spans = [(0.0, ends[0]), (ends[1], mine.length)].filter { $0.1 - $0.0 > 0.15 }
            let inside = mine.openings.filter { opening in
                !spans.contains { $0.0 <= opening.startOffset + 0.02 && $0.1 >= opening.endOffset - 0.02 }
            }
            // A door half on and half off cannot be split between two walls.
            guard inside.allSatisfy({ $0.startOffset >= ends[0] - 0.02 && $0.endOffset <= ends[1] + 0.02 }) else { continue }

            for opening in inside {
                let center = mine.point(atOffset: opening.centerOffset)
                var carried = opening
                carried.centerOffset = (center - kept.start).dot(kept.direction)
                if kept.direction.dot(mine.direction) < 0, let swing = opening.swing {
                    carried.swing = DoorSwing(hingeAtStart: !swing.hingeAtStart, opensPositiveSide: !swing.opensPositiveSide)
                }
                // The same door, seen from the other side.
                let isKnown = result.walls[target].openings.contains {
                    $0.startOffset < carried.endOffset - 0.05 && $0.endOffset > carried.startOffset + 0.05
                }
                if !isKnown { result.walls[target].openings.append(carried) }
            }
            result.walls[target].openings.sort { $0.centerOffset < $1.centerOffset }
            if let faces = mine.scannedFaces {
                result.walls[target].scannedFaces = (result.walls[target].scannedFaces ?? []) + faces
            }

            var pieces: [Wall] = []
            for (from, to) in spans {
                var piece = mine
                if !pieces.isEmpty { piece.id = UUID() }
                piece.start = mine.point(atOffset: from)
                piece.end = mine.point(atOffset: to)
                piece.scannedFaces = nil
                piece.openings = mine.openings.filter { $0.startOffset >= from - 0.02 && $0.endOffset <= to + 0.02 }.map {
                    var moved = $0
                    moved.centerOffset -= from
                    return moved
                }
                pieces.append(piece)
            }
            guard let index = result.walls.firstIndex(where: { $0.id == id }) else { continue }
            result.walls.replaceSubrange(index...index, with: pieces)
            for r in result.rooms.indices {
                guard let at = result.rooms[r].wallIDs.firstIndex(of: id) else { continue }
                let replacement = ([kept.id] + pieces.map(\.id)).filter { !result.rooms[r].wallIDs.contains($0) || $0 == id }
                result.rooms[r].wallIDs.replaceSubrange(at...at, with: replacement)
            }
            joined += 1
        }
        return (result, joined)
    }

    private static func overlap(of a: Wall, with b: Wall) -> Double {
        let s = (b.start - a.start).dot(a.direction), e = (b.end - a.start).dot(a.direction)
        return min(max(s, e), a.length) - max(min(s, e), 0)
    }
}
