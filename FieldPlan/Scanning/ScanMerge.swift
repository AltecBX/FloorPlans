import Foundation
import FieldPlanCore

// MARK: - Putting scanned rooms on the plan
//
// Rooms scanned in one unbroken walk share a coordinate space — a "frame" —
// and fit together exactly as captured. A new visit, or a walk that lost its
// place, starts a different frame with its own origin and direction. Drawing
// two frames at their raw coordinates stacks unrelated rooms on top of each
// other and then "finds" new rooms where their walls cross.
//
// So each frame is assembled on its own first, scored against its own sensor
// recording, and only then set down: in place if the plan is empty, over the
// floor below if this is a new story, or beside what is already drawn. Rooms
// already on the plan are never touched by a frame they do not belong to.
//
// Pure geometry: no files, no database, safe to run off the main thread.

enum ScanMerge {

    /// What the sensors recorded during (part of) one frame.
    struct Session: Sendable {
        var log: ScanSessionLog
        var chunks: [MeshChunk]
        /// The coverage map built live, for the floor the session started on.
        var grid: CoverageGrid?
    }

    struct Frame: Sendable {
        var id: UUID
        /// In the order they were scanned. The first decides which floor is
        /// the one the owner picked.
        var rooms: [ScannedRoomDTO]
        /// The level picked when the first room was scanned.
        var levelID: UUID?
        var sessions: [Session]
        /// Where this frame was put earlier, when rooms from it are already
        /// on the plan. More rooms then join them exactly.
        var placedAt: Vec2?
        /// Height, in the scan's own coordinates, of the floor belonging to
        /// `levelID`. Known once the frame has been placed; without it, the
        /// first room scanned sets it.
        var baseFloor: Double? = nil
    }

    struct Result: Sendable {
        var snapshot: PlanSnapshot
        var touchedLevelIDs: [UUID] = []
        var levelOfRoom: [UUID: UUID] = [:]
        var offsets: [UUID: Vec2] = [:]
        var baseFloors: [UUID: Double] = [:]
        /// Things the owner should be told, in plain words.
        var notices: [String] = []
        var warnings: [String] = []
    }

    /// One floor's worth of a frame.
    private struct Placement {
        var levelID: UUID
        var rooms: [ScannedRoomDTO]
        /// Floor height in the scan's own frame.
        var scanElevation: Double
        /// Floor height as stored, relative to the level the owner picked.
        var levelElevation: Double
        var isBase: Bool
    }

    /// Gap left between rooms from separate walks, in metres.
    private static let gap = 1.0

    static func merge(_ frames: [Frame], into snapshot: PlanSnapshot, fallbackLevelID: UUID) -> Result {
        var result = Result(snapshot: snapshot)
        for frame in frames where !frame.rooms.isEmpty {
            let placements = place(frame, fallbackLevelID: fallbackLevelID, result: &result)
            if let offset = frame.placedAt {
                join(placements, frame: frame, offset: offset, result: &result)
                result.offsets[frame.id] = offset
            } else {
                result.offsets[frame.id] = setDown(placements, frame: frame, result: &result)
            }
        }
        return result
    }

    // MARK: Which level

    /// Groups a frame's rooms by floor height and decides each group's level.
    /// The group holding the first room is the level the owner picked; any
    /// other is a story up or down from it.
    private static func place(_ frame: Frame, fallbackLevelID: UUID, result: inout Result) -> [Placement] {
        let levels = result.snapshot.levels
        let picked = frame.levelID.flatMap { id in levels.first { $0.id == id }?.id } ?? fallbackLevelID
        guard let pickedIndex = levels.firstIndex(where: { $0.id == picked }) else { return [] }
        let groups = LevelAssignment.groupByFloor(frame.rooms)
        let baseIndex = groups.firstIndex { $0.rooms.contains { $0.id == frame.rooms[0].id } } ?? 0
        let baseFloor = frame.baseFloor ?? groups[baseIndex].elevation
        result.baseFloors[frame.id] = baseFloor
        let baseHeight = levels[pickedIndex].elevation ?? 0
        result.snapshot.levels[pickedIndex].elevation = baseHeight

        var placements: [Placement] = []
        for (index, group) in groups.enumerated() {
            let rise = group.elevation - baseFloor
            let height = baseHeight + rise
            // Rooms added later may all be on another floor, in which case
            // no group here belongs to the level the owner picked.
            let isBase = frame.baseFloor == nil ? index == baseIndex : abs(rise) <= 1.2
            var levelID = picked
            if !isBase,
               let waiting = emptyLevel(at: height, from: levels[pickedIndex], in: result.snapshot.levels) {
                // The owner already added this floor and it is still empty.
                levelID = waiting
                if let i = result.snapshot.levels.firstIndex(where: { $0.id == waiting }) {
                    result.snapshot.levels[i].elevation = height
                }
            } else if !isBase,
               let assignment = LevelAssignment.assign(
                elevation: height, selectedLevelID: picked, levels: result.snapshot.levels) {
                if let created = assignment.createdLevel { result.snapshot.levels.append(created) }
                if let message = assignment.message { result.notices.append(message) }
                levelID = assignment.levelID
            }
            placements.append(Placement(
                levelID: levelID, rooms: group.rooms, scanElevation: group.elevation,
                levelElevation: height, isBase: isBase))
            for room in group.rooms { result.levelOfRoom[room.id] = levelID }
        }
        return placements
    }

