import SwiftUI
import SwiftData
import FieldPlanCore

/// How much room each project takes, and a way to get some back. Raw sensor
/// recordings are by far the largest part, and once a plan is finished they
/// are only needed to re-process the scan.
struct StorageScreen: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \ProjectRecord.updatedAt, order: .reverse) private var projects: [ProjectRecord]

    @State private var use: [UUID: ProjectStore.StorageUse] = [:]
    @State private var clearTarget: ProjectRecord? = nil
    @State private var confirmClearOld = false
    @State private var message: String? = nil

    /// Projects nobody has touched for a month.
    private var oldProjects: [ProjectRecord] {
        let cutoff = Date().addingTimeInterval(-30 * 24 * 3600)
        return projects.filter { $0.updatedAt < cutoff && (use[$0.id]?.sensorData ?? 0) > 0 }
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Free on this phone", value: size(DeviceInfoProvider.freeBytes))
                LabeledContent("Raw scan recordings", value: size(use.values.reduce(0) { $0 + $1.sensorData }))
                LabeledContent("Plans, photos and the rest", value: size(use.values.reduce(0) { $0 + $1.everythingElse }))
                Button("Clear Recordings Older Than 30 Days", role: .destructive) { confirmClearOld = true }
                    .disabled(oldProjects.isEmpty)
            } footer: {
                Text("Clearing removes raw sensor recordings and old export files. Plans, measurements, notes and photos stay.")
            }
            Section("Projects") {
                ForEach(projects) { project in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(project.name).lineLimit(1)
                            if let used = use[project.id] {
                                Text("\(size(used.sensorData)) recordings · \(size(used.everythingElse)) other")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("Measuring…").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Clear") { clearTarget = project }
                            .buttonStyle(.bordered)
                            .disabled((use[project.id]?.sensorData ?? 0) == 0)
                    }
                }
            }
            Section {
                Button("Look for Lost Projects") { findLost() }
            } footer: {
                Text("Checks this phone for project files that are missing from the project list, and adds them back.")
            }
        }
        .navigationTitle("Storage")
        .navigationBarTitleDisplayMode(.inline)
        .task { await measure() }
        .confirmationDialog(
            "Clear the raw recordings of “\(clearTarget?.name ?? "")”?",
            isPresented: Binding(get: { clearTarget != nil }, set: { if !$0 { clearTarget = nil } }),
            titleVisibility: .visible, presenting: clearTarget
        ) { project in
            Button("Clear Recordings", role: .destructive) { clear([project]) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The scan can no longer be re-processed. The plan itself is not affected.")
        }
        .confirmationDialog(
            "Clear the raw recordings of \(oldProjects.count) older project(s)?",
            isPresented: $confirmClearOld, titleVisibility: .visible
        ) {
            Button("Clear Recordings", role: .destructive) { clear(oldProjects) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Those scans can no longer be re-processed. The plans themselves are not affected.")
        }
        .alert("Storage", isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func measure() async {
        for project in projects {
            use[project.id] = await ProjectStore.shared.storageUse(projectID: project.id)
        }
    }

    private func clear(_ targets: [ProjectRecord]) {
        var problems: [String] = []
        for project in targets {
            do {
                try ProjectStore.shared.clearSensorData(project: project, context: context)
            } catch {
                problems.append(error.localizedDescription)
            }
        }
        message = problems.isEmpty ? "Done." : problems.joined(separator: "\n")
        Task { await measure() }
    }

    private func findLost() {
        do {
            let report = try ProjectStore.shared.rebuildFromDisk(context)
            var parts: [String] = []
            parts.append(report.recovered.isEmpty
                ? "No lost projects were found."
                : "Found and added back: " + report.recovered.joined(separator: ", "))
            if !report.problems.isEmpty {
                parts.append("Could not be read:\n" + report.problems.prefix(6).joined(separator: "\n"))
            }
            message = parts.joined(separator: "\n\n")
        } catch {
            message = error.localizedDescription
        }
        Task { await measure() }
    }
}
