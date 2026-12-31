import Foundation

// MARK: - Job check
//
// Reads a plan the way a foreman walks a job: is there anything here that
// will fail an inspection, cost a change order, or send somebody back to the
// property? Limits are the common US residential ones (IRC); a city may ask
// for more, so nothing here says "legal" — it says what to look at and why.
// Findings are only ever shown. The plan is never changed.

public struct JobFinding: Hashable, Identifiable, Sendable {
    public enum Level: Int, Comparable, Sendable {
        /// Below a limit by more than a scan can be off by.
        case problem
        /// Close to a limit, or it depends on something a plan cannot show.
        case check
        /// Worth knowing when pricing the job.
        case note

        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }

        public var displayName: String {
            switch self {
            case .problem: return "Problem"
            case .check: return "Check"
            case .note: return "Good to know"
            }
        }
    }

    public var id: String
    public var level: Level
    public var title: String
    public var detail: String
    /// Where the limit comes from, when there is one.
    public var basis: String?
    public var roomID: UUID?
    public var roomName: String?
    public var levelID: UUID?
    public var location: Vec2?
}

public enum JobCheck {

    static let inch = 0.0254
    /// A scan is good to about this much; closer to a limit than this is a
    /// question for the tape, not an answer.
    static let slack = 1.0 * inch

    static let habitable: Set<RoomType> = [
        .livingRoom, .diningRoom, .kitchen, .bedroom, .office, .familyRoom,
    ]

    /// Checks the finished job, so a proposed plan is judged before it is built.
    public static func findings(
        levels: [LevelGeometry], formatter: UnitFormatter = UnitFormatter()
    ) -> [JobFinding] {
        var out: [JobFinding] = []
        for level in levels {
            for room in level.rooms where room.polygon.count >= 3 {
                out += roomFindings(room, level: level, formatter: formatter)
            }
            out += swingFindings(level, formatter: formatter)
        }
        out += planningNotes(levels)
        // Problems first; otherwise in the order the rooms are drawn.
        return out.enumerated()
            .sorted { ($0.element.level, $0.offset) < ($1.element.level, $1.offset) }
            .map(\.element)
    }

    // MARK: Rooms

    private static func roomFindings(
        _ room: RoomShape, level: LevelGeometry, formatter: UnitFormatter
    ) -> [JobFinding] {
        var out: [JobFinding] = []
        func add(_ key: String, _ severity: JobFinding.Level, _ title: String, _ detail: String,
                 _ basis: String? = nil, at point: Vec2? = nil) {
            out.append(JobFinding(
                id: "\(key)|\(room.id.uuidString)", level: severity, title: title, detail: detail, basis: basis,
                roomID: room.id, roomName: room.name, levelID: level.id, location: point ?? room.labelPoint))
        }
        /// Compares a measurement with a minimum, leaving room for scan error.
        func short(_ value: Double, of minimum: Double) -> JobFinding.Level? {
            if value < minimum - slack { return .problem }
            if value < minimum + slack / 2 { return value >= minimum - 1e-6 ? nil : .check }
            return nil
        }
        let faces = RoomFaces.compute(room: room, in: level).faces
        let calc = RoomCalculations.compute(room: room, in: level)

        // Ceiling
        if let height = calc.ceilingHeight, height > 0.5 {
            let minimum = room.type.isBath || room.type == .laundry ? 80 * inch : 84 * inch
            if habitable.contains(room.type) || room.type.isBath || room.type == .hallway || room.type == .laundry,
               let severity = short(height, of: minimum) {
                add("ceiling", severity, "Low ceiling",
                    "\(room.name) is \(formatter.length(height)). The usual minimum is \(formatter.length(minimum)); a new floor or a dropped ceiling makes it lower.",
                    "IRC R305")
            }
        }

        // Size
        if habitable.contains(room.type), room.type != .kitchen, let size = GeometryOps.orientedExtents(room.polygon) {
            let small = min(size.width, size.depth)
            if let severity = short(small, of: 84 * inch) {
                add("narrow", severity, "Narrow room",
                    "\(room.name) is \(formatter.length(small)) across. A living space is usually at least \(formatter.length(84 * inch)) each way.",
                    "IRC R304")
            } else if room.floorArea < 70 * UnitConstants.squareMetersPerSquareFoot {
                add("small", .check, "Small room",
                    "\(room.name) is \(formatter.area(room.floorArea)). Under 70 sq ft it usually cannot be called a bedroom or living space.",
                    "IRC R304")
            }
        }
        if room.type == .hallway, let size = GeometryOps.orientedExtents(room.polygon), size.fill > 0.9,
           let severity = short(min(size.width, size.depth), of: 36 * inch) {
            add("hall", severity, "Tight hallway",
                "\(room.name) is \(formatter.length(min(size.width, size.depth))) wide. The usual minimum is \(formatter.length(36 * inch)); check how appliances and a tub will get through.",
                "IRC R311.6")
        }

        // Bedroom escape
        if room.type == .bedroom {
            let windows = faces.flatMap(\.openings).filter { $0.isCounted && $0.opening.kind == .window }.map(\.opening)
            let doorsOut = exteriorDoors(faces: faces, room: room, level: level)
            if windows.isEmpty && doorsOut == 0 {
                add("egress", .problem, "Bedroom with no window",
                    "No window or outside door is on the plan for \(room.name). A bedroom needs a way out in a fire. If there is one, add it to the plan.",
                    "IRC R310")
            } else if doorsOut == 0 {
                // The whole unit is bigger than what opens, so failing on the
                // whole unit is certain and passing is only possible.
                let sf = UnitConstants.squareMetersPerSquareFoot
                let best = windows.filter {
                    $0.width >= 20 * inch && $0.height >= 24 * inch
                        && $0.width * $0.height >= 5.7 * sf && $0.sillHeight <= 44 * inch + slack
                }
                if best.isEmpty {
                    let biggest = windows.max { $0.width * $0.height < $1.width * $1.height }
                    let size = biggest.map { "\(formatter.length($0.width)) × \(formatter.length($0.height)), sill at \(formatter.length($0.sillHeight))" } ?? ""
                    add("egress", .problem, "Bedroom window too small or too high to climb out",
                        "The largest in \(room.name) is \(size). An escape window needs 5.7 sq ft of clear opening, 20 in wide, 24 in high, with the sill no higher than 44 in.",
                        "IRC R310")
                } else if best.allSatisfy({ $0.width * $0.height / 2 < 5.7 * sf }) {
                    add("egress", .check, "Measure the bedroom window open",
                        "If the window in \(room.name) is a double-hung or a slider, only half of it opens and that may be under 5.7 sq ft. A casement opens fully.",
                        "IRC R310")
                }
            }
        }

        out += bathFindings(room, level: level, formatter: formatter)
        out += kitchenFindings(room, level: level, formatter: formatter)
        return out
    }