    /// An empty level the owner added by hand for the story at `height`.
    private static func emptyLevel(at height: Double, from picked: LevelGeometry, in levels: [LevelGeometry]) -> UUID? {
        let rise = height - (picked.elevation ?? 0)
        guard abs(rise) > 1.2 else { return nil }
        var stories = Int((rise / 3.0).rounded())
        if stories == 0 { stories = rise > 0 ? 1 : -1 }
        return levels.first {
            $0.id != picked.id && $0.storyIndex == picked.storyIndex + stories
                && $0.elevation == nil && $0.walls.isEmpty && $0.rooms.isEmpty
        }?.id
    }

    // MARK: A frame the plan has not seen

    private static func setDown(_ placements: [Placement], frame: Frame, result: inout Result) -> Vec2 {
        // Assemble every floor of the frame apart from the plan.
        var fresh: [(placement: Placement, level: LevelGeometry)] = []
        for placement in placements {
            guard let target = result.snapshot.levels.first(where: { $0.id == placement.levelID }) else { continue }
            let conversion = ScanConversion.convert(rooms: placement.rooms)
            result.warnings += conversion.warnings
            let empty = LevelGeometry(id: target.id, name: target.name, storyIndex: target.storyIndex,
                                      elevation: placement.levelElevation)
            let built = ScanConversion.merge(conversion, into: empty)
            fresh.append((placement, score(built, placement: placement, frame: frame)))
        }

        let offset = freeSpot(for: fresh, levels: result.snapshot.levels, result: &result)
        for (placement, built) in fresh {
            guard let index = result.snapshot.levels.firstIndex(where: { $0.id == placement.levelID }) else { continue }
            let moved = LevelRegistration.translated(built, by: offset)
            var level = result.snapshot.levels[index]
            let wasEmpty = level.walls.isEmpty && level.rooms.isEmpty

            // The same capture can only be on a level once.
            let wallIDs = Set(moved.walls.map(\.id))
            let roomIDs = Set(moved.rooms.map(\.id))
            let fixtureIDs = Set(moved.fixtures.map(\.id))
            level.walls.removeAll { wallIDs.contains($0.id) }
            level.rooms.removeAll { roomIDs.contains($0.id) }
            level.fixtures.removeAll { fixtureIDs.contains($0.id) }

            var taken = Set(level.rooms.map(\.name))
            for var room in moved.rooms {
                // Numbering started over for this walk; carry on from the
                // plan's. A name somebody typed is left as typed.
                let base = room.type == .other ? "Room" : room.type.displayName
                if taken.contains(room.name), room.name == base || room.name.hasPrefix(base + " ") {
                    room.name = ScanConversion.autoName(for: room.type, avoiding: taken)
                }
                taken.insert(room.name)
                level.rooms.append(room)
            }
            level.walls += moved.walls
            level.fixtures += moved.fixtures
            // A compass reading belongs to the direction this frame faces,
            // so it only speaks for a plan made of this frame alone.
            if wasEmpty, level.northAngle == nil { level.northAngle = north(frame) }
            finish(&level, placement: placement, frame: frame)
            result.snapshot.levels[index] = level
            touch(level.id, &result)
        }
        return offset
    }

