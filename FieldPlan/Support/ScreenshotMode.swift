#if DEBUG
import SwiftUI
import SwiftData
import FieldPlanCore

/// Opens one screen on the sample project, so an automated build can take a
/// picture of it. Only in debug builds, and only when asked by name through
/// the environment: `FP_SCREEN=estimate`.
enum ScreenshotMode {
    static var screen: String? { ProcessInfo.processInfo.environment["FP_SCREEN"] }
}

struct ScreenshotRoot: View {
    @Environment(\.modelContext) private var context
    let screen: String
    @State private var project: ProjectRecord?
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            if let project {
                content(project)
            } else {
                Text(problem ?? "Loading")
            }
        }
        .task { prepare() }
    }

    @ViewBuilder
    private func content(_ project: ProjectRecord) -> some View {
        switch screen {
        case "plan": FloorPlanScreen(project: project)
        case "3d": ThreeDViewerScreen(project: project)
        case "estimate": EstimateScreen(project: project)
        case "check": JobCheckScreen(project: project)
        case "report": ReportScreen(project: project)
        case "export": ExportScreen(project: project)
        case "versions": PlanVersionsScreen(project: project)
        case "takeoff": TakeoffScreen(project: project)
        case "measurements": MeasurementsScreen(project: project)
        case "photos": PhotosScreen(project: project)
        case "scan": ScanFlowView(project: project)
        case "levels": LevelsManagerView(project: project)
        case "accuracy": AccuracyScreen(project: project)
        case "validation": ValidationScreen(project: project)
        case "walls", "room": RoomChild(project: project, screen: screen)
        case "prices": PriceBookView()
        case "shopping", "proposal": EstimateChild(project: project, screen: screen)
        default: ProjectDetailView(project: project)
        }
    }

    private func prepare() {
        do {
            let made = try ProjectStore.shared.createSampleProject(context: context)
            made.clientName = "Maria Santos (sample)"
            made.clientPhone = "555 0100"
            made.address = "100 Sample Street"
            made.unit = "Apt 4B"
            let store = EstimateStore.shared
            if ProcessInfo.processInfo.environment["FP_PRICED"] != nil {
                // Round made-up numbers, for pictures only.
                for kind in WorkKind.allCases {
                    switch kind.unit {
                    case .squareFeet: store.book[kind] = UnitPrice(labor: 3, material: 2)
                    case .linearFeet: store.book[kind] = UnitPrice(labor: 6, material: 4)
                    case .each: store.book[kind] = UnitPrice(labor: 150, material: 100)
                    case .cubicYards: store.book[kind] = UnitPrice(labor: 60)
                    case .lumpSum: store.book[kind] = UnitPrice(labor: 1000)
                    }
                }
                store.book.markupPercent = 25
                store.book.paymentSteps = [
                    PaymentStep(name: "Deposit at signing", percent: 30),
                    PaymentStep(name: "Start of work", percent: 30),
                    PaymentStep(name: "Completion", percent: 40),
                ]
                if let proposed = made.snapshots.first(where: { $0.kind == .proposed }) { made.activeSnapshotID = proposed.id }
                let snapshot = try ProjectStore.shared.activeSnapshot(for: made, context: context)
                var document = EstimateDocument()
                document.apply(.fullRenovation, levels: snapshot.levels)
                document.proposalNumber = "SAMPLE"
                store.save(document, for: made.id)
                SettingsStore.shared.companyName = "Sample Renovations"
                SettingsStore.shared.companyPhone = "555 0199"
                let estimate = Estimator.compute(document, levels: snapshot.levels, book: store.book)
                let out = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                try ProposalBuilder.generate(
                    project: made, estimate: estimate, levels: snapshot.levels, document: document, book: store.book,
                    options: ProposalOptions(), outputURL: out.appendingPathComponent("proposal.pdf"))
                _ = try ReportBuilder.generate(
                    project: made, snapshot: snapshot, options: ReportOptions(),
                    outputURL: out.appendingPathComponent("report.pdf"))
            }
            project = made
        } catch {
            problem = "Sample failed: \(error.localizedDescription)"
        }
    }
}

private struct RoomChild: View {
    @Environment(\.modelContext) private var context
    let project: ProjectRecord
    let screen: String

    var body: some View {
        if let snapshot = try? ProjectStore.shared.activeSnapshot(for: project, context: context),
           let level = snapshot.levels.first, let room = level.rooms.first(where: { $0.type == .bathroom }) {
            if screen == "walls" {
                WallViewsScreen(room: room, level: level, projectName: project.name)
            } else {
                RoomDetailView(project: project, snapshotID: snapshot.id, levelID: level.id, roomID: room.id)
            }
        }
    }
}

/// Screens that only open from the estimate.
private struct EstimateChild: View {
    @Environment(\.modelContext) private var context
    let project: ProjectRecord
    let screen: String
    @State private var document = EstimateDocument()

    var body: some View {
        let levels = (try? ProjectStore.shared.activeSnapshot(for: project, context: context))?.levels ?? []
        let estimate = Estimator.compute(document, levels: levels, book: EstimateStore.shared.book)
        Group {
            if screen == "shopping" {
                MaterialListScreen(project: project, lines: estimate.lines, document: $document)
            } else {
                ProposalScreen(project: project, estimate: estimate, levels: levels, document: $document)
            }
        }
        .onAppear { document = EstimateStore.shared.document(for: project.id) }
    }
}
#endif
