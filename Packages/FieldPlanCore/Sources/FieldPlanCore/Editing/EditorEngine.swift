import Foundation

// MARK: - Plan editing engine (spec §16, §17)
//
// Pure functions over LevelGeometry. The SwiftUI editor calls these and keeps
// its own undo stack of LevelGeometry snapshots; nothing here mutates in
// place or performs I/O, which keeps every edit unit-testable.

/// How an exact length edit is applied to a wall.
public enum LengthEditStrategy: String, Codable, CaseIterable, Sendable {
    /// Move the END point along the wall axis; walls connected at that corner
    /// stretch to follow (right angles of perpendicular neighbors are kept).
    case moveEnd
    /// Move the START point along the wall axis; connected walls follow.
    case moveStart
    /// Grow/shrink symmetrically about the wall midpoint; both corners'
    /// neighbors follow.
    case symmetric
    /// Rigidly translate everything connected beyond the END point (pushes
    /// the adjacent room/walls without distorting them). Falls back to
    /// `.moveEnd` when the far side loops back to the start (closed room).
    case pushBeyondEnd

    public var displayName: String {
        switch self {
        case .moveEnd: return "Move End Point"
        case .moveStart: return "Move Start Point"
        case .symmetric: return "Adjust Both Ends"
        case .pushBeyondEnd: return "Push Connected Walls"
        }
    }
}

public enum EditorEngine {

    // MARK: - Vertex + wall movement

    /// Free-form vertex drag: every wall endpoint within `tolerance` of
    /// `from` moves to `to`; neighbors stretch/slant to stay attached.
    /// Used for direct corner dragging in the editor.
    public static func moveCornerFree(
        in level: LevelGeometry,
        from: Vec2,
        to: Vec2,
        tolerance: Double = 0.08
    ) -> LevelGeometry {
        var walls = level.walls
        var placed: Set<WallEnd> = []
        for i in walls.indices {
            if walls[i].start.distance(to: from) <= tolerance {
                walls[i].start = to
                placed.insert(WallEnd(wall: i, atStart: true))
            }
            if walls[i].end.distance(to: from) <= tolerance {
                walls[i].end = to
                placed.insert(WallEnd(wall: i, atStart: false))
            }
        }
        return settled(level, walls: walls, placed: placed) ?? level
    }

    /// Angle-preserving corner move (spec §17 "preserve adjacent wall
    /// angles"). The moved corner's delta is decomposed against each attached
    /// wall: the component along the wall stretches it (direction preserved);
    /// the perpendicular component translates the wall rigidly, propagating
    /// the move to its far corner. In a 10×10 room, setting one wall to 12'
    /// therefore yields a clean 12×10 rectangle instead of slanted walls.
    public static func moveCorner(
        in level: LevelGeometry,
        from: Vec2,
        to: Vec2,
        tolerance: Double = 0.08
    ) -> LevelGeometry {
        propagateCornerMoves(in: level, seeds: [(from, to - from)], tolerance: tolerance)
    }

    /// Translates an entire wall by `delta` with angle-preserving
    /// propagation: perpendicular neighbors stretch along their own axes, so
    /// pushing a wall outward widens the room without slanting anything.
    public static func translateWall(
        in level: LevelGeometry,
        wallID: UUID,
        delta: Vec2,
        tolerance: Double = 0.08
    ) -> LevelGeometry {
        guard let wall = level.wall(withID: wallID) else { return level }
        return propagateCornerMoves(
            in: level,
            seeds: [(wall.start, delta), (wall.end, delta)],
            tolerance: tolerance
        )
    }

    /// Slides a wall square to itself — the way a finger drag moves one. A
    /// drag always carries some sideways slip; letting that through would push
    /// every wall connected to this one along with it and quietly resize rooms
    /// at the far end of the plan.
    public static func slideWall(
        in level: LevelGeometry,
        wallID: UUID,
        delta: Vec2,
        step: Double? = nil,
        tolerance: Double = 0.08
    ) -> LevelGeometry {
        guard let wall = level.wall(withID: wallID), wall.length > 1e-9 else { return level }
        let normal = wall.direction.perpendicular
        var distance = delta.dot(normal)
        if let step, step > 0 { distance = (distance / step).rounded() * step }
        return translateWall(in: level, wallID: wallID, delta: normal * distance, tolerance: tolerance)
    }

