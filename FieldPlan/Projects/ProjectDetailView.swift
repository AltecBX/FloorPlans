import SwiftUI
import SwiftData
import UIKit
import FieldPlanCore

/// The job on one page: what it looks like, the one thing to do next, and
/// everything else in the order a job runs — measure, plan, price, share.
struct ProjectDetailView: View {
    @Environment(\.modelContext) private var context
    @Bindable var project: ProjectRecord

    @State private var showEdit = false
    @State private var showJobsite = false
    @State private var facts = JobFacts()
    @State private var loadError: String? = nil

    /// Read once when the page appears, not on every redraw.
    struct JobFacts {
        var loaded = false
        var levels: [LevelGeometry] = []
        var planName = ""
        var stats = ProjectSummaryStats()
        var preview: UIImage? = nil
        var visitLeft = 0
        var problems = 0
        var estimateStarted = false
        var estimateTotal = 0.0
        var pricesMissing = 0
        var proposedAt: Date? = nil
        /// Rooms saved from a scan that never finished.
        var unfinishedRooms = 0

        var hasRooms: Bool { levels.contains { !$0.rooms.isEmpty } }
    }

    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                header
                if facts.loaded { nextStep }
                if facts.hasRooms { planCard }
                group("Measure") {
                    tile("Scan", "camera.metering.matrix") { ScanFlowView(project: project) }
                    tile("Photos", "photo.on.rectangle", badge: count(project.photos.count)) { PhotosScreen(project: project) }
                    tile("Notes", "note.text", badge: count(project.noteRecords.count)) { NotesScreen(project: project) }
                    tile("Measurements", "ruler", badge: count(project.measurements.count)) { MeasurementsScreen(project: project) }
                    tile("Job Check", "checklist", badge: facts.problems > 0 ? "\(facts.problems) to look at" : nil,
                         tint: facts.problems > 0 ? .orange : .accentColor) { JobCheckScreen(project: project) }
                    Button { showJobsite = true } label: {
                        ActionTile(title: "Big Buttons", systemImage: "hammer.fill", tint: .orange)
                    }
                    .foregroundStyle(.primary)
                    .accessibilityLabel("Jobsite mode with big buttons")
                }
                group("Plan") {
                    tile("Floor Plan", "square.grid.3x3.topleft.filled") { FloorPlanScreen(project: project) }
                    tile("3D View", "cube.transparent") { ThreeDViewerScreen(project: project) }
                    tile("Before & After", "square.stack.3d.up", badge: project.snapshots.count > 1 ? "\(project.snapshots.count) plans" : nil) {
                        PlanVersionsScreen(project: project)
                    }
                    tile("Floors & Rooms", "square.3.layers.3d", badge: count(facts.stats.totalRooms)) { LevelsManagerView(project: project) }
                }
                group("Price") {
                    tile("Estimate", "dollarsign.circle.fill",
                         badge: facts.estimateTotal > 0 ? Money.string(facts.estimateTotal, cents: false) : nil, tint: .green) {
                        EstimateScreen(project: project)
                    }
                    tile("Quantities", "sum", badge: count(project.takeoffItems.count)) { TakeoffScreen(project: project) }
                }
                group("Share") {
                    tile("Report", "doc.richtext") { ReportScreen(project: project) }
                    tile("Export Files", "square.and.arrow.up") { ExportScreen(project: project) }
                }
                group("Accuracy") {
                    tile("Tape Tests", "checkmark.seal", badge: count(project.accuracyTests.count)) { AccuracyScreen(project: project) }
                    tile("Scan Testing", "scope", badge: SettingsStore.shared.fieldValidationMode ? "ON" : nil,
                         tint: SettingsStore.shared.fieldValidationMode ? .orange : .accentColor) { ValidationScreen(project: project) }
                }
                if facts.hasRooms { summarySection }
            }
            .padding(.vertical)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(project.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") { showEdit = true }
            }
        }
        .sheet(isPresented: $showEdit) { ProjectFormView(existing: project) }
        .fullScreenCover(isPresented: $showJobsite, onDismiss: refresh) { JobsiteView(project: project) }
        .alert("Error", isPresented: Binding(get: { loadError != nil }, set: { if !$0 { loadError = nil } })) {
            Button("OK") {}
        } message: {
            Text(loadError ?? "")
        }
        .onAppear {
            project.lastOpenedAt = Date()
            try? context.save()
            refresh()
        }
    }

    // MARK: Pieces

    private func count(_ n: Int) -> String? { n > 0 ? "\(n)" : nil }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: columns, spacing: 10, content: content)
        }
        .padding(.horizontal)
    }

    private func tile<Destination: View>(
        _ title: String, _ image: String, badge: String? = nil, tint: Color = .accentColor,
        @ViewBuilder to destination: @escaping () -> Destination
    ) -> some View {
        NavigationLink(destination: destination) {
            ActionTile(title: title, systemImage: image, badge: badge, tint: tint)
        }
        .foregroundStyle(.primary)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    if !project.clientName.isEmpty {
                        Text(project.clientName).font(.title3.weight(.semibold))
                    }
                    let address = [project.address, project.unit].filter { !$0.isEmpty }.joined(separator: ", ")
                    if !address.isEmpty {
                        Text(address)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                statusMenu
            }
            HStack(spacing: 10) {
                if let url = link("tel:", project.clientPhone.filter { $0.isNumber || $0 == "+" }) {
                    contactButton("Call", "phone.fill", url)
                    if let sms = link("sms:", project.clientPhone.filter { $0.isNumber || $0 == "+" }) {
                        contactButton("Text", "message.fill", sms)
                    }
                }
                if let url = link("mailto:", project.clientEmail) { contactButton("Email", "envelope.fill", url) }
                if !project.address.isEmpty,
                   let query = project.address.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
                   let url = URL(string: "maps://?daddr=\(query)") {
                    contactButton("Drive", "car.fill", url)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
    }

    private func link(_ scheme: String, _ value: String) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : URL(string: scheme + trimmed)
    }

    private func contactButton(_ title: String, _ image: String, _ url: URL) -> some View {
        Link(destination: url) {
            Label(title, systemImage: image)
                .font(.subheadline.weight(.medium))
                .labelStyle(.titleAndIcon)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.12)))
        }
    }

    private var statusMenu: some View {
        Menu {
            ForEach(ProjectStatus.allCases, id: \.self) { status in
                Button(status.displayName) {
                    project.status = status
                    project.updatedAt = Date()
                    do { try ProjectStore.shared.save(project, context) } catch { loadError = error.localizedDescription }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(project.status.displayName)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Capsule().fill(AppTheme.statusColor(project.status).opacity(0.18)))
            .foregroundStyle(AppTheme.statusColor(project.status))
        }
        .accessibilityLabel("Job status: \(project.status.displayName)")
    }

    // MARK: What to do next

    /// One suggestion, worked out from where the job really is.
    @ViewBuilder
    private var nextStep: some View {
        if facts.unfinishedRooms > 0 {
            nextCard("Finish your scan", "\(facts.unfinishedRooms) room\(facts.unfinishedRooms == 1 ? " is" : "s are") saved and waiting to go on the plan.",
                     "arrow.clockwise.circle.fill") {
                ScanFlowView(project: project, finishUnfinished: true)
            }
        } else if !facts.hasRooms {
            nextCard("Scan the property", "Walk each room with the phone. The plan draws itself.", "camera.metering.matrix") {
                ScanFlowView(project: project)
            }
        } else if project.status == .lead && facts.visitLeft > 0 {
            nextCard("Before you leave", "\(facts.visitLeft) thing\(facts.visitLeft == 1 ? "" : "s") left to check on site.", "checklist") {
                JobCheckScreen(project: project)
            }
        } else if !facts.estimateStarted {
            nextCard("Price this job", "Quantities come straight from your plan.", "dollarsign.circle.fill") {
                EstimateScreen(project: project)
            }
        } else if facts.pricesMissing > 0 {
            nextCard("Finish your prices", "\(facts.pricesMissing) still missing.", "dollarsign.circle.fill") {
                EstimateScreen(project: project)
            }
        } else if facts.proposedAt == nil {
            nextCard("Make the proposal", "Your total is \(Money.string(facts.estimateTotal)).", "signature") {
                EstimateScreen(project: project)
            }
        }
    }

    private func nextCard<Destination: View>(
        _ title: String, _ detail: String, _ image: String, @ViewBuilder to destination: @escaping () -> Destination
    ) -> some View {
        NavigationLink(destination: destination) {
            HStack(spacing: 16) {
                Image(systemName: image).font(.title)
                VStack(alignment: .leading, spacing: 2) {
                    Text("NEXT").font(.caption2.weight(.bold)).opacity(0.8)
                    Text(title).font(.title3.weight(.bold))
                    Text(detail).font(.subheadline).opacity(0.9).multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.headline).opacity(0.8)
            }
            .padding(18)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 18).fill(Color.accentColor.gradient))
            .foregroundStyle(.white)
        }
        .padding(.horizontal)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Suggested next step")
    }

    private var planCard: some View {
        NavigationLink {
            FloorPlanScreen(project: project)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                if let preview = facts.preview {
                    Image(uiImage: preview)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 220)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white))
                }
                HStack {
                    Text(facts.planName).font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("\(facts.stats.totalRooms) rooms · \(SettingsStore.shared.formatter.sheetArea(facts.stats.totalFloorArea))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: AppTheme.corner).fill(Color(.secondarySystemGroupedBackground)))
        }
        .foregroundStyle(.primary)
        .padding(.horizontal)
        .accessibilityLabel("Floor plan, \(facts.planName)")
    }

    private var summarySection: some View {
        let formatter = SettingsStore.shared.formatter
        return VStack(alignment: .leading, spacing: 8) {
            Text("At a Glance").font(.headline)
            StatRow(label: "Floor area", value: formatter.area(facts.stats.totalFloorArea))
            StatRow(label: "Walls to paint", value: formatter.area(facts.stats.totalNetWallArea))
            StatRow(label: "Ceilings", value: formatter.area(facts.stats.totalCeilingArea))
            StatRow(label: "Baseboard", value: formatter.linearFeet(facts.stats.totalBaseboardLength))
            StatRow(label: "Doors / Windows", value: "\(facts.stats.totalDoors) / \(facts.stats.totalWindows)")
        }
        .padding()
        .background(RoundedRectangle(cornerRadius: AppTheme.corner).fill(Color(.secondarySystemGroupedBackground)))
        .padding(.horizontal)
    }

    // MARK: Loading

    private func refresh() {
        do {
            let snapshot = try ProjectStore.shared.activeSnapshot(for: project, context: context)
            var new = JobFacts()
            new.levels = snapshot.levels.sorted { $0.storyIndex < $1.storyIndex }
            new.planName = snapshot.name
            new.stats = ProjectSummaryStats.compute(levels: new.levels)
            new.visitLeft = JobCheckScreen.visitItems(project: project, levels: new.levels).filter { !$0.isDone }.count
            new.problems = JobCheck.findings(levels: new.levels).filter { $0.level == .problem }.count
                + (new.hasRooms ? QAEngine.evaluate(snapshot: snapshot).filter { $0.severity == .fail }.count : 0)

            new.unfinishedRooms = ScanCheckpointStore.shared.unfinished(for: project.id)?.roomCount ?? 0
            let document = EstimateStore.shared.document(for: project.id)
            new.estimateStarted = document.isStarted
            new.proposedAt = document.proposedAt
            if document.isStarted {
                let estimate = Estimator.compute(document, levels: new.levels, book: EstimateStore.shared.book)
                new.estimateTotal = estimate.total
                new.pricesMissing = estimate.unpriced.count
            }
            if let level = new.levels.first(where: { !$0.rooms.isEmpty }) {
                var options = PlanGenerator.Options()
                options.formatter = SettingsStore.shared.formatter
                options.showDimensions = false
                options.showScaleBar = false
                new.preview = PlanImageRenderer.image(for: PlanGenerator.scene(for: level, options: options), maxDimension: 1000)
            }
            new.loaded = true
            facts = new
        } catch {
            loadError = error.localizedDescription
            AppLog.store.error("Project page failed: \(error.localizedDescription)")
        }
    }
}

