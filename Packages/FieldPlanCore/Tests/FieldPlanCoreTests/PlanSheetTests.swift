import XCTest
@testable import FieldPlanCore

/// The drawing sheet: real scale, readable text, and everything a client or a
/// building department looks for in the corner of the page.
final class PlanSheetTests: XCTestCase {

    private let ft = UnitConstants.metersPerFoot

    private func block(_ title: String = "Demolition Plan") -> PlanTitleBlock {
        PlanTitleBlock(
            projectName: "Maple Street", address: "123 Main St", planTitle: title, totalArea: "560 sq ft",
            dateText: "Aug 30, 2026", preparedBy: "Jerry's Renovations",
            contact: "(555) 010-0100  ·  jerry@example.com",
            clientName: "Dana Whitfield", license: "Lic. #123456", levelName: "First Floor", sheetNumber: "A-2")
    }

    private func texts(_ scene: PlanScene, _ layer: PlanLayerKind? = nil) -> [(text: String, at: Vec2, height: Double)] {
        scene.layers.filter { layer == nil || $0.kind == layer }.flatMap(\.primitives).compactMap {
            if case .text(let s, let p, let h, _, _, _) = $0 { return (s, p, h) }
            return nil
        }
    }

    /// The sample with real wall thickness, a wall out and a vanity in.
    private func renovated() -> LevelGeometry {
        var level = SampleFixtures.apartment()
        for i in level.walls.indices { level.walls[i].thicknessSource = .measured }
        level = RoomRebuilder.roomsFromWalls(in: level, keepingRoomsInStep: false)
        level.northAngle = 0.3
        let partition = level.walls.first { $0.openings.contains { $0.kind == .opening } }!
        level = EditorEngine.setWallChangeStatus(in: level, wallID: partition.id, status: .demolish)
        let toilet = level.fixtures.first { $0.category == .toilet }!
        return EditorEngine.setFixtureChangeStatus(in: level, fixtureID: toilet.id, status: .demolish)
    }

    // MARK: The page

    func testThePageIsPaperAtAScaleOnTheRule() {
        let scene = PlanSheet.scene(for: renovated(), sheet: PlanSheetOptions(titleBlock: block()))
        let sheet = scene.sheet!
        XCTAssertTrue([24, 32, 48, 64, 96, 128, 192].contains(sheet.scaleDenominator))
        // The scene is exactly the page: drawn edge to edge it is to scale.
        XCTAssertEqual(scene.bounds.width * sheet.pointsPerMeter, 612, accuracy: 1e-6)
        XCTAssertEqual(scene.bounds.height * sheet.pointsPerMeter, 792, accuracy: 1e-6)
        // One foot of building on 1/4" scale is a quarter inch of paper.
        XCTAssertEqual(PlanSheet.pointsPerMeter(denominator: 48) * ft, 18, accuracy: 1e-9)

        let svg = SVGExporter.svg(for: scene)
        XCTAssertTrue(svg.contains("width=\"8.500in\" height=\"11.000in\""))
        XCTAssertFalse(svg.contains("dominant-baseline"), "drawing programs ignore it")
    }

    func testNothingPrintsBelowSevenPointsOrOffThePage() {
        var house = LevelGeometry(name: "House")
        for (a, b) in [((0, 0), (60, 0)), ((60, 0), (60, 40)), ((60, 40), (0, 40)), ((0, 40), (0, 0)),
                       ((20, 0), (20, 40)), ((20, 24), (60, 24)), ((23, 24), (23, 40))] as [((Double, Double), (Double, Double))] {
            house = EditorEngine.addWall(to: house, from: Vec2(a.0 * ft, a.1 * ft), to: Vec2(b.0 * ft, b.1 * ft), height: 2.6).0
        }
        for (i, name) in ["Living Room", "Walk-In Closet", "Primary Bedroom", "Kitchen"].enumerated() where i < house.rooms.count {
            house.rooms[i].name = name
        }
        for (level, mode) in [(renovated(), PlanRenderMode.demolition), (renovated(), .proposed), (house, .existing),
                              (SampleFixtures.bathroom(), .existing), (SampleFixtures.irregularRoom(), .existing)] {
            var options = PlanGenerator.Options()
            options.mode = mode
            for trade in [true, false] {
                var sheet = PlanSheetOptions(titleBlock: block())
                sheet.tradeDetail = trade
                let scene = PlanSheet.scene(for: level, options: options, sheet: sheet)
                let k = scene.sheet!.pointsPerMeter
                for text in texts(scene) {
                    XCTAssertGreaterThanOrEqual(text.height * k, 7 - 1e-6, "\"\(text.text)\" on \(level.name)")
                }
                for primitive in scene.layers.flatMap(\.primitives) {
                    let extent = PlanGenerator.extent(of: primitive)
                    XCTAssertTrue(scene.bounds.contains(Vec2(extent.minX, extent.minY))
                                  && scene.bounds.contains(Vec2(extent.maxX, extent.maxY)), "\(primitive)")
                }
            }
        }
    }