    /// Shared constraint propagation. Each seed is (corner position, delta).
    private static func propagateCornerMoves(
        in level: LevelGeometry,
        seeds: [(Vec2, Vec2)],
        tolerance: Double
    ) -> LevelGeometry {
        let activeSeeds = seeds.filter { $0.1.length > 1e-12 }
        guard !activeSeeds.isEmpty else { return level }

        func key(_ p: Vec2) -> String {
            // Quantize at half the tolerance so clustered corners share a key.
            let q = max(tolerance / 2, 1e-6)
            return "\(Int((p.x / q).rounded())):\(Int((p.y / q).rounded()))"
        }

        // Corner deltas discovered by propagation (original positions).
        var cornerDelta: [String: (position: Vec2, delta: Vec2)] = [:]
        var queue: [(Vec2, Vec2)] = []
        for (position, delta) in activeSeeds {
            cornerDelta[key(position)] = (position, delta)
            queue.append((position, delta))
        }
        var iterations = 0

        while !queue.isEmpty && iterations < 256 {
            iterations += 1
            let (corner, d) = queue.removeFirst()
            for wall in level.walls {
                let startHere = wall.start.distance(to: corner) <= tolerance
                let endHere = wall.end.distance(to: corner) <= tolerance
                guard startHere || endHere else { continue }
                guard wall.length > 1e-9 else { continue }
                let axis = wall.direction
                let along = d.dot(axis)
                let perp = d - axis * along
                guard perp.length > 1e-9 else { continue }
                let farCorner = startHere ? wall.end : wall.start
                let farKey = key(farCorner)
                if cornerDelta[farKey] == nil {
                    cornerDelta[farKey] = (farCorner, perp)
                    queue.append((farCorner, perp))
                }
            }
        }

        // Apply all corner moves against the ORIGINAL geometry.
        var walls = level.walls
        for i in walls.indices {
            let original = level.walls[i]
            for (_, move) in cornerDelta {
                if original.start.distance(to: move.position) <= tolerance {
                    walls[i].start = original.start + move.delta
                }
                if original.end.distance(to: move.position) <= tolerance {
                    walls[i].end = original.end + move.delta
                }
            }
        }
        return settled(level, walls: walls) ?? level
    }

    // MARK: - Settling an edit

    /// Turns moved walls into a finished plan: partitions that ended against a
    /// moved wall still end against it, openings stay where they physically
    /// are, rooms follow their walls, and a dimension drawn between corners
    /// goes with the corners.
    ///
    /// Nil when the edit would turn a room inside out or leave a wall too
    /// short for its doors and windows. Refusing is better than a plan that
    /// looks edited and is wrong.
    /// `placed` lists ends that were put somewhere by hand and must stay there.
    static func settled(
        _ level: LevelGeometry, walls moved: [Wall], placed: Set<WallEnd> = []
    ) -> LevelGeometry? {
        guard moved.map(\.id) == level.walls.map(\.id) else { return nil }
        var walls = moved
        for i in walls.indices {
            let before = level.walls[i]
            for atStart in [true, false] where !placed.contains(WallEnd(wall: i, atStart: atStart)) {
                guard let tip = carriedEnd(of: i, atStart: atStart, before: level.walls, after: moved) else { continue }
                if atStart { walls[i].start = tip } else { walls[i].end = tip }
            }
            guard walls[i].start != before.start || walls[i].end != before.end else { continue }
            // Pushed back past its own far end.
            if before.length > 0.05, walls[i].length < 0.02 || walls[i].direction.dot(before.direction) < -0.9 { return nil }
            guard let settled = keepingOpenings(of: before, start: walls[i].start, end: walls[i].end) else { return nil }
            walls[i].openings = settled
        }
        guard let rooms = RoomRebuilder.following(level.rooms, before: level.walls, after: walls) else { return nil }

        var result = level
        result.walls = walls
        result.rooms = rooms
        for i in result.annotations.indices {
            result.annotations[i].pointA = result.annotations[i].pointA.map { carried($0, before: level.walls, after: walls) }
            result.annotations[i].pointB = result.annotations[i].pointB.map { carried($0, before: level.walls, after: walls) }
        }
        return result
    }

    struct WallEnd: Hashable {
        var wall: Int
        var atStart: Bool
    }

    /// The wall that a wall's end stops against, when that is the middle of
    /// another wall rather than a shared corner, and how far short of its
    /// centerline the end was drawn.
    private static func abutment(of index: Int, atStart: Bool, in walls: [Wall]) -> (wall: Int, gap: Double)? {
        let wall = walls[index]
        guard wall.length > 1e-6 else { return nil }
        let tip = atStart ? wall.start : wall.end
        let outward = wall.direction * (atStart ? -1 : 1)
        var best: (wall: Int, gap: Double)? = nil
        for j in walls.indices where j != index {
            let other = walls[j]
            guard abs(other.direction.cross(outward)) > 0.17,
                  let meeting = GeometryOps.lineIntersection(tip, tip + outward, other.start, other.end) else { continue }
            let gap = (meeting - tip).dot(outward)
            guard abs(gap) <= other.thickness / 2 + RoomRebuilder.reach else { continue }
            let along = (meeting - other.start).dot(other.direction)
            guard along > 0.08, along < other.length - 0.08 else { continue }
            if best == nil || abs(gap) < abs(best!.gap) { best = (j, gap) }
        }
        return best
    }

