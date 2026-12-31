import Foundation

// MARK: - Portable project archive (spec §39, §40)
//
// project.json inside a .fieldplan package. The schema is versioned; assets
// (photos, scan data, USDZ) are referenced by relative path, never embedded.

/// Photo metadata as archived (binary lives at `fileName` inside the package).
public struct PhotoMeta: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var fileName: String
    public var thumbnailFileName: String?
    public var caption: String
    public var roomID: UUID?
    public var levelID: UUID?
    public var wallID: UUID?
    public var measurementID: UUID?
    public var createdAt: Date
    /// Annotation shapes drawn over the photo, serialized separately.
    public var annotationFileName: String?
    /// Plan position and heading for photos taken during a scan (spec §17).
    public var planX: Double?
    public var planY: Double?
    public var planHeading: Double?
    public var scanSessionID: UUID?
    /// The arrows, circles and text drawn over the photo. Carried here so a
    /// backup keeps them; packages from build 17 and earlier have none.
    public var annotationData: Data?

    public init(
        id: UUID = UUID(),
        fileName: String,
        thumbnailFileName: String? = nil,
        caption: String = "",
        roomID: UUID? = nil,
        levelID: UUID? = nil,
        wallID: UUID? = nil,
        measurementID: UUID? = nil,
        createdAt: Date = Date(),
        annotationFileName: String? = nil,
        planX: Double? = nil,
        planY: Double? = nil,
        planHeading: Double? = nil,
        scanSessionID: UUID? = nil,
        annotationData: Data? = nil
    ) {
        self.id = id
        self.fileName = fileName
        self.thumbnailFileName = thumbnailFileName
        self.caption = caption
        self.roomID = roomID
        self.levelID = levelID
        self.wallID = wallID
        self.measurementID = measurementID
        self.createdAt = createdAt
        self.annotationFileName = annotationFileName
        self.planX = planX
        self.planY = planY
        self.planHeading = planHeading
        self.scanSessionID = scanSessionID
        self.annotationData = annotationData
    }
}

/// A quick field note attached to any scope level.
public struct NoteMeta: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var text: String
    public var roomID: UUID?
    public var levelID: UUID?
    public var wallID: UUID?
    public var measurementID: UUID?
    public var photoID: UUID?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        text: String,
        roomID: UUID? = nil,
        levelID: UUID? = nil,
        wallID: UUID? = nil,
        measurementID: UUID? = nil,
        photoID: UUID? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.text = text
        self.roomID = roomID
        self.levelID = levelID
        self.wallID = wallID
        self.measurementID = measurementID
        self.photoID = photoID
        self.createdAt = createdAt
    }
}

/// Record of a raw scan session (the CapturedRoom JSON + USDZ live as assets).
public struct ScanSessionMeta: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var levelID: UUID?
    public var roomName: String
    public var capturedAt: Date
    /// Relative path of the serialized raw scan (CapturedRoom JSON).
    public var rawDataFileName: String?
    public var usdzFileName: String?
    public var isSampleData: Bool
    /// Sensor session directory name under `sessions/`.
    public var sensorSessionID: UUID?

    public init(
        id: UUID = UUID(),
        levelID: UUID? = nil,
        roomName: String,
        capturedAt: Date = Date(),
        rawDataFileName: String? = nil,
        usdzFileName: String? = nil,
        isSampleData: Bool = false,
        sensorSessionID: UUID? = nil
    ) {
        self.id = id
        self.levelID = levelID
        self.roomName = roomName
        self.capturedAt = capturedAt
        self.rawDataFileName = rawDataFileName
        self.usdzFileName = usdzFileName
        self.isSampleData = isSampleData
        self.sensorSessionID = sensorSessionID
    }
}

