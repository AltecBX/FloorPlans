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
    static let releaseDate = "October 14, 2026"
    static let releaseNotes = "The 3D view is rebuilt from the ground up. Walls now meet in clean mitred corners with no notches or flicker; doors are real doors — hinged ones stand open on the side they swing to, with handles, and sliding, pocket, bi-fold and garage doors look like what they are; windows have frames, glass, a meeting rail, a sill inside and out, and trim around them; every room gets baseboards and a floor that suits it (oak, tile, carpet, concrete or stone, laid to real scale). Light comes from a soft sun that casts real shadows and a sky that metal and glass reflect. New Dollhouse, Top and Walk views, a floor picker, room names floating over each room, all four plan modes (demolition in red, new work in blue), a true cutaway that slices the walls instead of squashing the furniture, and furniture at its scanned height — upper cabinets, mirrors and TVs on the wall where they were found. The OBJ export and the report pictures use the exact same model. Build 16: Floor plans now read like a listing sheet: room names as written rather than shouted, the size under each in the tight form (14'0\" x 12'5\"), bedrooms warm and wet rooms cool with the living space one quiet cream, and whole square feet under the drawing. Labels sit on clear floor instead of across a bathtub, drop a line rather than crowd a small bathroom, and turn sideways only in a room too narrow to hold them any other way. Build 15 was the field validation build: Every accepted room is written to disk the moment you tap Accept, so an interrupted walk can be continued or finished from what was saved instead of lost. FieldPlan now owns the AR session and checkpoints the world map, so resuming keeps the same coordinate space — and refuses to merge when it cannot prove that it did. New Field Validation mode: a preflight test before the walk, live sensor diagnostics on screen, storage measured in minutes of recording left, tap-an-element ground truth against a laser, one-tap problem flags, and an export bundle that keeps every method's measurement side by side without averaging any of them. Build 14 brought door styles, stair direction, cabinet runs, the opening schedule and contractor quantities."

    /// "1.1 (8)" — the string to quote when reporting a problem.
    static var versionAndBuild: String { "\(version) (\(build))" }
}

@main
struct FieldPlanApp: App {
    let container: ModelContainer

    init() {
        do {
            container = try ModelContainer(
                for: ProjectRecord.self,
                PhotoRecord.self,
                NoteRecord.self,
                MeasurementRecord.self,
                ScanRecord.self,
                SnapshotRecord.self,
                TakeoffItemRecord.self,
                AccuracyTestRecord.self
            )
        } catch {
            // A corrupt store at launch is unrecoverable in code; crash with a
            // clear message rather than losing data silently. SwiftData keeps
            // the store file; reinstalling the app preserves project files in
            // Application Support.
            fatalError("Failed to open the FieldPlan database: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if let screen = ScreenshotMode.screen, screen != "projects" {
                ScreenshotRoot(screen: screen)
            } else {
                RootView()
            }
            #else
            RootView()
            #endif
        }
        .modelContainer(container)
    }
}

struct RootView: View {
    var body: some View {
        TabView {
            ProjectListView()
                .tabItem { Label("Projects", systemImage: "folder.fill") }
            SettingsScreen()
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }
        }
    }
}
