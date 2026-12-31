import Foundation

// MARK: - Dimension strings
//
// What a trade needs to set out work: outside the building, one lane that
// locates every door and window, one that locates every partition, and the
// overall size — each side of the plan carrying only the lanes that tell the
// reader something new. Doors and windows are to their jambs, partitions to
// their centerlines, the overall to the outside faces; the sheet says so.

extension PlanGenerator {

    /// Room for the lanes of a dimensioned plan.
    struct DimensionLanes {
        var primitives: [PlanPrimitive] = []
        /// Everything drawn, text included.
        var extent = Rect2.null
        /// Text inside the plan that labels should stay off.
        var interiorText: [Obstacle] = []
    }

    /// The four sides a plan is dimensioned from.
    private enum PlanSide: CaseIterable {
        case bottom, right, top, left

        /// Along the side, always left-to-right or bottom-to-top.
        var along: Vec2 { self == .bottom || self == .top ? Vec2(1, 0) : Vec2(0, 1) }
        var outward: Vec2 {
            switch self {
            case .bottom: return Vec2(0, -1)
            case .top: return Vec2(0, 1)
            case .left: return Vec2(-1, 0)
            case .right: return Vec2(1, 0)
            }
        }
        var opposite: PlanSide {
            switch self {
            case .bottom: return .top
            case .top: return .bottom
            case .left: return .right
            case .right: return .left
            }
        }
    }

