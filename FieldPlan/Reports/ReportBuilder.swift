import UIKit
import ImageIO
import SwiftData
import FieldPlanCore

/// Client-ready PDF sections (spec §35). Every section can be toggled.
struct ReportOptions {
    var includeCover = true
    var includeProjectInfo = true
    var includeExistingPlan = true
    var includeProposedPlan = true
    /// Printed only when something on the plan is marked to come out or go in.
    var includeDemolitionPlan = true
    var includeRoomSchedule = true
    /// Door and window schedule: mark, size, hand, rooms served.
    var includeOpeningSchedule = true
    /// Contractor quantities: paintable area, tile area, volume, fixtures.
    var includeQuantities = true
    var includeMeasurements = true
    var includeTakeoff = true
    var includePhotos = true
    var includeNotes = true
    var includeVerification = true
    var includeDisclaimer = true
    /// Dimension strings, exact room sizes, and door and window marks.
    var planDimensions = true
    var planFurniture = false
    /// A 3D dollhouse page after the plan of each floor.
    var include3D = true
}

/// Generates the professional PDF with UIGraphicsPDFRenderer. Layout is
/// US Letter; all tables paginate. Each plan is a full drawing sheet at an
/// architectural scale, turned to landscape when that draws it larger. Branding comes from SettingsStore —
/// nothing is hardcoded to a specific company (spec §35).
@MainActor
enum ReportBuilder {

    // US Letter, 0.66" margins.
    //
    // `nonisolated` because these are read by `Composer`, which is a nested
    // type and so does not inherit this enum's main-actor isolation. They are
    // immutable values of Sendable types, so reading them from any context is
    // safe — and saying so here is what keeps the page geometry as plain
    // constants instead of forcing Composer onto the main actor.
    nonisolated static let pageSize = CGSize(width: 612, height: 792)
    nonisolated static let margin: CGFloat = 48

    struct Fonts {
        static let title = UIFont.systemFont(ofSize: 30, weight: .bold)
        static let heading = UIFont.systemFont(ofSize: 17, weight: .semibold)
        static let body = UIFont.systemFont(ofSize: 10.5)
        static let small = UIFont.systemFont(ofSize: 8.5)
        static let tableHeader = UIFont.systemFont(ofSize: 9, weight: .semibold)
        static let table = UIFont.systemFont(ofSize: 9)
    }

    /// Page composition helper: cursor management + primitives.
    final class Composer {
        let context: UIGraphicsPDFRendererContext
        var cursor: CGFloat = ReportBuilder.margin
        var pageNumber = 0
        let footerText: String
        /// Which job this page belongs to, for pages that get separated.
        let headerLeft: String
        let headerRight: String

        init(context: UIGraphicsPDFRendererContext, footerText: String, headerLeft: String, headerRight: String) {
            self.context = context
            self.footerText = footerText
            self.headerLeft = headerLeft
            self.headerRight = headerRight
        }

        var contentWidth: CGFloat { ReportBuilder.pageSize.width - 2 * ReportBuilder.margin }
        var bottomLimit: CGFloat { ReportBuilder.pageSize.height - ReportBuilder.margin - 20 }

        func newPage(header: Bool = true) {
            context.beginPage()
            pageNumber += 1
            cursor = ReportBuilder.margin
            drawFooter()
            if header { drawHeader() }
        }

        func ensureSpace(_ height: CGFloat) {
            // A report with only its last sections switched on starts here.
            if pageNumber == 0 || cursor + height > bottomLimit {
                newPage()
            }
        }

        /// A drawing sheet on a page of its own size. The next text starts a
        /// fresh page.
        func sheet(_ scene: PlanScene, picture: (image: UIImage, area: CGRect)? = nil) {
            let size = SheetPage(scene: scene, picture: picture).draw(in: context)
            pageNumber += 1
            let number = NSAttributedString(string: "Page \(pageNumber)", attributes: [
                .font: UIFont.systemFont(ofSize: 7), .foregroundColor: UIColor.gray,
            ])
            let textSize = number.size()
            number.draw(at: CGPoint(x: (size.width - textSize.width) / 2, y: size.height - 17))
            cursor = bottomLimit + 1
        }

