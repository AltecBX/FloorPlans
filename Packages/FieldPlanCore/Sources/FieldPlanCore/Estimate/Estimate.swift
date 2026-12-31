import Foundation

// MARK: - Money

public enum Money {
    /// "$1,234.50"; whole dollars drop the cents when `cents` is false.
    public static func string(_ value: Double, cents: Bool = true) -> String {
        guard value.isFinite else { return "—" }
        let total = Int((abs(value) * 100).rounded())
        let sign = value < 0 && total > 0 ? "-" : ""
        if !cents { return "\(sign)$\(grouped(Int((Double(total) / 100).rounded())))" }
        let remainder = total % 100
        return "\(sign)$\(grouped(total / 100)).\(remainder < 10 ? "0" : "")\(remainder)"
    }

    static func grouped(_ value: Int) -> String {
        var digits = String(abs(value))
        var parts: [String] = []
        while digits.count > 3 {
            parts.insert(String(digits.suffix(3)), at: 0)
            digits = String(digits.dropLast(3))
        }
        parts.insert(digits, at: 0)
        return (value < 0 ? "-" : "") + parts.joined(separator: ",")
    }

    public static func rounded(_ value: Double) -> Double { (value * 100).rounded() / 100 }

    /// Splits `total` in proportion to `weights` so the parts add back up to
    /// it to the cent — a proposal whose rooms do not add up loses the job.
    public static func allocate(_ total: Double, by weights: [Double]) -> [Double] {
        let sum = weights.reduce(0, +)
        guard sum > 0 else { return weights.map { _ in 0 } }
        let cents = Int((total * 100).rounded())
        let exact = weights.map { Double(cents) * $0 / sum }
        var parts = exact.map { Int($0.rounded(.down)) }
        let left = cents - parts.reduce(0, +)
        let order = exact.indices.sorted { exact[$0] - exact[$0].rounded(.down) > exact[$1] - exact[$1].rounded(.down) }
        for i in 0..<max(0, min(left, parts.count)) { parts[order[i]] += 1 }
        return parts.map { Double($0) / 100 }
    }
}

// MARK: - Price book

/// The contractor's own price for one unit of work. Nil means never entered:
/// the app asks for it rather than inventing one.
public struct UnitPrice: Codable, Hashable, Sendable {
    public var labor: Double?
    public var material: Double?

    public init(labor: Double? = nil, material: Double? = nil) {
        self.labor = labor
        self.material = material
    }

    public var isSet: Bool { labor != nil || material != nil }
    public var total: Double { (labor ?? 0) + (material ?? 0) }
}

public struct PaymentStep: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var percent: Double

    public init(id: UUID = UUID(), name: String, percent: Double) {
        self.id = id
        self.name = name
        self.percent = percent
    }
}

/// Prices and terms typed once and used on every job after.
public struct PriceBook: Codable, Hashable, Sendable {
    public var prices: [String: UnitPrice]
    /// Overhead and profit on labor and material, percent.
    public var markupPercent: Double
    public var contingencyPercent: Double
    /// Sales tax on material, percent.
    public var materialTaxPercent: Double
    public var validDays: Int
    public var paymentSteps: [PaymentStep]
    public var exclusions: String
    public var terms: String
    public var rules: MaterialRules

    public init() {
        prices = [:]
        markupPercent = 0
        contingencyPercent = 0
        materialTaxPercent = 0
        validDays = 30
        paymentSteps = []
        exclusions = "Hidden conditions found after demolition (including structural, plumbing, electrical, mold, lead or asbestos) are not included and will be priced before that work is done."
        terms = "Any change to this scope will be written, priced and signed by both parties before the work is done."
        rules = MaterialRules()
    }

    public subscript(kind: WorkKind) -> UnitPrice {
        get { prices[kind.rawValue] ?? UnitPrice() }
        set { prices[kind.rawValue] = newValue.isSet ? newValue : nil }
    }