    func testAWidePlanTurnsThePage() {
        let wide = SampleFixtures.rectangularRoom(widthFeet: 50, depthFeet: 20)
        XCTAssertTrue(PlanSheet.scene(for: wide, sheet: PlanSheetOptions(titleBlock: block())).sheet!.isLandscape)
        var forced = PlanSheetOptions(titleBlock: block())
        forced.orientation = .portrait
        XCTAssertFalse(PlanSheet.scene(for: wide, sheet: forced).sheet!.isLandscape)
    }

    func testTheTitleBlockSaysWhatTheSheetIs() {
        var options = PlanGenerator.Options()
        options.mode = .demolition
        let all = texts(PlanSheet.scene(for: renovated(), options: options, sheet: PlanSheetOptions(titleBlock: block())), .decor)
            .map(\.text)
        for expected in ["Demolition Plan", "First Floor", "123 Main St", "Client: Dana Whitfield", "Aug 30, 2026",
                         "Jerry's Renovations", "(555) 010-0100", "Lic. #123456", "A-2", "N", "Remove", "Existing to stay"] {
            XCTAssertTrue(all.contains(expected), "\(expected) missing from \(all)")
        }
        XCTAssertTrue(all.contains { $0.hasPrefix("Scale ") && $0.hasSuffix("= 1'-0\"") }, "\(all)")
        // The plain picture under a listing says it too.
        options.titleBlock = block()
        let plain = texts(PlanGenerator.scene(for: renovated(), options: options), .decor).map(\.text)
        XCTAssertTrue(plain.contains { $0.contains("Demolition Plan") && $0.contains("Aug 30, 2026") }, "\(plain)")
    }

    // MARK: Dimensions and marks

    func testTradeStringsLocateOpeningsAndPartitions() {
        // 20' × 10' outside faces, partition 8' along, one 3' window.
        let t = 0.1143
        func wall(_ a: Vec2, _ b: Vec2) -> Wall { Wall(start: a, end: b, thickness: t, thicknessSource: .measured) }
        let w = 20 * ft - t, d = 10 * ft - t
        var walls = [wall(Vec2(0, 0), Vec2(w, 0)), wall(Vec2(w, 0), Vec2(w, d)), wall(Vec2(w, d), Vec2(0, d)),
                     wall(Vec2(0, d), Vec2(0, 0)), wall(Vec2(8 * ft - t / 2, 0), Vec2(8 * ft - t / 2, d))]
        walls[0].openings = [WallOpening(kind: .window, centerOffset: 14 * ft - t / 2, width: 3 * ft, height: 1.2)]
        var options = PlanGenerator.Options()
        options.showDimensions = true
        options.dimensionDetail = .trade
        let level = LevelGeometry(name: "L", walls: walls)
        let dims = texts(PlanGenerator.scene(for: level, options: options), .dimensions).map(\.text)
        // Openings: 12' 6", 3' 0", 4' 6". Partitions: 8' 0" + 12' 0", printed
        // once although the partition meets both sides. Overall: 20' and 10'.
        XCTAssertEqual(dims.sorted(), ["12' 6\"", "3' 0\"", "4' 6\"", "8' 0\"", "12' 0\"", "20' 0\"", "10' 0\""].sorted())
    }

    func testDimensionFiguresDoNotPrintOverEachOther() {
        let scene = PlanSheet.scene(for: renovated(), sheet: PlanSheetOptions(titleBlock: block()))
        let boxes = (scene.layer(.dimensions)?.primitives ?? []).filter { if case .text = $0 { return true }; return false }
            .map { PlanGenerator.extent(of: $0) }
        XCTAssertGreaterThan(boxes.count, 12)
        for i in boxes.indices {
            for j in boxes.indices where j > i {
                let dx = min(boxes[i].maxX, boxes[j].maxX) - max(boxes[i].minX, boxes[j].minX)
                let dy = min(boxes[i].maxY, boxes[j].maxY) - max(boxes[i].minY, boxes[j].minY)
                XCTAssertFalse(dx > 1e-6 && dy > 1e-6, "figures \(i) and \(j) overlap")
            }
        }
    }

