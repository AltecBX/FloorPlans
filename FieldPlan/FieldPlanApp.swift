import SwiftUI
import SwiftData

/// Jerry FieldPlans — contractor field measurement & floor plan capture.
///
/// The app name is intentionally referenced through `AppInfo.appName` so it
/// can be changed in one place. (Internal module and folder names remain
/// "FieldPlan"/"FieldPlanCore"; only user-visible naming changes here.)
enum AppInfo {
    static let appName = "Jerry FieldPlans"
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"

    /// What changed in this build, shown in Settings → About.
    ///
    /// Without this there is no way to tell a fresh build from the one before
    /// it — the marketing version alone stays "1.0" forever, so a pull that
    /// silently failed looks identical to one that worked. Both this and
    /// `CURRENT_PROJECT_VERSION` are bumped on every push.
    static let releaseDate = "December 31, 2026"
    static let releaseNotes = "Version 2.0. From the walk-through to a signed job.\n\nPRICE: Estimate reads its quantities from your plan. Type each price once and it is remembered. Shopping List counts gallons, sheets, boxes and sticks, and sizes the dumpster. Make a Proposal builds a PDF your client can sign.\n\nCHECK: Job Check tells you what is still missing before you leave, and what on the plan may fail an inspection.\n\nMEASURE: Rooms next to long walls, thick walls and jogs now come out right. A door counts only in the rooms it is in. Moving a wall resizes its rooms. Wall Views draws each wall straight on for tile and cabinets.\n\nSAFE: Back up everything in Settings. Deleted projects wait 30 days. An interrupted scan can be finished from the project page, and the last scan can be undone.\n\nFIXED: Duplicating a project no longer empties the original. The floor plan always opens in view. Furniture in 3D stays inside the walls."

    /// "1.1 (8)" — the string to quote when reporting a problem.
    static var versionAndBuild: String { "\(version) (\(build))" }
}

// MARK: - Opening the database

/// The database can fail to open: a damaged file, a full phone, an update it
/// cannot read. None of those may lock the owner out of their projects. The
/// projects themselves are folders on disk, each with a full description, so
/// the database can be set aside and built again from them.
enum AppDatabase {
    enum Condition {
        case fine
        /// The old file was set aside; projects must be read back from disk.
        case replaced
        /// Nothing could be opened, so this run works from memory. Projects
        /// are still read from, and saved to, their folders.
        case temporary
    }

    /// Survives a crash between setting the file aside and finishing the
    /// rebuild, so the next launch picks the job up again.
    static let rebuildKey = "projectsNeedRebuilding"

    static func open() -> (container: ModelContainer, condition: Condition) {
        do {
            let container = try make()
            return (container, UserDefaults.standard.bool(forKey: rebuildKey) ? .replaced : .fine)
        } catch {
            AppLog.store.error("Database did not open: \(error.localizedDescription, privacy: .public)")
        }

        let store = ModelConfiguration().url
        // A file that cannot even be read is not proof of damage — right
        // after a restart, iOS keeps files sealed until the phone is
        // unlocked. Leave it exactly where it is.
        let present = FileManager.default.fileExists(atPath: store.path)
        let readable = (try? FileHandle(forReadingFrom: store).close()) != nil
        if !present || readable {
            do {
                if present { try setAside(store) }
                UserDefaults.standard.set(true, forKey: rebuildKey)
                return (try make(), .replaced)
            } catch {
                AppLog.store.error("New database not created: \(error.localizedDescription, privacy: .public)")
            }
        }
        do {
            return (try makeInMemory(), .temporary)
        } catch {
            fatalError("SwiftData is unavailable: \(error)")
        }
    }

    /// The same list, spelled the same way, as every earlier build: this is
    /// what decides that an existing database is recognised.
    private static func make() throws -> ModelContainer {
        try ModelContainer(
            for: ProjectRecord.self, PhotoRecord.self, NoteRecord.self,
            MeasurementRecord.self, ScanRecord.self, SnapshotRecord.self,
            TakeoffItemRecord.self, AccuracyTestRecord.self)
    }

