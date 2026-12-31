import UIKit
import FieldPlanCore

// MARK: - Drawing sheets in the app
//
// The page itself is composed in FieldPlanCore; this is where it meets the
// owner's settings and UIKit. The export screen and the report both come
// through here, so a sheet exported on its own is the same sheet as in the
// report, number and all.

@MainActor
enum PlanSheetSupport {

    /// Everything the title block says about the job. The drawing engine stays
    /// free of branding and locale decisions: it gets finished text.
    static func titleBlock(
        project: ProjectRecord, level: LevelGeometry?, title: String, sheetNumber: String, floorArea: Double?
    ) -> PlanTitleBlock {
        let settings = SettingsStore.shared
        func joined(_ parts: [String], _ separator: String) -> String {
            parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: separator)
        }
        let license = settings.companyLicense.trimmingCharacters(in: .whitespaces)
        let hasPrefix = license.lowercased().hasPrefix("lic")
        let date = project.inspectionDate ?? project.createdAt
        return PlanTitleBlock(
            style: .sheet,
            projectName: project.name,
            address: joined([project.address, project.unit], ", "),
            planTitle: title,
            totalArea: floorArea.map { settings.formatter.sheetArea($0) } ?? "",
            dateText: date.formatted(date: .abbreviated, time: .omitted),
            preparedBy: settings.companyName,
            contact: joined([settings.companyPhone, settings.companyEmail], "  ·  "),
            note: project.notes.hasPrefix("SAMPLE DATA") ? "SAMPLE DATA, not a field measurement" : "",
            clientName: project.clientName,
            license: license.isEmpty ? "" : (hasPrefix ? license : "Lic. \(license)"),
            levelName: level?.name ?? "",
            sheetNumber: sheetNumber)
    }

    /// Floors from the bottom up, the order sheets are numbered in.
    static func ordered(_ levels: [LevelGeometry]) -> [LevelGeometry] {
        levels.sorted { $0.storyIndex < $1.storyIndex }
    }

    /// One plan on a page at true scale.
    static func scene(
        project: ProjectRecord, level: LevelGeometry, levels: [LevelGeometry],
        options: PlanGenerator.Options, tradeDetail: Bool, paper: PlanPaper = .letter
    ) -> PlanScene {
        let floor = ordered(levels).firstIndex { $0.id == level.id } ?? 0
        var sheet = PlanSheetOptions(titleBlock: titleBlock(
            project: project, level: level,
            title: PlanSheet.title(for: options.mode),
            sheetNumber: PlanSheet.number(for: options.mode, floor: floor),
            floorArea: PlanGenerator.floorArea(of: level, mode: options.mode)))
        sheet.tradeDetail = tradeDetail
        sheet.paper = paper
        sheet.scheduleLevels = levels
        return PlanSheet.scene(for: level, options: options, sheet: sheet)
    }

    /// A one-page PDF of a sheet, page size and all.
    static func pdfData(for scene: PlanScene, title: String) -> Data {
        let size = PlanImageRenderer.pageSize(of: scene) ?? CGSize(width: 612, height: 792)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: title,
            kCGPDFContextCreator as String: AppInfo.appName,
        ]
        let bounds = CGRect(origin: .zero, size: size)
        return UIGraphicsPDFRenderer(bounds: bounds, format: format).pdfData { context in
            context.beginPage()
            PlanImageRenderer.draw(scene, in: context.cgContext, rect: bounds)
        }
    }

    /// A name that is safe as a file name. "1st/2nd Floor" used to send the
    /// file into a folder that does not exist, and the export failed.
    static func fileName(_ name: String) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters).union(.newlines)
        let cleaned = name.components(separatedBy: illegal).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Plan" : cleaned
    }
}
