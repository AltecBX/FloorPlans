import XCTest
@testable import FieldPlanCore

final class RoomFacesTests: XCTestCase {

    private let ft = UnitConstants.metersPerFoot
    private let sqft = UnitConstants.squareMetersPerSquareFoot

    /// Two 10' × 10' rooms side by side under ONE 20' south wall, with a
    /// partition between them. Returned walls: south, east, north, west, partition.
    private func twoRooms() -> LevelGeometry {
        let south = SampleFixtures.wall(0, 0, 20, 0)
        let east = SampleFixtures.wall(20, 0, 20, 10)
        let north = SampleFixtures.wall(20, 10, 0, 10)
        let west = SampleFixtures.wall(0, 10, 0, 0)
        let partition = SampleFixtures.wall(10, 0, 10, 10)
        let left = RoomShape(
            name: "Left", type: .bedroom, polygon: SampleFixtures.polygonFeet([(0, 0), (10, 0), (10, 10), (0, 10)]),
            wallIDs: [south.id, partition.id, north.id, west.id])
        let right = RoomShape(
            name: "Right", type: .bathroom, polygon: SampleFixtures.polygonFeet([(10, 0), (20, 0), (20, 10), (10, 10)]),
            wallIDs: [south.id, east.id, north.id, partition.id])
        return LevelGeometry(name: "L", walls: [south, east, north, west, partition], rooms: [left, right])
    }

    func testAnOpeningComesOffOnlyTheRoomItIsIn() {
        var level = twoRooms()
        // On the shared 20' wall, 4' from the start: the left room only.
        level.walls[0].openings = [SampleFixtures.window(atFeet: 4)]
        let left = RoomCalculations.compute(room: level.rooms[0], in: level)
        let right = RoomCalculations.compute(room: level.rooms[1], in: level)
        XCTAssertEqual(left.windowCount, 1)
        XCTAssertEqual(right.windowCount, 0)
        XCTAssertEqual(left.netWallArea / sqft, 320 - 12, accuracy: 0.01)
        XCTAssertEqual(right.netWallArea / sqft, 320, accuracy: 0.01)
    }

    func testADoorBetweenTwoRoomsIsOneDoorAndTwoFaces() {
        var level = twoRooms()
        level.walls[4].openings = [SampleFixtures.door(atFeet: 5)]
        XCTAssertEqual(RoomCalculations.compute(room: level.rooms[0], in: level).doorCount, 1)
        XCTAssertEqual(RoomCalculations.compute(room: level.rooms[1], in: level).doorCount, 1)
        XCTAssertEqual(ProjectSummaryStats.compute(levels: [level]).totalDoors, 1)
        XCTAssertEqual(ContractorSummary.compute(levels: [level]).doorCount, 1)

        let item = TakeoffItem(category: .doorCasing, selections: level.rooms.map { SurfaceSelection(roomID: $0.id) })
        XCTAssertEqual(TakeoffCalculator.line(for: item, levels: [level]).baseQuantity, 1)
    }

    func testTheFinishedJobLeavesOutWhatComesOut() {
        var level = twoRooms()
        level.walls[4].changeStatus = .demolish
        let now = RoomCalculations.compute(room: level.rooms[0], in: level, phase: .existing)
        let done = RoomCalculations.compute(room: level.rooms[0], in: level, phase: .finished)
        XCTAssertEqual(now.grossWallArea / sqft, 320, accuracy: 0.01)
        XCTAssertEqual(done.grossWallArea / sqft, 240, accuracy: 0.01, "the partition's side is gone")
        XCTAssertEqual(done.baseMoldingLength / ft, 30, accuracy: 0.01)
        XCTAssertEqual(done.openSideLength / ft, 10, accuracy: 0.01)
        XCTAssertEqual(done.floorArea, now.floorArea)
    }

    func testANewPartitionInsideARoomIsPaintedOnBothSides() {
        var level = twoRooms()
        var stub = SampleFixtures.wall(3, 5, 7, 5)
        stub.changeStatus = .new
        level.walls.append(stub)
        let now = RoomCalculations.compute(room: level.rooms[0], in: level, phase: .existing)
        let done = RoomCalculations.compute(room: level.rooms[0], in: level, phase: .finished)
        XCTAssertEqual(now.grossWallArea / sqft, 320, accuracy: 0.01)
        XCTAssertEqual(done.grossWallArea / sqft, 320 + 2 * 4 * 8, accuracy: 0.01)
    }