    /// Where a partition's end lands after the wall it runs into has moved. A
    /// shared corner needs none of this: it was moved with the corner.
    private static func carriedEnd(of index: Int, atStart: Bool, before: [Wall], after: [Wall]) -> Vec2? {
        guard let rest = abutment(of: index, atStart: atStart, in: before), after[index].length > 1e-6 else { return nil }
        let was = before[index], now = after[index]
        let other = before[rest.wall], otherNow = after[rest.wall]
        guard was.start != now.start || was.end != now.end
                || other.start != otherNow.start || other.end != otherNow.end,
              let meeting = GeometryOps.lineIntersection(now.start, now.end, otherNow.start, otherNow.end)
        else { return nil }
        return meeting - now.direction * (atStart ? -rest.gap : rest.gap)
    }

    /// Moves one end of a wall along its own axis. An end that stops against
    /// another wall takes that wall with it — making a partition longer means
    /// the wall it runs into is further away, not that it pokes through.
    private static func moveEnd(
        of wallID: UUID, atStart: Bool, by distance: Double, in level: LevelGeometry, tolerance: Double
    ) -> LevelGeometry {
        guard let index = level.walls.firstIndex(where: { $0.id == wallID }) else { return level }
        let wall = level.walls[index]
        let delta = wall.direction * distance
        if let rest = abutment(of: index, atStart: atStart, in: level.walls) {
            return slideWall(in: level, wallID: level.walls[rest.wall].id, delta: delta, tolerance: tolerance)
        }
        let tip = atStart ? wall.start : wall.end
        return moveCorner(in: level, from: tip, to: tip + delta, tolerance: tolerance)
    }

    /// A dimension endpoint that was sitting on a wall corner goes with it.
    private static func carried(_ point: Vec2, before: [Wall], after: [Wall]) -> Vec2 {
        for i in before.indices {
            if before[i].start.distance(to: point) < 0.01 { return point + (after[i].start - before[i].start) }
            if before[i].end.distance(to: point) < 0.01 { return point + (after[i].end - before[i].end) }
        }
        return point
    }

    // MARK: - Exact length editing (spec §17)

    /// Sets a wall's length to an exact value using the chosen strategy.
    /// The wall's original captured length is preserved in `originalLength`
    /// the first time it is edited; its source becomes `.edited`.
    public static func setWallLength(
        in level: LevelGeometry,
        wallID: UUID,
        newLength: Double,
        strategy: LengthEditStrategy,
        tolerance: Double = 0.08
    ) -> LevelGeometry {
        guard newLength > 0.01 else { return level }
        guard let wall = level.wall(withID: wallID) else { return level }
        let axis = wall.direction
        guard axis.length > 0.5 else { return level } // degenerate
        let delta = newLength - wall.length
        guard abs(delta) > 1e-9 else { return level }

        var result = level

        func markEdited(_ w: inout Wall) {
            if w.originalLength == nil { w.originalLength = wall.length }
            w.source = .edited
        }

        switch strategy {
        case .moveEnd:
            result = moveEnd(of: wallID, atStart: false, by: delta, in: result, tolerance: tolerance)
        case .moveStart:
            result = moveEnd(of: wallID, atStart: true, by: -delta, in: result, tolerance: tolerance)
        case .symmetric:
            result = moveEnd(of: wallID, atStart: true, by: -delta / 2, in: result, tolerance: tolerance)
            result = moveEnd(of: wallID, atStart: false, by: delta / 2, in: result, tolerance: tolerance)
        case .pushBeyondEnd:
            if let index = level.walls.firstIndex(where: { $0.id == wallID }),
               abutment(of: index, atStart: false, in: level.walls) != nil {
                result = moveEnd(of: wallID, atStart: false, by: delta, in: result, tolerance: tolerance)
            } else {
                result = pushBeyondEnd(in: result, wall: wall, delta: delta, tolerance: tolerance)
            }
        }

        // Refused (its doors do not fit, or a room would vanish): nothing
        // changed, so nothing is marked as edited either.
        guard let i = result.walls.firstIndex(where: { $0.id == wallID }),
              abs(result.walls[i].length - newLength) < 1e-6 else { return level }
        markEdited(&result.walls[i])
        return result
    }

    /// Rigid translation of the connected component beyond the wall's end.
    private static func pushBeyondEnd(
        in level: LevelGeometry,
        wall: Wall,
        delta: Double,
        tolerance: Double
    ) -> LevelGeometry {
        let graph = WallGraph(walls: level.walls, tolerance: tolerance)
        guard let wallIndex = level.walls.firstIndex(where: { $0.id == wall.id }) else { return level }
        let (startNode, endNode) = graph.wallNodes[wallIndex]

        // Breadth-first from the end node, excluding travel through this wall.
        var reachable: Set<Int> = [endNode]
        var queue = [endNode]
        while let node = queue.popLast() {
            for (wi, isStart) in graph.nodes[node].attachments where wi != wallIndex {
                let other = isStart ? graph.wallNodes[wi].end : graph.wallNodes[wi].start
                if !reachable.contains(other) {
                    reachable.insert(other)
                    queue.append(other)
                }
            }
        }

        if reachable.contains(startNode) {
            // Closed loop back to the start: rigid push impossible; stretch.
            let axis = wall.direction
            let newEnd = wall.start + axis * (wall.length + delta)
            return moveCorner(in: level, from: wall.end, to: newEnd, tolerance: tolerance)
        }

        let translation = wall.direction * delta
        var walls = level.walls
        for (wi, mapping) in graph.wallNodes.enumerated() {
            if wi == wallIndex {
                walls[wi].end += translation
            } else {
                if reachable.contains(mapping.start) { walls[wi].start += translation }
                if reachable.contains(mapping.end) { walls[wi].end += translation }
            }
        }
        // Fixtures stay put: whether the vanity moves with the wall is the
        // owner's call, not the geometry's.
        return settled(level, walls: walls) ?? level
    }