    /// Doors with no room on their far side.
    private static func exteriorDoors(faces: [RoomFace], room: RoomShape, level: LevelGeometry) -> Int {
        faces.reduce(0) { total, face in
            let along = (face.end - face.start).normalized
            return total + face.openings.filter { cut in
                guard cut.isCounted, cut.opening.kind == .door else { return false }
                let middle = face.start + along * (cut.offset + cut.width / 2)
                let beyond = middle - along.perpendicular * 0.6
                return !level.rooms.contains { $0.id != room.id && GeometryOps.polygonContains($0.polygon, beyond) }
            }.count
        }
    }

    // MARK: Fixtures

    /// Things that stand on the floor and get in the way.
    private static func obstacles(in room: RoomShape, level: LevelGeometry, except id: UUID) -> [FixtureItem] {
        let ignored: Set<FixtureCategory> = [
            .cabinetUpper, .rangeHood, .mirror, .medicineCabinet, .television, .soffit, .countertop, .chair, .custom,
        ]
        return level.fixtures.filter {
            $0.id != id && $0.changeStatus != .demolish && !ignored.contains($0.category)
                && GeometryOps.polygonContains(room.polygon, $0.center)
        }
    }

    /// Clear distance from `origin` to the first wall or thing in the way.
    private static func clearance(
        from origin: Vec2, toward direction: Vec2, room: RoomShape, things: [FixtureItem]
    ) -> Double {
        var best = GeometryOps.rayDistance(from: origin, direction: direction, polygon: room.polygon) ?? 100
        for thing in things {
            if let d = GeometryOps.rayDistance(from: origin, direction: direction, polygon: thing.corners) { best = min(best, d) }
        }
        return best
    }