    func testAMeasuredCeilingMovesTheWalls() {
        var level = SampleFixtures.rectangularRoom(widthFeet: 10, depthFeet: 10)
        level.rooms[0].ceilingHeight = 9 * ft
        level.rooms[0].ceilingHeightSource = .calculated
        XCTAssertEqual(RoomCalculations.compute(room: level.rooms[0], in: level).grossWallArea / sqft, 320, accuracy: 0.01)
        level.rooms[0].ceilingHeightSource = .laserVerified
        XCTAssertEqual(RoomCalculations.compute(room: level.rooms[0], in: level).grossWallArea / sqft, 360, accuracy: 0.01)
        // A half wall stays a half wall.
        level.walls[0].height = 4 * ft
        XCTAssertEqual(RoomCalculations.compute(room: level.rooms[0], in: level).grossWallArea / sqft, 40 + 270, accuracy: 0.01)
    }

    func testBuiltInsHideBaseboardButADoorIsNotHiddenTwice() {
        var level = SampleFixtures.rectangularRoom(widthFeet: 10, depthFeet: 10, type: .kitchen)
        // 6' of base cabinet flat on the south wall, 2' in from the corner.
        level.fixtures = [SampleFixtures.fixture(.cabinetBase, centerFeet: (5, 1), sizeFeet: (6, 2))]
        var calc = RoomCalculations.compute(room: level.rooms[0], in: level)
        XCTAssertEqual(calc.builtInBaseLength / ft, 6, accuracy: 0.01)
        XCTAssertEqual(calc.baseMoldingLength / ft, 40, accuracy: 0.01)
        // A doorway overlapping it by a foot is already out of the run.
        level.walls[0].openings = [SampleFixtures.passage(atFeet: 1, widthFeet: 4)]
        calc = RoomCalculations.compute(room: level.rooms[0], in: level)
        XCTAssertEqual(calc.builtInBaseLength / ft, 5, accuracy: 0.05)
        // An island touches no wall.
        level.fixtures = [SampleFixtures.fixture(.cabinetBase, centerFeet: (5, 5), sizeFeet: (6, 2))]
        XCTAssertEqual(RoomCalculations.compute(room: level.rooms[0], in: level).builtInBaseLength, 0)
    }

    func testTheRoomsOfAScannedStylePlanAddUp() {
        // Rooms on the finished faces, walls on centerlines 4 1/2" thick.
        let t = 0.1143
        var level = twoRooms()
        level.rooms[0].polygon = [Vec2(t / 2, t / 2), Vec2(10 * ft - t / 2, t / 2),
                                  Vec2(10 * ft - t / 2, 10 * ft - t / 2), Vec2(t / 2, 10 * ft - t / 2)]
        level.rooms[0].wallIDs = []
        let calc = RoomCalculations.compute(room: level.rooms[0], in: level)
        XCTAssertEqual(calc.baseMoldingLength, calc.perimeter, accuracy: 1e-6)
        XCTAssertEqual(calc.openSideLength, 0, accuracy: 1e-9)
    }

    func testEveryDoorAndWindowOfTheSampleApartmentLandsInItsRooms() {
        let level = SampleFixtures.apartment()
        let faces = level.rooms.flatMap { RoomFaces.compute(room: $0, in: level).faces }
        for wall in level.walls {
            for opening in wall.openings {
                let seen = faces.flatMap(\.openings).filter { $0.isCounted && $0.opening.id == opening.id }.count
                XCTAssertTrue((1...2).contains(seen), "\(opening.kind) seen \(seen) times")
            }
        }
        let total = faces.reduce(0) { $0 + $1.length }
        XCTAssertEqual(total, level.rooms.reduce(0) { $0 + $1.perimeter }, accuracy: 1e-6)
    }
}

final class WallElevationTests: XCTestCase {

    private let ft = UnitConstants.metersPerFoot

