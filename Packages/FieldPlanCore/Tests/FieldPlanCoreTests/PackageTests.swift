import XCTest
@testable import FieldPlanCore

/// Backups: written and read in pieces, and copied without sharing identities.
final class PackageTests: XCTestCase {

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testStreamedArchiveMatchesTheInMemoryReader() throws {
        // Larger than one piece, so the piecewise path is really used.
        let big = Data((0..<(ZipArchiveWriter.chunkSize * 2 + 321)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let source = folder.appendingPathComponent("big.bin")
        try big.write(to: source)
        let url = folder.appendingPathComponent("a.fieldplan")
        let writer = try ZipArchiveWriter(url: url)
        try writer.add(path: "project.json", data: Data("{}".utf8))
        try writer.add(path: "scans/big.bin", fileURL: source)
        try writer.add(path: "empty", data: Data())
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "not visible until complete")
        try writer.finish()

        let old = try ZipArchive.read(url: url)
        XCTAssertEqual(old.map(\.path), ["project.json", "scans/big.bin", "empty"])
        XCTAssertEqual(old[1].data, big)

        let reader = try ZipArchiveReader(url: url)
        XCTAssertEqual(reader.entries.map(\.size), [2, UInt64(big.count), 0])
        let out = folder.appendingPathComponent("out.bin")
        try reader.extract(try XCTUnwrap(reader.entry("scans/big.bin")), to: out)
        XCTAssertEqual(try Data(contentsOf: out), big)
    }

    func testReaderOpensPackagesFromOlderBuilds() throws {
        let url = folder.appendingPathComponent("old.fieldplan")
        try ZipArchive.write(entries: [ZipEntry(path: "project.json", data: Data("hello".utf8))], to: url)
        let reader = try ZipArchiveReader(url: url)
        XCTAssertEqual(try reader.data(for: reader.entries[0]), Data("hello".utf8))
    }

    func testAnUnreadableFileLeavesTheArchiveIntact() throws {
        let url = folder.appendingPathComponent("a.zip")
        let writer = try ZipArchiveWriter(url: url)
        try writer.add(path: "one", data: Data("1".utf8))
        XCTAssertThrowsError(try writer.add(path: "gone", fileURL: folder.appendingPathComponent("gone")))
        // Opening a folder succeeds on some systems and reading it fails, so
        // this exercises undoing a half-written entry.
        XCTAssertThrowsError(try writer.add(path: "folder", fileURL: folder))
        try writer.add(path: "two", data: Data("2".utf8))
        try writer.finish()
        XCTAssertEqual(try ZipArchive.read(url: url).map(\.path), ["one", "two"])
    }

    func testDamageIsReportedAndLeavesNoFile() throws {
        let url = folder.appendingPathComponent("a.zip")
        try ZipArchive.write(entries: [ZipEntry(path: "a", data: Data("hello world".utf8))], to: url)
        var bytes = try Data(contentsOf: url)
        bytes[33] ^= 0xFF
        try bytes.write(to: url)
        let reader = try ZipArchiveReader(url: url)
        let out = folder.appendingPathComponent("out")
        XCTAssertThrowsError(try reader.extract(reader.entries[0], to: out))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
        try bytes.prefix(bytes.count - 30).write(to: url)
        XCTAssertThrowsError(try ZipArchiveReader(url: url))
    }

    func testMoreEntriesThanTheClassicFormatHolds() throws {
        let url = folder.appendingPathComponent("many.zip")
        let writer = try ZipArchiveWriter(url: url)
        for i in 0..<66_000 { try writer.add(path: "\(i)", data: Data()) }
        try writer.finish()
        XCTAssertEqual(try ZipArchiveReader(url: url).entries.count, 66_000)
    }

    func testARebuiltProjectKeepsItsIDsUnlessAnotherHoldsThem() {
        let archive = SampleFixtures.sampleProject()
        let records = IdentifierRemap.recordIDs(in: archive)
        XCTAssertTrue(records.isSuperset(of: archive.snapshots.map(\.id)))
        XCTAssertFalse(records.contains(archive.meta.id))
        // Nothing else has them: every plan stays in the file it is in.
        XCTAssertTrue(IdentifierRemap.identifiers(for: archive, projectID: archive.meta.id, avoiding: [UUID()]).isEmpty)
        // One shared with a copy made by an old build: that one, and no other.
        let shared = archive.snapshots[0].id
        let map = IdentifierRemap.identifiers(for: archive, projectID: archive.meta.id, avoiding: [shared])
        XCTAssertEqual(Set(map.keys), [shared])
        // A description that names another project takes this folder's ID.
        let folder = UUID()
        XCTAssertEqual(IdentifierRemap.identifiers(for: archive, projectID: folder, avoiding: []), [archive.meta.id: folder])
    }

    func testCopyGetsNewIdentitiesEverywhere() throws {
        var archive = SampleFixtures.sampleProject()
        let photo = PhotoMeta(fileName: "photos/x.jpg", annotationData: Data([1, 2, 3]))
        var named = photo
        named.fileName = "photos/\(photo.id.uuidString).jpg"
        archive.photos = [named]
        archive.notes = [NoteMeta(text: "See photo", photoID: photo.id)]
        archive.coverPhotoID = photo.id
        archive.activeSnapshotID = archive.snapshots[0].id

        let projectID = UUID()
        let map = IdentifierRemap.freshIdentifiers(for: archive, projectID: projectID)
        let copy = try IdentifierRemap.apply(map, to: archive)

        XCTAssertEqual(copy.meta.id, projectID)
        XCTAssertNotEqual(copy.photos[0].id, photo.id)
        XCTAssertEqual(copy.photos[0].fileName, named.fileName, "files on disk are not renamed")
        XCTAssertEqual(copy.photos[0].annotationData, Data([1, 2, 3]))
        XCTAssertEqual(copy.coverPhotoID, copy.photos[0].id)
        XCTAssertEqual(copy.notes[0].photoID, copy.photos[0].id)
        XCTAssertEqual(copy.activeSnapshotID, copy.snapshots[0].id)
        XCTAssertTrue(Set(copy.snapshots.map(\.id)).isDisjoint(with: archive.snapshots.map(\.id)))
        XCTAssertTrue(Set(copy.measurements.map(\.id)).isDisjoint(with: archive.measurements.map(\.id)))
        // Geometry is not a database record: notes and photos still find
        // their rooms.
        XCTAssertEqual(copy.snapshots[0].levels.flatMap(\.rooms).map(\.id),
                       archive.snapshots[0].levels.flatMap(\.rooms).map(\.id))
    }

    func testUnknownFilesAreRemappedAsText() {
        let old = UUID(), new = UUID(), other = UUID()
        let json = "{\"plan\":\"\(old.uuidString)\",\"room\":\"\(other.uuidString)\",\"file\":\"\(old.uuidString).jpg\"}"
        let out = String(decoding: IdentifierRemap.apply([old: new], toJSON: Data(json.utf8)), as: UTF8.self)
        XCTAssertEqual(out, "{\"plan\":\"\(new.uuidString)\",\"room\":\"\(other.uuidString)\",\"file\":\"\(old.uuidString).jpg\"}")
    }
}
