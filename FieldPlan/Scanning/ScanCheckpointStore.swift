import Foundation
import RoomPlan
import FieldPlanCore

// MARK: - A room is safe the moment it is accepted (build 15, priority 2 and 3)
//
// Until build 15 accepted rooms lived in an array in `ScanCoordinator` until
// Finish Level ran. An iOS memory kill between the first room and the last
// one lost the entire walk — and the code claimed the opposite in a comment.
//
// Now Accept writes the raw capture, the USDZ and a checkpoint record before
// anything else happens. Reconstruction can still fail, the app can still be
// terminated, and the rooms remain on disk. Everything is keyed by RoomPlan's
// own `CapturedRoom.identifier`, so replaying a checkpoint cannot create the
// same room twice.

@MainActor
final class ScanCheckpointStore {
    static let shared = ScanCheckpointStore()

    private let store = ProjectStore.shared

    enum CheckpointError: LocalizedError {
        case notSaved(String)

        var errorDescription: String? {
            switch self {
            case .notSaved(let reason): return "The room could not be saved to this phone: \(reason)"
            }
        }
    }

    private func indexURL(_ projectID: UUID) -> URL {
        store.scansDir(projectID).appendingPathComponent("checkpoints.json")
    }

    /// Every checkpoint the project has, merged and outstanding alike.
    func checkpoints(for projectID: UUID) -> [RoomCheckpoint] {
        read([RoomCheckpoint].self, at: indexURL(projectID)) ?? []
    }

