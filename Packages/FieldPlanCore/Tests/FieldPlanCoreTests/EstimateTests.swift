import XCTest
import FieldPlanCore

/// Plain import on purpose: this is exactly what the app can see.
final class EstimateTests: XCTestCase {

    private let ft = UnitConstants.metersPerFoot

    private func started(_ package: JobPackage, _ levels: [LevelGeometry]) -> EstimateDocument {
        var document = EstimateDocument()
        document.apply(package, levels: levels)
        return document
    }

    private func line(_ estimate: Estimate, _ kind: WorkKind, in place: String? = nil) -> EstimateLine? {
        estimate.lines.first { $0.kind == kind && (place == nil || $0.place == place) }
    }

    // MARK: Money

    func testMoneyReadsLikeMoney() {
        XCTAssertEqual(Money.string(1234567.891), "$1,234,567.89")
        XCTAssertEqual(Money.string(0.05), "$0.05")
        XCTAssertEqual(Money.string(-12), "-$12.00")
        XCTAssertEqual(Money.string(1999.5, cents: false), "$2,000")
        XCTAssertEqual(Money.string(-0.001), "$0.00")
        XCTAssertEqual(Money.string(.nan), "—")
    }

    func testAllocationAlwaysAddsBackUp() {
        for total in [100.0, 0.01, 99999.99, 1000.03] {
            let parts = Money.allocate(total, by: [1, 1, 1, 0, 7.3])
            XCTAssertEqual(parts.reduce(0, +), total, accuracy: 0.0001)
            XCTAssertEqual(parts[3], 0)
        }
        XCTAssertEqual(Money.allocate(100, by: [0, 0]), [0, 0])
        XCTAssertEqual(Money.allocate(100, by: []), [])
    }

    // MARK: Scope

    func testAPackageOnlyTicksWhatTheRoomHas() {
        let levels = [SampleFixtures.apartment()]
        let estimate = Estimator.compute(started(.bathroom, levels), levels: levels, book: PriceBook())
        XCTAssertEqual(Set(estimate.lines.filter { $0.roomID != nil }.map(\.place)), ["Bathroom"])
        XCTAssertNotNil(line(estimate, .installTub))
        XCTAssertNotNil(line(estimate, .installToilet))
        XCTAssertNil(line(estimate, .installShower), "there is no shower on the plan")
        XCTAssertFalse(estimate.isComplete)
        XCTAssertEqual(estimate.total, 0)
        XCTAssertTrue(estimate.unpriced.contains { $0.kind == .tileFloor })
    }

    func testDoorsAreNeverPaidForTwice() {
        let levels = [SampleFixtures.apartment()]
        var document = EstimateDocument()
        for room in levels[0].rooms { document.set(.interiorDoor, in: room.id, to: true) }
        let estimate = Estimator.compute(document, levels: levels, book: PriceBook())
        let total = estimate.lines.reduce(0) { $0 + $1.quantity }
        let onPlan = levels[0].walls.flatMap(\.openings).filter { $0.kind == .door }.count
        XCTAssertEqual(total, Double(onPlan))
        // The bedroom's door is the bedroom's, not the living room's.
        XCTAssertEqual(line(estimate, .interiorDoor, in: "Bathroom")?.quantity, 1)
    }

    func testPricesMarkupAndTaxAddUp() throws {
        let level = SampleFixtures.rectangularRoom(widthFeet: 10, depthFeet: 10, name: "Den", type: .familyRoom)
        var document = EstimateDocument()
        document.set(.installFlooring, in: level.rooms[0].id, to: true)
        var book = PriceBook()
        book[.installFlooring] = UnitPrice(labor: 3, material: 5)
        book.materialTaxPercent = 10
        book.contingencyPercent = 5
        book.markupPercent = 20
        let estimate = Estimator.compute(document, levels: [level], book: book)
        // 100 sq ft: labor 300; material on 110 with waste = 550; tax 55.
        XCTAssertEqual(estimate.laborCost, 300, accuracy: 0.001)
        XCTAssertEqual(estimate.materialCost, 550, accuracy: 0.001)
        XCTAssertEqual(estimate.materialTax, 55, accuracy: 0.001)
        XCTAssertEqual(estimate.contingency, 45.25, accuracy: 0.001)
        XCTAssertEqual(estimate.markup, 190.05, accuracy: 0.001)
        XCTAssertEqual(estimate.total, 1140.30, accuracy: 0.001)
        XCTAssertTrue(estimate.isComplete)
        XCTAssertEqual(estimate.priceByPlace.reduce(0) { $0 + $1.price }, estimate.total, accuracy: 0.0001)
        XCTAssertEqual(estimate.priceByTrade.reduce(0) { $0 + $1.price }, estimate.total, accuracy: 0.0001)
    }

