import Foundation

// MARK: - What the scanner saw of a wall
//
// A wall in the model is a centerline with a thickness; what was measured is
// a face. The face is kept beside the wall it became, exactly as captured, so
// that the measurement can always be told from the interpretation: a room's
// size is read off the faces that bound it, a second scan of the far side can
// be paired with the first, and the accuracy record compares the laser with
// what the scanner said rather than with a line in the middle of the wall.

public struct ScannedFace: Codable, Hashable, Sendable {
    /// The scanner's identifier for the surface.
    public var surfaceID: UUID
    /// The capture it came from.
    public var scanID: UUID?
    /// The face as captured, in plan coordinates.
    public var start: Vec2
    public var end: Vec2
    /// Tallest point of the face above its foot.
    public var height: Double
    /// Area of the face when its outline is not a rectangle (a gable end, a
    /// wall under a stair). Nil for a plain rectangle.
    public var area: Double?
    public var confidence: CaptureConfidence

    public init(surfaceID: UUID, scanID: UUID? = nil, start: Vec2, end: Vec2, height: Double,
                area: Double? = nil, confidence: CaptureConfidence = .medium) {
        self.surfaceID = surfaceID
        self.scanID = scanID
        self.start = start
        self.end = end
        self.height = height
        self.area = area
        self.confidence = confidence
    }

    public var length: Double { start.distance(to: end) }
    public var midpoint: Vec2 { start.midpoint(end) }

    /// Share of its length × height the face really covers; 1 for a rectangle.
    public var fill: Double {
        guard let area, length * height > 1e-9 else { return 1 }
        return min(1, max(0, area / (length * height)))
    }

    func moved(_ transform: (Vec2) -> Vec2) -> ScannedFace {
        var result = self
        result.start = transform(start)
        result.end = transform(end)
        return result
    }
}

public extension Wall {

    /// The scanned face on the side of the wall `side` points to, or nil when
    /// that side was never seen. The longest one, when several rooms each
    /// saw a part of it.
    func scannedFace(facing side: Vec2) -> ScannedFace? {
        let normal = direction.perpendicular
        let toward = side.dot(normal) >= 0 ? normal : normal * -1
        return (scannedFaces ?? [])
            // A wall left on its scanned face has the face on both sides.
            .filter { ($0.midpoint - start).dot(toward) >= -0.005 }
            .max { $0.length < $1.length }
    }

    /// Share of length × height that is really wall. Below 1 for a gable end
    /// or any wall whose scanned outline is not a rectangle, so an area taken
    /// as length × height can be corrected by what was captured.
    var profileFill: Double {
        guard let faces = scannedFaces, !faces.isEmpty else { return 1 }
        let boxes = faces.reduce(0) { $0 + $1.length * $1.height }
        guard boxes > 1e-9 else { return 1 }
        return faces.reduce(0) { $0 + $1.length * $1.height * $1.fill } / boxes
    }
}

// MARK: - Things the scan could not settle

/// Something a conversion or merge wants the owner to look at while the
/// property is still in front of them. Stored with the level so it is still
/// there when the plan is opened again.
public struct ScanWarning: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// The walls inside a capture enclose too little of its floor to
        /// split it, so it was kept as one room.
        case roomNotSplit
        /// Rooms recovered from a capture do not add up to its floor.
        case unaccountedArea
        /// Two rooms cover the same floor.
        case overlappingRooms
        /// A wall whose outline is not a rectangle; its height is the peak.
        case nonRectangularWall
        /// An opening wider than the piece of wall found for it.
        case openingWiderThanWall
        case boundaryNotClosed
        /// One capture holding more than one story, drawn on one level.
        case multipleStories
    }

    public var id: UUID
    public var kind: Kind
    public var message: String
    /// The capture it is about.
    public var scanID: UUID?
    public var elementID: UUID?
    public var location: Vec2?
    /// Floor area in question (m²), when the warning is about area.
    public var area: Double?

    public init(id: UUID = UUID(), kind: Kind, message: String, scanID: UUID? = nil,
                elementID: UUID? = nil, location: Vec2? = nil, area: Double? = nil) {
        self.id = id
        self.kind = kind
        self.message = message
        self.scanID = scanID
        self.elementID = elementID
        self.location = location
        self.area = area
    }
}
