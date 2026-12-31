import SwiftUI
import SwiftData
import FieldPlanCore

// MARK: - Opening .fieldplan files
//
// A file can arrive from the Projects menu, from Settings, or by tapping it in
// Mail or Files. All three come here, so all three behave the same: a single
// project is added straight away, a full backup asks first.

@MainActor
final class PackageImporter: ObservableObject {
    struct PendingBackup: Identifiable {
        let id = UUID()
        var url: URL
        var manifest: BackupManifest
    }

    @Published var busyMessage: String? = nil
    @Published var notice: String? = nil
    @Published var pendingBackup: PendingBackup? = nil

    func open(_ url: URL, context: ModelContext) {
        guard busyMessage == nil else {
            notice = "Another file is still being opened. Try again when it is done."
            return
        }
        busyMessage = "Opening file…"
        Task {
            defer { busyMessage = nil }
            do {
                if let manifest = try await ProjectStore.shared.readBackup(url) {
                    pendingBackup = PendingBackup(url: url, manifest: manifest)
                    return
                }
                busyMessage = "Adding project…"
                let result = try await ProjectStore.shared.importPackage(from: url, context: context)
                Self.removeInboxCopy(url)
                var text = "“\(result.project.name)” was added to your projects."
                if !result.damaged.isEmpty {
                    text += "\n\n\(result.damaged.count) damaged file(s) had to be left out:\n"
                        + result.damaged.prefix(5).joined(separator: "\n")
                }
                notice = text
            } catch {
                notice = "This file could not be opened. \(error.localizedDescription)"
                AppLog.store.error("Import failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Files opened from Mail are copied into the app's Inbox. Once imported
    /// the copy only takes up room; the original is wherever it came from.
    static func removeInboxCopy(_ url: URL) {
        guard url.deletingLastPathComponent().lastPathComponent == "Inbox" else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

private struct PackageImportModifier: ViewModifier {
    @ObservedObject var importer: PackageImporter

    func body(content: Content) -> some View {
        content
            .overlay {
                if let message = importer.busyMessage { BusyOverlay(message: message) }
            }
            .sheet(item: $importer.pendingBackup) { backup in
                RestoreBackupSheet(backup: backup)
            }
            .alert("Open File", isPresented: Binding(
                get: { importer.notice != nil }, set: { if !$0 { importer.notice = nil } })) {
                Button("OK") { importer.notice = nil }
            } message: {
                Text(importer.notice ?? "")
            }
    }
}

extension View {
    func importsPackages(_ importer: PackageImporter) -> some View {
        modifier(PackageImportModifier(importer: importer))
    }
}

/// Covers the screen while something that must not be interrupted runs.
struct BusyOverlay: View {
    let message: String
    var progress: Double? = nil

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 14) {
                if let progress {
                    ProgressView(value: progress)
                        .frame(width: 200)
                } else {
                    ProgressView().controlSize(.large)
                }
                Text(message)
                    .font(.headline)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .background(RoundedRectangle(cornerRadius: AppTheme.corner).fill(.regularMaterial))
            .padding(40)
        }
    }
}
