import SwiftUI
import SwiftData
import FieldPlanCore

/// Two questions, one screen: is the visit complete, and will this plan cause
/// trouble later? Nothing here changes the plan.
struct JobCheckScreen: View {
    @Environment(\.modelContext) private var context
    let project: ProjectRecord

    @State private var visit: [VisitItem] = []
    @State private var findings: [JobFinding] = []
    @State private var quality: [QAFinding] = []
    @State private var loaded = false
    @State private var errorMessage: String? = nil

    var body: some View {
        List {
            if loaded {
                Section {
                    ForEach(visit) { item in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle.dashed")
                                .font(.title3)
                                .foregroundStyle(item.isDone ? Color.green : Color.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).font(.body.weight(.medium))
                                Text(item.detail).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(item.title). \(item.isDone ? "Done" : "Not done"). \(item.detail)")
                    }
                } header: {
                    Text("Before You Leave")
                }

                if findings.isEmpty && quality.isEmpty {
                    Section("The Plan") {
                        Label("Nothing on the plan stands out.", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                    }
                }
                ForEach([JobFinding.Level.problem, .check, .note], id: \.self) { level in
                    let these = findings.filter { $0.level == level }
                    if !these.isEmpty {
                        Section(heading(level)) {
                            ForEach(these) { row($0) }
                        }
                    }
                }
                if !quality.isEmpty {
                    Section("Drawing Problems") {
                        ForEach(quality) { finding in
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(finding.code.displayName).font(.body.weight(.medium))
                                    Text(finding.message).font(.subheadline).foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "pencil.and.ruler").foregroundStyle(AppTheme.severityColor(finding.severity))
                            }
                            .swipeActions(allowsFullSwipe: false) {
                                if finding.code == .scanWarning {
                                    Button("Looks Fine") { dismissWarning(finding) }.tint(.green)
                                }
                            }
                        }
                    }
                }
                Section {} footer: {
                    Text("These use common US residential code numbers and what the scan saw. Your city may ask for more, and an inspector has the last word.")
                }
            }
        }
        .navigationTitle("Job Check")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .refreshable { load() }
        .alert("Error", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func heading(_ level: JobFinding.Level) -> String {
        switch level {
        case .problem: return "Likely Problems"
        case .check: return "Check These"
        case .note: return "Good to Know"
        }
    }

    private func row(_ finding: JobFinding) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(finding.title).font(.body.weight(.medium))
                Text(finding.detail).font(.subheadline).foregroundStyle(.secondary)
                if let basis = finding.basis {
                    Text(basis).font(.caption).foregroundStyle(.tertiary)
                }
            }
        } icon: {
            switch finding.level {
            case .problem: Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
            case .check: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .note: Image(systemName: "lightbulb.fill").foregroundStyle(.blue)
            }
        }
    }

    private func load() {
        do {
            let snapshot = try ProjectStore.shared.activeSnapshot(for: project, context: context)
            let levels = snapshot.levels.sorted { $0.storyIndex < $1.storyIndex }
            visit = Self.visitItems(project: project, levels: levels)
            findings = JobCheck.findings(levels: levels, formatter: SettingsStore.shared.formatter)
            quality = levels.contains { !$0.rooms.isEmpty } ? QAEngine.evaluate(snapshot: snapshot) : []
            loaded = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Takes a scan warning off the plan once somebody has looked at it.
    private func dismissWarning(_ finding: QAFinding) {
        do {
            var snapshot = try ProjectStore.shared.activeSnapshot(for: project, context: context)
            for i in snapshot.levels.indices {
                snapshot.levels[i].scanWarnings?.removeAll { $0.id == finding.id }
            }
            try ProjectStore.shared.saveSnapshot(snapshot, projectID: project.id)
            load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    static func visitItems(project: ProjectRecord, levels: [LevelGeometry]) -> [VisitItem] {
        let rooms = levels.flatMap(\.rooms)
        // A photo taken mid-scan knows where it was taken even when nobody
        // said which room it belongs to.
        var photoRooms = Set(project.photos.compactMap(\.roomID))
        for photo in project.photos where photo.roomID == nil {
            if let position = photo.planPosition,
               let room = rooms.first(where: { GeometryOps.polygonContains($0.polygon, position) }) {
                photoRooms.insert(room.id)
            }
        }
        return VisitChecklist.items(
            levels: levels,
            photoRooms: photoRooms,
            measuredRooms: Set(project.measurements.compactMap { $0.model.roomID })
                .union(project.accuracyTests.compactMap(\.roomID)),
            photoCount: project.photos.count,
            unverifiedCritical: project.measurements.filter {
                $0.isCritical && $0.verificationRaw == VerificationStatus.unverified.rawValue
            }.count,
            hasClient: !project.clientName.isEmpty && !(project.clientPhone.isEmpty && project.clientEmail.isEmpty))
    }
}
