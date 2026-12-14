import SwiftUI

/// Setup: add the Suniye keyboard with Full Access in Settings.
struct AddKeyboardStep: View {
    let openSettings: () -> Void

    private let steps: [LocalizedStringResource] = ["Tap Keyboards", "Turn on Suniye", "Turn on Allow Full Access"]

    var body: some View {
        VStack(spacing: 0) {
            SetupTitle("Dictate anywhere", detail: "Add the Suniye keyboard in Settings.")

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
            .setupCard()
            .padding(.top, 34)

            Text("Full Access lets Suniye use the microphone in other apps.")
                .font(.system(size: 13))
                .foregroundStyle(Palette.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.top, 12)

            Spacer(minLength: 24)

            Button("Open Settings", action: openSettings)
                .buttonStyle(PrimaryButtonStyle())
                .padding(.bottom, SetupLayout.bottomInset)
        }
    }
}