    private static func bathFindings(
        _ room: RoomShape, level: LevelGeometry, formatter: UnitFormatter
    ) -> [JobFinding] {
        var out: [JobFinding] = []
        let present = level.fixtures.filter {
            $0.changeStatus != .demolish && GeometryOps.polygonContains(room.polygon, $0.center)
        }
        for toilet in present where toilet.category == .toilet {
            let axes = [Vec2(1, 0).rotated(by: toilet.rotation), Vec2(0, 1).rotated(by: toilet.rotation)]
            let halves = [toilet.size.x / 2, toilet.size.y / 2]
            // The tank is against a wall, at one end of the toilet's length.
            // A scan that boxed it nearly square cannot say which way it runs.
            let alongX: [(direction: Vec2, half: Double)] = [(axes[0], halves[0]), (axes[0] * -1, halves[0])]
            let alongY: [(direction: Vec2, half: Double)] = [(axes[1], halves[1]), (axes[1] * -1, halves[1])]
            let ways = halves[0] > halves[1] * 1.15 ? alongX : halves[1] > halves[0] * 1.15 ? alongY : alongX + alongY
            func toWall(_ way: (direction: Vec2, half: Double)) -> Double {
                (GeometryOps.rayDistance(from: toilet.center, direction: way.direction, polygon: room.polygon) ?? 100) - way.half
            }
            guard let back = ways.min(by: { toWall($0) < toWall($1) }), toWall(back) < 0.3 else { continue }
            let things = obstacles(in: room, level: level, except: toilet.id)
            let side = back.direction.perpendicular
            let left = clearance(from: toilet.center, toward: side, room: room, things: things)
            let right = clearance(from: toilet.center, toward: side * -1, room: room, things: things)
            let nearest = min(left, right)
            if nearest < 15 * inch - inch / 2 {
                let severity: JobFinding.Level = nearest < 15 * inch - 2 * inch ? .problem : .check
                out.append(JobFinding(
                    id: "toilet-side|\(toilet.id.uuidString)", level: severity, title: "Toilet too close to its neighbor",
                    detail: "About \(formatter.length(nearest)) from the center of the toilet to the nearest wall or fixture in \(room.name). It needs 15 in on each side.",
                    basis: "IRC P2705", roomID: room.id, roomName: room.name, levelID: level.id, location: toilet.center))
            }
            let front = toilet.center - back.direction * back.half
            let ahead = clearance(from: front, toward: back.direction * -1, room: room, things: things)
            if ahead < 21 * inch - inch / 2 {
                let severity: JobFinding.Level = ahead < 21 * inch - 2 * inch ? .problem : .check
                out.append(JobFinding(
                    id: "toilet-front|\(toilet.id.uuidString)", level: severity, title: "Not enough room in front of the toilet",
                    detail: "About \(formatter.length(max(0, ahead))) clear in front in \(room.name). It needs 21 in; 24 to 30 is comfortable.",
                    basis: "IRC P2705", roomID: room.id, roomName: room.name, levelID: level.id, location: toilet.center))
            }
        }
        for shower in present where shower.category == .shower {
            let narrow = min(shower.size.x, shower.size.y)
            if narrow < 30 * inch - slack {
                out.append(JobFinding(
                    id: "shower|\(shower.id.uuidString)", level: .problem, title: "Shower too small",
                    detail: "The shower in \(room.name) is \(formatter.length(narrow)) on its short side. The usual minimum is 30 in clear inside; 36 is comfortable.",
                    basis: "IRC P2708", roomID: room.id, roomName: room.name, levelID: level.id, location: shower.center))
            }
        }
        return out
    }

    private static func kitchenFindings(
        _ room: RoomShape, level: LevelGeometry, formatter: UnitFormatter
    ) -> [JobFinding] {
        let islands = level.fixtures.filter {
            $0.category == .island && $0.changeStatus != .demolish && GeometryOps.polygonContains(room.polygon, $0.center)
        }
        return islands.compactMap { island in
            let things = obstacles(in: room, level: level, except: island.id)
            let axes = [Vec2(1, 0).rotated(by: island.rotation), Vec2(0, 1).rotated(by: island.rotation)]
            var tightest = Double.infinity
            for (axis, half) in [(axes[0], island.size.x / 2), (axes[0] * -1, island.size.x / 2),
                                 (axes[1], island.size.y / 2), (axes[1] * -1, island.size.y / 2)] {
                tightest = min(tightest, clearance(from: island.center + axis * half, toward: axis, room: room, things: things))
            }
            // A peninsula touches something on purpose.
            guard tightest > 0.15, tightest < 36 * inch - slack else { return nil }
            return JobFinding(
                id: "aisle|\(island.id.uuidString)", level: .check, title: "Tight around the island",
                detail: "About \(formatter.length(tightest)) at the narrowest. Kitchen planners ask for 36 in to walk and 42 in to work.",
                basis: "NKBA guideline", roomID: room.id, roomName: room.name, levelID: level.id, location: island.center)
        }
    }

    // MARK: Door swings

