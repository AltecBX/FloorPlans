import Foundation

// MARK: - Recovering the rooms inside one capture

public extension ScanConversion {

    /// Splits a captured space into the rooms it actually contains.
    ///
    /// RoomPlan merges a continuous walk into ONE captured room: scanning a
    /// living room, hallway, bathroom and kitchen in a single pass arrives as
    /// one 400-sq-ft space, classified from every object at once — which is why
    /// the whole apartment came back labelled "Living Room".
    ///
    /// The rooms are in the geometry, though. The wall graph's interior faces
    /// *are* the enclosed spaces, so each face becomes a room and is typed from
    /// the fixtures standing inside that face: a toilet makes a bathroom, a
    /// range makes a kitchen. Fixtures are reassigned to the room that contains
    /// them so per-room quantities follow.
    ///
    /// Every captured room is split on its own, from its own walls, and only
    /// when the spaces found account for its floor. A great room with a gap in
    /// its wall and two closed closets would otherwise be replaced by the two
    /// closets, and nobody would know 280 sq ft had gone.
    static func splitIntoRooms(
        _ level: LevelGeometry,
        hints: [RoomSectionHint] = [],
        minimumArea: Double = 0.8
    ) -> LevelGeometry {
        splittingRooms(in: level, only: nil, hints: hints, minimumArea: minimumArea).level
    }

    /// Share of a capture's floor the enclosed spaces have to explain before
    /// they may replace it.
    internal static let requiredShare = 0.85

    internal static func splittingRooms(
        in level: LevelGeometry, only ids: Set<UUID>?, hints: [RoomSectionHint], minimumArea: Double = 0.8
    ) -> (level: LevelGeometry, warnings: [ScanWarning]) {
        var result = level
        var warnings: [ScanWarning] = []
        var rooms: [RoomShape] = []
        var rehomed = Set<UUID>()
        for room in level.rooms {
            guard ids?.contains(room.id) ?? true else { rooms.append(room); continue }
            let split = spaces(in: room, level: level, hints: hints, minimumArea: minimumArea)
            warnings += split.warnings
            if let found = split.rooms {
                rooms += found
                rehomed.insert(room.id)
            } else {
                rooms.append(room)
            }
        }
        guard !rehomed.isEmpty else { return (level, warnings) }
        result.rooms = rooms
        let known = Set(rooms.map(\.id))
        for index in result.fixtures.indices {
            let home = result.fixtures[index].roomID
            guard home.map({ rehomed.contains($0) || !known.contains($0) }) ?? true else { continue }
            result.fixtures[index].roomID = owner(of: result.fixtures[index].center, among: rooms)
        }
        return (result, warnings)
    }

    /// The room a point is in: the smallest that contains it, so a closet
    /// inside an open plan wins. A fixture against a wall may sit inside the
    /// wall's half thickness; the nearest room within that band still owns it.
    internal static func owner(of point: Vec2, among rooms: [RoomShape]) -> UUID? {
        if let inside = rooms.filter({ GeometryOps.polygonContains($0.polygon, point) })
            .min(by: { GeometryOps.area($0.polygon) < GeometryOps.area($1.polygon) }) {
            return inside.id
        }
        let nearest = rooms
            .map { (id: $0.id, distance: GeometryOps.distanceToPolygonBoundary($0.polygon, point)) }
            .min { $0.distance < $1.distance }
        return nearest.flatMap { $0.distance <= 0.2 ? $0.id : nil }
    }

    // MARK: One capture