        private func drawHeader() {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: Fonts.small, .foregroundColor: UIColor.gray,
            ]
            let right = NSAttributedString(string: headerRight, attributes: attributes)
            let rightWidth = min(ceil(right.size().width), contentWidth / 2)
            let y: CGFloat = 24
            right.draw(in: CGRect(x: ReportBuilder.margin + contentWidth - rightWidth, y: y, width: rightWidth, height: 12))
            NSAttributedString(string: headerLeft, attributes: attributes)
                .draw(in: CGRect(x: ReportBuilder.margin, y: y, width: contentWidth - rightWidth - 12, height: 12))
            let cg = context.cgContext
            cg.setStrokeColor(UIColor(white: 0.75, alpha: 1).cgColor)
            cg.setLineWidth(0.5)
            cg.move(to: CGPoint(x: ReportBuilder.margin, y: y + 13))
            cg.addLine(to: CGPoint(x: ReportBuilder.margin + contentWidth, y: y + 13))
            cg.strokePath()
        }

        private func drawFooter() {
            let text = "\(footerText)  ·  Page \(pageNumber)"
            let attributes: [NSAttributedString.Key: Any] = [
                .font: Fonts.small,
                .foregroundColor: UIColor.gray,
            ]
            let attributed = NSAttributedString(string: text, attributes: attributes)
            let size = attributed.size()
            attributed.draw(at: CGPoint(
                x: (ReportBuilder.pageSize.width - size.width) / 2,
                y: ReportBuilder.pageSize.height - 30))
        }

