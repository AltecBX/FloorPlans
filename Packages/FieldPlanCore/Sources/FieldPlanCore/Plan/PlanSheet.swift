import Foundation

// MARK: - Drawing sheets
//
// A plan somebody hands to a client or files with a building department is a
// page, not a picture: a real paper size, a scale you can put a ruler on, a
// title block that says what it is, whose it is and when it was drawn, and a
// key to every mark on it. The sheet is composed here, in the same vector
// primitives as the plan, so PDF, PNG, SVG and DXF all carry the same page.
//
// Text is sized in points on paper. A plan's own text is sized in plan
// meters, which is right for a phone screen and makes a large house print at
// four points.

/// Paper a sheet is laid out on, in points.
public enum PlanPaper: String, Codable, CaseIterable, Sendable {
    case letter
    case tabloid
    case a4
    case a3

    public var displayName: String {
        switch self {
        case .letter: return "Letter (8.5 x 11 in)"
        case .tabloid: return "Tabloid (11 x 17 in)"
        case .a4: return "A4"
        case .a3: return "A3"
        }
    }

    var shortName: String {
        switch self {
        case .letter: return "8.5 x 11 in"
        case .tabloid: return "11 x 17 in"
        case .a4: return "A4"
        case .a3: return "A3"
        }
    }

    /// Short and long side.
    var sides: (short: Double, long: Double) {
        switch self {
        case .letter: return (612, 792)
        case .tabloid: return (792, 1224)
        case .a4: return (595.28, 841.89)
        case .a3: return (841.89, 1190.55)
        }
    }
}

/// The page a scene was composed for. Present only on sheets: renderers use it
/// to output the page at its real size.
public struct PlanSheetInfo: Codable, Hashable, Sendable {
    /// Page size in points (1/72 inch).
    public var pageWidth: Double
    public var pageHeight: Double
    /// 48 for 1/4" = 1'-0".
    public var scaleDenominator: Double
    /// As printed, e.g. `1/4" = 1'-0"`.
    public var scaleText: String

    public init(pageWidth: Double, pageHeight: Double, scaleDenominator: Double, scaleText: String) {
        self.pageWidth = pageWidth
        self.pageHeight = pageHeight
        self.scaleDenominator = scaleDenominator
        self.scaleText = scaleText
    }

    public var isLandscape: Bool { pageWidth > pageHeight }
    /// Points on paper per meter of plan.
    public var pointsPerMeter: Double { PlanSheet.pointsPerMeter(denominator: scaleDenominator) }
}

/// What goes on a sheet besides the plan.
public struct PlanSheetOptions: Sendable {
    public enum Orientation: String, Codable, CaseIterable, Sendable {
        /// Whichever way lets the plan be drawn larger.
        case automatic
        case portrait
        case landscape
    }

    public var paper: PlanPaper = .letter
    public var orientation: Orientation = .automatic
    /// Title block text. Style is ignored: a sheet always has the full block.
    public var titleBlock: PlanTitleBlock
    /// Dimension strings, exact clear room sizes and door and window marks:
    /// the drawing a trade works from. Off gives the clean client plan.
    public var tradeDetail = true
    /// All levels of the plan version, so marks match the schedule, which
    /// numbers doors through the whole property. Empty means this level only.
    public var scheduleLevels: [LevelGeometry] = []
    /// Smallest text on the page, points.
    public var minimumTextSize = 7.0

    public init(titleBlock: PlanTitleBlock) {
        self.titleBlock = titleBlock
    }
}

public enum PlanSheet {

    static let margin = 24.0
    /// Pen weights on paper against the weights used on screen. A phone needs
    /// a two-point wall line; on paper that much ink moves the wall's face.
    public static let penWeight = 0.55
    static let titleHeight = 62.0

    static func pointsPerMeter(denominator: Double) -> Double {
        72 / UnitConstants.metersPerInch / denominator
    }

    // MARK: Scales

    struct Scale {
        var denominator: Double
        var text: String
    }

    /// Scales on an architect's rule, largest first.
    static func scales(for formatter: UnitFormatter) -> [Scale] {
        switch formatter.system {
        case .feetInches, .decimalFeet:
            return [(24, "1/2"), (32, "3/8"), (48, "1/4"), (64, "3/16"), (96, "1/8"), (128, "3/32"), (192, "1/16")]
                .map { Scale(denominator: $0.0, text: "\($0.1)\" = 1'-0\"") }
        case .meters, .centimeters:
            return [20.0, 25, 50, 75, 100, 125, 200].map { Scale(denominator: $0, text: "1:\(Int($0))") }
        }
    }