    func testMarksMatchTheScheduleAcrossLevels() {
        let levels = SampleFixtures.multiFloorHouse()
        var sheet = PlanSheetOptions(titleBlock: block())
        sheet.scheduleLevels = levels
        let shown = Set(texts(PlanSheet.scene(for: levels[1], sheet: sheet), .labels).map(\.text))
        let rows = OpeningSchedule.rows(levels: levels).filter { $0.levelName == levels[1].name }
        XCTAssertFalse(rows.isEmpty)
        for row in rows { XCTAssertTrue(shown.contains(row.mark), "\(row.mark) missing") }
        XCTAssertFalse(shown.contains("D1"), "D1 is on the first floor")
    }

    // MARK: Labels

    func testLabelsStayInsideTheirRooms() {
        let levels = [SampleFixtures.apartment(), SampleFixtures.bathroom(), renovated(),
                      SampleFixtures.rectangularRoom(widthFeet: 5, depthFeet: 11, name: "Primary Bathroom", type: .bathroom),
                      SampleFixtures.rectangularRoom(widthFeet: 4, depthFeet: 12, name: "Walk-In Closet", type: .walkInCloset)]
        for level in levels {
            for mode in PlanRenderMode.allCases {
                var options = PlanGenerator.Options()
                options.mode = mode
                for primitive in PlanGenerator.scene(for: level, options: options).layer(.labels)?.primitives ?? [] {
                    let box = PlanGenerator.extent(of: primitive)
                    XCTAssertTrue(level.rooms.contains { room in
                        room.bounds.expanded(by: 0.12).contains(Vec2(box.minX, box.minY))
                            && room.bounds.expanded(by: 0.12).contains(Vec2(box.maxX, box.maxY))
                    }, "\(primitive) crosses a wall on \(level.name)")
                }
            }
        }
    }

    func testARoomTooSmallForItsSizeIsListedBesideThePlan() {
        var level = renovated()
        level.rooms[level.rooms.firstIndex { $0.type == .bathroom }!].name = "Guest Bathroom"
        var options = PlanGenerator.Options()
        options.mode = .proposed
        let scene = PlanSheet.scene(for: level, options: options, sheet: PlanSheetOptions(titleBlock: block()))
        let all = texts(scene).map(\.text).joined(separator: "\n")
        for room in PlanGenerator.roomsAsDrawn(in: level, mode: .proposed) {
            let size = PlanGenerator.sizeText(for: room, options: { var o = options; o.exactRoomDimensions = true; return o }())!
            XCTAssertTrue(all.contains(size), "\(room.name) \(size) appears nowhere")
        }
    }

    // MARK: Renovation work

    func testNotesSayWhatTheMarksMean() {
        var level = renovated()
        let door = level.walls.flatMap(\.openings).first { $0.kind == .door }!
        level = EditorEngine.setOpeningChangeStatus(in: level, openingID: door.id, status: .demolish)
        let demolition = PlanKeyNotes.notes(for: level, mode: .demolition, marks: [door.id: "D1"])
        XCTAssertTrue(demolition.contains { $0.text.hasPrefix("Remove wall, ") })
        XCTAssertTrue(demolition.contains { $0.text == "Remove door D1 and frame" })
        XCTAssertTrue(demolition.contains { $0.text == "Remove toilet" })
        let proposed = PlanKeyNotes.notes(for: level, mode: .proposed, marks: [door.id: "D1"])
        XCTAssertEqual(proposed.map(\.text), ["Close up opening of removed door D1, finish both sides"])
        XCTAssertTrue(PlanKeyNotes.notes(for: level, mode: .existing).isEmpty)
    }

