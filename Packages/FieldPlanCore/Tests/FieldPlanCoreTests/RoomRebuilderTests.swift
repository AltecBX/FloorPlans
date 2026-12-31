import XCTest
@testable import FieldPlanCore

/// Wall edits on plans shaped the way a scan delivers them: whole exterior
/// walls with the partitions ending against the middle of them.
final class RoomRebuilderTests: XCTestCase {

    private let ft = UnitConstants.metersPerFoot
    private var sqft: Double { UnitConstants.squareMetersPerSquareFoot }

    private func wall(_ a: (Double, Double), _ b: (Double, Double), thickness: Double = 0.1143) -> Wall {
        Wall(start: Vec2(a.0 * ft, a.1 * ft), end: Vec2(b.0 * ft, b.1 * ft), thickness: thickness,
             source: .lidarScanned, thicknessSource: .measured)
    }

    /// 20' × 10' on centerlines, one partition 8' from the west wall.
    private func scanned() -> LevelGeometry {
        let walls = [wall((0, 0), (20, 0)), wall((20, 0), (20, 10)), wall((20, 10), (0, 10)),
                     wall((0, 10), (0, 0)), wall((8, 0), (8, 10))]
        let whole = RoomShape(name: "Whole", polygon: walls.prefix(4).map(\.start), wallIDs: walls.map(\.id))
        var level = ScanConversion.splitIntoRooms(LevelGeometry(name: "Scan", walls: walls, rooms: [whole]))
        level.rooms.sort { $0.bounds.minX < $1.bounds.minX }
        level.rooms[0].name = "Bath"
        level.rooms[1].name = "Bedroom"
        return level
    }

    private func area(_ level: LevelGeometry, _ name: String) -> Double {
        (level.rooms.first { $0.name == name }?.floorArea ?? 0) / sqft
    }

    /// Face-to-face area between centerlines `w` × `d` feet apart.
    private func clear(_ w: Double, _ d: Double) -> Double {
        let t = 0.1143 / ft
        return (w - t) * (d - t)
    }

    func testRoomsFollowAWallTheScanLeftWhole() {
        let level = scanned()
        XCTAssertEqual(area(level, "Bath"), clear(8, 10), accuracy: 1e-6)

        let partition = EditorEngine.translateWall(in: level, wallID: level.walls[4].id, delta: Vec2(2 * ft, 0))
        XCTAssertEqual(area(partition, "Bath"), clear(10, 10), accuracy: 1e-6)
        XCTAssertEqual(area(partition, "Bedroom"), clear(10, 10), accuracy: 1e-6)

        let east = EditorEngine.translateWall(in: level, wallID: level.walls[1].id, delta: Vec2(3 * ft, 0))
        XCTAssertEqual(area(east, "Bedroom"), clear(15, 10), accuracy: 1e-6)
        XCTAssertEqual(area(east, "Bath"), area(level, "Bath"), accuracy: 1e-12, "the other room was not touched")

        let south = EditorEngine.translateWall(in: level, wallID: level.walls[0].id, delta: Vec2(0, -2 * ft))
        XCTAssertEqual(area(south, "Bath"), clear(8, 12), accuracy: 1e-6)
        XCTAssertEqual(area(south, "Bedroom"), clear(12, 12), accuracy: 1e-6)
        XCTAssertEqual(south.walls[4].start.y, -2 * ft, accuracy: 1e-9, "the partition still reaches the wall")
        // Same rooms, not lookalikes.
        XCTAssertEqual(Set(south.rooms.map(\.id)), Set(level.rooms.map(\.id)))
    }