    // MARK: Numbering

    /// "A2.1": the plan, then the floor, counting up from the lowest. The same
    /// drawing has the same number in a report and exported on its own.
    public static func number(for mode: PlanRenderMode, floor index: Int) -> String {
        let series: Int
        switch mode {
        case .existing: series = 1
        case .demolition: series = 2
        case .proposed: series = 3
        case .overlay: series = 4
        }
        return "A\(series).\(index + 1)"
    }

    /// Number for the `index`th 3D view of a set.
    public static func viewNumber(_ index: Int) -> String { "A9.\(index + 1)" }

    /// The name a sheet carries in its title block.
    public static func title(for mode: PlanRenderMode) -> String {
        switch mode {
        case .existing: return "Existing Conditions"
        case .demolition: return "Demolition Plan"
        case .proposed: return "Proposed Plan"
        case .overlay: return "Existing and Proposed"
        }
    }

    // MARK: Composing

    /// The plan of one level on a page, at the largest scale on the rule that
    /// fits. `options` chooses what is drawn; text sizes and dimension lanes
    /// are set here, in points.
    public static func scene(
        for level: LevelGeometry, options: PlanGenerator.Options = PlanGenerator.Options(), sheet: PlanSheetOptions
    ) -> PlanScene {
        var base = options
        base.titleBlock = nil
        base.showScaleBar = false
        base.showNorthArrow = false
        let levels = sheet.scheduleLevels.contains { $0.id == level.id } ? sheet.scheduleLevels : [level]
        var marks: [UUID: String] = [:]
        for row in OpeningSchedule.rows(levels: levels) { marks[row.id] = row.mark }
        // Work notes always name the door they mean, so a sheet with notes
        // shows the marks too.
        let notes = PlanKeyNotes.notes(for: level, mode: base.mode, marks: marks, formatter: base.formatter)
        base.keyNotes = notes
        if sheet.tradeDetail {
            base.showDimensions = true
            base.dimensionDetail = .trade
            base.exactRoomDimensions = true
        }
        if sheet.tradeDetail || !notes.isEmpty { base.openingMarks = marks }

        // Largest scale first; the last resort is an odd scale that fits.
        var candidates = scales(for: base.formatter)
        var chosen: Layout? = nil
        for scale in candidates {
            if let layout = bestLayout(level: level, options: base, sheet: sheet, scale: scale, notes: notes) {
                chosen = layout
                break
            }
        }
        if chosen == nil, let last = candidates.popLast() {
            var denominator = last.denominator
            for _ in 0..<40 {
                denominator = (denominator * 1.25).rounded()
                let scale = Scale(denominator: denominator, text: "1:\(Int(denominator))")
                if let layout = bestLayout(level: level, options: base, sheet: sheet, scale: scale, notes: notes) {
                    chosen = layout
                    break
                }
            }
        }
        guard let layout = chosen else { return PlanGenerator.scene(for: level, options: options) }
        return compose(layout, level: level, options: base, sheet: sheet)
    }

    /// An empty page with the same border and title block, for the pages of a
    /// report that are not plans (a 3D view), and the space left on it.
    /// Coordinates are points with the origin at the bottom left.
    public static func frame(
        titleBlock: PlanTitleBlock, paper: PlanPaper = .letter, landscape: Bool, minimumTextSize: Double = 7
    ) -> (scene: PlanScene, content: Rect2) {
        let sides = paper.sides
        let width = landscape ? sides.long : sides.short, height = landscape ? sides.short : sides.long
        var out: [PlanPrimitive] = []
        let pen = PagePen(scale: 1, origin: .zero) { out.append($0) }
        drawFrame(titleBlock, width: width, height: height, scaleText: "", minimum: minimumTextSize, pen: pen)
        let scene = PlanScene(
            layers: [PlanLayer(kind: .decor, primitives: out)],
            bounds: Rect2(minX: 0, minY: 0, maxX: width, maxY: height), levelName: "",
            sheet: PlanSheetInfo(pageWidth: width, pageHeight: height,
                                 scaleDenominator: 72 / UnitConstants.metersPerInch, scaleText: ""))
        return (scene, Rect2(minX: margin + 8, minY: margin + titleHeight + 8,
                             maxX: width - margin - 8, maxY: height - margin - 8))
    }

