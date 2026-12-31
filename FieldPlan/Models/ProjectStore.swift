import Foundation
import SwiftData
import UIKit
import FieldPlanCore

/// File-system storage for a project's heavy data (geometry snapshots, raw
/// scans, photos, exports) plus lifecycle operations. All writes are atomic;
/// a crash mid-write never corrupts an inspection (spec §4, §46).
///
/// Layout: Application Support/FieldPlan/Projects/<projectID>/
///   snapshots/<snapshotID>.json     PlanSnapshot (canonical geometry)
///   scans/<scanID>.json|.usdz       raw RoomPlan output
///   photos/<photoID>.jpg|-thumb.jpg
///   exports/<generated files>
///   project.json                    everything the database knows about the
///                                   project, so it can be rebuilt from here
///   undo/last-scan.json             the plan as it was before the last scan
@MainActor
final class ProjectStore: ObservableObject {
    static let shared = ProjectStore()

    enum StoreError: LocalizedError {
        case snapshotMissing(UUID)
        case importUnreadable(String)
        case planLocked(String)
        case projectUnreadable([String])
        case photoUnreadable
        case scanUnfinished(String)

        var errorDescription: String? {
            switch self {
            case .snapshotMissing(let id):
                return "Plan version \(id.uuidString.prefix(8)) is missing its geometry file."
            case .importUnreadable(let reason):
                return "Could not import the package: \(reason)"
            case .planLocked(let name):
                return "“\(name)” is locked, so nothing was changed. Unlock it in Plan Versions first."
            case .projectUnreadable(let files):
                return "Some plan files could not be read (\(files.joined(separator: ", "))), so nothing was copied."
            case .scanUnfinished(let name):
                return "“\(name)” has a scan that is not finished. Finish or discard it first."
            case .photoUnreadable:
                return "The photo could not be saved in a readable format."
            }
        }
    }

    let root: URL
    /// Application Support/FieldPlan — app-wide files such as the price list.
    let appFolder: URL
    /// Where a project is put together before it is allowed to appear.
    private let stagingRoot: URL

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        appFolder = support.appendingPathComponent("FieldPlan", isDirectory: true)
        root = appFolder.appendingPathComponent("Projects", isDirectory: true)
        stagingRoot = appFolder.appendingPathComponent("Staging", isDirectory: true)
        // Anything still here belongs to an import the app never finished.
        try? FileManager.default.removeItem(at: stagingRoot)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    // MARK: - Directories

    func projectDir(_ projectID: UUID) -> URL {
        root.appendingPathComponent(projectID.uuidString, isDirectory: true)
    }

    func dir(_ projectID: UUID, _ sub: String) -> URL {
        let url = projectDir(projectID).appendingPathComponent(sub, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func snapshotsDir(_ id: UUID) -> URL { dir(id, "snapshots") }
    func scansDir(_ id: UUID) -> URL { dir(id, "scans") }
    func photosDir(_ id: UUID) -> URL { dir(id, "photos") }
    func exportsDir(_ id: UUID) -> URL { dir(id, "exports") }
    /// Sensor sessions: `sessions/<sessionID>/session.json` plus meshes,
    /// keyframes and photos (spec §4, §21).
    func sessionsDir(_ id: UUID) -> URL { dir(id, "sessions") }

    func sessionDir(projectID: UUID, sessionID: UUID) -> URL {
        sessionsDir(projectID).appendingPathComponent(sessionID.uuidString, isDirectory: true)
    }

    // MARK: - Sensor sessions

    func loadSessionLog(projectID: UUID, sessionID: UUID) throws -> ScanSessionLog {
        let url = sessionDir(projectID: projectID, sessionID: sessionID)
            .appendingPathComponent(ScanSessionLog.fileName)
        let data = try Data(contentsOf: url)
        return try ProjectArchive.decoder().decode(ScanSessionLog.self, from: data)
    }

    /// Every mesh chunk a session wrote, decoded from its binary files.
    func loadMeshChunks(projectID: UUID, sessionID: UUID) -> [MeshChunk] {
        let meshDir = sessionDir(projectID: projectID, sessionID: sessionID)
            .appendingPathComponent(ScanSessionLog.meshDirectory, isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: meshDir, includingPropertiesForKeys: nil) else {
            return []
        }
        return files
            .filter { $0.pathExtension == ScanSessionLog.meshFileExtension }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? MeshChunkCodec.decode(data)
            }
    }

    nonisolated func directorySize(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    /// Turns a session's positioned photos into project photos so they show
    /// in the gallery, the report and as markers on the plan (spec §17).
    ///
    /// Safe to call more than once for the same session: a photo already in
    /// the project is only told which room it belongs to, once that is known.
    /// `offset` is how far the session's rooms were moved when they were put
    /// on the plan.
    @discardableResult
    func importSessionPhotos(
        _ log: ScanSessionLog, project: ProjectRecord, levels: [LevelGeometry] = [],
        offset: Vec2 = Vec2(0, 0), context: ModelContext
    ) throws -> Int {
        guard !log.photos.isEmpty else { return 0 }
        let source = sessionDir(projectID: project.id, sessionID: log.id)
            .appendingPathComponent(ScanSessionLog.photoDirectory, isDirectory: true)
        let dir = photosDir(project.id)
        var added = 0
        for photo in log.photos {
            let fileName = "\(photo.id.uuidString).jpg"
            let position = photo.planPosition + offset
            var home: (level: UUID, room: UUID)? = nil
            for level in levels where home == nil {
                if let room = level.rooms.first(where: { GeometryOps.polygonContains($0.polygon, position) }) {
                    home = (level.id, room.id)
                }
            }
            if let existing = project.photos.first(where: { $0.fileName == fileName }) {
                if !levels.isEmpty {
                    existing.planX = position.x
                    existing.planY = position.y
                    if existing.roomID == nil, let home {
                        existing.roomID = home.room
                        existing.levelID = home.level
                    }
                }
                continue
            }
            let sourceURL = source.appendingPathComponent(photo.fileName)
            guard let image = UIImage(contentsOfFile: sourceURL.path) else {
                AppLog.store.error("Scan photo missing: \(photo.fileName, privacy: .public)")
                continue
            }
            let target = dir.appendingPathComponent(fileName)
            if !FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.copyItem(at: sourceURL, to: target)
            }
            let thumbName = "\(photo.id.uuidString)-thumb.jpg"
            if let thumbData = Self.thumbnail(of: image, maxDimension: 400).jpegData(compressionQuality: 0.7) {
                try thumbData.write(to: dir.appendingPathComponent(thumbName), options: .atomic)
            }
            // The record gets its own ID: a copy of this project may hold the
            // same scan, and record IDs are unique across the whole app.
            let record = PhotoRecord(
                fileName: fileName, thumbnailFileName: thumbName,
                caption: photo.caption, roomID: home?.room, levelID: home?.level ?? photo.levelID,
                createdAt: log.startedAt.addingTimeInterval(photo.time),
                planX: position.x, planY: position.y,
                planHeading: photo.planHeading, scanSessionID: log.id)
            record.project = project
            context.insert(record)
            added += 1
        }
        try save(project, context)
        return added
    }

    /// Photos taken during a scan that was closed or cut off before Finish.
    /// They are on disk but not in the project; this brings them in. Session
    /// files are large, so only sessions with photos still missing are read.
    func recoverSessionPhotos(project: ProjectRecord, context: ModelContext) throws {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: sessionsDir(project.id), includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            guard let sessionID = UUID(uuidString: folder.lastPathComponent) else { continue }
            let taken = ProjectPackage.files(in: folder.appendingPathComponent(ScanSessionLog.photoDirectory)).count
            let known = project.photos.filter { $0.scanSessionID == sessionID }.count
            guard taken > known,
                  let log = try? loadSessionLog(projectID: project.id, sessionID: sessionID),
                  log.photos.count > known else { continue }
            try importSessionPhotos(log, project: project, context: context)
        }
    }