/// The complete portable project.
public struct ProjectArchive: Codable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var exportedAt: Date
    public var appVersion: String
    public var meta: ProjectMeta
    /// All plan versions; the Existing Conditions snapshot is locked.
    public var snapshots: [PlanSnapshot]
    /// ID of the snapshot currently being worked on.
    public var activeSnapshotID: UUID?
    public var measurements: [FieldMeasurementModel]
    public var photos: [PhotoMeta]
    public var notes: [NoteMeta]
    public var scanSessions: [ScanSessionMeta]
    public var takeoffItems: [TakeoffItem]
    /// Known-dimension tests recorded against this project's geometry.
    public var accuracySamples: [AccuracySample]?
    // Build 15 field validation. All optional so a build 14 package, which
    // has none of it, still decodes unchanged.
    public var validationSessions: [ValidationSession]?
    public var validationSamples: [ValidationSample]?
    public var problemMarkers: [ProblemMarker]?
    public var roomCheckpoints: [RoomCheckpoint]?
    public var worldMapCheckpoints: [WorldMapCheckpoint]?
    // Build 18: what a complete backup needs. Optional for the same reason.
    public var coverPhotoID: UUID?
    public var isArchived: Bool?
    /// When the project was moved to Recently Deleted, if it was.
    public var deletedAt: Date?
    public var updatedAt: Date?
    /// Names of other files kept in the project's folder (for example
    /// `estimate.json`), stored under `extra/` in the package.
    public var extraFiles: [String]?

    public init(
        schemaVersion: Int = ProjectArchive.currentSchemaVersion,
        exportedAt: Date = Date(),
        appVersion: String = "1.0",
        meta: ProjectMeta,
        snapshots: [PlanSnapshot] = [],
        activeSnapshotID: UUID? = nil,
        measurements: [FieldMeasurementModel] = [],
        photos: [PhotoMeta] = [],
        notes: [NoteMeta] = [],
        scanSessions: [ScanSessionMeta] = [],
        takeoffItems: [TakeoffItem] = [],
        accuracySamples: [AccuracySample]? = nil,
        validationSessions: [ValidationSession]? = nil,
        validationSamples: [ValidationSample]? = nil,
        problemMarkers: [ProblemMarker]? = nil,
        roomCheckpoints: [RoomCheckpoint]? = nil,
        worldMapCheckpoints: [WorldMapCheckpoint]? = nil,
        coverPhotoID: UUID? = nil,
        isArchived: Bool? = nil,
        deletedAt: Date? = nil,
        updatedAt: Date? = nil,
        extraFiles: [String]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.appVersion = appVersion
        self.meta = meta
        self.snapshots = snapshots
        self.activeSnapshotID = activeSnapshotID
        self.measurements = measurements
        self.photos = photos
        self.notes = notes
        self.scanSessions = scanSessions
        self.takeoffItems = takeoffItems
        self.accuracySamples = accuracySamples
        self.validationSessions = validationSessions
        self.validationSamples = validationSamples
        self.problemMarkers = problemMarkers
        self.roomCheckpoints = roomCheckpoints
        self.worldMapCheckpoints = worldMapCheckpoints
        self.coverPhotoID = coverPhotoID
        self.isArchived = isArchived
        self.deletedAt = deletedAt
        self.updatedAt = updatedAt
        self.extraFiles = extraFiles
    }

    // MARK: - Serialization

    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public func jsonData() throws -> Data {
        try ProjectArchive.encoder().encode(self)
    }

    public enum ArchiveError: Error, LocalizedError {
        case unsupportedSchemaVersion(Int)

        public var errorDescription: String? {
            switch self {
            case .unsupportedSchemaVersion(let v):
                return "This project was exported by a newer FieldPlan (schema v\(v)) and cannot be opened here."
            }
        }
    }

    public static func decode(from data: Data) throws -> ProjectArchive {
        // Read the schema version first so future migrations have a hook.
        struct VersionProbe: Codable { var schemaVersion: Int }
        let probe = try decoder().decode(VersionProbe.self, from: data)
        guard probe.schemaVersion <= currentSchemaVersion else {
            throw ArchiveError.unsupportedSchemaVersion(probe.schemaVersion)
        }
        var archive = try decoder().decode(ProjectArchive.self, from: data)
        // Geometry semantics are versioned per snapshot; old files are
        // brought up to date on the way in.
        archive.snapshots = archive.snapshots.map(GeometryMigration.migrate)
        return archive
    }
}