    // MARK: Layout

    private struct Layout {
        var scale: Scale
        var width: Double
        var height: Double
        var drawing: PlanGenerator.Drawing
        /// Where the plan goes, points.
        var area: Rect2
        var notesArea: Rect2?
        var notes: [NoteLine]
        var columns: Int
        var notesAtSide: Bool
        var legend: [LegendItem]
        var legendHeight: Double
    }

    private static func bestLayout(
        level: LevelGeometry, options: PlanGenerator.Options, sheet: PlanSheetOptions, scale: Scale, notes: [PlanKeyNote]
    ) -> Layout? {
        let k = pointsPerMeter(denominator: scale.denominator)
        let small = sheet.minimumTextSize
        var sized = options
        sized.labelTextHeight = max(10, small) / k
        sized.minimumLabelHeight = small / k
        sized.dimensionTextHeight = small / k
        sized.tagTextHeight = small / k
        sized.dimensionLaneStart = 14 / k
        sized.dimensionLaneStep = 19 / k
        sized.dimensionOffset = 20 / k
        let drawing = PlanGenerator.drawing(for: level, options: sized)
        let content = (drawing.extent.width * k, drawing.extent.height * k)

        let sides = sheet.paper.sides
        let wide = drawing.extent.width > drawing.extent.height
        let shapes: [Bool]
        switch sheet.orientation {
        case .automatic: shapes = wide ? [true, false] : [false, true]
        case .portrait: shapes = [false]
        case .landscape: shapes = [true]
        }
        let legend = legendItems(for: drawing.scene, level: level, options: sized)
        // Notes run down the right of a wide page and along the bottom of a
        // tall one; whichever way, the plan gets the larger scale.
        let texts = noteTexts(notes: notes, unsized: options.showRoomDimensions && options.showRoomLabels ? drawing.unsized : [],
                              options: sized)
        let brief = texts.count <= 3
        for (landscape, sideNotes) in shapes.flatMap({ $0 ? [($0, !brief), ($0, brief)] : [($0, false)] }) {
            let width = landscape ? sides.long : sides.short, height = landscape ? sides.short : sides.long
            let inner = width - 2 * margin
            let legendRows = legendLayout(legend, width: inner - legendLeft(level, options: options, k: k) - 12, size: small).rows
            let legendHeight = max(34, Double(legendRows) * (small + 6) + 12)
            var area = Rect2(minX: margin + 6, minY: margin + titleHeight + legendHeight,
                             maxX: width - margin - 6, maxY: height - margin - 6)

            var noteArea: Rect2? = nil
            var lines: [NoteLine] = []
            var columns = 1
            if !texts.isEmpty {
                if sideNotes {
                    let column = 168.0
                    lines = wrapped(texts, width: column - 16, size: small)
                    guard Double(lines.count) * (small + 3) + 10 <= area.height else { continue }
                    noteArea = Rect2(minX: area.maxX - column, minY: area.minY, maxX: area.maxX, maxY: area.maxY)
                    area.maxX -= column + 4
                } else {
                    columns = brief ? 1 : 2
                    lines = wrapped(texts, width: (inner - 24) / Double(columns) - 8, size: small)
                    let rows = brief ? Double(lines.count) : (Double(lines.count) / 2).rounded(.up) + 1
                    let need = rows * (small + 3) + 12
                    noteArea = Rect2(minX: area.minX, minY: area.minY, maxX: area.maxX, maxY: area.minY + need)
                    area.minY += need + 2
                }
            }
            guard content.0 <= area.width, content.1 <= area.height else { continue }
            return Layout(scale: scale, width: width, height: height, drawing: drawing, area: area,
                          notesArea: noteArea, notes: lines, columns: columns, notesAtSide: sideNotes, legend: legend, legendHeight: legendHeight)
        }
        return nil
    }

