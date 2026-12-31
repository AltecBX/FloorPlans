import Foundation

// MARK: - Scan bridging DTOs
//
// The iOS app converts RoomPlan's CapturedRoom/CapturedStructure into these
// plain value types (a mechanical, few-line mapping), and ALL conversion
// logic lives here where it is unit-testable without ARKit. RoomPlan is an
// input source — never the data architecture (spec §11).

public enum ScannedSurfaceKind: String, Codable, Sendable {
    case wall, door, window, opening, floor
}

/// A curved surface's arc, in the surface's local frame (RoomPlan's
/// `CapturedRoom.Surface.Curve`): centre on the local XZ plane, angles in
/// radians.
public struct ScannedCurveDTO: Codable, Hashable, Sendable {
    public var center: Vec2
    public var radius: Double
    public var startAngle: Double
    public var endAngle: Double

    public init(center: Vec2, radius: Double, startAngle: Double, endAngle: Double) {
        self.center = center
        self.radius = radius
        self.startAngle = startAngle
        self.endAngle = endAngle
    }
}

/// A planar surface from a scan, in world space (meters, +Y up).
public struct ScannedSurfaceDTO: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var kind: ScannedSurfaceKind
    /// Surface center in world space.
    public var center: Vec3
    /// World direction of the surface's local X axis (its width direction).
    public var xAxis: Vec3
    /// dimensions: width along xAxis, height along world Y.
    public var width: Double
    public var height: Double
    public var thickness: Double?
    /// Non-rectangular outline in world space when the scanner provides one.
    public var polygonCorners: [Vec3]
    /// 0 = low, 1 = medium, 2 = high.
    public var confidenceLevel: Int
    /// Identifier of the wall hosting this door/window/opening.
    public var parentID: UUID?
    /// Doors only: whether the scanner saw the door open.
    public var isDoorOpen: Bool?
    /// Full local-to-world transform, 16 floats column-major, when bridged.
    public var transform: [Float]?
    /// The arc of a curved wall, when the scanner reported one.
    public var curve: ScannedCurveDTO?
    /// Story index the scanner assigned (0 = the first floor scanned).
    public var story: Int?

    public init(
        id: UUID = UUID(),
        kind: ScannedSurfaceKind,
        center: Vec3,
        xAxis: Vec3,
        width: Double,
        height: Double,
        thickness: Double? = nil,
        polygonCorners: [Vec3] = [],
        confidenceLevel: Int = 1,
        parentID: UUID? = nil,
        isDoorOpen: Bool? = nil,
        transform: [Float]? = nil,
        curve: ScannedCurveDTO? = nil,
        story: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.center = center
        self.xAxis = xAxis
        self.width = width
        self.height = height
        self.thickness = thickness
        self.polygonCorners = polygonCorners
        self.confidenceLevel = confidenceLevel
        self.parentID = parentID
        self.isDoorOpen = isDoorOpen
        self.transform = transform
        self.curve = curve
        self.story = story
    }

    public var captureConfidence: CaptureConfidence {
        switch confidenceLevel {
        case 2: return .high
        case 1: return .medium
        default: return .low
        }
    }
}

/// A recognized object (furniture, appliance, fixture) in world space.
public struct ScannedObjectDTO: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    /// RoomPlan category raw name, e.g. "bathtub", "refrigerator", "sofa".
    public var categoryName: String
    public var center: Vec3
    public var xAxis: Vec3
    /// Full extents: width (x), height (y), depth (z).
    public var dimensions: Vec3
    public var confidenceLevel: Int
    /// RoomPlan attribute names ("lShaped", "stool", …) when reported.
    public var attributes: [String]
    public var story: Int?
    /// Parent object/surface (a dishwasher's cabinet run, a chair's table).
    public var parentID: UUID?

    public init(
        id: UUID = UUID(),
        categoryName: String,
        center: Vec3,
        xAxis: Vec3,
        dimensions: Vec3,
        confidenceLevel: Int = 1,
        attributes: [String] = [],
        story: Int? = nil,
        parentID: UUID? = nil
    ) {
        self.id = id
        self.categoryName = categoryName
        self.center = center
        self.xAxis = xAxis
        self.dimensions = dimensions
        self.confidenceLevel = confidenceLevel
        self.attributes = attributes
        self.story = story
        self.parentID = parentID
    }
}