    private static func spaces(
        in room: RoomShape, level: LevelGeometry, hints: [RoomSectionHint], minimumArea: Double
    ) -> (rooms: [RoomShape]?, warnings: [ScanWarning]) {
        let own = Set(room.wallIDs)
        let walls = own.isEmpty ? level.walls : level.walls.filter { own.contains($0.id) }

        // Partitions meet exterior walls mid-span, so the walls have to be cut
        // at those junctions before the graph can see the enclosed spaces.
        let graph = WallGraph(walls: GeometryCleaner.splitAtJunctions(walls, tolerance: 0.15, endTolerance: 0.08))
        let loops = graph.interiorFaces(minArea: minimumArea)
        let hasFloor = room.polygon.count >= 3
        // A capture whose floor never closed takes whatever its walls enclose.
        guard loops.count > (hasFloor ? 1 : 0) else { return (nil, []) }

        var found = loops.map { (loop: $0, polygon: GeometryCleaner.facePolygon(alongCenterlineLoop: $0, walls: walls), holes: [[Vec2]]()) }
        // Walls standing free inside a space: its loop runs past them, so
        // their floor would be counted in both rooms.
        for outline in graph.outlines() where GeometryOps.area(outline) > 0.05 {
            let around = found.indices.filter { i in
                outline.allSatisfy {
                    GeometryOps.polygonContains(found[i].loop, $0)
                        && GeometryOps.distanceToPolygonBoundary(found[i].loop, $0) > 1e-6
                }
            }.min { GeometryOps.area(found[$0].loop) < GeometryOps.area(found[$1].loop) }
            guard let around else { continue }
            found[around].holes.append(GeometryCleaner.facePolygon(alongCenterlineLoop: outline, walls: walls, outside: true))
        }
        let floors = found.map { space in
            GeometryOps.area(space.polygon) - space.holes.reduce(0) { $0 + GeometryOps.area($1) }
        }

        var warnings: [ScanWarning] = []
        if hasFloor {
            let formatter = UnitFormatter()
            let captured = room.floorArea
            let enclosed = floors.reduce(0, +)
            let missing = captured - enclosed - footprint(of: walls, inside: room.polygon)
            let name = room.name.isEmpty ? "A capture" : room.name
            if missing > captured * (1 - requiredShare) {
                return (nil, [ScanWarning(
                    kind: .roomNotSplit,
                    message: "\(name) was kept as one room of \(formatter.area(captured)): the walls found in it "
                        + "close around only \(formatter.area(enclosed)). A piece of wall is probably missing.",
                    scanID: room.sourceScanID, elementID: room.id, location: room.labelPoint, area: missing)])
            }
            if abs(missing) > max(1.0, captured * 0.05) {
                warnings.append(ScanWarning(
                    kind: .unaccountedArea,
                    message: "The rooms found in \(name) add up to \(formatter.area(enclosed)), "
                        + "\(formatter.area(abs(missing))) \(missing > 0 ? "less" : "more") than the floor that was scanned. Check their edges.",
                    scanID: room.sourceScanID, location: room.labelPoint, area: abs(missing)))
            }
        }

        let largest = floors.indices.max { floors[$0] < floors[$1] }
        var rooms: [RoomShape] = []
        for (index, space) in found.enumerated() {
            let bounding = boundingWalls(of: [space.polygon] + space.holes, among: walls)
            let loop = space.loop
            func isInside(_ p: Vec2) -> Bool {
                GeometryOps.polygonContains(loop, p) && !space.holes.contains { GeometryOps.polygonContains($0, p) }
            }
            // Heights as seen from in here: the wall itself keeps the taller
            // side, which may be the room next door.
            let heights = bounding.map(\.height).sorted()

            // Ways into this space: doors and cased openings sitting on its
            // own boundary. Two or more mean it is walked through.
            var doors = Set<UUID>()
            for wall in bounding.map(\.wall) {
                for opening in wall.openings where opening.kind != .window {
                    let at = wall.point(atOffset: opening.centerOffset)
                    if GeometryOps.distanceToPolygonBoundary(space.polygon, at) <= wall.thickness / 2 + 0.10 {
                        doors.insert(opening.id)
                    }
                }
            }
            let extents = GeometryOps.orientedExtents(space.polygon)
            let fixtureType = inferRoomType(
                objectNames: level.fixtures.filter { isInside($0.center) }.map(\.category.rawValue),
                floorArea: floors[index],
                doorwayCount: doors.count,
                narrowness: extents.map { $0.depth > 1e-6 ? $0.width / $0.depth : 1 })
            // The scanner's own section label for this face, when it put one
            // inside it.
            let type = resolvedRoomType(fixture: fixtureType, hint: hints.first { isInside($0.center) }?.type)

            let isMeasured = room.ceilingHeight != nil
                && [.manualEntry, .laserVerified, .arMeasured, .edited].contains(room.ceilingHeightSource)
            var seen = Set<UUID>()
            rooms.append(RoomShape(
                // The name somebody gave the capture goes to its main room;
                // `merge` names the rest once every type is known.
                id: index == largest ? room.id : UUID(),
                name: index == largest ? room.name : "",
                type: type,
                polygon: space.polygon,
                ceilingHeight: isMeasured || heights.isEmpty ? room.ceilingHeight : heights[heights.count / 2],
                ceilingHeightSource: room.ceilingHeightSource,
                wallIDs: bounding.map(\.wall.id).filter { seen.insert($0).inserted },
                sourceScanID: room.sourceScanID,
                changeStatus: room.changeStatus,
                holes: space.holes.isEmpty ? nil : space.holes))
        }
        // A room standing inside another comes first, so a search for the room
        // at a point finds it before the one around it.
        rooms = rooms.filter { $0.holes == nil } + rooms.filter { $0.holes != nil }
        return (rooms, warnings)
    }

