import XCTest
@testable import FieldPlanCore

// MARK: - Plans whose answer is known
//
// Each test draws a building from its finished faces, hands the scanner's view
// of it to the pipeline, and asks for the same rooms back. The faces are
// exact, so anything lost on the way was lost by the code.

/// The scanner's view of rooms given by their finished faces.
enum ScanDraft {
    static let ft = UnitConstants.metersPerFoot
    static let inch = UnitConstants.metersPerInch

    static func world(_ p: Vec2, _ y: Double) -> Vec3 { Vec3(p.x, y, -p.y) }

    static func rect(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> [Vec2] {
        [Vec2(x0, y0), Vec2(x1, y0), Vec2(x1, y1), Vec2(x0, y1)]
    }

    static func face(_ a: Vec2, _ b: Vec2, height: Double = 2.44, id: UUID = UUID()) -> ScannedSurfaceDTO {
        let d = (b - a).normalized
        return ScannedSurfaceDTO(id: id, kind: .wall, center: world(a.midpoint(b), height / 2), xAxis: Vec3(d.x, 0, -d.y),
                                 width: a.distance(to: b), height: height, confidenceLevel: 2)
    }

    static func floor(_ outline: [Vec2]) -> ScannedSurfaceDTO {
        let box = Rect2(containing: outline)
        return ScannedSurfaceDTO(kind: .floor, center: world(box.center, 0), xAxis: Vec3(1, 0, 0),
                                 width: box.width, height: box.height, polygonCorners: outline.map { world($0, 0) })
    }

    static func opening(_ kind: ScannedSurfaceKind, at p: Vec2, along d: Vec2, width: Double = 0.76,
                        height: Double = 2.03, bottom: Double = 0, on wall: UUID?) -> ScannedSurfaceDTO {
        ScannedSurfaceDTO(kind: kind, center: world(p, bottom + height / 2), xAxis: Vec3(d.x, 0, -d.y),
                          width: width, height: height, parentID: wall)
    }

    /// One capture covering `rooms`, with `floor` as the scanner's floor.
    static func capture(_ rooms: [[Vec2]], floor outline: [Vec2]? = nil, name: String? = nil,
                        heights: [Double] = [], extra: [ScannedSurfaceDTO] = []) -> ScannedRoomDTO {
        var surfaces: [ScannedSurfaceDTO] = []
        for (r, room) in rooms.enumerated() {
            for i in room.indices {
                surfaces.append(face(room[i], room[(i + 1) % room.count], height: r < heights.count ? heights[r] : 2.44))
            }
        }
        return ScannedRoomDTO(suggestedName: name, surfaces: surfaces + [floor(outline ?? rooms[0])] + extra)
    }

    static func plan(_ captures: [ScannedRoomDTO], into level: LevelGeometry = LevelGeometry(name: "L")) -> LevelGeometry {
        ScanConversion.merge(ScanConversion.convert(rooms: captures), into: level)
    }
}

/// A floor cut into rooms by partitions of different thicknesses, each ending
/// wherever it meets another: every kind of T-junction, on any bearing.
private struct GeneratedFloor {
    struct Room { var polygon: [Vec2]; var faceIDs: [UUID] }
    var outline: [Vec2]
    var rooms: [Room]
    /// Seen from both sides: (room, side, room, side, centre along each face).
    var doors: [(room: Int, side: Int, at: Vec2, direction: Vec2)] = []
    var doorCount = 0

