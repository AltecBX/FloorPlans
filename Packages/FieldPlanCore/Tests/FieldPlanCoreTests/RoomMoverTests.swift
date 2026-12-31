import XCTest
@testable import FieldPlanCore

/// Putting a second visit's rooms where they belong.
final class RoomMoverTests: XCTestCase {

    private let ft = UnitConstants.metersPerFoot
    private let t = 0.1143

    /// A room of clear size w × d at `origin`, walls all round it.
    private func room(_ name: String, at origin: Vec2, _ w: Double, _ d: Double) -> LevelGeometry {
        let clear = [Vec2(0, 0), Vec2(w, 0), Vec2(w, d), Vec2(0, d)].map { $0 + origin }
        let lines = GeometryOps.insetPolygon(clear, by: -t / 2)!
        let walls = (0..<4).map { i in
            Wall(start: lines[i], end: lines[(i + 1) % 4], thickness: t, source: .lidarScanned, thicknessSource: .assumed)
        }
        var level = LevelGeometry(name: "L", walls: walls)
        level.rooms = [RoomShape(name: name, polygon: clear, wallIDs: walls.map(\.id))]
        return level
    }

    /// Kitchen 4 × 3 with a door on its right wall; bedroom 3.5 × 3 scanned on
    /// another day, off to the side and 7° out, with the same door.
    private func twoVisits() -> LevelGeometry {
        var kitchen = room("Kitchen", at: .zero, 4, 3)
        kitchen.walls[1].openings = [WallOpening(kind: .door, centerOffset: 1 + t / 2, width: 0.8, height: 2)]
        var bedroom = room("Bedroom", at: Vec2(4 + t, 0), 3.5, 3)
        bedroom.walls[3].openings = [WallOpening(kind: .door, centerOffset: 2 + t / 2, width: 0.8, height: 2)]
        bedroom.fixtures = [FixtureItem(category: .bed, center: Vec2(6, 1.5), size: Vec2(1.5, 2), roomID: bedroom.rooms[0].id)]
        bedroom.annotations = [PlanAnnotation(kind: .note, text: "Outlet", position: Vec2(6, 0.5)),
                               PlanAnnotation(kind: .dimension, position: Vec2(6, 1), pointA: Vec2(5, 1), pointB: Vec2(7, 1))]
        var level = kitchen
        level.walls += bedroom.walls
        level.rooms += bedroom.rooms
        level.fixtures = bedroom.fixtures
        level.annotations = bedroom.annotations
        let away = RigidMotion(rotation: GeometryAngle.radians(7), about: Vec2(6, 1.5)).then(RigidMotion(translation: Vec2(0.2, 0.1)))
        return EditorEngine.moveRooms(in: level, roomIDs: [level.rooms[1].id], by: away)
    }

    private func dimensions(_ level: LevelGeometry) -> [Double] {
        var out: [Double] = []
        for room in level.rooms {
            out += [room.floorArea, room.perimeter]
            let p = room.polygon
            for i in p.indices { out.append(p[i].distance(to: p[(i + 1) % p.count])) }
        }
        for wall in level.walls {
            out.append(wall.length)
            for opening in wall.openings { out += [opening.centerOffset, opening.width] }
        }
        for note in level.annotations {
            if let a = note.pointA, let b = note.pointB { out.append(a.distance(to: b)) }
        }
        return out
    }

    func testAMoveChangesNoDimension() {
        let level = SampleFixtures.apartment()
        let ids = Set([level.rooms[0].id, level.rooms[1].id])
        var motion = RigidMotion.identity
        for i in 0..<25 {
            motion = motion.then(RigidMotion(rotation: 0.37 * Double(i), about: Vec2(3, 1)))
                .then(RigidMotion(translation: Vec2(1.7, -0.9)))
        }
        let moved = EditorEngine.moveRooms(in: level, roomIDs: ids, by: motion)
        XCTAssertNotEqual(moved, level)
        for (a, b) in zip(dimensions(level), dimensions(moved)) { XCTAssertEqual(a, b, accuracy: 1e-9) }

        // …and it can be taken back exactly.
        let back = EditorEngine.moveRooms(in: moved, roomIDs: ids, by: motion.inverse)
        for (a, b) in zip(level.rooms.flatMap(\.polygon), back.rooms.flatMap(\.polygon)) {
            XCTAssertEqual(a.distance(to: b), 0, accuracy: 1e-9)
        }
    }

    func testOnlyWhatBelongsToTheRoomsMoves() {
        let level = SampleFixtures.apartment()
        let living = level.rooms[0]
        let group = EditorEngine.roomGroup(in: level, roomIDs: [living.id])
        XCTAssertFalse(group.wallIDs.isEmpty)
        XCTAssertFalse(group.sharedWallIDs.isEmpty)
        let moved = EditorEngine.moveRooms(in: level, roomIDs: [living.id], by: RigidMotion(translation: Vec2(-5, 0)))
        for (before, after) in zip(level.walls, moved.walls) {
            let expected = group.wallIDs.contains(before.id) ? before.start + Vec2(-5, 0) : before.start
            XCTAssertEqual(after.start.distance(to: expected), 0, accuracy: 1e-12)
        }
        XCTAssertEqual(moved.rooms.dropFirst().map(\.polygon), level.rooms.dropFirst().map(\.polygon))
        // The sofa goes; the bed next door does not.
        for category in [FixtureCategory.sofa, .bed] {
            let shift = moved.fixtures.first { $0.category == category }!.center - level.fixtures.first { $0.category == category }!.center
            XCTAssertEqual(shift.x, category == .sofa ? -5 : 0, accuracy: 1e-12)
        }
    }

