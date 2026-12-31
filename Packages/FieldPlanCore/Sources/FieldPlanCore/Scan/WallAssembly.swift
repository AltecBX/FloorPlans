import Foundation

// MARK: - Wall assembly (brief §7, §10: wall thickness measured, not assumed)
//
// A scan reports wall *surfaces*: the face of a wall as seen from inside a
// room. A partition walked from both sides therefore arrives twice, a few
// inches apart. Those two faces are the one real measurement of a wall's
// thickness a LiDAR scan ever makes, and the drafting convention is a
// centerline with that thickness. Faces seen from one side only (exterior
// walls, partitions never walked round) get an assumed thickness, marked
// as assumed, and are offset outward so the room keeps its measured size.

public enum WallAssembly {

    public struct Options: Sendable {
        /// Two parallel faces this far apart are the two sides of one wall.
        public var pairGapMinimum = 0.04
        public var pairGapMaximum = 0.45
        public var angleTolerance = GeometryAngle.radians(6)
        /// Overlap along the wall required to pair two faces (or 60 % of the
        /// shorter face when that is less).
        public var minimumOverlap = 0.40
        /// Faces closer than this on the same side are the same face twice.
        public var duplicateLateral = 0.04
        /// Assumed thickness for single-face walls, by kind.
        public var interiorThickness = 0.1143
        public var exteriorThickness = 0.1524
        /// How far past a face to probe for the room it belongs to.
        public var probeDistance = 0.30
        /// The first, close probe: a face sits on its room's floor edge, so a
        /// point this far in is inside the room and this far out is not.
        public var nearProbe = 0.03
        /// A neighbouring room's floor edge within this distance behind a
        /// face makes the wall a partition rather than an exterior wall.
        public var neighbourReach = 0.75
        /// Wall ends this close after offsetting met at a corner before it.
        public var cornerReach = 0.30
        /// A loose end this close to another wall's centerline ends on it.
        public var junctionReach = 0.20

        public init() {}
    }

    public struct Result: Sendable {
        public var walls: [Wall]
        /// Faces folded into another wall: dropped id → surviving id.
        public var replaced: [UUID: UUID]
        /// A long face with walls of different thickness behind it becomes
        /// several walls: the face's surviving id → the ids it goes on as.
        public var continued: [UUID: [UUID]] = [:]

        /// The walls a list of face ids has become, each once.
        func current(_ ids: [UUID]) -> [UUID] {
            var seen = Set<UUID>()
            return ids
                .map { replaced[$0] ?? $0 }
                .flatMap { [$0] + (continued[$0] ?? []) }
                .filter { seen.insert($0).inserted }
        }
    }

    public static func assemble(walls: [Wall], rooms: [RoomShape], options: Options = Options()) -> Result {
        assemble(walls: walls, rooms: rooms, options: options, known: [])
    }