    func testAnUntouchedSideKeepsItsMeasuredPlace() {
        // A face the scan put 3 mm off its nominal place stays 3 mm off when
        // the opposite wall moves: nothing is re-derived behind the owner.
        var level = scanned()
        let i = level.rooms.firstIndex { $0.name == "Bedroom" }!
        level.rooms[i].polygon = level.rooms[i].polygon.map { $0.y > 5 * ft ? Vec2($0.x, $0.y + 0.003) : $0 }
        let top = level.rooms[i].bounds.maxY
        let moved = EditorEngine.translateWall(in: level, wallID: level.walls[1].id, delta: Vec2(1 * ft, 0))
        XCTAssertEqual(moved.rooms[i].bounds.maxY, top, accuracy: 1e-12)
        XCTAssertEqual(moved.rooms[i].bounds.maxX - level.rooms[i].bounds.maxX, 1 * ft, accuracy: 1e-9)
    }

    func testAWallCannotBePushedThroughARoom() {
        let level = scanned()
        let gone = EditorEngine.translateWall(in: level, wallID: level.walls[4].id, delta: Vec2(-9 * ft, 0))
        XCTAssertEqual(gone, level, "the edit is refused, not half applied")
    }

    func testASidewaysDragDoesNotDisturbTheRestOfThePlan() {
        let level = SampleFixtures.apartment()
        let south = level.walls[0]
        let slid = EditorEngine.slideWall(in: level, wallID: south.id, delta: Vec2(0.5 * ft, -2 * ft))
        let bedroom = { (l: LevelGeometry) in l.rooms.first { $0.name == "Bedroom" }!.floorArea }
        XCTAssertEqual(bedroom(slid), bedroom(level), accuracy: 1e-12)
        XCTAssertEqual(slid.rooms[0].floorArea / sqft, 12 * 18, accuracy: 1e-6)

        // Whole inches when the editor is snapping.
        let inch = UnitConstants.metersPerInch
        let stepped = EditorEngine.slideWall(in: level, wallID: south.id, delta: Vec2(0, -10.4 * inch), step: inch)
        XCTAssertEqual(stepped.walls[0].start.y, -10 * inch, accuracy: 1e-9)
    }

    // MARK: Dividing and joining

    func testDrawingAWallAcrossARoomMakesTwo() {
        var level = scanned()
        level.fixtures = [FixtureItem(category: .bed, center: Vec2(18 * ft, 5 * ft), size: Vec2(1, 1),
                                      roomID: level.rooms[1].id)]
        let bedroom = level.rooms[1]
        // Drawn by finger: both ends a few inches off the walls.
        let (split, added) = EditorEngine.addWall(
            to: level, from: Vec2(15 * ft, 0.3 * ft), to: Vec2(15 * ft, 9.8 * ft), height: 2.44, changeStatus: .new)
        XCTAssertEqual(added.length, 10 * ft, accuracy: 1e-9, "it reaches both walls")
        XCTAssertEqual(split.rooms.count, 3)
        // 7' stays Bedroom with its identity; 5' is the new room.
        XCTAssertEqual(split.rooms.first { $0.id == bedroom.id }!.floorArea / sqft, clear(7, 10), accuracy: 1e-6)
        XCTAssertEqual(area(split, "Bedroom 2"), clear(5, 10), accuracy: 1e-6)
        XCTAssertEqual(split.fixtures[0].roomID, split.rooms.first { $0.name == "Bedroom 2" }!.id)
        XCTAssertTrue(split.rooms.allSatisfy { !$0.wallIDs.isEmpty })

        // A short spur divides nothing.
        let (spur, _) = EditorEngine.addWall(to: level, from: Vec2(15 * ft, 0), to: Vec2(15 * ft, 4 * ft), height: 2.44)
        XCTAssertEqual(spur.rooms, level.rooms)
        // …until a second wall closes the corner off.
        let (closet, _) = EditorEngine.addWall(to: spur, from: Vec2(15 * ft, 4 * ft), to: Vec2(20 * ft, 4 * ft), height: 2.44)
        XCTAssertEqual(closet.rooms.count, 3)
        XCTAssertEqual(area(closet, "Bedroom 2"), clear(5, 4), accuracy: 1e-6)
        // The L that is left is what remains after the closet and its walls.
        XCTAssertEqual(area(closet, "Bedroom"), clear(12, 10) - 5 * 4, accuracy: 1e-6)
    }

