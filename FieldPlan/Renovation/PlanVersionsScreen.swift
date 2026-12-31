import SwiftUI
import SwiftData
import FieldPlanCore

/// Plan versions (spec §22–§23): the Existing Conditions baseline plus
/// proposed renovation plans duplicated from it. Locking the baseline makes
/// it immutable; renovation edits happen only on duplicates.
struct PlanVersionsScreen: View {
    @Environment(\.modelContext) private var context
    let project: ProjectRecord

    @State private var showDuplicateSheet: SnapshotRecord? = nil
    @State private var duplicateName = ""
    @State private var errorMessage: String? = nil
    @State private var deleteTarget: SnapshotRecord? = nil
    @State private var undo: ProjectStore.ScanUndo? = nil
    @State private var confirmUndo = false

    private var sortedSnapshots: [SnapshotRecord] {
        project.snapshots.sorted { a, b in
            if a.kind != b.kind { return a.kind == .existingConditions }
            return a.createdAt < b.createdAt
        }
    }

    var body: some View {
        List {
            Section {
                ForEach(sortedSnapshots) { record in
                    HStack(spacing: 12) {
                        Image(systemName: record.kind == .existingConditions
                            ? (record.isLocked ? "lock.square.stack.fill" : "square.stack.3d.up.fill")
                            : "square.stack.3d.up.badge.a")
                            .foregroundStyle(record.kind == .existingConditions ? Color.indigo : Color.blue)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.name).font(.headline)
                            HStack(spacing: 6) {
                                Text(record.kind.displayName)
                                if record.isLocked {
                                    Label("Locked", systemImage: "lock.fill")
                                }
                                if record.id == project.activeSnapshotID {
                                    Text("Active")
                                        .fontWeight(.semibold)
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if record.id != project.activeSnapshotID {
                            Button("Use") {
                                attempt {
                                    project.activeSnapshotID = record.id
                                    try ProjectStore.shared.save(project, context)
                                }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if record.kind == .proposed {
                            Button {
                                deleteTarget = record
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .tint(.red)
                        }
                        Button {
                            showDuplicateSheet = record
                            duplicateName = suggestedName(for: record)
                        } label: {
                            Label("Duplicate", systemImage: "plus.square.on.square")
                        }
                        .tint(.blue)
                        if record.kind == .existingConditions {
                            Button {
                                attempt {
                                    try ProjectStore.shared.setLocked(
                                        !record.isLocked, record, project: project, context: context)
                                }
                            } label: {
                                Label(record.isLocked ? "Unlock" : "Lock",
                                      systemImage: record.isLocked ? "lock.open" : "lock")
                            }
                            .tint(.indigo)
                        }
                    }
                }
            } header: {
                Text("Plan Versions")
            } footer: {
                Text("Existing Conditions is the scanned baseline — lock it once the survey is corrected. Duplicate it to design the proposed renovation; mark walls, doors and fixtures as Demolish or New in the plan editor, then view the Demolition and Proposed plans from the Floor Plan screen.")
            }

            Section {
                Button {
                    ensureBaselineAndDuplicate()
                } label: {
                    Label("Create Proposed Plan from Existing", systemImage: "plus.square.on.square.fill")
                }
            }

            if let undo {
                Section {
                    Button {
                        confirmUndo = true
                    } label: {
                        Label(undo.restoresScan == true ? "Put the Last Scan Back" : "Undo the Last Scan",
                              systemImage: undo.restoresScan == true ? "arrow.uturn.forward" : "arrow.uturn.backward")
                    }
                } footer: {
                    Text("Added \(undo.roomCount) room(s) to Existing Conditions. Changes made to that plan since \(undo.savedAt.formatted(date: .abbreviated, time: .shortened)) go with it, and you can switch back again.")
                }
            }
        }
        .navigationTitle("Plan Versions")
        .onAppear {
            // Ensure the baseline exists even before any scan.
            attempt { _ = try ProjectStore.shared.existingConditions(for: project, context: context) }
            undo = ProjectStore.shared.lastScanUndo(for: project.id)
        }
        .confirmationDialog(
            "Delete “\(deleteTarget?.name ?? "")”?",
            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible, presenting: deleteTarget
        ) { record in
            Button("Delete Plan", role: .destructive) { delete(record) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This plan version is removed for good. Other versions are not affected.")
        }
        .confirmationDialog(
            undo?.restoresScan == true ? "Put the last scan back?" : "Undo the last scan?",
            isPresented: $confirmUndo, titleVisibility: .visible
        ) {
            Button(undo?.restoresScan == true ? "Put It Back" : "Undo Scan", role: .destructive) {
                attempt { try ProjectStore.shared.undoLastScan(project: project, context: context) }
                undo = ProjectStore.shared.lastScanUndo(for: project.id)
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Error", isPresented: .constant(errorMessage != nil)) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .sheet(item: $showDuplicateSheet) { source in
            NavigationStack {
                Form {
                    TextField("New plan name", text: $duplicateName)
                    Button("Duplicate") {
                        duplicate(source, name: duplicateName)
                        showDuplicateSheet = nil
                    }
                    .disabled(duplicateName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .navigationTitle("Duplicate Plan")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showDuplicateSheet = nil }
                    }
                }
            }
            .presentationDetents([.height(220)])
        }
    }

    private func suggestedName(for record: SnapshotRecord) -> String {
        let proposedCount = project.snapshots.filter { $0.kind == .proposed }.count
        return proposedCount == 0 ? "Proposed Plan" : "Proposed Plan \(proposedCount + 1)"
    }

    private func ensureBaselineAndDuplicate() {
        do {
            _ = try ProjectStore.shared.existingConditions(for: project, context: context)
            if let baseline = project.snapshots.first(where: { $0.kind == .existingConditions }) {
                showDuplicateSheet = baseline
                duplicateName = suggestedName(for: baseline)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func duplicate(_ record: SnapshotRecord, name: String) {
        do {
            let source = try ProjectStore.shared.loadSnapshot(projectID: project.id, snapshotID: record.id)
            let copy = try ProjectStore.shared.duplicateSnapshot(
                source, named: name, project: project, context: context)
            project.activeSnapshotID = copy.id
            project.updatedAt = Date()
            try ProjectStore.shared.save(project, context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func delete(_ record: SnapshotRecord) {
        let id = record.id
        attempt {
            if project.activeSnapshotID == id {
                project.activeSnapshotID = project.snapshots.first { $0.kind == .existingConditions }?.id
            }
            context.delete(record)
            // The file goes last: a save that fails must not leave a plan in
            // the list with nothing behind it.
            try ProjectStore.shared.save(project, context)
            ProjectStore.shared.deleteSnapshotFile(projectID: project.id, snapshotID: id)
        }
    }

    private func attempt(_ work: () throws -> Void) {
        do {
            try work()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