    /// Reads one of the small index files. One that exists but will not open
    /// is set aside under another name: treating it as empty would let the
    /// next save write over the only record of what was scanned.
    private func read<T: Decodable>(_ type: T.Type, at url: URL) -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try ProjectArchive.decoder().decode(type, from: Data(contentsOf: url))
        } catch {
            let name = "\(url.deletingPathExtension().lastPathComponent)-damaged-\(Int(Date().timeIntervalSince1970)).json"
            try? FileManager.default.moveItem(at: url, to: url.deletingLastPathComponent().appendingPathComponent(name))
            AppLog.store.error("Scan index unreadable, set aside: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        do {
            try ProjectArchive.encoder().encode(value).write(to: url, options: .atomic)
        } catch {
            AppLog.store.error("Scan index write failed: \(error.localizedDescription, privacy: .public)")
            throw CheckpointError.notSaved(error.localizedDescription)
        }
    }

    // MARK: Which rooms share a coordinate space

    /// Kept beside the checkpoints: which walk ("frame") each room and saved
    /// map belongs to, and where that walk was put on the plan.
    struct Frames: Codable {
        var rooms: [UUID: UUID] = [:]
        var maps: [UUID: UUID] = [:]
        var placed: [UUID: Vec2] = [:]
        /// Height of the picked level's floor in each walk's coordinates.
        var floors: [UUID: Double] = [:]
    }

    private func framesURL(_ projectID: UUID) -> URL {
        store.scansDir(projectID).appendingPathComponent("frames.json")
    }

    func frames(for projectID: UUID) -> Frames {
        read(Frames.self, at: framesURL(projectID)) ?? Frames()
    }

    func updateFrames(for projectID: UUID, _ change: (inout Frames) -> Void) throws {
        var frames = frames(for: projectID)
        change(&frames)
        try write(frames, to: framesURL(projectID))
    }

    /// The walk a room belongs to. Rooms saved before this was recorded fall
    /// back to their sensor session, which was one per walk.
    static func frame(of checkpoint: RoomCheckpoint, in frames: Frames) -> UUID {
        frames.rooms[checkpoint.id] ?? checkpoint.scanSessionID ?? checkpoint.projectID
    }

    /// Writes the room to disk and records it. Throws unless the room and its
    /// entry in the index are both safely written: a room that is on disk but
    /// not in the index would never be found again, so the caller has to know.
    @discardableResult
    func checkpoint(
        room: CapturedRoom,
        name: String,
        projectID: UUID,
        levelID: UUID?,
        scanSessionID: UUID?,
        frameID: UUID,
        worldMapCheckpointID: UUID?,
        cameraTransform: [Float]?,
        floorCoverage: Double?,
        wallCoverage: Double?,
        meshChunkCount: Int?
    ) throws -> RoomCheckpoint {
        let scansDir = store.scansDir(projectID)
        let identifier = room.identifier
        var rawName: String?
        var usdzName: String?

        do {
            let data = try CapturedRoomBridge.rawJSON(for: room)
            let file = "\(identifier.uuidString).json"
            try data.write(to: scansDir.appendingPathComponent(file), options: .atomic)
            rawName = file
        } catch {
            AppLog.scan.error("Checkpoint raw write failed: \(error.localizedDescription, privacy: .public)")
            throw CheckpointError.notSaved(error.localizedDescription)
        }
        do {
            let file = "\(identifier.uuidString).usdz"
            try room.export(to: scansDir.appendingPathComponent(file), exportOptions: .parametric)
            usdzName = file
        } catch {
            // A missing USDZ costs a preview, not the data.
            AppLog.scan.error("Checkpoint USDZ export failed: \(error.localizedDescription, privacy: .public)")
        }

        let checkpoint = RoomCheckpoint(
            id: identifier,
            projectID: projectID,
            levelID: levelID,
            scanSessionID: scanSessionID,
            roomName: name,
            suggestedType: nil,
            capturedAt: Date(),
            rawDataFileName: rawName,
            usdzFileName: usdzName,
            worldMapCheckpointID: worldMapCheckpointID,
            cameraTransform: cameraTransform,
            floorCoverage: floorCoverage,
            wallCoverage: wallCoverage,
            meshChunkCount: meshChunkCount)

        let merged = CheckpointStore.merge(checkpoints(for: projectID), with: [checkpoint])
        try updateFrames(for: projectID) { $0.rooms[identifier] = frameID }
        try write(merged, to: indexURL(projectID))
        AppLog.scan.info("Room checkpointed: \(checkpoint.roomName, privacy: .public)")
        return checkpoint
    }

    /// Marks rooms as folded into a snapshot. Safe to call twice.
    func markMerged(_ ids: Set<UUID>, snapshotID: UUID, projectID: UUID) throws {
        guard !ids.isEmpty else { return }
        try write(CheckpointStore.markMerged(checkpoints(for: projectID), ids: ids, snapshotID: snapshotID),
                  to: indexURL(projectID))
    }

    /// Drops a room the owner chose to scan again. Its files stay on disk.
    func forget(_ id: UUID, projectID: UUID) throws {
        try write(checkpoints(for: projectID).filter { $0.id != id }, to: indexURL(projectID))
    }

    /// Names a room that is still waiting to be put on the plan.
    func rename(_ id: UUID, to name: String, projectID: UUID) throws {
        var all = checkpoints(for: projectID)
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        all[index].roomName = name
        try write(all, to: indexURL(projectID))
    }

    /// What an interrupted walk left behind, or nil when there is nothing.
    func unfinished(for projectID: UUID) -> UnfinishedScan? {
        return CheckpointStore.unfinished(
            projectID: projectID,
            checkpoints: checkpoints(for: projectID),
            worldMapAvailable: resumePoint(for: projectID) != nil)
    }

    /// The newest saved map that belongs to the same walk as the unfinished
    /// rooms. A map from an earlier visit is no use: finding the phone's place
    /// in it would put new rooms in that visit's coordinates.
    func resumePoint(for projectID: UUID) -> (map: WorldMapCheckpoint, frameID: UUID)? {
        let frames = frames(for: projectID)
        let outstanding = CheckpointStore.outstanding(checkpoints(for: projectID))
        guard let last = outstanding.max(by: { $0.capturedAt < $1.capturedAt }) else { return nil }
        let frameID = Self.frame(of: last, in: frames)
        let map = SpatialSession.loadCheckpoints(in: worldMapsDir(projectID))
            .filter { map in
                if let known = frames.maps[map.id] { return known == frameID }
                return map.lastAcceptedRoomID.map { id in outstanding.contains { $0.id == id } } ?? false
            }
            .max { $0.savedAt < $1.savedAt }
        return map.map { ($0, frameID) }
    }

    func worldMapsDir(_ projectID: UUID) -> URL {
        let url = store.projectDir(projectID).appendingPathComponent("worldmaps", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Reads captured rooms back from their checkpoints, so a walk can be
    /// finished from what was saved even if nothing is still in memory.
    /// Rooms whose raw file will not decode are reported rather than skipped
    /// silently — a room that cannot be recovered is something the owner has
    /// to know about while still on site.
    func restoreRooms(_ checkpoints: [RoomCheckpoint], projectID: UUID)
        -> (rooms: [(checkpoint: RoomCheckpoint, room: CapturedRoom)], failed: [RoomCheckpoint]) {
        var restored: [(RoomCheckpoint, CapturedRoom)] = []
        var failed: [RoomCheckpoint] = []
        let scansDir = store.scansDir(projectID)
        for checkpoint in checkpoints {
            guard let file = checkpoint.rawDataFileName,
                  let data = try? Data(contentsOf: scansDir.appendingPathComponent(file)),
                  let room = try? CapturedRoomBridge.loadRawRoom(from: data)
            else {
                failed.append(checkpoint)
                continue
            }
            restored.append((checkpoint, room))
        }
        return (restored, failed)
    }

    /// Discards an unfinished session's checkpoints. Only ever called from an
    /// explicit choice — nothing here throws data away on its own.
    func discardUnfinished(for projectID: UUID) throws {
        let remaining = checkpoints(for: projectID).filter { $0.isMerged }
        try write(remaining, to: indexURL(projectID))
        AppLog.scan.info("Unfinished scan discarded on request")
    }
}

extension RoomCheckpoint {
    /// Stand-in older builds stored when no name was typed. It is not a name:
    /// passing it on would stop the room being named from what is in it.
    private static let placeholder = "Auto-labeled room"

    /// The name somebody typed, or nil.
    var typedName: String? {
        let name = roomName.trimmingCharacters(in: .whitespaces)
        return name.isEmpty || name == Self.placeholder ? nil : name
    }
}