    func testClosingALoopMakesARoom() {
        var level = LevelGeometry(name: "Drawn")
        let corners = [Vec2(0, 0), Vec2(4, 0), Vec2(4, 3), Vec2(0, 3)]
        for i in 0..<4 {
            level = EditorEngine.addWall(to: level, from: corners[i], to: corners[(i + 1) % 4], height: 2.6).0
            XCTAssertEqual(level.rooms.count, i == 3 ? 1 : 0)
        }
        XCTAssertEqual(level.rooms[0].floorArea, (4 - 0.1143) * (3 - 0.1143), accuracy: 1e-9)
        XCTAssertEqual(level.rooms[0].ceilingHeight, 2.6)
    }

    func testMergeUsesFinishedFacesAndTheFloorUnderTheWall() {
        let level = scanned()
        let merged = EditorEngine.mergeRooms(in: level, roomA: level.rooms[1].id, roomB: level.rooms[0].id)!
        XCTAssertEqual(merged.rooms.count, 1)
        XCTAssertEqual(area(merged, "Bedroom"), clear(20, 10), accuracy: 1e-6)
        // It stays one room when a wall moves afterwards.
        let wider = EditorEngine.translateWall(in: merged, wallID: merged.walls[1].id, delta: Vec2(1 * ft, 0))
        XCTAssertEqual(area(wider, "Bedroom"), clear(21, 10), accuracy: 1e-6)
    }

    func testMergeAroundACorner() {
        // Bedroom wraps the closet on two sides: no sliver left between them.
        let (closet, _) = EditorEngine.addWall(to: scanned(), from: Vec2(15 * ft, 0), to: Vec2(15 * ft, 4 * ft), height: 2.44)
        let level = EditorEngine.addWall(to: closet, from: Vec2(15 * ft, 4 * ft), to: Vec2(20 * ft, 4 * ft), height: 2.44).0
        let a = level.rooms.first { $0.name == "Bedroom" }!, b = level.rooms.first { $0.name == "Bedroom 2" }!
        for (x, y) in [(a, b), (b, a)] {
            let merged = EditorEngine.mergeRooms(in: level, roomA: x.id, roomB: y.id)
            XCTAssertEqual((merged?.room(withID: x.id)?.floorArea ?? 0) / sqft, clear(12, 10), accuracy: 1e-6)
        }
    }

    func testOpenPlanRoomsStayConnectedToTheirWalls() {
        let level = scanned()
        let id = level.rooms[1].id
        let cut = EditorEngine.splitRoom(in: level, roomID: id, cutA: Vec2(14 * ft, 1 * ft), cutB: Vec2(14 * ft, 9 * ft))!
        XCTAssertTrue(cut.rooms.allSatisfy { !$0.wallIDs.isEmpty })
        let before = area(cut, "Bedroom") + area(cut, "Bedroom 2")
        let moved = EditorEngine.translateWall(in: cut, wallID: cut.walls[0].id, delta: Vec2(0, -1 * ft))
        XCTAssertEqual(area(moved, "Bedroom") + area(moved, "Bedroom 2"), before + (12 - 0.1143 / ft), accuracy: 1e-6)
        // And the split can be taken back.
        let other = cut.rooms.first { $0.name == "Bedroom 2" }!
        let back = EditorEngine.mergeRooms(in: cut, roomA: id, roomB: other.id)
        XCTAssertEqual(back?.room(withID: id)?.floorArea ?? 0, level.rooms[1].floorArea, accuracy: 1e-9)
    }

    func testDeletingAPartitionLeavesTwoRoomsThatMeet() {
        let level = scanned()
        let open = EditorEngine.deleteWall(in: level, wallID: level.walls[4].id)
        XCTAssertEqual(open.rooms.count, 2)
        XCTAssertEqual(area(open, "Bath") + area(open, "Bedroom"), clear(20, 10), accuracy: 1e-6)
        // An outside wall takes nothing with it.
        let outside = EditorEngine.deleteWall(in: level, wallID: level.walls[0].id)
        XCTAssertEqual(outside.rooms.map(\.polygon), level.rooms.map(\.polygon))
    }

