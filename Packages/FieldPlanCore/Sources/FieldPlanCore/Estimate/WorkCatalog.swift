import Foundation

// MARK: - Work catalog
//
// The jobs a renovation is made of, and the rule that reads each one's
// quantity off the plan. A rule never guesses silently: every quantity comes
// back with the sentence that explains it, so a number on a proposal can be
// checked with a tape.

public enum Trade: String, Codable, CaseIterable, Sendable {
    case general, demolition, framing, plumbing, electrical, drywall
    case tile, flooring, cabinets, trim, paint

    public var displayName: String {
        switch self {
        case .general: return "General"
        case .demolition: return "Demolition"
        case .framing: return "Framing"
        case .plumbing: return "Plumbing"
        case .electrical: return "Electrical"
        case .drywall: return "Drywall"
        case .tile: return "Tile"
        case .flooring: return "Flooring"
        case .cabinets: return "Cabinets & Counters"
        case .trim: return "Doors & Trim"
        case .paint: return "Paint"
        }
    }
}

public enum WorkUnit: String, Codable, Sendable {
    case squareFeet, linearFeet, each, cubicYards, lumpSum

    public var displayName: String {
        switch self {
        case .squareFeet: return "sq ft"
        case .linearFeet: return "LF"
        case .each: return "ea"
        case .cubicYards: return "cu yd"
        case .lumpSum: return "lump sum"
        }
    }
}

/// Where a kind of work gets its quantity.
public enum WorkSource: Sendable {
    /// Ticked room by room.
    case room
    /// Once for the job.
    case job
    /// Read from what the proposed plan demolishes and adds; never ticked.
    case plan
}

public enum WorkKind: String, Codable, CaseIterable, Sendable {
    // Demolition
    case demoFlooring, demoWallFinish, demoCeiling, demoTrim, demoCabinets, demoFixtures
    case demoPartition, demoOpening
    // Framing
    case newPartition, newOpening, closeOpening
    // Plumbing
    case installToilet, installSink, installTub, installShower
    // Electrical
    case outlets, lights
    // Drywall
    case drywallWalls, drywallCeiling, skimCoat
    // Tile
    case tileFloor, tileSurround, tileWalls, tileWainscot, backsplash, waterproofing
    // Flooring
    case levelFloor, underlayment, installFlooring, refinishFloor
    // Cabinets
    case baseCabinets, upperCabinets, countertops
    // Doors and trim
    case interiorDoor, windowReplacement, baseboard, crown
    // Paint
    case paintWalls, paintCeiling, paintTrim, paintDoors
    // General
    case protection, debris, permits, plumbingAllowance, electricalAllowance, cleaning

    public var name: String { info.name }
    public var trade: Trade { info.trade }
    public var unit: WorkUnit { info.unit }
    public var source: WorkSource { info.source }
    /// The line a client reads.
    public var clientText: String { info.client }
    /// Waste a buyer allows for on the material, before anything is typed.
    public var defaultWastePercent: Double { info.waste }

    private struct Info {
        var name: String
        var trade: Trade
        var unit: WorkUnit
        var source: WorkSource
        var client: String
        var waste: Double = 0
    }