    static func tradeDimensions(level: LevelGeometry, options: Options) -> DimensionLanes {
        var out = DimensionLanes()
        let height = options.dimensionTextHeight
        let walls = level.walls.filter { includeElement($0.changeStatus, mode: options.mode) && $0.length > 0.02 }
        guard !walls.isEmpty else { return out }

        func emit(_ primitive: PlanPrimitive) {
            out.primitives.append(primitive)
            out.extent.include(PlanGenerator.extent(of: primitive))
        }

        // The outside faces. A footprint that does not close (part of a floor,
        // or a scan with a gap) is dimensioned from its outermost walls.
        let planar = GeometryCleaner.splitAtJunctions(walls)
        var outside: [Vec2] = []
        if walls.count >= 3, let loop = WallGraph(walls: planar, tolerance: 0.1).exteriorBoundary(), loop.count >= 3 {
            outside = GeometryCleaner.outsidePolygon(fromCenterlineLoop: loop, walls: planar)
        }
        if outside.count < 3 {
            let box = Rect2(containing: walls.flatMap { [$0.start, $0.end] })
            outside = [Vec2(box.minX, box.minY), Vec2(box.maxX, box.minY), Vec2(box.maxX, box.maxY), Vec2(box.minX, box.maxY)]
        }
        let bounds = Rect2(containing: outside)
        // Walls nobody measured the thickness of are dimensioned to their
        // line, but still drawn with a body the figures have to clear.
        let body = walls.filter { $0.thicknessSource == nil }.map { $0.thickness / 2 }.max() ?? 0

        struct SideStrings {
            /// Dimension points and the building edge each is read from.
            var openings: [(at: Double, edge: Double)] = []
            var partitions: [(at: Double, edge: Double)] = []
            var hasOpenings = false
            var hasPartitions = false
        }

        func strings(for side: PlanSide) -> SideStrings {
            let u = side.along, v = side.outward
            var strings = SideStrings()

            // Faces looking this way, outermost first; where one stands in
            // front of another only the front one is dimensioned.
            var faces: [(from: Double, to: Double, edge: Double)] = []
            for i in outside.indices {
                let a = outside[i], b = outside[(i + 1) % outside.count]
                guard a.distance(to: b) > 0.02 else { continue }
                let normal = (b - a).normalized.perpendicular * -1
                guard normal.dot(v) > 0.985 else { continue }
                faces.append((min(a.dot(u), b.dot(u)), max(a.dot(u), b.dot(u)), max(a.dot(v), b.dot(v))))
            }
            faces.sort { $0.edge > $1.edge }
            var visible: [(from: Double, to: Double, edge: Double)] = []
            for face in faces {
                var open = [(from: face.from, to: face.to, edge: face.edge)]
                for seen in visible {
                    open = open.flatMap { part -> [(from: Double, to: Double, edge: Double)] in
                        [(part.from, min(part.to, seen.from), part.edge), (max(part.from, seen.to), part.to, part.edge)]
                            .filter { $0.1 - $0.0 > 0.02 }
                            .map { (from: $0.0, to: $0.1, edge: $0.2) }
                    }
                }
                visible += open
            }
            visible.sort { $0.from < $1.from }
            guard !visible.isEmpty else { return strings }

            var ends: [(at: Double, edge: Double)] = []
            for face in visible {
                ends.append((face.from, face.edge))
                ends.append((face.to, face.edge))
            }
            for face in visible {
                for wall in walls where abs(wall.direction.dot(u)) > 0.985 {
                    guard abs(wall.midpoint.dot(v) + wall.thickness / 2 - face.edge) < wall.thickness / 2 + 0.05 else { continue }
                    for opening in wall.openings where includeElement(opening.changeStatus, mode: options.mode) {
                        let one = wall.point(atOffset: opening.startOffset).dot(u)
                        let two = wall.point(atOffset: opening.endOffset).dot(u)
                        guard min(one, two) >= face.from - 0.02, max(one, two) <= face.to + 0.02 else { continue }
                        strings.openings.append((one, face.edge))
                        strings.openings.append((two, face.edge))
                        strings.hasOpenings = true
                    }
                }
                for wall in walls where abs(wall.direction.dot(u)) < 0.17 {
                    let tip = wall.start.dot(v) > wall.end.dot(v) ? wall.start : wall.end
                    let gap = face.edge - tip.dot(v)
                    guard gap > -0.05, gap < 0.45 else { continue }
                    let at = tip.dot(u)
                    // A wall at the end of the face is the corner itself.
                    guard at > face.from + wall.thickness / 2 + 0.05, at < face.to - wall.thickness / 2 - 0.05 else { continue }
                    strings.partitions.append((at, face.edge))
                    strings.hasPartitions = true
                }
            }
            if visible.count > 1 { strings.hasPartitions = true }     // the jogs themselves
            func tidy(_ points: [(at: Double, edge: Double)]) -> [(at: Double, edge: Double)] {
                var kept: [(at: Double, edge: Double)] = []
                for p in points.sorted(by: { $0.at < $1.at }) {
                    if let last = kept.last, p.at - last.at < 0.015 {
                        kept[kept.count - 1].edge = max(last.edge, p.edge)
                    } else {
                        kept.append(p)
                    }
                }
                return kept
            }
            strings.openings = strings.hasOpenings ? tidy(strings.openings + ends) : []
            strings.partitions = strings.hasPartitions ? tidy(strings.partitions + ends) : []
            return strings
        }

        var all: [PlanSide: SideStrings] = [:]
        for side in PlanSide.allCases { all[side] = strings(for: side) }

        for side in PlanSide.allCases {
            guard var mine = all[side] else { continue }
            // The far side of the plan says the same thing about partitions
            // that run right through: print it once, at the bottom or right.
            if side == .top || side == .left, let other = all[side.opposite], other.partitions.count == mine.partitions.count,
               zip(other.partitions, mine.partitions).allSatisfy({ abs($0.at - $1.at) < 0.015 }) {
                mine.partitions = []
            }
            var lanes: [[(at: Double, edge: Double)]] = []
            if mine.openings.count > 2 { lanes.append(mine.openings) }
            if mine.partitions.count > 2 { lanes.append(mine.partitions) }
            let edge = side.outward.dot(Vec2(side.outward.x > 0 ? bounds.maxX : bounds.minX,
                                             side.outward.y > 0 ? bounds.maxY : bounds.minY))
            let u = side.along
            if side == .bottom || side == .right {
                let from = side == .bottom ? bounds.minX : bounds.minY, to = side == .bottom ? bounds.maxX : bounds.maxY
                lanes.append([(from, edge), (to, edge)])
            }
            guard !lanes.isEmpty else { continue }

            // Witness lines once each, out to the last lane that uses them.
            var witnesses: [(at: Double, edge: Double, lane: Int)] = []
            for (k, lane) in lanes.enumerated() {
                for point in lane {
                    if let i = witnesses.firstIndex(where: { abs($0.at - point.at) < 0.015 }) {
                        witnesses[i].lane = k
                        witnesses[i].edge = max(witnesses[i].edge, point.edge)
                    } else {
                        witnesses.append((point.at, point.edge, k))
                    }
                }
            }
            // Window marks stand against the building. Where the first lane's
            // figures face them, the lane starts further out.
            let tagged = !options.openingMarks.isEmpty && !mine.openings.isEmpty
            let facing = side == .bottom || side == .right
            let marks = options.openingMarks.values.map { tagRadius($0, height: height) }.max() ?? 0
            let start = tagged
                ? max(options.dimensionLaneStart, marks * 2.24 + height * (facing ? 1.75 : 0.5))
                : options.dimensionLaneStart
            // Figures that cannot go on the building's side stack outward, and
            // the next lane makes room for them.
            let stacks = tagged && !facing && zip(lanes[0], lanes[0].dropFirst()).contains { a, b in
                PlanTextMetrics.width(options.formatter.length(b.at - a.at), height: height) > b.at - a.at - height * 0.3
            }
            func laneAt(_ k: Int) -> Double {
                edge + body + start + Double(k) * options.dimensionLaneStep + (k > 0 && stacks ? height * 1.2 : 0)
            }
            func place(_ at: Double, _ off: Double) -> Vec2 { u * at + side.outward * off }
            for w in witnesses {
                emit(.line(a: place(w.at, w.edge + body + height * 0.5), b: place(w.at, laneAt(w.lane) + height * 0.45), pen: .dimension))
            }
            for (k, lane) in lanes.enumerated() {
                // Witness lines on their way to a further lane cut across this
                // one; no figure may sit on them.
                let crossing = witnesses.filter { w in
                    w.lane > k && !lane.contains { abs($0.at - w.at) < 0.015 }
                }.map(\.at)
                emitLane(points: lane.map(\.at), crossing: crossing, at: { place($0, laneAt(k)) },
                         inwardIsTaken: k == 0 && tagged && !facing, side: (u, side.outward), options: options, emit: emit)
            }
        }

        // Faces that are not square to the plan get their own dimension.
        for i in outside.indices {
            let a = outside[i], b = outside[(i + 1) % outside.count]
            guard a.distance(to: b) >= options.minimumDimensionedWallLength else { continue }
            let normal = (b - a).normalized.perpendicular * -1
            guard max(abs(normal.x), abs(normal.y)) <= 0.985 else { continue }
            let offset = normal * (options.dimensionLaneStart + body)
            emitDimension(from: a, to: b, lineA: a + offset, lineB: b + offset,
                          text: options.formatter.length(a.distance(to: b)), textHeight: height) { emit($0) }
        }

        // Inside, a rectangle reads its clear size off the label. A room with
        // a jog cannot, so its sides are dimensioned face to face.
        for room in level.rooms where includeElement(room.changeStatus, mode: options.mode) {
            let polygon = GeometryOps.counterClockwise(room.polygon)
            guard (GeometryOps.orientedExtents(polygon)?.fill ?? 1) < 0.95, min(room.bounds.width, room.bounds.height) >= height * 9 else { continue }
            for i in polygon.indices {
                let a = polygon[i], b = polygon[(i + 1) % polygon.count]
                let text = options.formatter.length(a.distance(to: b))
                guard PlanTextMetrics.width(text, height: height) < a.distance(to: b) * 0.85 else { continue }
                let inward = (b - a).normalized.perpendicular * (height * 1.5 + body)
                emitDimension(from: a, to: b, lineA: a + inward, lineB: b + inward, text: text, textHeight: height) {
                    emit($0)
                    let isText: Bool
                    if case .text = $0 { isText = true } else { isText = false }
                    out.interiorText.append(Obstacle(rect: PlanGenerator.extent(of: $0).expanded(by: height * 0.1),
                                                     weight: isText ? 3 : 1.2))
                }
            }
        }
        return out
    }

