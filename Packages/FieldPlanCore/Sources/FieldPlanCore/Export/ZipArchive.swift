import Foundation

// MARK: - Minimal ZIP (store method) writer/reader
//
// Backs the .fieldplan portable package (spec §40). Entries are STORED, not
// deflated — the heavy assets (JPEG photos, USDZ) are already compressed, so
// deflate would buy little and cost a dependency. The format is standard ZIP,
// so packages open in Finder/Files and any archive tool.

public enum ZipError: Error, LocalizedError {
    case notAZipFile
    case unsupportedCompressionMethod(UInt16)
    case corruptArchive(String)
    case entryTooLarge(String)

    public var errorDescription: String? {
        switch self {
        case .notAZipFile:
            return "The file is not a valid package."
        case .unsupportedCompressionMethod(let m):
            return "The package uses an unsupported compression method (\(m))."
        case .corruptArchive(let detail):
            return "The package is damaged: \(detail)"
        case .entryTooLarge(let name):
            return "\(name) is too large to put in a package."
        }
    }
}

public struct ZipEntry: Sendable {
    public var path: String
    public var data: Data

    public init(path: String, data: Data) {
        self.path = path
        self.data = data
    }
}

public enum ZipArchive {

    // MARK: - CRC32

    static let crcTable: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    public static func crc32(_ data: Data) -> UInt32 {
        updateCRC(0xFFFF_FFFF, with: data) ^ 0xFFFF_FFFF
    }

