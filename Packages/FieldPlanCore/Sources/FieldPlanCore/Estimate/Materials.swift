import Foundation

// MARK: - Shopping list
//
// Turns the scope into what gets loaded in the truck: gallons, sheets, boxes
// and sticks. Coverage differs by product, so every rate is a rule the
// contractor can change, and every line says how it was figured.

public struct MaterialRules: Codable, Hashable, Sendable {
    public var paintCoats = 2.0
    /// sq ft one gallon covers, one coat.
    public var paintCoverage = 350.0
    public var primerCoverage = 300.0
    /// sq ft per drywall sheet: 32 for 4×8, 48 for 4×12.
    public var drywallSheet = 32.0
    public var flooringBox = 20.0
    public var tileBox = 10.0
    /// sq ft one 50 lb bag of thinset sets.
    public var thinsetBag = 65.0
    public var trimStick = 16.0
    public var underlaymentRoll = 100.0
    /// sq ft one 50 lb bag levels at a quarter inch.
    public var levelerBag = 24.0

    public init() {}

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read(_ key: CodingKeys, _ fallback: Double) throws -> Double {
            let value = try c.decodeIfPresent(Double.self, forKey: key) ?? fallback
            return value > 0 ? value : fallback
        }
        paintCoats = try read(.paintCoats, paintCoats)
        paintCoverage = try read(.paintCoverage, paintCoverage)
        primerCoverage = try read(.primerCoverage, primerCoverage)
        drywallSheet = try read(.drywallSheet, drywallSheet)
        flooringBox = try read(.flooringBox, flooringBox)
        tileBox = try read(.tileBox, tileBox)
        thinsetBag = try read(.thinsetBag, thinsetBag)
        trimStick = try read(.trimStick, trimStick)
        underlaymentRoll = try read(.underlaymentRoll, underlaymentRoll)
        levelerBag = try read(.levelerBag, levelerBag)
    }
}

public struct MaterialLine: Hashable, Identifiable, Sendable {
    public var id: String { "\(trade.rawValue)|\(name)" }
    public var trade: Trade
    public var name: String
    /// Whole packages, rounded up.
    public var count: Int
    public var unit: String
    public var how: String

    public init(trade: Trade, name: String, count: Int, unit: String, how: String) {
        self.trade = trade
        self.name = name
        self.count = count
        self.unit = unit
        self.how = how
    }

    public var quantityText: String {
        let one = ["sheets": "sheet", "buckets": "bucket", "rolls": "roll", "boxes": "box", "bags": "bag",
                   "sticks": "stick", "pcs": "pc", "5 lb boxes": "5 lb box"]
        return "\(Money.grouped(count)) \(count == 1 ? one[unit] ?? unit : unit)"
    }
}

public enum MaterialList {

