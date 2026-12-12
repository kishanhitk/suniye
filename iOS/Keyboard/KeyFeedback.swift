import UIKit

/// The click and the tap of a key press. The click plays only when the user has keyboard sounds
/// on. No public API reads the keyboard haptic setting, so the tap plays on every press.
final class KeyFeedback {
    private let haptics: UIImpactFeedbackGenerator

    init(view: UIView) {
        haptics = UIImpactFeedbackGenerator(style: .rigid, view: view)
    }

    /// Readies the Taptic Engine, so that the next tap comes with the touch.
    func prepare() {
        haptics.prepare()
    }

    func keyDown() {
        UIDevice.current.playInputClick()
        haptics.impactOccurred(intensity: 0.5)
        haptics.prepare()
    }
}
