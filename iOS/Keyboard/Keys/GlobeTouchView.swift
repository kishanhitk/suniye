import UIKit

/// The touch area of a globe key. iOS shows its keyboard list above the view that reports the
/// globe's touches, so the globe gets its own view on top of the key's look.
final class GlobeTouchView: UIView {
    /// Every touch event, for `handleInputModeList(from:with:)`.
    var onEvent: ((UIView, UIEvent?) -> Void)?
    var onHeld: ((Bool) -> Void)?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        onHeld?(true)
        onEvent?(self, event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        onEvent?(self, event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        onEvent?(self, event)
        onHeld?(false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        onEvent?(self, event)
        onHeld?(false)
    }
}
