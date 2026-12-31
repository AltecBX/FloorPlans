import Foundation

// MARK: - Keyed work notes
//
// A demolition or proposed plan is read by the person doing the work. Colour
// shows *where*; the numbered notes beside the drawing say *what*, in words
// that can go straight into a scope of work. Everything here is read off the
// plan's own change marks — nothing is invented.

/// One line of the notes list and the places on the plan it refers to.
public struct PlanKeyNote: Codable, Hashable, Identifiable, Sendable {
    public var number: Int
    public var text: String
    /// Points on the plan carrying this number.
    public var anchors: [Vec2]
    public var id: Int { number }

    public init(number: Int, text: String, anchors: [Vec2]) {
        self.number = number
        self.text = text
        self.anchors = anchors
    }
}

public extension LevelGeometry {
    /// Whether anything on this level is marked to come out or go in. A job
    /// that only swaps a door or a vanity is still a renovation.
    var hasRenovationWork: Bool {
        walls.contains { wall in
            wall.changeStatus != .existing || wall.openings.contains { $0.changeStatus != .existing }
        }
            || fixtures.contains { $0.changeStatus != .existing }
            || rooms.contains { $0.changeStatus != .existing }
    }
}

public enum PlanKeyNotes {

    /// Notes for a demolition or proposed sheet; empty for the other modes.
    /// The same work in several places gets one number, tagged at each.
    public static func notes(
        for level: LevelGeometry,
        mode: PlanRenderMode,
        marks: [UUID: String] = [:],
        formatter: UnitFormatter = UnitFormatter()
    ) -> [PlanKeyNote] {
        guard mode == .demolition || mode == .proposed else { return [] }
        var lines: [(text: String, anchor: Vec2)] = []

        func size(_ opening: WallOpening) -> String {
            "\(formatter.length(opening.width)) x \(formatter.length(opening.height))"
        }
        func named(_ opening: WallOpening) -> String {
            let kind: String
            switch opening.kind {
            case .door:
                let style = opening.resolvedStyle
                kind = style == .hinged ? "door" : "\(style.displayName.lowercased()) door"
            case .window: kind = "window"
            case .opening: kind = "cased opening"
            }
            return marks[opening.id].map { "\(kind) \($0)" } ?? kind
        }

        for wall in level.walls {
            let long = formatter.length(runLength(of: wall, in: level))
            if mode == .demolition, wall.changeStatus == .demolish {
                lines.append(("Remove wall, \(long) long", wall.midpoint))
                continue
            }
            if mode == .proposed, wall.changeStatus == .new {
                lines.append(("New wall, \(long) long x \(formatter.length(wall.height)) high", wall.midpoint))
            }
            guard wall.changeStatus != .demolish else { continue }
            for opening in wall.openings {
                let at = wall.point(atOffset: opening.centerOffset)
                switch (mode, opening.changeStatus) {
                case (.demolition, .demolish):
                    lines.append(("Remove \(named(opening)) and frame", at))
                case (.demolition, .new) where wall.changeStatus == .existing:
                    lines.append(("Cut wall for new \(named(opening)), \(size(opening))", at))
                case (.proposed, .new):
                    lines.append(("New \(named(opening)), \(size(opening))", at))
                case (.proposed, .demolish) where !isReplaced(opening, on: wall):
                    lines.append(("Close up opening of removed \(named(opening)), finish both sides", at))
                default:
                    break
                }
            }
        }
        for fixture in level.fixtures {
            if mode == .demolition, fixture.changeStatus == .demolish {
                lines.append(("Remove \(fixture.displayName.lowercased())", fixture.center))
            } else if mode == .proposed, fixture.changeStatus == .new {
                // Somebody may well have named it "New vanity" already.
                var name = fixture.displayName.lowercased()
                if name.hasPrefix("new ") { name.removeFirst(4) }
                lines.append(("New \(name)", fixture.center))
            }
        }

        var notes: [PlanKeyNote] = []
        for line in lines {
            if let i = notes.firstIndex(where: { $0.text == line.text }) {
                notes[i].anchors.append(line.anchor)
            } else {
                notes.append(PlanKeyNote(number: notes.count + 1, text: line.text, anchors: [line.anchor]))
            }
        }
        return notes
    }

    /// Standing notes for a sheet. Cautions every contractor owes the reader,
    /// not claims about this property.
    public static func general(for mode: PlanRenderMode) -> [String] {
        switch mode {
        case .demolition:
            return ["Confirm no wall marked for removal is load-bearing before work starts.",
                    "Locate and make safe plumbing, gas and electrical first."]
        case .proposed:
            return ["Verify sizes on site before ordering or cutting."]
        case .existing, .overlay:
            return []
        }
    }

    /// The length worth quoting: face to face when the wall is one side of a
    /// room, its own length when it is a stub or runs past several.
    private static func runLength(of wall: Wall, in level: LevelGeometry) -> Double {
        if let side = ClearLength.side(of: wall.id, facing: nil, in: level), side.matchesWallEnds { return side.length }
        return wall.length
    }

    /// Whether new work goes in where an opening comes out, so there is no
    /// hole left to close.
    static func isReplaced(_ opening: WallOpening, on wall: Wall) -> Bool {
        closedSpans(of: opening, on: wall).isEmpty
    }

    /// The parts of a removed opening that have to be walled up: what no
    /// remaining or new opening covers.
    static func closedSpans(of opening: WallOpening, on wall: Wall) -> [(from: Double, to: Double)] {
        var spans = [(from: max(0, opening.startOffset), to: min(wall.length, opening.endOffset))]
        for other in wall.openings where other.id != opening.id && other.changeStatus != .demolish {
            spans = spans.flatMap { span -> [(from: Double, to: Double)] in
                [(span.from, min(span.to, other.startOffset)), (max(span.from, other.endOffset), span.to)]
                    .filter { $0.1 - $0.0 > 0.02 }
                    .map { (from: $0.0, to: $0.1) }
            }
        }
        return spans.filter { $0.to - $0.from > 0.02 }
    }
}
