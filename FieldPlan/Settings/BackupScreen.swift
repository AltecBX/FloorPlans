import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import UIKit
import FieldPlanCore

/// Back up and restore. Everything lives on this phone only, so a lost phone
/// or a deleted app takes every project with it unless a copy is kept
/// somewhere else. This screen makes that copy.
struct BackupScreen: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var importer: PackageImporter
    @ObservedObject private var settings = SettingsStore.shared

    @State private var includeSensorData = true
    @State private var working = false
    @State private var progress = 0.0
    @State private var ready: ReadyBackup? = nil
    /// What became of the file on the share sheet; nil if it was just closed.
    @State private var savedSomewhere = false
    @State private var offered: ReadyBackup? = nil
    @State private var message: String? = nil
    @State private var showFilePicker = false
    @State private var projectCount = 0

    private struct ReadyBackup: Identifiable {
        let id = UUID()
        var url: URL
        var skipped: [String]
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Last backup", value: settings.lastBackup.map {
                    $0.formatted(date: .abbreviated, time: .shortened)
                } ?? "Never")
                LabeledContent("Projects", value: "\(projectCount)")
                Button {
                    backUp()
                } label: {
                    Label("Back Up Everything", systemImage: "externaldrive.badge.plus")
                }
                .buttonStyle(BigButtonStyle())
                .disabled(working || projectCount == 0)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                Toggle("Include raw scan recordings", isOn: $includeSensorData)
            } header: {
                Text("Back Up")
            } footer: {
                Text("Makes one file with every project, photo, plan, price and company detail. When it is ready, choose Save to Files, AirDrop or Mail, and keep it somewhere other than this phone.\n\nRaw scan recordings make the file much bigger. Your plans, measurements and photos are included either way. Recently Deleted projects are not included.")
            }

            Section {
                Button {
                    showFilePicker = true
                } label: {
                    Label("Restore From a Backup", systemImage: "arrow.counterclockwise")
                }
            } header: {
                Text("Restore")
            } footer: {
                Text("Projects already on this phone are never replaced.")
            }
        }
        .navigationTitle("Backup")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if working { BusyOverlay(message: "Backing up…\nKeep the app open.", progress: progress) }
        }
        .navigationBarBackButtonHidden(working)
        .onAppear { projectCount = (try? ProjectStore.shared.projectsToBackUp(context).count) ?? 0 }
        // The outcome is announced once the sheet has gone: an alert raised
        // while it is still closing would be lost.
        .sheet(item: $ready, onDismiss: finishBackup) { backup in
            SaveFileSheet(url: backup.url) { saved in
                savedSomewhere = saved
                ready = nil
            }
        }
        .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [.fieldPlanPackage, .zip]) { result in
            switch result {
            case .success(let url): importer.open(url, context: context)
            case .failure(let error): message = error.localizedDescription
            }
        }
        .alert("Backup", isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private func backUp() {
        working = true
        progress = 0
        // The screen going dark half way would pause the work.
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            defer {
                working = false
                UIApplication.shared.isIdleTimerDisabled = false
            }
            do {
                let result = try await ProjectStore.shared.backUpEverything(
                    includeSensorData: includeSensorData, context: context,
                    progress: { value in Task { @MainActor in progress = value } })
                let backup = ReadyBackup(url: result.url, skipped: result.skipped)
                savedSomewhere = false
                offered = backup
                ready = backup
            } catch {
                message = "The backup was not made. \(error.localizedDescription)"
                AppLog.export.error("Backup failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Only counts as backed up once the file has actually gone somewhere.
    private func finishBackup() {
        guard let backup = offered else { return }
        offered = nil
        try? FileManager.default.removeItem(at: backup.url)
        guard savedSomewhere else {
            message = "The backup was not saved anywhere, so it does not count. Tap Back Up Everything to try again."
            return
        }
        settings.lastBackup = Date()
        if backup.skipped.isEmpty {
            message = "Backup saved. Every project is in it."
        } else {
            message = "Backup saved, but \(backup.skipped.count) file(s) could not be read and are not in it:\n"
                + backup.skipped.prefix(6).joined(separator: "\n")
        }
    }
}

/// What is in a backup, and what to do with it.
struct RestoreBackupSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let backup: PackageImporter.PendingBackup

    @State private var copiesOfExisting = false
    @State private var replaceAppFiles = false
    @State private var working = false
    @State private var progress = 0.0
    @State private var report: ProjectStore.RestoreReport? = nil
    @State private var errorMessage: String? = nil

    var body: some View {
        NavigationStack {
            Form {
                if let report {
                    reportSections(report)
                } else {
                    Section("Backup") {
                        LabeledContent("Made", value: backup.manifest.createdAt.formatted(
                            date: .abbreviated, time: .shortened))
                        LabeledContent("Projects", value: "\(backup.manifest.projects.count)")
                        ForEach(backup.manifest.projects) { Text($0.name) }
                    }
                    Section {
                        Toggle("Also restore prices and company details", isOn: $replaceAppFiles)
                        Toggle("Add copies of projects already here", isOn: $copiesOfExisting)
                    } footer: {
                        Text("Prices and company details on this phone are replaced only if you turn that on. Projects on this phone are never replaced: they are left alone, or you can add the backup's version beside them.")
                    }
                    Section {
                        Button {
                            restore()
                        } label: {
                            Label("Restore", systemImage: "arrow.counterclockwise")
                        }
                        .buttonStyle(BigButtonStyle())
                        .disabled(working)
                    }
                    if let errorMessage {
                        Section { Text(errorMessage).foregroundStyle(.red) }
                    }
                }
            }
            .navigationTitle("Restore Backup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(report == nil ? "Cancel" : "Done") { dismiss() }
                        .disabled(working)
                }
            }
            .overlay {
                if working { BusyOverlay(message: "Restoring…\nKeep the app open.", progress: progress) }
            }
            .interactiveDismissDisabled(working)
            .onAppear {
                // On a new phone there is nothing to replace, so bring
                // everything back without asking.
                let count = (try? context.fetchCount(FetchDescriptor<ProjectRecord>())) ?? 0
                if count == 0 { replaceAppFiles = true }
            }
        }
    }

    @ViewBuilder
    private func reportSections(_ report: ProjectStore.RestoreReport) -> some View {
        Section {
            Label("\(report.restored.count) project(s) restored", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            ForEach(Array(report.restored.enumerated()), id: \.offset) { Text($0.element) }
        }
        if !report.alreadyHere.isEmpty {
            Section("Already on this phone, left alone") {
                ForEach(Array(report.alreadyHere.enumerated()), id: \.offset) { Text($0.element) }
            }
        }
        if !report.failed.isEmpty {
            Section("Could not be restored") {
                ForEach(Array(report.failed.enumerated()), id: \.offset) {
                    Text($0.element).foregroundStyle(.red)
                }
            }
        }
        if !report.damagedFiles.isEmpty {
            Section("Damaged files left out") {
                ForEach(Array(report.damagedFiles.enumerated()), id: \.offset) {
                    Text($0.element).font(.footnote)
                }
            }
        }
    }

    private func restore() {
        working = true
        errorMessage = nil
        Task {
            defer { working = false }
            do {
                report = try await ProjectStore.shared.restoreBackup(
                    backup.url, manifest: backup.manifest, copiesOfExisting: copiesOfExisting,
                    replaceAppFiles: replaceAppFiles, context: context,
                    progress: { progress = $0 })
                PackageImporter.removeInboxCopy(backup.url)
            } catch {
                errorMessage = "The restore stopped: \(error.localizedDescription)"
            }
        }
    }
}

/// The share sheet, reporting whether the file was really sent or saved.
struct SaveFileSheet: UIViewControllerRepresentable {
    let url: URL
    let onFinish: (Bool) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in onFinish(completed) }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

extension UTType {
    /// Declared in Config/JerryFieldPlans-Info.plist, which is what lets Mail
    /// and Files offer this app for the file.
    static let fieldPlanPackage = UTType(exportedAs: "com.jerry.fieldplans.package")
}