// MARK: - New identities for a copied project
//
// The app's database keys every plan, photo, note and measurement by its ID
// across ALL projects. A copy that kept its source's IDs would not sit beside
// the original: the database would treat the two as the same records and move
// them to the copy, leaving the original empty. So a copied or imported
// project gets new record IDs, and everything that mentions an old one is
// updated to match.

public enum IdentifierRemap {

    /// New IDs for the project and each record the database stores. Rooms,
    /// walls and scan captures are not records there, so they keep theirs.
    public static func freshIdentifiers(for archive: ProjectArchive, projectID: UUID) -> [UUID: UUID] {
        var map: [UUID: UUID] = [archive.meta.id: projectID]
        let records = archive.snapshots.map(\.id) + archive.photos.map(\.id) + archive.notes.map(\.id)
            + archive.measurements.map(\.id) + archive.takeoffItems.map(\.id)
            + (archive.accuracySamples ?? []).map(\.id)
        for id in records where map[id] == nil { map[id] = UUID() }
        return map
    }

    /// New IDs only for records another project already holds. Everything else
    /// keeps the ID it was saved under, so a list that is read again later
    /// still finds its plans where it left them.
    public static func identifiers(for archive: ProjectArchive, projectID: UUID, avoiding taken: Set<UUID>) -> [UUID: UUID] {
        freshIdentifiers(for: archive, projectID: projectID)
            .filter { taken.contains($0.key) || ($0.key == archive.meta.id && $0.key != projectID) }
    }

    /// The records an archive holds, which must be unique across the app.
    public static func recordIDs(in archive: ProjectArchive) -> Set<UUID> {
        Set(freshIdentifiers(for: archive, projectID: archive.meta.id).keys).subtracting([archive.meta.id])
    }

    public static func apply(_ map: [UUID: UUID], to archive: ProjectArchive) throws -> ProjectArchive {
        let data = apply(map, toJSON: try archive.jsonData())
        return try ProjectArchive.decoder().decode(ProjectArchive.self, from: data)
    }

    /// Replaces every JSON string that is exactly one of the old IDs. Working
    /// on the text means a file this code has never heard of, such as an
    /// estimate, is kept in step too. A longer string that merely contains an
    /// ID — a photo's file name — is left alone, because files are not renamed.
    public static func apply(_ map: [UUID: UUID], toJSON data: Data) -> Data {
        guard !map.isEmpty else { return data }
        let quote = UInt8(ascii: "\"")
        var bytes = [UInt8](data)
        var i = 0
        while i + 37 < bytes.count {
            if bytes[i] == quote, bytes[i + 37] == quote, bytes[i + 9] == UInt8(ascii: "-"),
               let old = UUID(uuidString: String(decoding: bytes[(i + 1)...(i + 36)], as: UTF8.self)),
               let new = map[old] {
                bytes.replaceSubrange((i + 1)...(i + 36), with: Array(new.uuidString.utf8))
                i += 38
            } else {
                i += 1
            }
        }
        return Data(bytes)
    }
}

/// `backup.json` at the top of a whole-app backup: which projects are inside
/// and where. Each project's folder is laid out exactly like a single-project
/// package, so one reader handles both.
public struct BackupManifest: Codable, Hashable, Sendable {
    public static let fileName = "backup.json"
    public static let currentFormatVersion = 1

    public struct Project: Codable, Hashable, Identifiable, Sendable {
        public var id: UUID
        public var name: String
        /// Folder inside the backup, ending in "/".
        public var folder: String

        public init(id: UUID, name: String, folder: String) {
            self.id = id
            self.name = name
            self.folder = folder
        }
    }

    public var formatVersion: Int
    public var createdAt: Date
    public var appVersion: String
    public var projects: [Project]
    /// App-wide files (price list, logo, company details) under `app/`.
    public var appFiles: [String]?

    public init(createdAt: Date = Date(), appVersion: String, projects: [Project], appFiles: [String]? = nil) {
        formatVersion = Self.currentFormatVersion
        self.createdAt = createdAt
        self.appVersion = appVersion
        self.projects = projects
        self.appFiles = appFiles
    }
}
