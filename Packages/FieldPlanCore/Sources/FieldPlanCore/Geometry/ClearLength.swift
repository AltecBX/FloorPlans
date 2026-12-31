import Foundation

// MARK: - Clear lengths
//
// A wall is stored by its centerline, which nobody can put a tape on. What
// gets measured — and typed back in — is the clear length: from finished face
// to finished face, standing in a room. One wall has a different clear length
// in each room it passes, so the question is always "this wall, seen from
// where?".

/// One side of a wall as a room sees it.
public struct WallClearSide: Hashable, Sendable {
    /// Nil when no room is on record beside the wall.
    public var roomID: UUID?
    public var roomName: String
    /// Face to face along the wall (m).
    public var length: Double
    /// Where the clear run starts and ends, on the room's side of the wall.
    public var start: Vec2
    public var end: Vec2
    /// True when the run spans this wall end to end, so changing one changes
    /// the other by the same amount. False when the wall carries on past the
    /// room, or the room's side carries on past the wall.
    public var matchesWallEnds: Bool
    /// The walls that close the run, at the wall's own start and end.
    public var closingWallAtStart: UUID?
    public var closingWallAtEnd: UUID?
}

public enum ClearLength {

    /// Every room's view of the wall. The one that best matches the wall's own
    /// run comes first — that is the length to show when nobody has said which
    /// side they are standing on.
    public static func sides(of wallID: UUID, in level: LevelGeometry) -> [WallClearSide] {
        guard let wall = level.wall(withID: wallID), wall.length > 1e-6 else { return [] }
        var result: [WallClearSide] = []
        for room in level.rooms where room.polygon.count >= 3 {
            let pieces = RoomRebuilder.sides(of: room.polygon, walls: level.walls, own: Set(room.wallIDs))
            guard let hit = pieces.indices.filter({ pieces[$0].wallID == wallID })
                .max(by: { pieces[$0].a.distance(to: pieces[$0].b) < pieces[$1].a.distance(to: pieces[$1].b) })
            else { continue }

            // The whole straight side of the room, across any wall records it
            // is made of: a tape does not stop where one record ends.
            let along = (pieces[hit].b - pieces[hit].a).normalized
            func straight(_ i: Int) -> Bool {
                let next = (pieces[i].b - pieces[i].a).normalized
                return along.dot(next) > 0 && abs(along.cross(next)) < 1e-6
            }
            let n = pieces.count
            var first = hit, last = hit
            while (first + n - 1) % n != hit, straight((first + n - 1) % n) { first = (first + n - 1) % n }
            while (last + 1) % n != hit, straight((last + 1) % n) { last = (last + 1) % n }

            let forward = along.dot(wall.direction) >= 0
            let before = pieces[(first + n - 1) % n].wallID, after = pieces[(last + 1) % n].wallID
            let from = forward ? pieces[first].a : pieces[last].b
            let to = forward ? pieces[last].b : pieces[first].a
            func atEnd(_ p: Vec2, _ tip: Vec2, _ closing: UUID?) -> Bool {
                let half = closing.flatMap { level.wall(withID: $0) }?.thickness ?? 0.2
                return abs((p - tip).dot(wall.direction)) <= half / 2 + 0.05
            }
            let atStart = forward ? before : after, atFinish = forward ? after : before
            result.append(WallClearSide(
                roomID: room.id, roomName: room.name, length: from.distance(to: to), start: from, end: to,
                matchesWallEnds: atEnd(from, wall.start, atStart) && atEnd(to, wall.end, atFinish),
                closingWallAtStart: atStart, closingWallAtEnd: atFinish))
        }
        if result.isEmpty { return [withoutRoom(wall, in: level)] }
        return result.sorted {
            if $0.matchesWallEnds != $1.matchesWallEnds { return $0.matchesWallEnds }
            let a = abs($0.length - wall.length), b = abs($1.length - wall.length)
            return abs(a - b) > 1e-6 ? a < b : $0.roomName < $1.roomName
        }
    }

    /// The wall as `roomID` sees it, or the best-matching side when nil.
    public static func side(of wallID: UUID, facing roomID: UUID?, in level: LevelGeometry) -> WallClearSide? {
        let all = sides(of: wallID, in: level)
        guard let roomID else { return all.first }
        return all.first { $0.roomID == roomID }
    }

    /// Clear length of a wall: inside face to inside face, as the room sees it.
    public static func clearLength(of wallID: UUID, in level: LevelGeometry, facing roomID: UUID? = nil) -> Double? {
        side(of: wallID, facing: roomID, in: level)?.length
    }

    /// With no room on record, the wall less half of whatever it runs into.
    private static func withoutRoom(_ wall: Wall, in level: LevelGeometry) -> WallClearSide {
        func closing(_ tip: Vec2) -> (UUID, Double)? {
            level.walls
                .filter { other in
                    other.id != wall.id && abs(other.direction.cross(wall.direction)) > 0.7
                        && GeometryOps.distanceToSegment(tip, other.start, other.end) <= 0.08
                }
                .map { ($0.id, $0.thicknessSource == nil ? 0 : $0.thickness / 2) }
                .max { $0.1 < $1.1 }
        }
        let a = closing(wall.start), b = closing(wall.end)
        let start = wall.start + wall.direction * (a?.1 ?? 0)
        let end = wall.end - wall.direction * (b?.1 ?? 0)
        return WallClearSide(
            roomID: nil, roomName: "", length: max(0, (end - start).dot(wall.direction)), start: start, end: end,
            matchesWallEnds: true, closingWallAtStart: a?.0, closingWallAtEnd: b?.0)
    }
}
