import Foundation
import RoomPlan
import SwiftData
import FieldPlanCore

/// Puts scanned rooms on the Existing Conditions plan: reads them back from
/// disk, hands them to `ScanMerge`, and saves the result together with the
/// photos and the scan catalogue (spec §8, §10, §17, §21).
///
/// Either all of it takes effect or the plan stays as it was. The rooms
/// themselves are never at risk: they stay on disk either way.
@MainActor
enum ScanSaver {

    struct Review {
        var level: LevelGeometry
        var findings: [SpaceFinding]
    }

    struct Outcome {
        var snapshot: PlanSnapshot
        /// Things the owner should be told, in plain words.
        var notices: [String]
        /// A floor with space that looks unscanned, if there is one.
        var review: Review?
    }

    enum SaveError: LocalizedError {
        case nothingToSave
        case unreadable(Int)

        var errorDescription: String? {
            switch self {
            case .nothingToSave: return "There are no scanned rooms to add."
            case .unreadable(let count): return "\(count) saved room(s) could not be read back from this phone."
            }
        }
    }

    /// One room on its way to the plan.
    private struct Pending {
        var id: UUID
        var name: String?
        var room: CapturedRoom
        var capturedAt: Date
        var levelID: UUID?
        var frameID: UUID
        var sessionID: UUID?
        var rawName: String?
        var usdzName: String?
    }

    static func save(
        project: ProjectRecord, rooms: [ScanCoordinator.ScannedRoom],
        liveSession: ScanMerge.Session?, context: ModelContext
    ) async throws -> Outcome {
        let store = ProjectStore.shared
        let checkpoints = ScanCheckpointStore.shared
        let before = try store.existingConditions(for: project, context: context)
        guard !before.isLocked else { throw ProjectStore.StoreError.planLocked(before.name) }
        guard let fallbackLevel = before.levels.first?.id else { throw SaveError.nothingToSave }

        // Rooms come from disk, not from memory, so a walk interrupted earlier
        // is folded in too. Each is keyed by its scanner identifier: one
        // already on the plan is not outstanding and cannot be added twice.
        let frames = checkpoints.frames(for: project.id)
        let outstanding = CheckpointStore.outstanding(checkpoints.checkpoints(for: project.id))
        let restored = checkpoints.restoreRooms(outstanding, projectID: project.id)
        var pending = restored.rooms.map { checkpoint, room in
            Pending(id: checkpoint.id, name: checkpoint.typedName, room: room,
                    capturedAt: checkpoint.capturedAt, levelID: checkpoint.levelID,
                    frameID: ScanCheckpointStore.frame(of: checkpoint, in: frames),
                    sessionID: checkpoint.scanSessionID,
                    rawName: checkpoint.rawDataFileName, usdzName: checkpoint.usdzFileName)
        }
        // Rooms that could not be written when they were scanned.
        for room in rooms {
            guard let captured = room.unsaved, !pending.contains(where: { $0.id == room.id }) else { continue }
            pending.append(Pending(
                id: room.id, name: room.name.isEmpty ? nil : room.name, room: captured,
                capturedAt: room.capturedAt, levelID: nil, frameID: room.frameID, sessionID: room.sessionID))
        }
        guard !pending.isEmpty else {
            throw restored.failed.isEmpty ? SaveError.nothingToSave : SaveError.unreadable(restored.failed.count)
        }
        pending.sort { $0.capturedAt < $1.capturedAt }

        // One group per walk, earliest first, each with its own recordings.
        var order: [UUID] = []
        for room in pending where !order.contains(room.frameID) { order.append(room.frameID) }
        var mergeFrames: [ScanMerge.Frame] = []
        var logs: [UUID: [ScanSessionLog]] = [:]
        for frameID in order {
            let group = pending.filter { $0.frameID == frameID }
            var sessions: [ScanMerge.Session] = []
            var seen: Set<UUID> = []
            for id in group.compactMap(\.sessionID) where seen.insert(id).inserted {
                if let liveSession, liveSession.log.id == id {
                    sessions.append(liveSession)
                } else if let session = await loadSession(id, projectID: project.id) {
                    sessions.append(session)
                }
            }
            logs[frameID] = sessions.map(\.log)
            mergeFrames.append(ScanMerge.Frame(
                id: frameID,
                rooms: group.map { CapturedRoomBridge.dto(from: $0.room, name: $0.name) },
                levelID: group.compactMap(\.levelID).first,
                sessions: sessions,
                placedAt: frames.placed[frameID],
                baseFloor: frames.floors[frameID]))
        }

        // The heavy part, off the main thread so the screen stays alive.
        let input = mergeFrames
        let merged = await Task.detached(priority: .userInitiated) {
            ScanMerge.merge(input, into: before, fallbackLevelID: fallbackLevel)
        }.value
        for warning in merged.warnings { AppLog.geometry.warning("\(warning, privacy: .public)") }

        // Keep the plan as it was, then change it. If anything after this
        // fails, put it back, so trying again starts from the same place.
        try store.rememberPlanBeforeScan(before, roomCount: pending.count, projectID: project.id)
        do {
            try store.saveSnapshot(merged.snapshot, projectID: project.id)
            try checkpoints.updateFrames(for: project.id) { saved in
                saved.placed.merge(merged.offsets) { _, new in new }
                saved.floors.merge(merged.baseFloors) { _, new in new }
            }
            try checkpoints.markMerged(Set(pending.map(\.id)), snapshotID: before.id, projectID: project.id)
        } catch {
            try? store.saveSnapshot(before, projectID: project.id)
            throw error
        }

        // From here on the rooms are on the plan. Whatever goes wrong with the
        // extras is reported, not treated as a failed scan.
        var notices = merged.notices
        if !restored.failed.isEmpty {
            notices.append("\(restored.failed.count) saved room(s) could not be read back and were left out. Their files are still in the project.")
        }
        catalogue(pending, merged: merged, project: project, context: context)
        do {
            for frameID in order {
                let offset = merged.offsets[frameID] ?? Vec2(0, 0)
                let touched = merged.snapshot.levels.filter { merged.touchedLevelIDs.contains($0.id) }
                for log in logs[frameID] ?? [] {
                    try store.importSessionPhotos(log, project: project, levels: touched, offset: offset, context: context)
                }
            }
        } catch {
            notices.append("Some photos taken while scanning could not be added: \(error.localizedDescription)")
        }

        project.updatedAt = Date()
        if project.status == .lead { project.status = .measured }
        if project.activeSnapshotID != before.id {
            project.activeSnapshotID = before.id
            notices.append("The rooms were added to Existing Conditions, which is now the open plan. Your proposed plans were not changed.")
        }
        try store.save(project, context)
        return Outcome(snapshot: merged.snapshot, notices: notices, review: review(merged))
    }