    func testStaleRoomsCanBeRebuiltFromTheWalls() {
        // What an older build saved: the wall moved, the room did not.
        var level = scanned()
        level.walls[1].start.x += 3 * ft
        level.walls[1].end.x += 3 * ft
        level.walls[0].end.x += 3 * ft
        level.walls[2].start.x += 3 * ft
        let fixed = RoomRebuilder.roomsFromWalls(in: level)
        XCTAssertEqual(area(fixed, "Bedroom"), clear(15, 10), accuracy: 1e-6)
        XCTAssertEqual(fixed.rooms.map(\.id), level.rooms.map(\.id))
        // Nothing to fix, nothing changed: a face measured 3 mm off nominal
        // is not "corrected" to the nominal thickness.
        var measured = scanned()
        measured.rooms[0].polygon = measured.rooms[0].polygon.map { $0.y > 1 ? Vec2($0.x, $0.y + 0.003) : $0 }
        XCTAssertEqual(RoomRebuilder.roomsFromWalls(in: measured), measured)
    }

    func testAManualDimensionGoesWithItsCorners() {
        var level = SampleFixtures.rectangularRoom(widthFeet: 10, depthFeet: 10)
        level.annotations = [PlanAnnotation(kind: .dimension, position: .zero,
                                            pointA: Vec2(0, 0), pointB: Vec2(10 * ft, 0))]
        let moved = EditorEngine.translateWall(in: level, wallID: level.walls[1].id, delta: Vec2(2 * ft, 0))
        let note = moved.annotations[0]
        XCTAssertEqual(note.pointA!.distance(to: note.pointB!), 12 * ft, accuracy: 1e-9)
    }

    func testACoreInTheMiddleOfARoomFollowsItsWalls() {
        // A 4' x 4' closet standing free in a 20' x 10' room.
        var level = LevelGeometry(name: "Open plan", walls: [
            wall((0, 0), (20, 0)), wall((20, 0), (20, 10)), wall((20, 10), (0, 10)), wall((0, 10), (0, 0)),
            wall((8, 3), (12, 3)), wall((12, 3), (12, 7)), wall((12, 7), (8, 7)), wall((8, 7), (8, 3)),
        ])
        let half = 0.1143 / 2
        func box(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, _ grow: Double) -> [Vec2] {
            [Vec2(x0 * ft - grow, y0 * ft - grow), Vec2(x1 * ft + grow, y0 * ft - grow),
             Vec2(x1 * ft + grow, y1 * ft + grow), Vec2(x0 * ft - grow, y1 * ft + grow)]
        }
        level.rooms = [RoomShape(name: "Loft", polygon: box(0, 0, 20, 10, -half), wallIDs: Array(level.walls.prefix(4).map(\.id)),
                                 holes: [box(8, 3, 12, 7, half)])]
        let before = level.rooms[0].floorArea
        let moved = EditorEngine.slideWall(in: level, wallID: level.walls[5].id, delta: Vec2(1 * ft, 0))
        XCTAssertEqual(before - moved.rooms[0].floorArea, 1 * ft * (4 * ft + 2 * half), accuracy: 1e-9)
        XCTAssertEqual(moved.rooms[0].polygon, level.rooms[0].polygon)
    }

    // MARK: Clear lengths