    /// - Parameter known: walls already on the plan. When one of them turns
    ///   out to be a side of a new wall, the plan's id is the one that stays.
    static func assemble(walls: [Wall], rooms: [RoomShape], options: Options, known: Set<UUID>) -> Result {
        let inward = walls.map { $0.length > 0.05 ? roomSide(of: $0, rooms: rooms, options: options) : nil }
        let pairs = facingPairs(walls, inward: inward, options: options)
        var nearestGap = [Double](repeating: .greatestFiniteMagnitude, count: walls.count)
        for pair in pairs {
            nearestGap[pair.a] = min(nearestGap[pair.a], pair.gap)
            nearestGap[pair.b] = min(nearestGap[pair.b], pair.gap)
        }
        /// Whether two faces are the two sides of one wall, and nothing
        /// nearer is a better candidate for either.
        func belong(_ i: Int, _ j: Int) -> Bool {
            guard let pair = pairs.first(where: { ($0.a == i && $0.b == j) || ($0.a == j && $0.b == i) }) else { return false }
            return pair.gap <= min(nearestGap[i], nearestGap[j]) + 0.03
        }

        var used = Set<Int>()
        var output: [Wall] = []
        /// The faces each output wall was made of, for folding in repeats.
        var members: [[Wall]] = []
        var replaced: [UUID: UUID] = [:]
        var continued: [UUID: [UUID]] = [:]

        // 1. Facing pairs → centerlines with measured thickness.
        for pair in pairs where !used.contains(pair.a) && !used.contains(pair.b) {
            let long = walls[pair.a].length >= walls[pair.b].length ? pair.a : pair.b
            let short = long == pair.a ? pair.b : pair.a
            let axis = walls[long].direction
            let normal = axis.perpendicular
            func lateral(_ k: Int) -> Double { (walls[k].midpoint - walls[long].start).dot(normal) }
            func span(_ k: Int) -> (from: Double, to: Double) {
                let s = (walls[k].start - walls[long].start).dot(axis)
                let e = (walls[k].end - walls[long].start).dot(axis)
                return (min(s, e), max(s, e))
            }

            // A hall wall runs past two bedrooms, and each saw its own stretch
            // of the far side. All of them are the same wall, so everything on
            // either face line that backs onto it joins, not just the best one:
            // the rest would come back as a second wall lying on the first,
            // with its doors counted again.
            var near = [long]
            var far = [short]
            used.insert(long)
            used.insert(short)
            var grew = true
            while grew {
                grew = false
                for k in walls.indices where !used.contains(k) && walls[k].length > 0.05 {
                    if abs(lateral(k) - lateral(short)) <= options.duplicateLateral, near.contains(where: { belong($0, k) }) {
                        far.append(k)
                    } else if abs(lateral(k)) <= options.duplicateLateral, far.contains(where: { belong($0, k) }) {
                        near.append(k)
                    } else {
                        continue
                    }
                    used.insert(k)
                    grew = true
                }
            }

            // Stretches of the far side at another depth: a plumbing wall that
            // carries on as an ordinary partition. Each keeps its own
            // thickness, so it is another wall.
            var stretches: [(faces: [Int], from: Double, to: Double)] = []
            for k in far { stretches.append(([k], span(k).from, span(k).to)) }
            for k in walls.indices where !used.contains(k) && walls[k].length > 0.05 {
                guard let pair = pairs.first(where: { Set([$0.a, $0.b]) == [long, k] }),
                      pair.gap <= nearestGap[k] + 0.03 else { continue }
                guard (lateral(k) > 0) == (lateral(short) > 0) else { continue }
                let s = span(k)
                guard stretches.allSatisfy({ min($0.to, s.to) - max($0.from, s.from) < 0.15 }) else { continue }
                stretches.append(([k], s.from, s.to))
                used.insert(k)
            }
            stretches.sort { $0.from < $1.from }
            var runs: [(faces: [Int], from: Double, to: Double)] = []
            for stretch in stretches {
                if let last = runs.last,
                   abs(lateral(last.faces[0]) - lateral(stretch.faces[0])) <= options.duplicateLateral {
                    runs[runs.count - 1].faces += stretch.faces
                    runs[runs.count - 1].to = max(last.to, stretch.to)
                } else {
                    runs.append(stretch)
                }
            }

            var taken = Set<UUID>()
            for (r, run) in runs.enumerated() {
                let from = r == 0 ? -Double.greatestFiniteMagnitude : (runs[r - 1].to + run.from) / 2
                let to = r == runs.count - 1 ? Double.greatestFiniteMagnitude : (run.to + runs[r + 1].from) / 2
                let nearHere = near.filter {
                    let s = span($0)
                    return $0 == long || (s.from + s.to) / 2 >= from && (s.from + s.to) / 2 < to
                }
                let nearFaces = nearHere.map { k -> Wall in
                    k == long && runs.count > 1 ? piece(of: walls[k], from: from, to: to) : walls[k]
                }
                let farFaces = run.faces.map { walls[$0] }
                let merged = wall(near: nearFaces, far: farFaces, known: known, excluding: taken)
                taken.insert(merged.id)
                for face in nearFaces + farFaces where face.id != merged.id {
                    if face.id == walls[long].id, r > 0 {
                        continued[replaced[face.id] ?? face.id, default: []].append(merged.id)
                    } else {
                        replaced[face.id] = merged.id
                    }
                }
                output.append(merged)
                members.append(nearFaces + farFaces)
            }
        }

        // 2. The same face captured twice from the same side.
        var singles = walls.indices.filter { !used.contains($0) }.map { walls[$0] }
        singles.removeAll { single in
            guard single.length > 0.05,
                  let w = members.firstIndex(where: { $0.contains { isDuplicate($0, single, options: options) } })
            else { return false }
            output[w] = mergingOpenings(of: single, into: output[w])
            output[w].scannedFaces = joinedFaces(output[w].scannedFaces, single.scannedFaces)
            replaced[single.id] = output[w].id
            return true
        }
        var k = 0
        while k < singles.count {
            var m = k + 1
            while m < singles.count {
                if isDuplicate(singles[k], singles[m], options: options) {
                    let keepFirst = known.contains(singles[k].id) != known.contains(singles[m].id)
                        ? known.contains(singles[k].id)
                        : rank(singles[k]) >= rank(singles[m])
                    let survivor = keepFirst ? singles[k] : singles[m]
                    let dropped = keepFirst ? singles[m] : singles[k]
                    singles[k] = mergingOpenings(of: dropped, into: survivor)
                    singles[k].scannedFaces = joinedFaces(survivor.scannedFaces, dropped.scannedFaces)
                    replaced[dropped.id] = survivor.id
                    singles.remove(at: m)
                    continue
                }
                m += 1
            }
            k += 1
        }

        // 3. Single faces → offset outward with an assumed thickness.
        for wall in singles {
            output.append(offsetOutward(wall, rooms: rooms, options: options))
        }

        // A face folded into one that was itself folded points at the last.
        for (id, target) in replaced {
            var last = target
            var hops = 0
            while let next = replaced[last], next != last, hops < walls.count { last = next; hops += 1 }
            replaced[id] = last
        }

        // 4. Offsetting pulled the corners apart; put them back.
        return Result(walls: closeCorners(output, options: options), replaced: replaced, continued: continued)
    }

