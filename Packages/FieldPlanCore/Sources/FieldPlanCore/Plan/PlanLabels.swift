import Foundation

// MARK: - Room labels and tags
//
// Where words go on a plan. A label has to sit inside its own room, clear of
// the bathtub and out of a door's swing, at a size somebody can read; a tag
// has to sit beside the door it names without covering the next one. Both are
// placed by trying the possible spots and scoring what each would cover.

extension PlanGenerator {

    /// Something already drawn that text should stay off.
    struct Obstacle {
        var rect: Rect2
        /// How bad it is to print over it: a swing arc is a thin line, a wall
        /// is unreadable.
        var weight: Double
    }

    struct RoomLabel {
        var lines: [(text: String, height: Double, pen: PlanPen)]
        var center: Vec2
        var turned: Bool
        var showsSize = true

        static let spacing = 1.45

        /// Size along the text and across the lines.
        var size: (along: Double, across: Double) { RoomLabel.size(of: lines) }

        static func size(of lines: [(text: String, height: Double, pen: PlanPen)]) -> (along: Double, across: Double) {
            (lines.map { PlanTextMetrics.width($0.text, height: $0.height) }.max() ?? 0,
             lines.reduce(0.0) { $0 + $1.height * spacing })
        }
    }

    // MARK: Text of the size line

    /// A room's size, horizontal dimension first — the way the sheet reads.
    /// Longest-side-first left the reader guessing which wall was which.
    static func sizeText(for room: RoomShape, options: Options) -> String? {
        guard let extents = GeometryOps.orientedExtents(room.polygon) else { return nil }
        // `width` runs along the longest edge; find out which way that is.
        var longest = Vec2(1, 0), best = 0.0
        for i in room.polygon.indices {
            let edge = room.polygon[(i + 1) % room.polygon.count] - room.polygon[i]
            if edge.length > best { best = edge.length; longest = edge }
        }
        let lies = abs(longest.x) >= abs(longest.y)
        let across = lies ? extents.width : extents.depth
        let up = lies ? extents.depth : extents.width
        let dims = options.exactRoomDimensions
            ? "\(options.formatter.length(across)) x \(options.formatter.length(up))"
            : options.formatter.roomDimensions(across, up)
        // "W x D" only describes a room honestly when the room fills its
        // bounding box. For an L-shaped or irregular room the same numbers are
        // overall extents — labelled so nobody multiplies them into an area
        // the room does not have.
        return extents.fill >= 0.95 ? dims : dims + " overall"
    }

    // MARK: Placing a room label

    /// The label for a room, or nil when no readable label fits inside it.
    ///
    /// Tries the full label at full size where a drafter would put it, and
    /// only then moves it, shrinks it, or drops the size line — whichever
    /// costs the reader least.
    static func roomLabel(for room: RoomShape, options: Options, obstacles: [Obstacle]) -> RoomLabel? {
        let bounds = room.bounds
        let name = options.roomNameStyle.apply(room.name)
        let polygon = room.polygon
        guard polygon.count >= 3, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }

        let near = obstacles.filter { $0.rect.intersects(bounds) }
        let turnsBest = shouldTurnLabel(name, room: room, options: options)
        for turned in (turnsBest ? [true] : [false, true]) {
            // Turning is for rooms that are taller than wide, never a style.
            if turned, bounds.height <= bounds.width * 1.2 { continue }
            if let label = bestLabel(name: name, room: room, turned: turned, options: options, obstacles: near) {
                return label
            }
        }
        return nil
    }

    private static func bestLabel(
        name: String, room: RoomShape, turned: Bool, options: Options, obstacles: [Obstacle]
    ) -> RoomLabel? {
        let bounds = room.bounds
        let along = max(turned ? bounds.height : bounds.width, 0.1)
        let across = max(turned ? bounds.width : bounds.height, 0.1)
        let smallest = options.minimumLabelHeight

        typealias Line = (text: String, height: Double, pen: PlanPen)
        let size = options.showRoomDimensions ? sizeText(for: room, options: options) : nil

        // Never let a small room carry a label sized for a large one, or a
        // closet's name runs into its neighbour's and reads as one word.
        let ideal = min(options.labelTextHeight, max(across * 0.20, min(smallest, across * 0.45)))

        func lines(names: [String], size: Bool, extras: Bool, height: Double) -> [Line] {
            var out: [Line] = names.map { ($0, height, .roomLabel) }
            let second = max(height * 0.78, smallest), third = max(height * 0.68, smallest)
            if size, let text = self.sizeText(for: room, options: options), options.showRoomDimensions {
                out.append((text, second, .areaLabel))
            }
            if extras {
                if options.showAreaLabels { out.append((options.formatter.area(room.floorArea), third, .areaLabel)) }
                if options.showCeilingHeights, let ceiling = room.ceilingHeight {
                    out.append(("Ceiling \(options.formatter.roomDimension(ceiling))", third, .areaLabel))
                }
            }
            return out
        }

        // What can be given up, and what giving it up costs.
        let words = name.split(separator: " ").map(String.init)
        var wrapped: [String]? = nil
        if words.count >= 2 {
            let half = (1..<words.count).min {
                func widest(_ k: Int) -> Double {
                    max(PlanTextMetrics.units(words[..<k].joined(separator: " ")),
                        PlanTextMetrics.units(words[k...].joined(separator: " ")))
                }
                return widest($0) < widest($1)
            } ?? 1
            wrapped = [words[..<half].joined(separator: " "), words[half...].joined(separator: " ")]
        }
        let hasExtras = options.showAreaLabels || (options.showCeilingHeights && room.ceilingHeight != nil)
        var forms: [(names: [String], size: Bool, extras: Bool, cost: Double)] = []
        if hasExtras { forms.append(([name], true, true, 0)) }
        if size != nil { forms.append(([name], true, false, hasExtras ? 0.10 : 0)) }
        if let wrapped, size != nil { forms.append((wrapped, true, false, 0.25)) }
        forms.append(([name], false, false, 0.45))
        if let wrapped { forms.append((wrapped, false, false, 0.55)) }

        // Candidate spots: where a drafter would start, then a fixed grid, so
        // the same plan always draws the same way.
        let start = room.labelPoint
        let middle = bounds.center
        var spots = [start]
        let steps = 14
        for i in 1..<steps {
            for j in 1..<steps {
                spots.append(Vec2(bounds.minX + bounds.width * Double(i) / Double(steps),
                                  bounds.minY + bounds.height * Double(j) / Double(steps)))
            }
        }
        let reach = max(bounds.width, bounds.height)
        let inside = RoomInterior(room.polygon)

        var best: (cost: Double, label: RoomLabel)? = nil
        for form in forms {
            for shrink in [1.0, 0.9, 0.8, 0.7, 0.6, 0.5] {
                // Extra lines are only worth having at a comfortable size.
                if form.extras, shrink < 0.8 { break }
                let height = ideal * shrink
                guard height >= smallest - 1e-9 else { break }
                let cost = form.cost + (1 - shrink) * 0.9
                if let best, best.cost <= cost { break }
                let block = lines(names: form.names, size: form.size, extras: form.extras, height: height)
                let extent = RoomLabel.size(of: block)
                guard extent.along <= along * 0.78 || (height <= smallest * 1.3 && extent.along <= along * 0.92),
                      extent.across <= across * 0.95 else { continue }
                let w = turned ? extent.across : extent.along, h = turned ? extent.along : extent.across
                for spot in spots {
                    let distance = spot.distance(to: spot == start ? spot : middle) / reach
                    var total = cost +  (spot == start ? 0 : 0.02) + distance * 0.35
                    if let best, best.cost <= total { continue }
                    let box = Rect2(minX: spot.x - w / 2, minY: spot.y - h / 2, maxX: spot.x + w / 2, maxY: spot.y + h / 2)
                    guard inside.holds(box) else { continue }
                    let area = max(w * h, 1e-9)
                    // Beside a cabinet needs a little air, not just no overlap.
                    let air = (turned ? 0 : height * 0.25)
                    for obstacle in obstacles {
                        let dx = min(box.maxX, obstacle.rect.maxX) - max(box.minX, obstacle.rect.minX) + air
                        let dy = min(box.maxY, obstacle.rect.maxY) - max(box.minY, obstacle.rect.minY)
                        if dx > 0, dy > 0 { total += obstacle.weight * (0.05 + dx * dy / area) }
                    }
                    if best == nil || total < best!.cost {
                        best = (total, RoomLabel(lines: block, center: spot, turned: turned, showsSize: form.size))
                    }
                }
            }
        }
        return best?.label
    }

    /// Answers "is this box wholly on the room's floor?" quickly for the plain
    /// rectangles that most rooms are.
    private struct RoomInterior {
        let polygon: [Vec2]
        let bounds: Rect2
        let isBox: Bool

        init(_ polygon: [Vec2]) {
            self.polygon = polygon
            bounds = Rect2(containing: polygon)
            isBox = polygon.count == 4 && abs(GeometryOps.area(polygon) - bounds.width * bounds.height) < 1e-6
        }

        func holds(_ box: Rect2) -> Bool {
            guard box.minX >= bounds.minX, box.maxX <= bounds.maxX, box.minY >= bounds.minY, box.maxY <= bounds.maxY
            else { return false }
            if isBox { return true }
            let corners = [Vec2(box.minX, box.minY), Vec2(box.maxX, box.minY),
                           Vec2(box.maxX, box.maxY), Vec2(box.minX, box.maxY)]
            guard corners.allSatisfy({ GeometryOps.polygonContains(polygon, $0) }) else { return false }
            for i in polygon.indices {
                let a = polygon[i], b = polygon[(i + 1) % polygon.count]
                if box.contains(a) { return false }
                for k in 0..<4 where GeometryOps.segmentIntersection(a, b, corners[k], corners[(k + 1) % 4]) != nil {
                    return false
                }
            }
            return true
        }
    }

    /// Where a room's label sits and how much clear floor is around it.
    static func labelAnchor(for room: RoomShape, in level: LevelGeometry, options: Options)
        -> (point: Vec2, clearance: Double) {
        let footprints = level.fixtures.filter { isDrawn($0, options: options) && belongs($0, to: room) }.map(\.corners)
        let label = roomLabel(for: room, options: options, obstacles: fixtureObstacles(level: level, options: options))
        let point = label?.center ?? room.labelPoint
        let clearance = footprints.map { corners in
            GeometryOps.polygonContains(corners, point) ? 0 : GeometryOps.distanceToPolygonBoundary(corners, point)
        }.min() ?? .greatestFiniteMagnitude
        return (point, clearance)
    }

    private static func belongs(_ fixture: FixtureItem, to room: RoomShape) -> Bool {
        fixture.roomID == room.id || GeometryOps.polygonContains(room.polygon, fixture.center)
    }

    /// Emits a label's lines, top to bottom — or left to right when turned, so
    /// a turned label reads bottom-to-top and is never upside down.
    static func emitRoomLabel(_ label: RoomLabel, emit: (PlanPrimitive) -> Void) {
        var offset = label.size.across / 2
        for line in label.lines {
            offset -= line.height * RoomLabel.spacing / 2
            let position = label.turned
                ? Vec2(label.center.x - offset, label.center.y)
                : Vec2(label.center.x, label.center.y + offset)
            emit(.text(string: line.text, position: position, height: line.height,
                       rotation: label.turned ? .pi / 2 : 0, anchor: .center, pen: line.pen))
            offset -= line.height * RoomLabel.spacing / 2
        }
    }

    // MARK: Turning a label

    /// Whether a room's label has to be turned to read bottom-to-top.
    ///
    /// Only when both are true: the room is clearly taller than it is wide,
    /// and the name genuinely will not fit across it at a legible size. A room
    /// that can hold its label horizontally always gets it horizontally —
    /// sideways text on a plan that did not need it is just harder to read.
    static func shouldTurnLabel(_ name: String, room: RoomShape, options: Options) -> Bool {
        let bounds = room.bounds
        // A room that is not clearly taller than it is wide never turns.
        guard bounds.height > bounds.width * 1.35 else { return false }

        // The block is as wide as its widest line, which is usually the size
        // rather than the name — judging by the name alone turns rooms that
        // then overrun anyway, and leaves flat ones that did not need it.
        var widest = name
        var widestScale = 1.0
        if options.showRoomDimensions, let dims = sizeText(for: room, options: options) {
            // Secondary lines are drawn at 0.78 of the name's height, so their
            // demand on width is scaled to compare like with like.
            if PlanTextMetrics.width(dims, height: 0.78) > PlanTextMetrics.width(widest, height: 1) {
                widest = dims
                widestScale = 0.78
            }
        }

        func achievableHeight(along: Double, across: Double) -> Double {
            let fitting = PlanTextMetrics.heightToFit(widest, maxWidth: max(along, 0.1) * 0.78)
                .map { $0 / widestScale }
            return min(options.labelTextHeight,
                       max(across, 0.1) * 0.20,
                       fitting ?? .greatestFiniteMagnitude)
        }

        let lying = achievableHeight(along: bounds.width, across: bounds.height)
        let turned = achievableHeight(along: bounds.height, across: bounds.width)
        // Turning has to buy a materially bigger label, not a rounding error.
        return turned > lying * 1.35
    }

    // MARK: Obstacles

    static func isDrawn(_ fixture: FixtureItem, options: Options) -> Bool {
        (fixture.category.isFurniture ? options.showFurniture : options.showFixtures)
            && includeElement(fixture.changeStatus, mode: options.mode)
    }

    /// Only things actually on the sheet move a label. A bed that is not drawn
    /// must not push the bedroom's name into a wall.
    static func fixtureObstacles(level: LevelGeometry, options: Options) -> [Obstacle] {
        level.fixtures.filter { isDrawn($0, options: options) }
            .map { Obstacle(rect: Rect2(containing: $0.corners), weight: 2.4) }
    }

    /// The floor a hinged leaf sweeps, and every wall on the sheet.
    static func wallObstacles(level: LevelGeometry, options: Options) -> [Obstacle] {
        var out: [Obstacle] = []
        for wall in level.walls where includeElement(wall.changeStatus, mode: options.mode) && wall.length > 0.02 {
            let half = max(wall.thickness / 2, 0.03)
            if abs(wall.direction.x) < 0.02 || abs(wall.direction.y) < 0.02 {
                var rect = Rect2(containing: [wall.start, wall.end]).expanded(by: half)
                // Its own length does not grow past the corners.
                if abs(wall.direction.x) > 0.5 { rect.minX += half; rect.maxX -= half } else { rect.minY += half; rect.maxY -= half }
                out.append(Obstacle(rect: rect, weight: 4))
            } else {
                let steps = max(1, Int(wall.length / 0.15))
                for i in 0...steps {
                    let p = wall.start.lerp(to: wall.end, t: Double(i) / Double(steps))
                    out.append(Obstacle(rect: Rect2(containing: [p]).expanded(by: half), weight: 4))
                }
            }
            for opening in wall.openings where opening.kind == .door && opening.resolvedStyle.hasSwing
                && includeElement(opening.changeStatus, mode: options.mode) {
                let swing = opening.swing ?? DoorSwing()
                let leaf = opening.resolvedStyle == .hinged ? opening.width : opening.width / 2
                let side = wall.direction.perpendicular * (swing.opensPositiveSide ? leaf : -leaf)
                let a = wall.point(atOffset: opening.startOffset), b = wall.point(atOffset: opening.endOffset)
                out.append(Obstacle(rect: Rect2(containing: [a, b, a + side, b + side]), weight: 0.2))
            }
        }
        return out
    }

    // MARK: Tags

    enum TagShape { case circle, hexagon, box }

    /// Draws a small tag beside `anchor`, in the clearest of the places its
    /// owner allows, and returns the space it took.
    static func emitTag(
        _ text: String, shape: TagShape, height: Double, candidates: [Vec2], obstacles: [Obstacle],
        penalty: (Vec2) -> Double = { _ in 0 }, emit: (PlanPrimitive) -> Void
    ) -> Obstacle? {
        let radius = tagRadius(text, height: height)
        let rects = candidates.map { Rect2(containing: [$0]).expanded(by: radius) }
        func cost(_ i: Int) -> Double {
            // Earlier candidates are the preferred ones.
            Double(i) * 0.02 + penalty(candidates[i]) + obstacles.reduce(0.0) { sum, o in
                let dx = min(rects[i].maxX, o.rect.maxX) - max(rects[i].minX, o.rect.minX)
                let dy = min(rects[i].maxY, o.rect.maxY) - max(rects[i].minY, o.rect.minY)
                return dx > 0 && dy > 0 ? sum + o.weight * dx * dy / (4 * radius * radius) : sum
            }
        }
        guard let pick = candidates.indices.min(by: { cost($0) < cost($1) }) else { return nil }
        let center = candidates[pick]
        let outline: [Vec2]
        switch shape {
        case .circle:
            outline = (0..<28).map { center + Vec2(cos(Double($0) * .pi / 14), sin(Double($0) * .pi / 14)) * radius }
        case .hexagon:
            outline = (0..<6).map { center + Vec2(cos(Double($0) * .pi / 3), sin(Double($0) * .pi / 3)) * (radius * 1.1) }
        case .box:
            let r = radius * 0.86
            outline = [Vec2(-r, -r), Vec2(r, -r), Vec2(r, r), Vec2(-r, r)].map { center + $0 }
        }
        emit(.polygon(points: outline, fill: .paper, outline: .tag))
        emit(.text(string: text, position: center, height: height, rotation: 0, anchor: .center, pen: .tag))
        return Obstacle(rect: rects[pick], weight: 5)
    }

    /// Radius a tag of this text takes, for spacing things off it.
    static func tagRadius(_ text: String, height: Double) -> Double {
        max(height * 0.90, PlanTextMetrics.width(text, height: height) / 2 + height * 0.22)
    }

    /// Door and window marks, the ones the schedule lists.
    static func openingTags(level: LevelGeometry, options: Options, obstacles: inout [Obstacle],
                            emit: (PlanPrimitive) -> Void) {
        let height = options.tagTextHeight
        for wall in level.walls where includeElement(wall.changeStatus, mode: options.mode) {
            for opening in wall.openings where includeElement(opening.changeStatus, mode: options.mode) {
                guard let mark = options.openingMarks[opening.id] else { continue }
                let normal = wall.direction.perpendicular
                let center = wall.point(atOffset: opening.centerOffset)
                let away = wall.thickness / 2 + tagRadius(mark, height: height) * 1.12 + height * 0.2
                // A window is read from outside. A door's mark goes on the
                // side the leaf does not sweep.
                let outsideIsPositive = !level.rooms.contains {
                    GeometryOps.polygonContains($0.polygon, center + normal * (wall.thickness / 2 + 0.30))
                }
                let positive = opening.kind == .door
                    ? !(opening.swing ?? DoorSwing()).opensPositiveSide
                    : outsideIsPositive
                let side = normal * (positive ? away : -away)
                let slide = wall.direction * (opening.width / 2)
                let candidates = [center + side, center + side + slide * 0.6, center + side - slide * 0.6,
                                  center - side, center - side + slide, center - side - slide]
                if let taken = emitTag(mark, shape: opening.kind == .window ? .hexagon : .circle, height: height,
                                       candidates: candidates, obstacles: obstacles, penalty: { spot in
                    // Leave a hallway or a closet its floor: it needs it for
                    // its own name more than the room next door does.
                    let room = level.rooms.first { GeometryOps.polygonContains($0.polygon, spot) }
                    return room.map { min($0.bounds.width, $0.bounds.height) < 1.5 ? 0.5 : 0 } ?? 0
                }, emit: emit) {
                    obstacles.append(taken)
                }
            }
        }
    }

    /// Numbered boxes tying the plan to the notes beside it.
    static func keyNoteTags(level: LevelGeometry, options: Options, obstacles: inout [Obstacle],
                            emit: (PlanPrimitive) -> Void) {
        let height = options.tagTextHeight
        for note in options.keyNotes {
            for anchor in note.anchors {
                let step = tagRadius("\(note.number)", height: height) + 0.10
                var candidates: [Vec2] = []
                for ring in [1.0, 1.7, 2.6, 3.6] {
                    for k in 0..<8 {
                        let angle = Double(k) * .pi / 4
                        candidates.append(anchor + Vec2(cos(angle), sin(angle)) * (step * ring))
                    }
                }
                if let taken = emitTag("\(note.number)", shape: .box, height: height,
                                       candidates: candidates, obstacles: obstacles, emit: emit) {
                    obstacles.append(taken)
                    let center = taken.rect.center
                    // A leader when the tag had to stand off what it names.
                    if center.distance(to: anchor) > step * 2 {
                        let toward = (anchor - center).normalized
                        emit(.line(a: center + toward * (step - 0.08), b: anchor, pen: .tag))
                    }
                }
            }
        }
    }
}