    // Every field is optional on disk so a price book survives new versions.
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        prices = try c.decodeIfPresent([String: UnitPrice].self, forKey: .prices) ?? prices
        markupPercent = try c.decodeIfPresent(Double.self, forKey: .markupPercent) ?? markupPercent
        contingencyPercent = try c.decodeIfPresent(Double.self, forKey: .contingencyPercent) ?? contingencyPercent
        materialTaxPercent = try c.decodeIfPresent(Double.self, forKey: .materialTaxPercent) ?? materialTaxPercent
        validDays = try c.decodeIfPresent(Int.self, forKey: .validDays) ?? validDays
        paymentSteps = try c.decodeIfPresent([PaymentStep].self, forKey: .paymentSteps) ?? paymentSteps
        exclusions = try c.decodeIfPresent(String.self, forKey: .exclusions) ?? exclusions
        terms = try c.decodeIfPresent(String.self, forKey: .terms) ?? terms
        rules = try c.decodeIfPresent(MaterialRules.self, forKey: .rules) ?? rules
    }
}

// MARK: - Estimate document

/// What was changed by hand on one line.
public struct LineOverride: Codable, Hashable, Sendable {
    public var quantity: Double?
    /// This job's price, when it differs from the price book.
    public var price: UnitPrice?
    public var wastePercent: Double?
    public var note: String?

    public init(quantity: Double? = nil, price: UnitPrice? = nil, wastePercent: Double? = nil, note: String? = nil) {
        self.quantity = quantity
        self.price = price
        self.wastePercent = wastePercent
        self.note = note
    }

    public var isEmpty: Bool {
        quantity == nil && price == nil && wastePercent == nil && (note ?? "").isEmpty
    }
}

/// Work the catalog does not know about.
public struct CustomLine: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var roomID: UUID?
    public var quantity: Double
    public var unit: WorkUnit
    public var price: UnitPrice

    public init(
        id: UUID = UUID(), name: String, roomID: UUID? = nil, quantity: Double = 1,
        unit: WorkUnit = .lumpSum, price: UnitPrice = UnitPrice()
    ) {
        self.id = id
        self.name = name
        self.roomID = roomID
        self.quantity = quantity
        self.unit = unit
        self.price = price
    }
}

/// One job's scope: which work goes in which room, and what was changed by
/// hand. Quantities are not stored — they are read from the plan every time,
/// so moving a wall moves the estimate.
public struct EstimateDocument: Codable, Hashable, Sendable {
    public var package: JobPackage?
    /// Room id → work ticked in it.
    public var roomWork: [String: Set<WorkKind>]
    public var jobWork: Set<WorkKind>
    /// Plan-driven work switched off for this job.
    public var skippedPlanWork: Set<WorkKind>
    public var overrides: [String: LineOverride]
    public var customLines: [CustomLine]
    /// Nil uses the price book's.
    public var markupPercent: Double?
    public var contingencyPercent: Double?
    public var materialTaxPercent: Double?
    public var proposalNumber: String
    public var introduction: String
    /// Shopping-list lines already bought, by `MaterialLine.id`.
    public var bought: Set<String>
    /// When a proposal was last made, and for how much.
    public var proposedAt: Date?
    public var proposedTotal: Double?