    // MARK: Pairing

    /// Every two faces that could be the two sides of one wall, likeliest
    /// first: a thin wall is likelier than a thick one, except that a short
    /// scrap must not claim a face from the full-length partner it also has.
    static func facingPairs(
        _ walls: [Wall], inward: [Vec2?], options: Options
    ) -> [(a: Int, b: Int, overlap: Double, gap: Double)] {
        var pairs: [(a: Int, b: Int, overlap: Double, gap: Double)] = []
        for i in walls.indices where walls[i].length > 0.05 {
            for j in walls.indices where j > i && walls[j].length > 0.05 {
                guard let match = facing(walls[i], walls[j], options: options) else { continue }
                // Two faces with a room between them are the two ends of a
                // shallow closet, not the two sides of a wall. Each face has
                // to have its back to the other.
                let across = walls[j].midpoint - walls[i].start
                if let side = inward[i], across.dot(side) > 0 { continue }
                if let side = inward[j], (walls[i].midpoint - walls[j].start).dot(side) > 0 { continue }
                pairs.append((i, j, match.overlap, match.gap))
            }
        }
        var longest = [Double](repeating: 0, count: walls.count)
        for pair in pairs {
            longest[pair.a] = max(longest[pair.a], pair.overlap)
            longest[pair.b] = max(longest[pair.b], pair.overlap)
        }
        func isScrap(_ pair: (a: Int, b: Int, overlap: Double, gap: Double)) -> Bool {
            max(longest[pair.a], longest[pair.b]) > pair.overlap * 2
        }
        return pairs.sorted {
            let first = (isScrap($0) ? 1 : 0, ($0.gap * 100).rounded(), -$0.overlap)
            let second = (isScrap($1) ? 1 : 0, ($1.gap * 100).rounded(), -$1.overlap)
            return first != second ? first < second : ($0.a, $0.b) < ($1.a, $1.b)
        }
    }

    /// Overlap and gap when `b` is the far face of the wall `a` belongs to.
    static func facing(_ a: Wall, _ b: Wall, options: Options) -> (overlap: Double, gap: Double)? {
        let direction = a.direction
        let angle = GeometryAngle.difference(direction.angle, b.direction.angle)
        guard min(angle, abs(.pi - angle)) <= options.angleTolerance else { return nil }
        let normal = direction.perpendicular
        let lateralStart = (b.start - a.start).dot(normal)
        let lateralEnd = (b.end - a.start).dot(normal)
        let gap = abs((lateralStart + lateralEnd) / 2)
        guard gap >= options.pairGapMinimum, gap <= options.pairGapMaximum else { return nil }
        let t1 = (b.start - a.start).dot(direction)
        let t2 = (b.end - a.start).dot(direction)
        let overlap = min(max(t1, t2), a.length) - max(min(t1, t2), 0)
        let required = min(options.minimumOverlap, 0.6 * min(a.length, b.length))
        guard overlap >= required else { return nil }
        return (overlap, gap)
    }

