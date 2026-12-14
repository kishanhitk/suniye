import CoreGraphics

/// Key positions for one keyboard: Apple's rows for this iPhone size and orientation, measured
/// on iOS 26.4 from screenshots of Apple's keyboard beside Suniye's in the same field.
struct KeyboardMetrics: Equatable {
    let width: CGFloat
    let landscape: Bool
    /// Row 1's top, from the top of the keyboard's view.
    let rowTop: CGFloat
    private let appleKeyHeight: CGFloat
    private let appleRowGap: CGFloat
    let bottomInset: CGFloat
    let side: CGFloat
    /// The bar's words sit on Apple's prediction line, this far above row 1.
    let barLineAboveRows: CGFloat
    /// Turned, Apple draws key characters this much smaller.
    private let appleGlyphScale: CGFloat
    let gap: CGFloat = 6
    /// A row with the digits 1 to 0 sits above Apple's four rows.
    var numberRow = false
    /// The user's height setting: a multiple of Apple's key rows and row gaps.
    var heightSetting: CGFloat = 1

    /// - Parameter screenLength: the screen's long side, which picks Apple's key plane.
    init(width: CGFloat, screenLength: CGFloat, landscape: Bool) {
        self.width = width
        self.landscape = landscape
        if landscape {
            rowTop = 50
            (appleKeyHeight, side) = switch screenLength {
            case ..<700: (32, 72)
            case ..<830: (28.75, 4)
            default: (82.0 / 3, 4)
            }
            appleRowGap = 8
            bottomInset = 4
            barLineAboveRows = 76.0 / 3
            appleGlyphScale = 0.87
        } else {
            (rowTop, appleKeyHeight, appleRowGap, bottomInset) = switch screenLength {
            case ..<700: (46, 42, 12, 4)
            case ..<830: (137.0 / 3, 45.25, 11, 3)
            case ..<900: (137.0 / 3, 43, 11, 3)
            default: (46, 45, 10.89, 5)
            }
            side = 6.5
            barLineAboveRows = 82.0 / 3
            appleGlyphScale = 1
        }
    }

    /// Before the keyboard has a window: an iPhone 17, upright.
    static let initial = KeyboardMetrics(width: 402, screenLength: 874, landscape: false)

    /// The key rows, the gaps between them, and what the keys show scale by this. The bar and the
    /// gaps between keys in a row keep their size. Turned, the keyboard keeps Apple's height,
    /// because the app's Keyboard height screen does not turn.
    var scale: CGFloat { landscape ? 1 : heightSetting }
    var keyHeight: CGFloat { appleKeyHeight * scale }
    var rowGap: CGFloat { appleRowGap * scale }
    /// Key characters draw at this multiple of Apple's upright size. The letter keyboard's icons
    /// and function key labels use `scale` alone, because Apple does not draw them smaller turned.
    var glyphScale: CGFloat { appleGlyphScale * scale }
    var rowCount: Int { numberRow ? 5 : 4 }
    /// The rows and the gaps between them at Apple's height.
    var appleRowsHeight: CGFloat { CGFloat(rowCount) * appleKeyHeight + CGFloat(rowCount - 1) * appleRowGap }
    var height: CGFloat { rowTop + appleRowsHeight * scale + bottomInset }
    /// The bar is centered on the prediction line, and the keys take the touches below it.
    var barHeight: CGFloat { 2 * (rowTop - barLineAboveRows) }
    var letterWidth: CGFloat { (width - 2 * side - 9 * gap) / 10 }
    var pitch: CGFloat { letterWidth + gap }
    /// Shift and delete: 1.358 letters wide upright, which gives Apple's edges on the 13 mini and
    /// the iPhone 17, and 1.33 letters wide when turned.
    var modifierWidth: CGFloat { (landscape ? 1.33 : 1.358) * letterWidth }
    var blockWidth: CGFloat { (2.5 * pitch - 2 * gap) / 2 }
    var returnWidth: CGFloat { 2.5 * pitch - gap }
    var punctuationWidth: CGFloat { (7 * letterWidth + 2 * gap) / 5 }

    /// Upright, Apple's emoji panel is this much taller than the letters, for its search field.
    var emojiFieldBand: CGFloat { landscape ? 0 : 40.33 }
    /// How much taller Apple's keyboard is with the emoji search open, whose field and row of
    /// results take the bar's place above the letter keys.
    var searchBand: CGFloat { 148.0 / 3 }

    func rowY(_ row: Int) -> CGFloat { rowTop + CGFloat(row) * (keyHeight + rowGap) }
    /// The left edge of a column of row 1, the q to p row.
    func columnX(_ column: Int) -> CGFloat { side + CGFloat(column) * pitch }
    /// The left edge of a centered row as wide as `count` letter keys.
    func rowStart(keys count: Int) -> CGFloat { (width - (CGFloat(count) * letterWidth + CGFloat(count - 1) * gap)) / 2 }
}
