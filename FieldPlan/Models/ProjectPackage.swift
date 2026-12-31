import Foundation
import FieldPlanCore

// MARK: - Project folders and packages
//
// A project is a folder on disk plus rows in the database. This file knows
// about the folder: how to describe it completely (so the database can be
// rebuilt from it), how to turn it into a .fieldplan package, and how to turn
// a package back into a folder. It never touches the database and never needs
// the main thread, because a scanned house can be hundreds of megabytes.
//
//   project.json        everything the database knows, except plan geometry
//   snapshots/<id>.json one file per plan version
//   photos/  scans/  sessions/
//   <anything>.json     files other parts of the app keep (estimate.json,
//                       validation.json); carried along without being understood
//
// `exports`, `worldmaps` and `undo` are working files. They are not part of
// the project and never leave the phone.

enum ProjectPackage {

    static let manifestName = "project.json"
    static let extraPrefix = "extra/"
    private static let assetFolders = ["photos", "scans", "sessions"]

    enum PackageError: LocalizedError {
        case missingProject
        case isWholeBackup
        case nothingReadable

        var errorDescription: String? {
            switch self {
            case .missingProject: return "This file is not a Jerry FieldPlans project."
            case .isWholeBackup: return "This is a backup of every project. Restore it from Settings."
            case .nothingReadable: return "The project folder has no readable plan."
            }
        }
    }

    // MARK: Folder → description