    func testTheDrawingReadsAsSeenFromInside() throws {
        var level = SampleFixtures.rectangularRoom(widthFeet: 12, depthFeet: 10)
        // South wall runs west to east. From inside, facing south, west is on
        // the RIGHT: a door 2' from the west corner is 7' from the left one.
        level.walls[0].openings = [SampleFixtures.door(atFeet: 3.5, widthFeet: 3)]
        level.fixtures = [SampleFixtures.fixture(.vanity, centerFeet: (9, 1), sizeFeet: (3, 2))]
        let walls = WallElevation.compute(room: level.rooms[0], in: level)
        XCTAssertEqual(walls.map(\.name), ["Wall A", "Wall B", "Wall C", "Wall D"])
        let south = try XCTUnwrap(walls.first { $0.boxes.contains { $0.kind == .door } })
        XCTAssertEqual(south.length / ft, 12, accuracy: 1e-6)
        let door = try XCTUnwrap(south.boxes.first { $0.kind == .door })
        XCTAssertEqual(door.x / ft, 7, accuracy: 1e-6)
        XCTAssertEqual(door.y, 0)
        let vanity = try XCTUnwrap(south.boxes.first { $0.kind == .fixture })
        XCTAssertEqual(vanity.x / ft, 1.5, accuracy: 1e-6)
        XCTAssertEqual(south.stations.map { ($0 / ft * 10).rounded() / 10 }, [0, 1.5, 4.5, 7, 10, 12])
    }

    func testTwoRecordsOfOneStraightWallAreOneDrawing() {
        let level = SampleFixtures.apartment()
        let bedroom = level.rooms.first { $0.name == "Bedroom" }!
        // South side is two wall records, east side is two.
        XCTAssertEqual(WallElevation.compute(room: bedroom, in: level).count, 4)
    }
}

final class ScannedFaceQuantityTests: XCTestCase {

    private let ft = UnitConstants.metersPerFoot
    private let sqft = UnitConstants.squareMetersPerSquareFoot

    func testAGableIsNotARectangle() {
        var level = SampleFixtures.rectangularRoom(widthFeet: 10, depthFeet: 10)
        let wall = level.walls[0]
        // A 10' wall, 8' at the peak, triangular above 4': 60 sq ft of 80.
        level.walls[0].scannedFaces = [ScannedFace(surfaceID: UUID(), start: wall.start, end: wall.end,
                                                   height: wall.height, area: 60 * sqft)]
        let calc = RoomCalculations.compute(room: level.rooms[0], in: level)
        XCTAssertEqual(calc.grossWallArea / sqft, 300, accuracy: 0.01)
        let wainscot = RoomFaces.compute(room: level.rooms[0], in: level).faces.reduce(0) { $0 + $1.netArea(upTo: 4 * ft) }
        XCTAssertEqual(wainscot / sqft, 160, accuracy: 0.01, "the bottom 4' is all there")
    }

    func testEachRoomGetsItsOwnCeilingOnASharedWall() {
        var level = SampleFixtures.rectangularRoom(widthFeet: 10, depthFeet: 10)
        let wall = level.walls[0]                     // room is on its left
        let inside = wall.direction.perpendicular * 0.05
        level.walls[0].height = 9 * ft
        level.walls[0].scannedFaces = [
            ScannedFace(surfaceID: UUID(), start: wall.start + inside, end: wall.end + inside, height: 7.5 * ft),
            ScannedFace(surfaceID: UUID(), start: wall.start - inside, end: wall.end - inside, height: 9 * ft),
        ]
        level.rooms[0].ceilingHeightSource = .calculated
        let faces = RoomFaces.compute(room: level.rooms[0], in: level).faces
        XCTAssertEqual(faces.first { $0.wallID == wall.id }!.height / ft, 7.5, accuracy: 0.001)
        // Typing a height over it wins.
        level.walls[0].height = 8.2 * ft
        XCTAssertEqual(RoomFaces.compute(room: level.rooms[0], in: level).faces.first { $0.wallID == wall.id }!.height / ft, 8.2, accuracy: 0.001)
    }

    func testAPassThroughKeepsTheWallAndTheBaseboardUnderIt() {
        var level = SampleFixtures.rectangularRoom(widthFeet: 10, depthFeet: 10)
        level.walls[0].openings = [WallOpening(kind: .opening, centerOffset: 5 * ft, width: 4 * ft, height: 3 * ft, sillHeight: 3.5 * ft)]
        let calc = RoomCalculations.compute(room: level.rooms[0], in: level)
        XCTAssertEqual(calc.baseMoldingLength / ft, 40, accuracy: 0.001)
        XCTAssertEqual(calc.netWallArea / sqft, 320 - 12, accuracy: 0.01)
    }
}