    /// One step of a running checksum, so a large file can be summed a piece
    /// at a time. Start from 0xFFFFFFFF and invert the bits at the end.
    static func updateCRC(_ start: UInt32, with data: Data) -> UInt32 {
        var crc = start
        crcTable.withUnsafeBufferPointer { table in
            data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                for byte in bytes {
                    crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
                }
            }
        }
        return crc
    }

    // MARK: - Writing

    public static func write(entries: [ZipEntry], to url: URL) throws {
        let data = archiveData(entries: entries)
        try data.write(to: url, options: .atomic)
    }

    public static func archiveData(entries: [ZipEntry]) -> Data {
        var out = Data()
        var central = Data()
        var count: UInt16 = 0
        let (dosTime, dosDate) = dosDateTime(Date())

        for entry in entries {
            let nameBytes = Data(entry.path.utf8)
            let crc = crc32(entry.data)
            let offset = UInt32(truncatingIfNeeded: out.count)
            let size = UInt32(truncatingIfNeeded: entry.data.count)

            // Local file header.
            appendUInt32(&out, 0x0403_4B50)
            appendUInt16(&out, 20)         // version needed
            appendUInt16(&out, 0x0800)     // flags: UTF-8 names
            appendUInt16(&out, 0)          // method: store
            appendUInt16(&out, dosTime)
            appendUInt16(&out, dosDate)
            appendUInt32(&out, crc)
            appendUInt32(&out, size)
            appendUInt32(&out, size)
            appendUInt16(&out, UInt16(truncatingIfNeeded: nameBytes.count))
            appendUInt16(&out, 0)          // extra length
            out.append(nameBytes)
            out.append(entry.data)

            // Central directory record.
            appendUInt32(&central, 0x0201_4B50)
            appendUInt16(&central, 20)     // version made by
            appendUInt16(&central, 20)     // version needed
            appendUInt16(&central, 0x0800)
            appendUInt16(&central, 0)
            appendUInt16(&central, dosTime)
            appendUInt16(&central, dosDate)
            appendUInt32(&central, crc)
            appendUInt32(&central, size)
            appendUInt32(&central, size)
            appendUInt16(&central, UInt16(truncatingIfNeeded: nameBytes.count))
            appendUInt16(&central, 0)      // extra
            appendUInt16(&central, 0)      // comment
            appendUInt16(&central, 0)      // disk
            appendUInt16(&central, 0)      // internal attrs
            appendUInt32(&central, 0)      // external attrs
            appendUInt32(&central, offset)
            central.append(nameBytes)
            count += 1
        }

        let centralOffset = UInt32(truncatingIfNeeded: out.count)
        out.append(central)

        // End of central directory.
        appendUInt32(&out, 0x0605_4B50)
        appendUInt16(&out, 0)
        appendUInt16(&out, 0)
        appendUInt16(&out, count)
        appendUInt16(&out, count)
        appendUInt32(&out, UInt32(truncatingIfNeeded: central.count))
        appendUInt32(&out, centralOffset)
        appendUInt16(&out, 0)
        return out
    }

    // MARK: - Reading

    /// Reads all entries of a stored-method ZIP archive.
    public static func read(data: Data) throws -> [ZipEntry] {
        // Find end-of-central-directory record (search backwards; the record
        // is 22 bytes plus an optional comment up to 64 KB).
        let eocdSignature: UInt32 = 0x0605_4B50
        guard data.count >= 22 else { throw ZipError.notAZipFile }
        var eocdOffset = -1
        let searchStart = max(0, data.count - 22 - 65_536)
        var i = data.count - 22
        while i >= searchStart {
            if readUInt32(data, i) == eocdSignature {
                eocdOffset = i
                break
            }
            i -= 1
        }
        guard eocdOffset >= 0 else { throw ZipError.notAZipFile }

        let entryCount = Int(readUInt16(data, eocdOffset + 10))
        let centralOffset = Int(readUInt32(data, eocdOffset + 16))

        var entries: [ZipEntry] = []
        var cursor = centralOffset
        for _ in 0..<entryCount {
            guard cursor + 46 <= data.count,
                  readUInt32(data, cursor) == 0x0201_4B50 else {
                throw ZipError.corruptArchive("central directory truncated")
            }
            let method = readUInt16(data, cursor + 10)
            let compressedSize = Int(readUInt32(data, cursor + 20))
            let nameLength = Int(readUInt16(data, cursor + 28))
            let extraLength = Int(readUInt16(data, cursor + 30))
            let commentLength = Int(readUInt16(data, cursor + 32))
            let localOffset = Int(readUInt32(data, cursor + 42))
            guard cursor + 46 + nameLength <= data.count else {
                throw ZipError.corruptArchive("entry name truncated")
            }
            let nameData = data.subdata(in: (cursor + 46)..<(cursor + 46 + nameLength))
            let name = String(decoding: nameData, as: UTF8.self)

            guard method == 0 else { throw ZipError.unsupportedCompressionMethod(method) }

            // Parse local header for the actual data offset.
            guard localOffset + 30 <= data.count,
                  readUInt32(data, localOffset) == 0x0403_4B50 else {
                throw ZipError.corruptArchive("local header missing for \(name)")
            }
            let localNameLength = Int(readUInt16(data, localOffset + 26))
            let localExtraLength = Int(readUInt16(data, localOffset + 28))
            let dataStart = localOffset + 30 + localNameLength + localExtraLength
            guard dataStart + compressedSize <= data.count else {
                throw ZipError.corruptArchive("data truncated for \(name)")
            }
            let payload = data.subdata(in: dataStart..<(dataStart + compressedSize))

            // Verify CRC so corrupted packages fail loudly, not subtly.
            let expectedCRC = readUInt32(data, cursor + 16)
            guard crc32(payload) == expectedCRC else {
                throw ZipError.corruptArchive("checksum mismatch for \(name)")
            }

            entries.append(ZipEntry(path: name, data: payload))
            cursor += 46 + nameLength + extraLength + commentLength
        }
        return entries
    }

    public static func read(url: URL) throws -> [ZipEntry] {
        let data = try Data(contentsOf: url)
        return try read(data: data)
    }

    // MARK: - Byte helpers

    fileprivate static func appendUInt16(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    fileprivate static func appendUInt32(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    fileprivate static func readUInt16(_ data: Data, _ offset: Int) -> UInt16 {
        let base = data.startIndex + offset
        return UInt16(data[base]) | (UInt16(data[base + 1]) << 8)
    }

    fileprivate static func readUInt32(_ data: Data, _ offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
    }

    fileprivate static func dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year: Int = max(1980, c.year ?? 1980)
        let hour: Int = c.hour ?? 0
        let minute: Int = c.minute ?? 0
        let second: Int = c.second ?? 0
        let month: Int = c.month ?? 1
        let day: Int = c.day ?? 1
        let timeBits: Int = (hour << 11) | (minute << 5) | (second / 2)
        let dateBits: Int = ((year - 1980) << 9) | (month << 5) | day
        return (UInt16(truncatingIfNeeded: timeBits), UInt16(truncatingIfNeeded: dateBits))
    }
}