        @discardableResult
        func text(
            _ string: String,
            font: UIFont = Fonts.body,
            color: UIColor = .black,
            x: CGFloat = ReportBuilder.margin,
            width: CGFloat? = nil,
            spacing: CGFloat = 4
        ) -> CGFloat {
            guard !string.isEmpty else { return 0 }
            let w = width ?? contentWidth
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let attributed = NSAttributedString(string: string, attributes: attributes)
            let bounds = attributed.boundingRect(
                with: CGSize(width: w, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil)
            // A note longer than a page is split between words, so none of it
            // falls off the bottom.
            if bounds.height > bottomLimit - ReportBuilder.margin, string.count > 1 {
                let middle = string.index(string.startIndex, offsetBy: string.count / 2)
                let cut = string[..<middle].lastIndex(where: { $0.isWhitespace }).map { string.index(after: $0) } ?? middle
                let first = text(String(string[..<cut]), font: font, color: color, x: x, width: w, spacing: 0)
                let second = text(String(string[cut...]), font: font, color: color, x: x, width: w, spacing: spacing)
                return first + second
            }
            ensureSpace(bounds.height + spacing)
            attributed.draw(in: CGRect(x: x, y: cursor, width: w, height: ceil(bounds.height)))
            cursor += ceil(bounds.height) + spacing
            return bounds.height
        }

        func heading(_ string: String) {
            ensureSpace(34)
            cursor += 6
            text(string, font: Fonts.heading, spacing: 3)
            let cg = context.cgContext
            cg.setStrokeColor(UIColor.black.cgColor)
            cg.setLineWidth(0.8)
            cg.move(to: CGPoint(x: ReportBuilder.margin, y: cursor))
            cg.addLine(to: CGPoint(x: ReportBuilder.pageSize.width - ReportBuilder.margin, y: cursor))
            cg.strokePath()
            cursor += 8
        }

        /// Simple column table with header repetition across pages. A cell too
        /// long for its column wraps and the row grows; nothing is cut off.
        func table(headers: [String], widths: [CGFloat], rows: [[String]]) {
            // One floor needs no column saying so on every line. The widest
            // column takes the space.
            if let level = headers.firstIndex(of: "Level"), !rows.isEmpty,
               rows.allSatisfy({ $0.count == headers.count && $0[level] == rows[0][level] }) {
                var widths = widths
                let spare = widths.remove(at: level)
                if let widest = widths.indices.max(by: { widths[$0] < widths[$1] }) { widths[widest] += spare }
                table(headers: headers.enumerated().filter { $0.offset != level }.map(\.element), widths: widths,
                      rows: rows.map { row in row.enumerated().filter { $0.offset != level }.map(\.element) })
                return
            }
            let total = widths.reduce(0, +)
            func cellText(_ cell: String, _ font: UIFont) -> NSAttributedString {
                NSAttributedString(string: cell, attributes: [.font: font, .foregroundColor: UIColor.black])
            }
            func height(_ cells: [String], font: UIFont) -> CGFloat {
                var tallest: CGFloat = 11
                for (i, cell) in cells.enumerated() where !cell.isEmpty {
                    let width = i < widths.count ? widths[i] : 60
                    let bounds = cellText(cell, font).boundingRect(
                        with: CGSize(width: width - 4, height: .greatestFiniteMagnitude),
                        options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                    tallest = max(tallest, ceil(bounds.height))
                }
                return tallest + 4
            }
            func drawRow(_ cells: [String], font: UIFont, y: CGFloat, height: CGFloat) {
                var x = ReportBuilder.margin
                for (i, cell) in cells.enumerated() {
                    let width = i < widths.count ? widths[i] : 60
                    cellText(cell, font).draw(
                        with: CGRect(x: x + 2, y: y + 2, width: width - 4, height: height - 2),
                        options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                    x += width
                }
            }
            let headerHeight = height(headers, font: Fonts.tableHeader)
            func drawHeader() {
                ensureSpace(headerHeight + 15)
                let cg = context.cgContext
                cg.setFillColor(UIColor(white: 0.93, alpha: 1).cgColor)
                cg.fill(CGRect(x: ReportBuilder.margin, y: cursor, width: total, height: headerHeight))
                drawRow(headers, font: Fonts.tableHeader, y: cursor, height: headerHeight)
                cursor += headerHeight
            }

            drawHeader()
            for row in rows {
                let rowHeight = height(row, font: Fonts.table)
                if cursor + rowHeight > bottomLimit {
                    newPage()
                    drawHeader()
                }
                drawRow(row, font: Fonts.table, y: cursor, height: rowHeight)
                let cg = context.cgContext
                cg.setStrokeColor(UIColor(white: 0.85, alpha: 1).cgColor)
                cg.setLineWidth(0.4)
                cg.move(to: CGPoint(x: ReportBuilder.margin, y: cursor + rowHeight))
                cg.addLine(to: CGPoint(x: ReportBuilder.margin + total, y: cursor + rowHeight))
                cg.strokePath()
                cursor += rowHeight
            }
            cursor += 8
        }
    }

    // MARK: - Pages prepared before drawing

    /// A full-page sheet, with a picture laid into it for a 3D view.
    struct SheetPage {
        var scene: PlanScene
        var picture: (image: UIImage, area: CGRect)?

        /// Starts a page of the sheet's own size and draws it. Returns the size.
        @discardableResult
        func draw(in context: UIGraphicsPDFRendererContext) -> CGSize {
            let size = PlanImageRenderer.pageSize(of: scene) ?? ReportBuilder.pageSize
            let bounds = CGRect(origin: .zero, size: size)
            context.beginPage(withBounds: bounds, pageInfo: [:])
            PlanImageRenderer.draw(scene, in: context.cgContext, rect: bounds)
            if let picture {
                let image = picture.image, area = picture.area
                let scale = min(area.width / image.size.width, area.height / image.size.height)
                let fitted = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                image.draw(in: CGRect(
                    x: area.midX - fitted.width / 2, y: area.midY - fitted.height / 2,
                    width: fitted.width, height: fitted.height))
            }
            return size
        }
    }

    /// Composes the plan and 3D pages. Done before the PDF is opened: Metal
    /// work does not belong in a drawing callback.
    static func sheetPages(
        project: ProjectRecord, snapshot: PlanSnapshot, options: ReportOptions, photoNumbers: [UUID: Int]
    ) -> [SheetPage] {
        let levels = PlanSheetSupport.ordered(snapshot.levels)
        var modes: [PlanRenderMode] = []
        if options.includeExistingPlan { modes.append(.existing) }
        // Any mark counts: a job that only swaps a door is still a renovation.
        let hasWork = levels.contains { $0.hasRenovationWork }
        if options.includeDemolitionPlan && hasWork { modes.append(.demolition) }
        if options.includeProposedPlan && hasWork { modes.append(.proposed) }

        var pages: [SheetPage] = []
        var viewCount = 0
        for mode in modes {
            for level in levels where !(level.walls.isEmpty && level.rooms.isEmpty) {
                // A floor nothing happens on is already on its existing sheet.
                if mode != .existing && !level.hasRenovationWork { continue }
                var plan = PlanGenerator.Options()
                plan.mode = mode
                plan.showFurniture = options.planFurniture
                plan.formatter = SettingsStore.shared.formatter
                if options.includePhotos {
                    // Photos taken during the scan are marked where they were
                    // taken, with the number they carry on the photo pages.
                    plan.photoMarkers = project.photos.compactMap { record in
                        guard record.levelID == level.id, let position = record.planPosition,
                              let number = photoNumbers[record.id] else { return nil }
                        return PlanPhotoMarker(id: record.id, position: position,
                                               heading: record.planHeading, label: "\(number)")
                    }
                }
                pages.append(SheetPage(scene: PlanSheetSupport.scene(
                    project: project, level: level, levels: snapshot.levels,
                    options: plan, tradeDetail: options.planDimensions)))

                // The demolition sheet is 2D only.
                guard options.include3D, mode != .demolition,
                      let image = ThreeDSnapshot.render(levels: [level], mode: mode, showFurniture: true) else { continue }
                let block = PlanSheetSupport.titleBlock(
                    project: project, level: level, title: "\(PlanSheet.title(for: mode)), 3D View",
                    sheetNumber: PlanSheet.viewNumber(viewCount), floorArea: nil)
                viewCount += 1
                let frame = PlanSheet.frame(titleBlock: block, landscape: true)
                let page = PlanImageRenderer.pageSize(of: frame.scene) ?? CGSize(width: 792, height: 612)
                // The frame counts up from the bottom of the page, UIKit down.
                let area = CGRect(
                    x: CGFloat(frame.content.minX), y: page.height - CGFloat(frame.content.maxY),
                    width: CGFloat(frame.content.width), height: CGFloat(frame.content.height))
                pages.append(SheetPage(scene: frame.scene, picture: (image, area)))
            }
        }
        return pages
    }

    /// A photo at the size it prints. The camera's twelve megapixels are 48 MB
    /// each once decoded, and a full gallery of them ended the app before it
    /// finished the report. Re-encoded so the PDF carries a JPEG, not pixels.
    private static func printImage(
        _ record: PhotoRecord, projectID: UUID, maxPixels: Int, annotated: Bool
    ) -> UIImage? {
        let store = ProjectStore.shared
        let url = store.photoURL(record, projectID: projectID)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        var image: UIImage?
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            image = UIImage(cgImage: small)
        } else {
            image = store.loadImage(record, projectID: projectID)
        }
        guard var result = image else { return nil }
        if annotated {
            result = AnnotationDrawing.flatten(
                image: result, document: PhotoAnnotationDocument.decode(record.annotationData))
        }
        guard let data = result.jpegData(compressionQuality: 0.82), let compact = UIImage(data: data) else { return result }
        return compact
    }

    // MARK: - Generation

    static func generate(
        project: ProjectRecord,
        snapshot: PlanSnapshot,
        options: ReportOptions,
        outputURL: URL
    ) throws -> URL {
        let settings = SettingsStore.shared
        let formatter = settings.formatter

        let pdfMeta = [
            kCGPDFContextTitle as String: "\(project.name) — Field Measurement Report",
            kCGPDFContextCreator as String: AppInfo.appName,
        ]
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = pdfMeta
        let renderer = UIGraphicsPDFRenderer(
            bounds: CGRect(origin: .zero, size: pageSize), format: format)

        let footer = settings.reportFooter.isEmpty
            ? [settings.companyName, settings.companyPhone].filter { !$0.isEmpty }.joined(separator: "  ·  ")
            : settings.reportFooter

        // One number per positioned photo through the whole report, so the
        // marker on the second floor's plan and the photo page agree.
        var photoNumbers: [UUID: Int] = [:]
        for record in project.photos.sorted(by: { $0.createdAt < $1.createdAt }) where record.planPosition != nil {
            photoNumbers[record.id] = photoNumbers.count + 1
        }
        let sheets = sheetPages(project: project, snapshot: snapshot, options: options, photoNumbers: photoNumbers)

        let address = [project.address, project.unit].filter { !$0.isEmpty }.joined(separator: ", ")
        let license = PlanSheetSupport.titleBlock(
            project: project, level: nil, title: "", sheetNumber: "", floorArea: nil).license ?? ""
        let headerLeft = [project.name, address].filter { !$0.isEmpty }.joined(separator: "  ·  ")
        let headerRight = [settings.companyName, license].filter { !$0.isEmpty }.joined(separator: "  ·  ")

        try renderer.writePDF(to: outputURL) { context in
            let composer = Composer(context: context, footerText: footer, headerLeft: headerLeft, headerRight: headerRight)

            // ---- Cover ----
            if options.includeCover {
                composer.newPage(header: false)
                composer.cursor = 120
                if let logo = settings.companyLogo {
                    let maxLogo = CGSize(width: 180, height: 90)
                    let scale = min(maxLogo.width / logo.size.width, maxLogo.height / logo.size.height, 1)
                    let logoSize = CGSize(width: logo.size.width * scale, height: logo.size.height * scale)
                    logo.draw(in: CGRect(
                        x: (pageSize.width - logoSize.width) / 2, y: composer.cursor,
                        width: logoSize.width, height: logoSize.height))
                    composer.cursor += logoSize.height + 24
                }
                if !settings.companyName.isEmpty {
                    centered(settings.companyName, font: Fonts.heading, composer: composer)
                }
                composer.cursor += 40
                centered("Field Measurement Report", font: Fonts.title, composer: composer)
                composer.cursor += 10
                centered(project.name, font: UIFont.systemFont(ofSize: 18, weight: .medium), composer: composer)
                let addressLine = [project.address, project.unit].filter { !$0.isEmpty }.joined(separator: ", ")
                if !addressLine.isEmpty {
                    centered(addressLine, font: Fonts.body, composer: composer)
                }
                if !project.clientName.isEmpty {
                    centered("Prepared for \(project.clientName)", font: Fonts.body, composer: composer)
                }
                if let date = project.inspectionDate {
                    centered("Inspected \(date.formatted(date: .long, time: .omitted))",
                             font: Fonts.body, composer: composer)
                }

                if let coverID = project.coverPhotoID,
                   let record = project.photos.first(where: { $0.id == coverID }),
                   let image = printImage(record, projectID: project.id, maxPixels: 1800, annotated: false) {
                    composer.cursor += 24
                    let maxSize = CGSize(width: composer.contentWidth, height: 280)
                    let scale = min(maxSize.width / image.size.width, maxSize.height / image.size.height, 1)
                    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                    image.draw(in: CGRect(
                        x: (pageSize.width - size.width) / 2, y: composer.cursor,
                        width: size.width, height: size.height))
                }
            }

            // ---- Project info ----
            if options.includeProjectInfo {
                composer.newPage()
                composer.heading("Project Information")
                var pairs: [(String, String)] = [
                    ("Project", project.name),
                    ("Job Type", project.jobType.displayName),
                    ("Status", project.status.displayName),
                ]
                if !project.clientName.isEmpty { pairs.append(("Client", project.clientName)) }
                if !project.address.isEmpty {
                    pairs.append(("Address", [project.address, project.unit].filter { !$0.isEmpty }.joined(separator: ", ")))
                }
                if !project.clientPhone.isEmpty { pairs.append(("Phone", project.clientPhone)) }
                if !project.clientEmail.isEmpty { pairs.append(("Email", project.clientEmail)) }
                if let date = project.inspectionDate {
                    pairs.append(("Inspection Date", date.formatted(date: .long, time: .omitted)))
                }
                for (label, value) in pairs {
                    composer.text("\(label):  \(value)")
                }
                if !project.notes.isEmpty {
                    composer.cursor += 6
                    composer.text("Notes: \(project.notes)")
                }

                composer.heading("Property Summary")
                let stats = ProjectSummaryStats.compute(levels: snapshot.levels)
                composer.table(
                    headers: ["Metric", "Value"],
                    widths: [220, 200],
                    rows: [
                        ["Levels", "\(stats.totalLevels)"],
                        ["Rooms", "\(stats.totalRooms)"],
                        ["Total Floor Area", formatter.area(stats.totalFloorArea)],
                        ["Total Ceiling Area", formatter.area(stats.totalCeilingArea)],
                        ["Gross Wall Area", formatter.area(stats.totalWallArea)],
                        ["Net Wall Area", formatter.area(stats.totalNetWallArea)],
                        ["Baseboard", formatter.linearFeet(stats.totalBaseboardLength)],
                        ["Crown Molding", formatter.linearFeet(stats.totalCrownLength)],
                        ["Doors", "\(stats.totalDoors)"],
                        ["Windows", "\(stats.totalWindows)"],
                    ])
            }

            // ---- Drawing sheets: each plan, then its 3D view ----
            for page in sheets {
                composer.sheet(page.scene, picture: page.picture)
            }

            // ---- Room schedule ----
            if options.includeRoomSchedule {
                composer.newPage()
                composer.heading("Room Schedule")
                var rows: [[String]] = []
                for level in snapshot.levels {
                    for room in level.rooms {
                        let calc = RoomCalculations.compute(room: room, in: level)
                        rows.append([
                            level.name,
                            room.name,
                            formatter.area(calc.floorArea),
                            formatter.linearFeet(calc.perimeter),
                            calc.ceilingHeight.map { formatter.length($0) } ?? "—",
                            formatter.area(calc.netWallArea),
                            "\(calc.doorCount)/\(calc.windowCount)",
                        ])
                    }
                }
                composer.table(
                    headers: ["Level", "Room", "Floor", "Perimeter", "CLG HT", "Net Wall", "Dr/Wn"],
                    widths: [70, 110, 70, 78, 62, 78, 48],
                    rows: rows)
            }

            // ---- Door and window schedule ----
            let openingRows = options.includeOpeningSchedule ? OpeningSchedule.rows(levels: snapshot.levels) : []
            if !openingRows.isEmpty {
                composer.newPage()
                composer.heading("Door & Window Schedule")
                let rows = openingRows.map { r -> [String] in
                    var typeText = r.kind.displayName
                    if let style = r.style, style != .hinged { typeText = style.displayName }
                    var swing = r.hand ?? ""
                    if let into = r.swingsInto { swing += (swing.isEmpty ? "" : " → ") + into }
                    return [
                        r.mark,
                        r.levelName,
                        r.rooms.joined(separator: " / "),
                        typeText,
                        "\(formatter.length(r.width)) × \(formatter.length(r.height))",
                        r.kind == .window ? formatter.length(r.sillHeight) : "—",
                        swing.isEmpty ? "—" : swing,
                        [r.changeStatus == .existing ? "" : r.changeStatus.displayName, r.notes]
                            .filter { !$0.isEmpty }.joined(separator: "; "),
                    ]
                }
                composer.table(
                    headers: ["Mark", "Level", "Rooms", "Type", "W × H", "Sill", "Hand / Swing", "Notes"],
                    widths: [34, 62, 110, 54, 82, 46, 74, 54],
                    rows: rows)
                composer.text(
                    "Hand is read from the push side (the side the door swings away from): hinges on the left is LH. Sizes are the rough opening as scanned or edited.",
                    font: Fonts.small, color: .gray)
            }

            // ---- Contractor quantities ----
            if options.includeQuantities {
                let summary = ContractorSummary.compute(levels: snapshot.levels)
                if !summary.rooms.isEmpty {
                    composer.newPage()
                    composer.heading("Contractor Quantities")
                    let rows = summary.rooms.map { q -> [String] in
                        [
                            q.levelName,
                            q.roomName,
                            formatter.area(q.floorArea),
                            formatter.area(q.paintableWallArea),
                            formatter.area(q.ceilingArea),
                            q.isWetRoom ? formatter.area(q.wallTileArea) : "—",
                            formatter.volume(q.volume),
                            q.fixtureTotal == 0 ? "—" : String(q.fixtureTotal),
                        ]
                    }
                    composer.table(
                        headers: ["Level", "Room", "Floor", "Paint Walls", "Ceiling", "Tile to 7'", "Volume", "Fixt."],
                        widths: [58, 96, 62, 66, 62, 60, 60, 52],
                        rows: rows)
                    let totals = [
                        "Floor \(formatter.area(summary.floorArea))",
                        "paintable walls \(formatter.area(summary.paintableWallArea))",
                        "ceilings \(formatter.area(summary.ceilingArea))",
                        "wet-wall tile \(formatter.area(summary.wetWallTileArea))",
                        "baseboard \(formatter.linearFeet(summary.baseboardLength))",
                        "volume \(formatter.volume(summary.volume))",
                        "\(summary.doorCount) doors, \(summary.windowCount) windows",
                    ]
                    composer.text("Totals: " + totals.joined(separator: " · ") + ".", font: Fonts.body, color: .black)
                    if !summary.fixtureSummary.isEmpty {
                        composer.text("Fixtures: \(summary.fixtureSummary).", font: Fonts.body, color: .black)
                    }
                    composer.text(
                        "Wall areas are the painted faces, net of doors and windows. Tile is wet rooms only, floor to 7'-0\". Volume is floor area × ceiling height. Waste is not included — see the takeoff.",
                        font: Fonts.small, color: .gray)
                }
            }

            // ---- Measurement schedule ----
            if options.includeMeasurements && !project.measurements.isEmpty {
                composer.newPage()
                composer.heading("Measurement Schedule")
                let rows = project.measurements
                    .sorted { $0.createdAt < $1.createdAt }
                    .map { record -> [String] in
                        let model = record.model
                        return [
                            model.name,
                            model.category.displayName,
                            model.formattedValue(formatter),
                            model.source.displayName,
                            model.verification.displayName,
                            model.isCritical ? "CRITICAL" : "",
                        ]
                    }
                composer.table(
                    headers: ["Measurement", "Category", "Value", "Source", "Verification", "Flag"],
                    widths: [120, 90, 78, 82, 86, 60],
                    rows: rows)
            }

            // ---- Takeoff ----
            if options.includeTakeoff && !project.takeoffItems.isEmpty {
                composer.newPage()
                composer.heading("Quantity Takeoff")
                let items = project.takeoffItems.compactMap(\.item)
                let lines = TakeoffCalculator.lines(for: items, levels: snapshot.levels)
                let rows = lines.map { line -> [String] in
                    [
                        line.category.displayName,
                        line.name,
                        String(format: "%.1f", line.baseQuantity),
                        String(format: "%.0f%%", line.wastePercent),
                        String(format: "%.1f", line.totalQuantity),
                        line.unit.displayName,
                        line.isManualOverride ? "manual" : "",
                    ]
                }
                composer.table(
                    headers: ["Category", "Item", "Base", "Waste", "Total", "Unit", ""],
                    widths: [95, 120, 55, 48, 55, 45, 50],
                    rows: rows)
                composer.text(
                    "Quantities computed from captured geometry with the waste factors shown. Not a price quote.",
                    font: Fonts.small, color: .gray)
            }

            // ---- Photos ----
            if options.includePhotos && !project.photos.isEmpty {
                composer.newPage()
                composer.heading("Photos")
                let photos = project.photos.sorted { $0.createdAt < $1.createdAt }
                let cellWidth = (composer.contentWidth - 12) / 2
                let cellHeight: CGFloat = 220
                var column = 0
                // Each photo is released before the next is opened.
                for record in photos { autoreleasepool { () -> Void in
                    guard let image = printImage(record, projectID: project.id, maxPixels: 1200, annotated: true) else { return }
                    if composer.cursor + cellHeight > composer.bottomLimit {
                        composer.newPage()
                        composer.heading("Photos (continued)")
                        column = 0
                    }
                    let x = margin + CGFloat(column) * (cellWidth + 12)
                    let scale = min(cellWidth / image.size.width, (cellHeight - 26) / image.size.height)
                    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                    image.draw(in: CGRect(x: x, y: composer.cursor, width: size.width, height: size.height))
                    let markerNumber = photoNumbers[record.id].map { "#\($0)  " } ?? ""
                    let caption = NSAttributedString(
                        string: markerNumber + (record.caption.isEmpty
                            ? record.createdAt.formatted(date: .abbreviated, time: .shortened)
                            : record.caption),
                        attributes: [.font: Fonts.small, .foregroundColor: UIColor.darkGray])
                    caption.draw(in: CGRect(
                        x: x, y: composer.cursor + size.height + 3,
                        width: cellWidth, height: 20))
                    if column == 1 {
                        composer.cursor += cellHeight
                        column = 0
                    } else {
                        column = 1
                    }
                } }
                if column == 1 { composer.cursor += cellHeight }
            }

            // ---- Notes ----
            if options.includeNotes && !project.noteRecords.isEmpty {
                composer.newPage()
                composer.heading("Field Notes")
                for note in project.noteRecords.sorted(by: { $0.createdAt < $1.createdAt }) {
                    composer.text("•  \(note.text)")
                }
            }

            // ---- Verification summary (spec §31: no accuracy claims) ----
            if options.includeVerification {
                composer.ensureSpace(160)
                composer.heading("Measurement Sources & Verification")
                let measurements = project.measurements.map(\.model)
                let critical = measurements.filter(\.isCritical)
                let unverifiedCritical = critical.filter { $0.verification == .unverified }
                var sourceCounts: [String: Int] = [:]
                for level in snapshot.levels {
                    for wall in level.walls {
                        sourceCounts[wall.source.displayName, default: 0] += 1
                    }
                }
                for m in measurements {
                    sourceCounts[m.source.displayName, default: 0] += 1
                }
                composer.table(
                    headers: ["Source", "Elements"],
                    widths: [220, 120],
                    rows: sourceCounts.sorted { $0.value > $1.value }.map { [$0.key, "\($0.value)"] })
                composer.text("Field measurements recorded: \(measurements.count)")
                composer.text("Critical dimensions: \(critical.count) — verified: \(critical.count - unverifiedCritical.count), unverified: \(unverifiedCritical.count)")

                // Evidence behind the scanned walls, and the tested accuracy
                // — the only accuracy figure the report will ever state.
                let scored = snapshot.levels.flatMap(\.walls).compactMap(\.evidence)
                if !scored.isEmpty {
                    let high = scored.filter { $0.band == .high }.count
                    let medium = scored.filter { $0.band == .medium }.count
                    let low = scored.filter { $0.band == .low }.count
                    composer.text("Scanned walls by evidence score: \(high) high, \(medium) medium, \(low) low. Scores reflect scanner confidence, LiDAR mesh coverage and tracking quality; they are not accuracy claims.")
                }
                let samples = project.accuracyTests.map(\.sample).filter { !$0.kind.isArea }
                if let stats = AccuracyStatistics.compute(samples) {
                    let inch = UnitConstants.metersPerInch
                    composer.text(String(
                        format: "Tape-verified accuracy on this property (%d tests): mean error %.2f\", median %.2f\", 95th percentile %.2f\", maximum %.2f\".",
                        stats.count, stats.meanAbsoluteError / inch, stats.medianAbsoluteError / inch,
                        stats.p95AbsoluteError / inch, stats.maxAbsoluteError / inch))
                } else {
                    composer.text("No tape-verified accuracy tests were recorded for this property.", color: .darkGray)
                }
                if !unverifiedCritical.isEmpty {
                    composer.text(
                        "Unverified critical dimensions: \(unverifiedCritical.map(\.name).joined(separator: ", ")). Verify before fabrication or ordering.",
                        color: .systemRed)
                }
            }

            // ---- Disclaimer ----
            if options.includeDisclaimer && !settings.reportDisclaimer.isEmpty {
                composer.ensureSpace(80)
                composer.heading("Disclaimer")
                composer.text(settings.reportDisclaimer, font: Fonts.small, color: .darkGray)
            }

            if !settings.companyLicense.isEmpty {
                composer.text("License: \(settings.companyLicense)", font: Fonts.small, color: .darkGray)
            }
        }

        AppLog.export.info("Report generated at \(outputURL.lastPathComponent, privacy: .public)")
        return outputURL
    }

    private static func centered(_ string: String, font: UIFont, composer: Composer) {
        let attributed = NSAttributedString(
            string: string,
            attributes: [.font: font, .foregroundColor: UIColor.black])
        let size = attributed.size()
        composer.ensureSpace(size.height + 6)
        attributed.draw(at: CGPoint(x: (pageSize.width - size.width) / 2, y: composer.cursor))
        composer.cursor += size.height + 6
    }
}
