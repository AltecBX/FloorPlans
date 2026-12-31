import Foundation

// MARK: - Rooms that keep up with their walls
//
// A room is the floor between wall faces, but it is stored as its own outline,
// so every wall edit has to bring the outline along. That used to be done by
// chaining a room's walls end to end into a loop — which only works when every
// wall stops exactly at the room's corner. A scan hands back whole walls with
// the partitions ending against the middle of them, so on a real job the chain
// never closed and the areas quietly stayed what they were before the edit.
//
// Two ideas replace it:
//
//  * **Following.** Each side of a room knows the wall behind it and how far
//    in front of that wall's centerline it stands. When the wall moves, the
//    side moves with it and the corners are rebuilt where the sides meet. A
//    side whose wall did not move keeps its measured position to the last
//    decimal, so editing one wall never re-derives the rest of the room.
//  * **Faces.** Where a wall is drawn across a room, the walls are cut at every
//    junction into a flat map and the enclosed spaces are read off it.

public enum RoomRebuilder {

    // MARK: Public

    /// Gives every room the outline its walls enclose now — for a plan whose
    /// rooms went stale in an older build, or whose walls were corrected one by
    /// one. Each room keeps its name, type and ceiling by largest overlap.
    /// Rooms the walls do not close around, and open-plan areas that share one
    /// enclosure, are left as they are — and so is any room that already has a
    /// wall behind every side: its outline is what was measured, and a fresh
    /// one would be worked out from wall thickness instead.
    public static func roomsFromWalls(in level: LevelGeometry) -> LevelGeometry {
        roomsFromWalls(in: level, keepingRoomsInStep: true)
    }

    static func roomsFromWalls(in level: LevelGeometry, keepingRoomsInStep: Bool) -> LevelGeometry {
        let faces = enclosures(of: level.walls)
        guard !faces.isEmpty, !level.rooms.isEmpty else { return level }

        // Which room each enclosure belongs to, and how many rooms claim it.
        var owned: [Int: [Int]] = [:]           // room → faces
        var claims = Array(repeating: 0, count: faces.count)
        for (f, face) in faces.enumerated() {
            let overlaps = level.rooms.map { overlapArea($0.polygon, face.interior) }
            let faceArea = GeometryOps.area(face.interior)
            claims[f] = level.rooms.indices.filter { overlaps[$0] > level.rooms[$0].floorArea * 0.5 }.count
            guard let best = overlaps.indices.max(by: { overlaps[$0] < overlaps[$1] }) else { continue }
            let share = max(overlaps[best] / max(faceArea, 1e-9),
                            overlaps[best] / max(level.rooms[best].floorArea, 1e-9))
            if share >= 0.5 { owned[best, default: []].append(f) }
        }

        var result = level
        for (r, list) in owned {
            guard list.allSatisfy({ claims[$0] <= 1 }) else { continue }
            if keepingRoomsInStep, isInStep(level.rooms[r], walls: level.walls) { continue }
            var outline: [Vec2]? = faces[list[0]].interior
            for f in list.dropFirst() {
                outline = outline.flatMap { mergedOutline($0, faces[f].interior) }
            }
            guard let outline else { continue }
            result.rooms[r].polygon = outline
            result.rooms[r].wallIDs = wallIDs(along: outline, walls: level.walls)
        }
        return reassigningFixtures(in: result, rooms: Set(owned.keys.map { level.rooms[$0].id }))
    }

    /// Whether a wall stands behind every side of the room worth the name.
    static func isInStep(_ room: RoomShape, walls: [Wall]) -> Bool {
        isSound(GeometryOps.counterClockwise(room.polygon))
            && sides(of: room.polygon, walls: walls, own: []).allSatisfy {
                $0.wallID != nil || $0.a.distance(to: $0.b) < 0.30
            }
    }

    /// Walls standing behind the sides of an outline, in order around it.
    public static func wallIDs(along polygon: [Vec2], walls: [Wall]) -> [UUID] {
        var seen: Set<UUID> = []
        return sides(of: polygon, walls: walls, own: []).compactMap(\.wallID).filter { seen.insert($0).inserted }
    }

