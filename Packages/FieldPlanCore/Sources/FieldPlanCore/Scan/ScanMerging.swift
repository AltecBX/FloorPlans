import Foundation

// MARK: - Folding a scan into a level
//
// The level may already hold rooms from an earlier walk, corrected by hand
// since. A new capture has to join them — the far side of a partition scanned
// last week is the same partition — without disturbing anything it does not
// touch.

public extension ScanConversion {

    struct MergeResult: Sendable {
        public var level: LevelGeometry
        /// What this scan could not settle, for the owner to look at before
        /// leaving. The same list is kept in `level.scanWarnings`.
        public var warnings: [ScanWarning]
    }

    /// Merges a conversion result into an existing level, keeping previously
    /// captured rooms. Rooms re-scanned (same scan ID) are replaced.
    static func merge(_ conversion: ConversionResult, into level: LevelGeometry) -> LevelGeometry {
        merging(conversion, into: level).level
    }

    /// `merge`, with what it could not settle.
    static func merging(_ conversion: ConversionResult, into level: LevelGeometry) -> MergeResult {
        var result = level
        let newRoomIDs = Set(conversion.rooms.map(\.id))
        let scanIDs = newRoomIDs.union(conversion.rooms.compactMap(\.sourceScanID))

        // Everything this capture made the last time goes. A capture that was
        // split has rooms with ids of their own; what ties them to it is the
        // scan they came from.
        let replacedRooms = result.rooms.filter {
            newRoomIDs.contains($0.id) || $0.sourceScanID.map(scanIDs.contains) == true
        }
        let replacedRoomIDs = Set(replacedRooms.map(\.id))
        result.rooms.removeAll { replacedRoomIDs.contains($0.id) }
        result.walls = wallsLeft(in: level, without: scanIDs, replacedRooms: replacedRooms, keptRooms: result.rooms)

        // A fixture somebody moved or relabelled stays as they left it.
        let corrected = Set(result.fixtures.filter { $0.source != .lidarScanned }.map(\.id))
        let incoming = Set(conversion.fixtures.map(\.id))
        result.fixtures.removeAll { f in
            f.source == .lidarScanned
                && (incoming.contains(f.id) || f.roomID.map(replacedRoomIDs.contains) == true)
        }
        result.fixtures += conversion.fixtures.filter { !corrected.contains($0.id) }

        join(conversion, to: &result)

        // A single capture usually covers several rooms; recover them from the
        // wall graph so each is typed and named on its own fixtures and the
        // scanner's section labels.
        let split = splittingRooms(in: result, only: newRoomIDs, hints: conversion.sectionHints)
        result = split.level
        var warnings = conversion.issues + split.warnings
        carryOver(from: replacedRooms, scanIDs: scanIDs, to: &result)

        // Base cabinets that continue each other become one run; a run with
        // no wall behind it is an island.
        result.fixtures = FixtureCleanup.mergeCabinetRuns(result.fixtures, walls: result.walls)

        // Auto-name rooms captured without a user-entered name, numbering
        // duplicates per level: Bedroom, Bedroom 2, Bathroom, …
        for i in result.rooms.indices where result.rooms[i].name.isEmpty {
            let taken = Set(result.rooms.filter { !$0.name.isEmpty }.map(\.name))
            result.rooms[i].name = autoName(for: result.rooms[i].type, avoiding: taken)
        }
        warnings += settleOverlaps(scanIDs: scanIDs, in: &result)

        let earlier = (level.scanWarnings ?? []).filter { $0.scanID.map(scanIDs.contains) != true }
        result.scanWarnings = earlier.isEmpty && warnings.isEmpty ? nil : earlier + warnings
        return MergeResult(level: result, warnings: warnings)
    }

    // MARK: Taking the old capture out

    /// The level's walls without what `scanIDs` contributed. A partition the
    /// room next door saw too stays, as that room saw it.
    private static func wallsLeft(
        in level: LevelGeometry, without scanIDs: Set<UUID>, replacedRooms: [RoomShape], keptRooms: [RoomShape]
    ) -> [Wall] {
        let replaced = Set(replacedRooms.flatMap(\.wallIDs))
        let needed = Set(keptRooms.flatMap(\.wallIDs))
        return level.walls.compactMap { wall in
            let faces = wall.scannedFaces ?? []
            let isFromScan = replaced.contains(wall.id)
                || wall.sourceScanID.map(scanIDs.contains) == true
                || faces.contains { $0.scanID.map(scanIDs.contains) == true }
            guard isFromScan else { return wall }
            let others = faces.filter { $0.scanID.map(scanIDs.contains) != true }
            guard !others.isEmpty else { return needed.contains(wall.id) ? wall : nil }
            var kept = wall
            kept.scannedFaces = others
            return kept
        }
    }