    static func isDuplicate(_ a: Wall, _ b: Wall, options: Options) -> Bool {
        let direction = a.direction
        let angle = GeometryAngle.difference(direction.angle, b.direction.angle)
        guard min(angle, abs(.pi - angle)) <= options.angleTolerance else { return false }
        let normal = direction.perpendicular
        let lateral = abs(((b.start - a.start).dot(normal) + (b.end - a.start).dot(normal)) / 2)
        guard lateral <= options.duplicateLateral else { return false }
        let t1 = (b.start - a.start).dot(direction)
        let t2 = (b.end - a.start).dot(direction)
        let overlap = min(max(t1, t2), a.length) - max(min(t1, t2), 0)
        return overlap >= 0.5 * min(a.length, b.length)
    }

    static func rank(_ wall: Wall) -> Int { rank(wall.confidence) }

    static func rank(_ confidence: CaptureConfidence) -> Int {
        switch confidence {
        case .low: return 0
        case .medium: return 1
        case .high: return 2
        }
    }

    /// The wall between two faces: midway, spanning both, as thick as their gap.
    static func centerline(_ a: Wall, _ b: Wall) -> Wall {
        wall(near: [a], far: [b], known: [], excluding: [])
    }

    /// The wall between two lines of faces. Position and thickness come from
    /// the longest face on each side, never from a mix of them; the others
    /// only say how far the wall runs and what is in it.
    static func wall(near: [Wall], far: [Wall], known: Set<UUID>, excluding taken: Set<UUID>) -> Wall {
        let a = near.max { $0.length < $1.length } ?? near[0]
        let b = far.max { $0.length < $1.length } ?? far[0]
        let all = near + far
        let direction = a.direction
        let normal = direction.perpendicular
        let lateral = ((b.start - a.start).dot(normal) + (b.end - a.start).dot(normal)) / 2
        let base = a.start + normal * (lateral / 2)
        var s0 = 0.0
        var s1 = a.length
        for face in all {
            for end in [face.start, face.end] {
                let t = (end - a.start).dot(direction)
                s0 = min(s0, t)
                s1 = max(s1, t)
            }
        }

        // Identity: what is already on the plan, else the better capture.
        let free = all.filter { !taken.contains($0.id) }
        let identity = free.first { known.contains($0.id) }
            ?? free.reduce(nil as Wall?) { best, face in best.map { rank($0) >= rank(face) } == true ? best : face }
            ?? a
        var wall = identity
        // The wall keeps running the way it did: a door's hand is read
        // along it.
        let isReversed = identity.direction.dot(direction) < 0
        wall.start = base + direction * (isReversed ? s1 : s0)
        wall.end = base + direction * (isReversed ? s0 : s1)
        wall.thickness = abs(lateral)
        wall.thicknessSource = .measured
        wall.height = all.map(\.height).max() ?? a.height
        wall.confidence = all.map(\.confidence).max { rank($0) < rank($1) } ?? a.confidence
        wall.openings = []
        wall.scannedFaces = nil
        for face in all.filter({ known.contains($0.id) }) + all.filter({ !known.contains($0.id) }) {
            wall = mergingOpenings(of: face, into: wall)
            wall.scannedFaces = joinedFaces(wall.scannedFaces, face.scannedFaces)
        }
        return wall
    }

    /// The stretch of a face between two offsets, with the openings in it.
    private static func piece(of wall: Wall, from: Double, to: Double) -> Wall {
        let lo = max(0, from)
        let hi = min(wall.length, to)
        guard hi > lo else { return wall }
        var result = wall
        result.start = wall.point(atOffset: lo)
        result.end = wall.point(atOffset: hi)
        result.openings = wall.openings.compactMap { opening in
            guard opening.centerOffset >= lo, opening.centerOffset < hi else { return nil }
            var moved = opening
            moved.centerOffset -= lo
            return moved
        }
        return result
    }

