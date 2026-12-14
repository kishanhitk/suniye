import SwiftUI

/// A handle on the Suniye keyboard's top edge sets the keyboard height. While this screen's field
/// has focus, the keyboard follows the setting.
struct KeyboardHeightView: View {
    @State private var text = ""
    @AppStorage(KeyboardHeightSetting.key, store: AppGroup.defaults) private var setting = 1.0
    /// The setting and the key rows' height when the drag began.
    @GestureState private var drag: (start: Double, rowsHeight: CGFloat)?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Drag the handle up or down.")
                    .font(.system(size: 17))
                    .foregroundStyle(Palette.secondary)
                PracticeField(text: $text, contentType: .suniyeKeyboardHeight)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            Spacer(minLength: 0)
            handle
        }
        .navigationTitle("Keyboard height")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var handle: some View {
        ZStack {
            HStack {
                Button("Reset") { setting = 1 }
                    .tint(.primary)
                    .disabled(setting == 1)
                Spacer(minLength: 0)
                Text(percent)
                    .monospacedDigit()
                    .foregroundStyle(Palette.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 20)
            Capsule()
                .fill(Palette.tertiary)
                .frame(width: 36, height: 5)
                .frame(width: 120, height: 44)
                .contentShape(Rectangle())
                .accessibilityElement()
                .accessibilityLabel("Keyboard height")
                .accessibilityValue(percent)
                .accessibilityAdjustableAction { direction in
                    set(setting + (direction == .increment ? 0.05 : -0.05))
                }
        }
        .frame(height: 44)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .updating($drag) { value, state, _ in
                    let begin = state ?? (setting, rowsHeight)
                    state = begin
                    set(begin.start - value.translation.height / begin.rowsHeight)
                }
        )
    }

    private var percent: String {
        setting.formatted(.percent.precision(.fractionLength(0)))
    }

    private func set(_ value: Double) {
        let nearest = Double(KeyboardHeightSetting.nearest(value))
        if nearest != setting { setting = nearest }
    }

    /// The keyboard's key rows at Apple's height on this iPhone, upright. With it, a drag moves the
    /// keyboard's top edge with the finger.
    private var rowsHeight: CGFloat {
        let screen = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.bounds.size ?? .zero
        var metrics = KeyboardMetrics(
            width: min(screen.width, screen.height),
            screenLength: max(screen.width, screen.height),
            landscape: false
        )
        metrics.numberRow = SharedSetting.numberRow.isOn
        return metrics.appleRowsHeight
    }
}