    // MARK: Joining walls

    /// Whether a wall is still where its scanned faces put it, and so may be
    /// put together again with a face scanned since. Anything corrected by
    /// hand is not: the correction outranks the scan.
    private static func isAsScanned(_ wall: Wall) -> Bool {
        guard wall.source == .lidarScanned, wall.changeStatus != .new, wall.thicknessSource != .edited,
              let faces = wall.scannedFaces, !faces.isEmpty else { return false }
        let half = wall.thicknessSource == nil ? 0 : wall.thickness / 2
        return faces.contains { face in
            abs(abs((face.midpoint - wall.start).cross(wall.direction)) - half) <= 0.01
                && face.height <= wall.height + 0.001
        }
    }

    /// The faces a wall was made from, as walls again. The openings go with
    /// the face they are on.
    private static func faces(of wall: Wall, skipping taken: inout [ScannedFace: UUID]) -> (walls: [Wall], ids: [UUID]) {
        var walls: [Wall] = []
        var ids: [UUID] = []
        for face in wall.scannedFaces ?? [] {
            if let id = taken[face] { ids.append(id); continue }
            var raw = wall
            raw.id = walls.isEmpty ? wall.id : UUID()
            raw.start = face.start
            raw.end = face.end
            raw.height = face.height
            raw.thicknessSource = nil
            raw.sourceScanID = face.scanID
            raw.confidence = face.confidence
            raw.evidence = nil
            raw.openings = []
            raw.scannedFaces = [face]
            taken[face] = raw.id
            ids.append(raw.id)
            walls.append(raw)
        }
        guard !walls.isEmpty else { return (walls, ids) }
        for opening in wall.openings {
            let at = wall.point(atOffset: opening.centerOffset)
            let host = walls.indices.min {
                GeometryOps.distanceToSegment(at, walls[$0].start, walls[$0].end)
                    < GeometryOps.distanceToSegment(at, walls[$1].start, walls[$1].end)
            } ?? 0
            var carrier = wall
            carrier.openings = [opening]
            walls[host] = WallAssembly.mergingOpenings(of: carrier, into: walls[host])
        }
        return (walls, ids)
    }