    /// The walls behind a room's outline, in order around it, each with its
    /// height on the room's side. Matched along the edges, not by midpoint:
    /// an exterior wall running past three rooms bounds all three.
    private static func boundingWalls(of outlines: [[Vec2]], among walls: [Wall]) -> [(wall: Wall, height: Double)] {
        var result: [(wall: Wall, height: Double)] = []
        for (number, outline) in outlines.enumerated() {
            for i in outline.indices {
                let a = outline[i], b = outline[(i + 1) % outline.count]
                let length = a.distance(to: b)
                guard length > 1e-6 else { continue }
                let direction = (b - a) / length
                let inward = direction.perpendicular * (number == 0 ? 1 : -1)
                var behind: [(wall: Wall, height: Double, from: Double)] = []
                for wall in walls where abs(wall.direction.cross(direction)) < 0.174 {
                    let one = (wall.start - a).dot(direction), two = (wall.end - a).dot(direction)
                    let from = max(0, min(one, two)), to = min(length, max(one, two))
                    guard to - from >= min(0.15, 0.5 * min(length, wall.length)), to > from else { continue }
                    let middle = a + direction * ((from + to) / 2)
                    guard GeometryOps.distanceToSegment(middle, wall.start, wall.end) <= wall.thickness / 2 + 0.10 else { continue }
                    behind.append((wall, wall.scannedFace(facing: inward)?.height ?? wall.height, from))
                }
                result += behind.sorted { $0.from < $1.from }.map { ($0.wall, $0.height) }
            }
        }
        return result
    }

    /// Floor taken up by the walls standing inside an outline. A wall that
    /// was left on its face takes none: rooms on both sides run up to it.
    private static func footprint(of walls: [Wall], inside polygon: [Vec2]) -> Double {
        var total = 0.0
        for wall in walls where wall.thicknessSource != nil && wall.length > 1e-6 {
            let count = max(1, Int((wall.length / 0.05).rounded(.up)))
            let inside = (0..<count).filter { i in
                let p = wall.point(atOffset: wall.length * (Double(i) + 0.5) / Double(count))
                return GeometryOps.polygonContains(polygon, p)
                    && GeometryOps.distanceToPolygonBoundary(polygon, p) > wall.thickness / 4
            }.count
            total += wall.length * Double(inside) / Double(count) * wall.thickness
        }
        return total
    }
}