    func testAClosedDoorwayIsDrawnAsNewWork() {
        var level = SampleFixtures.apartment()
        XCTAssertFalse(level.hasRenovationWork)
        let door = level.walls.flatMap(\.openings).first { $0.kind == .door }!
        level = EditorEngine.setOpeningChangeStatus(in: level, openingID: door.id, status: .demolish)
        XCTAssertTrue(level.hasRenovationWork, "a job that only closes a door still needs its plans")
        var options = PlanGenerator.Options()
        options.mode = .proposed
        let infill = PlanGenerator.scene(for: level, options: options).layer(.newConstruction)
        XCTAssertEqual(infill?.primitives.count, 1)
        XCTAssertEqual(PlanGenerator.extent(of: infill!.primitives[0]).width, door.width, accuracy: 1e-9)

        // Widened instead of closed: only the leftovers would be walled up.
        let wall = level.walls.first { $0.openings.contains { $0.id == door.id } }!
        let wider = EditorEngine.addOpening(in: level, wallID: wall.id, kind: .opening, centerOffset: door.centerOffset,
                                            width: door.width + 0.05, height: 2.1, changeStatus: .new)!.0
        XCTAssertFalse(PlanKeyNotes.notes(for: wider, mode: .proposed).contains { $0.text.hasPrefix("Close up") })
        options.mode = .demolition
        XCTAssertNil(PlanGenerator.scene(for: wider, options: options).layer(.newConstruction))
    }

    func testARoomNotYetDividedIsStillOneRoomOnTheExistingPlan() {
        var level = SampleFixtures.rectangularRoom(widthFeet: 20, depthFeet: 10, name: "Bedroom", type: .bedroom)
        level = EditorEngine.addWall(to: level, from: Vec2(8 * ft, 0), to: Vec2(8 * ft, 10 * ft), height: 2.44,
                                     changeStatus: .new).0
        XCTAssertEqual(level.rooms.count, 2)
        var options = PlanGenerator.Options()
        let existing = texts(PlanGenerator.scene(for: level, options: options), .labels).map(\.text)
        XCTAssertEqual(existing, ["Bedroom", "20'0\" x 10'0\""])
        XCTAssertEqual(PlanGenerator.floorArea(of: level, mode: .existing), 200 * ft * ft, accuracy: 1e-9)
        options.mode = .proposed
        XCTAssertTrue(texts(PlanGenerator.scene(for: level, options: options), .labels).contains { $0.text == "Bedroom 2" })
    }

    func testALongNoteDoesNotRunOffTheSheet() {
        var level = SampleFixtures.rectangularRoom(widthFeet: 10, depthFeet: 10)
        let text = "Verify existing gas line location before ordering range"
        level.annotations = [PlanAnnotation(kind: .note, text: text, position: Vec2(9 * ft, 5 * ft))]
        let scene = PlanGenerator.scene(for: level)
        for primitive in scene.layer(.annotations)!.primitives {
            XCTAssertLessThan(PlanGenerator.extent(of: primitive).maxX, scene.bounds.maxX)
        }
    }

    // MARK: Files other programs open

    func testDXFKeepsThePlansOwnOrigin() {
        // The same corner lands on the same spot whatever else is on the page.
        let level = SampleFixtures.rectangularRoom(widthFeet: 10, depthFeet: 10)
        let plain = DXFExporter.dxf(for: PlanGenerator.scene(for: level))
        let sheet = DXFExporter.dxf(for: PlanSheet.scene(for: level, sheet: PlanSheetOptions(titleBlock: block())))
        // The east wall's body: 120" less and plus half of 4 1/2".
        for dxf in [plain, sheet] {
            XCTAssertTrue(dxf.contains("\n10\n117.7500\n"), "centerline at 120 inches")
            XCTAssertTrue(dxf.contains("\n10\n122.2500\n"))
        }
        XCTAssertTrue(plain.contains("1 drawing unit = 1 inch"))
    }

    func testCSVOpensInASpreadsheetAsNumbersAndText() {
        let csv = CSVExporter.roomSchedule(levels: [SampleFixtures.apartment()])
        let lines = csv.split(separator: "\n")
        XCTAssertTrue(lines[0].contains("Floor Area (sq ft)"), "\(lines[0])")
        XCTAssertTrue(lines[1].contains(",192.0,192.0,56.0,"), "\(lines[1])")
        XCTAssertEqual(CSVExporter.row(["- verify width", "=1+1", "-4.5", "11' 5\""]), "'- verify width,'=1+1,-4.5,\"11' 5\"\"\"\n")
        XCTAssertEqual(Array(CSVExporter.fileData("José").prefix(3)), [0xEF, 0xBB, 0xBF])
        let metric = CSVExporter.contractorQuantities(levels: [SampleFixtures.apartment()], formatter: UnitFormatter(system: .meters))
        XCTAssertTrue(metric.contains("Volume (m³)"))
    }
}