    func testAPriceTypedForThisJobDoesNotTouchTheBook() {
        let level = SampleFixtures.rectangularRoom(widthFeet: 10, depthFeet: 10, name: "Den", type: .familyRoom)
        var document = EstimateDocument()
        document.set(.paintCeiling, in: level.rooms[0].id, to: true)
        let key = Estimator.compute(document, levels: [level], book: PriceBook()).lines[0].key
        document.overrides[key] = LineOverride(quantity: 50, price: UnitPrice(labor: 2))
        var book = PriceBook()
        book[.paintCeiling] = UnitPrice(labor: 1)
        let only = Estimator.compute(document, levels: [level], book: book).lines[0]
        XCTAssertEqual(only.cost, 100)
        XCTAssertTrue(only.isQuantityTyped)
        XCTAssertTrue(only.isPriceFromJob)
        XCTAssertEqual(only.planQuantity ?? 0, 100, accuracy: 0.01)
    }

    func testZeroIsAPriceAndBlankIsNot() {
        let level = SampleFixtures.rectangularRoom(widthFeet: 10, depthFeet: 10, name: "Den", type: .familyRoom)
        var document = EstimateDocument()
        document.set(.paintCeiling, in: level.rooms[0].id, to: true)
        var book = PriceBook()
        XCTAssertFalse(Estimator.compute(document, levels: [level], book: book).isComplete)
        book[.paintCeiling] = UnitPrice(labor: 0)
        XCTAssertTrue(Estimator.compute(document, levels: [level], book: book).isComplete)
    }

    func testMovingAWallMovesTheEstimate() {
        var level = SampleFixtures.rectangularRoom(widthFeet: 10, depthFeet: 10, name: "Den", type: .familyRoom)
        var document = EstimateDocument()
        document.set(.installFlooring, in: level.rooms[0].id, to: true)
        XCTAssertEqual(Estimator.compute(document, levels: [level], book: PriceBook()).lines[0].quantity, 100, accuracy: 0.01)
        level.rooms[0].polygon = [Vec2(0, 0), Vec2(12 * ft, 0), Vec2(12 * ft, 10 * ft), Vec2(0, 10 * ft)]
        XCTAssertEqual(Estimator.compute(document, levels: [level], book: PriceBook()).lines[0].quantity, 120, accuracy: 0.01)
    }

    func testPlanChangesPriceThemselves() {
        var level = SampleFixtures.apartment()
        let i = level.walls.firstIndex { !$0.openings.isEmpty && $0.openings[0].kind == .door && $0.thickness < 0.12 }!
        level.walls[i].changeStatus = .demolish
        var stub = Wall(start: Vec2(1, 1), end: Vec2(1 + 8 * ft, 1))
        stub.changeStatus = .new
        level.walls.append(stub)
        var document = started(.planOnly, [level])
        var estimate = Estimator.compute(document, levels: [level], book: PriceBook())
        XCTAssertEqual(line(estimate, .newPartition)?.quantity ?? 0, 8, accuracy: 0.01)
        XCTAssertEqual(line(estimate, .demoPartition)?.quantity ?? 0, level.walls[i].length / ft, accuracy: 0.01)
        XCTAssertNotNil(line(estimate, .debris), "a wall coming out has to go somewhere")
        document.skippedPlanWork = [.newPartition]
        estimate = Estimator.compute(document, levels: [level], book: PriceBook())
        XCTAssertNil(line(estimate, .newPartition))
    }

    func testAReplacedDoorIsNotAlsoClosedUp() {
        var level = SampleFixtures.rectangularRoom(widthFeet: 12, depthFeet: 10)
        var old = WallOpening(kind: .door, centerOffset: 1.5, width: 0.7, height: 2)
        old.changeStatus = .demolish
        var new = WallOpening(kind: .door, centerOffset: 1.5, width: 0.9, height: 2)
        new.changeStatus = .new
        level.walls[0].openings = [old, new]
        let kinds = WorkQuantities.plan(level).map(\.kind)
        XCTAssertTrue(kinds.contains(.demoOpening))
        XCTAssertTrue(kinds.contains(.newOpening))
        XCTAssertFalse(kinds.contains(.closeOpening))
    }