    private static func compose(
        _ layout: Layout, level: LevelGeometry, options: PlanGenerator.Options, sheet: PlanSheetOptions
    ) -> PlanScene {
        let k = pointsPerMeter(denominator: layout.scale.denominator)
        // The plan does not move: DXF and every later edit share its origin.
        // The page is laid around it, with the drawing centered in its space.
        let center = layout.drawing.extent.center
        let origin = center - Vec2(layout.area.center.x, layout.area.center.y) / k
        var out: [PlanPrimitive] = []
        let pen = PagePen(scale: k, origin: origin) { out.append($0) }

        drawFrame(sheet.titleBlock, width: layout.width, height: layout.height,
                  scaleText: "Scale \(layout.scale.text)|Print at 100% on \(sheet.paper.shortName)",
                  minimum: sheet.minimumTextSize, pen: pen)
        let strip = Rect2(minX: margin, minY: margin + titleHeight, maxX: layout.width - margin,
                          maxY: margin + titleHeight + layout.legendHeight)
        drawStrip(layout, strip: strip, level: level, options: options, k: k, size: sheet.minimumTextSize, pen: pen)
        if let area = layout.notesArea { drawNotes(layout, area: area, size: sheet.minimumTextSize, pen: pen) }

        var layers = layout.drawing.scene.layers.filter { $0.kind != .decor }
        layers.append(PlanLayer(kind: .decor, primitives: out))
        return PlanScene(
            layers: layers,
            bounds: Rect2(minX: origin.x, minY: origin.y,
                          maxX: origin.x + layout.width / k, maxY: origin.y + layout.height / k),
            levelName: level.name,
            sheet: PlanSheetInfo(pageWidth: layout.width, pageHeight: layout.height,
                                 scaleDenominator: layout.scale.denominator, scaleText: layout.scale.text))
    }

    // MARK: Drawing in points

    /// Draws page furniture in points, y up from the bottom left corner.
    private struct PagePen {
        var scale: Double
        var origin: Vec2
        var emit: (PlanPrimitive) -> Void

