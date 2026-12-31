import SwiftUI
import SwiftData
import FieldPlanCore

/// Places the list can go other than a project's own page.
private enum ListDestination: Hashable {
    case scan(projectID: UUID)
    case backup
}

/// Project dashboard: search, filter, sort, create, duplicate, archive,
/// delete, resume last inspection (spec §5).
struct ProjectListView: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var importer: PackageImporter
    @ObservedObject private var settings = SettingsStore.shared
    @Query(sort: \ProjectRecord.updatedAt, order: .reverse) private var allProjects: [ProjectRecord]

    @State private var searchText = ""
    @State private var statusFilter: ProjectStatus? = nil
    @State private var showArchived = false
    @State private var sortMode: SortMode = .updated
    @State private var showNewProject = false
    @State private var showImporter = false
    @State private var errorMessage: String? = nil
    @State private var path = NavigationPath()
    @State private var deleteTarget: ProjectRecord? = nil
    @State private var showDeleted = false
    @State private var busyMessage: String? = nil

    enum SortMode: String, CaseIterable {
        case updated = "Recent"
        case created = "Created"
        case name = "Name"
        case inspection = "Inspection Date"
    }

    /// Everything except Recently Deleted.
    private var liveProjects: [ProjectRecord] {
        allProjects.filter { $0.deletedAt == nil }
    }

    private var deletedCount: Int { allProjects.count - liveProjects.count }

    private var filtered: [ProjectRecord] {
        var projects = liveProjects.filter { $0.isArchived == showArchived }
        if let statusFilter {
            projects = projects.filter { $0.status == statusFilter }
        }
        if !searchText.isEmpty {
            let q = searchText.lowercased()
            projects = projects.filter {
                $0.name.lowercased().contains(q)
                    || $0.clientName.lowercased().contains(q)
                    || $0.address.lowercased().contains(q)
            }
        }
        switch sortMode {
        case .updated: return projects.sorted { $0.updatedAt > $1.updatedAt }
        case .created: return projects.sorted { $0.createdAt > $1.createdAt }
        case .name: return projects.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .inspection:
            return projects.sorted {
                ($0.inspectionDate ?? .distantPast) > ($1.inspectionDate ?? .distantPast)
            }
        }
    }

    private var lastOpened: ProjectRecord? {
        liveProjects
            .filter { !$0.isArchived && $0.lastOpenedAt != nil }
            .max { ($0.lastOpenedAt ?? .distantPast) < ($1.lastOpenedAt ?? .distantPast) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if !showArchived {
                    Section {
                        Button {
                            showNewProject = true
                        } label: {
                            Label("New Project", systemImage: "plus.circle.fill")
                        }
                        .buttonStyle(BigButtonStyle())
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
                        .listRowBackground(Color.clear)

                        if let last = lastOpened {
                            Button {
                                path.append(last.id)
                            } label: {
                                Label("Resume: \(last.name)", systemImage: "arrow.uturn.forward.circle.fill")
                            }
                            .buttonStyle(BigButtonStyle(prominent: false))
                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                            .listRowBackground(Color.clear)
                        }
                    }
                }

                if !showArchived, !liveProjects.isEmpty, settings.shouldRemindAboutBackup {
                    backupReminder
                }

                Section(showArchived ? "Archived Projects" : "Projects") {
                    if filtered.isEmpty {
                        ContentUnavailableView(
                            showArchived ? "No Archived Projects" : "No Projects Yet",
                            systemImage: "folder.badge.plus",
                            description: Text(showArchived
                                ? "Archived projects appear here."
                                : "Tap New Project to start an inspection, or load the sample project from Settings."))
                    }
                    ForEach(filtered) { project in
                        row(project)
                    }
                }
            }
            .navigationTitle(AppInfo.appName)
            .navigationDestination(for: UUID.self) { id in
                if let project = liveProjects.first(where: { $0.id == id }) {
                    ProjectDetailView(project: project)
                } else {
                    ContentUnavailableView("Project Not Found", systemImage: "questionmark.folder")
                }
            }
            .navigationDestination(for: ListDestination.self) { destination in
                switch destination {
                case .scan(let id):
                    if let project = liveProjects.first(where: { $0.id == id }) {
                        ScanFlowView(project: project)
                    } else {
                        ContentUnavailableView("Project Not Found", systemImage: "questionmark.folder")
                    }
                case .backup:
                    BackupScreen()
                }
            }
            .searchable(text: $searchText, prompt: "Search name, client, address")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    filterMenu
                }
            }
            .sheet(isPresented: $showNewProject) {
                ProjectFormView { project, startScanning in
                    // Straight to where the work is: the scanner if that was
                    // the button tapped, otherwise the new project.
                    path = NavigationPath()
                    path.append(project.id)
                    if startScanning { path.append(ListDestination.scan(projectID: project.id)) }
                }
            }
            .sheet(isPresented: $showDeleted) { RecentlyDeletedView() }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.fieldPlanPackage, .zip]
            ) { result in
                switch result {
                case .success(let url): importer.open(url, context: context)
                case .failure(let error): errorMessage = error.localizedDescription
                }
            }
            .confirmationDialog(
                "Delete “\(deleteTarget?.name ?? "")”?",
                isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
                titleVisibility: .visible, presenting: deleteTarget
            ) { project in
                Button("Delete Project", role: .destructive) { delete(project) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("It stays in Recently Deleted for 30 days, so you can still bring it back.")
            }
            .alert("Error", isPresented: .constant(errorMessage != nil)) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
            .overlay {
                if let busyMessage { BusyOverlay(message: busyMessage) }
            }
        }
    }

    private var filterMenu: some View {
        Menu {
            Picker("Sort", selection: $sortMode) {
                ForEach(SortMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Divider()
            Picker("Status", selection: $statusFilter) {
                Text("All Statuses").tag(ProjectStatus?.none)
                ForEach(ProjectStatus.allCases, id: \.self) { status in
                    Text(status.displayName).tag(ProjectStatus?.some(status))
                }
            }
            Divider()
            Toggle("Show Archived", isOn: $showArchived)
            Button {
                showImporter = true
            } label: {
                Label("Open a Project File…", systemImage: "square.and.arrow.down")
            }
            Button {
                showDeleted = true
            } label: {
                Label("Recently Deleted (\(deletedCount))", systemImage: "trash")
            }
        } label: {
            Label("Filter & Sort", systemImage: "line.3.horizontal.decrease.circle")
        }
    }

    private func row(_ project: ProjectRecord) -> some View {
        NavigationLink(value: project.id) {
            ProjectRow(project: project)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            // Red by tint, not by role: a destructive role slides the row
            // away at once, before the question has been answered.
            Button {
                deleteTarget = project
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .tint(.red)
            Button {
                toggleArchive(project)
            } label: {
                Label(project.isArchived ? "Unarchive" : "Archive",
                      systemImage: "archivebox")
            }
            .tint(.indigo)
        }
        .contextMenu {
            Button {
                duplicate(project)
            } label: {
                Label("Duplicate", systemImage: "plus.square.on.square")
            }
            Button {
                toggleArchive(project)
            } label: {
                Label(project.isArchived ? "Unarchive" : "Archive",
                      systemImage: "archivebox")
            }
            Button(role: .destructive) {
                deleteTarget = project
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private var backupReminder: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Label(settings.lastBackup.map {
                    "Last backup: \($0.formatted(date: .abbreviated, time: .omitted))"
                } ?? "Your projects are only on this phone", systemImage: "externaldrive.badge.exclamationmark")
                    .font(.subheadline.weight(.semibold))
                Text("If the phone is lost or the app is deleted, they are gone. A backup takes a minute.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Back Up Now") { path.append(ListDestination.backup) }
                        .buttonStyle(.borderedProminent)
                    Button("Not Now") { settings.snoozeBackupReminder() }
                        .buttonStyle(.bordered)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func delete(_ project: ProjectRecord) {
        do {
            try ProjectStore.shared.moveToRecentlyDeleted(project, context: context)
        } catch {
            errorMessage = "The project was not deleted: \(error.localizedDescription)"
        }
    }

    private func toggleArchive(_ project: ProjectRecord) {
        project.isArchived.toggle()
        do {
            try ProjectStore.shared.save(project, context)
        } catch {
            errorMessage = "Save failed: \(error.localizedDescription)"
            AppLog.store.error("Save failed: \(error.localizedDescription)")
        }
    }

    private func duplicate(_ project: ProjectRecord) {
        guard busyMessage == nil else { return }
        busyMessage = "Copying project…"
        Task {
            defer { busyMessage = nil }
            do {
                _ = try await ProjectStore.shared.duplicateProject(project, context: context)
            } catch {
                errorMessage = "The project was not copied: \(error.localizedDescription)"
                AppLog.store.error("Duplicate failed: \(error.localizedDescription)")
            }
        }
    }
}

/// Deleted projects, kept for 30 days.
struct RecentlyDeletedView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \ProjectRecord.updatedAt, order: .reverse) private var allProjects: [ProjectRecord]

    @State private var deleteTarget: ProjectRecord? = nil
    @State private var errorMessage: String? = nil

    private var deleted: [ProjectRecord] {
        allProjects
            .filter { $0.deletedAt != nil }
            .sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
    }

    var body: some View {
        NavigationStack {
            List {
                if deleted.isEmpty {
                    ContentUnavailableView("Nothing Here", systemImage: "trash",
                                           description: Text("Deleted projects stay here for 30 days."))
                }
                ForEach(deleted) { project in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(project.name).font(.headline)
                        Text(daysLeft(project))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            Button("Bring Back") { restore(project) }
                                .buttonStyle(.borderedProminent)
                            Button("Delete Now", role: .destructive) { deleteTarget = project }
                                .buttonStyle(.bordered)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("Recently Deleted")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog(
                "Delete “\(deleteTarget?.name ?? "")” for good?",
                isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
                titleVisibility: .visible, presenting: deleteTarget
            ) { project in
                Button("Delete For Good", role: .destructive) { deleteForever(project) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Its plans, photos and scans are removed from this phone. This cannot be undone.")
            }
            .alert("Error", isPresented: .constant(errorMessage != nil)) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func daysLeft(_ project: ProjectRecord) -> String {
        let end = (project.deletedAt ?? Date()).addingTimeInterval(ProjectStore.deletedProjectLifetime)
        let days = max(0, Int((end.timeIntervalSinceNow / 86_400).rounded(.up)))
        return days == 1 ? "1 day left" : "\(days) days left"
    }

    private func restore(_ project: ProjectRecord) {
        do {
            try ProjectStore.shared.restoreDeleted(project, context: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func deleteForever(_ project: ProjectRecord) {
        do {
            try ProjectStore.shared.deleteForever(project, context: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct ProjectRow: View {
    let project: ProjectRecord

    var body: some View {
        HStack(spacing: 12) {
            CoverThumb(project: project)
            VStack(alignment: .leading, spacing: 3) {
                Text(project.name)
                    .font(.headline)
                    .lineLimit(1)
                if !project.clientName.isEmpty || !project.address.isEmpty {
                    Text([project.clientName, project.address].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    Text(project.status.displayName)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(AppTheme.statusColor(project.status).opacity(0.18)))
                        .foregroundStyle(AppTheme.statusColor(project.status))
                    Text(project.jobType.displayName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

private struct CoverThumb: View {
    let project: ProjectRecord

    var body: some View {
        Group {
            if let coverID = project.coverPhotoID,
               let record = project.photos.first(where: { $0.id == coverID }),
               let image = ProjectStore.shared.loadImage(record, projectID: project.id, thumbnail: true) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "house.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 52, height: 52)
        .background(Color(.tertiarySystemFill))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

/// Create/edit project form (spec §5, §6).
struct ProjectFormView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    var existing: ProjectRecord? = nil
    /// Called with a newly created project, and whether to start scanning.
    var onCreated: ((ProjectRecord, Bool) -> Void)? = nil

    init(existing: ProjectRecord? = nil, onCreated: ((ProjectRecord, Bool) -> Void)? = nil) {
        self.existing = existing
        self.onCreated = onCreated
    }

    @State private var name = ""
    @State private var clientName = ""
    @State private var address = ""
    @State private var unit = ""
    @State private var jobType: JobType = .fullApartment
    @State private var status: ProjectStatus = .lead
    @State private var hasInspectionDate = true
    @State private var inspectionDate = Date()
    @State private var clientPhone = ""
    @State private var clientEmail = ""
    @State private var notes = ""
    @StateObject private var addressService = LocationAddressService()
    @State private var addressError: String? = nil
    @State private var addressNote: String? = nil
    @State private var saveError: String? = nil
    @State private var loaded = false

    /// A project always gets a name, typed or not: the street it is on, or
    /// failing that the date.
    private var finalName: String {
        let typed = name.trimmingCharacters(in: .whitespaces)
        if !typed.isEmpty { return typed }
        let street = address.components(separatedBy: ",").first?.trimmingCharacters(in: .whitespaces) ?? ""
        return street.isEmpty ? "Project \(Date().formatted(date: .abbreviated, time: .omitted))" : street
    }

    var body: some View {
        NavigationStack {
            Form {
                if existing == nil {
                    Section {
                        Button {
                            save(startScanning: true)
                        } label: {
                            Label("Start Scanning", systemImage: "camera.metering.matrix")
                        }
                        .buttonStyle(BigButtonStyle())
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    } footer: {
                        Text("Everything below is optional and can be filled in later.")
                    }
                }
                Section("Project") {
                    TextField(existing == nil ? finalName : "Project name", text: $name)
                        .textInputAutocapitalization(.words)
                    Picker("Job type", selection: $jobType) {
                        ForEach(JobType.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    Picker("Status", selection: $status) {
                        ForEach(ProjectStatus.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    Toggle("Inspection date", isOn: $hasInspectionDate)
                    if hasInspectionDate {
                        DatePicker("Date", selection: $inspectionDate, displayedComponents: .date)
                    }
                }
                Section("Property") {
                    TextField("Address", text: $address)
                        .textContentType(.fullStreetAddress)
                    Button {
                        findAddress(automatic: false)
                    } label: {
                        if addressService.isWorking {
                            HStack {
                                ProgressView()
                                Text("Finding address…")
                            }
                        } else {
                            Label("Use Current Address", systemImage: "location.fill")
                        }
                    }
                    .disabled(addressService.isWorking)
                    if let addressNote {
                        Text(addressNote)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    TextField("Apartment / unit", text: $unit)
                }
                Section("Client") {
                    TextField("Client name", text: $clientName)
                        .textContentType(.name)
                    TextField("Phone (optional)", text: $clientPhone)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                    TextField("Email (optional)", text: $clientEmail)
                        .keyboardType(.emailAddress)
                        .textContentType(.emailAddress)
                        .textInputAutocapitalization(.never)
                }
                Section("Notes") {
                    TextField("Project notes", text: $notes, axis: .vertical)
                        .lineLimit(3...8)
                }
            }
            .navigationTitle(existing == nil ? "New Project" : "Edit Project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(startScanning: false) }
                }
            }
            .onAppear(perform: load)
            .alert("Address Lookup", isPresented: .constant(addressError != nil)) {
                Button("OK") { addressError = nil }
            } message: {
                Text(addressError ?? "")
            }
            .alert("Not Saved", isPresented: .constant(saveError != nil)) {
                Button("OK") { saveError = nil }
            } message: {
                Text(saveError ?? "")
            }
        }
    }

    /// `automatic` is the lookup made on opening a new project. The person
    /// did not ask for it, so a failure is a quiet line rather than an alert,
    /// and it never replaces something already typed.
    private func findAddress(automatic: Bool) {
        addressNote = nil
        addressService.requestAddress { result in
            switch result {
            case .success(let found):
                if automatic, !address.isEmpty { return }
                address = found
            case .failure(let error):
                if automatic {
                    addressNote = "The address could not be found from here. Type it in, or leave it for later."
                } else {
                    addressError = error.localizedDescription
                }
            }
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let existing else {
            findAddress(automatic: true)
            return
        }
        name = existing.name
        clientName = existing.clientName
        address = existing.address
        unit = existing.unit
        jobType = existing.jobType
        status = existing.status
        hasInspectionDate = existing.inspectionDate != nil
        inspectionDate = existing.inspectionDate ?? Date()
        clientPhone = existing.clientPhone
        clientEmail = existing.clientEmail
        notes = existing.notes
    }

    private func save(startScanning: Bool) {
        var created: ProjectRecord? = nil
        let project: ProjectRecord
        if let existing {
            project = existing
            project.name = finalName
            project.clientName = clientName
            project.address = address
            project.unit = unit
            project.jobType = jobType
            project.status = status
            project.inspectionDate = hasInspectionDate ? inspectionDate : nil
            project.clientPhone = clientPhone
            project.clientEmail = clientEmail
            project.notes = notes
            project.updatedAt = Date()
        } else {
            project = ProjectRecord(
                name: finalName, clientName: clientName, address: address, unit: unit,
                jobType: jobType, status: status,
                inspectionDate: hasInspectionDate ? inspectionDate : nil,
                clientPhone: clientPhone, clientEmail: clientEmail, notes: notes)
            context.insert(project)
            created = project
        }
        do {
            try ProjectStore.shared.save(project, context)
        } catch {
            // Stay on the form with everything still typed in.
            if let created { context.delete(created) }
            saveError = "\(error.localizedDescription) What you typed is still here — try again."
            AppLog.store.error("Project save failed: \(error.localizedDescription)")
            return
        }
        dismiss()
        if let created { onCreated?(created, startScanning) }
    }
}