    /// Adds the conversion's rooms and walls to `level`, putting faces that
    /// belong to one wall together across the two.
    private static func join(_ conversion: ConversionResult, to level: inout LevelGeometry) {
        let options = WallAssembly.Options()
        let known = Set(level.walls.map(\.id))
        var newRooms = conversion.rooms
        var newWalls = conversion.walls
        // The plan kept a wall under an id this capture is using again.
        for i in newWalls.indices where known.contains(newWalls[i].id) {
            let id = UUID()
            for r in newRooms.indices {
                newRooms[r].wallIDs = newRooms[r].wallIDs.map { $0 == newWalls[i].id ? id : $0 }
            }
            newWalls[i].id = id
        }
        let allRooms = level.rooms + newRooms

        // Which walls on the plan have a new face behind, or on, them?
        let old = level.walls.filter(isAsScanned)
        let fresh = newWalls.filter(isAsScanned)
        var taken: [ScannedFace: UUID] = [:]
        var raw: [Wall] = []
        var rawIDs: [UUID: [UUID]] = [:]
        for wall in old + fresh {
            let parts = faces(of: wall, skipping: &taken)
            raw += parts.walls
            rawIDs[wall.id] = parts.ids
        }
        let isOld = Set(old.flatMap { rawIDs[$0.id] ?? [] })
        let inward = raw.map { $0.length > 0.05 ? WallAssembly.roomSide(of: $0, rooms: allRooms, options: options) : nil }
        var touched = Set<UUID>()
        for pair in WallAssembly.facingPairs(raw, inward: inward, options: options)
        where isOld.contains(raw[pair.a].id) != isOld.contains(raw[pair.b].id) {
            touched.formUnion([raw[pair.a].id, raw[pair.b].id])
        }
        for a in raw where isOld.contains(a.id) && a.length > 0.05 {
            for b in raw where !isOld.contains(b.id) && b.length > 0.05
                && WallAssembly.isDuplicate(a, b, options: options) {
                touched.formUnion([a.id, b.id])
            }
        }

        var rejoined = Set<UUID>()
        var changed = Set<UUID>()
        if !touched.isEmpty {
            // Every face of a wall being remade, and every wall that shares one.
            var grew = true
            while grew {
                grew = false
                for (id, parts) in rawIDs where !rejoined.contains(id) && parts.contains(where: touched.contains) {
                    rejoined.insert(id)
                    touched.formUnion(parts)
                    grew = true
                }
            }
            let assembled = WallAssembly.assemble(
                walls: raw.filter { touched.contains($0.id) }, rooms: allRooms, options: options, known: known)
            func update(_ room: inout RoomShape) {
                var seen = Set<UUID>()
                room.wallIDs = room.wallIDs
                    .flatMap { rejoined.contains($0) ? assembled.current(rawIDs[$0] ?? [$0]) : [$0] }
                    .filter { seen.insert($0).inserted }
            }
            for i in level.rooms.indices { update(&level.rooms[i]) }
            for i in newRooms.indices { update(&newRooms[i]) }
            level.walls.removeAll { rejoined.contains($0.id) }
            newWalls.removeAll { rejoined.contains($0.id) }
            level.walls += assembled.walls
            changed = Set(assembled.walls.map(\.id))
        }

        // The other side of a wall that was drawn or corrected by hand: the
        // wall stays as it is, and the new room is told it is there.
        for wall in newWalls where wall.scannedFaces?.count == 1 {
            guard let face = wall.scannedFaces?.first, let host = level.walls.firstIndex(where: { placed in
                !changed.contains(placed.id) && !isAsScanned(placed) && isFace(face, of: placed)
            }) else { continue }
            level.walls[host] = WallAssembly.mergingOpenings(of: wall, into: level.walls[host])
            level.walls[host].scannedFaces = WallAssembly.joinedFaces(level.walls[host].scannedFaces, [face])
            let id = level.walls[host].id
            changed.insert(id)
            newWalls.removeAll { $0.id == wall.id }
            for r in newRooms.indices {
                newRooms[r].wallIDs = newRooms[r].wallIDs.map { $0 == wall.id ? id : $0 }
            }
        }

        level.walls += newWalls
        level.rooms += newRooms
        if !changed.isEmpty {
            level.walls = WallAssembly.closeCorners(level.walls, options: options, around: changed) {
                $0.source == .lidarScanned && $0.thicknessSource != .edited && $0.changeStatus != .new
            }
        }
    }

    /// Whether a scanned face lies on one of the finished sides of a wall.
    private static func isFace(_ face: ScannedFace, of wall: Wall) -> Bool {
        let length = face.length
        guard length > 0.05, wall.length > 0.05 else { return false }
        guard abs((face.end - face.start).normalized.cross(wall.direction)) <= sin(GeometryAngle.radians(6)) else { return false }
        let half = wall.thicknessSource == nil ? 0 : wall.thickness / 2
        guard abs(abs((face.midpoint - wall.start).cross(wall.direction)) - half) <= 0.04 else { return false }
        let one = (face.start - wall.start).dot(wall.direction)
        let two = (face.end - wall.start).dot(wall.direction)
        return min(wall.length, max(one, two)) - max(0, min(one, two)) >= 0.6 * length
    }

    // MARK: Rooms

    /// A capture imported again finds the rooms it made last time. Their ids,
    /// names and hand-measured ceilings carry over: measurements and photos
    /// are filed under them.
    private static func carryOver(from old: [RoomShape], scanIDs: Set<UUID>, to level: inout LevelGeometry) {
        for before in old where before.polygon.count >= 3 {
            guard let i = level.rooms.firstIndex(where: { room in
                room.polygon.count >= 3
                    && (scanIDs.contains(room.id) || room.sourceScanID.map(scanIDs.contains) == true)
                    && GeometryOps.polygonContains(room.polygon, before.labelPoint)
                    && GeometryOps.polygonContains(before.polygon, room.labelPoint)
                    && abs(room.floorArea - before.floorArea) <= 0.2 * max(room.floorArea, before.floorArea)
            }) else { continue }
            let id = level.rooms[i].id
            if id != before.id {
                // The id may be on another room of the same capture for now.
                if let other = level.rooms.firstIndex(where: { $0.id == before.id }) {
                    let fresh = UUID()
                    level.rooms[other].id = fresh
                    for f in level.fixtures.indices where level.fixtures[f].roomID == before.id {
                        level.fixtures[f].roomID = fresh
                    }
                }
                level.rooms[i].id = before.id
                for f in level.fixtures.indices where level.fixtures[f].roomID == id {
                    level.fixtures[f].roomID = before.id
                }
            }
            if !before.name.isEmpty { level.rooms[i].name = before.name }
            if before.type != .other { level.rooms[i].type = before.type }
            level.rooms[i].changeStatus = before.changeStatus
            if let height = before.ceilingHeight,
               [.manualEntry, .laserVerified, .arMeasured, .edited].contains(before.ceilingHeightSource) {
                level.rooms[i].ceilingHeight = height
                level.rooms[i].ceilingHeightSource = before.ceilingHeightSource
            }
        }
    }

