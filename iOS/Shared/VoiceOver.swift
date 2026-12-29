import UIKit

enum VoiceOver {
    /// VoiceOver says the text after what it says now, not over it.
    static func announce(_ text: String) {
        let announcement = NSAttributedString(string: text, attributes: [.accessibilitySpeechQueueAnnouncement: true])
        UIAccessibility.post(notification: .announcement, argument: announcement)
    }
}
