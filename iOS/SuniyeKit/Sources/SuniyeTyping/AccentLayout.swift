/// Where a long-press panel goes and which character each cell shows, as Apple's keyboard
/// arranges them.
///
/// The list's first character sits over the key and the others follow the list's direction.
/// When the panel must move more than half a cell to stay on screen, the key's character
/// takes the cell over the key and the others alternate right and left of it, starting on
/// the right. When one side is full, the rest go to the other side.
public struct AccentLayout: Equatable, Sendable {
    /// Space between the panel's edge and its outer cells.
    public static let padding = 10.1

    /// The panel's left edge.
    public let minX: Double
    /// A cell is 4 pt wider than the key, or narrower when the panel would not fit.
    public let cellWidth: Double
    /// The characters from left to right.
    public let characters: [String]
    /// Where the character over the key is in `characters`.
    public let baseIndex: Int

    public var width: Double { cellWidth * Double(characters.count) + 2 * Self.padding }

    /// The panel's left and right edges stay within `limits`.
    public init(list: AccentList, keyMidX: Double, keyWidth: Double, limits: ClosedRange<Double>) {
        let count = list.characters.count
        let cellWidth = min(keyWidth + 4, (limits.upperBound - limits.lowerBound - 2 * Self.padding) / Double(count))
        let width = cellWidth * Double(count) + 2 * Self.padding
        let keyCellMinX = keyMidX - cellWidth / 2
        let preferred = list.opensLeft ? keyCellMinX + cellWidth + Self.padding - width : keyCellMinX - Self.padding
        let minX = min(max(preferred, limits.lowerBound), limits.upperBound - width)
        self.minX = minX
        self.cellWidth = cellWidth
        guard abs(minX - preferred) > cellWidth / 2 else {
            characters = list.opensLeft ? list.characters.reversed() : list.characters
            baseIndex = list.opensLeft ? count - 1 : 0
            return
        }
        let base = Self.cell(at: keyMidX, minX: minX, cellWidth: cellWidth, count: count)
        var left: [String] = []
        var right: [String] = []
        for (index, character) in list.characters.dropFirst().enumerated() {
            let rightIsFull = right.count == count - 1 - base
            let leftIsFull = left.count == base
            if !rightIsFull && (leftIsFull || index.isMultiple(of: 2)) {
                right.append(character)
            } else {
                left.append(character)
            }
        }
        characters = left.reversed() + [list.characters[0]] + right
        baseIndex = base
    }

    /// The cell under `x`.
    public func cell(at x: Double) -> Int {
        Self.cell(at: x, minX: minX, cellWidth: cellWidth, count: characters.count)
    }

    private static func cell(at x: Double, minX: Double, cellWidth: Double, count: Int) -> Int {
        min(max(Int(((x - minX - padding) / cellWidth).rounded(.down)), 0), count - 1)
    }
}