    /// Floor must be counted once. A room standing wholly inside a newly
    /// scanned one is cut out of it; any other overlap is somebody's to
    /// decide, so it is only reported.
    private static func settleOverlaps(scanIDs: Set<UUID>, in level: inout LevelGeometry) -> [ScanWarning] {
        var warnings: [ScanWarning] = []
        let formatter = UnitFormatter()
        func isNew(_ room: RoomShape) -> Bool {
            scanIDs.contains(room.id) || room.sourceScanID.map(scanIDs.contains) == true
        }
        for i in level.rooms.indices where isNew(level.rooms[i]) && level.rooms[i].polygon.count >= 3 {
            for j in level.rooms.indices where j != i && level.rooms[j].polygon.count >= 3 {
                let outer = level.rooms[i], inner = level.rooms[j]
                if (outer.holes ?? []).contains(where: { GeometryOps.polygonContains($0, inner.labelPoint) }) { continue }
                let isInside = inner.polygon.allSatisfy {
                    GeometryOps.polygonContains(outer.polygon, $0)
                        && GeometryOps.distanceToPolygonBoundary(outer.polygon, $0) > 0.02
                }
                if isInside {
                    let loop = GeometryCleaner.loopPolygon(from: level.walls(for: inner), tolerance: 0.35)
                    let hole = loop.map { GeometryCleaner.facePolygon(alongCenterlineLoop: $0, walls: level.walls(for: inner), outside: true) }
                    let isUsable = hole.map { hole in
                        hole.allSatisfy { GeometryOps.polygonContains(outer.polygon, $0) }
                            && GeometryOps.area(hole) >= GeometryOps.area(inner.polygon)
                    } ?? false
                    level.rooms[i].holes = (outer.holes ?? []) + [isUsable ? hole! : inner.polygon]
                    continue
                }
                // Each pair once, and not again when the other one is cut out.
                guard !(isNew(inner) && j < i) else { continue }
                let shared = sharedArea(outer, inner)
                guard shared > max(0.5, 0.1 * min(outer.floorArea, inner.floorArea)) else { continue }
                if outer.polygon.allSatisfy({ GeometryOps.polygonContains(inner.polygon, $0) }), isNew(inner) { continue }
                    warnings.append(ScanWarning(
                    kind: .overlappingRooms,
                    message: "\(outer.name) and \(inner.name) cover the same \(formatter.area(shared)) of floor. "
                        + "It is counted twice until one of them is removed or corrected.",
                    scanID: outer.sourceScanID ?? outer.id, elementID: outer.id, location: outer.labelPoint, area: shared))
            }
        }
        // As in `splittingRooms`: the room inside is found before the one around it.
        level.rooms = level.rooms.filter { $0.holes == nil } + level.rooms.filter { $0.holes != nil }
        return warnings
    }

    /// Floor two rooms both claim, to about the size of a floor tile.
    private static func sharedArea(_ a: RoomShape, _ b: RoomShape) -> Double {
        guard a.bounds.intersects(b.bounds) else { return 0 }
        let box = Rect2(minX: max(a.bounds.minX, b.bounds.minX), minY: max(a.bounds.minY, b.bounds.minY),
                        maxX: min(a.bounds.maxX, b.bounds.maxX), maxY: min(a.bounds.maxY, b.bounds.maxY))
        guard box.width > 0.01, box.height > 0.01 else { return 0 }
        let columns = max(1, min(200, Int((box.width / 0.1).rounded(.up))))
        let rows = max(1, min(200, Int((box.height / 0.1).rounded(.up))))
        func claims(_ room: RoomShape, _ p: Vec2) -> Bool {
            GeometryOps.polygonContains(room.polygon, p)
                && !(room.holes ?? []).contains { GeometryOps.polygonContains($0, p) }
        }
        var hits = 0
        for x in 0..<columns {
            for y in 0..<rows {
                let p = Vec2(box.minX + (Double(x) + 0.5) * box.width / Double(columns),
                             box.minY + (Double(y) + 0.5) * box.height / Double(rows))
                if claims(a, p), claims(b, p) { hits += 1 }
            }
        }
        return box.width * box.height * Double(hits) / Double(columns * rows)
    }
}
