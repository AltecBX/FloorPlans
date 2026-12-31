import SwiftUI
import SwiftData
import FieldPlanCore

/// Export hub (spec §36–§41): floor-plan PNG/SVG/PDF-style quick export,
/// DXF for CAD, CSV schedules, JSON archive, USDZ scans, and the portable
/// .fieldplan package — all through the native share sheet.
struct ExportScreen: View {
    @Environment(\.modelContext) private var context
    let project: ProjectRecord

    @State private var snapshot: PlanSnapshot? = nil
    @State private var levelID: UUID? = nil
    @State private var mode: PlanRenderMode = .existing
    @State private var includeDimensions = false
    @State private var includeAreas = false
    @State private var includeFurniture = false
    @State private var includeFixtures = true
    @State private var includeTitleBlock = true
    @State private var paper: PlanPaper = .letter
    @State private var shareItem: ShareFile? = nil
    @State private var errorMessage: String? = nil
    @State private var working = false
    @State private var packing = false
    /// A package that is ready but had to leave something out.
    @State private var incomplete: ProjectStore.PackageResult? = nil

    private var currentLevel: LevelGeometry? {
        guard let snapshot else { return nil }
        return snapshot.levels.first { $0.id == (levelID ?? snapshot.levels.first?.id) }
    }