    public static func compute(lines: [EstimateLine], rules: MaterialRules) -> [MaterialLine] {
        var out: [MaterialLine] = []
        /// Net quantity of these kinds, and the same with waste.
        func sum(_ kinds: WorkKind...) -> (net: Double, order: Double) {
            let these = lines.filter { line in line.kind.map(kinds.contains) ?? false }
            return (these.reduce(0) { $0 + $1.quantity }, these.reduce(0) { $0 + $1.orderQuantity })
        }
        func up(_ value: Double) -> Int { Int((value - 1e-6).rounded(.up)) }
        func n(_ value: Double) -> String { value.formatted0 }
        func rate(_ value: Double) -> String {
            value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
        }
        func add(_ trade: Trade, _ name: String, _ count: Int, _ unit: String, _ how: String) {
            if count > 0 { out.append(MaterialLine(trade: trade, name: name, count: count, unit: unit, how: how)) }
        }

        // Framing
        let walls = sum(.newPartition).net
        if walls > 0 {
            add(.framing, "2×4 studs", up(walls) + 1, "pcs", "\(n(walls)) LF of new wall at one stud per foot — covers 16 in spacing plus corners and doors")
            add(.framing, "2×4 × 16 ft plates", up(walls * 3 / 16), "pcs", "\(n(walls)) LF × 3 plates ÷ 16 ft")
        }

        // Drywall
        let partitionBoard = walls * 2 * 8
        let board = sum(.drywallWalls, .drywallCeiling)
        let boardOrder = board.order + partitionBoard * 1.1
        let boardNet = board.net + partitionBoard
        if boardNet > 0 {
            let extra = partitionBoard > 0 ? ", including both sides of the new walls" : ""
            let size = rules.drywallSheet >= 48 ? "4×12" : "4×8"
            add(.drywall, "Drywall \(size)", up(boardOrder / rules.drywallSheet), "sheets",
                "\(n(boardOrder)) sq ft with waste ÷ \(rate(rules.drywallSheet)) sq ft a sheet\(extra)")
            add(.drywall, "Joint compound, 4.5 gal", up(boardNet * 9.4 / 1000 / 4.5), "buckets", "About 9.4 gal per 1,000 sq ft")
            add(.drywall, "Joint tape, 500 ft", up(boardNet * 0.375 / 500), "rolls", "About 375 ft per 1,000 sq ft")
            add(.drywall, "Drywall screws, 1¼ in", up(boardNet / 1000 * 1000 / 1350), "5 lb boxes", "About one screw per sq ft, 1,350 to the box")
            add(.paint, "Drywall primer", up(boardNet / rules.primerCoverage), "gal", "\(n(boardNet)) sq ft of new board ÷ \(rate(rules.primerCoverage)) sq ft a gallon")
        }
        let skim = sum(.skimCoat).net
        if skim > 0 {
            add(.drywall, "Skim-coat compound, 4.5 gal", up(skim / 200), "buckets", "\(n(skim)) sq ft, two thin coats at about 200 sq ft a bucket")
        }

        // Tile
        let floorTile = sum(.tileFloor), wallTile = sum(.tileSurround, .tileWalls, .tileWainscot), splash = sum(.backsplash)
        add(.tile, "Floor tile", up(floorTile.order / rules.tileBox), "boxes", "\(n(floorTile.order)) sq ft with waste ÷ \(rate(rules.tileBox)) sq ft a box")
        add(.tile, "Wall tile", up(wallTile.order / rules.tileBox), "boxes", "\(n(wallTile.order)) sq ft with waste ÷ \(rate(rules.tileBox)) sq ft a box")
        add(.tile, "Backsplash tile", up(splash.order / rules.tileBox), "boxes", "\(n(splash.order)) sq ft with waste ÷ \(rate(rules.tileBox)) sq ft a box")
        let set = floorTile.net + wallTile.net + splash.net
        add(.tile, "Thinset, 50 lb", up(set / rules.thinsetBag), "bags", "\(n(set)) sq ft of tile ÷ \(rate(rules.thinsetBag)) sq ft a bag")
        let wet = sum(.waterproofing)
        add(.tile, "Backer board 3×5", up(wet.order / 15), "sheets", "\(n(wet.order)) sq ft of wet wall with waste ÷ 15 sq ft a sheet")
        add(.tile, "Waterproofing membrane", up(wet.net), "sq ft", "Tub and shower areas; check the bucket for its coverage")

        // Flooring
        let floor = sum(.installFlooring)
        add(.flooring, "Flooring", up(floor.order / rules.flooringBox), "boxes", "\(n(floor.order)) sq ft with waste ÷ \(rate(rules.flooringBox)) sq ft a box")
        let pad = sum(.underlayment)
        add(.flooring, "Underlayment, \(rate(rules.underlaymentRoll)) sq ft", up(pad.order / rules.underlaymentRoll), "rolls", "\(n(pad.order)) sq ft with waste")
        let level = sum(.levelFloor).net
        add(.flooring, "Self-leveler, 50 lb", up(level / rules.levelerBag), "bags", "\(n(level)) sq ft at ¼ in ÷ \(rate(rules.levelerBag)) sq ft a bag")

        // Cabinets
        let base = sum(.baseCabinets).net, upper = sum(.upperCabinets).net, tops = sum(.countertops).net
        add(.cabinets, "Base cabinets", up(base), "LF", "Length of the runs on the plan")
        add(.cabinets, "Upper cabinets", up(upper), "LF", "Length of the runs on the plan")
        add(.cabinets, "Countertop", up(tops), "sq ft", "Template before ordering")

        // Plumbing
        add(.plumbing, "Toilet", up(sum(.installToilet).net), "ea", "With wax ring, bolts and supply line")
        add(.plumbing, "Sink or vanity", up(sum(.installSink).net), "ea", "With faucet, drain and supply lines")
        add(.plumbing, "Bathtub", up(sum(.installTub).net), "ea", "With drain, valve and trim")
        add(.plumbing, "Shower", up(sum(.installShower).net), "ea", "With pan or drain, valve and trim")

        // Electrical
        add(.electrical, "Outlets & switches", up(sum(.outlets).net), "ea", "With boxes and plates; GFCI near water")
        add(.electrical, "Recessed lights", up(sum(.lights).net), "ea", "")

        // Doors and trim
        let doors = sum(.interiorDoor).net
        add(.trim, "Interior doors, prehung", up(doors), "ea", "See the door schedule for sizes and hand")
        add(.trim, "Door casing, \(rate(rules.trimStick)) ft", up(doors * 34 * 1.1 / rules.trimStick), "sticks", "About 34 LF a door, both sides, with waste")
        add(.trim, "Windows", up(sum(.windowReplacement).net), "ea", "See the window schedule; measure each opening before ordering")
        let baseboard = sum(.baseboard)
        add(.trim, "Baseboard, \(rate(rules.trimStick)) ft", up(baseboard.order / rules.trimStick), "sticks", "\(n(baseboard.order)) LF with waste ÷ \(rate(rules.trimStick)) ft")
        let crown = sum(.crown)
        add(.trim, "Crown, \(rate(rules.trimStick)) ft", up(crown.order / rules.trimStick), "sticks", "\(n(crown.order)) LF with waste ÷ \(rate(rules.trimStick)) ft")

        // Paint
        let wallsPaint = sum(.paintWalls).net, ceilingPaint = sum(.paintCeiling).net
        let coats = rules.paintCoats, cover = rules.paintCoverage
        add(.paint, "Wall paint", up(wallsPaint * coats / cover), "gal", "\(n(wallsPaint)) sq ft × \(rate(coats)) coats ÷ \(rate(cover)) sq ft a gallon")
        add(.paint, "Ceiling paint", up(ceilingPaint * coats / cover), "gal", "\(n(ceilingPaint)) sq ft × \(rate(coats)) coats ÷ \(rate(cover)) sq ft a gallon")
        // Baseboard at 6 in of face; a door with its frame at 50 sq ft, both sides.
        let trimPaint = sum(.paintTrim).net * 0.5 + sum(.paintDoors).net * 50
        add(.paint, "Trim paint", up(trimPaint * coats / cover), "gal", "Baseboard, doors and frames: \(n(trimPaint)) sq ft × \(rate(coats)) coats")

        return Trade.allCases.flatMap { trade in out.filter { $0.trade == trade } }
    }
}

