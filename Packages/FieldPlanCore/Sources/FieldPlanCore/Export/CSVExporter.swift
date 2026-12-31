import Foundation

/// CSV schedules for measurements, rooms and takeoff (spec §37).
public enum CSVExporter {

    /// The file as a spreadsheet should receive it. The three-byte mark at the
    /// front is what makes Excel read "José" and "m²" instead of "JosÃ©" and
    /// "mÂ²"; without it Excel assumes the machine's own code page.
    public static func fileData(_ csv: String) -> Data {
        Data([0xEF, 0xBB, 0xBF]) + Data(csv.utf8)
    }

    public static func escape(_ field: String) -> String {
        var field = field
        // A note that starts "- verify width" or "+2 outlets" is a formula to
        // a spreadsheet, and shows up as #NAME?. An apostrophe makes it text.
        // Real numbers, minus sign and all, are left alone.
        if let first = field.unicodeScalars.first, "=+-@\t\r".unicodeScalars.contains(first), Double(field) == nil {
            field = "'" + field
        }
        if field.contains(",") || field.contains("\"") || field.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" }) {
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return field
    }

    public static func row(_ fields: [String]) -> String {
        fields.map(escape).joined(separator: ",") + "\n"
    }

    // MARK: - Quantities a spreadsheet can add up

    /// "192.0 sq ft" is text to a spreadsheet; 192.0 under a heading that says
    /// sq ft is a number. The figure is the one the app shows.
    static func number(_ formatted: String) -> String {
        String(formatted.prefix { $0 != " " })
    }

    static func unit(_ formatted: String) -> String {
        String(formatted.drop { $0 != " " }.dropFirst())
    }

    private struct Units {
        var area: String
        var length: String
        var volume: String

        init(_ formatter: UnitFormatter) {
            area = CSVExporter.unit(formatter.area(1))
            length = CSVExporter.unit(formatter.linearFeet(1))
            volume = CSVExporter.unit(formatter.volume(1))
        }
    }

    // MARK: - Measurement schedule

    public static func measurementSchedule(
        _ measurements: [FieldMeasurementModel],
        roomNames: [UUID: String] = [:],
        formatter: UnitFormatter = UnitFormatter()
    ) -> String {
        var out = row([
            "Name", "Category", "Type", "Value", "Raw Meters", "Source",
            "Verification", "Critical", "Room", "Notes", "Original Value", "Updated",
        ])
        let dateFormatter = ISO8601DateFormatter()
        for m in measurements {
            out += row([
                m.name,
                m.category.displayName,
                m.kind.displayName,
                m.formattedValue(formatter),
                String(format: "%.6f", m.value),
                m.source.displayName,
                m.verification.displayName,
                m.isCritical ? "YES" : "",
                m.roomID.flatMap { roomNames[$0] } ?? "",
                m.notes,
                m.originalValue.map { formatter.length($0) } ?? "",
                dateFormatter.string(from: m.updatedAt),
            ])
        }
        return out
    }

    // MARK: - Room schedule

    public static func roomSchedule(
        levels: [LevelGeometry],
        formatter: UnitFormatter = UnitFormatter()
    ) -> String {
        let units = Units(formatter)
        var out = row([
            "Level", "Room", "Type", "Floor Area (\(units.area))", "Ceiling Area (\(units.area))", "Perimeter (\(units.length))",
            "Ceiling Height", "Gross Wall Area (\(units.area))", "Net Wall Area (\(units.area))", "Window Area (\(units.area))",
            "Door/Opening Area (\(units.area))", "Base Molding (\(units.length))", "Crown Molding (\(units.length))", "Doors", "Windows",
        ])
        for level in levels {
            for room in level.rooms {
                let c = RoomCalculations.compute(room: room, in: level)
                out += row([
                    level.name,
                    room.name,
                    room.type.displayName,
                    number(formatter.area(c.floorArea)),
                    number(formatter.area(c.ceilingArea)),
                    number(formatter.linearFeet(c.perimeter)),
                    c.ceilingHeight.map { formatter.length($0) } ?? "",
                    number(formatter.area(c.grossWallArea)),
                    number(formatter.area(c.netWallArea)),
                    number(formatter.area(c.windowArea)),
                    number(formatter.area(c.doorAndOpeningArea)),
                    number(formatter.linearFeet(c.baseMoldingLength)),
                    number(formatter.linearFeet(c.crownMoldingLength)),
                    String(c.doorCount),
                    String(c.windowCount),
                ])
            }
        }
        return out
    }