    // MARK: - Snapshots (geometry versions)

    /// Keyed by project as well as plan, so two projects can never be shown
    /// each other's geometry.
    private struct PlanKey: Hashable {
        var projectID: UUID
        var snapshotID: UUID
    }

    private var snapshotCache: [PlanKey: PlanSnapshot] = [:]

    func snapshotURL(projectID: UUID, snapshotID: UUID) -> URL {
        snapshotsDir(projectID).appendingPathComponent("\(snapshotID.uuidString).json")
    }

    func loadSnapshot(projectID: UUID, snapshotID: UUID) throws -> PlanSnapshot {
        let key = PlanKey(projectID: projectID, snapshotID: snapshotID)
        if let cached = snapshotCache[key] { return cached }
        let url = snapshotURL(projectID: projectID, snapshotID: snapshotID)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw StoreError.snapshotMissing(snapshotID)
        }
        let data = try Data(contentsOf: url)
        let stored = try ProjectArchive.decoder().decode(PlanSnapshot.self, from: data)
        // Geometry semantics are versioned: a plan written before walls
        // became centerlines is brought forward once and written back, so
        // the migration never runs twice.
        let snapshot = GeometryMigration.migrate(stored)
        if snapshot.schemaVersion != stored.schemaVersion {
            // os.Logger has no interpolation for an optional Int, so the
            // version is unwrapped before it reaches the message.
            let version = snapshot.schemaVersion ?? GeometryMigration.currentSchemaVersion
            AppLog.store.info("Migrated snapshot \(snapshot.name, privacy: .public) to geometry schema v\(version)")
            try writeSnapshot(snapshot, projectID: projectID)
        }
        snapshotCache[key] = snapshot
        return snapshot
    }

    /// Saves an edited plan. A locked plan refuses changes here, at the one
    /// door every screen goes through, rather than trusting each of them to
    /// check. Locking and unlocking are still allowed: those are the saves
    /// where the lock itself changes.
    func saveSnapshot(_ snapshot: PlanSnapshot, projectID: UUID) throws {
        if snapshot.isLocked,
           let stored = try? loadSnapshot(projectID: projectID, snapshotID: snapshot.id),
           stored.isLocked, stored != snapshot {
            throw StoreError.planLocked(stored.name)
        }
        try writeSnapshot(snapshot, projectID: projectID)
    }

    private func writeSnapshot(_ snapshot: PlanSnapshot, projectID: UUID) throws {
        let url = snapshotURL(projectID: projectID, snapshotID: snapshot.id)
        let data = try ProjectArchive.encoder().encode(snapshot)
        try data.write(to: url, options: .atomic)
        snapshotCache[PlanKey(projectID: projectID, snapshotID: snapshot.id)] = snapshot
        AppLog.store.info("Saved snapshot \(snapshot.name, privacy: .public) (\(data.count) bytes)")
    }

    func deleteSnapshotFile(projectID: UUID, snapshotID: UUID) {
        snapshotCache[PlanKey(projectID: projectID, snapshotID: snapshotID)] = nil
        try? FileManager.default.removeItem(at: snapshotURL(projectID: projectID, snapshotID: snapshotID))
    }

    func invalidateCache(_ snapshotID: UUID? = nil) {
        if let snapshotID {
            snapshotCache = snapshotCache.filter { $0.key.snapshotID != snapshotID }
        } else {
            snapshotCache.removeAll()
        }
    }

    /// The project's Existing Conditions snapshot, created on first use.
    func existingConditions(for project: ProjectRecord, context: ModelContext) throws -> PlanSnapshot {
        if let record = project.snapshots.first(where: { $0.kind == .existingConditions }) {
            return try loadSnapshot(projectID: project.id, snapshotID: record.id)
        }
        // Before drawing a blank plan, look for one on disk. Build 17 and
        // earlier could move a project's records to its copy when it was
        // duplicated, leaving the plan files here with nothing pointing at
        // them. Starting blank would hide work that is still there.
        if project.snapshots.isEmpty, try adoptPlansOnDisk(for: project, context: context),
           let record = project.snapshots.first(where: { $0.kind == .existingConditions }) {
            return try loadSnapshot(projectID: project.id, snapshotID: record.id)
        }
        let snapshot = PlanSnapshot(
            name: "Existing Conditions",
            kind: .existingConditions,
            isLocked: false,
            levels: [LevelGeometry(name: "First Floor", storyIndex: 0)],
            schemaVersion: GeometryMigration.currentSchemaVersion
        )
        try saveSnapshot(snapshot, projectID: project.id)
        let record = SnapshotRecord(
            id: snapshot.id, name: snapshot.name, kind: .existingConditions, isLocked: false)
        record.project = project
        context.insert(record)
        if project.activeSnapshotID == nil {
            project.activeSnapshotID = snapshot.id
        }
        try save(project, context)
        return snapshot
    }

    /// Active (working) snapshot for a project; defaults to Existing Conditions.
    func activeSnapshot(for project: ProjectRecord, context: ModelContext) throws -> PlanSnapshot {
        if let id = project.activeSnapshotID,
           project.snapshots.contains(where: { $0.id == id }),
           let snapshot = try? loadSnapshot(projectID: project.id, snapshotID: id) {
            return snapshot
        }
        return try existingConditions(for: project, context: context)
    }

    /// Duplicates a snapshot into a new editable proposed plan (spec §23).
    @discardableResult
    func duplicateSnapshot(
        _ source: PlanSnapshot, named name: String,
        project: ProjectRecord, context: ModelContext
    ) throws -> PlanSnapshot {
        let copy = source.duplicatedAsProposed(named: name)
        try saveSnapshot(copy, projectID: project.id)
        let record = SnapshotRecord(id: copy.id, name: copy.name, kind: .proposed, isLocked: false)
        record.project = project
        context.insert(record)
        try save(project, context)
        return copy
    }

    /// Updates geometry of one level inside a snapshot and persists.
    func updateLevel(
        _ level: LevelGeometry, in snapshot: PlanSnapshot, projectID: UUID
    ) throws -> PlanSnapshot {
        var updated = snapshot
        if let index = updated.levels.firstIndex(where: { $0.id == level.id }) {
            updated.levels[index] = level
        } else {
            updated.levels.append(level)
        }
        try saveSnapshot(updated, projectID: projectID)
        return updated
    }

    /// Locks or unlocks a plan, in the database and in its file together.
    func setLocked(_ locked: Bool, _ record: SnapshotRecord, project: ProjectRecord, context: ModelContext) throws {
        var snapshot = try loadSnapshot(projectID: project.id, snapshotID: record.id)
        snapshot.isLocked = locked
        try saveSnapshot(snapshot, projectID: project.id)
        record.isLocked = locked
        try save(project, context)
    }

    // MARK: - Photos

    func savePhoto(
        _ image: UIImage, project: ProjectRecord, context: ModelContext,
        caption: String = "", roomID: UUID? = nil, levelID: UUID? = nil,
        wallID: UUID? = nil, measurementID: UUID? = nil
    ) throws -> PhotoRecord {
        let id = UUID()
        let fileName = "\(id.uuidString).jpg"
        let thumbName = "\(id.uuidString)-thumb.jpg"
        let dir = photosDir(project.id)

        guard let jpeg = image.jpegData(compressionQuality: 0.85) else {
            throw StoreError.photoUnreadable
        }
        try jpeg.write(to: dir.appendingPathComponent(fileName), options: .atomic)

        let thumb = Self.thumbnail(of: image, maxDimension: 400)
        if let thumbData = thumb.jpegData(compressionQuality: 0.7) {
            try? thumbData.write(to: dir.appendingPathComponent(thumbName), options: .atomic)
        }

        let record = PhotoRecord(
            id: id, fileName: fileName, thumbnailFileName: thumbName,
            caption: caption, roomID: roomID, levelID: levelID,
            wallID: wallID, measurementID: measurementID)
        record.project = project
        context.insert(record)
        project.updatedAt = Date()
        try save(project, context)
        return record
    }

    func photoURL(_ record: PhotoRecord, projectID: UUID) -> URL {
        photosDir(projectID).appendingPathComponent(record.fileName)
    }

    func thumbnailURL(_ record: PhotoRecord, projectID: UUID) -> URL? {
        record.thumbnailFileName.map { photosDir(projectID).appendingPathComponent($0) }
    }

    func loadImage(_ record: PhotoRecord, projectID: UUID, thumbnail: Bool = false) -> UIImage? {
        if thumbnail, let url = thumbnailURL(record, projectID: projectID),
           let image = UIImage(contentsOfFile: url.path) {
            return image
        }
        return UIImage(contentsOfFile: photoURL(record, projectID: projectID).path)
    }

    nonisolated static func thumbnail(of image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let scale = min(1, maxDimension / max(size.width, size.height))
        guard scale < 1 else { return image }
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: target)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    // MARK: - Saving

    /// Last description written for each project, so an unchanged one is not
    /// written again.
    private var writtenManifests: [UUID: Int] = [:]

    /// Saves the database and refreshes the project's own description on
    /// disk. Use this instead of `context.save()` for anything belonging to a
    /// project: if the database is ever lost, that description is what brings
    /// the project back.
    func save(_ project: ProjectRecord, _ context: ModelContext) throws {
        try context.save()
        writeManifest(project)
    }

    /// Refreshes the description of every project. Called when the app goes
    /// to the background, which also catches changes other screens saved
    /// without going through `save`.
    func refreshManifests(_ context: ModelContext) {
        let projects = (try? context.fetch(FetchDescriptor<ProjectRecord>())) ?? []
        for project in projects { writeManifest(project) }
    }

    private func writeManifest(_ project: ProjectRecord) {
        let archive = describe(project, plans: [])
        do {
            var hasher = Hasher()
            // The export date differs every time and is not a change.
            var stable = archive
            stable.exportedAt = Date(timeIntervalSince1970: 0)
            hasher.combine(try stable.jsonData())
            let fingerprint = hasher.finalize()
            guard writtenManifests[project.id] != fingerprint else { return }
            try ProjectPackage.writeManifest(archive, in: projectDir(project.id))
            writtenManifests[project.id] = fingerprint
        } catch {
            // The database already has the change; only the spare copy of it
            // is behind, and the next save tries again.
            AppLog.store.error("Project description not written: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Everything the database holds about a project, in portable form.
    private func describe(_ project: ProjectRecord, plans: [PlanSnapshot]) -> ProjectArchive {
        ProjectArchive(
            appVersion: AppInfo.version,
            meta: project.meta,
            snapshots: plans,
            activeSnapshotID: project.activeSnapshotID,
            measurements: project.measurements.map(\.model).sorted { $0.id.uuidString < $1.id.uuidString },
            photos: project.photos.map(\.photoMeta).sorted { $0.id.uuidString < $1.id.uuidString },
            notes: project.noteRecords.map(\.noteMeta).sorted { $0.id.uuidString < $1.id.uuidString },
            scanSessions: project.scans.map { scan in
                ScanSessionMeta(
                    id: scan.id, levelID: scan.levelID, roomName: scan.roomName,
                    capturedAt: scan.capturedAt, rawDataFileName: scan.rawDataFileName,
                    usdzFileName: scan.usdzFileName, isSampleData: scan.isSampleData,
                    sensorSessionID: scan.sessionID)
            }.sorted { $0.id.uuidString < $1.id.uuidString },
            takeoffItems: project.takeoffItems.compactMap(\.item).sorted { $0.id.uuidString < $1.id.uuidString },
            accuracySamples: project.accuracyTests.map(\.sample).sorted { $0.id.uuidString < $1.id.uuidString },
            coverPhotoID: project.coverPhotoID,
            isArchived: project.isArchived,
            deletedAt: project.deletedAt,
            updatedAt: project.updatedAt)
    }

    /// The same, with every plan's geometry. `unreadable` names plans whose
    /// file could not be opened — never dropped without saying so.
    func completeArchive(_ project: ProjectRecord) -> (archive: ProjectArchive, unreadable: [String]) {
        var plans: [PlanSnapshot] = []
        var unreadable: [String] = []
        for record in project.snapshots.sorted(by: { $0.createdAt < $1.createdAt }) {
            do {
                plans.append(try loadSnapshot(projectID: project.id, snapshotID: record.id))
            } catch {
                unreadable.append(record.name)
                AppLog.store.error("Plan left out: \(error.localizedDescription, privacy: .public)")
            }
        }
        return (describe(project, plans: plans), unreadable)
    }

    // MARK: - Adding a project from files

    private func newStagingFolder() throws -> URL {
        let url = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Makes a finished folder into a project: moves it into place, then adds
    /// its records in one save. If either step fails, neither is kept. Pass
    /// nil for a folder that is already in place.
    private func install(_ staged: URL?, archive: ProjectArchive, context: ModelContext) throws -> ProjectRecord {
        // Whatever was already waiting to be saved is saved first, so undoing
        // a failed import cannot undo anything else.
        try context.save()
        let home = projectDir(archive.meta.id)
        if let staged { try FileManager.default.moveItem(at: staged, to: home) }
        do {
            let project = insertProject(archive, context: context)
            try context.save()
            return project
        } catch {
            context.rollback()
            if staged != nil { try? FileManager.default.removeItem(at: home) }
            throw error
        }
    }

    private func insertProject(_ archive: ProjectArchive, context: ModelContext) -> ProjectRecord {
        let meta = archive.meta
        let project = ProjectRecord(
            id: meta.id, name: meta.name, clientName: meta.clientName, address: meta.address,
            unit: meta.unit, jobType: meta.jobType, status: meta.status,
            inspectionDate: meta.inspectionDate, clientPhone: meta.clientPhone,
            clientEmail: meta.clientEmail, notes: meta.notes)
        project.createdAt = meta.createdAt
        project.updatedAt = archive.updatedAt ?? Date()
        project.isArchived = archive.isArchived ?? false
        project.deletedAt = archive.deletedAt
        context.insert(project)
        insertContents(archive, into: project, context: context)
        return project
    }

    private func insertContents(_ archive: ProjectArchive, into project: ProjectRecord, context: ModelContext) {
        for snapshot in archive.snapshots {
            let record = SnapshotRecord(
                id: snapshot.id, name: snapshot.name, kind: snapshot.kind,
                isLocked: snapshot.isLocked, createdAt: snapshot.createdAt)
            record.project = project
            context.insert(record)
        }
        project.activeSnapshotID = archive.activeSnapshotID ?? archive.snapshots.first?.id
        project.coverPhotoID = archive.coverPhotoID
        for m in archive.measurements {
            let record = MeasurementRecord(model: m)
            record.project = project
            context.insert(record)
        }
        for n in archive.notes {
            let record = NoteRecord(id: n.id, text: n.text, roomID: n.roomID, levelID: n.levelID,
                                    wallID: n.wallID, measurementID: n.measurementID,
                                    photoID: n.photoID, createdAt: n.createdAt)
            record.project = project
            context.insert(record)
        }
        for photo in archive.photos {
            let record = PhotoRecord(
                id: photo.id, fileName: (photo.fileName as NSString).lastPathComponent,
                thumbnailFileName: photo.thumbnailFileName.map { ($0 as NSString).lastPathComponent },
                caption: photo.caption, roomID: photo.roomID, levelID: photo.levelID,
                wallID: photo.wallID, measurementID: photo.measurementID, createdAt: photo.createdAt,
                planX: photo.planX, planY: photo.planY, planHeading: photo.planHeading,
                scanSessionID: photo.scanSessionID)
            record.annotationData = photo.annotationData
            record.project = project
            context.insert(record)
        }
        for scan in archive.scanSessions {
            // Always a new record ID. The scan itself is identified by its
            // file name, which copies of a project share.
            let record = ScanRecord(
                levelID: scan.levelID, roomName: scan.roomName,
                capturedAt: scan.capturedAt,
                rawDataFileName: scan.rawDataFileName.map { ($0 as NSString).lastPathComponent },
                usdzFileName: scan.usdzFileName.map { ($0 as NSString).lastPathComponent },
                isSampleData: scan.isSampleData,
                sessionID: scan.sensorSessionID)
            record.project = project
            context.insert(record)
        }
        for item in archive.takeoffItems {
            let record = TakeoffItemRecord(item: item)
            record.project = project
            context.insert(record)
        }
        for sample in archive.accuracySamples ?? [] {
            let record = AccuracyTestRecord(
                id: sample.id, name: sample.name, knownValue: sample.knownValue,
                appValue: sample.measuredValue, source: .lidarScanned, kind: sample.kind,
                elementID: sample.elementID, roomID: sample.roomID,
                predictedConfidence: sample.predictedConfidence, alternateValue: sample.alternateValue,
                scanSessionID: sample.scanSessionID, notes: sample.notes.isEmpty ? nil : sample.notes)
            record.createdAt = sample.recordedAt
            record.project = project
            context.insert(record)
        }
    }

    private func projectExists(_ id: UUID, _ context: ModelContext) throws -> Bool {
        try findProject(id, context) != nil
    }

    private func findProject(_ id: UUID, _ context: ModelContext) throws -> ProjectRecord? {
        try context.fetch(FetchDescriptor<ProjectRecord>()).first { $0.id == id }
    }

    /// Keeps an imported project's own ID when nothing here is using it, so
    /// restoring the same backup twice recognises what is already present.
    private func availableID(for id: UUID, _ context: ModelContext) throws -> UUID {
        let taken = try projectExists(id, context)
            || FileManager.default.fileExists(atPath: projectDir(id).path)
        return taken ? UUID() : id
    }

    // MARK: - Duplicate

    /// Copies a whole project: records and files (spec §5). The copying
    /// happens off the main thread, and the copy only appears once complete.
    @discardableResult
    func duplicateProject(_ source: ProjectRecord, context: ModelContext) async throws -> ProjectRecord {
        try save(source, context)
        let complete = completeArchive(source)
        guard complete.unreadable.isEmpty else { throw StoreError.projectUnreadable(complete.unreadable) }
        var archive = complete.archive
        archive.meta.name = source.name + " Copy"
        archive.meta.createdAt = Date()
        archive.updatedAt = Date()
        archive.isArchived = false
        archive.deletedAt = nil

        let staging = try newStagingFolder()
        do {
            let original = archive
            let from = projectDir(source.id)
            let newID = UUID()
            let copy = try await Task.detached(priority: .userInitiated) {
                try ProjectPackage.copyFolder(from: from, to: staging)
                return try ProjectPackage.assignNewIdentity(folder: staging, archive: original, projectID: newID)
            }.value
            return try install(staging, archive: copy, context: context)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    // MARK: - .fieldplan package export / import (spec §40)

    struct PackageResult {
        var url: URL
        /// Files that could not be included, in plain words.
        var skipped: [String]
    }

    /// Builds the package off the main thread. Prefer this over
    /// `exportPackage`: a scanned house can take a while, and this one says
    /// what it had to leave out.
    func makePackage(
        _ project: ProjectRecord, includeSensorData: Bool = true,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> PackageResult {
        let (archive, unreadable) = completeArchive(project)
        let folder = projectDir(project.id)
        let url = packageURL(project)
        let skipped = try await Task.detached(priority: .userInitiated) {
            let items = try ProjectPackage.items(folder: folder, archive: archive, includeSensorData: includeSensorData)
            return try ProjectPackage.write(items, to: url, progress: progress)
        }.value
        AppLog.export.info("Exported package to \(url.lastPathComponent, privacy: .public)")
        return PackageResult(url: url, skipped: unreadable + skipped)
    }

    /// The same, all at once, for callers that cannot wait. Refuses rather
    /// than returning a package with a plan missing.
    func exportPackage(_ project: ProjectRecord) throws -> URL {
        let (archive, unreadable) = completeArchive(project)
        guard unreadable.isEmpty else { throw StoreError.projectUnreadable(unreadable) }
        let url = packageURL(project)
        let items = try ProjectPackage.items(folder: projectDir(project.id), archive: archive)
        let skipped = try ProjectPackage.write(items, to: url)
        guard skipped.isEmpty else { throw StoreError.projectUnreadable(skipped) }
        return url
    }

    private func packageURL(_ project: ProjectRecord) -> URL {
        exportsDir(project.id).appendingPathComponent("\(Self.safeFileName(project.name)).fieldplan")
    }

    nonisolated static func safeFileName(_ name: String) -> String {
        let safe = name
            .components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).inverted)
            .joined()
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: " ", with: "-")
        return safe.isEmpty ? "Project" : safe
    }

    struct ImportResult {
        var project: ProjectRecord
        /// Files in the package that were damaged and left out.
        var damaged: [String]
    }

    /// Imports a .fieldplan package as a new project.
    @discardableResult
    func importPackage(from url: URL, context: ModelContext) async throws -> ImportResult {
        let needsAccess = url.startAccessingSecurityScopedResource()
        defer { if needsAccess { url.stopAccessingSecurityScopedResource() } }
        return try await importProject(from: url, prefix: "", nameSuffix: " (imported)", context: context)
    }

    /// `nameSuffix` is used only when the original is still on this phone, so
    /// the two can be told apart in the list.
    private func importProject(
        from url: URL, prefix: String, nameSuffix: String, context: ModelContext
    ) async throws -> ImportResult {
        let staging = try newStagingFolder()
        do {
            let (unpacked, damaged) = try await Task.detached(priority: .userInitiated) {
                try ProjectPackage.unpack(try ZipArchiveReader(url: url), prefix: prefix, into: staging)
            }.value
            var archive = unpacked
            let newID = try availableID(for: archive.meta.id, context)
            if newID != archive.meta.id { archive.meta.name += nameSuffix }
            archive.deletedAt = nil
            let original = archive
            let renamed = try await Task.detached(priority: .userInitiated) {
                try ProjectPackage.assignNewIdentity(folder: staging, archive: original, projectID: newID)
            }.value
            let project = try install(staging, archive: renamed, context: context)
            AppLog.store.info("Imported \(url.lastPathComponent, privacy: .public)")
            return ImportResult(project: project, damaged: damaged)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    // MARK: - Back up everything

    /// Company details travel with a backup so a new phone prints the same
    /// report header. Every field is optional: older backups have fewer.
    private struct CompanyDetails: Codable {
        var name: String?
        var phone: String?
        var email: String?
        var website: String?
        var license: String?
        var reportFooter: String?
        var reportDisclaimer: String?
    }

    nonisolated private static let companyDetailsFile = "company-details.json"
    nonisolated private static let appFilesPrefix = "app/"

    /// Projects a backup covers: everything except Recently Deleted.
    func projectsToBackUp(_ context: ModelContext) throws -> [ProjectRecord] {
        try context.fetch(FetchDescriptor<ProjectRecord>(sortBy: [SortDescriptor(\.createdAt)]))
            .filter { $0.deletedAt == nil }
    }

    /// One file with every project, the price list, the logo and the company
    /// details. Written to a temporary folder; it is only a backup once it
    /// has been saved somewhere else.
    func backUpEverything(
        includeSensorData: Bool, context: ModelContext, progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> PackageResult {
        try context.save()
        var unreadable: [String] = []
        var parts: [(folder: URL, archive: ProjectArchive, prefix: String)] = []
        var listed: [BackupManifest.Project] = []
        for project in try projectsToBackUp(context) {
            let (archive, missing) = completeArchive(project)
            unreadable += missing.map { "\(project.name): \($0)" }
            let prefix = "projects/\(project.id.uuidString)/"
            parts.append((projectDir(project.id), archive, prefix))
            listed.append(.init(id: project.id, name: project.name, folder: prefix))
        }

        let settings = SettingsStore.shared
        let company = try ProjectArchive.encoder().encode(CompanyDetails(
            name: settings.companyName, phone: settings.companyPhone, email: settings.companyEmail,
            website: settings.companyWebsite, license: settings.companyLicense,
            reportFooter: settings.reportFooter, reportDisclaimer: settings.reportDisclaimer))
        let appFiles = ProjectPackage.files(in: appFolder)
        let manifest = try ProjectArchive.encoder().encode(BackupManifest(
            appVersion: AppInfo.version, projects: listed,
            appFiles: appFiles.map(\.lastPathComponent) + [Self.companyDetailsFile]))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Backup", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let day = Date().formatted(.iso8601.year().month().day())
        let url = folder.appendingPathComponent("FieldPlans-Backup-\(day).fieldplan")

        let work = parts
        let skipped = try await Task.detached(priority: .userInitiated) {
            var items = [
                ProjectPackage.Item(path: BackupManifest.fileName, source: .data(manifest), size: Int64(manifest.count)),
                ProjectPackage.Item(path: Self.appFilesPrefix + Self.companyDetailsFile,
                                    source: .data(company), size: Int64(company.count)),
            ]
            for file in appFiles {
                items.append(ProjectPackage.Item(
                    path: Self.appFilesPrefix + file.lastPathComponent, source: .file(file),
                    size: ProjectPackage.fileSize(file)))
            }
            for part in work {
                items += try ProjectPackage.items(
                    folder: part.folder, archive: part.archive, prefix: part.prefix,
                    includeSensorData: includeSensorData)
            }
            return try ProjectPackage.write(items, to: url, progress: progress)
        }.value
        return PackageResult(url: url, skipped: unreadable + skipped)
    }

    /// What a file holds, before anything is changed: a list of projects for
    /// a full backup, nil for a single project.
    func readBackup(_ url: URL) async throws -> BackupManifest? {
        let needsAccess = url.startAccessingSecurityScopedResource()
        defer { if needsAccess { url.stopAccessingSecurityScopedResource() } }
        return try await Task.detached(priority: .userInitiated) {
            let reader = try ZipArchiveReader(url: url)
            guard let entry = reader.entry(BackupManifest.fileName) else {
                guard reader.entry(ProjectPackage.manifestName) != nil else {
                    throw ProjectPackage.PackageError.missingProject
                }
                return nil
            }
            return try ProjectArchive.decoder().decode(BackupManifest.self, from: reader.data(for: entry))
        }.value
    }

    struct RestoreReport {
        var restored: [String] = []
        var alreadyHere: [String] = []
        /// Projects that could not be restored, with the reason.
        var failed: [String] = []
        var damagedFiles: [String] = []
    }

    /// Restores a full backup. Nothing on the phone is replaced: a project
    /// that is still here is either skipped or brought back as a second copy.
    /// One project failing does not stop the others.
    func restoreBackup(
        _ url: URL, manifest: BackupManifest, copiesOfExisting: Bool, replaceAppFiles: Bool,
        context: ModelContext, progress: ((Double) -> Void)? = nil
    ) async throws -> RestoreReport {
        let needsAccess = url.startAccessingSecurityScopedResource()
        defer { if needsAccess { url.stopAccessingSecurityScopedResource() } }
        var report = RestoreReport()
        for (index, item) in manifest.projects.enumerated() {
            progress?(Double(index) / Double(max(1, manifest.projects.count)))
            do {
                if !copiesOfExisting, let existing = try findProject(item.id, context) {
                    if existing.deletedAt != nil {
                        // It is in Recently Deleted: bringing it back is
                        // what was asked for, and loses nothing newer.
                        try restoreDeleted(existing, context: context)
                        report.restored.append(existing.name)
                    } else {
                        report.alreadyHere.append(item.name)
                    }
                    continue
                }
                let result = try await importProject(
                    from: url, prefix: item.folder, nameSuffix: " (from backup)", context: context)
                report.restored.append(result.project.name)
                report.damagedFiles += result.damaged
            } catch {
                report.failed.append("\(item.name) – \(error.localizedDescription)")
            }
        }
        if replaceAppFiles { try await restoreAppFiles(from: url) }
        progress?(1)
        return report
    }

    private func restoreAppFiles(from url: URL) async throws {
        let folder = appFolder
        let details = try await Task.detached(priority: .userInitiated) { () -> Data? in
            let reader = try ZipArchiveReader(url: url)
            var details: Data? = nil
            for entry in reader.entries where entry.path.hasPrefix(Self.appFilesPrefix) {
                let name = String(entry.path.dropFirst(Self.appFilesPrefix.count))
                guard !name.isEmpty, !name.contains("/"), !name.hasPrefix("."),
                      name != "Projects", name != "Staging" else { continue }
                let data = try reader.data(for: entry)
                if name == Self.companyDetailsFile {
                    details = data
                } else {
                    try data.write(to: folder.appendingPathComponent(name), options: .atomic)
                }
            }
            return details
        }.value
        // The price list is held in memory; without this the restored one
        // would be overwritten by the next price typed.
        EstimateStore.shared.reloadBook()
        guard let details else { return }
        let company = try ProjectArchive.decoder().decode(CompanyDetails.self, from: details)
        let settings = SettingsStore.shared
        settings.objectWillChange.send()
        if let value = company.name { settings.companyName = value }
        if let value = company.phone { settings.companyPhone = value }
        if let value = company.email { settings.companyEmail = value }
        if let value = company.website { settings.companyWebsite = value }
        if let value = company.license { settings.companyLicense = value }
        if let value = company.reportFooter { settings.reportFooter = value }
        if let value = company.reportDisclaimer { settings.reportDisclaimer = value }
    }

    // MARK: - Rebuilding from disk

    struct RebuildReport {
        var recovered: [String] = []
        var problems: [String] = []
        var isEmpty: Bool { recovered.isEmpty && problems.isEmpty }
    }

    /// Adds back every project folder the database does not know about. Used
    /// after a damaged database had to be set aside, and from Settings.
    ///
    /// With `readOnly`, not one file is changed. The real database is still
    /// there, only out of reach for the moment, and the next launch must find
    /// every plan under the name it knows.
    func rebuildFromDisk(_ context: ModelContext, readOnly: Bool = false) throws -> RebuildReport {
        var taken = try recordIDs(context)
        var report = RebuildReport()
        let folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        for name in folders.map(\.lastPathComponent).sorted() {
            guard let id = UUID(uuidString: name), try !projectExists(id, context) else { continue }
            let folder = projectDir(id)
            do {
                let (archive, problems) = try ProjectPackage.readFolder(folder)
                report.problems += problems.map { "\(archive.meta.name): \($0)" }
                // An empty folder is what a finished delete can leave behind.
                guard !archive.snapshots.isEmpty || !archive.photos.isEmpty || !archive.notes.isEmpty
                        || !archive.measurements.isEmpty else { continue }
                // Projects duplicated by older builds share plan IDs, which
                // the database cannot hold twice, so the second gets its own.
                let map = IdentifierRemap.identifiers(for: archive, projectID: id, avoiding: taken)
                var ready = archive
                if !map.isEmpty {
                    if readOnly {
                        report.problems.append("\(archive.meta.name): will open once the project list can be read again")
                        continue
                    }
                    ready = try ProjectPackage.assignNewIdentity(folder: folder, archive: archive, projectID: id, map: map)
                }
                let project = try install(nil, archive: ready, context: context)
                taken.formUnion(IdentifierRemap.recordIDs(in: ready))
                report.recovered.append(project.name)
            } catch {
                report.problems.append("\(name.prefix(8)): \(error.localizedDescription)")
                AppLog.store.error("Project not rebuilt: \(error.localizedDescription, privacy: .public)")
            }
        }
        return report
    }

    /// Every record ID the database holds, across all projects.
    private func recordIDs(_ context: ModelContext) throws -> Set<UUID> {
        var ids = Set(try context.fetch(FetchDescriptor<SnapshotRecord>()).map(\.id))
        ids.formUnion(try context.fetch(FetchDescriptor<PhotoRecord>()).map(\.id))
        ids.formUnion(try context.fetch(FetchDescriptor<NoteRecord>()).map(\.id))
        ids.formUnion(try context.fetch(FetchDescriptor<MeasurementRecord>()).map(\.id))
        ids.formUnion(try context.fetch(FetchDescriptor<TakeoffItemRecord>()).map(\.id))
        ids.formUnion(try context.fetch(FetchDescriptor<AccuracyTestRecord>()).map(\.id))
        return ids
    }

    /// Reconnects plan and photo files to a project whose records were lost.
    private func adoptPlansOnDisk(for project: ProjectRecord, context: ModelContext) throws -> Bool {
        let folder = projectDir(project.id)
        guard !ProjectPackage.files(in: snapshotsDir(project.id)).isEmpty else { return false }
        var archive = try ProjectPackage.readFolder(folder).archive
        guard archive.snapshots.contains(where: { $0.kind == .existingConditions }) else { return false }
        // Keep what the project still has, and add only what it is missing.
        if !project.photos.isEmpty { archive.photos = [] }
        if !project.noteRecords.isEmpty { archive.notes = [] }
        if !project.measurements.isEmpty { archive.measurements = [] }
        if !project.takeoffItems.isEmpty { archive.takeoffItems = [] }
        if !project.accuracyTests.isEmpty { archive.accuracySamples = [] }
        if !project.scans.isEmpty { archive.scanSessions = [] }
        let cover = project.coverPhotoID
        let renamed = try ProjectPackage.assignNewIdentity(folder: folder, archive: archive, projectID: project.id)
        insertContents(renamed, into: project, context: context)
        if project.coverPhotoID == nil { project.coverPhotoID = cover }
        try save(project, context)
        AppLog.store.info("Reconnected \(renamed.snapshots.count) plan(s) found on disk")
        return true
    }

    // MARK: - Recently Deleted

    /// How long a deleted project can be brought back.
    nonisolated static let deletedProjectLifetime: TimeInterval = 30 * 24 * 3600

    func moveToRecentlyDeleted(_ project: ProjectRecord, context: ModelContext) throws {
        project.deletedAt = Date()
        try save(project, context)
    }

    func restoreDeleted(_ project: ProjectRecord, context: ModelContext) throws {
        project.deletedAt = nil
        project.updatedAt = Date()
        try save(project, context)
    }

    /// Removes a project for good. Records go first: if that fails the files
    /// are untouched, and nothing is left pointing at files that are gone.
    func deleteForever(_ project: ProjectRecord, context: ModelContext) throws {
        let id = project.id
        context.delete(project)
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        deleteProjectFiles(id)
    }

    func purgeExpiredProjects(_ context: ModelContext) {
        let cutoff = Date().addingTimeInterval(-Self.deletedProjectLifetime)
        let projects = (try? context.fetch(FetchDescriptor<ProjectRecord>())) ?? []
        for project in projects {
            guard let deletedAt = project.deletedAt, deletedAt < cutoff else { continue }
            do {
                try deleteForever(project, context: context)
            } catch {
                AppLog.store.error("Expired project not removed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func deleteProjectFiles(_ projectID: UUID) {
        invalidateCache()
        writtenManifests[projectID] = nil
        do {
            try FileManager.default.removeItem(at: projectDir(projectID))
        } catch {
            AppLog.store.error("Project files not removed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Undoing a scan

    /// The plan as it was before a scan was added to it.
    struct ScanUndo: Codable {
        var savedAt: Date
        var roomCount: Int
        /// True after an undo: using it again puts the scan back.
        var restoresScan: Bool?
        var plan: PlanSnapshot
    }

    private func undoURL(_ projectID: UUID) -> URL {
        dir(projectID, "undo").appendingPathComponent("last-scan.json")
    }

    /// Keeps the plan as it stands, before a scan changes it.
    func rememberPlanBeforeScan(_ plan: PlanSnapshot, roomCount: Int, projectID: UUID) throws {
        let undo = ScanUndo(savedAt: Date(), roomCount: roomCount, plan: plan)
        try ProjectArchive.encoder().encode(undo).write(to: undoURL(projectID), options: .atomic)
    }

    func lastScanUndo(for projectID: UUID) -> ScanUndo? {
        guard let data = try? Data(contentsOf: undoURL(projectID)) else { return nil }
        return try? ProjectArchive.decoder().decode(ScanUndo.self, from: data)
    }

    /// Puts the plan back as it was before the last scan. The current plan
    /// takes its place in the undo file, so undoing is itself undoable.
    func undoLastScan(project: ProjectRecord, context: ModelContext) throws {
        guard let undo = lastScanUndo(for: project.id) else { return }
        let current = try loadSnapshot(projectID: project.id, snapshotID: undo.plan.id)
        guard !current.isLocked else { throw StoreError.planLocked(current.name) }
        let swapped = ScanUndo(savedAt: Date(), roomCount: undo.roomCount,
                               restoresScan: !(undo.restoresScan ?? false), plan: current)
        let data = try ProjectArchive.encoder().encode(swapped)
        var plan = undo.plan
        plan.isLocked = false
        try saveSnapshot(plan, projectID: project.id)
        try data.write(to: undoURL(project.id), options: .atomic)
        project.updatedAt = Date()
        try save(project, context)
    }

    // MARK: - Storage

    struct StorageUse: Sendable {
        /// Sensor recordings, saved maps and already-exported files.
        var sensorData: Int64
        var everythingElse: Int64
    }

    /// Bytes a project uses. Walks the whole folder, so it runs elsewhere.
    func storageUse(projectID: UUID) async -> StorageUse {
        let folder = projectDir(projectID)
        return await Task.detached(priority: .utility) {
            let sensor = ProjectPackage.folderSize(folder.appendingPathComponent("sessions"))
                + ProjectPackage.folderSize(folder.appendingPathComponent("worldmaps"))
                + ProjectPackage.folderSize(folder.appendingPathComponent("exports"))
            return StorageUse(sensorData: sensor, everythingElse: ProjectPackage.folderSize(folder) - sensor)
        }.value
    }

    /// Removes a project's raw sensor recordings, saved maps and exported
    /// files. Plans, measurements and photos stay. Refuses while a scan is unfinished,
    /// because finishing it needs those recordings.
    func clearSensorData(project: ProjectRecord, context: ModelContext) throws {
        guard ScanCheckpointStore.shared.unfinished(for: project.id) == nil else {
            throw StoreError.scanUnfinished(project.name)
        }
        // Photos taken while scanning live in the recording until imported.
        try recoverSessionPhotos(project: project, context: context)
        let folder = projectDir(project.id)
        for name in ["sessions", "worldmaps", "exports"] {
            let url = folder.appendingPathComponent(name, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    // MARK: - Sample project (spec §59)

    /// Creates a clearly-labeled SAMPLE project for exploring the app.
    @discardableResult
    func createSampleProject(context: ModelContext) throws -> ProjectRecord {
        var archive = SampleFixtures.sampleProject()
        archive.meta.notes = "SAMPLE DATA — generated for exploring \(AppInfo.appName). Not field measurements."
        let staging = try newStagingFolder()
        do {
            let sample = try ProjectPackage.assignNewIdentity(folder: staging, archive: archive, projectID: UUID())
            return try install(staging, archive: sample, context: context)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }
}
