import Foundation

/// The user's current try to grant Accessibility in this run of the app.
enum AccessibilityAttempt: Equatable {
    case none
    /// The app showed the drag helper or opened the Accessibility pane.
    case pending
    /// The helper timed out, or the app became active again with access still off.
    case failed
}

/// The Reset access action in this run of the app.
enum AccessibilityResetState: Equatable {
    case idle
    case running
    /// A reset ran or could not run. A later failed try gets the manual steps,
    /// so a reset that did not remove the entry is not offered again.
    case tried
}

/// What every Accessibility surface offers: the onboarding step, the Settings
/// row and the dashboard tile.
enum AccessibilityAction: Equatable {
    case none
    /// The first-use ask: the drag helper, or the pane when the helper is off.
    case allow
    /// Remove this app's entry with tccutil, then ask again.
    case reset
    case resetRunning
    /// Remove and add the entry by hand in System Settings.
    case manual

    /// The line every surface shows for recovery, or nil for the first-use ask.
    func recoveryHint(appName: String) -> String? {
        switch self {
        case .reset, .resetRunning:
            return "Already on in Settings? Reset access and allow it again."
        case .manual:
            return "Remove \(appName) from the Accessibility list if it is there, add it again with +, then turn it on."
        case .none, .allow:
            return nil
        }
    }

    var dashboardTitle: String {
        switch self {
        case .none, .allow:
            return "Grant Access"
        case .reset, .resetRunning:
            return "Reset access"
        case .manual:
            return "Open System Settings"
        }
    }

    var isEnabled: Bool {
        self != .resetRunning
    }
}

/// The recovery half of the Accessibility state. System Settings can keep an
/// entry whose saved code requirement no longer matches this app: the switch
/// shows on, and macOS ignores it. A past grant or a failed try is the evidence
/// the app has for such an entry.
struct AccessibilityRecovery: Equatable {
    private(set) var attempt: AccessibilityAttempt = .none
    private(set) var reset: AccessibilityResetState = .idle

    func action(granted: Bool, everGranted: Bool) -> AccessibilityAction {
        if granted {
            return .none
        }
        if reset == .running {
            return .resetRunning
        }
        if attempt == .pending {
            return .allow
        }
        if reset == .tried {
            return .manual
        }
        if everGranted || attempt == .failed {
            return .reset
        }
        return .allow
    }

    /// An ask from the first-use action starts a try. During recovery an ask
    /// changes nothing, so the recovery stays on screen.
    mutating func startTry(from action: AccessibilityAction) {
        if action == .allow {
            attempt = .pending
        }
    }

    /// Returns whether a waiting try failed.
    mutating func failTry() -> Bool {
        guard attempt == .pending else {
            return false
        }
        attempt = .failed
        return true
    }

    /// A running reset keeps its state until it finishes.
    mutating func recordGrant() {
        attempt = .none
        if reset != .running {
            reset = .idle
        }
    }

    mutating func beginReset() {
        reset = .running
    }

    /// The reset could not start, for example without a bundle ID.
    mutating func skipReset() {
        reset = .tried
    }

    /// A reset that ran starts a new ask. One that failed leaves the manual steps.
    mutating func finishReset(succeeded: Bool) {
        reset = .tried
        attempt = succeeded ? .pending : .failed
    }
}

/// What `tccutil reset Accessibility <bundle ID>` reported. A nil status means
/// the process did not start. Exit 0 also comes back when there was no entry.
struct AccessibilityEntryResetResult: Equatable, Sendable {
    let status: Int32?
    let output: String

    var succeeded: Bool { status == 0 }
}

enum AccessibilityEntryReset {
    /// Removes the Accessibility entry of `bundleID` only. tccutil resolves the
    /// ID through Launch Services, so an unknown ID fails with exit 64.
    @concurrent
    static func run(bundleID: String) async -> AccessibilityEntryResetResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "Accessibility", bundleID]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
        } catch {
            return AccessibilityEntryResetResult(status: nil, output: error.localizedDescription)
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return AccessibilityEntryResetResult(status: process.terminationStatus, output: text)
    }
}
