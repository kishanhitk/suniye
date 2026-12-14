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
