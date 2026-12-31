import Foundation
import FieldPlanCore

/// Keeps the price book (one for the whole app) and each job's estimate (one
/// small file beside its plans). Both are plain JSON written atomically, so
/// they travel with a backup and a crash never leaves half a file.
@MainActor
final class EstimateStore: ObservableObject {
    static let shared = EstimateStore()

    static let estimateFileName = "estimate.json"
    static let priceBookFileName = "price-book.json"

    @Published var book: PriceBook {
        didSet { if book != oldValue { saveBook() } }
    }
    /// Set when a file could not be read or written; the screen shows it.
    @Published var problem: String?

    private let bookURL: URL

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FieldPlan", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        bookURL = support.appendingPathComponent(Self.priceBookFileName)
        book = PriceBook()
        reloadBook()
    }

    /// Reads the price book again, after a restore put a different one there.
    func reloadBook() {
        guard FileManager.default.fileExists(atPath: bookURL.path) else { return }
        do {
            book = try JSONDecoder().decode(PriceBook.self, from: Data(contentsOf: bookURL))
        } catch {
            // Years of prices are in this file: put it aside, never overwrite it.
            let aside = bookURL.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: bookURL, to: aside)
            problem = "Your price book could not be read. The old file was kept and a blank one started."
            AppLog.store.error("Price book unreadable: \(error.localizedDescription)")
        }
    }

    private func saveBook() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(book).write(to: bookURL, options: .atomic)
        } catch {
            problem = "Prices were not saved: \(error.localizedDescription)"
            AppLog.store.error("Price book save failed: \(error.localizedDescription)")
        }
    }

    private func url(_ projectID: UUID) -> URL {
        ProjectStore.shared.projectDir(projectID).appendingPathComponent(Self.estimateFileName)
    }

    func document(for projectID: UUID) -> EstimateDocument {
        let file = url(projectID)
        guard FileManager.default.fileExists(atPath: file.path) else { return EstimateDocument() }
        do {
            return try JSONDecoder().decode(EstimateDocument.self, from: Data(contentsOf: file))
        } catch {
            let aside = file.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: file, to: aside)
            problem = "This job's estimate could not be read. The old file was kept and a blank one started."
            AppLog.store.error("Estimate unreadable: \(error.localizedDescription)")
            return EstimateDocument()
        }
    }

    func save(_ document: EstimateDocument, for projectID: UUID) {
        do {
            let directory = ProjectStore.shared.projectDir(projectID)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(document).write(to: url(projectID), options: .atomic)
        } catch {
            problem = "The estimate was not saved: \(error.localizedDescription)"
            AppLog.store.error("Estimate save failed: \(error.localizedDescription)")
        }
    }
}