    // MARK: - Following moved walls

    /// One straight piece of a room's outline and the wall behind it.
    struct Side {
        var a: Vec2
        var b: Vec2
        var wallID: UUID?
        /// Distance from the wall's centerline to this face, into the room.
        var offset: Double
    }

    /// How far a wall's centerline may be from the room's side, past half its
    /// own thickness — the same reach the quantities use (`RoomFaces`).
    static let reach = 0.15
    static let ownReach = 0.40

    /// The sides of an outline, floor on their left. For a `hole` — a core
    /// standing in the middle of a room — the floor is outside the outline.
    static func sides(of polygon: [Vec2], walls: [Wall], own: Set<UUID>, hole: Bool = false) -> [Side] {
        let ccw = GeometryOps.counterClockwise(polygon)
        let outline = hole ? Array(ccw.reversed()) : ccw
        guard outline.count >= 3 else { return [] }
        var result: [Side] = []
        for i in outline.indices {
            let a = outline[i], b = outline[(i + 1) % outline.count]
            let length = a.distance(to: b)
            guard length > 1e-6 else { continue }
            let along = (b - a) / length
            let inward = along.perpendicular

            struct Backing { var id: UUID; var from: Double; var to: Double; var offset: Double }
            let behind = walls.compactMap { wall -> Backing? in
                guard wall.length > 1e-6, abs(wall.direction.cross(along)) < 0.174 else { return nil }
                let s = (wall.start - a).dot(along), e = (wall.end - a).dot(along)
                let from = max(0, min(s, e)), to = min(length, max(s, e))
                guard to - from > 1e-6 else { return nil }
                let middle = a + along * ((from + to) / 2)
                let offset = (middle - GeometryOps.closestPointOnSegment(middle, wall.start, wall.end)).dot(inward)
                let limit = own.contains(wall.id) ? max(ownReach, wall.thickness / 2 + reach) : wall.thickness / 2 + reach
                // The wall is behind the side; a little in front is scan noise.
                guard offset <= limit, offset >= -0.10 else { return nil }
                return Backing(id: wall.id, from: from, to: to, offset: offset)
            }
            let cuts = ([0, length] + behind.flatMap { [$0.from, $0.to] }).sorted()
            var pieces: [(from: Double, to: Double, backing: Backing?)] = []
            for (from, to) in zip(cuts, cuts.dropFirst()) where to - from > 1e-6 {
                let mid = (from + to) / 2
                let nearest = behind.filter { $0.from <= mid && $0.to >= mid }.min { abs($0.offset) < abs($1.offset) }
                pieces.append((from, to, nearest))
            }
            // A gap this short is a corner, not an open side.
            for p in pieces.indices where pieces[p].backing == nil && pieces[p].to - pieces[p].from < 0.30 {
                pieces[p].backing = (p > 0 ? pieces[p - 1].backing : nil)
                    ?? (p + 1 < pieces.count ? pieces[p + 1].backing : nil)
            }
            var joined: [(from: Double, to: Double, backing: Backing?)] = []
            for piece in pieces {
                if let last = joined.last, last.backing?.id == piece.backing?.id {
                    joined[joined.count - 1].to = piece.to
                } else {
                    joined.append(piece)
                }
            }
            for piece in joined {
                result.append(Side(a: a + along * piece.from, b: a + along * piece.to,
                                   wallID: piece.backing?.id, offset: piece.backing?.offset ?? 0))
            }
        }
        return result
    }