    /// Sets the inside length of a wall — face to face, the number a tape
    /// reads — as `roomID` sees it. The conversion to the wall's own length is
    /// exact: afterwards the room measures what was typed.
    ///
    /// When the wall runs on past the room, the wall that closes the room at
    /// the chosen end is what moves. Returns nil when the length cannot be
    /// reached (a room would vanish, or the doors would not fit).
    public static func setClearLength(
        in level: LevelGeometry,
        wallID: UUID,
        roomID: UUID?,
        newLength: Double,
        strategy: LengthEditStrategy,
        tolerance: Double = 0.08
    ) -> LevelGeometry? {
        guard newLength > 0.05,
              let side = ClearLength.side(of: wallID, facing: roomID, in: level) else { return nil }
        var result = level
        // Square corners land first time; a slanted neighbour changes the
        // clear length by a little more or less than it moves, so close in.
        for _ in 0..<12 {
            guard let wall = result.wall(withID: wallID),
                  let now = ClearLength.side(of: wallID, facing: roomID, in: result) else { return nil }
            let short = newLength - now.length
            if abs(short) < 1e-9 { break }
            let next: LevelGeometry
            if side.matchesWallEnds {
                next = setWallLength(in: result, wallID: wallID, newLength: wall.length + short,
                                     strategy: strategy, tolerance: tolerance)
            } else {
                var ends: [(id: UUID?, delta: Vec2)] = []
                switch strategy {
                case .moveEnd, .pushBeyondEnd: ends = [(now.closingWallAtEnd, wall.direction * short)]
                case .moveStart: ends = [(now.closingWallAtStart, wall.direction * -short)]
                case .symmetric:
                    ends = [(now.closingWallAtEnd, wall.direction * (short / 2)),
                            (now.closingWallAtStart, wall.direction * (-short / 2))]
                }
                var moving = result
                for end in ends {
                    guard let id = end.id else { return nil }
                    moving = translateWall(in: moving, wallID: id, delta: end.delta, tolerance: tolerance)
                }
                next = moving
            }
            guard next != result else { return nil }
            result = next
        }
        guard let reached = ClearLength.side(of: wallID, facing: roomID, in: result),
              abs(reached.length - newLength) < 1e-6 else { return nil }
        // Keep the length the scan found, not one of the steps on the way.
        if let i = result.walls.firstIndex(where: { $0.id == wallID }), let was = level.wall(withID: wallID),
           result.walls[i].originalLength != nil {
            result.walls[i].originalLength = was.originalLength ?? was.length
        }
        return result
    }

    // MARK: - Wall add / delete / split

    /// Draws a wall. Ends near a corner join it; ends near the middle of a
    /// wall stop on that wall. A wall that closes off part of a room makes it
    /// two rooms, and one that completes a loop makes the room inside it.
    public static func addWall(
        to level: LevelGeometry,
        from: Vec2,
        to end: Vec2,
        height: Double,
        thickness: Double = 0.1143,
        changeStatus: ChangeStatus = .existing,
        snapTolerance: Double = 0.15
    ) -> (LevelGeometry, Wall) {
        var result = level
        // Snap endpoints to existing corners when close.
        let along = (end - from).normalized
        let snappedStart = nearestCorner(in: level, to: from, tolerance: snapTolerance)
            ?? onNearestWall(in: level, from, along: along, tolerance: snapTolerance) ?? from
        let snappedEnd = nearestCorner(in: level, to: end, tolerance: snapTolerance)
            ?? onNearestWall(in: level, end, along: along, tolerance: snapTolerance) ?? end
        let wall = Wall(
            start: snappedStart,
            end: snappedEnd,
            height: height,
            thickness: thickness,
            changeStatus: changeStatus,
            source: .manualEntry,
            confidence: .high,
            // Drawn down its middle at a thickness nobody measured yet.
            thicknessSource: .assumed
        )
        result.walls.append(wall)
        return (RoomRebuilder.dividing(result, byAdding: wall.id), wall)
    }

