import UIKit

/// The click and the tap of a key press. The click plays only when the user has keyboard sounds
/// on. No public API reads the iOS keyboard haptics setting, so Suniye's own setting decides the tap.
final class KeyFeedback {
    private let haptics: UIImpactFeedbackGenerator
    private var taps = SharedSetting.keyHapticsDefault

    init(view: UIView) {
        haptics = UIImpactFeedbackGenerator(style: .rigid, view: view)
    }

    /// Reads the setting, and readies the Taptic Engine so that the next tap comes with the touch.
    func prepare() {
        taps = SharedSetting.isOn(SharedSetting.keyHaptics, default: SharedSetting.keyHapticsDefault)
        if taps { haptics.prepare() }
    }

    func keyDown() {
        UIDevice.current.playInputClick()
        guard taps else { return }
        haptics.impactOccurred(intensity: 0.5)
        haptics.prepare()
    }
}