    public init() {
        bought = []
        package = nil
        roomWork = [:]
        jobWork = []
        skippedPlanWork = []
        overrides = [:]
        customLines = []
        proposalNumber = ""
        introduction = ""
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        package = try? c.decodeIfPresent(JobPackage.self, forKey: .package)
        // Work a newer version added is skipped, not fatal to the whole job.
        let rooms = try c.decodeIfPresent([String: [String]].self, forKey: .roomWork) ?? [:]
        roomWork = rooms.mapValues { Set($0.compactMap(WorkKind.init(rawValue:))) }
        jobWork = Set((try c.decodeIfPresent([String].self, forKey: .jobWork) ?? []).compactMap(WorkKind.init(rawValue:)))
        skippedPlanWork = Set((try c.decodeIfPresent([String].self, forKey: .skippedPlanWork) ?? [])
            .compactMap(WorkKind.init(rawValue:)))
        overrides = try c.decodeIfPresent([String: LineOverride].self, forKey: .overrides) ?? [:]
        customLines = try c.decodeIfPresent([CustomLine].self, forKey: .customLines) ?? []
        markupPercent = try c.decodeIfPresent(Double.self, forKey: .markupPercent)
        contingencyPercent = try c.decodeIfPresent(Double.self, forKey: .contingencyPercent)
        materialTaxPercent = try c.decodeIfPresent(Double.self, forKey: .materialTaxPercent)
        proposalNumber = try c.decodeIfPresent(String.self, forKey: .proposalNumber) ?? ""
        introduction = try c.decodeIfPresent(String.self, forKey: .introduction) ?? ""
        bought = try c.decodeIfPresent(Set<String>.self, forKey: .bought) ?? []
        proposedAt = try c.decodeIfPresent(Date.self, forKey: .proposedAt)
        proposedTotal = try c.decodeIfPresent(Double.self, forKey: .proposedTotal)
    }

    public var isStarted: Bool {
        package != nil || !jobWork.isEmpty || !customLines.isEmpty || roomWork.values.contains { !$0.isEmpty }
    }

    /// Ticks what the package includes in every room. Hand-typed prices,
    /// quantities and extra lines are kept.
    public mutating func apply(_ package: JobPackage, levels: [LevelGeometry]) {
        self.package = package
        jobWork = package.jobWork
        skippedPlanWork = []
        roomWork = [:]
        for (_, measure) in WorkQuantities.measures(levels: levels) {
            // Only what the room has: no tub line in a bath with no tub.
            let work = package.work(for: measure.room.type).filter { measure.quantity(of: $0) != nil }
            roomWork[measure.room.id.uuidString] = work
        }
    }

    public func work(in roomID: UUID) -> Set<WorkKind> { roomWork[roomID.uuidString] ?? [] }

    public mutating func set(_ kind: WorkKind, in roomID: UUID, to isOn: Bool) {
        var work = self.work(in: roomID)
        if isOn { work.insert(kind) } else { work.remove(kind) }
        roomWork[roomID.uuidString] = work
    }
}

// MARK: - Computed estimate

public struct EstimateLine: Hashable, Identifiable, Sendable {
    public var id: String { key }
    /// Stable across recalculation: work and place.
    public var key: String
    public var kind: WorkKind?
    public var customID: UUID?
    public var roomID: UUID?
    /// "Bathroom", "Whole Job", or a level's name for plan work.
    public var place: String
    public var levelName: String?
    public var trade: Trade
    public var name: String
    public var clientText: String
    public var unit: WorkUnit
    public var quantity: Double
    /// What the plan says, before anything typed by hand.
    public var planQuantity: Double?
    public var how: String
    public var wastePercent: Double
    public var price: UnitPrice
    public var isPriceFromJob: Bool
    public var note: String

    public var orderQuantity: Double { quantity * (1 + wastePercent / 100) }
    public var laborCost: Double { Money.rounded(quantity * (price.labor ?? 0)) }
    public var materialCost: Double { Money.rounded(orderQuantity * (price.material ?? 0)) }
    public var cost: Double { laborCost + materialCost }
    public var needsPrice: Bool { !price.isSet }
    public var isQuantityTyped: Bool { planQuantity.map { abs($0 - quantity) > 0.005 } ?? false }

    public var quantityText: String {
        switch unit {
        case .lumpSum: return "1 lump sum"
        case .each: return "\(Money.grouped(Int(quantity.rounded()))) ea"
        case .cubicYards: return String(format: "%.1f cu yd", quantity)
        default: return "\(quantity.formatted0) \(unit.displayName)"
        }
    }
}