    /// Where a wall drawn along `along` meets the wall its end was put down
    /// beside, keeping the drawn direction.
    private static func onNearestWall(
        in level: LevelGeometry, _ point: Vec2, along: Vec2, tolerance: Double
    ) -> Vec2? {
        level.walls
            .filter { GeometryOps.distanceToSegment(point, $0.start, $0.end) <= $0.thickness / 2 + tolerance }
            .compactMap { wall -> Vec2? in
                if abs(wall.direction.cross(along)) > 0.3,
                   let meeting = GeometryOps.lineIntersection(point, point + along, wall.start, wall.end),
                   GeometryOps.distanceToSegment(meeting, wall.start, wall.end) < 1e-6 {
                    return meeting
                }
                return nil
            }
            .min { $0.distance(to: point) < $1.distance(to: point) }
    }

    /// Removes a wall record. Rooms on both sides of it stay two rooms that
    /// now meet in the open along its middle — an open kitchen is still a
    /// kitchen — and can be merged by hand. A room it faced alone keeps the
    /// outline it was measured at.
    public static func deleteWall(in level: LevelGeometry, wallID: UUID) -> LevelGeometry {
        var result = level
        result.walls.removeAll { $0.id == wallID }
        if let rooms = RoomRebuilder.following(level.rooms, before: level.walls, after: result.walls) {
            result.rooms = rooms
        }
        for i in result.rooms.indices {
            result.rooms[i].wallIDs.removeAll { $0 == wallID }
        }
        return result
    }

    /// Splits a wall at a distance from its start. Openings stay with the
    /// piece they fall on; an opening spanning the split point blocks the
    /// split (returns nil) rather than silently destroying it.
    public static func splitWall(
        in level: LevelGeometry,
        wallID: UUID,
        atOffset offset: Double
    ) -> LevelGeometry? {
        guard let index = level.walls.firstIndex(where: { $0.id == wallID }) else { return nil }
        let wall = level.walls[index]
        guard offset > 0.05, offset < wall.length - 0.05 else { return nil }
        for o in wall.openings {
            if o.startOffset < offset && o.endOffset > offset { return nil }
        }
        let splitPoint = wall.point(atOffset: offset)

        var first = wall
        first.end = splitPoint
        first.openings = wall.openings.filter { $0.endOffset <= offset }

        var second = wall
        second.id = UUID()
        second.start = splitPoint
        second.openings = wall.openings
            .filter { $0.startOffset >= offset }
            .map { o in
                var moved = o
                moved.centerOffset = o.centerOffset - offset
                return moved
            }
        second.originalLength = nil

        var result = level
        result.walls[index] = first
        result.walls.insert(second, at: index + 1)
        for i in result.rooms.indices {
            if let pos = result.rooms[i].wallIDs.firstIndex(of: wallID) {
                result.rooms[i].wallIDs.insert(second.id, at: pos + 1)
            }
        }
        return result
    }

    // MARK: - Openings

    /// Adds an opening centered at `centerOffset`, clamped inside the wall.
    /// Returns nil when the opening cannot fit or overlaps an existing one.
    public static func addOpening(
        in level: LevelGeometry,
        wallID: UUID,
        kind: OpeningKind,
        centerOffset: Double,
        width: Double,
        height: Double,
        sillHeight: Double = 0,
        changeStatus: ChangeStatus = .existing
    ) -> (LevelGeometry, WallOpening)? {
        guard let index = level.walls.firstIndex(where: { $0.id == wallID }) else { return nil }
        let wall = level.walls[index]
        guard width > 0.05, width <= wall.length else { return nil }
        let clampedCenter = min(max(centerOffset, width / 2), wall.length - width / 2)
        let newStart = clampedCenter - width / 2
        let newEnd = clampedCenter + width / 2
        // What goes into a new wall is new, whatever tool drew it.
        let status: ChangeStatus = wall.changeStatus == .new ? .new : changeStatus
        for o in wall.openings where standTogether(o.changeStatus, status) {
            if newStart < o.endOffset && newEnd > o.startOffset { return nil }
        }
        let opening = WallOpening(
            kind: kind,
            centerOffset: clampedCenter,
            width: width,
            height: height,
            sillHeight: kind == .window ? max(sillHeight, 0) : 0,
            // Derived from the surrounding rooms until set by hand.
            swing: nil,
            changeStatus: status,
            source: .manualEntry,
            confidence: .high
        )
        var result = level
        result.walls[index].openings.append(opening)
        result.walls[index].openings.sort { $0.centerOffset < $1.centerOffset }
        return (result, opening)
    }

    /// Updates an opening, fitted to its wall (see `fittedOpening`).
    public static func updateOpening(
        in level: LevelGeometry,
        wallID: UUID,
        opening: WallOpening
    ) -> LevelGeometry {
        guard let wi = level.walls.firstIndex(where: { $0.id == wallID }),
              let oi = level.walls[wi].openings.firstIndex(where: { $0.id == opening.id })
        else { return level }
        var result = level
        result.walls[wi].openings[oi] = fittedOpening(opening, on: level.walls[wi])
        result.walls[wi].openings.sort { $0.centerOffset < $1.centerOffset }
        return result
    }