    /// The rooms after their walls went from `before` to `after` (matched by
    /// id). Nil when a room would be squeezed to nothing or turned inside out:
    /// the edit that asks for that is refused rather than half applied.
    static func following(_ rooms: [RoomShape], before: [Wall], after: [Wall]) -> [RoomShape]? {
        let old = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let new = Dictionary(after.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var result = rooms
        for r in rooms.indices {
            let room = rooms[r]
            guard room.polygon.count >= 3 else { continue }
            let own = Set(room.wallIDs)
            guard let outline = follow(room.polygon, of: room, own: own, hole: false) else { return nil }
            result[r].polygon = outline
            if let holes = room.holes {
                var moved: [[Vec2]] = []
                for hole in holes {
                    guard let outline = follow(hole, of: room, own: own, hole: true) else { return nil }
                    moved.append(outline)
                }
                result[r].holes = moved
            }
            result[r].wallIDs = room.wallIDs.filter { new[$0] != nil }
        }
        return result

        /// One outline of a room after the walls behind it moved, or nil when
        /// it no longer encloses anything.
        func follow(_ polygon: [Vec2], of room: RoomShape, own: Set<UUID>, hole: Bool) -> [Vec2]? {
            let pieces = sides(of: polygon, walls: before, own: own, hole: hole)
            var lines: [Line] = []
            var changed = false

            /// How far the junction at the far end of a side travelled.
            func junctionShift(after index: Int) -> Vec2? {
                let piece = pieces[index]
                guard let id = piece.wallID, let was = old[id], let now = new[id] else { return nil }
                let forward = was.direction.dot((piece.b - piece.a).normalized) >= 0
                let from = forward ? was.end : was.start, to = forward ? now.end : now.start
                // Only a junction that is at this corner of the room.
                guard from.distance(to: piece.b) < was.thickness / 2 + reach else { return nil }
                return to - from
            }

            for (index, piece) in pieces.enumerated() {
                let along = (piece.b - piece.a).normalized
                var line = Line(point: piece.a, direction: along, joint: piece.b)
                if let id = piece.wallID, let was = old[id] {
                    if let now = new[id] {
                        let forward = was.direction.dot(along) >= 0
                        let moved = !onLine(now.start, was) || !onLine(now.end, was)
                        // A wall whose line is its captured face keeps that face
                        // when only its drawn thickness changes.
                        let grown = now.thicknessSource == nil ? 0 : (now.thickness - was.thickness) / 2
                        if moved || abs(grown) > 1e-12 {
                            changed = true
                            // The face keeps its measured distance and angle to
                            // the wall: it is carried, not worked out again.
                            let middle = piece.a.midpoint(piece.b)
                            let foot = was.start + was.direction * (middle - was.start).dot(was.direction)
                            let landed = now.start + now.direction * (foot - now.start).dot(now.direction)
                            let turn = atan2(was.direction.cross(now.direction), was.direction.dot(now.direction))
                            let direction = turn == 0 ? along : along.rotated(by: turn)
                            let arm = turn == 0 ? piece.a - foot : (piece.a - foot).rotated(by: turn)
                            line = Line(point: landed + arm + direction.perpendicular * grown, direction: direction,
                                        joint: forward ? now.end : now.start)
                        }
                    } else if let middle = openDivision(room: room, piece: piece, wall: was, rooms: rooms, walls: after) {
                        // The wall is gone and another room is across it: the
                        // two now meet in the open, on the old centerline.
                        changed = true
                        line = Line(point: middle, direction: along, joint: piece.b)
                    }
                } else if piece.wallID == nil, piece.a.distance(to: piece.b) < 0.30,
                          let shift = junctionShift(after: (index + pieces.count - 1) % pieces.count),
                          abs(shift.cross(along)) > 1e-12 {
                    // The little return where a thick wall carries on as a
                    // thinner one: it is where the two meet, and goes with it.
                    changed = true
                    line.point = piece.a + shift
                    line.joint = piece.b + shift
                }
                lines.append(line)
            }
            guard changed else { return polygon }
            let wasSound = isSound(GeometryOps.counterClockwise(polygon))
            if var outline = outline(from: lines) {
                if hole { outline.reverse() }
                if isSound(outline) { return outline }
            }
            return wasSound ? nil : polygon
        }
    }

    /// Where a side goes when its wall is deleted: the old centerline when
    /// another room is across it, nowhere (nil) when the wall faced outside or
    /// a second wall record still stands there.
    private static func openDivision(
        room: RoomShape, piece: Side, wall: Wall, rooms: [RoomShape], walls: [Wall]
    ) -> Vec2? {
        let middle = piece.a.midpoint(piece.b)
        let along = (piece.b - piece.a).normalized
        let probe = middle - along.perpendicular * (piece.offset + wall.thickness / 2 + 0.10)
        guard rooms.contains(where: { $0.id != room.id && GeometryOps.polygonContains($0.polygon, probe) }) else { return nil }
        let still = walls.contains {
            abs($0.direction.cross(along)) < 0.174
                && GeometryOps.distanceToSegment(middle, $0.start, $0.end) <= $0.thickness / 2 + reach
        }
        return still ? nil : middle - along.perpendicular * piece.offset
    }

    private static func onLine(_ p: Vec2, _ wall: Wall) -> Bool {
        abs((p - wall.start).cross(wall.direction)) < 1e-9
    }

    static func isSound(_ polygon: [Vec2]) -> Bool {
        polygon.count >= 3 && GeometryOps.signedArea(polygon) > 0.02 && !GeometryOps.polygonSelfIntersects(polygon)
    }

    // MARK: Corners from lines

    /// One side of an outline as a line, with the place it hands over to the
    /// next side when the two are parallel and never cross.
    struct Line {
        var point: Vec2
        var direction: Vec2
        var joint: Vec2

        func projected(_ p: Vec2) -> Vec2 { point + direction * (p - point).dot(direction) }
    }

    /// Corners where consecutive sides meet, counter-clockwise like the input.
    static func outline(from lines: [Line]) -> [Vec2]? {
        guard lines.count >= 3 else { return nil }
        var points: [Vec2] = []
        for i in lines.indices {
            let here = lines[i], next = lines[(i + 1) % lines.count]
            let cross = here.direction.cross(next.direction)
            var meeting: Vec2? = nil
            if abs(cross) > 1e-9 {
                let t = (next.point - here.point).cross(next.direction) / cross
                let p = here.point + here.direction * t
                // Two sides a degree apart can cross a mile away; there the
                // walls meet end to end and the joint is the real corner.
                if abs(cross) > 0.05 || p.distance(to: here.joint) < 0.3 { meeting = p }
            }
            if let meeting {
                points.append(meeting)
            } else {
                points.append(here.projected(here.joint))
                points.append(next.projected(here.joint))
            }
        }
        let clean = GeometryOps.simplified(points, tolerance: 1e-7)
        return clean.count >= 3 ? clean : nil
    }

    // MARK: - Dividing a room with a wall

    /// Rooms after `wallID` was added: a room it closes off becomes two, and a
    /// loop it completes where there was no room becomes one.
    static func dividing(_ level: LevelGeometry, byAdding wallID: UUID) -> LevelGeometry {
        guard let wall = level.wall(withID: wallID) else { return level }
        var result = level
        var names = Set(level.rooms.map(\.name))
        var touched: Set<UUID> = []

        for room in level.rooms where room.polygon.count >= 3 {
            guard let pieces = divided(room.polygon, by: wall, among: level.walls), pieces.count >= 2,
                  let index = result.rooms.firstIndex(where: { $0.id == room.id }) else { continue }
            // The larger part stays the room it was: its notes, photos and
            // prices all hang off its identity.
            let ordered = pieces.sorted { GeometryOps.area($0) > GeometryOps.area($1) }
            result.rooms[index].polygon = ordered[0]
            result.rooms[index].holes = holes(of: room, within: ordered[0])
            result.rooms[index].wallIDs = wallIDs(along: ordered[0], walls: level.walls)
            touched.insert(room.id)
            for (k, polygon) in ordered.dropFirst().enumerated() {
                var part = room
                part.id = UUID()
                part.name = unusedName(room.name, among: names)
                names.insert(part.name)
                part.polygon = polygon
                part.holes = holes(of: room, within: polygon)
                part.wallIDs = wallIDs(along: polygon, walls: level.walls)
                result.rooms.insert(part, at: index + 1 + k)
                touched.insert(part.id)
            }
        }

        for face in enclosures(of: level.walls) where face.wallIDs.contains(wallID) {
            let inside = GeometryOps.interiorLabelPoint(face.interior)
            guard GeometryOps.area(face.interior) > 0.3,
                  !result.rooms.contains(where: {
                      GeometryOps.polygonContains($0.polygon, inside)
                          || GeometryOps.polygonContains(face.interior, $0.labelPoint)
                  }) else { continue }
            let name = unusedName("Room", among: names)
            names.insert(name)
            let room = RoomShape(
                name: name, polygon: face.interior, ceilingHeight: wall.height,
                ceilingHeightSource: .calculated, wallIDs: wallIDs(along: face.interior, walls: level.walls))
            result.rooms.append(room)
            touched.insert(room.id)
        }
        return touched.isEmpty ? result : reassigningFixtures(in: result, rooms: touched)
    }

    /// The parts `wall` cuts an outline into, or nil when it cuts nothing off.
    private static func divided(_ polygon: [Vec2], by wall: Wall, among walls: [Wall]) -> [[Vec2]]? {
        let outline = GeometryOps.counterClockwise(polygon)
        guard standsInside(wall, outline) else { return nil }
        let others = walls.filter { $0.id != wall.id && standsInside($0, outline) }

        // The room's own sides count as walls of no thickness: they are
        // already finished faces and must come through unchanged.
        let edges = outline.indices.map { i in
            Wall(start: outline[i], end: outline[(i + 1) % outline.count], thickness: 0, thicknessSource: .measured)
        }
        func spaces(_ standing: [Wall]) -> [Enclosure] {
            enclosures(of: edges + standing, minArea: 0.10).filter {
                GeometryOps.polygonContains(outline, GeometryOps.interiorLabelPoint($0.interior))
            }
        }
        // Partitions the owner already merged across stay merged: a wall that
        // separated two spaces of this one room before does not divide it now.
        let already = spaces(others)
        let bridged = Set(others.map(\.id).filter { id in
            already.filter { $0.wallIDs.contains(id) }.count >= 2
        })
        let parts = spaces(others.filter { !bridged.contains($0.id) } + [wall])
        guard parts.filter({ $0.wallIDs.contains(wall.id) }).count >= 2 else { return nil }
        return parts.map(\.interior)
    }

    /// Whether some of the wall stands on the room's floor, not on its edge.
    private static func standsInside(_ wall: Wall, _ outline: [Vec2]) -> Bool {
        guard wall.length > 0.1 else { return false }
        return (1..<20).contains { step in
            let p = wall.start.lerp(to: wall.end, t: Double(step) / 20)
            return GeometryOps.polygonContains(outline, p) && GeometryOps.distanceToPolygonBoundary(outline, p) > 0.10
        }
    }

    /// The cores of a room that stand in one part of it.
    static func holes(of room: RoomShape, within part: [Vec2]) -> [[Vec2]]? {
        let inside = (room.holes ?? []).filter { GeometryOps.polygonContains(part, GeometryOps.centroid($0)) }
        return inside.isEmpty ? nil : inside
    }

    static func unusedName(_ base: String, among names: Set<String>) -> String {
        if !names.contains(base) { return base }
        var n = 2
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// Points fixtures at the room they now stand in, for the rooms listed.
    static func reassigningFixtures(in level: LevelGeometry, rooms: Set<UUID>) -> LevelGeometry {
        var result = level
        for i in result.fixtures.indices {
            let fixture = result.fixtures[i]
            guard let id = fixture.roomID, rooms.contains(id) else { continue }
            if let home = result.rooms.first(where: { GeometryOps.polygonContains($0.polygon, fixture.center) }) {
                result.fixtures[i].roomID = home.id
            }
        }
        return result
    }

    // MARK: - Joining two rooms

    /// The outline of two rooms joined across the wall (or open line) between
    /// them, along the finished faces and including the floor the wall stood
    /// on. Nil when the rooms are not side by side.
    static func mergedOutline(_ first: [Vec2], _ second: [Vec2], maxGap: Double = 0.5) -> [Vec2]? {
        let a = GeometryOps.counterClockwise(first), b = GeometryOps.counterClockwise(second)
        guard a.count >= 3, b.count >= 3 else { return nil }

        // Stretches where a side of one room faces a side of the other,
        // placed by distance around the first room.
        struct Shared { var from: Double; var to: Double; var bFrom: (Int, Vec2); var bTo: (Int, Vec2) }
        var shared: [Shared] = []
        var travelled = 0.0
        for i in a.indices {
            let p = a[i], q = a[(i + 1) % a.count]
            let length = p.distance(to: q)
            guard length > 1e-9 else { continue }
            let along = (q - p) / length
            let outward = along.perpendicular * -1
            for j in b.indices {
                let r = b[j], s = b[(j + 1) % b.count]
                guard r.distance(to: s) > 1e-9, (s - r).normalized.dot(along) < -0.985 else { continue }
                let gap = (r.midpoint(s) - p).dot(outward)
                guard gap > -0.05, gap <= maxGap else { continue }
                let from = max(0, (s - p).dot(along)), to = min(length, (r - p).dot(along))
                guard to - from > 0.10 else { continue }
                let across = outward * gap
                shared.append(Shared(from: travelled + from, to: travelled + to,
                                     bFrom: (j, p + along * from + across), bTo: (j, p + along * to + across)))
            }
            travelled += length
        }
        guard !shared.isEmpty else { return nil }
        shared.sort { $0.from < $1.from }

        // A room that wraps a corner of the other shares two sides in a row;
        // those are one run. Take the longest run.
        var runs: [[Shared]] = []
        for stretch in shared {
            if let last = runs.last?.last, stretch.from - last.to < maxGap * 1.5 {
                runs[runs.count - 1].append(stretch)
            } else {
                runs.append([stretch])
            }
        }
        if runs.count > 1, let tail = runs.last?.last, let head = runs.first?.first,
           head.from + travelled - tail.to < maxGap * 1.5 {
            let last = runs.removeLast()
            runs[0] = last + runs[0]
        }
        guard let run = runs.max(by: { total($0.map { $0.to - $0.from }) < total($1.map { $0.to - $0.from }) }),
              let start = run.first, let end = run.last else { return nil }

        func walk(_ polygon: [Vec2], from position: Double, to target: Double) -> [Vec2] {
            // Corners strictly between two distances around the outline.
            var out: [(Double, Vec2)] = []
            var at = 0.0
            let round = GeometryOps.perimeter(polygon)
            var goal = target
            while goal <= position + 1e-9 { goal += round }
            for lap in 0..<2 {
                at = Double(lap) * round
                for i in polygon.indices {
                    if at > position + 1e-9, at < goal - 1e-9 { out.append((at, polygon[i])) }
                    at += polygon[i].distance(to: polygon[(i + 1) % polygon.count])
                }
            }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
        func point(_ polygon: [Vec2], at position: Double) -> Vec2 {
            var left = position
            for i in polygon.indices {
                let next = polygon[(i + 1) % polygon.count]
                let length = polygon[i].distance(to: next)
                if left <= length + 1e-9 { return polygon[i].lerp(to: next, t: length > 0 ? min(1, left / length) : 0) }
                left -= length
            }
            return polygon[0]
        }
        func distance(_ polygon: [Vec2], edge: Int, _ p: Vec2) -> Double {
            (0..<edge).reduce(0.0) { $0 + polygon[$1].distance(to: polygon[($1 + 1) % polygon.count]) }
                + polygon[edge].distance(to: p)
        }

        var outline = [point(a, at: end.to)]
        outline += walk(a, from: end.to, to: start.from)
        outline.append(point(a, at: start.from))
        outline.append(start.bFrom.1)
        outline += walk(b, from: distance(b, edge: start.bFrom.0, start.bFrom.1),
                        to: distance(b, edge: end.bTo.0, end.bTo.1))
        outline.append(end.bTo.1)
        let clean = GeometryOps.simplified(outline, tolerance: 1e-6)
        return isSound(clean) ? clean : nil
    }

    private static func total(_ values: [Double]) -> Double { values.reduce(0, +) }

    // MARK: - Enclosed spaces

    /// A space the walls close around.
    struct Enclosure {
        /// Inside the finished faces.
        var interior: [Vec2]
        /// Walls around it, in order.
        var wallIDs: [UUID]
    }

    /// Cuts the walls at every junction and crossing and returns each space
    /// they enclose. Walls that stop short of a face by up to `reach` count as
    /// touching it, the way they are drawn.
    static func enclosures(of walls: [Wall], minArea: Double = 0.3) -> [Enclosure] {
        let standing = walls.filter { $0.length > 0.02 }
        guard standing.count >= 3 else { return [] }

        // Reach out to the wall each loose end is drawn against.
        var ends = standing.map { ($0.start, $0.end) }
        for i in standing.indices {
            for atStart in [true, false] {
                let tip = atStart ? standing[i].start : standing[i].end
                let outward = standing[i].direction * (atStart ? -1 : 1)
                var best: (gap: Double, point: Vec2)? = nil
                for j in standing.indices where j != i {
                    let other = standing[j]
                    guard abs(other.direction.cross(outward)) > 0.17,
                          let hit = GeometryOps.lineIntersection(tip, tip + outward, other.start, other.end) else { continue }
                    let gap = (hit - tip).dot(outward)
                    guard gap > 1e-9, gap <= other.thickness / 2 + reach else { continue }
                    let on = (hit - other.start).dot(other.direction)
                    guard on >= -reach, on <= other.length + reach else { continue }
                    if best == nil || gap < best!.gap { best = (gap, hit) }
                }
                if let best {
                    if atStart { ends[i].0 = best.point } else { ends[i].1 = best.point }
                }
            }
        }

        // Cut every wall where another touches or crosses it.
        let tolerance = 0.03
        struct Piece { var from: Int; var to: Int; var wall: Int }
        var nodes: [Vec2] = []
        func node(_ p: Vec2) -> Int {
            if let found = nodes.firstIndex(where: { $0.distance(to: p) <= tolerance }) { return found }
            nodes.append(p)
            return nodes.count - 1
        }
        var pieces: [Piece] = []
        for i in standing.indices {
            let (p, q) = ends[i]
            let length = p.distance(to: q)
            guard length > 1e-9 else { continue }
            let along = (q - p) / length
            var cuts: [Double] = [0, length]
            for j in standing.indices where j != i {
                let (r, s) = ends[j]
                for tip in [r, s] {
                    let at = (tip - p).dot(along)
                    if at > 0, at < length, abs((tip - p).cross(along)) <= tolerance { cuts.append(at) }
                }
                if let hit = GeometryOps.segmentIntersection(p, q, r, s) { cuts.append((hit.point - p).dot(along)) }
            }
            cuts.sort()
            var last = node(p)
            for cut in cuts.dropFirst() {
                let next = node(p + along * min(cut, length))
                guard next != last else { continue }
                let duplicate = pieces.contains { ($0.from == last && $0.to == next) || ($0.from == next && $0.to == last) }
                if !duplicate { pieces.append(Piece(from: last, to: next, wall: i)) }
                last = next
            }
        }

        // Drop dead ends, then walk round each space with the wall on the right.
        var pruned = true
        while pruned {
            var degree: [Int: Int] = [:]
            for piece in pieces { degree[piece.from, default: 0] += 1; degree[piece.to, default: 0] += 1 }
            let kept = pieces.filter { degree[$0.from]! > 1 && degree[$0.to]! > 1 }
            pruned = kept.count < pieces.count
            pieces = kept
        }
        guard pieces.count >= 3 else { return [] }

        // Half-edges: 2k runs along the piece, 2k + 1 runs back.
        func origin(_ e: Int) -> Int { e % 2 == 0 ? pieces[e / 2].from : pieces[e / 2].to }
        func target(_ e: Int) -> Int { origin(e ^ 1) }
        var leaving: [Int: [Int]] = [:]
        for e in 0..<(pieces.count * 2) { leaving[origin(e), default: []].append(e) }
        for key in leaving.keys {
            leaving[key]!.sort {
                (nodes[target($0)] - nodes[key]).angle < (nodes[target($1)] - nodes[key]).angle
            }
        }
        func next(_ e: Int) -> Int {
            let around = leaving[target(e)]!
            let back = around.firstIndex(of: e ^ 1)!
            return around[(back + around.count - 1) % around.count]
        }

        var visited = Set<Int>()
        var result: [Enclosure] = []
        for first in 0..<(pieces.count * 2) where !visited.contains(first) {
            var loop: [Int] = []
            var e = first
            while visited.insert(e).inserted {
                loop.append(e)
                e = next(e)
            }
            let corners = loop.map { nodes[origin($0)] }
            guard loop.count >= 3, GeometryOps.signedArea(corners) > minArea else { continue }

            // One line per wall side, standing on the wall's face.
            var lines: [Line] = []
            var owners: [(Int, Bool)] = []
            for e in loop {
                let k = pieces[e / 2].wall
                let wall = standing[k]
                let forward = (nodes[target(e)] - nodes[origin(e)]).dot(wall.direction) >= 0
                if let last = owners.last, last.0 == k, last.1 == forward {
                    lines[lines.count - 1].joint = nodes[target(e)]
                    continue
                }
                let direction = wall.direction * (forward ? 1 : -1)
                let inset = wall.thicknessSource == nil ? 0 : wall.thickness / 2
                lines.append(Line(point: wall.start + direction.perpendicular * inset,
                                  direction: direction, joint: nodes[target(e)]))
                owners.append((k, forward))
            }
            if owners.count > 1, owners.first!.0 == owners.last!.0, owners.first!.1 == owners.last!.1 {
                lines.removeLast()
                owners.removeLast()
            }
            guard let interior = outline(from: lines), isSound(interior) else { continue }
            var seen: Set<Int> = []
            result.append(Enclosure(
                interior: interior,
                wallIDs: owners.map(\.0).filter { seen.insert($0).inserted }.map { standing[$0].id }))
        }
        return result
    }

    // MARK: - Overlap

    /// Area two outlines have in common.
    static func overlapArea(_ a: [Vec2], _ b: [Vec2]) -> Double {
        guard a.count >= 3, b.count >= 3, Rect2(containing: a).intersects(Rect2(containing: b)) else { return 0 }
        let first = GeometryOps.counterClockwise(a), second = GeometryOps.counterClockwise(b)
        var area = 0.0
        for t in GeometryOps.triangulate(first) {
            let clip = GeometryOps.counterClockwise([first[t.0], first[t.1], first[t.2]])
            for u in GeometryOps.triangulate(second) {
                var subject = GeometryOps.counterClockwise([second[u.0], second[u.1], second[u.2]])
                for i in 0..<3 where !subject.isEmpty {
                    let p = clip[i], direction = clip[(i + 1) % 3] - clip[i]
                    var kept: [Vec2] = []
                    for j in subject.indices {
                        let from = subject[j], to = subject[(j + 1) % subject.count]
                        let f = direction.cross(from - p), g = direction.cross(to - p)
                        if f >= 0 { kept.append(from) }
                        if (f > 0 && g < 0) || (f < 0 && g > 0) { kept.append(from.lerp(to: to, t: f / (f - g))) }
                    }
                    subject = kept
                }
                if subject.count >= 3 { area += abs(GeometryOps.signedArea(subject)) }
            }
        }
        return area
    }
}
