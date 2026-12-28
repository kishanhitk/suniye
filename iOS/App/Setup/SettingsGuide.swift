import SwiftUI

/// The Settings screens that turn on the Suniye keyboard, played in a loop at a small scale. They
/// are built from the system list, switch and glass, so they follow the system look in light and
/// dark mode. With Reduce Motion on, the guide shows the finished screen and does not move.
struct SettingsGuide: View {
    /// The step the loop shows, or nil when the loop does not play.
    @Binding var step: SettingsStep?

    /// The size of the drawn Settings screen, in points. The guide scales it to its own width.
    private static let size = CGSize(width: 402, height: 302)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = Phase.appPage
    @State private var touch: Target?
    @State private var visible = true

    /// The drawn Settings screen, in the order the user goes through it.
    private enum Phase: Comparable {
        case appPage
        case keyboardsPage
        case keyboardOn
        case asking
        case allowed
    }

    private enum Target { case keyboards, keyboard, fullAccess, allow }

    var body: some View {
        GeometryReader { proxy in
            settingsScreen
                .scaleEffect(proxy.size.width / Self.size.width, anchor: .topLeading)
        }
        .aspectRatio(Self.size.width / Self.size.height, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Palette.hairline))
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: reduceMotion) {
            if reduceMotion {
                finish()
            } else {
                try? await loop()
            }
        }
    }

    private var settingsScreen: some View {
        let width = Self.size.width
        let pushed = phase >= .keyboardsPage
        return ZStack(alignment: .top) {
            appPage
                .overlay { Color.black.opacity(pushed ? 0.06 : 0) }
                .offset(x: pushed ? -width * 0.3 : 0)
            keyboardsPage
                .offset(x: pushed ? 0 : width)
            NavBar(pushed: pushed)
            if phase == .asking {
                Color.black.opacity(0.2)
                    .transition(.opacity)
                FullAccessAlert(touched: touch == .allow)
                    .frame(maxHeight: .infinity)
                    .transition(.scale(scale: 1.1).combined(with: .opacity))
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Color(uiColor: .systemGroupedBackground))
        .dynamicTypeSize(.large)
    }

    private var appPage: some View {
        List {
            Section {
                IconRow(label: "Search", symbol: "magnifyingglass", tint: .gray) {
                    Chevron()
                }
                .opacity(0.45)
                IconRow(label: "Mobile Data", symbol: "antenna.radiowaves.left.and.right", tint: .green) {
                    SettingsSwitch(isOn: false)
                }
                .opacity(0.45)
                IconRow(label: "Keyboards", symbol: "keyboard", tint: .gray) {
                    Chevron()
                        .overlay { TouchDot(shown: touch == .keyboards) }
                }
                .listRowBackground(touch == .keyboards ? Color(uiColor: .systemGray4) : Color(uiColor: .secondarySystemGroupedBackground))
            } header: {
                Text("Allow Suniye to Access")
                    .font(.body)
                    .textCase(nil)
            }
        }
        .settingsList()
    }

    private var keyboardsPage: some View {
        List {
            Section {
                HStack {
                    Text("Suniye")
                    Spacer(minLength: 0)
                    SettingsSwitch(isOn: phase >= .keyboardOn)
                        .overlay { TouchDot(shown: touch == .keyboard) }
                }
                if phase >= .keyboardOn {
                    IconRow(label: "Allow Full Access", symbol: "keyboard", tint: .gray) {
                        SettingsSwitch(isOn: phase >= .asking)
                            .overlay { TouchDot(shown: touch == .fullAccess) }
                    }
                }
            }
        }
        .settingsList()
    }

    private func loop() async throws {
        while true {
            reset()
            withAnimation(.easeOut(duration: 0.3)) { visible = true }
            try await pause(1.1)
            try await press(.keyboards)
            withAnimation(.smooth(duration: 0.5)) { phase = .keyboardsPage }
            try await pause(0.5)
            step = .turnOnKeyboard
            try await pause(0.7)
            try await press(.keyboard) { phase = .keyboardOn }
            try await pause(0.9)
            step = .turnOnFullAccess
            try await pause(0.6)
            try await press(.fullAccess) { phase = .asking }
            try await pause(1.8)
            try await press(.allow) { phase = .allowed }
            try await pause(2.2)
            withAnimation(.easeOut(duration: 0.3)) { visible = false }
            try await pause(0.35)
        }
    }

    private func press(_ target: Target, then action: () -> Void = {}) async throws {
        withAnimation(.easeOut(duration: 0.15)) { touch = target }
        try await pause(0.35)
        withAnimation(.smooth(duration: 0.3)) {
            touch = nil
            action()
        }
    }

    private func pause(_ seconds: Double) async throws {
        try await Task.sleep(for: .seconds(seconds))
    }

    private func reset() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            phase = .appPage
            touch = nil
            step = .tapKeyboards
        }
    }

    private func finish() {
        phase = .allowed
        touch = nil
        visible = true
        step = nil
    }
}

private extension View {
    func settingsList() -> some View {
        listStyle(.insetGrouped)
            .scrollDisabled(true)
            .scrollContentBackground(.hidden)
            .contentMargins(.top, 54, for: .scrollContent)
            .background(Color(uiColor: .systemGroupedBackground))
    }
}

private struct NavBar: View {
    let pushed: Bool

    var body: some View {
        ZStack {
            Text("Suniye")
                .opacity(pushed ? 0 : 1)
                .offset(x: pushed ? -60 : 0)
            Text("Keyboards")
                .opacity(pushed ? 1 : 0)
                .offset(x: pushed ? 0 : 80)
            HStack {
                Image(systemName: "chevron.left")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular, in: .circle)
                Spacer()
            }
            .padding(.horizontal, 16)
        }
        .font(.headline)
        .frame(height: 54)
    }
}

private struct IconRow<Accessory: View>: View {
    let label: LocalizedStringResource
    let symbol: String
    let tint: Color
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(tint.gradient, in: .rect(cornerRadius: 7, style: .continuous))
            Text(label)
            Spacer(minLength: 0)
            accessory
        }
    }
}

private struct SettingsSwitch: View {
    let isOn: Bool

    var body: some View {
        Toggle(isOn: .constant(isOn)) { EmptyView() }
            .labelsHidden()
    }
}

private struct Chevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.tertiary)
    }
}

private struct TouchDot: View {
    let shown: Bool

    var body: some View {
        Circle()
            .fill(Color.gray.opacity(0.4))
            .overlay(Circle().strokeBorder(.white.opacity(0.75), lineWidth: 1.5))
            .frame(width: 36, height: 36)
            .scaleEffect(shown ? 1 : 0.6)
            .opacity(shown ? 1 : 0)
    }
}

private struct FullAccessAlert: View {
    let touched: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 34, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            Text("Allow Full Access for “Suniye” Keyboards?")
                .font(.headline)
            Text("Full access allows the developer of this keyboard to transmit anything you type, including things you have previously typed with this keyboard. This could include sensitive information such as your credit card number or street address.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(3)
            HStack(spacing: 8) {
                AlertButton(title: "Don’t Allow")
                AlertButton(title: "Allow")
                    .overlay { TouchDot(shown: touched) }
            }
            .padding(.top, 12)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
        .frame(width: 318)
        .background(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.85), in: shape)
        .glassEffect(.regular, in: shape)
    }
}

private struct AlertButton: View {
    let title: LocalizedStringResource

    var body: some View {
        Text(title)
            .font(.body)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Color(uiColor: .tertiarySystemFill), in: .capsule)
    }
}