    /// The opening as it can actually be built into `wall`: clear of the
    /// openings either side of it, inside the wall's ends, and no taller than
    /// the wall. The editor compares the result with what was typed and says
    /// so when the two differ — a size is never trimmed in silence.
    ///
    /// Only what changed is held to the rules: nudging a scanned window that
    /// already sits a hair above its wall does not resize it.
    public static func fittedOpening(_ opening: WallOpening, on wall: Wall) -> WallOpening {
        var fitted = opening
        let stored = wall.openings.first { $0.id == opening.id }

        // The free run of wall around where the opening is (or was).
        let anchor = stored?.centerOffset ?? opening.centerOffset
        var from = 0.0, to = wall.length
        for other in wall.openings where other.id != opening.id
            && standTogether(other.changeStatus, opening.changeStatus) {
            if let stored, stored.startOffset < other.endOffset - 1e-9, stored.endOffset > other.startOffset + 1e-9 {
                continue    // they overlapped before this edit
            }
            if other.centerOffset <= anchor { from = max(from, other.endOffset) }
            else { to = min(to, other.startOffset) }
        }
        if to > from {
            fitted.width = min(opening.width, to - from)
            fitted.centerOffset = min(max(opening.centerOffset, from + fitted.width / 2), to - fitted.width / 2)
        }
        if stored == nil || stored?.height != opening.height || stored?.sillHeight != opening.sillHeight {
            fitted.sillHeight = min(max(0, opening.sillHeight), max(0, wall.height - 0.05))
            fitted.height = min(opening.height, wall.height - fitted.sillHeight)
        }
        return fitted
    }

    /// Whether two pieces of work ever exist at the same moment. A door coming
    /// out and the window going in its place do not, so they may overlap.
    static func standTogether(_ a: ChangeStatus, _ b: ChangeStatus) -> Bool {
        !((a == .demolish && b == .new) || (a == .new && b == .demolish))
    }

    public static func deleteOpening(in level: LevelGeometry, openingID: UUID) -> LevelGeometry {
        var result = level
        for i in result.walls.indices {
            result.walls[i].openings.removeAll { $0.id == openingID }
        }
        return result
    }

    // MARK: - Fixtures

    public static func addFixture(to level: LevelGeometry, _ fixture: FixtureItem) -> LevelGeometry {
        var result = level
        var placed = fixture
        placed.roomID = level.rooms.first { GeometryOps.polygonContains($0.polygon, fixture.center) }?.id
        result.fixtures.append(placed)
        return result
    }

    public static func updateFixture(in level: LevelGeometry, _ fixture: FixtureItem) -> LevelGeometry {
        var result = level
        guard let i = result.fixtures.firstIndex(where: { $0.id == fixture.id }) else { return level }
        var updated = fixture
        updated.roomID = level.rooms.first { GeometryOps.polygonContains($0.polygon, fixture.center) }?.id
        result.fixtures[i] = updated
        return result
    }

    public static func deleteFixture(in level: LevelGeometry, fixtureID: UUID) -> LevelGeometry {
        var result = level
        result.fixtures.removeAll { $0.id == fixtureID }
        return result
    }

    // MARK: - Rooms

    public static func renameRoom(
        in level: LevelGeometry, roomID: UUID, name: String, type: RoomType? = nil
    ) -> LevelGeometry {
        var result = level
        guard let i = result.rooms.firstIndex(where: { $0.id == roomID }) else { return level }
        result.rooms[i].name = name
        if let type { result.rooms[i].type = type }
        return result
    }

    public static func setCeilingHeight(
        in level: LevelGeometry, roomID: UUID, height: Double, source: MeasurementSource
    ) -> LevelGeometry {
        var result = level
        guard let i = result.rooms.firstIndex(where: { $0.id == roomID }) else { return level }
        result.rooms[i].ceilingHeight = height
        result.rooms[i].ceilingHeightSource = source
        return result
    }

    /// Merges two rooms that are side by side, across a wall or an open line.
    /// Returns nil when they do not share a side.
    public static func mergeRooms(
        in level: LevelGeometry, roomA: UUID, roomB: UUID
    ) -> LevelGeometry? {
        guard let a = level.room(withID: roomA), let b = level.room(withID: roomB) else { return nil }
        // Along the finished faces, plus the floor the wall between them
        // stood on: that floor is in the merged room and gets the flooring.
        guard let polygon = RoomRebuilder.mergedOutline(a.polygon, b.polygon) else { return nil }

        var result = level
        var merged = a
        merged.polygon = polygon
        let holes = (a.holes ?? []) + (b.holes ?? [])
        merged.holes = holes.isEmpty ? nil : holes
        merged.wallIDs = RoomRebuilder.wallIDs(along: polygon, walls: level.walls)
        merged.ceilingHeight = a.ceilingHeight ?? b.ceilingHeight
        if a.ceilingHeight == nil { merged.ceilingHeightSource = b.ceilingHeightSource }
        if let ai = result.rooms.firstIndex(where: { $0.id == roomA }) {
            result.rooms[ai] = merged
        }
        result.rooms.removeAll { $0.id == roomB }
        for i in result.fixtures.indices where result.fixtures[i].roomID == roomB {
            result.fixtures[i].roomID = roomA
        }
        // Interior shared walls are usually demolished rather than deleted;
        // leave them in the wall list so the user decides. Rooms no longer
        // reference them.
        return result
    }