public struct Estimate: Sendable {
    public var lines: [EstimateLine]
    public var laborCost: Double
    public var materialCost: Double
    public var materialTax: Double
    public var contingency: Double
    public var markup: Double
    public var total: Double
    public var markupPercent: Double
    public var contingencyPercent: Double
    public var materialTaxPercent: Double
    /// Work in the scope with no price yet, once each.
    public var unpriced: [EstimateLine]

    public var directCost: Double { laborCost + materialCost }
    public var isComplete: Bool { unpriced.isEmpty && !lines.isEmpty }

    /// Places in the order a client walks them: rooms as drawn, then plan
    /// work, then the whole job.
    public var places: [String] {
        var seen: Set<String> = []
        return lines.map(\.place).filter { seen.insert($0).inserted }
    }

    public func lines(in place: String) -> [EstimateLine] { lines.filter { $0.place == place } }

    /// The client's price for each place; adds up to `total` to the cent.
    public var priceByPlace: [(place: String, price: Double)] {
        let names = places
        let costs = names.map { place in lines(in: place).reduce(0) { $0 + $1.cost } }
        return Array(zip(names, Money.allocate(total, by: costs)))
            .map { (place: $0.0, price: $0.1) }
    }

    public var priceByTrade: [(trade: Trade, price: Double)] {
        let trades = Trade.allCases.filter { trade in lines.contains { $0.trade == trade } }
        let costs = trades.map { trade in lines.filter { $0.trade == trade }.reduce(0) { $0 + $1.cost } }
        return Array(zip(trades, Money.allocate(total, by: costs))).map { (trade: $0.0, price: $0.1) }
    }
}

public enum Estimator {

    public static let wholeJob = "Whole Job"

