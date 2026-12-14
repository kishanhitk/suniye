import SwiftUI
import UIKit

/// The recorder in a window above the app's own, so that it also covers a sheet or a dialog that
/// the app shows.
final class RecorderWindow {
    private var window: UIWindow?
    /// The app's window that was key before the recorder, and is key again after it.
    private weak var previousKey: UIWindow?

    func show(_ recorder: RemoteRecorder) {
        guard window == nil,
              let scene = UIApplication.shared.connectedScenes.lazy.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .normal + 1
        window.overrideUserInterfaceStyle = .dark
        window.accessibilityViewIsModal = true
        let root = UIViewController()
        window.rootViewController = root
        previousKey = scene.keyWindow
        self.window = window
        window.makeKeyAndVisible()
        let controller = UIHostingController(rootView: RecorderView(recorder: recorder))
        controller.modalPresentationStyle = .fullScreen
        root.present(controller, animated: true)
    }

    func hide() {
        guard let window else { return }
        self.window = nil
        let previousKey = previousKey
        window.rootViewController?.dismiss(animated: true) {
            window.isHidden = true
            previousKey?.makeKey()
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
    }
}
