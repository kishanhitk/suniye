import SwiftUI

/// The app icon, in the shape that iOS gives it on the Home Screen.
struct SuniyeMark: View {
    let size: CGFloat

    var body: some View {
        Image("SuniyeMark")
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous)
                    .strokeBorder(Palette.hairline, lineWidth: 1)
            }
            .accessibilityHidden(true)
    }
}