    public static func compute(
        _ document: EstimateDocument, levels: [LevelGeometry], book: PriceBook
    ) -> Estimate {
        var lines: [EstimateLine] = []
        let measures = WorkQuantities.measures(levels: levels)
        let manyLevels = levels.filter { !$0.rooms.isEmpty }.count > 1

        // Two rooms called "Bedroom" must stay two places on the proposal.
        var used: [String: Int] = [:]
        func placeName(_ room: RoomShape, _ level: LevelGeometry) -> String {
            let base = manyLevels ? "\(room.name) (\(level.name))" : room.name
            used[base, default: 0] += 1
            let n = used[base] ?? 1
            return n == 1 ? base : "\(base) \(n)"
        }

        func add(_ kind: WorkKind, _ quantity: WorkQuantity, place: String, level: LevelGeometry?, roomID: UUID?, scope: String) {
            let key = "\(kind.rawValue)|\(scope)"
            let override = document.overrides[key]
            let price = override?.price ?? book[kind]
            lines.append(EstimateLine(
                key: key, kind: kind, customID: nil, roomID: roomID, place: place, levelName: level?.name,
                trade: kind.trade, name: kind.name, clientText: kind.clientText, unit: kind.unit,
                quantity: override?.quantity ?? quantity.value, planQuantity: quantity.value,
                how: quantity.how, wastePercent: override?.wastePercent ?? kind.defaultWastePercent,
                price: price, isPriceFromJob: override?.price != nil, note: override?.note ?? ""))
        }

        func addCustom(_ line: CustomLine, place: String) {
            lines.append(EstimateLine(
                key: "custom|\(line.id.uuidString)", kind: nil, customID: line.id, roomID: line.roomID,
                place: place, levelName: nil, trade: .general, name: line.name, clientText: line.name,
                unit: line.unit, quantity: line.quantity, planQuantity: nil, how: "Typed by hand",
                wastePercent: 0, price: line.price, isPriceFromJob: true, note: ""))
        }

        for (level, measure) in measures {
            let work = document.work(in: measure.room.id)
            let extras = document.customLines.filter { $0.roomID == measure.room.id }
            guard !work.isEmpty || !extras.isEmpty else { continue }
            let place = placeName(measure.room, level)
            for kind in WorkKind.allCases where work.contains(kind) {
                // Ticked by hand where the plan shows none: a quantity of
                // zero that asks to be typed beats a line that vanishes.
                let quantity = measure.quantity(of: kind) ?? WorkQuantity(0, "Nothing on the plan — type how much")
                add(kind, quantity, place: place, level: level, roomID: measure.room.id, scope: measure.room.id.uuidString)
            }
            for extra in extras { addCustom(extra, place: place) }
        }

        for level in levels {
            let place = manyLevels ? "Walls & Openings (\(level.name))" : "Walls & Openings"
            for item in WorkQuantities.plan(level) where !document.skippedPlanWork.contains(item.kind) {
                add(item.kind, item.quantity, place: place, level: level, roomID: nil, scope: level.id.uuidString)
            }
        }

        // Job-wide work covers the rooms being worked in, not the whole plan.
        let roomsInScope = measures.filter { !document.work(in: $0.measure.room.id).isEmpty }
        let area = (roomsInScope.isEmpty ? measures : roomsInScope)
            .reduce(0) { $0 + $1.measure.room.floorArea } / UnitConstants.squareMetersPerSquareFoot
        let debris = DebrisEstimate.compute(lines: lines)
        for kind in WorkKind.allCases where document.jobWork.contains(kind) {
            switch kind {
            case .protection, .cleaning:
                add(kind, WorkQuantity(area, "Floor area of the rooms being worked in"),
                    place: wholeJob, level: nil, roomID: nil, scope: "job")
            case .debris:
                guard debris.cubicYards > 0 else { continue }
                add(kind, WorkQuantity(debris.cubicYards, "Loose volume of everything coming out"),
                    place: wholeJob, level: nil, roomID: nil, scope: "job")
            default:
                add(kind, WorkQuantity(1, "One price for the job"), place: wholeJob, level: nil, roomID: nil, scope: "job")
            }
        }
        let roomIDs = Set(measures.map(\.measure.room.id))
        for extra in document.customLines where extra.roomID.map({ !roomIDs.contains($0) }) ?? true {
            addCustom(extra, place: wholeJob)
        }

        return total(lines, document: document, book: book)
    }

    private static func total(_ lines: [EstimateLine], document: EstimateDocument, book: PriceBook) -> Estimate {
        let labor = Money.rounded(lines.reduce(0) { $0 + $1.laborCost })
        let material = Money.rounded(lines.reduce(0) { $0 + $1.materialCost })
        let taxPercent = document.materialTaxPercent ?? book.materialTaxPercent
        let contingencyPercent = document.contingencyPercent ?? book.contingencyPercent
        let markupPercent = document.markupPercent ?? book.markupPercent
        let tax = Money.rounded(material * taxPercent / 100)
        let contingency = Money.rounded((labor + material + tax) * contingencyPercent / 100)
        let markup = Money.rounded((labor + material + tax + contingency) * markupPercent / 100)

        var asked: Set<String> = []
        let unpriced = lines.filter(\.needsPrice).filter { asked.insert($0.kind?.rawValue ?? $0.key).inserted }
        return Estimate(
            lines: lines, laborCost: labor, materialCost: material, materialTax: tax,
            contingency: contingency, markup: markup,
            total: Money.rounded(labor + material + tax + contingency + markup),
            markupPercent: markupPercent, contingencyPercent: contingencyPercent, materialTaxPercent: taxPercent,
            unpriced: unpriced)
    }

    /// What each payment comes to; adds up to the total to the cent.
    public static func payments(_ steps: [PaymentStep], total: Double) -> [(step: PaymentStep, amount: Double)] {
        let amounts = Money.allocate(total, by: steps.map(\.percent))
        return Array(zip(steps, amounts)).map { (step: $0.0, amount: $0.1) }
    }
}
