import SwiftUI

/// The steps in Settings that turn on the Suniye keyboard, in order.
enum SettingsStep: CaseIterable {
    case tapKeyboards
    case turnOnKeyboard
    case turnOnFullAccess

    var title: LocalizedStringResource {
        switch self {
        case .tapKeyboards: "Tap Keyboards"
        case .turnOnKeyboard: "Turn on Suniye"
        case .turnOnFullAccess: "Turn on Allow Full Access"
        }
    }
}

/// Setup: add the Suniye keyboard with Full Access in Settings.
struct AddKeyboardStep: View {
    let openSettings: () -> Void

    @State private var shownStep: SettingsStep?

    var body: some View {
        VStack(spacing: 0) {
            SetupTitle("Dictate anywhere", detail: "Add the Suniye keyboard in Settings.")
                .fixedSize(horizontal: false, vertical: true)

            SettingsGuide(step: $shownStep)
                .layoutPriority(1)
                .padding(.top, 28)

            VStack(spacing: 0) {
                ForEach(Array(SettingsStep.allCases.enumerated()), id: \.element) { index, step in
                    let current = step == shownStep
                    HStack(spacing: 12) {
                        Text("\(index + 1)")
                            .font(.system(size: 15, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(current ? Palette.onPrimary : Palette.ink)
                            .frame(width: 28, height: 28)
                            .background(current ? Palette.primary : Palette.badge, in: Circle())
                            .accessibilityHidden(true)
                        Text(step.title)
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
            .animation(.easeOut(duration: 0.2), value: shownStep)
            .setupCard()
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 16)

            Text("Full Access lets Suniye use the microphone in other apps.")
                .font(.system(size: 13))
                .foregroundStyle(Palette.tertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.top, 12)

            Spacer(minLength: 24)

            Button("Open Settings", action: openSettings)
                .buttonStyle(PrimaryButtonStyle())
                .padding(.bottom, SetupLayout.bottomInset)
        }
    }
}
