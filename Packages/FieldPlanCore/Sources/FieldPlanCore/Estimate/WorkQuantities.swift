import Foundation

/// A quantity and the sentence that explains it.
public struct WorkQuantity: Hashable, Sendable {
    /// In the work's own unit (sq ft, LF, each…).
    public var value: Double
    public var how: String

    public init(_ value: Double, _ how: String) {
        self.value = value
        self.how = how
    }
}

/// Reads quantities off the plan, one room and one kind of work at a time.
public struct RoomMeasure: Sendable {

    public static let backsplashHeight = 0.4572   // 18"
    public static let countertopDepth = 0.6477    // 25 1/2"
    public static let surroundHeight = 2.1336     // 7'-0" off the floor
    static let plumbing: Set<FixtureCategory> = [.toilet, .sink, .vanity, .bathtub, .shower]

    public let room: RoomShape
    let now: RoomCalculations
    let done: RoomCalculations
    let nowFaces: [RoomFace]
    let doneFaces: [RoomFace]
    let fixtures: [FixtureItem]

    public init(room: RoomShape, in level: LevelGeometry) {
        self.room = room
        now = RoomCalculations.compute(room: room, in: level, phase: .existing)
        done = RoomCalculations.compute(room: room, in: level, phase: .finished)
        nowFaces = RoomFaces.compute(room: room, in: level, phase: .existing).faces
        doneFaces = RoomFaces.compute(room: room, in: level, phase: .finished).faces
        fixtures = level.fixtures.filter {
            $0.roomID == room.id || ($0.roomID == nil && room.polygon.count >= 3
                && GeometryOps.polygonContains(room.polygon, $0.center))
        }
    }

    private func sf(_ squareMeters: Double) -> Double { squareMeters / UnitConstants.squareMetersPerSquareFoot }
    private func lf(_ meters: Double) -> Double { meters / UnitConstants.metersPerFoot }
    private func text(_ value: Double) -> String { value.formatted0 }

    /// Fixtures coming out. A plan that marks changes is taken at its word;
    /// one that marks none is a gut, so everything there comes out.
    private func leaving(_ categories: Set<FixtureCategory>) -> [FixtureItem] {
        let these = fixtures.filter { categories.contains($0.category) }
        if these.contains(where: { $0.changeStatus != .existing }) {
            return these.filter { $0.changeStatus == .demolish }
        }
        return these
    }

    /// Fixtures going in, by the same rule.
    private func arriving(_ categories: Set<FixtureCategory>) -> [FixtureItem] {
        let these = fixtures.filter { categories.contains($0.category) }
        if these.contains(where: { $0.changeStatus != .existing }) {
            return these.filter { $0.changeStatus == .new }
        }
        return these
    }

    private func run(_ items: [FixtureItem]) -> Double {
        items.reduce(0) { $0 + max($1.size.x, $1.size.y) }
    }

    private func count(_ category: Set<FixtureCategory>, _ noun: String) -> WorkQuantity? {
        let n = arriving(category).count
        return n == 0 ? nil : WorkQuantity(Double(n), "\(n) \(noun) on the plan")
    }

    /// Nil when the room has nothing of that kind to do.
    public func quantity(of kind: WorkKind) -> WorkQuantity? {
        let result = raw(kind)
        guard let result, result.value > 0.05 else { return nil }
        return result
    }

