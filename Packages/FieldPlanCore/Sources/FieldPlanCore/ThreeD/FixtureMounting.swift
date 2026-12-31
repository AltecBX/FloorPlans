import Foundation

/// How high a fixture sits and how tall it is, for anything drawn in 3D.
///
/// The scan measures each object's box, including where its underside is, so
/// an upper cabinet, a mirror or a wall-mounted TV is drawn at the height it
/// was found. Older scans and hand-placed items carry no elevation; they use
/// the category's usual mounting height instead. One table, so the viewer,
/// the report image and the OBJ export put things at the same height.
public enum FixtureMounting {

    public struct Extent: Hashable, Sendable {
        /// Underside above the finished floor, metres.
        public var bottom: Double
        public var height: Double
        public var top: Double { bottom + height }
    }

    /// A scanned underside within this of the floor is the floor: RoomPlan's
    /// boxes wobble by a few centimetres and a sofa should not hover.
    public static let floorSnap = 0.06

    public static func extent(of fixture: FixtureItem) -> Extent {
        let typical = self.typical(for: fixture.category)
        let height = max(fixture.height ?? typical.height, 0.02)
        let bottom: Double
        if let elevation = fixture.elevation, elevation.isFinite {
            bottom = elevation < floorSnap ? 0 : elevation
        } else {
            bottom = typical.bottom
        }
        return Extent(bottom: bottom, height: height)
    }

    /// Typical height and underside height (metres) by category.
    public static func typical(for category: FixtureCategory) -> (height: Double, bottom: Double) {
        switch category {
        case .bathtub: return (0.55, 0)
        case .shower: return (2.0, 0)
        case .toilet: return (0.75, 0)
        case .sink, .vanity: return (0.85, 0)
        case .cabinetBase, .countertop, .island, .stove, .oven, .dishwasher, .washerDryer: return (0.9, 0)
        case .cabinetUpper: return (0.75, 1.4)
        case .refrigerator: return (1.8, 0)
        case .rangeHood: return (0.5, 1.5)
        case .radiator: return (0.6, 0.1)
        case .fireplace: return (1.0, 0)
        case .stairs: return (2.6, 0)
        case .column: return (2.4, 0)
        case .bed: return (0.55, 0)
        case .sofa: return (0.8, 0)
        case .chair: return (0.9, 0)
        case .table: return (0.75, 0)
        case .storage: return (1.8, 0)
        case .television: return (0.7, 0.9)
        case .medicineCabinet: return (0.7, 1.3)
        case .mirror: return (0.9, 1.0)
        case .soffit: return (0.3, 2.1)
        case .custom: return (0.9, 0)
        }
    }

    // MARK: Which way it faces

    /// How a piece is drawn: its turn (radians, counter-clockwise on the plan)
    /// and the width and depth that go with that turn. A piece at zero has its
    /// back toward the bottom of the plan and faces up it.
    public struct Pose: Hashable, Sendable {
        public var rotation: Double
        public var width: Double
        public var depth: Double
    }

    /// Turns a piece so its back is to the wall it stands against, without
    /// ever moving it off the footprint that was measured.
    ///
    /// A scan reports a box with no front. Only the four turns that keep the
    /// box where it is are considered; among those, the one facing away from
    /// the nearest wall wins, unless it would put the back on the wrong side
    /// for the piece: a cabinet run backs onto its long side, a bed and a
    /// toilet onto their short one.
    public static func pose(of fixture: FixtureItem, in level: LevelGeometry) -> Pose {
        let asScanned = Pose(rotation: fixture.rotation, width: fixture.size.x, depth: fixture.size.y)
        guard let shape = backs[fixture.category] else { return asScanned }

        let reach = max(fixture.size.x, fixture.size.y) * 0.75 + 0.35
        var nearest: (distance: Double, away: Vec2)?
        for wall in level.walls where wall.changeStatus != .demolish {
            let closest = GeometryOps.closestPointOnSegment(fixture.center, wall.start, wall.end)
            let distance = fixture.center.distance(to: closest)
            guard distance < reach, distance < nearest?.distance ?? .infinity else { continue }
            let away = fixture.center - closest
            nearest = (distance, away.length > 1e-6 ? away.normalized : wall.direction.perpendicular)
        }
        guard let away = nearest?.away else { return asScanned }

        var best = asScanned
        var bestScore = -Double.infinity
        for quarter in 0..<4 {
            let rotation = fixture.rotation + Double(quarter) * .pi / 2
            let swapped = quarter % 2 == 1
            let pose = Pose(rotation: rotation,
                            width: swapped ? fixture.size.y : fixture.size.x,
                            depth: swapped ? fixture.size.x : fixture.size.y)
            var score = Vec2(0, 1).rotated(by: rotation).dot(away)
            switch shape {
            case .long: if pose.depth > pose.width * 1.15 { score -= 1.5 }
            case .short: if pose.width > pose.depth * 1.15 { score -= 1.5 }
            case .either: break
            }
            if score > bestScore + 1e-9 {
                bestScore = score
                best = pose
            }
        }
        return best
    }

    private enum Back { case long, short, either }

    /// Pieces that stand against a wall, and which side goes against it.
    private static let backs: [FixtureCategory: Back] = [
        .sofa: .long, .cabinetBase: .long, .cabinetUpper: .long, .storage: .long, .television: .long,
        .mirror: .long, .medicineCabinet: .long, .radiator: .long, .fireplace: .long, .bathtub: .long,
        .bed: .short, .toilet: .short,
        .refrigerator: .either, .stove: .either, .oven: .either, .dishwasher: .either, .washerDryer: .either,
        .sink: .either, .vanity: .either, .shower: .either,
    ]
}