    func testTwoRoomsWithOneNameStayTwoPlaces() {
        let a = SampleFixtures.rectangularRoom(widthFeet: 10, depthFeet: 10, name: "Bedroom", type: .bedroom)
        var level = a
        var second = a.rooms[0]
        second.id = UUID()
        level.rooms.append(second)
        var document = EstimateDocument()
        for room in level.rooms { document.set(.installFlooring, in: room.id, to: true) }
        XCTAssertEqual(Estimator.compute(document, levels: [level], book: PriceBook()).places, ["Bedroom", "Bedroom 2"])
    }

    // MARK: Files

    func testDocumentsSurviveADiskTripAndUnknownWork() throws {
        let levels = [SampleFixtures.apartment()]
        var document = started(.fullRenovation, levels)
        document.customLines = [CustomLine(name: "Piano move", price: UnitPrice(labor: 400))]
        document.overrides["x"] = LineOverride(quantity: 3)
        let data = try JSONEncoder().encode(document)
        XCTAssertEqual(try JSONDecoder().decode(EstimateDocument.self, from: data), document)

        let future = #"{"jobWork":["cleaning","teleportation"],"roomWork":{"A":["paintWalls","holograms"]},"package":"moonBase"}"#
        let read = try JSONDecoder().decode(EstimateDocument.self, from: Data(future.utf8))
        XCTAssertEqual(read.jobWork, [.cleaning])
        XCTAssertEqual(read.roomWork["A"], [.paintWalls])
        XCTAssertNil(read.package)

        var book = PriceBook()
        book[.paintWalls] = UnitPrice(labor: 1.25, material: 0.4)
        book.paymentSteps = [PaymentStep(name: "Deposit", percent: 30)]
        XCTAssertEqual(try JSONDecoder().decode(PriceBook.self, from: JSONEncoder().encode(book)), book)
        XCTAssertEqual(try JSONDecoder().decode(PriceBook.self, from: Data("{}".utf8)).validDays, 30)
    }

    // MARK: Shopping list

    func testTheShoppingListRoundsUpAndShowsItsWorking() throws {
        let level = SampleFixtures.rectangularRoom(widthFeet: 20, depthFeet: 20, name: "Den", type: .familyRoom)
        var document = EstimateDocument()
        for kind in [WorkKind.paintWalls, .installFlooring, .baseboard, .drywallCeiling] {
            document.set(kind, in: level.rooms[0].id, to: true)
        }
        let estimate = Estimator.compute(document, levels: [level], book: PriceBook())
        let list = MaterialList.compute(lines: estimate.lines, rules: MaterialRules())
        func item(_ name: String) throws -> MaterialLine { try XCTUnwrap(list.first { $0.name.hasPrefix(name) }, name) }
        // 80 LF × 8 ft = 640 sq ft × 2 coats ÷ 350 = 3.66
        XCTAssertEqual(try item("Wall paint").count, 4)
        // 400 × 1.10 ÷ 20
        XCTAssertEqual(try item("Flooring").count, 22)
        // 80 × 1.10 ÷ 16 = 5.5
        XCTAssertEqual(try item("Baseboard").count, 6)
        // 440 ÷ 32 = 13.75
        XCTAssertEqual(try item("Drywall 4×8").count, 14)
        XCTAssertTrue(try item("Wall paint").how.contains("640 sq ft"))
        XCTAssertFalse(list.contains { $0.count <= 0 })
        XCTAssertEqual(Set(list.map(\.id)).count, list.count, "ids are unique")
    }

    func testDebrisSizesTheDumpster() {
        let levels = [SampleFixtures.apartment()]
        let estimate = Estimator.compute(started(.fullRenovation, levels), levels: levels, book: PriceBook())
        let debris = DebrisEstimate.compute(lines: estimate.lines)
        XCTAssertGreaterThan(debris.cubicYards, 4)
        XCTAssertLessThan(debris.cubicYards, 20)
        XCTAssertNotNil(debris.dumpster)
        XCTAssertNil(DebrisEstimate(cubicYards: 2).dumpster)
        XCTAssertEqual(DebrisEstimate(cubicYards: 12).dumpster, "15-yard dumpster")
        XCTAssertEqual(DebrisEstimate(cubicYards: 60).dumpster, "3 loads in a 30-yard dumpster")
    }