    init(seed: UInt64) {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        func random(_ lo: Double, _ hi: Double) -> Double {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return lo + (hi - lo) * Double(state % 100_000) / 100_000
        }
        let width = random(7, 14), depth = random(6, 11)
        var cells = [Rect2(minX: 0, minY: 0, maxX: width, maxY: depth)]
        for _ in 0..<5 {
            guard let i = cells.indices.max(by: { cells[$0].width * cells[$0].height < cells[$1].width * cells[$1].height }) else { break }
            let cell = cells[i]
            let thickness = [3.5, 4.5, 4.5, 5.5, 8, 12, 16][Int(random(0, 6.999))] * ScanDraft.inch
            let isVertical = cell.width > cell.height
            let long = max(cell.width, cell.height)
            guard long > 3.2 + thickness else { break }
            let cut = random(1.3, long - 1.3 - thickness)
            cells.remove(at: i)
            if isVertical {
                cells.append(Rect2(minX: cell.minX, minY: cell.minY, maxX: cell.minX + cut, maxY: cell.maxY))
                cells.append(Rect2(minX: cell.minX + cut + thickness, minY: cell.minY, maxX: cell.maxX, maxY: cell.maxY))
            } else {
                cells.append(Rect2(minX: cell.minX, minY: cell.minY, maxX: cell.maxX, maxY: cell.minY + cut))
                cells.append(Rect2(minX: cell.minX, minY: cell.minY + cut + thickness, maxX: cell.maxX, maxY: cell.maxY))
            }
        }
        let bearing = random(0, 6.28)
        func turn(_ p: Vec2) -> Vec2 { p.rotated(by: bearing) }
        rooms = cells.map { c in
            Room(polygon: ScanDraft.rect(c.minX, c.minY, c.maxX, c.maxY).map(turn), faceIDs: (0..<4).map { _ in UUID() })
        }
        outline = ScanDraft.rect(0, 0, width, depth).map(turn)
        // A door between every two rooms with a wall's width between them and
        // room for a door in it.
        for a in cells.indices {
            for b in cells.indices {
                let gapX = cells[b].minX - cells[a].maxX, gapY = cells[b].minY - cells[a].maxY
                let y = (max(cells[a].minY, cells[b].minY), min(cells[a].maxY, cells[b].maxY))
                let x = (max(cells[a].minX, cells[b].minX), min(cells[a].maxX, cells[b].maxX))
                if gapX > 0, gapX < 0.42, y.1 - y.0 > 1.0 {
                    let mid = (y.0 + y.1) / 2, d = turn(Vec2(0, 1))
                    doors.append((a, 1, turn(Vec2(cells[a].maxX, mid)), d))
                    doors.append((b, 3, turn(Vec2(cells[b].minX, mid)), d))
                    doorCount += 1
                } else if gapY > 0, gapY < 0.42, x.1 - x.0 > 1.0 {
                    let mid = (x.0 + x.1) / 2, d = turn(Vec2(1, 0))
                    doors.append((a, 2, turn(Vec2(mid, cells[a].maxY)), d))
                    doors.append((b, 0, turn(Vec2(mid, cells[b].minY)), d))
                    doorCount += 1
                }
            }
        }
    }

    /// How far off each end of each face is, for a scanner that is not exact.
    var error = 0.0

    private func surfaces(of r: Int) -> [ScannedSurfaceDTO] {
        let room = rooms[r]
        var state = UInt64(r + 1) &* 0x9E37_79B9_7F4A_7C15
        func off() -> Vec2 {
            func next() -> Double {
                state ^= state << 13; state ^= state >> 7; state ^= state << 17
                return (Double(state % 2001) / 1000 - 1) * error
            }
            return Vec2(next(), next())
        }
        return (0..<4).map { ScanDraft.face(room.polygon[$0] + off(), room.polygon[($0 + 1) % 4] + off(), id: room.faceIDs[$0]) }
            + doors.filter { $0.room == r }.map {
                ScanDraft.opening(.door, at: $0.at, along: $0.direction, on: room.faceIDs[$0.side])
            }
    }

    var separateCaptures: [ScannedRoomDTO] {
        rooms.indices.map { ScannedRoomDTO(surfaces: surfaces(of: $0) + [ScanDraft.floor(rooms[$0].polygon)]) }
    }
    var oneCapture: ScannedRoomDTO {
        ScannedRoomDTO(surfaces: rooms.indices.flatMap(surfaces) + [ScanDraft.floor(outline)])
    }
}

final class GeneratedLayoutTests: XCTestCase {

    private func check(_ level: LevelGeometry, against floor: GeneratedFloor, _ what: String) {
        XCTAssertEqual(level.rooms.count, floor.rooms.count, "\(what): rooms")
        for truth in floor.rooms {
            let c = GeometryOps.centroid(truth.polygon)
            guard let room = level.rooms.first(where: { GeometryOps.polygonContains($0.polygon, c) }) else {
                XCTFail("\(what): a room is missing"); continue
            }
            XCTAssertEqual(room.floorArea, GeometryOps.area(truth.polygon), accuracy: 0.001, "\(what): area")
            let size = GeometryOps.orientedExtents(room.polygon)!, real = GeometryOps.orientedExtents(truth.polygon)!
            XCTAssertEqual(size.width, real.width, accuracy: 0.001, "\(what): width")
            XCTAssertEqual(size.depth, real.depth, accuracy: 0.001, "\(what): depth")
        }
        XCTAssertEqual(level.walls.flatMap(\.openings).count, floor.doorCount, "\(what): each door once")
        XCTAssertEqual(Set(level.walls.map(\.id)).count, level.walls.count, "\(what): wall ids")
        let ids = Set(level.walls.map(\.id))
        for room in level.rooms { XCTAssertTrue(room.wallIDs.allSatisfy(ids.contains), "\(what): dangling wall") }
        XCTAssertTrue(WallGraph(walls: level.walls).overlappingPairs().isEmpty, "\(what): one wall drawn twice")
        XCTAssertNil(level.scanWarnings, "\(what): \(level.scanWarnings?.map(\.message) ?? [])")
    }