    /// The floor a hinged leaf sweeps: a quarter circle from its hinge.
    static func sweep(of opening: WallOpening, on wall: Wall) -> [Vec2]? {
        guard opening.kind == .door, opening.resolvedStyle == .hinged, let swing = opening.swing else { return nil }
        let along = wall.direction
        let side = along.perpendicular * (swing.opensPositiveSide ? 1 : -1)
        let hinge = wall.point(atOffset: swing.hingeAtStart ? opening.startOffset : opening.endOffset) + side * (wall.thickness / 2)
        let closed = swing.hingeAtStart ? along : along * -1
        return [hinge] + (0...8).map { step in
            let angle = Double(step) / 8 * .pi / 2
            return hinge + (closed * cos(angle) + side * sin(angle)) * opening.width
        }
    }

    private static func swingFindings(_ level: LevelGeometry, formatter: UnitFormatter) -> [JobFinding] {
        var out: [JobFinding] = []
        var sweeps: [(opening: WallOpening, area: [Vec2])] = []
        for wall in level.walls where wall.changeStatus != .demolish {
            for opening in wall.openings where opening.changeStatus != .demolish {
                if let area = sweep(of: opening, on: wall) { sweeps.append((opening, area)) }
            }
        }
        func roomName(at p: Vec2) -> RoomShape? { level.rooms.first { GeometryOps.polygonContains($0.polygon, p) } }

        for (index, door) in sweeps.enumerated() {
            let center = GeometryOps.centroid(door.area)
            let room = roomName(at: center)
            // What is there today works today. Only a change can break it.
            for fixture in level.fixtures where fixture.changeStatus != .demolish {
                guard door.opening.changeStatus == .new || fixture.changeStatus == .new else { continue }
                guard !fixture.category.isFurniture, let room,
                      obstacles(in: room, level: level, except: UUID()).contains(where: { $0.id == fixture.id })
                else { continue }
                // Pulled in 2 in: touching is not hitting.
                let shrunk = fixture.corners.map { $0 + (fixture.center - $0).normalized * 0.05 }
                guard overlaps(door.area, shrunk) else { continue }
                out.append(JobFinding(
                    id: "swing|\(door.opening.id.uuidString)|\(fixture.id.uuidString)", level: .problem,
                    title: "Door hits the \(fixture.displayName.lowercased())",
                    detail: "The \(formatter.length(door.opening.width)) door in \(room.name) cannot open all the way. Reverse the swing, use a pocket door, or move the \(fixture.displayName.lowercased()).",
                    basis: nil, roomID: room.id, roomName: room.name, levelID: level.id, location: center))
            }
            for other in sweeps.dropFirst(index + 1) {
                guard door.opening.changeStatus == .new || other.opening.changeStatus == .new else { continue }
                guard overlaps(door.area, other.area) else { continue }
                out.append(JobFinding(
                    id: "doors|\(door.opening.id.uuidString)|\(other.opening.id.uuidString)", level: .check,
                    title: "Two doors hit each other",
                    detail: "Two door swings cross\(room.map { " in \($0.name)" } ?? ""). Reverse one of them or use a pocket door.",
                    basis: nil, roomID: room?.id, roomName: room?.name, levelID: level.id, location: center))
            }
        }
        return out
    }

    /// Whether two simple polygons share any floor.
    static func overlaps(_ a: [Vec2], _ b: [Vec2]) -> Bool {
        if a.contains(where: { GeometryOps.polygonContains(b, $0) }) { return true }
        if b.contains(where: { GeometryOps.polygonContains(a, $0) }) { return true }
        for i in a.indices {
            for j in b.indices {
                if let hit = GeometryOps.segmentIntersection(a[i], a[(i + 1) % a.count], b[j], b[(j + 1) % b.count]),
                   hit.t > 1e-6, hit.t < 1 - 1e-6, hit.u > 1e-6, hit.u < 1 - 1e-6 { return true }
            }
        }
        return false
    }

    // MARK: Planning