// MARK: - Writing to disk piece by piece
//
// `archiveData` builds the whole package in memory, which is fine for a few
// CSV files and fatal for a house scan: a phone kills an app that asks for a
// gigabyte. This writer keeps at most one small piece in memory at a time.
//
// The archive is built under a temporary name and only takes its real name in
// `finish`, so a half-written backup can never be mistaken for a good one.

/// On iOS, pieces read from a file linger until the current pool drains,
/// which in a long loop means the whole file ends up in memory after all.
private func releasingMemory<T>(_ body: () throws -> T) rethrows -> T {
    #if canImport(ObjectiveC)
    return try autoreleasepool(invoking: body)
    #else
    return try body()
    #endif
}

public final class ZipArchiveWriter {
    private struct Record {
        var name: Data
        var crc: UInt32
        var size: UInt32
        var offset: UInt64
    }

    public let url: URL
    private let partialURL: URL
    private let handle: FileHandle
    private var records: [Record] = []
    private var offset: UInt64 = 0
    private var finished = false
    private let time: UInt16
    private let date: UInt16

    /// Bytes read from a file at a time.
    static let chunkSize = 1 << 20

    public init(url: URL) throws {
        self.url = url
        partialURL = url.appendingPathExtension("partial")
        try? FileManager.default.removeItem(at: partialURL)
        // An empty write (rather than `createFile`) so a full disk or a
        // missing folder reports why.
        try Data().write(to: partialURL)
        handle = try FileHandle(forWritingTo: partialURL)
        (time, date) = ZipArchive.dosDateTime(Date())
    }

    deinit {
        if !finished { cancel() }
    }

    /// Bytes written so far, for a progress bar.
    public var bytesWritten: UInt64 { offset }

    public func add(path: String, data: Data) throws {
        guard data.count < Int(UInt32.max) else { throw ZipError.entryTooLarge(path) }
        let name = Data(path.utf8)
        let crc = ZipArchive.crc32(data)
        let start = offset
        try write(localHeader(name: name, crc: crc, size: UInt32(data.count)))
        try write(data)
        records.append(Record(name: name, crc: crc, size: UInt32(data.count), offset: start))
    }

    /// Copies a file into the archive. If the file cannot be read, the
    /// archive is put back as it was and the error is thrown, so the caller
    /// can note the file and carry on with the rest.
    public func add(path: String, fileURL: URL) throws {
        let source = try FileHandle(forReadingFrom: fileURL)
        defer { try? source.close() }
        let name = Data(path.utf8)
        let start = offset
        do {
            // Size and checksum are not known until the file has been read,
            // so the header goes in blank and is filled in afterwards.
            try write(localHeader(name: name, crc: 0, size: 0))
            var crc: UInt32 = 0xFFFF_FFFF
            var size: UInt64 = 0
            var reading = true
            while reading {
                reading = try releasingMemory {
                    guard let piece = try source.read(upToCount: Self.chunkSize), !piece.isEmpty else { return false }
                    crc = ZipArchive.updateCRC(crc, with: piece)
                    size += UInt64(piece.count)
                    guard size < UInt64(UInt32.max) else { throw ZipError.entryTooLarge(path) }
                    try write(piece)
                    return true
                }
            }
            crc ^= 0xFFFF_FFFF
            try handle.seek(toOffset: start)
            try handle.write(contentsOf: localHeader(name: name, crc: crc, size: UInt32(size)))
            try handle.seek(toOffset: offset)
            records.append(Record(name: name, crc: crc, size: UInt32(size), offset: start))
        } catch {
            try handle.truncate(atOffset: start)
            try handle.seek(toOffset: start)
            offset = start
            throw error
        }
    }

