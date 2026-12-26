import AppKit
import Foundation

extension MeetingEnvironment {
    /// The tap API exists from macOS 14.2, but 14.2 and 14.3 ask for a
    /// different permission, so call audio needs 14.4.
    private static var canRecordCallAudio: Bool {
        if #available(macOS 14.4, *) {
            return true
        }
        return false
    }

    @MainActor
    static func live() -> MeetingEnvironment {
        MeetingEnvironment(
            canRecordCallAudio: canRecordCallAudio,
            makeSources: { preferred in
                var sources: [MeetingTrack: MeetingAudioSource] = [.you: MeetingMicCapture(preferredInputDeviceID: preferred)]
                if #available(macOS 14.4, *) {
                    sources[.them] = SystemAudioTap()
                }
                return sources
            },
            freeDiskBytes: {
                let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                return (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                    .volumeAvailableCapacityForImportantUsage
            },
            callPlaysOnSpeakers: {
                guard let output = CoreAudioDeviceCatalog.defaultOutput() else { return true }
                return MeetingCallOutput.playsOnSpeakers(transport: output.transport, dataSource: output.dataSource)
            },
            makeMicrophoneUsers: { CoreAudioMicrophoneUsers() },
            makeCalendar: { EventKitMeetingCalendar() },
            makeReminders: { EventKitMeetingReminders() },
            openURL: { NSWorkspace.shared.open($0) },
            copyText: {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString($0, forType: .string)
            },
            now: Date.init,
            screenIsLocked: {
                // No documented API tells the lock state. A missing key reads
                // as unlocked, so a renamed key only ends the wait.
                guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
                return (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
            }
        )
    }
}

/// Asks before a quit stops the recording.
@MainActor
enum MeetingQuitAlert {
    static func make() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "A meeting is recording"
        alert.informativeText = "Quitting stops the recording. Finish the transcript when you open Suniye again."
        alert.addButton(withTitle: "Keep Recording")
        alert.addButton(withTitle: "Stop and Quit")
        return alert
    }
}