    static func joinedFaces(_ a: [ScannedFace]?, _ b: [ScannedFace]?) -> [ScannedFace]? {
        guard let b else { return a }
        guard let a else { return b }
        return a + b.filter { !a.contains($0) }
    }

    /// Re-places `source`'s openings on `target` by their world position,
    /// skipping any that land on an opening `target` already has.
    static func mergingOpenings(of source: Wall, into target: Wall) -> Wall {
        var result = target
        let length = result.length
        guard length > 1e-9 else { return result }
        for opening in source.openings {
            let world = source.point(atOffset: opening.centerOffset)
            let along = (world - result.start).dot(result.direction)
            let overlaps = result.openings.contains { existing in
                abs(existing.centerOffset - along) < max(existing.width, opening.width) / 2
            }
            guard !overlaps else { continue }
            var moved = opening
            moved.centerOffset = center(along, width: opening.width, in: length)
            // Hinge side and swing are relative to the way the wall runs.
            if source.direction.dot(result.direction) < 0 {
                moved.swing = opening.swing?.mirrored.reversed
            }
            result.openings.append(moved)
        }
        result.openings.sort { $0.centerOffset < $1.centerOffset }
        return result
    }

    /// Where an opening's middle goes on a wall `length` long: kept inside
    /// the wall, or in the middle of one too short for it. The width is what
    /// was measured and is never trimmed to fit.
    static func center(_ along: Double, width: Double, in length: Double) -> Double {
        width >= length ? length / 2 : min(max(along, width / 2), length - width / 2)
    }

    // MARK: Single faces

    /// Moves a lone face to where the wall's centerline must be, given that
    /// the room it bounds is on one side. What lies behind the face decides
    /// the thickness: a neighbouring room's floor edge within pairing range
    /// is the wall's far face (measured); a neighbour further back makes it
    /// a partition (interior default); nothing behind makes it an exterior
    /// wall. When the room side cannot be told — a face inside one floor
    /// polygon that spans both rooms — the face stays put and is marked as
    /// not known to be a centerline.
    static func offsetOutward(_ wall: Wall, rooms: [RoomShape], options: Options) -> Wall {
        var result = wall
        guard let inward = roomSide(of: wall, rooms: rooms, options: options) else {
            result.thicknessSource = nil
            return result
        }
        let outward = inward * -1
        let mid = wall.midpoint
        // The face's own room lies inward; anything the outward ray reaches
        // belongs to a neighbour.
        let own = Set(rooms.filter { room in
            GeometryOps.polygonContains(room.polygon, mid + inward * options.nearProbe)
                || GeometryOps.polygonContains(room.polygon, mid + inward * options.probeDistance)
        }.map(\.id))
        let behind = rooms
            .filter { !own.contains($0.id) }
            .compactMap { GeometryOps.rayDistance(from: mid, direction: outward, polygon: $0.polygon) }
            .min()

        let thickness: Double
        if let behind, behind >= options.pairGapMinimum, behind <= options.pairGapMaximum {
            thickness = behind
            result.thicknessSource = .measured
        } else if let behind, behind <= options.neighbourReach {
            thickness = options.interiorThickness
            result.thicknessSource = .assumed
        } else {
            thickness = options.exteriorThickness
            result.thicknessSource = .assumed
        }
        result.start = wall.start + outward * (thickness / 2)
        result.end = wall.end + outward * (thickness / 2)
        result.thickness = thickness
        return result
    }

    /// Unit normal pointing from a face into the room it bounds, or nil when
    /// no side can be told. Sampled at three points along the face so a door
    /// cut-out or a notch in one polygon cannot mislead, close in first (the
    /// face sits on the room's floor edge) and further out when the floor
    /// polygon stops short of the face.
    static func roomSide(of wall: Wall, rooms: [RoomShape], options: Options) -> Vec2? {
        let normal = wall.direction.perpendicular
        var plus = 0
        var minus = 0
        for fraction in [0.25, 0.5, 0.75] {
            let p = wall.point(atOffset: wall.length * fraction)
            for reach in [options.nearProbe, options.probeDistance] {
                let inPlus = rooms.contains { GeometryOps.polygonContains($0.polygon, p + normal * reach) }
                let inMinus = rooms.contains { GeometryOps.polygonContains($0.polygon, p - normal * reach) }
                if inPlus != inMinus {
                    if inPlus { plus += 1 } else { minus += 1 }
                    break
                }
                // Inside on both sides: this point cannot tell.
                if inPlus { break }
            }
        }
        guard plus != minus else { return nil }
        return plus > minus ? normal : normal * -1
    }