    /// Reads a recording back from disk: the walk was interrupted, or went on
    /// in a second session. Large files, so not on the main thread.
    private static func loadSession(_ id: UUID, projectID: UUID) async -> ScanMerge.Session? {
        let folder = ProjectStore.shared.sessionDir(projectID: projectID, sessionID: id)
        return await Task.detached(priority: .userInitiated) { () -> ScanMerge.Session? in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(ScanSessionLog.fileName)),
                  let log = try? ProjectArchive.decoder().decode(ScanSessionLog.self, from: data) else { return nil }
            let chunks = ProjectPackage.files(in: folder.appendingPathComponent(ScanSessionLog.meshDirectory))
                .filter { $0.pathExtension == ScanSessionLog.meshFileExtension }
                .compactMap { file in (try? Data(contentsOf: file)).flatMap { try? MeshChunkCodec.decode($0) } }
            return ScanMerge.Session(log: log, chunks: chunks, grid: nil)
        }.value
    }

    /// Lists each capture in the project. A capture is recognised by its file
    /// name, so the same one is never listed twice.
    private static func catalogue(
        _ rooms: [Pending], merged: ScanMerge.Result, project: ProjectRecord, context: ModelContext
    ) {
        let scansDir = ProjectStore.shared.scansDir(project.id)
        let known = Set(project.scans.compactMap(\.rawDataFileName))
        for room in rooms {
            var rawName = room.rawName
            if rawName == nil {
                // Writing failed when the room was scanned; there may be
                // space for it now.
                let file = "\(room.id.uuidString).json"
                do {
                    try CapturedRoomBridge.rawJSON(for: room.room)
                        .write(to: scansDir.appendingPathComponent(file), options: .atomic)
                    rawName = file
                } catch {
                    AppLog.scan.error("Raw scan save failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            if let rawName, known.contains(rawName) { continue }
            let record = ScanRecord(
                levelID: merged.levelOfRoom[room.id],
                roomName: room.name ?? merged.snapshot.levels.flatMap(\.rooms)
                    .first { $0.id == room.id || $0.sourceScanID == room.id }?.name ?? "Room",
                capturedAt: room.capturedAt, rawDataFileName: rawName, usdzFileName: room.usdzName,
                sessionID: room.sessionID)
            record.project = project
            context.insert(record)
        }
    }

    /// Before leaving the property: does anything look unscanned?
    private static func review(_ merged: ScanMerge.Result) -> Review? {
        for id in merged.touchedLevelIDs {
            guard let level = merged.snapshot.levels.first(where: { $0.id == id }) else { continue }
            let findings = MissingSpaceDetector.findings(for: level, levels: merged.snapshot.levels)
            if !findings.isEmpty { return Review(level: level, findings: findings) }
        }
        return nil
    }
}