        func at(_ x: Double, _ y: Double) -> Vec2 { origin + Vec2(x, y) / scale }
        func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, _ pen: PlanPen = .sheetFrame) {
            emit(.line(a: at(x0, y0), b: at(x1, y1), pen: pen))
        }
        func box(_ r: Rect2, fill: PlanFill = .none, _ pen: PlanPen? = .sheetFrame) {
            emit(.polygon(points: [at(r.minX, r.minY), at(r.maxX, r.minY), at(r.maxX, r.maxY), at(r.minX, r.maxY)],
                          fill: fill, outline: pen))
        }
        /// Text shrunk to its column, never below `minimum`; past that it is
        /// cut with an ellipsis rather than run into the next cell.
        func text(_ string: String, _ x: Double, _ y: Double, size: Double, width: Double, minimum: Double,
                  pen: PlanPen = .text, centered: Bool = false) {
            var string = string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !string.isEmpty, width > 0 else { return }
            var size = size
            // Bold runs about a tenth wider than the metrics assume.
            let width = pen == .sheetTitle ? width * 0.90 : width
            if let fit = PlanTextMetrics.heightToFit(string, maxWidth: width) { size = max(min(size, fit), minimum) }
            while PlanTextMetrics.width(string, height: size) > width + 0.5, string.count > 2 {
                string = String(string.dropLast(string.hasSuffix("...") ? 4 : 1)).trimmingCharacters(in: .whitespaces) + "..."
            }
            emit(.text(string: string, position: at(x, y), height: size / scale, rotation: 0,
                       anchor: centered ? .center : .leftCenter, pen: pen))
        }
    }

    private static func drawFrame(
        _ block: PlanTitleBlock, width: Double, height: Double, scaleText: String, minimum: Double, pen: PagePen
    ) {
        let left = margin, right = width - margin, bottom = margin, top = margin + titleHeight
        pen.box(Rect2(minX: left, minY: bottom, maxX: right, maxY: height - margin))
        pen.line(left, top, right, top)
        let span = right - left
        let stops = [0, 0.27, 0.56, 0.80, 1].map { left + span * $0 }
        for x in stops.dropFirst().dropLast() { pen.line(x, bottom, x, top) }

        func column(_ index: Int, _ rows: [(text: String, size: Double, pen: PlanPen)]) {
            let rows = rows.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            let x = stops[index] + 7, room = stops[index + 1] - stops[index] - 14
            let total = rows.reduce(0.0) { $0 + $1.size * 1.42 }
            var y = (bottom + top) / 2 + total / 2
            for row in rows {
                y -= row.size * 1.42 / 2
                pen.text(row.text, x, y, size: row.size, width: room, minimum: minimum, pen: row.pen)
                y -= row.size * 1.42 / 2
            }
        }
        // Who drew it, whose property it is, what it shows, which sheet.
        // Phone and email share a line only when they fit on one.
        let contact = block.contact.components(separatedBy: "·").map { $0.trimmingCharacters(in: .whitespaces) }
        column(0, [(block.preparedBy, 10.5, .sheetTitle)]
            + contact.prefix(3).map { ($0, 7.2, .text) }
            + [(block.license ?? "", 7.2, .text)])
        column(1, [(block.projectName, 10.5, .sheetTitle), (block.address, 7.5, .text),
                   (block.clientName.map { $0.isEmpty ? "" : "Client: \($0)" } ?? "", 7.5, .text),
                   (block.note, 7.2, .annotation)])
        column(2, [(block.planTitle, 10.5, .sheetTitle), (block.levelName ?? "", 7.5, .text),
                   (block.totalArea.isEmpty ? "" : "Floor area \(block.totalArea)", 7.5, .text)])
        column(3, [(block.sheetNumber ?? "", 15, .sheetTitle), (block.dateText, 7.5, .text)]
            + scaleText.split(separator: "|").map { (String($0), 7.2, .text) })
    }

    // MARK: North, scale bar and legend

    private struct LegendItem {
        enum Swatch { case wall, new, demolished, door, window, note, photo, dimension }
        var swatch: Swatch
        var text: String
    }

    private static func legendItems(for scene: PlanScene, level: LevelGeometry, options: PlanGenerator.Options) -> [LegendItem] {
        var items: [LegendItem] = []
        let drawn = { (kind: PlanLayerKind) in !(scene.layer(kind)?.primitives.isEmpty ?? true) }
        if drawn(.demolition) || drawn(.newConstruction) { items.append(LegendItem(swatch: .wall, text: "Existing to stay")) }
        if drawn(.demolition) { items.append(LegendItem(swatch: .demolished, text: "Remove")) }
        if drawn(.newConstruction) { items.append(LegendItem(swatch: .new, text: "New work")) }
        if !options.openingMarks.isEmpty {
            let shown = level.walls.flatMap(\.openings).filter { PlanGenerator.includeElement($0.changeStatus, mode: options.mode) }
            if shown.contains(where: { $0.kind != .window }) { items.append(LegendItem(swatch: .door, text: "Door or opening, see schedule")) }
            if shown.contains(where: { $0.kind == .window }) { items.append(LegendItem(swatch: .window, text: "Window")) }
        }
        if !options.keyNotes.isEmpty { items.append(LegendItem(swatch: .note, text: "Work note")) }
        if drawn(.photos) { items.append(LegendItem(swatch: .photo, text: "Photo taken here")) }
        if options.showDimensions, options.dimensionDetail == .trade {
            // Only claim faces where the faces are known.
            let faces = level.walls.allSatisfy { $0.thicknessSource != nil }
            items.append(LegendItem(swatch: .dimension, text: faces
                ? "Openings to jambs, partitions to centerlines, overall to outside faces. Room sizes are clear, face to face."
                : "Openings to jambs, everything else to the wall lines as captured. Wall thickness was not measured."))
        }
        return items
    }

    private static func legendLayout(_ items: [LegendItem], width: Double, size: Double)
        -> (rows: Int, places: [(x: Double, row: Int, lines: [String])]) {
        var places: [(x: Double, row: Int, lines: [String])] = []
        var x = 0.0, row = 0
        for item in items {
            let lead = item.swatch == .dimension ? 0.0 : 21.0
            let need = lead + PlanTextMetrics.width(item.text, height: size) + 14
            if x > 0, x + need > width { x = 0; row += 1 }
            if need > width {
                let lines = wrap(item.text, width: width - lead, size: size)
                places.append((x, row, lines))
                row += lines.count - 1
                x = width
            } else {
                places.append((x, row, [item.text]))
                x += need
            }
        }
        return (items.isEmpty ? 0 : row + 1, places)
    }

    /// Room the north arrow and scale bar take at the left of the strip.
    private static func legendLeft(_ level: LevelGeometry, options: PlanGenerator.Options, k: Double) -> Double {
        (level.northAngle == nil ? 10 : 38) + barLength(options.formatter, k: k).points + 22
    }

    /// A bar long enough to be useful and short enough to leave the legend room.
    private static func barLength(_ formatter: UnitFormatter, k: Double) -> (points: Double, units: Int, meters: Double) {
        let imperial = formatter.system == .feetInches || formatter.system == .decimalFeet
        let unit = imperial ? UnitConstants.metersPerFoot : 1.0
        let choices = imperial ? [2, 4, 8, 16, 32, 64] : [1, 2, 4, 10, 20]
        let units = choices.last { Double($0) * unit * k <= 110 } ?? choices[0]
        return (Double(units) * unit * k, units, unit)
    }

    private static func drawStrip(
        _ layout: Layout, strip: Rect2, level: LevelGeometry, options: PlanGenerator.Options, k: Double,
        size: Double, pen: PagePen
    ) {
        let middle = strip.center.y
        var x = strip.minX + 10
        if let north = level.northAngle {
            let c = Vec2(x + 13, middle - 3), r = 10.0
            func turned(_ dx: Double, _ dy: Double) -> Vec2 {
                let v = Vec2(dx, dy).rotated(by: north)
                return pen.at(c.x + v.x, c.y + v.y)
            }
            pen.emit(.circle(center: pen.at(c.x, c.y), radius: r / k, pen: .tag, filled: false))
            pen.emit(.polygon(points: [turned(0, r * 0.95), turned(-3.6, -r * 0.6), turned(0, -r * 0.25), turned(3.6, -r * 0.6)],
                              fill: .wallPoche, outline: nil))
            let n = Vec2(0, r + size * 0.72).rotated(by: north)
            pen.text("N", c.x + n.x, c.y + n.y, size: size, width: 20, minimum: size, pen: .tag, centered: true)
            x += 28
        }
        let bar = barLength(options.formatter, k: k)
        let y = middle - 5
        let quarter = bar.points / 4
        for i in 0..<4 {
            pen.box(Rect2(minX: x + quarter * Double(i), minY: y, maxX: x + quarter * Double(i + 1), maxY: y + 3.5),
                    fill: i % 2 == 0 ? .wallPoche : .paper, .tag)
        }
        let imperial = options.formatter.system == .feetInches || options.formatter.system == .decimalFeet
        pen.text("0", x, y + 10, size: size, width: 30, minimum: size, pen: .tag, centered: true)
        pen.text(imperial ? "\(bar.units / 2)'" : "\(Double(bar.units) / 2 == Double(bar.units / 2) ? "\(bar.units / 2)" : "0.5") m",
                 x + bar.points / 2, y + 10, size: size, width: 40, minimum: size, pen: .tag, centered: true)
        pen.text(imperial ? "\(bar.units)'" : "\(bar.units) m", x + bar.points, y + 10,
                 size: size, width: 40, minimum: size, pen: .tag, centered: true)

        // Legend, reading across from there.
        let left = strip.minX + legendLeft(level, options: options, k: k)
        let laid = legendLayout(layout.legend, width: strip.maxX - left - 12, size: size)
        let step = size + 6
        let first = middle + Double(laid.rows - 1) * step / 2
        for (item, place) in zip(layout.legend, laid.places) {
            let y = first - Double(place.row) * step
            let sx = left + place.x
            drawSwatch(item.swatch, x: sx, y: y, k: k, pen: pen)
            let lead = item.swatch == .dimension ? 0.0 : 21.0
            for (i, line) in place.lines.enumerated() {
                pen.text(line, sx + lead, y - Double(i) * step, size: size, width: 600, minimum: size)
            }
        }
    }

    private static func drawSwatch(_ swatch: LegendItem.Swatch, x: Double, y: Double, k: Double, pen: PagePen) {
        let wall = Rect2(minX: x, minY: y - 2.6, maxX: x + 16, maxY: y + 2.6)
        func ring(_ sides: Int, _ radius: Double, turn: Double = 0) {
            pen.emit(.polygon(points: (0..<sides).map {
                let a = turn + 2 * .pi * Double($0) / Double(sides)
                return pen.at(x + 9 + cos(a) * radius, y + sin(a) * radius)
            }, fill: .paper, outline: .tag))
        }
        switch swatch {
        case .wall: pen.box(wall, fill: .wallPoche, .wallOutline)
        case .new: pen.box(wall, fill: .wallNewPoche, .wallNew)
        case .demolished: pen.box(wall, fill: .none, .wallDemolished)
        case .door: ring(24, 5)
        case .window: ring(6, 5.4)
        case .note: ring(4, 6, turn: .pi / 4)
        case .photo: pen.emit(.circle(center: pen.at(x + 9, y), radius: 5 / k, pen: .photoMarker, filled: false))
        case .dimension: break
        }
    }

    // MARK: Notes

    private struct NoteLine {
        enum Kind { case heading, first, more }
        var kind: Kind
        var number: String
        var text: String
    }

    private static func noteTexts(
        notes: [PlanKeyNote], unsized: [RoomShape], options: PlanGenerator.Options
    ) -> [NoteLine] {
        var out: [NoteLine] = []
        if !notes.isEmpty {
            out.append(NoteLine(kind: .heading, number: "",
                                text: options.mode == .demolition ? "Demolition notes" : "New work notes"))
            out += notes.map { NoteLine(kind: .first, number: "\($0.number)", text: $0.text) }
        }
        let general = PlanKeyNotes.general(for: options.mode)
        if !notes.isEmpty, !general.isEmpty {
            out.append(NoteLine(kind: .heading, number: "", text: "Before work starts"))
            out += general.map { NoteLine(kind: .first, number: "", text: $0) }
        }
        if !unsized.isEmpty {
            // Too small to carry a readable size at this scale.
            out.append(NoteLine(kind: .heading, number: "", text: "Clear sizes of small rooms"))
            out.append(NoteLine(kind: .first, number: "", text: unsized.map { room in
                [room.name, PlanGenerator.sizeText(for: room, options: options)].compactMap { $0 }.joined(separator: " ")
            }.joined(separator: ";  ")))
        }
        return out
    }

    private static func wrapped(_ lines: [NoteLine], width: Double, size: Double) -> [NoteLine] {
        lines.flatMap { line -> [NoteLine] in
            if line.kind == .heading { return [line] }
            let indent = line.number.isEmpty ? 0.0 : 18.0
            return wrap(line.text, width: width - indent, size: size).enumerated().map { i, text in
                NoteLine(kind: i == 0 ? .first : .more, number: i == 0 ? line.number : (line.number.isEmpty ? "" : " "), text: text)
            }
        }
    }

    static func wrap(_ text: String, width: Double, size: Double) -> [String] {
        var lines: [String] = []
        var current = ""
        // A size stays on one line: "9' 5 7/8" broken after the feet reads
        // as two measurements.
        var words: [String] = []
        for word in text.split(separator: " ").map(String.init) {
            if let last = words.last, last.hasSuffix("'") || (word.contains("/") && last.last?.isNumber == true) {
                words[words.count - 1] = last + " " + word
            } else {
                words.append(word)
            }
        }
        for word in words {
            let next = current.isEmpty ? word : current + " " + word
            if !current.isEmpty, PlanTextMetrics.width(next, height: size) > width {
                lines.append(current)
                current = word
            } else {
                current = next
            }
        }
        if !current.isEmpty { lines.append(current) }
        return lines.isEmpty ? [""] : lines
    }

    private static func drawNotes(_ layout: Layout, area: Rect2, size: Double, pen: PagePen) {
        let step = size + 3
        let columnWidth = area.width / Double(layout.columns)
        if layout.notesAtSide {
            pen.line(area.minX, area.minY, area.minX, area.maxY)
        } else {
            pen.line(margin, area.maxY, layout.width - margin, area.maxY)
        }
        // Break columns at a note, not in the middle of one.
        var perColumn = Int((Double(layout.notes.count) / Double(layout.columns)).rounded(.up))
        while layout.columns > 1, perColumn < layout.notes.count, layout.notes[perColumn].kind == .more { perColumn += 1 }
        if layout.columns > 1, perColumn < layout.notes.count, perColumn > 1, layout.notes[perColumn - 1].kind == .heading { perColumn -= 1 }
        for (i, line) in layout.notes.enumerated() {
            let column = layout.columns > 1 && i >= perColumn ? 1 : 0
            let row = column == 1 ? i - perColumn : i
            let x = area.minX + Double(column) * columnWidth + 8
            let y = area.maxY - 8 - (Double(row) + 0.5) * step
            let width = columnWidth - 12
            switch line.kind {
            case .heading:
                pen.text(line.text, x, y, size: size + 0.5, width: width, minimum: size, pen: .sheetTitle)
            case .first, .more:
                let indent = line.number.isEmpty ? 0.0 : 18.0
                pen.text(line.number, x, y, size: size, width: 16, minimum: size, pen: .tag)
                pen.text(line.text, x + indent, y, size: size, width: width - indent, minimum: size)
            }
        }
    }
}
