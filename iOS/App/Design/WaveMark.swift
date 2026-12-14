import SwiftUI

/// The zigzag of the Suniye mark.
nonisolated struct WaveMark: Shape {
    private static let points: [CGPoint] = [
        CGPoint(x: 36, y: 127), CGPoint(x: 67, y: 103), CGPoint(x: 100, y: 143), CGPoint(x: 128, y: 92),
        CGPoint(x: 157, y: 152), CGPoint(x: 189, y: 106), CGPoint(x: 220, y: 126),
    ]
    /// The box of the points, with room for the stroke.
    private static let box = CGRect(x: 28, y: 84, width: 200, height: 76)

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width / Self.box.width, rect.height / Self.box.height)
        var path = Path()
        path.addLines(Self.points.map { point in
            CGPoint(
                x: rect.midX + (point.x - Self.box.midX) * scale,
                y: rect.midY + (point.y - Self.box.midY) * scale
            )
        })
        return path
    }

    /// The stroke width at the mark's size.
    static func lineWidth(for height: CGFloat) -> CGFloat {
        14 * height / box.height
    }
}