    /// One string: the line, a tick at every point and the distances between
    /// them. A distance too long for its gap goes to the other side of the
    /// line, or slides along it, rather than printing over its neighbour.
    private static func emitLane(
        points: [Double], crossing: [Double], at place: (Double) -> Vec2, inwardIsTaken: Bool,
        side: (along: Vec2, outward: Vec2), options: Options, emit: (PlanPrimitive) -> Void
    ) {
        guard let first = points.first, let last = points.last, last > first else { return }
        let height = options.dimensionTextHeight
        let vertical = abs(side.along.y) > 0.5
        // "Above" is where a reader expects text: over a horizontal line, and
        // to the left of a vertical one, read from the right.
        let above = vertical ? Vec2(-1, 0) : Vec2(0, 1)
        emit(.line(a: place(first), b: place(last), pen: .dimension))
        let tick = (side.along + side.outward * (vertical ? -1 : 1)).normalized
        let slash = Vec2(abs(tick.x), abs(tick.y)) * (height * 0.42)
        for p in points { emit(.line(a: place(p) - slash, b: place(p) + slash, pen: .dimension)) }

        let barriers = crossing.map { ($0 - height * 0.12, $0 + height * 0.12) }
        // Rows: 0 above the line, 1 below it, 2 above row 0.
        var taken: [[(Double, Double)]] = [barriers, barriers, barriers]
        struct Piece { var from: Double; var to: Double; var width: Double; var text: String; var fits: Bool
            var middle: Double { (from + to) / 2 }
        }
        let pieces: [Piece] = zip(points, points.dropFirst()).map { a, b in
            let text = options.formatter.length(b - a)
            let width = PlanTextMetrics.width(text, height: height)
            return Piece(from: a, to: b, width: width, text: text, fits: width <= (b - a) - height * 0.3)
        }
        func put(_ piece: Piece, _ middle: Double, _ row: Int) {
            taken[row].append((middle - piece.width / 2, middle + piece.width / 2))
            let off = above * ([0.72, -0.72, 1.88][row] * height)
            emit(.text(string: piece.text, position: place(middle) + off, height: height,
                       rotation: vertical ? .pi / 2 : 0, anchor: .center, pen: .text))
        }
        let gap = height * 0.35
        func isClear(_ middle: Double, _ piece: Piece, _ row: Int) -> Bool {
            let from = middle - piece.width / 2 - gap * 0.6, to = middle + piece.width / 2 + gap * 0.6
            return !taken[row].contains { $0.0 < to && $0.1 > from }
        }
        var loose: [Piece] = []
        for piece in pieces {
            // Centered in its gap, or beside whatever cuts through the middle.
            var spots = [piece.middle]
            for (from, to) in barriers where from < piece.to && to > piece.from {
                spots += [(piece.from + from) / 2, (to + piece.to) / 2]
            }
            let inside = spots.filter {
                $0 - piece.width / 2 >= piece.from + height * 0.12 && $0 + piece.width / 2 <= piece.to - height * 0.12
            }
            if piece.fits, let middle = inside.first(where: { isClear($0, piece, 0) }) {
                put(piece, middle, 0)
            } else {
                loose.append(piece)
            }
        }
        // The other side of the line, unless the door marks are there.
        let rows = inwardIsTaken ? [0, 2] : [1, 0]
        for piece in loose {
            var best: (shift: Double, middle: Double, row: Int)? = nil
            for row in rows {
                var spots = [piece.middle]
                for (from, to) in taken[row] {
                    spots.append(from - gap - piece.width / 2)
                    spots.append(to + gap + piece.width / 2)
                }
                for middle in spots {
                    guard isClear(middle, piece, row) else { continue }
                    let shift = abs(middle - piece.middle) + (row == rows[0] ? 0 : height * 0.5)
                    if best == nil || shift < best!.shift { best = (shift, middle, row) }
                }
            }
            if let best { put(piece, best.middle, best.row) }
        }
    }

    // MARK: Extents

    /// The space a primitive takes on the sheet, text by its real width.
    static func extent(of primitive: PlanPrimitive) -> Rect2 {
        switch primitive {
        case .line(let a, let b, _): return Rect2(containing: [a, b])
        case .polyline(let points, _, _), .polygon(let points, _, _): return Rect2(containing: points)
        case .circle(let center, let radius, _, _), .arc(let center, let radius, _, _, _):
            return Rect2(containing: [center]).expanded(by: radius)
        case .text(let string, let position, let height, let rotation, let anchor, _):
            let width = PlanTextMetrics.width(string, height: height)
            var from = -width / 2, to = width / 2, low = -height / 2, high = height / 2
            switch anchor {
            case .center: break
            case .leftCenter: from = 0; to = width
            case .bottomCenter: low = 0; high = height
            case .topCenter: low = -height; high = 0
            }
            return Rect2(containing: [Vec2(from, low), Vec2(to, low), Vec2(to, high), Vec2(from, high)]
                .map { $0.rotated(by: rotation) + position })
        }
    }
}