    func testTypedInsideLengthIsWhatTheRoomMeasures() {
        let level = scanned()
        let bedroom = level.rooms[1]
        // The partition: 10' on centerlines, less half of each wall it meets.
        XCTAssertEqual(ClearLength.clearLength(of: level.walls[1].id, in: level)!, 10 * ft - 0.1143, accuracy: 1e-9)

        for strategy in LengthEditStrategy.allCases {
            let edited = EditorEngine.setClearLength(
                in: level, wallID: level.walls[1].id, roomID: bedroom.id, newLength: 12 * ft, strategy: strategy)!
            XCTAssertEqual(edited.room(withID: bedroom.id)!.bounds.height, 12 * ft, accuracy: 1e-6, "\(strategy)")
            XCTAssertEqual(edited.walls[1].originalLength!, 10 * ft, accuracy: 1e-9)
        }

        // The long south wall is 8'-ish in the bath and 12'-ish in the bedroom.
        let south = level.walls[0].id
        let sides = ClearLength.sides(of: south, in: level)
        XCTAssertEqual(sides.map(\.roomName).sorted(), ["Bath", "Bedroom"])
        XCTAssertFalse(sides.contains { $0.matchesWallEnds })
        // Seen from the bath, a longer wall means the partition moves over.
        let bath = EditorEngine.setClearLength(
            in: level, wallID: south, roomID: level.rooms[0].id, newLength: 9 * ft,
            strategy: sides.first { $0.roomName == "Bath" }!.start.x < 1 ? .moveEnd : .moveStart)!
        XCTAssertEqual(bath.rooms[0].bounds.width, 9 * ft, accuracy: 1e-6)
        XCTAssertEqual(bath.wall(withID: south)!.length, 20 * ft, accuracy: 1e-9, "the outside wall did not move")

        // A partition made longer pushes the wall it runs into.
        let partition = EditorEngine.setClearLength(
            in: level, wallID: level.walls[4].id, roomID: nil, newLength: 11 * ft, strategy: .moveEnd)!
        XCTAssertEqual(partition.rooms[0].bounds.height, 11 * ft, accuracy: 1e-6)
        XCTAssertEqual(partition.rooms[1].bounds.height, 11 * ft, accuracy: 1e-6)

        XCTAssertNil(EditorEngine.setClearLength(
            in: level, wallID: south, roomID: level.rooms[0].id, newLength: 25 * ft, strategy: .moveEnd))
    }

    func testClearLengthReadsAcrossSplitWallRecords() {
        // The sample's living room east side is two wall records, 10' and 6'.
        let level = SampleFixtures.apartment()
        let living = level.rooms[0]
        let kitchen = level.rooms.first { $0.name == "Kitchen" }!
        let wall = level.walls.first { living.wallIDs.contains($0.id) && kitchen.wallIDs.contains($0.id) }!
        XCTAssertEqual(ClearLength.clearLength(of: wall.id, in: level, facing: kitchen.id)!, 10 * ft, accuracy: 1e-9)
        XCTAssertEqual(ClearLength.clearLength(of: wall.id, in: level, facing: living.id)!, 16 * ft, accuracy: 1e-9)
        XCTAssertEqual(ClearLength.sides(of: wall.id, in: level).first?.roomID, kitchen.id, "the side the wall spans")
    }

    // MARK: Openings and status

    func testADemolishedWallComesBackWithItsDoors() {
        var level = SampleFixtures.apartment()
        let id = level.walls[0].id
        let before = level.walls[0].openings
        level = EditorEngine.setWallChangeStatus(in: level, wallID: id, status: .demolish)
        level = EditorEngine.setWallChangeStatus(in: level, wallID: id, status: .existing)
        XCTAssertEqual(level.walls[0].openings, before)
    }

    func testADoorInANewWallIsNew() {
        let (level, wall) = EditorEngine.addWall(
            to: scanned(), from: Vec2(15 * ft, 0), to: Vec2(15 * ft, 10 * ft), height: 2.44, changeStatus: .new)
        let added = EditorEngine.addOpening(in: level, wallID: wall.id, kind: .door, centerOffset: 1, width: 0.8, height: 2)!
        XCTAssertEqual(added.1.changeStatus, .new)
    }