    private func raw(_ kind: WorkKind) -> WorkQuantity? {
        switch kind {
        case .demoFlooring, .levelFloor, .refinishFloor:
            return WorkQuantity(sf(now.floorArea), "Floor area of the room")
        case .underlayment, .installFlooring:
            return WorkQuantity(sf(done.floorArea), "Floor area of the room")
        case .tileFloor:
            let tubs = arriving([.bathtub])
            let hidden = tubs.reduce(0) { $0 + $1.size.x * $1.size.y }
            let note = tubs.isEmpty ? "Floor area of the room" : "Floor area less \(text(sf(hidden))) sq ft under the tub"
            return WorkQuantity(sf(max(0, done.floorArea - hidden)), note)
        case .demoWallFinish:
            return WorkQuantity(sf(now.netWallArea), "Wall faces, doors and windows taken out")
        case .demoCeiling:
            return WorkQuantity(sf(now.ceilingArea), "Ceiling area")
        case .demoTrim:
            return WorkQuantity(lf(max(0, now.baseMoldingLength - now.builtInBaseLength)), "Walls less doorways and cabinets")
        case .demoCabinets:
            let items = leaving([.cabinetBase, .cabinetUpper, .island])
            return WorkQuantity(lf(run(items)), "Length of \(items.count) cabinet run\(items.count == 1 ? "" : "s"), base and upper")
        case .demoFixtures:
            let items = leaving(Self.plumbing)
            return WorkQuantity(Double(items.count), items.map(\.displayName).joined(separator: ", "))
        case .installToilet: return count([.toilet], "toilet")
        case .installSink:
            let n = sinkCount
            return WorkQuantity(Double(n), "\(n) sink or vanity on the plan")
        case .installTub: return count([.bathtub], "tub")
        case .installShower: return count([.shower], "shower")
        case .outlets:
            let wall = lf(max(0, done.baseMoldingLength - done.builtInBaseLength))
            let outlets = max(1, Int((wall / 12).rounded(.up)))
            let switches = max(1, done.doorCount + done.openingCount)
            return WorkQuantity(Double(outlets + switches),
                                "\(outlets) outlet\(outlets == 1 ? "" : "s") at one per 12 ft of wall, \(switches) switch\(switches == 1 ? "" : "es") at the doorways")
        case .lights:
            return WorkQuantity((sf(done.floorArea) / 25).rounded(.up), "One per 25 sq ft of ceiling")
        case .drywallWalls:
            return WorkQuantity(sf(done.netWallArea), "Wall faces, doors and windows taken out")
        case .drywallCeiling, .paintCeiling:
            return WorkQuantity(sf(done.ceilingArea), "Ceiling area")
        case .skimCoat:
            return WorkQuantity(sf(done.netWallArea + done.ceilingArea), "Walls and ceiling")
        case .tileSurround:
            guard let area = surroundArea else { return nil }
            return WorkQuantity(sf(area), "Back and two ends of the tub or shower, to 7 ft")
        case .tileWalls:
            return WorkQuantity(sf(doneFaces.reduce(0) { $0 + $1.netArea(upTo: Self.surroundHeight) }), "All walls to 7 ft, doors and windows taken out")
        case .tileWainscot:
            return WorkQuantity(sf(doneFaces.reduce(0) { $0 + $1.netArea(upTo: ContractorQuantities.defaultWainscotHeight) }), "All walls to 4 ft, doors and windows taken out")
        case .waterproofing:
            let pans = arriving([.shower]).reduce(0) { $0 + $1.size.x * $1.size.y }
            guard let area = surroundArea else { return nil }
            return WorkQuantity(sf(area + pans), pans > 0 ? "Tub and shower walls plus the shower floor" : "Tub walls")
        case .backsplash:
            return WorkQuantity(sf(run(staying([.cabinetBase])) * Self.backsplashHeight), "Base cabinet run × 18 in")
        case .baseCabinets:
            return WorkQuantity(lf(run(arriving([.cabinetBase, .island]))), "Length of the base cabinet runs")
        case .upperCabinets:
            return WorkQuantity(lf(run(arriving([.cabinetUpper]))), "Length of the upper cabinet runs")
        case .countertops:
            let tops = run(staying([.cabinetBase])) * Self.countertopDepth
                + staying([.island]).reduce(0) { $0 + $1.size.x * $1.size.y }
            return WorkQuantity(sf(tops), "Base cabinet runs × 25½ in, plus any island")
        case .interiorDoor, .paintDoors:
            let n = ownedDoors
            return WorkQuantity(Double(n), "\(n) door\(n == 1 ? "" : "s"), each counted in one room only")
        case .windowReplacement:
            return WorkQuantity(Double(done.windowCount), "Windows in the room")
        case .baseboard:
            let hidden = lf(done.builtInBaseLength)
            let note = hidden < 0.5 ? "Walls less doorways" : "Walls less doorways and \(text(hidden)) LF behind cabinets or fixtures"
            return WorkQuantity(lf(max(0, done.baseMoldingLength - done.builtInBaseLength)), note)
        case .paintTrim:
            return WorkQuantity(lf(max(0, done.baseMoldingLength - done.builtInBaseLength)), "Baseboard length")
        case .crown:
            return WorkQuantity(lf(done.crownMoldingLength), "Length of the walls at the ceiling")
        case .paintWalls:
            var area = done.netWallArea
            var note = "Wall faces, doors and windows taken out"
            if let tiled = surroundArea, room.type.isBath {
                area = max(0, area - tiled)
                note += ", less the tub or shower walls"
            }
            return WorkQuantity(sf(area), note)
        default:
            return nil
        }
    }

    /// Everything of a kind in the finished room.
    private func staying(_ categories: Set<FixtureCategory>) -> [FixtureItem] {
        fixtures.filter { categories.contains($0.category) && $0.changeStatus != .demolish }
    }