/// RoomPlan's own idea of a room inside a capture (`CapturedRoom.Section`):
/// a label with the point it applies to. A continuous walk yields several.
public struct ScannedSectionDTO: Codable, Hashable, Sendable {
    public var label: String
    public var center: Vec3
    public var story: Int

    public init(label: String, center: Vec3, story: Int = 0) {
        self.label = label
        self.center = center
        self.story = story
    }
}

/// One captured room: surfaces + objects, in a shared world space.
public struct ScannedRoomDTO: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var suggestedName: String?
    public var suggestedType: String?
    public var surfaces: [ScannedSurfaceDTO]
    public var objects: [ScannedObjectDTO]
    public var capturedAt: Date
    public var sections: [ScannedSectionDTO]

    public init(
        id: UUID = UUID(),
        suggestedName: String? = nil,
        suggestedType: String? = nil,
        surfaces: [ScannedSurfaceDTO] = [],
        objects: [ScannedObjectDTO] = [],
        capturedAt: Date = Date(),
        sections: [ScannedSectionDTO] = []
    ) {
        self.id = id
        self.suggestedName = suggestedName
        self.suggestedType = suggestedType
        self.surfaces = surfaces
        self.objects = objects
        self.capturedAt = capturedAt
        self.sections = sections
    }
}

/// A room-type hint at a plan point, from a scanner section.
public struct RoomSectionHint: Codable, Hashable, Sendable {
    public var type: RoomType
    public var center: Vec2
    public var story: Int

    public init(type: RoomType, center: Vec2, story: Int = 0) {
        self.type = type
        self.center = center
        self.story = story
    }
}

// MARK: - Conversion

public enum ScanConversion {

    /// Maps a RoomPlan object category raw name to a fixture category.
    public static func fixtureCategory(forObjectNamed name: String) -> FixtureCategory {
        switch name.lowercased() {
        case "bathtub": return .bathtub
        case "toilet": return .toilet
        case "sink": return .sink
        case "shower": return .shower
        case "refrigerator": return .refrigerator
        case "stove": return .stove
        case "oven": return .oven
        case "dishwasher": return .dishwasher
        case "washerdryer": return .washerDryer
        case "fireplace": return .fireplace
        case "stairs": return .stairs
        case "bed": return .bed
        case "sofa": return .sofa
        case "chair": return .chair
        case "table": return .table
        case "storage": return .storage
        case "television": return .television
        default: return .custom
        }
    }

    public static func roomType(forSuggestion suggestion: String?) -> RoomType {
        guard let s = suggestion?.lowercased() else { return .other }
        if s.contains("living") { return .livingRoom }
        if s.contains("dining") { return .diningRoom }
        if s.contains("kitchen") { return .kitchen }
        if s.contains("bath") { return .bathroom }
        if s.contains("bed") { return .bedroom }
        if s.contains("office") { return .office }
        if s.contains("laundry") { return .laundry }
        if s.contains("closet") { return .closet }
        if s.contains("hall") { return .hallway }
        if s.contains("garage") { return .garage }
        if s.contains("stair") { return .stairHall }
        return .other
    }