    /// Reads a project folder back into the form the database is built from.
    /// `problems` names files that exist but could not be read.
    static func readFolder(_ folder: URL) throws -> (archive: ProjectArchive, problems: [String]) {
        var problems: [String] = []
        var archive: ProjectArchive
        let manifest = folder.appendingPathComponent(manifestName)
        if FileManager.default.fileExists(atPath: manifest.path),
           let data = try? Data(contentsOf: manifest),
           let decoded = try? ProjectArchive.decode(from: data) {
            archive = decoded
        } else {
            if FileManager.default.fileExists(atPath: manifest.path) { problems.append(manifestName) }
            archive = describeWithoutManifest(folder)
        }

        // Plans always come from their own files: the manifest does not
        // repeat them, so saving a small edit never rewrites every plan.
        var plans: [PlanSnapshot] = []
        for file in files(in: folder.appendingPathComponent("snapshots")) where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file),
               let plan = try? ProjectArchive.decoder().decode(PlanSnapshot.self, from: data) {
                plans.append(GeometryMigration.migrate(plan))
            } else {
                problems.append("snapshots/\(file.lastPathComponent)")
            }
        }
        if !plans.isEmpty || archive.snapshots.isEmpty {
            archive.snapshots = plans.sorted { $0.createdAt < $1.createdAt }
        }
        return (archive, problems)
    }

    /// Folders written before build 18 have no `project.json`. The plans,
    /// photos and scans are still there; only typed text (names, notes) is not.
    private static func describeWithoutManifest(_ folder: URL) -> ProjectArchive {
        let id = UUID(uuidString: folder.lastPathComponent) ?? UUID()
        let created = (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
        let day = created.formatted(date: .abbreviated, time: .omitted)
        var archive = ProjectArchive(
            meta: ProjectMeta(id: id, name: "Recovered project – \(day)", createdAt: created))

        let photoFiles = files(in: folder.appendingPathComponent("photos"))
        let photoNames = Set(photoFiles.map(\.lastPathComponent))
        archive.photos = photoFiles
            .filter { $0.pathExtension == "jpg" && !$0.lastPathComponent.hasSuffix("-thumb.jpg") }
            .map { file in
                let base = file.deletingPathExtension().lastPathComponent
                let thumb = "\(base)-thumb.jpg"
                let date = (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? created
                return PhotoMeta(id: UUID(uuidString: base) ?? UUID(), fileName: file.lastPathComponent,
                                 thumbnailFileName: photoNames.contains(thumb) ? thumb : nil,
                                 createdAt: date)
            }

        let checkpoints = folder.appendingPathComponent("scans/checkpoints.json")
        if let data = try? Data(contentsOf: checkpoints),
           let rooms = try? ProjectArchive.decoder().decode([RoomCheckpoint].self, from: data) {
            archive.scanSessions = rooms.filter(\.isMerged).map {
                ScanSessionMeta(id: $0.id, levelID: $0.levelID, roomName: $0.roomName,
                                capturedAt: $0.capturedAt, rawDataFileName: $0.rawDataFileName,
                                usdzFileName: $0.usdzFileName, sensorSessionID: $0.scanSessionID)
            }
        }
        return archive
    }

    /// Writes the description of a project beside its files.
    static func writeManifest(_ archive: ProjectArchive, in folder: URL) throws {
        var slim = archive
        slim.snapshots = []
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try slim.jsonData().write(to: folder.appendingPathComponent(manifestName), options: .atomic)
    }

    // MARK: Copies

    /// Copies a project's own files, leaving working files behind.
    static func copyFolder(from source: URL, to destination: URL) throws {
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        for name in assetFolders + ["snapshots"] {
            let from = source.appendingPathComponent(name, isDirectory: true)
            guard FileManager.default.fileExists(atPath: from.path) else { continue }
            try FileManager.default.copyItem(at: from, to: destination.appendingPathComponent(name, isDirectory: true))
        }
        for file in extraFiles(in: source) {
            try FileManager.default.copyItem(
                at: file, to: destination.appendingPathComponent(file.lastPathComponent))
        }
    }

    /// Gives a folder its own identity: new record IDs in the description, in
    /// every plan and in the small JSON files that mention them. Returns the
    /// description to build the database rows from.
    static func assignNewIdentity(
        folder: URL, archive: ProjectArchive, projectID: UUID, map chosen: [UUID: UUID]? = nil
    ) throws -> ProjectArchive {
        let map = chosen ?? IdentifierRemap.freshIdentifiers(for: archive, projectID: projectID)
        let renamed = try IdentifierRemap.apply(map, to: archive)

        for file in extraFiles(in: folder) + [folder.appendingPathComponent("scans/checkpoints.json")]
        where file.pathExtension == "json" && FileManager.default.fileExists(atPath: file.path) {
            let data = try Data(contentsOf: file)
            try IdentifierRemap.apply(map, toJSON: data).write(to: file, options: .atomic)
        }
        let plans = folder.appendingPathComponent("snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: plans, withIntermediateDirectories: true)
        for plan in renamed.snapshots {
            try ProjectArchive.encoder().encode(plan)
                .write(to: plans.appendingPathComponent("\(plan.id.uuidString).json"), options: .atomic)
        }
        // Old plan files go last, and only those that were read and rewritten
        // under a new name. One that could not be read is left where it is.
        let kept = Set(renamed.snapshots.map(\.id))
        for plan in archive.snapshots where !kept.contains(plan.id) {
            try? FileManager.default.removeItem(at: plans.appendingPathComponent("\(plan.id.uuidString).json"))
        }
        try writeManifest(renamed, in: folder)
        return renamed
    }

    // MARK: Folder → package

    struct Item: Sendable {
        enum Source: Sendable {
            case data(Data)
            case file(URL)
        }
        var path: String
        var source: Source
        var size: Int64
    }

    /// Everything one project puts in a package, under `prefix`.
    static func items(
        folder: URL, archive: ProjectArchive, prefix: String = "", includeSensorData: Bool = true
    ) throws -> [Item] {
        var archive = archive
        let extras = extraFiles(in: folder)
        archive.extraFiles = extras.map(\.lastPathComponent)
        archive.photos = archive.photos.map { photo in
            var photo = photo
            photo.fileName = "photos/\((photo.fileName as NSString).lastPathComponent)"
            photo.thumbnailFileName = photo.thumbnailFileName.map { "photos/\(($0 as NSString).lastPathComponent)" }
            return photo
        }
        archive.scanSessions = archive.scanSessions.map { scan in
            var scan = scan
            scan.rawDataFileName = scan.rawDataFileName.map { "scans/\(($0 as NSString).lastPathComponent)" }
            scan.usdzFileName = scan.usdzFileName.map { "scans/\(($0 as NSString).lastPathComponent)" }
            return scan
        }
        let description = try archive.jsonData()
        var items = [Item(path: prefix + manifestName, source: .data(description), size: Int64(description.count))]
        for name in assetFolders where includeSensorData || name != "sessions" {
            let base = folder.appendingPathComponent(name, isDirectory: true)
            for (relative, url) in filesRecursively(in: base) {
                items.append(Item(path: "\(prefix)\(name)/\(relative)", source: .file(url), size: fileSize(url)))
            }
        }
        for file in extras {
            items.append(Item(path: prefix + extraPrefix + file.lastPathComponent,
                              source: .file(file), size: fileSize(file)))
        }
        return items
    }

    /// Writes a package and returns the files that had to be left out. A file
    /// that cannot be read is skipped and named; running out of space, or
    /// anything else wrong with the package itself, stops the whole thing.
    static func write(
        _ items: [Item], to url: URL, progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> [String] {
        let total = max(1, items.reduce(Int64(0)) { $0 + $1.size })
        let writer = try ZipArchiveWriter(url: url)
        var skipped: [String] = []
        var done: Int64 = 0
        var reported = 0.0
        do {
            for item in items {
                switch item.source {
                case .data(let data):
                    try writer.add(path: item.path, data: data)
                case .file(let file):
                    if FileManager.default.isReadableFile(atPath: file.path) {
                        do {
                            try writer.add(path: item.path, fileURL: file)
                        } catch ZipError.entryTooLarge {
                            skipped.append(item.path)
                        }
                    } else {
                        skipped.append(item.path)
                    }
                }
                done += item.size
                let fraction = Double(done) / Double(total)
                if fraction - reported >= 0.01 {
                    reported = fraction
                    progress?(min(1, fraction))
                }
            }
            try writer.finish()
        } catch {
            writer.cancel()
            throw error
        }
        return skipped
    }

    // MARK: Package → folder

    /// Copies one project out of a package into an empty folder and returns
    /// its description. Files that fail their checksum are named, not fatal:
    /// one bad photo should not cost the whole project.
    static func unpack(
        _ reader: ZipArchiveReader, prefix: String = "", into folder: URL
    ) throws -> (archive: ProjectArchive, damaged: [String]) {
        guard let entry = reader.entry(prefix + manifestName) else {
            throw reader.entry(BackupManifest.fileName) == nil ? PackageError.missingProject : PackageError.isWholeBackup
        }
        let archive = try ProjectArchive.decode(from: reader.data(for: entry))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var damaged: [String] = []
        for entry in reader.entries where entry.path.hasPrefix(prefix) {
            guard let relative = safeDestination(String(entry.path.dropFirst(prefix.count))) else { continue }
            let target = folder.appendingPathComponent(relative)
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            do {
                try reader.extract(entry, to: target)
            } catch is ZipError {
                AppLog.store.error("Damaged file in package: \(entry.path, privacy: .public)")
                damaged.append(entry.path)
            }
        }
        return (archive, damaged)
    }

    /// Where a package path belongs in the project folder, or nil when it is
    /// not an asset. A package can come from anywhere, so a path that tries
    /// to climb out of the folder is refused.
    static func safeDestination(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }) else { return nil }
        if assetFolders.contains(parts[0]) { return path }
        if parts[0] + "/" == extraPrefix, parts.count == 2, !parts[1].hasPrefix("."), parts[1] != manifestName,
           !(assetFolders + ["snapshots", "exports", "worldmaps", "undo"]).contains(parts[1]) {
            return parts[1]
        }
        return nil
    }

    // MARK: Files

    /// Loose files other features keep in the project folder.
    static func extraFiles(in folder: URL) -> [URL] {
        files(in: folder).filter { $0.lastPathComponent != manifestName }
    }

    static func files(in folder: URL) -> [URL] {
        let found = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
        return found
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func filesRecursively(in folder: URL) -> [(relative: String, url: URL)] {
        // `subpaths` gives names relative to the folder, so there is no path
        // prefix to strip — /var and /private/var name the same place on iOS.
        let names = (FileManager.default.subpaths(atPath: folder.path) ?? []).sorted()
        return names.compactMap { name in
            guard !name.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { return nil }
            let url = folder.appendingPathComponent(name)
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
            return (name, url)
        }
    }

    static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    static func folderSize(_ url: URL) -> Int64 {
        filesRecursively(in: url).reduce(0) { $0 + fileSize($1.url) }
    }
}