    /// Splits a room polygon with a cut segment that crosses exactly two
    /// edges. Returns nil when the cut doesn't produce two valid rooms.
    public static func splitRoom(
        in level: LevelGeometry, roomID: UUID, cutA: Vec2, cutB: Vec2
    ) -> LevelGeometry? {
        guard let room = level.room(withID: roomID) else { return nil }
        let polygon = room.polygon
        let n = polygon.count
        guard n >= 3 else { return nil }

        // Extend the cut segment generously so taps near walls work.
        let dir = (cutB - cutA).normalized
        guard dir.length > 0.5 else { return nil }
        let a = cutA - dir * 100
        let b = cutB + dir * 100

        var hits: [(edge: Int, t: Double, point: Vec2)] = []
        for i in 0..<n {
            let p1 = polygon[i]
            let p2 = polygon[(i + 1) % n]
            if let hit = GeometryOps.segmentIntersection(a, b, p1, p2) {
                hits.append((i, hit.u, hit.point))
            }
        }
        guard hits.count == 2 else { return nil }
        let h1 = hits[0]
        let h2 = hits[1]

        // Walk the polygon building both sides.
        var sideA: [Vec2] = [h1.point]
        var i = (h1.edge + 1) % n
        while true {
            sideA.append(polygon[i])
            if i == h2.edge { break }
            i = (i + 1) % n
            if sideA.count > n + 2 { return nil }
        }
        sideA.append(h2.point)

        var sideB: [Vec2] = [h2.point]
        i = (h2.edge + 1) % n
        while true {
            sideB.append(polygon[i])
            if i == h1.edge { break }
            i = (i + 1) % n
            if sideB.count > n + 2 { return nil }
        }
        sideB.append(h1.point)

        let polyA = GeometryOps.counterClockwise(GeometryOps.simplified(sideA))
        let polyB = GeometryOps.counterClockwise(GeometryOps.simplified(sideB))
        guard polyA.count >= 3, polyB.count >= 3 else { return nil }
        guard GeometryOps.area(polyA) > 0.3, GeometryOps.area(polyB) > 0.3 else { return nil }

        var result = level
        guard let index = result.rooms.firstIndex(where: { $0.id == roomID }) else { return nil }
        var first = room
        first.polygon = polyA
        first.holes = RoomRebuilder.holes(of: room, within: polyA)
        first.wallIDs = RoomRebuilder.wallIDs(along: polyA, walls: level.walls)
        var second = room
        second.id = UUID()
        second.name = RoomRebuilder.unusedName(room.name, among: Set(level.rooms.map(\.name)))
        second.polygon = polyB
        second.holes = RoomRebuilder.holes(of: room, within: polyB)
        second.wallIDs = RoomRebuilder.wallIDs(along: polyB, walls: level.walls)
        result.rooms[index] = first
        result.rooms.insert(second, at: index + 1)
        return RoomRebuilder.reassigningFixtures(in: result, rooms: [roomID])
    }

    // MARK: - Change status (renovation markup)

    public static func setWallChangeStatus(
        in level: LevelGeometry, wallID: UUID, status: ChangeStatus
    ) -> LevelGeometry {
        var result = level
        guard let i = result.walls.firstIndex(where: { $0.id == wallID }) else { return level }
        let was = result.walls[i].changeStatus
        result.walls[i].changeStatus = status
        for j in result.walls[i].openings.indices {
            let opening = result.walls[i].openings[j].changeStatus
            switch (was, status) {
            case (_, .demolish):
                // Openings on a demolished wall are demolished with it.
                result.walls[i].openings[j].changeStatus = .demolish
            case (.demolish, _) where opening == .demolish:
                // …and come back with it, or the wall returns without its doors.
                result.walls[i].openings[j].changeStatus = status
            case (.existing, .new) where opening == .existing, (.new, .existing) where opening == .new:
                result.walls[i].openings[j].changeStatus = status
            default:
                break
            }
        }
        return result
    }

    public static func setOpeningChangeStatus(
        in level: LevelGeometry, openingID: UUID, status: ChangeStatus
    ) -> LevelGeometry {
        var result = level
        for i in result.walls.indices {
            for j in result.walls[i].openings.indices
            where result.walls[i].openings[j].id == openingID {
                result.walls[i].openings[j].changeStatus = status
            }
        }
        return result
    }