    /// How far to move a new frame so it lands somewhere sensible. One move
    /// for the whole frame, so floors scanned together stay stacked.
    private static func freeSpot(
        for fresh: [(placement: Placement, level: LevelGeometry)], levels: [LevelGeometry], result: inout Result
    ) -> Vec2 {
        var crowded: [(existing: Rect2, new: Rect2, name: String)] = []
        for (placement, built) in fresh {
            guard let level = levels.first(where: { $0.id == placement.levelID }) else { continue }
            let existing = level.bounds
            let new = built.bounds
            if !existing.isNull, !new.isNull { crowded.append((existing, new, level.name)) }
        }
        if let first = crowded.first {
            let right = crowded.map { $0.existing.maxX + gap - $0.new.minX }.max() ?? 0
            result.notices.append(
                "These rooms were scanned separately from the ones already on \(first.name), so they were placed beside them. Next time, scan the whole floor in one walk and the rooms fit together by themselves.")
            return Vec2(right, first.existing.minY - first.new.minY)
        }

        // Nothing in the way. If this is a new story of a house that already
        // has one, stand it over the nearest floor, staircase on staircase.
        guard let base = fresh.first(where: { $0.placement.isBase }) ?? fresh.first else { return Vec2(0, 0) }
        let story = base.level.storyIndex
        let nearest = levels
            .filter { level in !level.bounds.isNull && !fresh.contains { $0.placement.levelID == level.id } }
            .min { abs($0.storyIndex - story) < abs($1.storyIndex - story) }
        guard let nearest else { return Vec2(0, 0) }
        if let byStairs = LevelRegistration.alignByStairs(base.level, to: nearest) {
            result.notices.append("\(base.level.name) was lined up with \(nearest.name) at the stairs.")
            return byStairs.shift
        }
        if let byOutline = LevelRegistration.alignByFootprint(base.level, to: nearest) {
            result.notices.append("\(base.level.name) was centered over \(nearest.name). Check that the walls line up.")
            return byOutline.shift
        }
        return Vec2(0, 0)
    }

    // MARK: More rooms from a frame already on the plan

    /// Works in the scan's own coordinates by bringing the plan to the scan
    /// rather than the other way round: the sensor recording that scores the
    /// walls is in those coordinates and cannot be moved.
    private static func join(_ placements: [Placement], frame: Frame, offset: Vec2, result: inout Result) {
        for placement in placements {
            guard let index = result.snapshot.levels.firstIndex(where: { $0.id == placement.levelID }) else { continue }
            let before = LevelRegistration.translated(result.snapshot.levels[index], by: offset * -1)
            let conversion = ScanConversion.convert(rooms: placement.rooms)
            result.warnings += conversion.warnings
            var level = ScanConversion.merge(conversion, into: before)
            level = score(level, placement: placement, frame: frame)

            // Scoring looks at every wall, but this recording knows nothing
            // about rooms scanned another day. Give those their score back.
            let walls = Dictionary(before.walls.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for i in level.walls.indices {
                guard let old = walls[level.walls[i].id] else { continue }
                level.walls[i].evidence = old.evidence
                let openings = Dictionary(old.openings.map { ($0.id, $0.evidence) }, uniquingKeysWith: { a, _ in a })
                for j in level.walls[i].openings.indices {
                    if let evidence = openings[level.walls[i].openings[j].id] {
                        level.walls[i].openings[j].evidence = evidence
                    }
                }
            }
            for i in level.rooms.indices {
                if let old = before.room(withID: level.rooms[i].id) { level.rooms[i].evidence = old.evidence }
            }
            for i in level.fixtures.indices {
                if let old = before.fixtures.first(where: { $0.id == level.fixtures[i].id }) {
                    level.fixtures[i].evidence = old.evidence
                }
            }
            level = LevelRegistration.translated(level, by: offset)
            finish(&level, placement: placement, frame: frame)
            result.snapshot.levels[index] = level
            touch(level.id, &result)
        }
    }

    // MARK: Evidence

    private static func score(_ level: LevelGeometry, placement: Placement, frame: Frame) -> LevelGeometry {
        guard let first = frame.sessions.first else { return level }
        let chunks = frame.sessions.flatMap(\.chunks)
        let grid: CoverageGrid?
        if placement.isBase, frame.sessions.count == 1, let live = first.grid {
            grid = live
        } else if chunks.isEmpty {
            grid = nil
        } else {
            grid = CoverageGrid.build(chunks: chunks, poses: frame.sessions.flatMap(\.log.poses),
                                      floorElevation: placement.scanElevation)
        }
        // A session cut short never wrote its summary; work it out now.
        let tracking = frame.sessions.map { ($0.log.summary ?? $0.log.computeSummary()).trackingNormalFraction }
        return EvidenceAttachment.attach(
            to: level, grid: grid, chunks: chunks,
            trackingNormalFraction: tracking.reduce(0, +) / Double(tracking.count),
            sessionID: first.log.id)
    }

    private static func north(_ frame: Frame) -> Double? {
        NorthEstimator.northAngle(from: frame.sessions.flatMap(\.log.headings))
    }

    private static func finish(_ level: inout LevelGeometry, placement: Placement, frame: Frame) {
        if level.elevation == nil { level.elevation = placement.levelElevation }
        let known = level.scanSessionIDs ?? []
        let new = frame.sessions.map(\.log.id).filter { !known.contains($0) }
        if !new.isEmpty { level.scanSessionIDs = known + new }
    }

    private static func touch(_ id: UUID, _ result: inout Result) {
        if !result.touchedLevelIDs.contains(id) { result.touchedLevelIDs.append(id) }
    }
}