    private static func makeInMemory() throws -> ModelContainer {
        try ModelContainer(
            for: ProjectRecord.self, PhotoRecord.self, NoteRecord.self,
            MeasurementRecord.self, ScanRecord.self, SnapshotRecord.self,
            TakeoffItemRecord.self, AccuracyTestRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    /// Moves the database and its companion files into a dated folder. They
    /// are kept, not deleted: they may still be of use to someone.
    private static func setAside(_ store: URL) throws {
        let files = FileManager.default
        let folder = store.deletingLastPathComponent()
            .appendingPathComponent("Damaged Database \(Int(Date().timeIntervalSince1970))", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        for suffix in ["", "-shm", "-wal"] {
            let file = URL(fileURLWithPath: store.path + suffix)
            guard files.fileExists(atPath: file.path) else { continue }
            try files.moveItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent))
        }
    }
}

@main
struct FieldPlanApp: App {
    let container: ModelContainer
    private let condition: AppDatabase.Condition

    init() {
        let opened = AppDatabase.open()
        container = opened.container
        condition = opened.condition
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if let screen = ScreenshotMode.screen, screen != "projects" {
                ScreenshotRoot(screen: screen)
                    .environmentObject(PackageImporter())
            } else {
                RootView(databaseCondition: condition)
            }
            #else
            RootView(databaseCondition: condition)
            #endif
        }
        .modelContainer(container)
    }
}

struct RootView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    var databaseCondition: AppDatabase.Condition = .fine

    @StateObject private var importer = PackageImporter()
    @State private var started = false
    @State private var startupMessage: String? = nil

    var body: some View {
        TabView {
            ProjectListView()
                .tabItem { Label("Projects", systemImage: "folder.fill") }
            SettingsScreen()
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }
        }
        .environmentObject(importer)
        .importsPackages(importer)
        // A .fieldplan file tapped in Mail, Messages or Files.
        .onOpenURL { url in importer.open(url, context: context) }
        .onAppear(perform: start)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { ProjectStore.shared.refreshManifests(context) }
        }
        .alert("Your Projects", isPresented: Binding(
            get: { startupMessage != nil }, set: { if !$0 { startupMessage = nil } })) {
            Button("OK") { startupMessage = nil }
        } message: {
            Text(startupMessage ?? "")
        }
    }

    private func start() {
        guard !started else { return }
        started = true
        let store = ProjectStore.shared
        if databaseCondition != .fine {
            do {
                let report = try store.rebuildFromDisk(context, readOnly: databaseCondition == .temporary)
                UserDefaults.standard.set(false, forKey: AppDatabase.rebuildKey)
                startupMessage = Self.message(for: report, condition: databaseCondition)
            } catch {
                startupMessage = "The project list could not be opened or rebuilt: \(error.localizedDescription)\n\nYour project files are still on this phone. Do not delete the app."
            }
        }
        // Nothing is thrown away while the real list is out of reach.
        if databaseCondition != .temporary { store.purgeExpiredProjects(context) }
        // Also gives projects made by older builds their first description.
        store.refreshManifests(context)
    }

    private static func message(
        for report: ProjectStore.RebuildReport, condition: AppDatabase.Condition
    ) -> String? {
        var parts: [String] = []
        if condition == .temporary {
            parts.append("The project list could not be opened, so the app is reading your project files directly. Close the app and open it again. If this keeps happening, make a backup in Settings and do not delete the app.")
        } else if !report.recovered.isEmpty {
            parts.append("The project list was damaged, so it was rebuilt from the files on this phone. \(report.recovered.count) project(s) recovered.")
        }
        if !report.problems.isEmpty {
            parts.append("These files could not be read:\n" + report.problems.prefix(6).joined(separator: "\n"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }
}