/// Level management (spec §7): add, rename, reorder, delete levels of the
/// active snapshot.
struct LevelsManagerView: View {
    @Environment(\.modelContext) private var context
    let project: ProjectRecord

    @State private var snapshot: PlanSnapshot? = nil
    @State private var newLevelName = ""
    @State private var errorMessage: String? = nil
    @State private var notice: String? = nil
    @State private var levelToDelete: LevelGeometry? = nil

    static let suggestedNames = [
        "Basement", "Cellar", "First Floor", "Second Floor", "Third Floor",
        "Penthouse", "Garage", "Exterior",
    ]

    var body: some View {
        List {
            if let snapshot {
                Section("Levels — \(snapshot.name)") {
                    ForEach(snapshot.levels.sorted(by: { $0.storyIndex < $1.storyIndex })) { level in
                        NavigationLink {
                            RoomListView(project: project, snapshotID: snapshot.id, levelID: level.id)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(level.name).font(.headline)
                                Text("\(level.rooms.count) rooms · \(level.walls.count) walls")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let height = relativeFloorHeight(of: level, in: snapshot) {
                                    Text(height)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .swipeActions(allowsFullSwipe: false) {
                            if snapshot.levels.count > 1 {
                                // Red, not `.destructive`: that role takes the
                                // row away before the question is answered.
                                Button {
                                    levelToDelete = level
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                .tint(.red)
                            }
                        }
                        .swipeActions(edge: .leading) {
                            if levelBelow(level, in: snapshot) != nil {
                                Button {
                                    alignToLevelBelow(level)
                                } label: {
                                    Label("Align Below", systemImage: "square.stack.3d.up")
                                }
                                .tint(.blue)
                            }
                        }
                        .contextMenu {
                            if let below = levelBelow(level, in: snapshot) {
                                Button {
                                    alignToLevelBelow(level)
                                } label: {
                                    Label("Align Over \(below.name)", systemImage: "square.stack.3d.up")
                                }
                            }
                        }
                    }
                }
                Section("Add Level") {
                    Picker("Name", selection: $newLevelName) {
                        Text("Choose…").tag("")
                        ForEach(Self.suggestedNames, id: \.self) { Text($0).tag($0) }
                    }
                    TextField("Custom name", text: $newLevelName)
                    Button {
                        addLevel()
                    } label: {
                        Label("Add Level", systemImage: "plus")
                    }
                    .disabled(newLevelName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .navigationTitle("Levels")
        .onAppear(perform: load)
        .alert("Error", isPresented: .constant(errorMessage != nil)) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .confirmationDialog(
            "Delete \(levelToDelete?.name ?? "this floor")?",
            isPresented: Binding(get: { levelToDelete != nil }, set: { if !$0 { levelToDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete Floor", role: .destructive) {
                if let level = levelToDelete { deleteLevel(level) }
                levelToDelete = nil
            }
            Button("Cancel", role: .cancel) { levelToDelete = nil }
        } message: {
            Text("Its \(levelToDelete?.rooms.count ?? 0) rooms, walls and doors come off this plan. This cannot be undone.")
        }
        .alert("Levels Aligned", isPresented: .constant(notice != nil)) {
            Button("OK") { notice = nil }
        } message: {
            Text(notice ?? "")
        }
    }

    private func load() {
        do {
            snapshot = try ProjectStore.shared.activeSnapshot(for: project, context: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// "Floor 9' 10" above the lowest scanned floor" — only meaningful once
    /// two levels carry scanned floor heights.
    private func relativeFloorHeight(of level: LevelGeometry, in snapshot: PlanSnapshot) -> String? {
        let measured = snapshot.levels.compactMap(\.elevation)
        guard measured.count > 1, let elevation = level.elevation, let lowest = measured.min() else { return nil }
        let formatter = SettingsStore.shared.formatter
        if elevation - lowest < 0.05 { return "Lowest scanned floor" }
        return "Floor \(formatter.length(elevation - lowest)) above the lowest scanned floor"
    }

    /// The nearest level under this one by story index.
    private func levelBelow(_ level: LevelGeometry, in snapshot: PlanSnapshot) -> LevelGeometry? {
        snapshot.levels
            .filter { $0.storyIndex < level.storyIndex }
            .max { $0.storyIndex < $1.storyIndex }
    }

    /// Slides a level over the one below it: staircase over staircase when
    /// both have one, footprint centre over footprint centre otherwise.
    private func alignToLevelBelow(_ level: LevelGeometry) {
        guard var current = snapshot, let below = levelBelow(level, in: current) else { return }
        let byStairs = LevelRegistration.alignByStairs(level, to: below)
        let aligned = byStairs ?? LevelRegistration.alignByFootprint(level, to: below)
        guard let aligned, let index = current.levels.firstIndex(where: { $0.id == level.id }) else {
            errorMessage = "Neither \(level.name) nor \(below.name) has geometry to align on yet."
            return
        }
        current.levels[index] = aligned.level
        persist(current)
        let formatter = SettingsStore.shared.formatter
        let how = byStairs != nil ? "its staircase over the one on" : "its footprint centred over"
        notice = "\(level.name) moved \(formatter.length(aligned.shift.length)) to put \(how) \(below.name). Undo by moving it back in the editor if the floors do not share a stair."
    }

    private func addLevel() {
        guard var current = snapshot else { return }
        let name = newLevelName.trimmingCharacters(in: .whitespaces)
        let nextIndex = (current.levels.map(\.storyIndex).max() ?? -1) + 1
        current.levels.append(LevelGeometry(name: name, storyIndex: name == "Basement" || name == "Cellar" ? -1 : nextIndex))
        persist(current)
        newLevelName = ""
    }

    private func deleteLevel(_ level: LevelGeometry) {
        guard var current = snapshot else { return }
        current.levels.removeAll { $0.id == level.id }
        persist(current)
    }

    private func persist(_ updated: PlanSnapshot) {
        do {
            try ProjectStore.shared.saveSnapshot(updated, projectID: project.id)
            snapshot = updated
            project.updatedAt = Date()
            try ProjectStore.shared.save(project, context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Rooms on a level with per-room calculations (spec §26, §34).
struct RoomListView: View {
    @Environment(\.modelContext) private var context
    let project: ProjectRecord
    let snapshotID: UUID
    let levelID: UUID

    @State private var level: LevelGeometry? = nil

    var body: some View {
        List {
            if let level {
                if level.rooms.isEmpty {
                    ContentUnavailableView("No Rooms", systemImage: "square.dashed",
                                           description: Text("Scan or draw rooms to see them here."))
                }
                ForEach(level.rooms) { room in
                    NavigationLink {
                        RoomDetailView(project: project, snapshotID: snapshotID,
                                       levelID: levelID, roomID: room.id)
                    } label: {
                        let formatter = SettingsStore.shared.formatter
                        VStack(alignment: .leading, spacing: 2) {
                            Text(room.name).font(.headline)
                            Text("\(room.type.displayName) · \(formatter.area(room.floorArea))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle(level?.name ?? "Level")
        .onAppear {
            level = try? ProjectStore.shared
                .loadSnapshot(projectID: project.id, snapshotID: snapshotID)
                .levels.first { $0.id == levelID }
        }
    }
}
