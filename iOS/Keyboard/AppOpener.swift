import UIKit

/// Opens a URL from the keyboard. iOS gives an extension no public way to open an app, but the
/// responder chain of the keyboard's views ends at the application object, and that object
/// still opens URLs through its Objective-C method.
enum AppOpener {
    private typealias OpenURL = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, (@convention(block) (Bool) -> Void)?) -> Void

    /// False when no application in the chain answers the method, or when iOS did not open the URL.
    static func open(_ url: URL, from responder: UIResponder) async -> Bool {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var next: UIResponder? = responder
        while let current = next {
            if let application = current as? UIApplication, application.responds(to: selector) {
                let open = unsafeBitCast(application.method(for: selector), to: OpenURL.self)
                return await withCheckedContinuation { continuation in
                    open(application, selector, url as NSURL, NSDictionary()) { opened in
                        continuation.resume(returning: opened)
                    }
                }
            }
            next = current.next
        }
        return false
    }
}