    /// Automatic room classification from what the scanner recognized inside
    /// the room. Used when neither the user nor the scanner supplied a label,
    /// so every room still arrives named on the plan (CubiCasa-style).
    /// - Parameters:
    ///   - doorwayCount: how many doors and cased openings lead into the
    ///     space. A room you walk *through* is circulation, not storage —
    ///     the one thing that separates a small hallway from a closet, since
    ///     neither has any fixtures and both are small.
    ///   - narrowness: long side ÷ short side, when known. A corridor is
    ///     much longer than it is wide.
    public static func inferRoomType(
        objectNames: [String],
        floorArea: Double? = nil,
        doorwayCount: Int? = nil,
        narrowness: Double? = nil
    ) -> RoomType? {
        let names = Set(objectNames.map { $0.lowercased() })
        // Wet rooms first — their fixtures are unambiguous.
        if names.contains("toilet") || names.contains("bathtub") || names.contains("shower") {
            if let area = floorArea, area < 3.0, !names.contains("bathtub"), !names.contains("shower") {
                return .powderRoom
            }
            return .bathroom
        }
        if names.contains("stove") || names.contains("oven") || names.contains("dishwasher")
            || names.contains("refrigerator") {
            return .kitchen
        }
        if names.contains("washerdryer") { return .laundry }
        if names.contains("bed") { return .bedroom }
        if names.contains("sofa") { return .livingRoom }
        if names.contains("fireplace") || names.contains("television") { return .livingRoom }
        if names.contains("table") && names.contains("chair") { return .diningRoom }
        if names.contains("stairs") { return .stairHall }

        // Nothing recognisable inside: the shape and the ways in decide.
        // A closet is entered through one doorway and shut. A hallway is
        // walked through, so it has another way out, and it is long for its
        // width. Neither has fixtures and both can be small, which is why
        // area alone used to call every little hallway a closet.
        if names.isEmpty || names == ["storage"] {
            let corridorShaped = (narrowness ?? 1) >= 2.5
            if corridorShaped, doorwayCount == nil || (doorwayCount ?? 0) >= 2 {
                return .hallway
            }
            if let area = floorArea, area < 4.0 {
                if let doorwayCount, doorwayCount >= 2 { return .hallway }
                return .closet
            }
        }
        return nil
    }

    /// Combines fixture inference with the scanner's section label. A wet room
    /// or kitchen is decided by its fixtures — a toilet is not a guess — while
    /// living, dining and bedroom labels from the scanner beat weak fixture
    /// evidence (a single chair proves nothing).
    static func resolvedRoomType(fixture: RoomType?, hint: RoomType?) -> RoomType {
        switch fixture {
        case .bathroom?, .powderRoom?, .kitchen?, .laundry?:
            return fixture!
        default:
            break
        }
        if let hint, hint != .other { return hint }
        return fixture ?? .other
    }

