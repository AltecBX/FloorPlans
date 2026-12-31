import Foundation

/// Automatic per-room quantities (spec §26). Values are meters / square
/// meters at full precision; formatting is the caller's job. Every figure is
/// derived from the canonical geometry and can be overridden at the takeoff
/// stage without altering geometry.
public struct RoomCalculations: Codable, Hashable, Sendable {
    public var roomID: UUID
    public var floorArea: Double          // m²
    public var ceilingArea: Double        // m² (equals floor area for flat ceilings)
    public var perimeter: Double          // m
    public var ceilingHeight: Double?     // m
    public var wallLengths: [Double]      // m, per bounding wall
    public var grossWallArea: Double      // m²
    public var windowArea: Double         // m²
    public var doorAndOpeningArea: Double // m²
    public var netWallArea: Double        // m²
    public var baseMoldingLength: Double  // m, perimeter minus floor-level openings
    public var crownMoldingLength: Double // m
    public var doorCount: Int
    public var windowCount: Int
    public var openingCount: Int
    public var closetCount: Int
    /// Part of the baseboard run hidden by cabinets, a tub or a shower (m).
    /// Not taken out of `baseMoldingLength`; an estimate takes it out and says so.
    public var builtInBaseLength: Double = 0
    /// Boundary with no wall standing on it (m): open plan, or a wall removed.
    public var openSideLength: Double = 0

    public init(
        roomID: UUID,
        floorArea: Double = 0,
        ceilingArea: Double = 0,
        perimeter: Double = 0,
        ceilingHeight: Double? = nil,
        wallLengths: [Double] = [],
        grossWallArea: Double = 0,
        windowArea: Double = 0,
        doorAndOpeningArea: Double = 0,
        netWallArea: Double = 0,
        baseMoldingLength: Double = 0,
        crownMoldingLength: Double = 0,
        doorCount: Int = 0,
        windowCount: Int = 0,
        openingCount: Int = 0,
        closetCount: Int = 0
    ) {
        self.roomID = roomID
        self.floorArea = floorArea
        self.ceilingArea = ceilingArea
        self.perimeter = perimeter
        self.ceilingHeight = ceilingHeight
        self.wallLengths = wallLengths
        self.grossWallArea = grossWallArea
        self.windowArea = windowArea
        self.doorAndOpeningArea = doorAndOpeningArea
        self.netWallArea = netWallArea
        self.baseMoldingLength = baseMoldingLength
        self.crownMoldingLength = crownMoldingLength
        self.doorCount = doorCount
        self.windowCount = windowCount
        self.openingCount = openingCount
        self.closetCount = closetCount
    }

