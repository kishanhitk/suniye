import CoreText
import UIKit

/// Colors and sizes of Apple's keyboard. Dark fills are white over the keyboard's glass, so they
/// follow the app behind it as Apple's do.
enum KeyboardTheme {
    static let key = dynamic(light: UIColor(rgb: 0xFFFFFF), dark: UIColor(white: 1, alpha: 0.16))
    static let ink = dynamic(light: UIColor(rgb: 0x000000), dark: UIColor(rgb: 0xFFFFFF))
    static let keyHeld = dynamic(light: UIColor(rgb: 0xDEDEDE), dark: UIColor(white: 1, alpha: 0.3))
    /// A character key under the finger when the balloon is off.
    static let keyPressed = dynamic(light: UIColor(rgb: 0xC4C5C8), dark: UIColor(white: 1, alpha: 0.44))
    static let functionHeld = dynamic(light: UIColor(rgb: 0xC5C5C9), dark: UIColor(white: 1, alpha: 0.3))
    static let spaceHeld = dynamic(light: UIColor(rgb: 0xF2F2F7), dark: UIColor(white: 1, alpha: 0.22))
    static let bubble = dynamic(light: UIColor(rgb: 0xFFFFFF), dark: UIColor(rgb: 0x505050))
    static let word = dynamic(light: UIColor(rgb: 0x36383C), dark: UIColor(rgb: 0xD7D7D8))
    static let barIcon = UIColor { word.resolvedColor(with: $0).withAlphaComponent(0.7) }
    static let divider = dynamic(light: UIColor(rgb: 0xD0D2D7), dark: UIColor(white: 1, alpha: 0.14))
    static let wordHeld = dynamic(light: UIColor(rgb: 0xEBEDF0), dark: UIColor(white: 1, alpha: 0.1))
    /// The digit in the corner of a top-row letter.
    static let hint = UIColor.secondaryLabel
    static let disabledInk = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.3) : UIColor(white: 0, alpha: 0.3) }
    /// The blue of Apple's return key, the same in light and dark. Increase Contrast makes it pure blue.
    static let primaryKey = UIColor { $0.accessibilityContrast == .high ? UIColor(rgb: 0x0000FF) : UIColor(rgb: 0x007AFF) }

    static let keyRadius: CGFloat = 7.9
    static let bubbleRadius: CGFloat = 12

    nonisolated static func dynamic(light: UIColor, dark: UIColor) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }

    /// Apple's key glyphs are SF Compact, which iOS ships as a font file without a public name.
    /// Without the file, keys use the system font.
    private static let keycapFaces: [CTFontDescriptor] = {
        let url = URL(fileURLWithPath: SystemFiles.root + "/System/Library/Fonts/Core/SFCompact.ttf")
        return CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] ?? []
    }()

    private static func compactFace(named name: String) -> CTFontDescriptor? {
        keycapFaces.first { CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String == name }
    }

    private static let keycapFace = compactFace(named: ".SFCompact-Regular")
    /// Apple draws the number pad's small letters with the display cut. Automatic optical sizing
    /// would pick the wider text cut at 10 pt.
    private static let keycapMediumFace = compactFace(named: ".SFCompact-Medium").map {
        CTFontDescriptorCreateCopyWithAttributes($0, [kCTFontOpticalSizeAttribute: 20] as CFDictionary)
    }

    private static let keycapCaseFace = keycapFace.map(withCaseForms)
    /// Apple draws "#+=" in a heavier grade of the regular cut.
    private static let gradedCaseFace = compactFace(named: ".SFCompact-RegularG2").map(withCaseForms)

    /// Apple's keys show symbols in their case-sensitive forms, which sit at capital height.
    /// The forms leave letters and digits as they are.
    private nonisolated static func withCaseForms(_ face: CTFontDescriptor) -> CTFontDescriptor {
        let caseForms: [CFString: Any] = [kCTFontOpenTypeFeatureTag: "case", kCTFontOpenTypeFeatureValue: 1]
        return CTFontDescriptorCreateCopyWithAttributes(face, [kCTFontFeatureSettingsAttribute: [caseForms]] as CFDictionary)
    }

    static func keycap(size: CGFloat, caseForms: Bool = true) -> UIFont {
        guard let face = caseForms ? keycapCaseFace : keycapFace else { return .systemFont(ofSize: size) }
        return CTFontCreateWithFontDescriptor(face, size, nil) as UIFont
    }

    static func gradedKeycap(size: CGFloat) -> UIFont {
        guard let gradedCaseFace else { return keycap(size: size) }
        return CTFontCreateWithFontDescriptor(gradedCaseFace, size, nil) as UIFont
    }

    static func keycapMedium(size: CGFloat) -> UIFont {
        guard let keycapMediumFace else { return .systemFont(ofSize: size, weight: .medium) }
        return CTFontCreateWithFontDescriptor(keycapMediumFace, size, nil) as UIFont
    }
}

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
    /// The user's keyboard height, as a multiple of Apple's, in steps of 1 percent.
    var heightSetting: CGFloat = 1
    static let heightSettings: ClosedRange<CGFloat> = 0.8...1.3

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

    /// The setting nearest to `value`: in the range, in steps of 1 percent.
    static func heightSetting(nearest value: CGFloat) -> CGFloat {
        min(max((value * 100).rounded() / 100, heightSettings.lowerBound), heightSettings.upperBound)
    }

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
