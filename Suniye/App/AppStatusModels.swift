import Foundation

enum AttentionSeverity: String {
    case error
    case warning
}

enum AttentionItemFixAction: Equatable {
    case requestMicrophonePermission
    /// Carries the action the tile shows, so a press runs what the user saw.
    case requestAccessibilityPermission(AccessibilityAction)

    var title: String {
        switch self {
        case .requestMicrophonePermission:
            return "Grant Access"
        case .requestAccessibilityPermission(let action):
            return action.dashboardTitle
        }
    }

    var isEnabled: Bool {
        switch self {
        case .requestMicrophonePermission:
            return true
        case .requestAccessibilityPermission(let action):
            return action.isEnabled
        }
    }
}

struct AttentionItem: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let severity: AttentionSeverity
    let recommendedDestination: MainWindowDestination
    let fixAction: AttentionItemFixAction?

    var fixTitle: String? {
        fixAction?.title
    }

    init(id: String, title: String, detail: String, severity: AttentionSeverity, recommendedDestination: MainWindowDestination, fixAction: AttentionItemFixAction? = nil) {
        self.id = id
        self.title = title
        self.detail = detail
        self.severity = severity
        self.recommendedDestination = recommendedDestination
        self.fixAction = fixAction
    }
}
