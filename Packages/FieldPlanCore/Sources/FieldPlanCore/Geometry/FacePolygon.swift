import Foundation

// MARK: - A room's outline from the faces that bound it
//
// The wall graph says which walls enclose a room; it is the wrong thing to
// measure. Its corners are clusters of nearly-meeting ends pulled to one
// point, and its edges run down the middle of walls. So the loop is used for
// its topology only: each edge is replaced by the face the scanner measured
// on the room's side of that wall, and the corners are where those faces
// meet. A wall seen from the other side only falls back on its thickness.

extension GeometryCleaner {

    /// The finished faces along a loop of centerlines: inside it (a room), or
    /// outside it (`outside`, for a core standing in a larger room).
    static func facePolygon(alongCenterlineLoop loop: [Vec2], walls: [Wall], outside: Bool = false) -> [Vec2] {
        let ccw = GeometryOps.counterClockwise(loop)
        let n = ccw.count
        guard n >= 3 else { return ccw }

        var lines: [FaceLine] = []
        for i in 0..<n {
            let edge = faceLines(from: ccw[i], to: ccw[(i + 1) % n], walls: walls, outside: outside)
            for line in edge {
                // A partition ending on this wall cuts the loop's edge in two;
                // the face behind both halves is one line.
                if let last = lines.last, last.isSame(as: line) { continue }
                lines.append(line)
            }
        }
        if lines.count > 1, let first = lines.first, let last = lines.last, last.isSame(as: first) {
            lines[0].knot = last.knot
            lines.removeLast()
        }

        // Between two partitions there can be a hand's width of wall nobody
        // measured. The measured face it continues speaks for it; its own
        // guess would put a step in the wall.
        var i = 0
        while i < lines.count, lines.count > 3 {
            let line = lines[i]
            let neighbours = [lines[(i + lines.count - 1) % lines.count], lines[(i + 1) % lines.count]]
            let isSpoken = !line.isMeasured && neighbours.contains {
                $0.isMeasured && $0.direction.dot(line.direction) > 0
                    && abs($0.direction.cross(line.direction)) < sin(GeometryAngle.radians(12))
                    && $0.nearest(to: line.knot).distance(to: line.nearest(to: line.knot)) <= 0.06
            }
            if isSpoken {
                // Whatever follows now starts where the dropped piece did.
                let next = (i + 1) % lines.count
                if lines[next].isMeasured, lines[next].direction.dot(line.direction) > 0.9 { lines[next].knot = line.knot }
                lines.remove(at: i)
            } else {
                i += 1
            }
        }

        var points: [Vec2] = []
        for i in lines.indices {
            let previous = lines[(i + lines.count - 1) % lines.count]
            let current = lines[i]
            let turn = abs(previous.direction.cross(current.direction))
            let crossing = GeometryOps.lineIntersection(
                previous.point, previous.point + previous.direction, current.point, current.point + current.direction)
            // Two stretches of one side at slightly different depths never
            // properly cross; they meet in a jog where one ends.
            if let crossing, turn > sin(GeometryAngle.radians(12)) || crossing.distance(to: current.knot) <= 0.3 {
                points.append(crossing)
            } else {
                points.append(previous.nearest(to: current.knot))
                points.append(current.nearest(to: current.knot))
            }
        }
        let cleaned = GeometryOps.simplified(points, tolerance: 1e-6)
        guard cleaned.count >= 3, GeometryOps.signedArea(cleaned) > 1e-6,
              !GeometryOps.polygonSelfIntersects(cleaned) else {
            return outside ? outsidePolygon(fromCenterlineLoop: loop, walls: walls)
                : interiorPolygon(fromCenterlineLoop: loop, walls: walls)
        }
        return cleaned
    }

    private struct FaceLine {
        var point: Vec2
        var direction: Vec2
        /// Where the line before it hands over, roughly.
        var knot: Vec2
        var isMeasured = false

        func nearest(to p: Vec2) -> Vec2 { point + direction * (p - point).dot(direction) }

        func isSame(as other: FaceLine) -> Bool {
            abs(direction.cross(other.direction)) < 1e-6
                && direction.dot(other.direction) > 0
                && abs((other.point - point).cross(direction)) < 1e-6
        }
    }

    private static func faceLines(from a: Vec2, to b: Vec2, walls: [Wall], outside: Bool) -> [FaceLine] {
        let length = a.distance(to: b)
        let direction = (b - a).normalized
        guard length > 1e-9 else { return [] }
        let side = direction.perpendicular * (outside ? -1 : 1)
        let middle = a.midpoint(b)
        // A short edge is mostly corner clustering; its angle means little.
        let parallel = sin(GeometryAngle.radians(length < 0.3 ? 30 : 10))

        func overlap(_ s: Vec2, _ e: Vec2) -> (from: Double, to: Double)? {
            let one = (s - a).dot(direction)
            let two = (e - a).dot(direction)
            let from = max(0, min(one, two))
            let to = min(length, max(one, two))
            return to - from > min(0.10, length * 0.5) ? (from, to) : nil
        }

        let along = walls.filter { wall in
            wall.length > 1e-6 && abs(wall.direction.cross(direction)) <= parallel
                && abs((middle - wall.start).cross(wall.direction)) <= 0.10
                && overlap(wall.start, wall.end) != nil
        }

        var spans: [(face: ScannedFace, from: Double, to: Double)] = []
        for wall in along {
            for face in wall.scannedFaces ?? [] where !spans.contains(where: { $0.face == face }) {
                guard abs((face.end - face.start).normalized.cross(direction)) <= parallel,
                      (face.midpoint - wall.start).dot(side) >= -0.005,
                      let span = overlap(face.start, face.end) else { continue }
                spans.append((face, span.from, span.to))
            }
        }
        // The same stretch captured twice: the longer capture speaks for it.
        spans.sort { $0.to - $0.from > $1.to - $1.from }
        var kept: [(face: ScannedFace, from: Double, to: Double)] = []
        for span in spans {
            let isRepeat = kept.contains {
                min($0.to, span.to) - max($0.from, span.from) > 0.5 * (span.to - span.from)
            }
            if !isRepeat { kept.append(span) }
        }
        kept.sort { $0.from < $1.from }

        if !kept.isEmpty {
            return kept.enumerated().map { index, span in
                var line = (span.face.end - span.face.start).normalized
                if line.dot(direction) < 0 { line = line * -1 }
                let handover = index == 0 ? 0 : (kept[index - 1].to + span.from) / 2
                return FaceLine(point: span.face.start, direction: line, knot: a + direction * handover, isMeasured: true)
            }
        }

        // Never seen from this side: the centerline, and half the thickness
        // where the wall is known to be placed on one.
        guard let wall = along.max(by: { one, two in
            let first = overlap(one.start, one.end).map { $0.to - $0.from } ?? 0
            let second = overlap(two.start, two.end).map { $0.to - $0.from } ?? 0
            return first < second
        }) else { return [FaceLine(point: a, direction: direction, knot: a)] }
        let half = wall.thicknessSource == nil ? 0 : wall.thickness / 2
        let line = wall.direction.dot(direction) < 0 ? wall.direction * -1 : wall.direction
        return [FaceLine(point: wall.start + line.perpendicular * (outside ? -half : half), direction: line, knot: a)]
    }
}