    private var info: Info {
        switch self {
        case .demoFlooring: return Info(name: "Remove flooring", trade: .demolition, unit: .squareFeet, source: .room, client: "Remove and dispose of existing flooring")
        case .demoWallFinish: return Info(name: "Remove wall finish", trade: .demolition, unit: .squareFeet, source: .room, client: "Remove existing wall finish to the framing")
        case .demoCeiling: return Info(name: "Remove ceiling", trade: .demolition, unit: .squareFeet, source: .room, client: "Remove existing ceiling finish")
        case .demoTrim: return Info(name: "Remove baseboard", trade: .demolition, unit: .linearFeet, source: .room, client: "Remove existing baseboard")
        case .demoCabinets: return Info(name: "Remove cabinets", trade: .demolition, unit: .linearFeet, source: .room, client: "Remove existing cabinets and countertops")
        case .demoFixtures: return Info(name: "Remove plumbing fixtures", trade: .demolition, unit: .each, source: .room, client: "Disconnect and remove existing plumbing fixtures")
        case .demoPartition: return Info(name: "Take out walls", trade: .demolition, unit: .linearFeet, source: .plan, client: "Remove walls as marked on the demolition plan")
        case .demoOpening: return Info(name: "Take out doors & windows", trade: .demolition, unit: .each, source: .plan, client: "Remove doors and windows as marked on the demolition plan")
        case .newPartition: return Info(name: "Build new walls", trade: .framing, unit: .linearFeet, source: .plan, client: "Frame new walls as shown on the proposed plan")
        case .newOpening: return Info(name: "Cut new openings", trade: .framing, unit: .each, source: .plan, client: "Frame new door and window openings as shown on the proposed plan")
        case .closeOpening: return Info(name: "Close up openings", trade: .framing, unit: .each, source: .plan, client: "Frame and close openings no longer needed")
        case .installToilet: return Info(name: "Install toilet", trade: .plumbing, unit: .each, source: .room, client: "Install toilet")
        case .installSink: return Info(name: "Install sink / vanity", trade: .plumbing, unit: .each, source: .room, client: "Install sink or vanity with faucet")
        case .installTub: return Info(name: "Install bathtub", trade: .plumbing, unit: .each, source: .room, client: "Install bathtub with valve and trim")
        case .installShower: return Info(name: "Install shower", trade: .plumbing, unit: .each, source: .room, client: "Install shower with drain, valve and trim")
        case .outlets: return Info(name: "Outlets & switches", trade: .electrical, unit: .each, source: .room, client: "Install outlets and switches")
        case .lights: return Info(name: "Recessed lights", trade: .electrical, unit: .each, source: .room, client: "Install recessed lights")
        case .drywallWalls: return Info(name: "Drywall — walls", trade: .drywall, unit: .squareFeet, source: .room, client: "Hang, tape and finish drywall on walls", waste: 10)
        case .drywallCeiling: return Info(name: "Drywall — ceiling", trade: .drywall, unit: .squareFeet, source: .room, client: "Hang, tape and finish drywall on the ceiling", waste: 10)
        case .skimCoat: return Info(name: "Skim coat", trade: .drywall, unit: .squareFeet, source: .room, client: "Skim coat walls and ceiling smooth")
        case .tileFloor: return Info(name: "Tile floor", trade: .tile, unit: .squareFeet, source: .room, client: "Set and grout floor tile", waste: 10)
        case .tileSurround: return Info(name: "Tile tub / shower walls", trade: .tile, unit: .squareFeet, source: .room, client: "Set and grout tile on tub and shower walls", waste: 10)
        case .tileWalls: return Info(name: "Tile walls to 7'", trade: .tile, unit: .squareFeet, source: .room, client: "Set and grout wall tile to 7 feet", waste: 10)
        case .tileWainscot: return Info(name: "Tile walls to 4'", trade: .tile, unit: .squareFeet, source: .room, client: "Set and grout wall tile to 4 feet", waste: 10)
        case .backsplash: return Info(name: "Backsplash", trade: .tile, unit: .squareFeet, source: .room, client: "Set and grout tile backsplash", waste: 10)
        case .waterproofing: return Info(name: "Waterproofing & backer board", trade: .tile, unit: .squareFeet, source: .room, client: "Install backer board and waterproofing in wet areas", waste: 10)
        case .levelFloor: return Info(name: "Level floor", trade: .flooring, unit: .squareFeet, source: .room, client: "Level the subfloor")
        case .underlayment: return Info(name: "Underlayment", trade: .flooring, unit: .squareFeet, source: .room, client: "Install floor underlayment", waste: 5)
        case .installFlooring: return Info(name: "Install flooring", trade: .flooring, unit: .squareFeet, source: .room, client: "Supply and install new flooring", waste: 10)
        case .refinishFloor: return Info(name: "Refinish wood floor", trade: .flooring, unit: .squareFeet, source: .room, client: "Sand, stain and finish the existing wood floor")
        case .baseCabinets: return Info(name: "Base cabinets", trade: .cabinets, unit: .linearFeet, source: .room, client: "Supply and install base cabinets")
        case .upperCabinets: return Info(name: "Upper cabinets", trade: .cabinets, unit: .linearFeet, source: .room, client: "Supply and install upper cabinets")
        case .countertops: return Info(name: "Countertops", trade: .cabinets, unit: .squareFeet, source: .room, client: "Template, fabricate and install countertops")
        case .interiorDoor: return Info(name: "Interior doors", trade: .trim, unit: .each, source: .room, client: "Supply and install interior doors with casing and hardware")
        case .windowReplacement: return Info(name: "Replace windows", trade: .trim, unit: .each, source: .room, client: "Supply and install replacement windows")
        case .baseboard: return Info(name: "Baseboard", trade: .trim, unit: .linearFeet, source: .room, client: "Supply and install baseboard", waste: 10)
        case .crown: return Info(name: "Crown molding", trade: .trim, unit: .linearFeet, source: .room, client: "Supply and install crown molding", waste: 10)
        case .paintWalls: return Info(name: "Paint walls", trade: .paint, unit: .squareFeet, source: .room, client: "Prep and paint walls, two coats")
        case .paintCeiling: return Info(name: "Paint ceiling", trade: .paint, unit: .squareFeet, source: .room, client: "Prep and paint ceiling, two coats")
        case .paintTrim: return Info(name: "Paint trim", trade: .paint, unit: .linearFeet, source: .room, client: "Prep and paint baseboard and trim")
        case .paintDoors: return Info(name: "Paint doors", trade: .paint, unit: .each, source: .room, client: "Prep and paint doors and frames")
        case .protection: return Info(name: "Protect floors & dust control", trade: .general, unit: .squareFeet, source: .job, client: "Protect floors and common areas; dust control")
        case .debris: return Info(name: "Haul away debris", trade: .general, unit: .cubicYards, source: .job, client: "Remove and legally dispose of all construction debris")
        case .permits: return Info(name: "Permits & filing", trade: .general, unit: .lumpSum, source: .job, client: "Permits and filing")
        case .plumbingAllowance: return Info(name: "Plumbing rough-in", trade: .plumbing, unit: .lumpSum, source: .job, client: "Plumbing rough-in")
        case .electricalAllowance: return Info(name: "Electrical rough-in", trade: .electrical, unit: .lumpSum, source: .job, client: "Electrical rough-in")
        case .cleaning: return Info(name: "Final cleaning", trade: .general, unit: .squareFeet, source: .job, client: "Final cleaning, ready to move in")
        }
    }