// MARK: - Debris

/// How much comes out, loose, and what to rent for it.
public struct DebrisEstimate: Hashable, Sendable {
    public var cubicYards: Double

    public init(cubicYards: Double) { self.cubicYards = cubicYards }

    /// Loose cubic feet per unit of work: solid volume times how much it
    /// bulks up in a container.
    static func looseCubicFeet(_ kind: WorkKind) -> Double {
        switch kind {
        case .demoFlooring: return 0.13         // ¾ in, doubled
        case .demoWallFinish, .demoCeiling: return 0.12
        case .demoTrim: return 0.05
        case .demoCabinets: return 3.5
        case .demoFixtures: return 9
        case .demoPartition: return 2.6         // two faces and studs, 8 ft tall
        case .demoOpening: return 4
        // New work throws away its own offcuts.
        case .drywallWalls, .drywallCeiling: return 0.012
        case .installFlooring, .tileFloor, .tileWalls, .tileSurround: return 0.012
        default: return 0
        }
    }

    public static func compute(lines: [EstimateLine]) -> DebrisEstimate {
        let cubicFeet = lines.reduce(0.0) { total, line in
            total + (line.kind.map(looseCubicFeet) ?? 0) * line.quantity
        }
        return DebrisEstimate(cubicYards: (cubicFeet / 27 * 2).rounded(.up) / 2)
    }

    /// The container with a quarter to spare, or nil when a pickup will do.
    public var dumpster: String? {
        guard cubicYards > 3 else { return nil }
        for size in [10, 15, 20, 30, 40] where cubicYards * 1.25 <= Double(size) {
            return "\(size)-yard dumpster"
        }
        return "\(Int((cubicYards * 1.25 / 30).rounded(.up))) loads in a 30-yard dumpster"
    }
}