    /// A vanity and the sink a scanner sees in it are one thing to install.
    private var sinkCount: Int {
        let vanities = arriving([.vanity])
        let loose = arriving([.sink]).filter { sink in
            !vanities.contains { GeometryOps.polygonContains($0.corners, sink.center) }
        }
        return vanities.count + loose.count
    }

    /// Back wall plus two ends of every tub or shower, to 7 ft. A tub's tile
    /// starts at its deck, which the 7 ft line more than covers in waste.
    private var surroundArea: Double? {
        let wet = staying([.bathtub, .shower])
        guard !wet.isEmpty else { return nil }
        return wet.reduce(0) { total, item in
            let long = max(item.size.x, item.size.y), short = min(item.size.x, item.size.y)
            return total + (long + 2 * short) * Self.surroundHeight
        }
    }

    /// Doors this room is charged for. A door between two rooms belongs to
    /// the one it swings into, so the job never pays for it twice.
    var ownedDoors: Int {
        doneFaces.reduce(0) { total, face in
            total + face.openings.filter { cut in
                cut.isCounted && cut.opening.kind == .door && ownerSide[cut.opening.id] == true
            }.count
        }
    }

    /// Filled by `WorkQuantities`, which sees both rooms of a door.
    var ownerSide: [UUID: Bool] = [:]
}

/// Quantities for a whole job: rooms, plan changes and job-wide work.
public enum WorkQuantities {

    /// Every room measured once, with shared doors settled between rooms.
    public static func measures(levels: [LevelGeometry]) -> [(level: LevelGeometry, measure: RoomMeasure)] {
        var result: [(level: LevelGeometry, measure: RoomMeasure)] = []
        for level in levels {
            var measures = level.rooms.map { RoomMeasure(room: $0, in: level) }
            var claimed: Set<UUID> = []
            // Bedrooms, baths and closets claim their doors before halls do.
            let circulation: Set<RoomType> = [.hallway, .foyer, .stairHall, .livingRoom]
            let order = measures.indices.sorted { a, b in
                let ca = circulation.contains(measures[a].room.type), cb = circulation.contains(measures[b].room.type)
                if ca != cb { return !ca }
                return measures[a].room.floorArea < measures[b].room.floorArea
            }
            for index in order {
                for cut in measures[index].doneFaces.flatMap(\.openings) where cut.isCounted && cut.opening.kind == .door {
                    if claimed.insert(cut.opening.id).inserted { measures[index].ownerSide[cut.opening.id] = true }
                }
            }
            result += measures.map { (level, $0) }
        }
        return result
    }

    /// Work the proposed plan itself calls for on one level.
    public static func plan(_ level: LevelGeometry) -> [(kind: WorkKind, quantity: WorkQuantity)] {
        let ft = UnitConstants.metersPerFoot
        var out: [(kind: WorkKind, quantity: WorkQuantity)] = []
        func add(_ kind: WorkKind, _ value: Double, _ how: String) {
            if value > 0.05 { out.append((kind, WorkQuantity(value, how))) }
        }
        let demolished = level.walls.filter { $0.changeStatus == .demolish }
        let new = level.walls.filter { $0.changeStatus == .new }
        let kept = level.walls.filter { $0.changeStatus == .existing }

        add(.demoPartition, demolished.reduce(0) { $0 + $1.length } / ft,
            "\(demolished.count) wall\(demolished.count == 1 ? "" : "s") marked to come out")
        let outgoing = kept.flatMap(\.openings).filter { $0.changeStatus == .demolish && $0.kind != .opening }.count
        add(.demoOpening, Double(outgoing), "Doors and windows marked to come out of walls that stay")
        add(.newPartition, new.reduce(0) { $0 + $1.length } / ft,
            "\(new.count) new wall\(new.count == 1 ? "" : "s") on the proposed plan")
        let cut = kept.flatMap(\.openings).filter { $0.changeStatus == .new }.count
        add(.newOpening, Double(cut), "New openings in walls that stay")
        // An opening replaced by a new one in the same place is not closed up.
        var closed = 0
        for wall in kept {
            let incoming = wall.openings.filter { $0.changeStatus == .new }
            closed += wall.openings.filter { old in
                old.changeStatus == .demolish && !incoming.contains {
                    $0.startOffset < old.endOffset && $0.endOffset > old.startOffset
                }
            }.count
        }
        add(.closeOpening, Double(closed), "Openings marked to come out with nothing new in their place")
        return out
    }
}

extension Double {
    /// Whole numbers with thousands separators: "1,455".
    var formatted0: String { Money.grouped(Int(self.rounded())) }
}