    /// Faces a quarter inch off at either end: the same rooms and doors, and
    /// no measurement further out than the scanner's own error.
    func testScannedImperfectly() {
        for seed in 1...100 as ClosedRange<UInt64> {
            var floor = GeneratedFloor(seed: seed)
            floor.error = 0.006
            for (what, level) in [("rough separate", ScanDraft.plan(floor.separateCaptures)),
                                  ("rough walk", ScanDraft.plan([floor.oneCapture]))] {
                XCTAssertEqual(level.rooms.count, floor.rooms.count, "\(what) \(seed): rooms")
                XCTAssertEqual(level.walls.flatMap(\.openings).count, floor.doorCount, "\(what) \(seed): each door once")
                for truth in floor.rooms {
                    let c = GeometryOps.centroid(truth.polygon)
                    guard let room = level.rooms.first(where: { GeometryOps.polygonContains($0.polygon, c) }),
                          let size = GeometryOps.orientedExtents(room.polygon),
                          let real = GeometryOps.orientedExtents(truth.polygon) else { continue }
                    XCTAssertEqual(size.width, real.width, accuracy: 0.03, "\(what) \(seed): width")
                    XCTAssertEqual(size.depth, real.depth, accuracy: 0.03, "\(what) \(seed): depth")
                }
            }
        }
    }

    func testScannedRoomByRoom() {
        for seed in 1...100 as ClosedRange<UInt64> {
            let floor = GeneratedFloor(seed: seed)
            check(ScanDraft.plan(floor.separateCaptures), against: floor, "separate \(seed)")
        }
    }

    func testScannedInOneWalk() {
        for seed in 1...100 as ClosedRange<UInt64> {
            let floor = GeneratedFloor(seed: seed)
            check(ScanDraft.plan([floor.oneCapture]), against: floor, "one walk \(seed)")
        }
    }

    func testScannedOverSeveralVisits() {
        for seed in 1...100 as ClosedRange<UInt64> {
            let floor = GeneratedFloor(seed: seed)
            var level = LevelGeometry(name: "L")
            let captures = floor.separateCaptures
            for capture in captures { level = ScanDraft.plan([capture], into: level) }
            check(level, against: floor, "visits \(seed)")
            // And the first room once more.
            level = ScanDraft.plan([captures[0]], into: level)
            check(level, against: floor, "rescan \(seed)")
        }
    }
}

// MARK: - Situations with one right answer

final class ScanSituationTests: XCTestCase {
    private let ft = ScanDraft.ft
    private let inch = ScanDraft.inch