    public static func setFixtureChangeStatus(
        in level: LevelGeometry, fixtureID: UUID, status: ChangeStatus
    ) -> LevelGeometry {
        var result = level
        guard let i = result.fixtures.firstIndex(where: { $0.id == fixtureID }) else { return level }
        result.fixtures[i].changeStatus = status
        return result
    }

    // MARK: - Annotations

    public static func addAnnotation(to level: LevelGeometry, _ annotation: PlanAnnotation) -> LevelGeometry {
        var result = level
        result.annotations.append(annotation)
        return result
    }

    public static func deleteAnnotation(in level: LevelGeometry, annotationID: UUID) -> LevelGeometry {
        var result = level
        result.annotations.removeAll { $0.id == annotationID }
        return result
    }

    // MARK: - Endpoint adjustment

    /// The wall's openings after its ends moved: each keeps its physical place,
    /// then is slid just far enough to stay on the wall and off its neighbours.
    /// Nil when the wall became too short to hold them all — an opening is
    /// never dropped, narrowed or stacked on another to make an edit fit.
    static func keepingOpenings(of wall: Wall, start: Vec2, end: Vec2) -> [WallOpening]? {
        guard !wall.openings.isEmpty else { return [] }
        let length = start.distance(to: end)
        guard length > 1e-9 else { return nil }
        let axis = (end - start) / length
        var openings = wall.openings
        for i in openings.indices {
            let center = wall.point(atOffset: openings[i].centerOffset)
            openings[i].centerOffset = (center - start).dot(axis)
        }
        openings.sort { $0.centerOffset < $1.centerOffset }

        // A scan can hand back openings that already collide or overhang;
        // those are kept as found rather than blocking every later edit.
        let slack = 1e-6
        func collides(_ list: [WallOpening], _ limit: Double) -> Bool {
            for i in list.indices {
                if list[i].startOffset < -slack || list[i].endOffset > limit + slack { return true }
                for j in list.indices where j > i && standTogether(list[i].changeStatus, list[j].changeStatus) {
                    if list[i].endOffset > list[j].startOffset + slack, list[j].endOffset > list[i].startOffset + slack { return true }
                }
            }
            return false
        }
        guard collides(openings, length) else { return openings }
        if collides(wall.openings, wall.length) {
            for i in openings.indices {
                let half = min(openings[i].width, length) / 2
                openings[i].centerOffset = min(max(openings[i].centerOffset, half), length - half)
            }
            return openings
        }

        // Push right off the start, then left off the end.
        for i in openings.indices {
            var from = 0.0
            for j in openings.indices where j < i && standTogether(openings[i].changeStatus, openings[j].changeStatus) {
                from = max(from, openings[j].endOffset)
            }
            openings[i].centerOffset = max(openings[i].centerOffset, from + openings[i].width / 2)
        }
        for i in openings.indices.reversed() {
            var to = length
            for j in openings.indices where j > i && standTogether(openings[i].changeStatus, openings[j].changeStatus) {
                to = min(to, openings[j].startOffset)
            }
            openings[i].centerOffset = min(openings[i].centerOffset, to - openings[i].width / 2)
        }
        return collides(openings, length) ? nil : openings
    }

    // MARK: - Snapping helpers

    /// Nearest existing wall corner within tolerance, for endpoint snapping.
    public static func nearestCorner(
        in level: LevelGeometry, to point: Vec2, tolerance: Double
    ) -> Vec2? {
        var best: Vec2? = nil
        var bestDist = tolerance
        for wall in level.walls {
            for candidate in [wall.start, wall.end] {
                let d = candidate.distance(to: point)
                if d < bestDist {
                    bestDist = d
                    best = candidate
                }
            }
        }
        return best
    }

    /// Snaps an angle to the nearest orthogonal/45° direction when within
    /// `snapDegrees`. Used by the optional ortho tool — never automatic.
    public static func orthoSnappedDirection(_ direction: Vec2, snapDegrees: Double = 7) -> Vec2 {
        let angle = direction.angle
        let step = Double.pi / 4
        let snapped = (angle / step).rounded() * step
        if GeometryAngle.difference(angle, snapped) <= GeometryAngle.radians(snapDegrees) {
            return Vec2(cos(snapped), sin(snapped))
        }
        return direction
    }

    // MARK: - Wall thickness

    /// Sets a wall's thickness as typed. The centerline stays where it is,
    /// the thickness is marked as edited, and the rooms either side are
    /// rebuilt so their faces move with the new thickness. A wall that was
    /// never placed as a centerline (`thicknessSource == nil`, the line on the
    /// captured face) keeps that meaning: only the drawn body changes.
    public static func setWallThickness(
        in level: LevelGeometry, wallID: UUID, thickness: Double
    ) -> LevelGeometry {
        guard let index = level.walls.firstIndex(where: { $0.id == wallID }) else { return level }
        var walls = level.walls
        walls[index].thickness = max(0.01, thickness)
        if walls[index].thicknessSource != nil {
            walls[index].thicknessSource = .edited
        }
        return settled(level, walls: walls) ?? level
    }
}