    // MARK: Corners

    /// Offsetting each face by half its thickness leaves neighbours that met
    /// at a corner a few inches apart. This puts every corner back: two
    /// walls meeting at an angle extend to their intersection, collinear
    /// neighbours join end to end, and a wall ending against another (a
    /// partition on an exterior wall) runs on to that wall's centerline.
    /// Openings stay where they were in the world.
    public static func closeCorners(_ walls: [Wall], options: Options = Options()) -> [Wall] {
        closeCorners(walls, options: options, around: nil) { _ in true }
    }

    /// - Parameters:
    ///   - around: only corners one of these walls takes part in, or every
    ///     corner when nil. Adding a room must not disturb the others.
    ///   - canMove: walls whose ends may be moved; the rest are only met.
    static func closeCorners(
        _ walls: [Wall], options: Options, around: Set<UUID>?, canMove: (Wall) -> Bool
    ) -> [Wall] {
        guard walls.count >= 2 else { return walls }
        let isInvolved = walls.map { around?.contains($0.id) ?? true }
        let mayMove = walls.map(canMove)
        struct End: Hashable {
            var wall: Int
            var isStart: Bool
        }
        func position(_ e: End) -> Vec2 { e.isStart ? walls[e.wall].start : walls[e.wall].end }
        let usable = walls.indices.filter { walls[$0].length > 0.05 }
        let ends = usable.flatMap { [End(wall: $0, isStart: true), End(wall: $0, isStart: false)] }
        let parallelLimit = sin(GeometryAngle.radians(8))

        // Candidate corner pairs, nearest first, each end used once.
        var pairs: [(a: End, b: End, distance: Double)] = []
        for i in ends.indices {
            for j in ends.indices where j > i && ends[i].wall != ends[j].wall
                && (isInvolved[ends[i].wall] || isInvolved[ends[j].wall]) {
                let d = position(ends[i]).distance(to: position(ends[j]))
                if d <= options.cornerReach { pairs.append((ends[i], ends[j], d)) }
            }
        }
        pairs.sort { $0.distance < $1.distance }

        var moved: [End: Vec2] = [:]
        for pair in pairs where moved[pair.a] == nil && moved[pair.b] == nil {
            let wa = walls[pair.a.wall]
            let wb = walls[pair.b.wall]
            let pa = position(pair.a)
            let pb = position(pair.b)
            if abs(wa.direction.cross(wb.direction)) < parallelLimit {
                // Collinear neighbours join end to end; a parallel jog stays.
                guard abs((pb - pa).cross(wa.direction)) <= 0.06 else { continue }
                let joint = !mayMove[pair.a.wall] ? pa : (!mayMove[pair.b.wall] ? pb : pa.midpoint(pb))
                // Each along its own line. Pulling both to one point would
                // tilt a wall that was measured straight.
                moved[pair.a] = wa.start + wa.direction * (joint - wa.start).dot(wa.direction)
                moved[pair.b] = wb.start + wb.direction * (joint - wb.start).dot(wb.direction)
            } else {
                guard let x = GeometryOps.lineIntersection(wa.start, wa.end, wb.start, wb.end),
                      x.distance(to: pa) <= options.cornerReach,
                      x.distance(to: pb) <= options.cornerReach else { continue }
                moved[pair.a] = x
                moved[pair.b] = x
            }
        }

        // Loose ends against another wall run on to its centerline.
        for end in ends where moved[end] == nil && mayMove[end.wall] {
            let wall = walls[end.wall]
            let p = position(end)
            var best: (point: Vec2, gap: Double)? = nil
            for j in usable where j != end.wall && (isInvolved[j] || isInvolved[end.wall]) {
                let other = walls[j]
                guard abs(wall.direction.cross(other.direction)) >= parallelLimit else { continue }
                let gap = GeometryOps.distanceToSegment(p, other.start, other.end)
                // Half of a thick bearing wall lies between its face and its
                // centerline, so the reach grows with the wall.
                guard gap <= max(options.junctionReach, other.thickness / 2 + 0.05),
                      let x = GeometryOps.lineIntersection(wall.start, wall.end, other.start, other.end),
                      x.distance(to: p) <= options.cornerReach else { continue }
                // On the other wall, or just past an end that is itself
                // being extended to this corner.
                let along = (x - other.start).dot(other.direction)
                guard along >= -options.cornerReach, along <= other.length + options.cornerReach else { continue }
                if best == nil || gap < best!.gap { best = (x, gap) }
            }
            if let best { moved[end] = best.point }
        }

        // Where the wall jogs, two corners land on one partition a few inches
        // apart. The partition runs to the farther one; the nearer meets it
        // just short of its end.
        let settled = moved
        func final(_ e: End) -> Vec2 { mayMove[e.wall] ? settled[e] ?? position(e) : position(e) }
        for end in ends where settled[end] != nil {
            let wall = walls[end.wall]
            let outward = wall.direction * (end.isStart ? -1 : 1)
            let p = final(end)
            var reach = 0.005
            for other in ends where other.wall != end.wall && settled[other] != nil {
                guard abs(wall.direction.cross(walls[other.wall].direction)) >= parallelLimit else { continue }
                let offset = final(other) - p
                let beyond = offset.dot(outward)
                guard abs(offset.cross(outward)) <= 0.06, beyond > reach,
                      beyond <= max(options.junctionReach, walls[other.wall].thickness / 2 + 0.10) else { continue }
                reach = beyond
                moved[end] = p + outward * beyond
            }
        }

        guard !moved.isEmpty else { return walls }
        var result = walls
        for i in result.indices where mayMove[i] {
            let start = moved[End(wall: i, isStart: true)] ?? walls[i].start
            let end = moved[End(wall: i, isStart: false)] ?? walls[i].end
            result[i] = relocated(walls[i], start: start, end: end)
        }
        let isMoved = result.indices.map { isInvolved[$0] || result[$0].start != walls[$0].start || result[$0].end != walls[$0].end }
        endOnEachOther(&result, isInvolved: isMoved, mayMove: mayMove)
        return result
    }