    private static func planningNotes(_ levels: [LevelGeometry]) -> [JobFinding] {
        var out: [JobFinding] = []
        let bedrooms = levels.flatMap(\.rooms).filter { $0.type == .bedroom }.count
        let withRooms = levels.filter { !$0.rooms.isEmpty }
        if bedrooms > 0 {
            let outside = withRooms.filter { level in level.rooms.contains { $0.type == .bedroom } }.count
            let other = withRooms.count - outside
            let total = bedrooms + outside + other
            out.append(JobFinding(
                id: "alarms", level: .note, title: "Price \(total) smoke alarms",
                detail: "One in each of \(bedrooms) bedroom\(bedrooms == 1 ? "" : "s"), one outside the bedrooms\(other > 0 ? ", and one on each other floor" : ""). Carbon monoxide alarms go outside the bedrooms where there is gas, oil or a garage. A permit usually brings the whole home up to this.",
                basis: "IRC R314, R315"))
        }
        let taking = levels.contains { level in
            level.walls.contains { $0.changeStatus == .demolish || $0.openings.contains { $0.changeStatus == .demolish } }
        }
        if taking {
            out.append(JobFinding(
                id: "bearing", level: .check, title: "Is that wall holding something up?",
                detail: "The plan takes out walls or openings. A scan cannot see structure: have anything that runs across the joists or sits under another wall looked at before it comes out.",
                basis: nil))
            out.append(JobFinding(
                id: "lead", level: .note, title: "Built before 1978?",
                detail: "Disturbing more than 6 sq ft of old paint in a room calls for lead-safe work by a certified renovator, and the client gets the EPA booklet first.",
                basis: "EPA RRP Rule"))
        }
        return out
    }
}

// MARK: - Before you leave

/// What is still missing from the visit, while you are still standing there.
public struct VisitItem: Hashable, Identifiable, Sendable {
    public var id: String
    public var isDone: Bool
    public var title: String
    public var detail: String
    public var roomID: UUID?
}

public enum VisitChecklist {

    /// - Parameters:
    ///   - photoRooms: room ids with at least one photo.
    ///   - measuredRooms: room ids with at least one tape or laser measurement.
    public static func items(
        levels: [LevelGeometry], photoRooms: Set<UUID>, measuredRooms: Set<UUID>,
        photoCount: Int, unverifiedCritical: Int, hasClient: Bool
    ) -> [VisitItem] {
        let rooms = levels.flatMap(\.rooms)
        var out: [VisitItem] = []
        out.append(VisitItem(
            id: "rooms", isDone: !rooms.isEmpty, title: "Every room scanned",
            detail: rooms.isEmpty ? "Nothing scanned yet." : "\(rooms.count) room\(rooms.count == 1 ? "" : "s") on the plan."))
        guard !rooms.isEmpty else { return out }

        let missing = levels.flatMap { MissingSpaceDetector.findings(for: $0, levels: levels) }
        out.append(VisitItem(
            id: "missing", isDone: missing.isEmpty, title: "No space left behind",
            detail: missing.first.map { missing.count == 1 ? $0.message : "\($0.message) And \(missing.count - 1) more." }
                ?? "No doorway leads somewhere unscanned."))

        let wet = rooms.filter { $0.type == .kitchen || $0.type.isBath }
        for room in wet {
            let has = photoRooms.contains(room.id)
            out.append(VisitItem(
                id: "photo-\(room.id.uuidString)", isDone: has, title: "Photos of the \(room.name.lowercased())",
                detail: has ? "Done." : "Take the plumbing wall, under the sink, and the vent.", roomID: room.id))
        }
        let dry = rooms.filter { room in !wet.contains { $0.id == room.id } }
        let unshot = dry.filter { !photoRooms.contains($0.id) }
        if !dry.isEmpty {
            out.append(VisitItem(
                id: "photos", isDone: unshot.isEmpty, title: "A photo in every other room",
                detail: unshot.isEmpty ? "\(photoCount) photos." : "Missing: \(unshot.map(\.name).joined(separator: ", "))."))
        }
        let untaped = wet.filter { !measuredRooms.contains($0.id) }
        if !wet.isEmpty {
            out.append(VisitItem(
                id: "tape", isDone: untaped.isEmpty, title: "One tape or laser check in each kitchen and bath",
                detail: untaped.isEmpty ? "Done." : "Cabinets and tile are ordered to the inch. Check: \(untaped.map(\.name).joined(separator: ", "))."))
        }
        let ceilings: Set<MeasurementSource> = [.manualEntry, .laserVerified, .arMeasured, .edited]
        let checked = rooms.contains { ceilings.contains($0.ceilingHeightSource) && $0.ceilingHeight != nil }
        out.append(VisitItem(
            id: "ceiling", isDone: checked, title: "Ceiling height checked with a tape",
            detail: checked ? "Done." : "One room per floor is enough to trust the rest."))
        if unverifiedCritical > 0 {
            out.append(VisitItem(
                id: "critical", isDone: false, title: "Critical measurements verified",
                detail: "\(unverifiedCritical) marked critical and not verified yet."))
        }
        out.append(VisitItem(
            id: "client", isDone: hasClient, title: "Client name and contact",
            detail: hasClient ? "Done." : "Needed for the proposal."))
        return out
    }
}