    // MARK: - Door and window schedule

    public static func openingSchedule(
        levels: [LevelGeometry],
        formatter: UnitFormatter = UnitFormatter()
    ) -> String {
        var out = row([
            "Mark", "Level", "Kind", "Style", "Width", "Height", "Sill",
            "Rooms", "Hand", "Swings Into", "Wall Thickness", "Status", "Source", "Evidence", "Notes",
        ])
        for r in OpeningSchedule.rows(levels: levels) {
            out += row([
                r.mark,
                r.levelName,
                r.kind.displayName,
                r.style?.displayName ?? "",
                formatter.length(r.width),
                formatter.length(r.height),
                r.kind == .window ? formatter.length(r.sillHeight) : "",
                r.rooms.joined(separator: " / "),
                r.hand ?? "",
                r.swingsInto ?? "",
                formatter.length(r.wallThickness),
                r.changeStatus.displayName,
                r.source.displayName,
                r.evidencePercent.map { "\($0)%" } ?? "",
                r.notes,
            ])
        }
        return out
    }

    // MARK: - Contractor quantities

    public static func contractorQuantities(
        levels: [LevelGeometry],
        formatter: UnitFormatter = UnitFormatter()
    ) -> String {
        let units = Units(formatter)
        var out = row([
            "Level", "Room", "Type", "Floor Area (\(units.area))", "Ceiling Area (\(units.area))", "Ceiling Height",
            "Paintable Wall Area (\(units.area))", "Wall Tile Area to 7' (\(units.area))", "Wainscot Area to 4' (\(units.area))", "Volume (\(units.volume))",
            "Perimeter (\(units.length))", "Baseboard (\(units.length))", "Crown (\(units.length))", "Doors", "Windows", "Openings",
            "Fixtures", "Fixtures Removed", "Wet Room",
        ])
        let summary = ContractorSummary.compute(levels: levels)
        for q in summary.rooms {
            let removed = FixtureCategory.allCases.compactMap { category -> String? in
                guard let n = q.demolishedFixtureCounts[category.rawValue], n > 0 else { return nil }
                return "\(n) \(category.displayName.lowercased())"
            }.joined(separator: ", ")
            out += row([
                q.levelName,
                q.roomName,
                q.roomType.displayName,
                number(formatter.area(q.floorArea)),
                number(formatter.area(q.ceilingArea)),
                q.ceilingHeight.map { formatter.length($0) } ?? "",
                number(formatter.area(q.paintableWallArea)),
                number(formatter.area(q.wallTileArea)),
                number(formatter.area(q.wainscotArea)),
                number(formatter.volume(q.volume)),
                number(formatter.linearFeet(q.perimeter)),
                number(formatter.linearFeet(q.baseboardLength)),
                number(formatter.linearFeet(q.crownLength)),
                String(q.doorCount),
                String(q.windowCount),
                String(q.openingCount),
                q.fixtureSummary,
                removed,
                q.isWetRoom ? "YES" : "",
            ])
        }
        out += row([
            "TOTAL", "", "",
            number(formatter.area(summary.floorArea)),
            number(formatter.area(summary.ceilingArea)),
            "",
            number(formatter.area(summary.paintableWallArea)),
            number(formatter.area(summary.wetWallTileArea)),
            number(formatter.area(summary.wainscotArea)),
            number(formatter.volume(summary.volume)),
            "",
            number(formatter.linearFeet(summary.baseboardLength)),
            number(formatter.linearFeet(summary.crownLength)),
            String(summary.doorCount),
            String(summary.windowCount),
            "",
            summary.fixtureSummary,
            "",
            "",
        ])
        return out
    }

    // MARK: - Takeoff schedule

    public static func takeoffSchedule(_ lines: [TakeoffLine]) -> String {
        var out = row([
            "Category", "Item", "Rooms", "Base Quantity", "Unit",
            "Waste %", "Total Quantity", "Manual Override", "Notes",
        ])
        for line in lines {
            out += row([
                line.category.displayName,
                line.name,
                line.roomNames.joined(separator: "; "),
                String(format: "%.1f", line.baseQuantity),
                line.unit.displayName,
                String(format: "%.0f", line.wastePercent),
                String(format: "%.1f", line.totalQuantity),
                line.isManualOverride ? "YES" : "",
                line.notes,
            ])
        }
        return out
    }
}