    /// Writes the directory and gives the archive its real name.
    public func finish() throws {
        guard !finished else { return }
        let directoryOffset = offset
        for record in records { try write(centralRecord(record)) }
        let directorySize = offset - directoryOffset

        // The classic format counts entries in 16 bits and bytes in 32. A
        // backup of every project can pass both, so the larger (Zip64) form
        // of the directory is added when it is needed — and only then, which
        // keeps ordinary packages readable by build 17 and earlier.
        let tooMany = records.count >= Int(UInt16.max)
        let tooBig = directoryOffset >= UInt64(UInt32.max) || directorySize >= UInt64(UInt32.max)
        if tooMany || tooBig {
            let zip64Offset = offset
            var end = Data()
            ZipArchive.appendUInt32(&end, 0x0606_4B50)
            Self.appendUInt64(&end, 44)
            ZipArchive.appendUInt16(&end, 45)
            ZipArchive.appendUInt16(&end, 45)
            ZipArchive.appendUInt32(&end, 0)
            ZipArchive.appendUInt32(&end, 0)
            Self.appendUInt64(&end, UInt64(records.count))
            Self.appendUInt64(&end, UInt64(records.count))
            Self.appendUInt64(&end, directorySize)
            Self.appendUInt64(&end, directoryOffset)
            // Locator: where the record above starts.
            ZipArchive.appendUInt32(&end, 0x0706_4B50)
            ZipArchive.appendUInt32(&end, 0)
            Self.appendUInt64(&end, zip64Offset)
            ZipArchive.appendUInt32(&end, 1)
            try write(end)
        }
        let count = tooMany ? UInt16.max : UInt16(records.count)
        var end = Data()
        ZipArchive.appendUInt32(&end, 0x0605_4B50)
        ZipArchive.appendUInt16(&end, 0)
        ZipArchive.appendUInt16(&end, 0)
        ZipArchive.appendUInt16(&end, count)
        ZipArchive.appendUInt16(&end, count)
        ZipArchive.appendUInt32(&end, tooBig ? UInt32.max : UInt32(directorySize))
        ZipArchive.appendUInt32(&end, tooBig ? UInt32.max : UInt32(directoryOffset))
        ZipArchive.appendUInt16(&end, 0)
        try write(end)
        try handle.close()
        finished = true
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        try FileManager.default.moveItem(at: partialURL, to: url)
    }

    /// Abandons the archive and removes what was written.
    public func cancel() {
        guard !finished else { return }
        finished = true
        try? handle.close()
        try? FileManager.default.removeItem(at: partialURL)
    }

    private func write(_ data: Data) throws {
        try handle.write(contentsOf: data)
        offset += UInt64(data.count)
    }

    private func localHeader(name: Data, crc: UInt32, size: UInt32) -> Data {
        var header = Data()
        ZipArchive.appendUInt32(&header, 0x0403_4B50)
        ZipArchive.appendUInt16(&header, 20)
        ZipArchive.appendUInt16(&header, 0x0800)
        ZipArchive.appendUInt16(&header, 0)
        ZipArchive.appendUInt16(&header, time)
        ZipArchive.appendUInt16(&header, date)
        ZipArchive.appendUInt32(&header, crc)
        ZipArchive.appendUInt32(&header, size)
        ZipArchive.appendUInt32(&header, size)
        ZipArchive.appendUInt16(&header, UInt16(truncatingIfNeeded: name.count))
        ZipArchive.appendUInt16(&header, 0)
        header.append(name)
        return header
    }

    private func centralRecord(_ record: Record) -> Data {
        let far = record.offset >= UInt64(UInt32.max)
        var extra = Data()
        if far {
            ZipArchive.appendUInt16(&extra, 0x0001)
            ZipArchive.appendUInt16(&extra, 8)
            Self.appendUInt64(&extra, record.offset)
        }
        var out = Data()
        ZipArchive.appendUInt32(&out, 0x0201_4B50)
        ZipArchive.appendUInt16(&out, far ? 45 : 20)
        ZipArchive.appendUInt16(&out, far ? 45 : 20)
        ZipArchive.appendUInt16(&out, 0x0800)
        ZipArchive.appendUInt16(&out, 0)
        ZipArchive.appendUInt16(&out, time)
        ZipArchive.appendUInt16(&out, date)
        ZipArchive.appendUInt32(&out, record.crc)
        ZipArchive.appendUInt32(&out, record.size)
        ZipArchive.appendUInt32(&out, record.size)
        ZipArchive.appendUInt16(&out, UInt16(truncatingIfNeeded: record.name.count))
        ZipArchive.appendUInt16(&out, UInt16(extra.count))
        ZipArchive.appendUInt16(&out, 0)
        ZipArchive.appendUInt16(&out, 0)
        ZipArchive.appendUInt16(&out, 0)
        ZipArchive.appendUInt32(&out, 0)
        ZipArchive.appendUInt32(&out, far ? UInt32.max : UInt32(record.offset))
        out.append(record.name)
        out.append(extra)
        return out
    }