    private func squareFeet(_ m2: Double) -> Double { m2 / UnitConstants.squareMetersPerSquareFoot }
    private func rect(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> [Vec2] {
        ScanDraft.rect(x0 * ft, y0 * ft, x1 * ft, y1 * ft)
    }
    private func areas(_ level: LevelGeometry) -> [Double] { level.rooms.map { squareFeet($0.floorArea) }.sorted() }

    // MARK: One wall, several rooms

    func testAHallWallIsOneWallAndItsDoorsAreCountedOnce() {
        let t = 4.5 * inch, y = 3.5 * ft, side = Vec2(1, 0)
        func door(_ x: Double, _ y: Double) -> ScannedSurfaceDTO { ScanDraft.opening(.door, at: Vec2(x * ft, y), along: side, on: nil) }
        let hall = ScanDraft.capture([ScanDraft.rect(0, 0, 20 * ft, y)], name: "Hall", extra: [door(5, y), door(15, y)])
        let one = ScanDraft.capture([ScanDraft.rect(0, y + t, 10 * ft - t / 2, y + 10 * ft)], extra: [door(5, y + t)])
        let two = ScanDraft.capture([ScanDraft.rect(10 * ft + t / 2, y + t, 20 * ft, y + 10 * ft)], extra: [door(15, y + t)])
        let level = ScanDraft.plan([hall, one, two])
        XCTAssertEqual(OpeningSchedule.rows(levels: [level]).count, 2)
        let shared = level.walls.filter { $0.openings.count == 2 }
        XCTAssertEqual(shared.count, 1)
        XCTAssertEqual(shared[0].scannedFaces?.count, 3, "every face it was seen from")
        XCTAssertTrue(level.rooms.allSatisfy { $0.wallIDs.contains(shared[0].id) })
    }

    func testAWallThatChangesThicknessKeepsBoth() {
        // A 4 1/2" partition that carries on as an 8" plumbing wall.
        let hall = ScanDraft.capture([ScanDraft.rect(0, 0, 20 * ft, 4 * ft)], name: "Hall")
        let thin = ScanDraft.capture([ScanDraft.rect(0, 4 * ft + 4.5 * inch, 9.8 * ft, 12 * ft)])
        let thick = ScanDraft.capture([ScanDraft.rect(10.2 * ft, 4 * ft + 8 * inch, 20 * ft, 12 * ft)])
        let level = ScanDraft.plan([hall, thin, thick])
        let along = level.walls.filter { abs($0.direction.y) < 0.01 && $0.midpoint.y > 4 * ft && $0.midpoint.y < 5 * ft }
        XCTAssertEqual(along.map { ($0.thickness / inch * 10).rounded() / 10 }.sorted(), [4.5, 8])
        XCTAssertTrue(along.allSatisfy { $0.thicknessSource == .measured })
        let ids = Set(level.rooms.first { $0.name == "Hall" }!.wallIDs)
        XCTAssertTrue(along.allSatisfy { ids.contains($0.id) }, "the hall sees both")
    }

    func testAShallowClosetIsNotAThickWall() {
        let level = ScanDraft.plan([ScanDraft.capture([ScanDraft.rect(0, 0, 4 * ft, 16 * inch)], name: "Linen")])
        XCTAssertEqual(level.walls.count, 4)
        XCTAssertFalse(level.walls.contains { $0.thicknessSource == .measured })
    }

    func testRoomsEitherSideOfABearingWall() {
        for thickness in [5.0, 12, 15, 17] {
            let t = thickness * inch, p = 4.5 * inch, d = 12 * ft
            let rooms = [ScanDraft.rect(0, 0, 10 * ft - p / 2, d), ScanDraft.rect(10 * ft + p / 2, 0, 20 * ft, d),
                         ScanDraft.rect(0, d + t, 20 * ft, d + t + 10 * ft)]
            let level = ScanDraft.plan([ScanDraft.capture(rooms, floor: ScanDraft.rect(0, 0, 20 * ft, d + t + 10 * ft))])
            let found = areas(level)
            XCTAssertEqual(found.count, 3, "\(thickness) in")
            XCTAssertEqual(found.reduce(0, +), squareFeet(rooms.reduce(0) { $0 + GeometryOps.area($1) }), accuracy: 0.01, "\(thickness) in")
        }
    }

    func testAJogKeepsBothDepths() {
        for jog in [1.0, 2, 3, 4, 6] {
            let p = 4.5 * inch, x = 10 * ft, w = 22 * ft, d = 12 * ft, o = jog * inch
            let rooms = [ScanDraft.rect(0, 0, x, d), ScanDraft.rect(x + p, o, w, d)]
            let outline = [Vec2(0, 0), Vec2(x + p / 2, 0), Vec2(x + p / 2, o), Vec2(w, o), Vec2(w, d), Vec2(0, d)]
            let level = ScanDraft.plan([ScanDraft.capture(rooms, floor: outline)])
            XCTAssertEqual(level.rooms.count, 2, "\(jog) in")
            let depths = level.rooms.map { $0.bounds.height }.sorted()
            XCTAssertEqual(depths[0], d - o, accuracy: 1e-6, "\(jog) in")
            XCTAssertEqual(depths[depths.count - 1], d, accuracy: 1e-6, "\(jog) in")
        }
    }

    func testAnAngledPartition() {
        for degrees in [45.0, 60, 75] {
            let angle = GeometryAngle.radians(degrees), d = 10 * ft, w = 24 * ft, foot = 14 * ft
            let run = d / tan(angle), half = 4.5 * inch / 2 / sin(angle)
            let left = [Vec2(0, 0), Vec2(foot - half, 0), Vec2(foot - half - run, d), Vec2(0, d)]
            let right = [Vec2(foot + half, 0), Vec2(w, 0), Vec2(w, d), Vec2(foot + half - run, d)]
            let found = ScanDraft.plan([ScanDraft.capture([left, right], floor: ScanDraft.rect(0, 0, w, d))]).rooms.map(\.floorArea).sorted()
            XCTAssertEqual(found.count, 2)
            XCTAssertEqual(found[0], min(GeometryOps.area(left), GeometryOps.area(right)), accuracy: 1e-6, "\(degrees)")
            XCTAssertEqual(found.reduce(0, +), GeometryOps.area(left) + GeometryOps.area(right), accuracy: 1e-6, "\(degrees)")
        }
    }

    // MARK: Splitting

    /// 20 × 15 ft with 11 ft of the south wall never captured, and two closed
    /// 3 × 3 closets in a corner.
    private func openGreatRoom() -> ScannedRoomDTO {
        func wall(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> ScannedSurfaceDTO {
            ScanDraft.face(Vec2(x0 * ft, y0 * ft), Vec2(x1 * ft, y1 * ft))
        }
        return ScannedRoomDTO(suggestedName: "Great Room", surfaces: [
            wall(20, 0, 20, 15), wall(20, 15, 0, 15), wall(0, 15, 0, 0), wall(14, 0, 20, 0),
            wall(17, 0, 17, 6), wall(17, 3, 20, 3), wall(17, 6, 20, 6), ScanDraft.floor(rect(0, 0, 20, 15)),
        ])
    }

    func testARoomThatDoesNotCloseIsNotReplacedByItsClosets() {
        let merged = ScanConversion.merging(ScanConversion.convert(rooms: [openGreatRoom()]), into: LevelGeometry(name: "L"))
        XCTAssertEqual(merged.level.rooms.map(\.name), ["Great Room"])
        XCTAssertEqual(areas(merged.level)[0], 300, accuracy: 0.1)
        XCTAssertEqual(merged.warnings.map(\.kind), [.roomNotSplit])
        XCTAssertEqual(squareFeet(merged.warnings[0].area ?? 0), 282, accuracy: 1)
        XCTAssertEqual(merged.level.scanWarnings, merged.warnings, "still there when the plan is opened again")
    }

    func testFloorTheRoomsDoNotExplainIsReported() {
        // Two rooms, and a strip of floor along one side that is in neither.
        let p = 4.5 * inch
        let rooms = [ScanDraft.rect(0, 0, 10 * ft, 12 * ft), ScanDraft.rect(10 * ft + p, 0, 20 * ft, 12 * ft)]
        let merged = ScanConversion.merging(
            ScanConversion.convert(rooms: [ScanDraft.capture(rooms, floor: rect(0, -1, 20, 12))]), into: LevelGeometry(name: "L"))
        XCTAssertEqual(merged.level.rooms.count, 2)
        XCTAssertEqual(merged.warnings.map(\.kind), [.unaccountedArea])
        XCTAssertEqual(squareFeet(merged.warnings[0].area ?? 0), 20, accuracy: 1)
    }

    func testANewScanLeavesNamedRoomsAlone() {
        var level = ScanDraft.plan([ScanDraft.capture([rect(0, 0, 12, 10)], name: "Primary Bedroom")])
        level.rooms[0].ceilingHeight = 9 * ft
        level.rooms[0].ceilingHeightSource = .laserVerified
        let before = level.rooms[0]
        let p = 4.5 * inch / ft
        let later = ScanDraft.capture([rect(30, 0, 40, 12), rect(40 + p, 0, 50, 12)], floor: rect(30, 0, 50, 12))
        level = ScanDraft.plan([later], into: level)
        XCTAssertEqual(level.rooms.count, 3)
        XCTAssertEqual(level.room(withID: before.id), before)
    }

    func testTheNameGivenToACaptureStaysOnItsMainRoom() {
        let p = 4.5 * inch / ft
        let capture = ScanDraft.capture([rect(0, 0, 14, 12), rect(14 + p, 0, 18, 12)], floor: rect(0, 0, 18, 12), name: "Primary Bedroom")
        let level = ScanDraft.plan([capture])
        XCTAssertEqual(level.rooms.first { $0.name == "Primary Bedroom" }.map { squareFeet($0.floorArea) } ?? 0, 168, accuracy: 0.1)
        XCTAssertEqual(level.rooms.count, 2)
    }

    func testACoreStandingInARoomIsNotItsFloor() {
        let core = rect(10, 6, 20, 14)
        let level = ScanDraft.plan([ScanDraft.capture([rect(0, 0, 30, 20), core])])
        XCTAssertEqual(areas(level).reduce(0, +), 600, accuracy: 0.01)
        XCTAssertEqual(areas(level), [80, 520], accuracy: 0.01)
        let around = level.rooms.first { $0.holes != nil }!
        XCTAssertFalse(GeometryOps.polygonContains(core, around.labelPoint), "its label is on its own floor")
        // It moves and turns with the plan.
        let turned = LevelRegistration.rotated(LevelRegistration.translated(level, by: Vec2(3, 1)), by: 1, about: .zero)
        XCTAssertEqual(areas(turned).reduce(0, +), 600, accuracy: 0.01)
        XCTAssertTrue(GeometryOps.polygonContains(turned.rooms.first { $0.holes != nil }!.polygon, turned.rooms.first { $0.holes != nil }!.holes![0][0]))
    }

    func testARoomScannedInsideAnotherIsNotCountedTwice() {
        let level = ScanDraft.plan([ScanDraft.capture([rect(0, 0, 30, 20)], name: "Loft"), ScanDraft.capture([rect(10, 6, 20, 14)], name: "Bath")])
        XCTAssertEqual(squareFeet(level.rooms.first { $0.name == "Loft" }!.floorArea), 520, accuracy: 0.1)
        XCTAssertEqual(squareFeet(level.rooms.first { $0.name == "Bath" }!.floorArea), 80, accuracy: 0.1)
    }

    func testTheSameFloorScannedTwiceIsReported() {
        let once = ScanDraft.plan([ScanDraft.capture([rect(0, 0, 12, 10)], name: "Den")])
        let twice = ScanDraft.plan([ScanDraft.capture([rect(0, 0, 12, 10)], name: "Office")], into: once)
        XCTAssertEqual(twice.scanWarnings?.map(\.kind), [.overlappingRooms])
        XCTAssertEqual(squareFeet(twice.scanWarnings?.first?.area ?? 0), 120, accuracy: 2)
        XCTAssertEqual(twice.walls.count, 4, "the walls are the same walls")
    }

    func testEachSideOfAPartitionKeepsItsCeiling() {
        // A bath under a dropped ceiling in the corner of a 9 ft room.
        let p = 4.5 * inch / ft
        let main = [Vec2(5 + p, 0), Vec2(20, 0), Vec2(20, 20), Vec2(0, 20), Vec2(0, 8 + p), Vec2(5 + p, 8 + p)].map { $0 * ft }
        let level = ScanDraft.plan([ScanDraft.capture([rect(0, 0, 5, 8), main], floor: rect(0, 0, 20, 20), heights: [7.5 * ft, 9 * ft])])
        let rooms = level.rooms.sorted { $0.floorArea < $1.floorArea }
        XCTAssertEqual(rooms[0].ceilingHeight ?? 0, 7.5 * ft, accuracy: 1e-9)
        XCTAssertEqual(rooms[1].ceilingHeight ?? 0, 9 * ft, accuracy: 1e-9)
    }

    func testALongExteriorWallBoundsEveryRoomAlongIt() {
        let p = 4.5 * inch
        let south = UUID()
        let outer = rect(0, 0, 30, 12)
        let walls = (0..<4).map { ScanDraft.face(outer[$0], outer[($0 + 1) % 4], id: $0 == 0 ? south : UUID()) }
        let partition = [10 * ft - p / 2, 10 * ft + p / 2].map { ScanDraft.face(Vec2($0, 0), Vec2($0, 12 * ft)) }
        let level = ScanDraft.plan([ScannedRoomDTO(surfaces: walls + partition + [ScanDraft.floor(outer)])])
        XCTAssertEqual(level.rooms.count, 2)
        XCTAssertEqual(level.rooms.map(\.wallIDs.count), [4, 4])
        XCTAssertTrue(level.rooms.allSatisfy { $0.wallIDs.contains(south) })
    }

    // MARK: Coming back later

    func testTheOtherSideOfAPartitionScannedLaterMeasuresIt() {
        let t = 4.5 * inch
        let a = ScanDraft.capture([rect(0, 0, 12, 10)], name: "A")
        let b = ScanDraft.capture([ScanDraft.rect(12 * ft + t, 0, 24 * ft, 10 * ft)], name: "B")
        let level = ScanDraft.plan([b], into: ScanDraft.plan([a]))
        XCTAssertEqual(level.walls.count, 7)
        let shared = level.walls.filter { $0.thicknessSource == .measured }
        XCTAssertEqual(shared.count, 1)
        XCTAssertEqual(shared[0].thickness, t, accuracy: 1e-9)
        XCTAssertTrue(level.rooms.allSatisfy { $0.wallIDs.contains(shared[0].id) })
        XCTAssertEqual(shared[0].thickness, ScanDraft.plan([a, b]).walls.first { $0.thicknessSource == .measured }!.thickness, accuracy: 1e-9)
    }

    func testAWallCorrectedByHandIsNotMovedByALaterScan() {
        let t = 4.5 * inch
        var level = ScanDraft.plan([ScanDraft.capture([rect(0, 0, 12, 10)], name: "A")])
        let east = level.walls.firstIndex { $0.midpoint.x > 12 * ft }!
        level.walls[east].thickness = t
        level.walls[east].thicknessSource = .edited
        level.walls[east].start.x = 12 * ft + t / 2
        level.walls[east].end.x = 12 * ft + t / 2
        let corrected = level.walls[east]
        level = ScanDraft.plan([ScanDraft.capture([ScanDraft.rect(12 * ft + t, 0, 24 * ft, 10 * ft)], name: "B")], into: level)
        let after = level.wall(withID: corrected.id)!
        XCTAssertEqual(after.start, corrected.start)
        XCTAssertEqual(after.end, corrected.end)
        XCTAssertEqual(after.thickness, t)
        XCTAssertEqual(level.walls.count, 7, "and the new face is its other side, not another wall")
        XCTAssertTrue(level.rooms.first { $0.name == "B" }!.wallIDs.contains(corrected.id))
    }

    func testRescanningARoomKeepsTheWallItsNeighbourSaw() {
        let t = 4.5 * inch
        let a = ScanDraft.capture([rect(0, 0, 12, 10)], name: "A")
        let b = ScanDraft.capture([ScanDraft.rect(12 * ft + t, 0, 24 * ft, 10 * ft)], name: "B")
        let level = ScanDraft.plan([a], into: ScanDraft.plan([b, a]))
        XCTAssertEqual(level.walls.count, 7)
        for room in level.rooms {
            XCTAssertEqual(room.wallIDs.count, 4)
            XCTAssertTrue(room.wallIDs.allSatisfy { level.wall(withID: $0) != nil })
        }
    }

    func testImportingASplitCaptureAgainChangesNothing() {
        let p = 4.5 * inch / ft
        let capture = ScanDraft.capture([rect(0, 0, 8, 12), rect(8 + p, 0, 20, 12)], floor: rect(0, 0, 20, 12))
        var level = ScanDraft.plan([capture])
        level.rooms[0].name = "Study"
        level.rooms[0].ceilingHeight = 9 * ft
        level.rooms[0].ceilingHeightSource = .laserVerified
        let again = ScanDraft.plan([capture], into: level)
        XCTAssertEqual(again.rooms.count, 2)
        XCTAssertEqual(again.walls.count, level.walls.count)
        XCTAssertEqual(Set(again.walls.map(\.id)).count, again.walls.count)
        XCTAssertEqual(areas(again).reduce(0, +), areas(level).reduce(0, +), accuracy: 1e-6)
        let study = again.room(withID: level.rooms[0].id)
        XCTAssertEqual(study?.name, "Study", "a rename survives")
        XCTAssertEqual(study?.ceilingHeight ?? 0, 9 * ft, accuracy: 1e-9, "and so does a laser")
        XCTAssertNil(again.scanWarnings)
    }

    func testTwoWallsWithOneIDDoNotCrash() {
        let wall = Wall(start: .zero, end: Vec2(3, 0))
        let room = RoomShape(name: "R", polygon: rect(0, 0, 10, 10), wallIDs: [wall.id])
        XCTAssertEqual(LevelGeometry(name: "L", walls: [wall, wall], rooms: [room]).walls(for: room).count, 1)
    }

    // MARK: Openings and heights

    func testADoorInACurvedWallKeepsItsWidth() {
        let radius = 8 * ft, sweep = 1.2, id = UUID()
        let middle = -radius * cos(sweep / 2)
        var wall = ScannedSurfaceDTO(id: id, kind: .wall, center: Vec3(0, 1.22, 0), xAxis: Vec3(1, 0, 0),
                                     width: 2 * radius * sin(sweep / 2), height: 2.44)
        wall.transform = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 1.22, 0, 1]
        wall.curve = ScannedCurveDTO(center: Vec2(0, middle), radius: radius, startAngle: .pi / 2 + sweep / 2, endAngle: .pi / 2 - sweep / 2)
        let door = ScannedSurfaceDTO(kind: .door, center: Vec3(0, 1.0, middle + radius), xAxis: Vec3(1, 0, 0),
                                     width: 36 * inch, height: 2.03, parentID: id)
        let result = ScanConversion.convert(rooms: [ScannedRoomDTO(surfaces: [wall, door])])
        let host = result.walls.first { !$0.openings.isEmpty }!
        XCTAssertEqual(host.openings[0].width, 36 * inch, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(host.length, 36 * inch)
        XCTAssertGreaterThan(result.walls.count, 2, "the rest still follows the curve")
        XCTAssertFalse(result.issues.contains { $0.kind == .openingWiderThanWall })
    }

    func testAnOpeningIsNeverTrimmedToItsWall() {
        let wall = UUID()
        let room = ScannedRoomDTO(surfaces: [
            ScanDraft.face(.zero, Vec2(0.6, 0), id: wall),
            ScanDraft.opening(.door, at: Vec2(0.3, 0), along: Vec2(1, 0), width: 0.9, on: wall),
        ])
        let result = ScanConversion.convert(rooms: [room])
        XCTAssertEqual(result.walls[0].openings[0].width, 0.9)
        XCTAssertTrue(result.issues.contains { $0.kind == .openingWiderThanWall }, "somebody should look")
    }

    func testAPassThroughHasASill() {
        func sill(_ bottom: Double) -> Double {
            let capture = ScanDraft.capture([rect(0, 0, 12, 10)], extra: [
                ScanDraft.opening(.opening, at: Vec2(6 * ft, 0), along: Vec2(1, 0), width: 5 * ft, height: 3 * ft, bottom: bottom, on: nil)])
            return ScanDraft.plan([capture]).walls.flatMap(\.openings)[0].sillHeight
        }
        XCTAssertEqual(sill(3 * ft), 3 * ft, accuracy: 1e-9)
        XCTAssertEqual(sill(0.04), 0, "a cased opening reaches the floor")
    }

    func testAGableIsNotARectangle() {
        let outline = rect(0, 0, 12, 20)
        var capture = ScanDraft.capture([outline], name: "Attic", heights: [10 * ft])
        let a = outline[0], b = outline[1]
        capture.surfaces[0].polygonCorners = [
            ScanDraft.world(a, 0), ScanDraft.world(b, 0), ScanDraft.world(b, 5 * ft),
            ScanDraft.world(a.midpoint(b), 10 * ft), ScanDraft.world(a, 5 * ft)]
        let gable = capture.surfaces[0].id
        let merged = ScanConversion.merging(ScanConversion.convert(rooms: [capture]), into: LevelGeometry(name: "L"))
        let wall = merged.level.wall(withID: gable)!
        XCTAssertEqual(squareFeet(wall.scannedFaces?.first?.area ?? 0), 90, accuracy: 0.01)
        XCTAssertEqual(wall.profileFill, 0.75, accuracy: 1e-6)
        XCTAssertEqual(wall.height, 10 * ft, accuracy: 1e-9, "the height is still what was measured")
        XCTAssertEqual(merged.warnings.map(\.kind), [.nonRectangularWall])
        // A doorway notched out of the outline is not a gable.
        var notched = capture
        notched.surfaces[0].polygonCorners = [(0, 0), (3, 0), (3, 7), (6, 7), (6, 0), (12, 0), (12, 10), (0, 10)]
            .map { ScanDraft.world(Vec2($0.0 * ft, 0), $0.1 * ft) }
        XCTAssertTrue(ScanConversion.convert(rooms: [notched]).issues.isEmpty)
    }

    // MARK: What the laser is compared with

    func testAWallIsComparedByItsFaceNotItsCenterline() {
        let level = ScanDraft.plan([ScanDraft.capture([rect(0, 0, 12, 10)], name: "Den")])
        let wall = level.walls.first { abs($0.direction.x) > 0.9 }!
        XCTAssertGreaterThan(wall.length, 12.4 * ft, "the centerline runs through both corners")
        let lengths = ValidationPrefill.options(for: .wall(wall.id), in: level)[0].measurements
        XCTAssertEqual(lengths.canonical ?? 0, 12 * ft, accuracy: 1e-9)
        XCTAssertEqual(lengths.roomPlan ?? 0, 12 * ft, accuracy: 1e-9)
    }

    func testALaterSessionDoesNotRescoreEarlierRooms() {
        let first = UUID(), second = UUID()
        var level = ScanDraft.plan([ScanDraft.capture([rect(0, 0, 12, 10)], name: "A")])
        level = EvidenceAttachment.attach(to: level, grid: nil, trackingNormalFraction: 1, sessionID: first)
        let before = level
        level = ScanDraft.plan([ScanDraft.capture([rect(20, 0, 30, 10)], name: "B")], into: level)
        level = EvidenceAttachment.attach(to: level, grid: CoverageGrid(), trackingNormalFraction: 1, sessionID: second)
        for wall in before.walls { XCTAssertEqual(level.wall(withID: wall.id)?.evidence, wall.evidence) }
        XCTAssertEqual(level.room(withID: before.rooms[0].id)?.evidence, before.rooms[0].evidence)
        XCTAssertEqual(level.rooms.first { $0.name == "B" }?.evidence?.sessionID, second)
    }

    // MARK: Old files

    func testAPlanSavedBeforeFacesWereKeptStillOpens() throws {
        let level = ScanDraft.plan([ScanDraft.capture([rect(0, 0, 12, 10)], name: "A")])
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(level)) as! [String: Any]
        json["scanWarnings"] = nil
        json["walls"] = (json["walls"] as! [[String: Any]]).map { wall in wall.filter { $0.key != "scannedFaces" } }
        json["rooms"] = (json["rooms"] as! [[String: Any]]).map { room in room.filter { $0.key != "holes" } }
        let old = try JSONDecoder().decode(LevelGeometry.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(old.walls.allSatisfy { $0.scannedFaces == nil })
        // And a scan can still be added to it, or its room scanned again.
        let more = ScanDraft.plan([ScanDraft.capture([rect(20, 0, 30, 10)], name: "B")], into: old)
        XCTAssertEqual(areas(more), [100, 120], accuracy: 0.01)
        XCTAssertEqual(try JSONDecoder().decode(LevelGeometry.self, from: JSONEncoder().encode(more)), more)
    }
}

private func XCTAssertEqual(_ a: [Double], _ b: [Double], accuracy: Double, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.count, b.count, file: file, line: line)
    for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: accuracy, file: file, line: line) }
}