    /// Computes all quantities for one room from the level geometry.
    ///
    /// Wall areas are the room's *interior faces* (`RoomFaces`): a contractor
    /// paints and tiles faces, not centerlines, and an opening comes off only
    /// the rooms it is actually in. The default phase is the finished job, so
    /// a proposed plan leaves out what is demolished and includes what is new;
    /// existing conditions have neither, and read the same either way.
    public static func compute(
        room: RoomShape, in level: LevelGeometry, phase: ConstructionPhase = .finished
    ) -> RoomCalculations {
        var calc = RoomCalculations(roomID: room.id)
        calc.floorArea = room.floorArea
        calc.ceilingArea = room.floorArea
        calc.perimeter = room.perimeter
        calc.ceilingHeight = room.ceilingHeight ?? level.walls(for: room).map(\.height).max()

        let result = RoomFaces.compute(room: room, in: level, phase: phase)
        calc.openSideLength = result.openSideLength
        let polygon = room.polygon
        if polygon.count >= 3 {
            calc.wallLengths = polygon.indices.map { polygon[$0].distance(to: polygon[($0 + 1) % polygon.count]) }
        }

        // Walls on record but no outline yet: the walls' own faces.
        guard !result.faces.isEmpty || polygon.count >= 3 else {
            let walls = level.walls(for: room).filter { phase.includes($0.changeStatus) }
            calc.wallLengths = walls.map(\.length)
            calc.grossWallArea = walls.reduce(0) { $0 + $1.grossArea }
            let openings = walls.flatMap(\.openings).filter { phase.includes($0.changeStatus) }
            calc.windowArea = openings.filter { $0.kind == .window }.reduce(0) { $0 + $1.width * $1.height }
            calc.doorAndOpeningArea = openings.filter { $0.kind != .window }.reduce(0) { $0 + $1.width * $1.height }
            calc.netWallArea = max(0, calc.grossWallArea - calc.windowArea - calc.doorAndOpeningArea)
            calc.baseMoldingLength = max(0, calc.perimeter - walls.reduce(0) { $0 + $1.floorOpeningWidth })
            calc.crownMoldingLength = calc.perimeter
            calc.doorCount = openings.filter { $0.kind == .door }.count
            calc.windowCount = openings.filter { $0.kind == .window }.count
            calc.openingCount = openings.filter { $0.kind == .opening }.count
            return calc
        }

        for face in result.faces {
            calc.grossWallArea += face.grossArea
            calc.netWallArea += face.netArea
            calc.baseMoldingLength += max(0, face.length - face.floorOpeningWidth)
            calc.builtInBaseLength += face.builtInLength
            // Crown runs over a doorway but stops at an opening cut to the ceiling.
            calc.crownMoldingLength += face.length - face.openings
                .filter { $0.top >= face.height - 0.02 && $0.opening.kind == .opening }
                .reduce(0) { $0 + $1.width }
            for cut in face.openings {
                if cut.opening.kind == .window {
                    calc.windowArea += cut.area
                } else {
                    calc.doorAndOpeningArea += cut.area
                }
                guard cut.isCounted else { continue }
                switch cut.opening.kind {
                case .door: calc.doorCount += 1
                case .window: calc.windowCount += 1
                case .opening: calc.openingCount += 1
                }
            }
        }

        // Closets adjacent to this room (closet-type rooms sharing an edge).
        calc.closetCount = level.rooms.filter { other in
            guard other.id != room.id else { return false }
            guard other.type == .closet || other.type == .walkInCloset else { return false }
            return other.polygon.contains { GeometryOps.distanceToPolygonBoundary(room.polygon, $0) < 0.3 }
        }.count

        return calc
    }

    /// Computes quantities for every room on a level.
    public static func computeAll(level: LevelGeometry) -> [RoomCalculations] {
        level.rooms.map { compute(room: $0, in: level) }
    }
}

/// Project-level rollup for the summary screen and reports (spec §34).
public struct ProjectSummaryStats: Codable, Hashable, Sendable {
    public var totalLevels: Int = 0
    public var totalRooms: Int = 0
    public var totalFloorArea: Double = 0
    public var totalWallArea: Double = 0
    public var totalNetWallArea: Double = 0
    public var totalCeilingArea: Double = 0
    public var totalBaseboardLength: Double = 0
    public var totalCrownLength: Double = 0
    public var totalDoors: Int = 0
    public var totalWindows: Int = 0

    public init() {}

    public static func compute(levels: [LevelGeometry]) -> ProjectSummaryStats {
        var stats = ProjectSummaryStats()
        stats.totalLevels = levels.count
        for level in levels {
            stats.totalRooms += level.rooms.count
            for calc in RoomCalculations.computeAll(level: level) {
                stats.totalFloorArea += calc.floorArea
                stats.totalWallArea += calc.grossWallArea
                stats.totalNetWallArea += calc.netWallArea
                stats.totalCeilingArea += calc.ceilingArea
                stats.totalBaseboardLength += calc.baseMoldingLength
                stats.totalCrownLength += calc.crownMoldingLength
            }
            // Counted on the walls, not room by room: a door between two
            // rooms is one door to buy.
            let counts = OpeningCounts(level: level)
            stats.totalDoors += counts.doors
            stats.totalWindows += counts.windows
        }
        return stats
    }
}

/// Doors, windows and cased openings on a level, each counted once.
public struct OpeningCounts: Hashable, Sendable {
    public var doors = 0
    public var windows = 0
    public var openings = 0

    public init(level: LevelGeometry, phase: ConstructionPhase = .finished) {
        for wall in level.walls where phase.includes(wall.changeStatus) {
            for opening in wall.openings where phase.includes(opening.changeStatus) {
                switch opening.kind {
                case .door: doors += 1
                case .window: windows += 1
                case .opening: openings += 1
                }
            }
        }
    }
}