    public static func kinds(from source: WorkSource) -> [WorkKind] {
        allCases.filter {
            switch ($0.source, source) {
            case (.room, .room), (.job, .job), (.plan, .plan): return true
            default: return false
            }
        }
    }
}

// MARK: - Packages

/// A starting scope. One tap ticks what that kind of job usually includes, in
/// the rooms it applies to; everything can be changed afterwards.
public enum JobPackage: String, Codable, CaseIterable, Identifiable, Sendable {
    case fullRenovation, paintAndFloors, kitchen, bathroom, flooring, painting, planOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fullRenovation: return "Full Renovation"
        case .paintAndFloors: return "Paint & Floors"
        case .kitchen: return "Kitchen"
        case .bathroom: return "Bathroom"
        case .flooring: return "Flooring"
        case .painting: return "Painting"
        case .planOnly: return "Only What's Marked on the Plan"
        }
    }

    public var systemImage: String {
        switch self {
        case .fullRenovation: return "house.fill"
        case .paintAndFloors: return "paintbrush.fill"
        case .kitchen: return "refrigerator.fill"
        case .bathroom: return "bathtub.fill"
        case .flooring: return "square.grid.3x3.fill"
        case .painting: return "paintbrush.pointed.fill"
        case .planOnly: return "pencil.and.ruler.fill"
        }
    }

    public init(jobType: JobType) {
        switch jobType {
        case .fullApartment, .fullHouse, .basement, .commercialInterior: self = .fullRenovation
        case .interior, .lobby: self = .paintAndFloors
        case .kitchen: self = .kitchen
        case .bathroom: self = .bathroom
        case .flooring: self = .flooring
        case .painting: self = .painting
        case .exterior, .other: self = .planOnly
        }
    }

    public var jobWork: Set<WorkKind> {
        switch self {
        case .fullRenovation: return [.protection, .debris, .permits, .plumbingAllowance, .electricalAllowance, .cleaning]
        case .kitchen, .bathroom: return [.protection, .debris, .plumbingAllowance, .electricalAllowance, .cleaning]
        case .paintAndFloors, .flooring: return [.protection, .debris, .cleaning]
        case .painting: return [.protection, .cleaning]
        case .planOnly: return [.protection, .debris, .cleaning]
        }
    }

    /// The work this package puts in one room.
    public func work(for type: RoomType) -> Set<WorkKind> {
        let outside: Set<RoomType> = [.balcony, .terrace]
        let bare: Set<RoomType> = [.garage, .mechanicalRoom, .utilityRoom, .storage]
        guard !outside.contains(type) else { return [] }

        let paint: Set<WorkKind> = [.paintWalls, .paintCeiling, .paintTrim, .paintDoors]
        let floors: Set<WorkKind> = [.demoFlooring, .underlayment, .installFlooring, .demoTrim, .baseboard]
        let bath: Set<WorkKind> = [
            .demoFlooring, .demoWallFinish, .demoCeiling, .demoFixtures, .drywallWalls, .drywallCeiling,
            .waterproofing, .tileFloor, .tileSurround, .installToilet, .installSink, .installTub, .installShower,
            .outlets, .lights, .paintWalls, .paintCeiling, .paintDoors,
        ]
        let kitchen: Set<WorkKind> = [
            .demoFlooring, .demoCabinets, .demoFixtures, .baseCabinets, .upperCabinets, .countertops, .backsplash,
            .underlayment, .installFlooring, .baseboard, .installSink, .outlets, .lights,
            .paintWalls, .paintCeiling, .paintTrim,
        ]
        switch self {
        case .planOnly:
            return []
        case .painting:
            return bare.contains(type) ? [.paintWalls, .paintCeiling] : paint
        case .flooring:
            return bare.contains(type) || type.isBath ? [] : floors
        case .paintAndFloors:
            if bare.contains(type) { return [.paintWalls, .paintCeiling] }
            return type.isBath ? [.paintWalls, .paintCeiling, .paintDoors] : paint.union(floors)
        case .kitchen:
            return type == .kitchen ? kitchen : []
        case .bathroom:
            return type.isBath ? bath : []
        case .fullRenovation:
            if type.isBath { return bath }
            if type == .kitchen { return kitchen }
            if bare.contains(type) { return [.paintWalls, .paintCeiling] }
            return paint.union(floors).union([.skimCoat])
        }
    }
}

extension RoomType {
    public var isBath: Bool { self == .bathroom || self == .powderRoom }
}