    func testRoomsSnapSquareAndOneWallApart() {
        let level = twoVisits()
        let id = level.rooms[1].id
        let snap = EditorEngine.snapForRooms(in: level, roomIDs: [id])!
        XCTAssertEqual(snap.fit, .sharedWall)
        let placed = EditorEngine.moveRooms(in: level, roomIDs: [id], by: snap.motion)
        let bedroom = placed.rooms[1].bounds
        XCTAssertEqual(bedroom.minX, 4 + t, accuracy: 1e-9, "one wall thickness between the faces")
        XCTAssertEqual(bedroom.width, 3.5, accuracy: 1e-9, "square to the kitchen again")
        XCTAssertEqual(bedroom.minY, 0, accuracy: 1e-9, "and lined up with its front wall")

        // Put down a wall's thickness further out, it stands back to back.
        let apart = EditorEngine.moveRooms(in: placed, roomIDs: [id], by: RigidMotion(translation: Vec2(t + 0.02, 0)))
        let double = EditorEngine.snapForRooms(in: apart, roomIDs: [id])!
        XCTAssertEqual(double.fit, .backToBack)
        XCTAssertEqual(EditorEngine.moveRooms(in: apart, roomIDs: [id], by: double.motion).rooms[1].bounds.minX,
                       4 + 2 * t, accuracy: 1e-9)

        // Nothing near, nothing happens.
        let far = EditorEngine.moveRooms(in: placed, roomIDs: [id], by: RigidMotion(translation: Vec2(5, 0)))
        XCTAssertNil(EditorEngine.snapForRooms(in: far, roomIDs: [id]))
    }

    func testCoincidingWallsBecomeOne() {
        let level = twoVisits()
        let id = level.rooms[1].id
        let snap = EditorEngine.snapForRooms(in: level, roomIDs: [id])!
        let placed = EditorEngine.moveRooms(in: level, roomIDs: [id], by: snap.motion)
        let (joined, count) = EditorEngine.joiningWalls(in: placed, roomIDs: [id])
        XCTAssertEqual(count, 1)
        XCTAssertEqual(joined.walls.count, 7)
        XCTAssertEqual(joined.walls.flatMap(\.openings).count, 1, "one door, not one from each side")
        XCTAssertEqual(joined.rooms.map(\.polygon), placed.rooms.map(\.polygon))
        XCTAssertTrue(joined.rooms[1].wallIDs.contains(level.walls[1].id), "the bedroom now has the kitchen's wall")

        // From here on it is one plan: that wall moves both rooms.
        let moved = EditorEngine.slideWall(in: joined, wallID: level.walls[1].id, delta: Vec2(0.3, 0))
        XCTAssertEqual(moved.rooms[0].bounds.width, 4.3, accuracy: 1e-9)
        XCTAssertEqual(moved.rooms[1].bounds.width, 3.2, accuracy: 1e-9)
    }

    func testWallBeyondTheSharedPartIsKept() {
        // A 5 m deep bedroom beside the 3 m kitchen: 2 m of its wall is its own.
        var level = room("Kitchen", at: .zero, 4, 3)
        let deep = room("Bedroom", at: Vec2(4 + t, 0), 3.5, 5)
        level.walls += deep.walls
        level.rooms += deep.rooms
        let (joined, count) = EditorEngine.joiningWalls(in: level, roomIDs: [level.rooms[1].id])
        XCTAssertEqual(count, 1)
        XCTAssertEqual(joined.walls.count, 8)
        let faces = RoomFaces.compute(room: joined.rooms[1], in: joined)
        XCTAssertEqual(faces.openSideLength, 0, accuracy: 1e-6, "the bedroom is still closed all round")
        XCTAssertEqual(faces.faces.reduce(0) { $0 + $1.length }, 17, accuracy: 1e-6)
    }

    func testEverythingFromOneVisitGoesTogether() {
        var level = SampleFixtures.apartment()
        let first = Set(level.rooms.map(\.id))
        let annex = room("Studio", at: Vec2(9, 0), 4, 3)
        level.walls += annex.walls
        level.rooms += annex.rooms
        XCTAssertEqual(EditorEngine.connectedRooms(to: annex.rooms[0].id, in: level), [annex.rooms[0].id])
        XCTAssertEqual(EditorEngine.connectedRooms(to: level.rooms[0].id, in: level), first)
    }

    func testQuarterTurnsKeepARoomSquareToThePage() {
        let level = room("Den", at: Vec2(1, 2), 4, 3)
        let turn = RigidMotion(rotation: .pi / 2, about: level.rooms[0].bounds.center)
        let turned = EditorEngine.moveRooms(in: level, roomIDs: [level.rooms[0].id], by: turn)
        XCTAssertEqual(turned.rooms[0].bounds.width, 3, accuracy: 1e-12)
        XCTAssertEqual(turned.rooms[0].bounds.height, 4, accuracy: 1e-12)
    }
}
