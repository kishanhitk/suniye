import SwiftUI
import UIKit

/// The app's colors, from the design canvas, with dark mode pairs.
enum Palette {
    static let ink = dynamic(light: 0x171717, dark: 0xF5F5F5)
    static let secondary = dynamic(light: 0x5C5C5C, dark: 0xA3A3A3)
    static let tertiary = dynamic(light: 0x6B6B6B, dark: 0x8F8F8F)
    static let hairline = dynamic(light: 0xEBEBEB, dark: 0x2A2A2A)
    static let badge = dynamic(light: 0xF2F2F2, dark: 0x262626)
    static let card = dynamic(light: 0xFFFFFF, dark: 0x141414)
    static let background = dynamic(light: 0xFFFFFF, dark: 0x000000)
    static let primary = dynamic(light: 0x171717, dark: 0xF5F5F5)
    static let onPrimary = dynamic(light: 0xFFFFFF, dark: 0x171717)
    static let field = dynamic(light: 0xF7F7F7, dark: 0x1C1C1C)
    static let fieldEdge = dynamic(light: 0xD9D9D9, dark: 0x2E2E2E)
    /// The dark plate of the dictation wave, in both modes.
    static let plate = Color(uiColor: UIColor(rgb: 0x141414))
    static let onPlate = Color(uiColor: UIColor(rgb: 0xFAF5EB))
    static let onPlateSecondary = Color(uiColor: UIColor(rgb: 0xA8A8A8))

    nonisolated private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            UIColor(rgb: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

/// The large black button at the bottom of setup screens.
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(Palette.onPrimary)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Palette.primary, in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