    func testPaymentsAddUp() {
        let steps = [PaymentStep(name: "A", percent: 33), PaymentStep(name: "B", percent: 33), PaymentStep(name: "C", percent: 34)]
        XCTAssertEqual(Estimator.payments(steps, total: 1000.01).reduce(0) { $0 + $1.amount }, 1000.01, accuracy: 0.0001)
    }
}

final class JobCheckTests: XCTestCase {

    private let inch = 0.0254

    private func ids(_ level: LevelGeometry) -> Set<String> {
        Set(JobCheck.findings(levels: [level]).map { String($0.id.split(separator: "|")[0]) })
    }

    func testBedroomEscape() {
        var level = SampleFixtures.rectangularRoom(widthFeet: 12, depthFeet: 12, name: "Bedroom", type: .bedroom)
        XCTAssertTrue(ids(level).contains("egress"))
        level.walls[0].openings = [WallOpening(kind: .window, centerOffset: 1.5, width: 24 * inch, height: 24 * inch, sillHeight: 1)]
        XCTAssertEqual(JobCheck.findings(levels: [level]).first { $0.id.hasPrefix("egress") }?.level, .problem)
        level.walls[0].openings = [WallOpening(kind: .window, centerOffset: 1.5, width: 40 * inch, height: 60 * inch, sillHeight: 0.6)]
        XCTAssertFalse(ids(level).contains("egress"))
    }

    func testToiletClearances() {
        var level = SampleFixtures.rectangularRoom(widthFeet: 6, depthFeet: 8, name: "Bath", type: .bathroom)
        // Tank on the south wall, 12" from its center to the west wall.
        let toilet = FixtureItem(category: .toilet, center: Vec2(12 * inch, 14 * inch), size: Vec2(18 * inch, 28 * inch))
        level.fixtures = [toilet]
        XCTAssertTrue(ids(level).contains("toilet-side"))
        XCTAssertFalse(ids(level).contains("toilet-front"))
        level.fixtures[0].center = Vec2(30 * inch, 14 * inch)
        XCTAssertFalse(ids(level).contains("toilet-side"))
        // A vanity 12" in front of the bowl.
        level.fixtures.append(FixtureItem(category: .vanity, center: Vec2(30 * inch, 50 * inch), size: Vec2(30 * inch, 20 * inch)))
        XCTAssertTrue(ids(level).contains("toilet-front"))
    }

    func testOnlyAChangeCanMakeADoorHitSomething() {
        var level = SampleFixtures.rectangularRoom(widthFeet: 6, depthFeet: 8, name: "Bath", type: .bathroom)
        level.walls[0].openings = [WallOpening(kind: .door, centerOffset: 0.6, width: 0.7, height: 2,
                                               swing: DoorSwing(hingeAtStart: true, opensPositiveSide: true))]
        level.fixtures = [FixtureItem(category: .vanity, center: Vec2(0.6, 0.6), size: Vec2(0.5, 0.5))]
        XCTAssertFalse(ids(level).contains("swing"), "it is there today, so it works today")
        level.fixtures[0].changeStatus = .new
        XCTAssertTrue(ids(level).contains("swing"))
        level.fixtures[0].center = Vec2(1.4, 1.8)
        XCTAssertFalse(ids(level).contains("swing"))
    }

    func testTheVisitListKnowsWhatIsMissing() {
        let level = SampleFixtures.apartment()
        let items = VisitChecklist.items(levels: [level], photoRooms: [], measuredRooms: [], photoCount: 0,
                                         unverifiedCritical: 0, hasClient: false)
        XCTAssertTrue(items.contains { $0.title == "Photos of the bathroom" && !$0.isDone })
        XCTAssertTrue(items.first { $0.id == "rooms" }!.isDone)
        let all = Set(level.rooms.map(\.id))
        let done = VisitChecklist.items(levels: [level], photoRooms: all, measuredRooms: all, photoCount: 9,
                                        unverifiedCritical: 0, hasClient: true)
        XCTAssertEqual(done.filter { !$0.isDone }.map(\.id).filter { $0 != "ceiling" && $0 != "missing" }, [])
        XCTAssertEqual(VisitChecklist.items(levels: [], photoRooms: [], measuredRooms: [], photoCount: 0,
                                            unverifiedCritical: 0, hasClient: true).count, 1)
    }
}