    private static func appendUInt64(_ data: inout Data, _ value: UInt64) {
        for shift in stride(from: UInt64(0), to: 64, by: 8) {
            data.append(UInt8((value >> shift) & 0xFF))
        }
    }
}

// MARK: - Reading from disk one entry at a time

/// Opens a package by reading only its directory; each file is fetched when
/// asked for, and copied out in small pieces.
public final class ZipArchiveReader {
    public struct Entry: Hashable, Sendable {
        public var path: String
        public var size: UInt64
        var crc: UInt32
        var headerOffset: UInt64
    }

    public let entries: [Entry]
    private let handle: FileHandle
    private let fileSize: UInt64

    public init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        fileSize = try handle.seekToEnd()
        guard fileSize >= 22 else { throw ZipError.notAZipFile }

        // The directory's address is in the last few bytes of the file.
        let tailSize = min(fileSize, 22 + 65_536 + 20)
        let tailStart = fileSize - tailSize
        let tail = try Self.read(handle, at: tailStart, count: Int(tailSize))
        var end = tail.count - 22
        while end >= 0, ZipArchive.readUInt32(tail, end) != 0x0605_4B50 { end -= 1 }
        guard end >= 0 else { throw ZipError.notAZipFile }

        var count = UInt64(ZipArchive.readUInt16(tail, end + 10))
        var directorySize = UInt64(ZipArchive.readUInt32(tail, end + 12))
        var directoryOffset = UInt64(ZipArchive.readUInt32(tail, end + 16))
        if end >= 20, ZipArchive.readUInt32(tail, end - 20) == 0x0706_4B50 {
            let at = Self.readUInt64(tail, end - 20 + 8)
            guard at < fileSize, fileSize - at >= 56 else {
                throw ZipError.corruptArchive("directory address is wrong")
            }
            let record = try Self.read(handle, at: at, count: 56)
            guard ZipArchive.readUInt32(record, 0) == 0x0606_4B50 else {
                throw ZipError.corruptArchive("directory address is wrong")
            }
            count = Self.readUInt64(record, 32)
            directorySize = Self.readUInt64(record, 40)
            directoryOffset = Self.readUInt64(record, 48)
        }
        guard directoryOffset <= fileSize, directorySize <= fileSize - directoryOffset else {
            throw ZipError.corruptArchive("directory is cut off")
        }