    /// Partitions either side of a wall rarely line up. Where they are a foot
    /// apart the wall was found as two, each run on to its own partition, so
    /// the two lie over each other between them. One ends where the other
    /// begins; the partition that falls short of the joint meets a wall there
    /// all the same.
    private static func endOnEachOther(_ walls: inout [Wall], isInvolved: [Bool], mayMove: [Bool]) {
        let parallelLimit = sin(GeometryAngle.radians(8))
        for i in walls.indices where walls[i].length > 0.05 {
            for j in walls.indices where j != i && mayMove[j] && walls[j].length > 0.05 && (isInvolved[i] || isInvolved[j]) {
                for tip in [walls[i].end, walls[i].start] {
                    let a = walls[i], b = walls[j]
                    let outward = tip == a.end ? a.direction : a.direction * -1
                    guard abs(outward.cross(b.direction)) < parallelLimit else { continue }
                    let one = (b.start - tip).dot(outward), two = (b.end - tip).dot(outward)
                    // `b` runs on past the end of `a`, starting a little before it.
                    guard min(one, two) < -1e-6, max(one, two) > 1e-6, min(one, two) > -min(1.0, a.length) else { continue }
                    let near = one < two ? b.start : b.end
                    guard abs((near - tip).cross(outward)) <= 0.06 else { continue }
                    let joint = GeometryOps.closestPointOnSegment(tip, b.start, b.end)
                    walls[j] = one < two ? relocated(b, start: joint, end: b.end) : relocated(b, start: b.start, end: joint)
                }
            }
        }
    }

    /// The wall with new ends; its openings keep their world positions.
    static func relocated(_ wall: Wall, start: Vec2, end: Vec2) -> Wall {
        var result = wall
        result.start = start
        result.end = end
        let length = result.length
        guard length > 1e-9 else { return result }
        let shift = (wall.start - start).dot(wall.direction)
        result.openings = wall.openings.map { opening in
            var moved = opening
            moved.centerOffset = center(opening.centerOffset + shift, width: opening.width, in: length)
            return moved
        }
        return result
    }
}