    var body: some View {
        Form {
            Section {
                if let snapshot, snapshot.levels.count > 1 {
                    Picker("Level", selection: Binding(
                        get: { levelID ?? snapshot.levels.first?.id },
                        set: { levelID = $0 })) {
                        ForEach(snapshot.levels.sorted(by: { $0.storyIndex < $1.storyIndex })) { level in
                            Text(level.name).tag(Optional(level.id))
                        }
                    }
                }
                Picker("Plan", selection: $mode) {
                    ForEach(PlanRenderMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                Toggle("Dimensions and door marks", isOn: $includeDimensions)
                Toggle("Room areas", isOn: $includeAreas)
                Toggle("Fixtures", isOn: $includeFixtures)
                Toggle("Furniture", isOn: $includeFurniture)
                Toggle("Drawing sheet with title block", isOn: $includeTitleBlock)
                if includeTitleBlock {
                    Picker("Paper", selection: $paper) {
                        ForEach(PlanPaper.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                }

                exportButton("Floor Plan PDF (to scale)", icon: "doc.richtext") { try exportPDF() }
                exportButton("Floor Plan PNG", icon: "photo") { try exportPNG() }
                exportButton("Floor Plan JPG", icon: "photo.on.rectangle") { try exportJPG() }
                exportButton("3D Dollhouse PNG", icon: "cube.fill") { try export3DPNG() }
                exportButton("3D Dollhouse JPG", icon: "cube") { try export3DJPG() }
                exportButton("Floor Plan SVG (vector)", icon: "square.on.circle") { try exportSVG() }
                exportButton("DXF for CAD", icon: "square.grid.3x3.square") { try exportDXF() }
            } header: {
                Text("Floor Plan Export")
            } footer: {
                Text("A drawing sheet is a real page: the plan at an architectural scale, with your title block, a legend and numbered work notes. Print the PDF at 100% and a scale ruler reads true. DXF is full size in inches.")
            }

            Section {
                exportButton("3D Model OBJ + MTL (zip)", icon: "cube.transparent") { try exportOBJ() }
            } header: {
                Text("3D Model")
            } footer: {
                Text("Walls with their openings, floor slabs and fixtures from the plan geometry, in metres with Y up — opens in SketchUp, Blender, Rhino and most estimating tools. All levels are included, stacked at their scanned heights.")
            }

            Section("Data Exports") {
                exportButton("Room Schedule CSV", icon: "tablecells") { try exportRoomCSV() }
                exportButton("Door & Window Schedule CSV", icon: "door.left.hand.open") { try exportOpeningCSV() }
                exportButton("Contractor Quantities CSV", icon: "sum") { try exportQuantitiesCSV() }
                exportButton("Measurements CSV", icon: "ruler") { try exportMeasurementsCSV() }
                exportButton("Project JSON", icon: "curlybraces") { try exportJSON() }
            }

            Section("3D Scans (USDZ)") {
                let scans = project.scans.filter { $0.usdzFileName != nil }
                if scans.isEmpty {
                    Text("No USDZ scans yet — they are saved automatically when you scan rooms.")
                        .foregroundStyle(.secondary)
                        .font(.footnote)
                } else {
                    ForEach(scans) { scan in
                        Button {
                            if let name = scan.usdzFileName {
                                shareItem = ShareFile(url: ProjectStore.shared.scansDir(project.id)
                                    .appendingPathComponent(name))
                            }
                        } label: {
                            Label("\(scan.roomName) — \(scan.capturedAt.formatted(date: .abbreviated, time: .shortened))",
                                  systemImage: "cube")
                        }
                    }
                }
            }

            Section {
                Button {
                    packProject()
                } label: {
                    if packing {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Packing the project…")
                        }
                    } else {
                        Label(".fieldplan Package (backup / transfer)", systemImage: "shippingbox")
                    }
                }
                .disabled(packing)
            } header: {
                Text("Complete Project")
            } footer: {
                Text("The .fieldplan package contains the full project — geometry, all plan versions, measurements, photos and raw scans — and can be re-imported from the Projects screen.")
            }
        }
        .navigationTitle("Export")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .sheet(item: $shareItem) { file in
            ShareSheet(items: [file.url])
        }
        .alert("Some Files Are Missing", isPresented: Binding(
            get: { incomplete != nil },
            set: { if !$0 { incomplete = nil } })) {
            Button("Share Without Them") {
                if let url = incomplete?.url { shareItem = ShareFile(url: url) }
                incomplete = nil
            }
            Button("Cancel", role: .cancel) { incomplete = nil }
        } message: {
            let skipped = incomplete?.skipped ?? []
            Text("These could not be read and are not in the package:\n"
                 + skipped.prefix(6).joined(separator: "\n")
                 + (skipped.count > 6 ? "\nand \(skipped.count - 6) more" : ""))
        }
        .alert("Export Error", isPresented: .constant(errorMessage != nil)) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func exportButton(_ title: String, icon: String, action: @escaping () throws -> URL) -> some View {
        Button {
            guard !working else { return }
            working = true
            do {
                shareItem = ShareFile(url: try action())
            } catch {
                errorMessage = error.localizedDescription
                AppLog.export.error("Export failed: \(error.localizedDescription)")
            }
            working = false
        } label: {
            Label(title, systemImage: icon)
        }
    }

    /// Runs off the main thread: a scanned house can take a while to pack.
    private func packProject() {
        guard !packing else { return }
        packing = true
        Task { @MainActor in
            defer { packing = false }
            do {
                let result = try await ProjectStore.shared.makePackage(project)
                if result.skipped.isEmpty {
                    shareItem = ShareFile(url: result.url)
                } else {
                    incomplete = result
                }
            } catch {
                errorMessage = error.localizedDescription
                AppLog.export.error("Package failed: \(error.localizedDescription)")
            }
        }
    }

    private func load() {
        do {
            snapshot = try ProjectStore.shared.activeSnapshot(for: project, context: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Exports

    private func planOptions() -> PlanGenerator.Options {
        var options = PlanGenerator.Options()
        options.mode = mode
        options.showDimensions = includeDimensions
        options.dimensionDetail = .trade
        options.showAreaLabels = includeAreas
        options.showRoomLabels = true
        options.showFurniture = includeFurniture
        options.showFixtures = includeFixtures
        options.formatter = SettingsStore.shared.formatter
        return options
    }

    /// The drawing every plan export shares: a page at scale, or just the plan.
    private func planScene(for level: LevelGeometry) -> PlanScene {
        if includeTitleBlock {
            return PlanSheetSupport.scene(
                project: project, level: level, levels: snapshot?.levels ?? [level],
                options: planOptions(), tradeDetail: includeDimensions, paper: paper)
        }
        return PlanGenerator.scene(for: level, options: planOptions())
    }

    private func requireLevel() throws -> LevelGeometry {
        guard let level = currentLevel, !(level.walls.isEmpty && level.rooms.isEmpty) else {
            throw ProjectStore.StoreError.importUnreadable("No plan geometry to export yet — scan or draw rooms first.")
        }
        return level
    }

    private func fileURL(_ name: String) -> URL {
        ProjectStore.shared.exportsDir(project.id).appendingPathComponent(PlanSheetSupport.fileName(name))
    }

    private func exportPDF() throws -> URL {
        let level = try requireLevel()
        // A PDF is always a page; without one there is nothing to be to scale.
        let scene = PlanSheetSupport.scene(
            project: project, level: level, levels: snapshot?.levels ?? [level],
            options: planOptions(), tradeDetail: includeDimensions, paper: paper)
        let title = "\(project.name) — \(level.name) (\(mode.displayName))"
        let url = fileURL("\(level.name) \(mode.displayName).pdf")
        try PlanSheetSupport.pdfData(for: scene, title: title).write(to: url, options: .atomic)
        return url
    }

    private func exportPNG() throws -> URL {
        let level = try requireLevel()
        let scene = planScene(for: level)
        let image = PlanImageRenderer.image(for: scene)
        guard let data = image.pngData() else {
            throw ProjectStore.StoreError.importUnreadable("PNG encoding failed.")
        }
        let url = fileURL("\(level.name) \(mode.displayName).png")
        try data.write(to: url, options: .atomic)
        return url
    }

    private func export3DPNG() throws -> URL {
        let level = try requireLevel()
        // Every plan mode has a 3D look now: demolition shows what comes
        // down in red, overlay shows both.
        let renderMode: PlanRenderMode = mode
        guard let image = ThreeDSnapshot.render(levels: [level], mode: renderMode, showFurniture: includeFurniture || includeFixtures),
              let data = image.pngData() else {
            throw ProjectStore.StoreError.importUnreadable("3D rendering is unavailable on this device.")
        }
        let url = fileURL("\(level.name) 3D.png")
        try data.write(to: url, options: .atomic)
        return url
    }

    private func exportJPG() throws -> URL {
        let level = try requireLevel()
        let scene = planScene(for: level)
        let image = PlanImageRenderer.image(for: scene)
        guard let data = image.jpegData(compressionQuality: 0.92) else {
            throw ProjectStore.StoreError.importUnreadable("JPG encoding failed.")
        }
        let url = fileURL("\(level.name) \(mode.displayName).jpg")
        try data.write(to: url, options: .atomic)
        return url
    }

    private func export3DJPG() throws -> URL {
        let level = try requireLevel()
        // Every plan mode has a 3D look now: demolition shows what comes
        // down in red, overlay shows both.
        let renderMode: PlanRenderMode = mode
        guard let image = ThreeDSnapshot.render(levels: [level], mode: renderMode, showFurniture: includeFurniture || includeFixtures),
              let data = image.jpegData(compressionQuality: 0.9) else {
            throw ProjectStore.StoreError.importUnreadable("3D rendering is unavailable on this device.")
        }
        let url = fileURL("\(level.name) 3D.jpg")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// OBJ + MTL from the canonical geometry, zipped so the pair travels
    /// together through the share sheet.
    private func exportOBJ() throws -> URL {
        guard let snapshot, snapshot.levels.contains(where: { !$0.walls.isEmpty || !$0.rooms.isEmpty }) else {
            throw ProjectStore.StoreError.importUnreadable("No plan geometry to export yet — scan or draw rooms first.")
        }
        var options = OBJExporter.Options()
        options.mode = mode == .demolition ? .existing : mode
        options.includeFixtures = includeFixtures
        options.includeFurniture = includeFurniture
        options.materialFileName = "fieldplan.mtl"
        let output = OBJExporter.export(levels: snapshot.levels, options: options)
        let url = fileURL("\(project.name) model.zip")
        try ZipArchive.write(entries: [
            ZipEntry(path: "\(PlanSheetSupport.fileName(project.name)).obj", data: Data(output.obj.utf8)),
            ZipEntry(path: "fieldplan.mtl", data: Data(output.mtl.utf8)),
        ], to: url)
        return url
    }

    private func exportOpeningCSV() throws -> URL {
        guard let snapshot else { throw ProjectStore.StoreError.importUnreadable("No plan data.") }
        let csv = CSVExporter.openingSchedule(levels: snapshot.levels, formatter: SettingsStore.shared.formatter)
        let url = fileURL("doors-windows.csv")
        try CSVExporter.fileData(csv).write(to: url, options: .atomic)
        return url
    }

    private func exportQuantitiesCSV() throws -> URL {
        guard let snapshot else { throw ProjectStore.StoreError.importUnreadable("No plan data.") }
        let csv = CSVExporter.contractorQuantities(levels: snapshot.levels, formatter: SettingsStore.shared.formatter)
        let url = fileURL("quantities.csv")
        try CSVExporter.fileData(csv).write(to: url, options: .atomic)
        return url
    }

    private func exportSVG() throws -> URL {
        let level = try requireLevel()
        let scene = planScene(for: level)
        var svgOptions = SVGExporter.Options()
        svgOptions.title = "\(project.name) — \(level.name) (\(mode.displayName))"
        let svg = SVGExporter.svg(for: scene, options: svgOptions)
        let url = fileURL("\(level.name) \(mode.displayName).svg")
        try Data(svg.utf8).write(to: url, options: .atomic)
        return url
    }

    private func exportDXF() throws -> URL {
        let level = try requireLevel()
        let scene = planScene(for: level)
        let dxf = DXFExporter.dxf(for: scene)
        let url = fileURL("\(level.name) \(mode.displayName) (inches).dxf")
        try Data(dxf.utf8).write(to: url, options: .atomic)
        return url
    }

    private func exportRoomCSV() throws -> URL {
        guard let snapshot else { throw ProjectStore.StoreError.importUnreadable("No plan data.") }
        let csv = CSVExporter.roomSchedule(levels: snapshot.levels, formatter: SettingsStore.shared.formatter)
        let url = fileURL("rooms.csv")
        try CSVExporter.fileData(csv).write(to: url, options: .atomic)
        return url
    }

    private func exportMeasurementsCSV() throws -> URL {
        var roomNames: [UUID: String] = [:]
        for level in snapshot?.levels ?? [] {
            for room in level.rooms { roomNames[room.id] = room.name }
        }
        let csv = CSVExporter.measurementSchedule(
            project.measurements.map(\.model),
            roomNames: roomNames,
            formatter: SettingsStore.shared.formatter)
        let url = fileURL("measurements.csv")
        try CSVExporter.fileData(csv).write(to: url, options: .atomic)
        return url
    }

    private func exportJSON() throws -> URL {
        guard let snapshot else { throw ProjectStore.StoreError.importUnreadable("No plan data.") }
        var snapshots: [PlanSnapshot] = []
        for record in project.snapshots {
            // A version that cannot be read stops the export: a file with one
            // silently missing would be taken for the whole project.
            snapshots.append(try ProjectStore.shared.loadSnapshot(projectID: project.id, snapshotID: record.id))
        }
        if snapshots.isEmpty { snapshots = [snapshot] }
        let archive = ProjectArchive(
            appVersion: AppInfo.version,
            meta: project.meta,
            snapshots: snapshots,
            activeSnapshotID: project.activeSnapshotID,
            measurements: project.measurements.map(\.model),
            photos: project.photos.map(\.photoMeta),
            notes: project.noteRecords.map(\.noteMeta),
            takeoffItems: project.takeoffItems.compactMap(\.item))
        let url = fileURL("project.json")
        try archive.jsonData().write(to: url, options: .atomic)
        return url
    }
}