        let directory = try Self.read(handle, at: directoryOffset, count: Int(directorySize))
        var found: [Entry] = []
        var cursor = 0
        for _ in 0..<count {
            guard cursor + 46 <= directory.count,
                  ZipArchive.readUInt32(directory, cursor) == 0x0201_4B50 else {
                throw ZipError.corruptArchive("directory is cut off")
            }
            let method = ZipArchive.readUInt16(directory, cursor + 10)
            let nameLength = Int(ZipArchive.readUInt16(directory, cursor + 28))
            let extraLength = Int(ZipArchive.readUInt16(directory, cursor + 30))
            let commentLength = Int(ZipArchive.readUInt16(directory, cursor + 32))
            let next = cursor + 46 + nameLength + extraLength + commentLength
            guard next <= directory.count else {
                throw ZipError.corruptArchive("directory is cut off")
            }
            guard method == 0 else { throw ZipError.unsupportedCompressionMethod(method) }
            let base = directory.startIndex + cursor + 46
            let name = String(decoding: directory[base..<(base + nameLength)], as: UTF8.self)
            var size = UInt64(ZipArchive.readUInt32(directory, cursor + 24))
            var headerOffset = UInt64(ZipArchive.readUInt32(directory, cursor + 42))

            // Values that did not fit in 32 bits follow in the extra field,
            // in a fixed order and only when they were needed.
            var extra = cursor + 46 + nameLength
            let extraEnd = extra + extraLength
            while extra + 4 <= extraEnd {
                let tag = ZipArchive.readUInt16(directory, extra)
                let length = Int(ZipArchive.readUInt16(directory, extra + 2))
                guard extra + 4 + length <= extraEnd else { break }
                if tag == 0x0001 {
                    var field = extra + 4
                    let fieldEnd = field + length
                    if size == UInt64(UInt32.max), field + 8 <= fieldEnd {
                        size = Self.readUInt64(directory, field)
                        field += 8
                    }
                    if ZipArchive.readUInt32(directory, cursor + 20) == UInt32.max, field + 8 <= fieldEnd {
                        field += 8
                    }
                    if headerOffset == UInt64(UInt32.max), field + 8 <= fieldEnd {
                        headerOffset = Self.readUInt64(directory, field)
                    }
                }
                extra += 4 + length
            }
            found.append(Entry(path: name, size: size,
                               crc: ZipArchive.readUInt32(directory, cursor + 16),
                               headerOffset: headerOffset))
            cursor = next
        }
        entries = found
    }

    deinit { try? handle.close() }

    public func entry(_ path: String) -> Entry? {
        entries.first { $0.path == path }
    }

    /// A small file, whole. Use `extract` for anything that could be large.
    public func data(for entry: Entry) throws -> Data {
        var out = Data()
        try stream(entry) { out.append($0) }
        return out
    }

    /// Copies one file out of the archive. Nothing is left at `url` when the
    /// contents do not match their checksum.
    public func extract(_ entry: Entry, to url: URL) throws {
        try Data().write(to: url)
        do {
            let output = try FileHandle(forWritingTo: url)
            defer { try? output.close() }
            try stream(entry) { try output.write(contentsOf: $0) }
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private func stream(_ entry: Entry, _ body: (Data) throws -> Void) throws {
        guard entry.headerOffset <= fileSize, fileSize - entry.headerOffset >= 30 else {
            throw ZipError.corruptArchive("\(entry.path) is missing")
        }
        let header = try Self.read(handle, at: entry.headerOffset, count: 30)
        guard ZipArchive.readUInt32(header, 0) == 0x0403_4B50 else {
            throw ZipError.corruptArchive("\(entry.path) is missing")
        }
        let start = entry.headerOffset + 30
            + UInt64(ZipArchive.readUInt16(header, 26)) + UInt64(ZipArchive.readUInt16(header, 28))
        guard start <= fileSize, entry.size <= fileSize - start else {
            throw ZipError.corruptArchive("\(entry.path) is cut off")
        }
        try handle.seek(toOffset: start)
        var remaining = entry.size
        var crc: UInt32 = 0xFFFF_FFFF
        while remaining > 0 {
            try releasingMemory {
                let want = Int(min(remaining, UInt64(ZipArchiveWriter.chunkSize)))
                guard let piece = try handle.read(upToCount: want), !piece.isEmpty else {
                    throw ZipError.corruptArchive("\(entry.path) is cut off")
                }
                crc = ZipArchive.updateCRC(crc, with: piece)
                try body(piece)
                remaining -= UInt64(piece.count)
            }
        }
        guard crc ^ 0xFFFF_FFFF == entry.crc else {
            throw ZipError.corruptArchive("checksum mismatch for \(entry.path)")
        }
    }

    private static func read(_ handle: FileHandle, at offset: UInt64, count: Int) throws -> Data {
        try handle.seek(toOffset: offset)
        var out = Data()
        while out.count < count {
            guard let piece = try handle.read(upToCount: count - out.count), !piece.isEmpty else {
                throw ZipError.corruptArchive("file is cut off")
            }
            out.append(piece)
        }
        return out
    }

    private static func readUInt64(_ data: Data, _ offset: Int) -> UInt64 {
        UInt64(ZipArchive.readUInt32(data, offset)) | (UInt64(ZipArchive.readUInt32(data, offset + 4)) << 32)
    }
}