    /// Next available auto name for a room type: "Bedroom", "Bedroom 2", ….
    public static func autoName(for type: RoomType, avoiding existing: Set<String>) -> String {
        let base = type == .other ? "Room" : type.displayName
        if !existing.contains(base) { return base }
        var n = 2
        while existing.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// Result of converting one or more scanned rooms into canonical geometry.
    public struct ConversionResult: Sendable {
        public var rooms: [RoomShape] = []
        public var walls: [Wall] = []
        public var fixtures: [FixtureItem] = []
        /// Non-fatal notes about what could not be converted cleanly.
        public var warnings: [String] = []
        /// Scanner section labels, used to type the rooms recovered by
        /// `splitIntoRooms`.
        public var sectionHints: [RoomSectionHint] = []
        /// The notes worth showing the owner, with where to look. `merge`
        /// stores them on the level.
        public var issues: [ScanWarning] = []

        public init(rooms: [RoomShape] = [], walls: [Wall] = [], fixtures: [FixtureItem] = [],
                    warnings: [String] = [], sectionHints: [RoomSectionHint] = [], issues: [ScanWarning] = []) {
            self.rooms = rooms
            self.walls = walls
            self.fixtures = fixtures
            self.warnings = warnings
            self.sectionHints = sectionHints
            self.issues = issues
        }

        mutating func report(_ issue: ScanWarning) {
            issues.append(issue)
            warnings.append(issue.message)
        }
    }

    /// Converts scanned rooms (single scan or a merged multiroom structure)
    /// into canonical walls, rooms and fixtures in plan coordinates.
    ///
    /// Walls duplicated across rooms (shared partitions captured once per
    /// room) are deduplicated; both rooms then reference the surviving wall.
    public static func convert(rooms scannedRooms: [ScannedRoomDTO]) -> ConversionResult {
        var result = ConversionResult()
        let formatter = UnitFormatter()

        for scanned in scannedRooms {
            if scanned.splitByStory().count > 1 {
                // `LevelAssignment.groupByFloor` separates these before they
                // get here; converted directly there is only one plan to use.
                result.report(ScanWarning(
                    kind: .multipleStories,
                    message: "\(scanned.suggestedName ?? "A capture") covers more than one story and was drawn on one level.",
                    scanID: scanned.id))
            }
            let wallSurfaces = scanned.surfaces.filter { $0.kind == .wall }
            let floorSurfaces = scanned.surfaces.filter { $0.kind == .floor }
            let openingSurfaces = scanned.surfaces.filter {
                $0.kind == .door || $0.kind == .window || $0.kind == .opening
            }

            // Floor elevation: bottom of the walls (world Y).
            let floorY: Double = {
                if let f = floorSurfaces.first { return f.center.y }
                let bottoms = wallSurfaces.map { $0.center.y - $0.height / 2 }
                return bottoms.min() ?? 0
            }()

            // Convert walls. A curved wall becomes a chain of segments that
            // follow its arc; its openings attach to the nearest segment.
            var roomWalls: [Wall] = []
            var segmentsBySurface: [UUID: [UUID]] = [:]
            let floorOutline = floorSurfaces.first.map { $0.polygonCorners.map(\.planProjection) } ?? []
            for surface in wallSurfaces {
                guard surface.width > 0.02 else { continue }
                let axisPlan = planDirection(surface.xAxis)
                guard axisPlan.length > 0.5 else {
                    result.warnings.append("Skipped a wall with a vertical width axis.")
                    continue
                }
                let thickness = surface.thickness ?? 0.1143
                let thicknessSource: ThicknessSource = surface.thickness == nil ? .assumed : .measured

                if surface.curve != nil {
                    // A door in the curve is flat: the wall gets a straight
                    // piece as wide as the door, not the door a trim to fit.
                    let inCurve = openingSurfaces.filter { opening in
                        opening.parentID == surface.id
                            || !wallSurfaces.contains { $0.id == opening.parentID }
                    }.map { (center: $0.center.planProjection, width: $0.width) }
                    if let arc = curvedWallSegments(surface, floorOutline: floorOutline, openings: inCurve) {
                        var ids: [UUID] = []
                        for (index, segment) in arc.enumerated() {
                            let wall = Wall(
                                id: index == 0 ? surface.id : UUID(),
                                start: segment.start,
                                end: segment.end,
                                height: max(surface.height, 0.1),
                                thickness: thickness,
                                openings: [],
                                changeStatus: .existing,
                                source: .lidarScanned,
                                confidence: surface.captureConfidence,
                                sourceScanID: scanned.id,
                                thicknessSource: thicknessSource,
                                scannedFaces: [ScannedFace(
                                    surfaceID: surface.id, scanID: scanned.id, start: segment.start, end: segment.end,
                                    height: max(surface.height, 0.1), confidence: surface.captureConfidence)])
                            roomWalls.append(wall)
                            ids.append(wall.id)
                        }
                        segmentsBySurface[surface.id] = ids
                        continue
                    }
                    result.warnings.append("A curved wall could not be traced from the scanner's arc and was drawn straight.")
                }

                let centerPlan = surface.center.planProjection
                let half = axisPlan * (surface.width / 2)
                let height = max(surface.height, 0.1)
                let area = profileArea(of: surface)
                if let area {
                    result.report(ScanWarning(
                        kind: .nonRectangularWall,
                        message: "A wall is not a rectangle: \(formatter.length(height)) at its tallest, "
                            + "covering \(formatter.area(area)) of \(formatter.area(surface.width * height)). "
                            + "The plan shows the tallest height.",
                        scanID: scanned.id, elementID: surface.id, location: centerPlan, area: area))
                }
                let wall = Wall(
                    id: surface.id,
                    start: centerPlan - half,
                    end: centerPlan + half,
                    height: height,
                    thickness: thickness,
                    openings: [],
                    changeStatus: .existing,
                    source: .lidarScanned,
                    confidence: surface.captureConfidence,
                    sourceScanID: scanned.id,
                    thicknessSource: thicknessSource,
                    scannedFaces: [ScannedFace(
                        surfaceID: surface.id, scanID: scanned.id, start: centerPlan - half, end: centerPlan + half,
                        height: height, area: area, confidence: surface.captureConfidence)]
                )
                roomWalls.append(wall)
            }

            // Attach doors/windows/openings to their host walls.
            for surface in openingSurfaces {
                let kind: OpeningKind = {
                    switch surface.kind {
                    case .door: return .door
                    case .window: return .window
                    default: return .opening
                    }
                }()

                // Host wall: explicit parent first (nearest segment when the
                // parent was a curve), else nearest wall line.
                var hostIndex: Int? = nil
                let openingPlanCenter = surface.center.planProjection
                if let parentID = surface.parentID {
                    if let segmentIDs = segmentsBySurface[parentID] {
                        var bestDist = Double.greatestFiniteMagnitude
                        for (i, wall) in roomWalls.enumerated() where segmentIDs.contains(wall.id) {
                            let d = GeometryOps.distanceToSegment(openingPlanCenter, wall.start, wall.end)
                            if d < bestDist {
                                bestDist = d
                                hostIndex = i
                            }
                        }
                    } else {
                        hostIndex = roomWalls.firstIndex { $0.id == parentID }
                    }
                }
                if hostIndex == nil {
                    var bestDist = 0.5
                    for (i, wall) in roomWalls.enumerated() {
                        let d = GeometryOps.distanceToSegment(openingPlanCenter, wall.start, wall.end)
                        if d < bestDist {
                            bestDist = d
                            hostIndex = i
                        }
                    }
                }
                guard let host = hostIndex else {
                    result.warnings.append("A \(kind.displayName.lowercased()) could not be matched to a wall.")
                    continue
                }

                let wall = roomWalls[host]
                let along = (openingPlanCenter - wall.start).dot(wall.direction)
                // A door reaches the floor. An opening may be a doorway or a
                // pass-through over a counter; a few inches is the scanner's
                // idea of the floor, more than that is a sill.
                let bottom = max(0, (surface.center.y - surface.height / 2) - floorY)
                let sill: Double
                switch kind {
                case .door: sill = 0
                case .window: sill = bottom
                case .opening: sill = bottom < 0.10 ? 0 : bottom
                }
                let opening = WallOpening(
                    id: surface.id,
                    kind: kind,
                    centerOffset: WallAssembly.center(along, width: surface.width, in: wall.length),
                    width: surface.width,
                    height: surface.height,
                    sillHeight: sill,
                    // A scan sees the hole, never the hinges: leaving this nil
                    // lets the plan derive the swing from the rooms around the
                    // door, and a hand-set swing in the editor overrides it.
                    swing: nil,
                    changeStatus: .existing,
                    source: .lidarScanned,
                    confidence: surface.captureConfidence,
                    isOpenAtCapture: kind == .door ? surface.isDoorOpen : nil
                )
                roomWalls[host].openings.append(opening)
                roomWalls[host].openings.sort { $0.centerOffset < $1.centerOffset }
            }

            // Room polygon: floor outline when available, else the wall loop.
            var polygon: [Vec2] = []
            if let floor = floorSurfaces.first, floor.polygonCorners.count >= 3 {
                polygon = GeometryOps.counterClockwise(
                    GeometryOps.simplified(floor.polygonCorners.map(\.planProjection))
                )
            }
            if polygon.count < 3 {
                polygon = GeometryCleaner.loopPolygon(from: roomWalls, tolerance: 0.35) ?? []
            }
            if polygon.count < 3, !roomWalls.isEmpty {
                result.report(ScanWarning(
                    kind: .boundaryNotClosed,
                    message: "Room boundary for \(scanned.suggestedName ?? "a scanned room") did not close; review in the editor.",
                    scanID: scanned.id, location: roomWalls[0].midpoint))
            }

            // Ceiling height from wall heights (median resists outliers).
            let heights = roomWalls.map(\.height).sorted()
            let ceiling = heights.isEmpty ? nil : heights[heights.count / 2]

            // Room classification: the scanner's section nearest the room's
            // centre first, then its overall label, then inference from the
            // fixtures found inside the room.
            var type = roomType(forSuggestion: scanned.suggestedType)
            if polygon.count >= 3, !scanned.sections.isEmpty {
                let centroid = GeometryOps.centroid(polygon)
                if let nearest = scanned.sections.min(by: {
                    $0.center.planProjection.distance(to: centroid) < $1.center.planProjection.distance(to: centroid)
                }) {
                    let sectionType = roomType(forSuggestion: nearest.label)
                    if sectionType != .other { type = sectionType }
                }
            }
            result.sectionHints.append(contentsOf: scanned.sections.map {
                RoomSectionHint(type: roomType(forSuggestion: $0.label),
                                center: $0.center.planProjection, story: $0.story)
            })
            if type == .other {
                let floorArea = polygon.count >= 3 ? GeometryOps.area(polygon) : nil
                let doorways = roomWalls.reduce(0) { $0 + $1.openings.filter { $0.kind != .window }.count }
                let extents = polygon.count >= 3 ? GeometryOps.orientedExtents(polygon) : nil
                type = inferRoomType(
                    objectNames: scanned.objects.map(\.categoryName),
                    floorArea: floorArea,
                    doorwayCount: doorways,
                    narrowness: extents.map { $0.depth > 1e-6 ? $0.width / $0.depth : 1 }
                ) ?? .other
            }

            let room = RoomShape(
                id: scanned.id,
                // Empty name = auto-name during merge, once the level's
                // existing room names are known ("Bedroom 2", "Bathroom"…).
                name: scanned.suggestedName ?? "",
                type: type,
                polygon: polygon,
                ceilingHeight: ceiling,
                ceilingHeightSource: .lidarScanned,
                wallIDs: roomWalls.map(\.id),
                sourceScanID: scanned.id,
                changeStatus: .existing
            )
            result.rooms.append(room)
            result.walls.append(contentsOf: roomWalls)

            // Objects → fixtures. "Storage" is read from its measured box:
            // counter-height and counter-deep is a base cabinet, wall-hung
            // is an upper, anything else stays storage. `floorY` is the
            // room's floor height found above.
            for object in scanned.objects {
                let axisPlan = planDirection(object.xAxis)
                let rotation = axisPlan.length > 0.5 ? axisPlan.angle : 0
                let category = object.categoryName.lowercased() == "storage"
                    ? FixtureCleanup.storageCategory(object, floorY: floorY)
                    : fixtureCategory(forObjectNamed: object.categoryName)
                let fixture = FixtureItem(
                    id: object.id,
                    category: category,
                    label: nil,
                    center: object.center.planProjection,
                    size: Vec2(max(object.dimensions.x, 0.05), max(object.dimensions.z, 0.05)),
                    rotation: rotation,
                    height: object.dimensions.y,
                    roomID: polygon.count >= 3 && GeometryOps.polygonContains(polygon, object.center.planProjection)
                        ? room.id : nil,
                    changeStatus: .existing,
                    source: .lidarScanned,
                    confidence: object.confidenceLevel >= 2 ? .high : (object.confidenceLevel == 1 ? .medium : .low),
                    // Where the box's underside was found, so an upper cabinet
                    // or a wall TV is drawn at its height in 3D.
                    elevation: max(0, object.center.y - object.dimensions.y / 2 - floorY)
                )
                result.fixtures.append(fixture)
            }
        }

        // Faces → walls: partitions seen from both sides become one centerline
        // with a measured thickness; lone faces are offset outward with an
        // assumed one (`WallAssembly`).
        let assembled = WallAssembly.assemble(walls: result.walls, rooms: result.rooms)
        result.walls = assembled.walls
        for r in result.rooms.indices {
            result.rooms[r].wallIDs = assembled.current(result.rooms[r].wallIDs)
        }
        for wall in result.walls {
            for opening in wall.openings where opening.width > wall.length + 0.01 {
                result.report(ScanWarning(
                    kind: .openingWiderThanWall,
                    message: "A \(opening.kind.displayName.lowercased()) was measured \(formatter.length(opening.width)) wide "
                        + "in a piece of wall only \(formatter.length(wall.length)) long. Check both.",
                    scanID: wall.sourceScanID, elementID: opening.id, location: wall.midpoint))
            }
        }
        return result
    }

    // MARK: - Internals

    /// Area of a wall whose scanned outline is not a rectangle, nil when it
    /// is one. Measured from the foot of the wall up to its top edge, so a
    /// doorway notched out of the outline is not taken off here as well as
    /// with the openings.
    static func profileArea(of surface: ScannedSurfaceDTO) -> Double? {
        let axis = surface.xAxis.normalized
        let corners = surface.polygonCorners.map { ($0 - surface.center).dot(axis) }
        let heights = surface.polygonCorners.map(\.y)
        guard corners.count >= 3, let foot = heights.min() else { return nil }
        let stops = corners.sorted()
        var area = 0.0
        for (from, to) in zip(stops, stops.dropFirst()) where to - from > 1e-9 {
            let x = (from + to) / 2
            var top = foot
            for i in corners.indices {
                let j = (i + 1) % corners.count
                let lo = min(corners[i], corners[j]), hi = max(corners[i], corners[j])
                guard hi - lo > 1e-9, x >= lo, x <= hi else { continue }
                let t = (x - corners[i]) / (corners[j] - corners[i])
                top = max(top, heights[i] + (heights[j] - heights[i]) * t)
            }
            area += (top - foot) * (to - from)
        }
        let rectangle = surface.width * max(surface.height, 0.1)
        return area > 0 && area < rectangle * 0.97 ? area : nil
    }

    /// Projects a world direction onto the plan plane (drops Y, flips Z).
    static func planDirection(_ v: Vec3) -> Vec2 {
        Vec2(v.x, -v.z).normalized
    }

    public struct ArcSegment: Hashable, Sendable {
        public var start: Vec2
        public var end: Vec2
    }

    /// Traces a curved wall's arc into plan segments about `segmentLength`
    /// long, or nil when the arc cannot be reconciled with the surface.
    ///
    /// RoomPlan gives the arc's centre on the surface's local XZ plane with
    /// start and end angles; the surface transform maps that to the world.
    /// Two checks guard against a misread convention: the arc's ends must
    /// land near the ends of the surface's own chord, and when the scanner's
    /// floor outline is available it decides which way the wall bulges (the
    /// mirrored arc has the same ends, so the ends alone cannot tell).
    ///
    /// Each opening in the curve gets one straight segment as wide as it is;
    /// the segments between follow the arc.
    static func curvedWallSegments(
        _ surface: ScannedSurfaceDTO,
        floorOutline: [Vec2],
        segmentLength: Double = 0.4,
        openings: [(center: Vec2, width: Double)] = []
    ) -> [ArcSegment]? {
        guard let curve = surface.curve, let t = surface.transform, t.count == 16,
              curve.radius > 0.05 else { return nil }
        let sweep = curve.endAngle - curve.startAngle
        guard abs(sweep) > 0.02 else { return nil }

        func world(_ local: Vec3) -> Vec3 {
            Vec3(
                Double(t[0]) * local.x + Double(t[4]) * local.y + Double(t[8]) * local.z + Double(t[12]),
                Double(t[1]) * local.x + Double(t[5]) * local.y + Double(t[9]) * local.z + Double(t[13]),
                Double(t[2]) * local.x + Double(t[6]) * local.y + Double(t[10]) * local.z + Double(t[14]))
        }
        /// The arc in plan, from 0 at its start to 1 at its end.
        func onArc(_ t: Double) -> Vec2 {
            let angle = curve.startAngle + sweep * t
            return world(Vec3(curve.center.x + curve.radius * cos(angle), 0,
                              curve.center.y + curve.radius * sin(angle))).planProjection
        }

        // The arc's ends must be the chord's ends.
        let axisPlan = planDirection(surface.xAxis)
        let centerPlan = surface.center.planProjection
        let half = axisPlan * (surface.width / 2)
        let chordA = centerPlan - half
        let chordB = centerPlan + half
        let tolerance = max(0.5, surface.width * 0.3)
        let first = onArc(0)
        let last = onArc(1)
        let forward = first.distance(to: chordA) <= tolerance && last.distance(to: chordB) <= tolerance
        let backward = first.distance(to: chordB) <= tolerance && last.distance(to: chordA) <= tolerance
        guard forward || backward else { return nil }

        // Bulge direction from the floor outline when there is one.
        let chordDir = (chordB - chordA).normalized
        var isMirrored = false
        if floorOutline.count >= 6 {
            let mid = onArc(0.5)
            let mirrored = mirror(mid, acrossLineThrough: chordA, direction: chordDir)
            let asIs = GeometryOps.distanceToPolygonBoundary(floorOutline, mid)
            let flipped = GeometryOps.distanceToPolygonBoundary(floorOutline, mirrored)
            isMirrored = flipped + 0.05 < asIs
        }
        func point(_ t: Double) -> Vec2 {
            isMirrored ? mirror(onArc(t), acrossLineThrough: chordA, direction: chordDir) : onArc(t)
        }

        // Straight pieces for the openings, in order, none over another.
        let arcLength = abs(sweep) * curve.radius
        var flats: [(from: Double, to: Double)] = []
        for opening in openings {
            let samples = (0...200).map { Double($0) / 200 }
            guard let middle = samples.min(by: {
                point($0).distance(to: opening.center) < point($1).distance(to: opening.center)
            }), point(middle).distance(to: opening.center) <= 0.5 else { continue }
            let half = asin(min(1, (opening.width / 2 + 0.01) / curve.radius)) / abs(sweep)
            // Slid along, not cut short, when it is close to an end.
            let from = max(0, min(middle - half, 1 - 2 * half))
            flats.append((from, min(1, from + 2 * half)))
        }
        flats.sort { $0.from < $1.from }
        for i in flats.indices.dropFirst() where flats[i].from < flats[i - 1].to {
            let shared = (flats[i].from + flats[i - 1].to) / 2
            flats[i - 1].to = shared
            flats[i].from = shared
        }

        var points = [point(0)]
        func follow(from: Double, to: Double) {
            guard to - from > 1e-6 else { return }
            let count = max(flats.isEmpty ? 2 : 1, min(32, Int((arcLength * (to - from) / segmentLength).rounded(.up))))
            for i in 1...count { points.append(point(from + (to - from) * Double(i) / Double(count))) }
        }
        var reached = 0.0
        for flat in flats {
            follow(from: reached, to: flat.from)
            points.append(point(flat.to))
            reached = flat.to
        }
        follow(from: reached, to: 1)
        return zip(points, points.dropFirst()).map { ArcSegment(start: $0, end: $1) }
    }

    static func mirror(_ p: Vec2, acrossLineThrough a: Vec2, direction: Vec2) -> Vec2 {
        let d = p - a
        let along = d.dot(direction)
        let perpendicular = d - direction * along
        return p - perpendicular * 2
    }

    /// Removes duplicate walls that occupy the same span (partitions captured
    /// from both sides). The higher-confidence wall survives; openings from
    /// both are merged onto it and room references are rewritten.
    static func dedupeSharedWalls(_ input: ConversionResult) -> ConversionResult {
        var result = input
        var removed: [UUID: UUID] = [:] // removed wall ID -> surviving wall ID
        var walls = result.walls

        var i = 0
        while i < walls.count {
            var j = i + 1
            while j < walls.count {
                let a = walls[i]
                let b = walls[j]
                let sameSpan =
                    (a.start.distance(to: b.start) < 0.15 && a.end.distance(to: b.end) < 0.15) ||
                    (a.start.distance(to: b.end) < 0.15 && a.end.distance(to: b.start) < 0.15)
                if sameSpan {
                    // Keep the higher-confidence wall; merge openings.
                    let keepFirst = confidenceRank(a.confidence) >= confidenceRank(b.confidence)
                    let keep = keepFirst ? i : j
                    let drop = keepFirst ? j : i
                    var survivor = walls[keep]
                    let dropped = walls[drop]
                    for opening in dropped.openings {
                        let world = dropped.point(atOffset: opening.centerOffset)
                        let along = (world - survivor.start).dot(survivor.direction)
                        let overlapsExisting = survivor.openings.contains { existing in
                            abs(existing.centerOffset - along) < max(existing.width, opening.width) / 2
                        }
                        if !overlapsExisting {
                            var moved = opening
                            moved.centerOffset = min(max(along, moved.width / 2), max(moved.width / 2, survivor.length - moved.width / 2))
                            survivor.openings.append(moved)
                        }
                    }
                    survivor.openings.sort { $0.centerOffset < $1.centerOffset }
                    removed[dropped.id] = survivor.id
                    walls[keep] = survivor
                    walls.remove(at: drop)
                    if drop == i { i -= 1; break } else { continue }
                }
                j += 1
            }
            i += 1
        }

        // Rewrite room wall references to survivors.
        for r in result.rooms.indices {
            result.rooms[r].wallIDs = result.rooms[r].wallIDs.map { removed[$0] ?? $0 }
        }
        result.walls = walls
        return result
    }

    private static func confidenceRank(_ c: CaptureConfidence) -> Int {
        switch c {
        case .low: return 0
        case .medium: return 1
        case .high: return 2
        }
    }
}