    func testOpeningsAreFittedClearOfEachOtherAndTheWall() {
        var level = SampleFixtures.rectangularRoom(widthFeet: 10, depthFeet: 10)
        let id = level.walls[0].id
        level = EditorEngine.addOpening(in: level, wallID: id, kind: .door, centerOffset: 0.38, width: 0.76, height: 2.03)!.0
        let (two, second) = EditorEngine.addOpening(in: level, wallID: id, kind: .door, centerOffset: 1.5, width: 0.76, height: 2.03)!
        var moved = second
        moved.centerOffset = 0.5
        let nudged = EditorEngine.updateOpening(in: two, wallID: id, opening: moved).walls[0].openings
        XCTAssertEqual(nudged[1].startOffset, nudged[0].endOffset, accuracy: 1e-9)
        moved = second
        moved.height = 5
        XCTAssertEqual(EditorEngine.updateOpening(in: two, wallID: id, opening: moved).walls[0].openings[1].height,
                       two.walls[0].height, accuracy: 1e-9)

        // Shortening the wall slides the doors together, and stops when they
        // no longer fit instead of stacking them.
        let snug = EditorEngine.setWallLength(in: two, wallID: id, newLength: 1.6, strategy: .moveEnd).walls[0]
        XCTAssertEqual(snug.length, 1.6, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(snug.openings[0].endOffset, snug.openings[1].startOffset + 1e-9)
        XCTAssertLessThanOrEqual(snug.openings[1].endOffset, 1.6 + 1e-9)
        XCTAssertEqual(EditorEngine.setWallLength(in: two, wallID: id, newLength: 1.2, strategy: .moveEnd), two)
    }

    func testANewWindowMayReplaceADemolishedDoor() {
        var level = SampleFixtures.rectangularRoom(widthFeet: 10, depthFeet: 10)
        let id = level.walls[0].id
        let door = EditorEngine.addOpening(in: level, wallID: id, kind: .door, centerOffset: 1.5, width: 0.9, height: 2)!
        level = EditorEngine.setOpeningChangeStatus(in: door.0, openingID: door.1.id, status: .demolish)
        XCTAssertNotNil(EditorEngine.addOpening(in: level, wallID: id, kind: .window, centerOffset: 1.5, width: 1.2,
                                                height: 1.2, sillHeight: 0.9, changeStatus: .new))
        XCTAssertNil(EditorEngine.addOpening(in: level, wallID: id, kind: .window, centerOffset: 1.5, width: 1.2,
                                             height: 1.2, sillHeight: 0.9))
    }
}

extension RoomRebuilderTests {
    /// Following each wall and reading the rooms afresh off the walls are two
    /// independent routes to the same floor plan. A few hundred random edits
    /// have to end in the same place by both.
    func testFollowingAndRebuildingAgreeAfterManyEdits() {
        struct Dice: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return state ^ (state >> 31)
            }
        }
        for seed in 0..<40 {
            var dice = Dice(state: UInt64(seed) &* 7919 &+ 13)
            var level = SampleFixtures.apartment()
            for i in level.walls.indices { level.walls[i].thicknessSource = .measured }
            level = RoomRebuilder.roomsFromWalls(in: level, keepingRoomsInStep: false)
            for step in 0..<8 {
                let wall = level.walls[Int.random(in: 0..<level.walls.count, using: &dice)]
                switch Int.random(in: 0..<3, using: &dice) {
                case 0:
                    level = EditorEngine.slideWall(in: level, wallID: wall.id, delta: Vec2(
                        Double.random(in: -1...1, using: &dice), Double.random(in: -1...1, using: &dice)))
                case 1:
                    level = EditorEngine.setWallThickness(
                        in: level, wallID: wall.id, thickness: Double.random(in: 0.08...0.3, using: &dice))
                default:
                    level = EditorEngine.setClearLength(
                        in: level, wallID: wall.id, roomID: nil, newLength: Double.random(in: 0.8...6, using: &dice),
                        strategy: .moveEnd) ?? level
                }
                let fresh = RoomRebuilder.roomsFromWalls(in: level, keepingRoomsInStep: false)
                for (followed, read) in zip(level.rooms, fresh.rooms) {
                    XCTAssertEqual(followed.floorArea, read.floorArea, accuracy: 0.02, "seed \(seed) step \(step) \(followed.name)")
                    XCTAssertTrue(RoomRebuilder.isSound(followed.polygon))
                }
            }
        }
    }
}
