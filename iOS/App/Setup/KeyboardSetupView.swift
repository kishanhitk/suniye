import SwiftUI

/// Setup: add the Suniye keyboard and turn on Full Access in Settings.
struct KeyboardSetupView: View {
    @Environment(\.openURL) private var openURL

    private let steps: [LocalizedStringResource] = ["Tap Keyboards", "Turn on Suniye", "Turn on Allow Full Access"]

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Text("Dictate anywhere")
                    .font(.system(size: 28, weight: .semibold))
                    .tracking(-0.5)
                    .foregroundStyle(Palette.ink)
                Text("Add the Suniye keyboard in Settings.")
                    .font(.system(size: 17))
                    .foregroundStyle(Palette.secondary)
            }
            .multilineTextAlignment(.center)
            .padding(.top, 50)

            VStack(spacing: 0) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(spacing: 12) {
                        Text("\(index + 1)")
                            .font(.system(size: 15, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Palette.ink)
                            .frame(width: 28, height: 28)
                            .background(Palette.badge, in: Circle())
                            .accessibilityHidden(true)
                        Text(step)
                            .font(.system(size: 17))
                            .foregroundStyle(Palette.ink)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 56)
                    .overlay(alignment: .top) {
                        if index > 0 {
                            Palette.hairline.frame(height: 1).padding(.leading, 56)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.05), radius: 5, y: 4)
            .padding(.top, 34)

            Text("Full Access lets Suniye use the microphone in other apps.")
                .font(.system(size: 13))
                .foregroundStyle(Palette.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.top, 12)

            Spacer(minLength: 24)

            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .padding(.bottom, 8)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background)
    }
}
