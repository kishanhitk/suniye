import AppKit
import SwiftUI

/// Shows the call card at the top right of the screen, over other apps and
/// full-screen calls, without taking focus.
@MainActor
final class MeetingCallCardPresenter {
    private static let margin: CGFloat = 12
    /// The card enters from the right edge and leaves along it.
    private static let travel: CGFloat = 16
    private static let enterDuration: TimeInterval = 0.25
    private static let exitDuration: TimeInterval = 0.18
    private static let easeOut = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)

    private let meetings: MeetingCoordinator
    private let openSettings: () -> Void
    private var panel: NSPanel?

    init(meetings: MeetingCoordinator, openSettings: @escaping () -> Void) {
        self.meetings = meetings
        self.openSettings = openSettings
    }

    func show(_ card: MeetingCallCard?) {
        dismiss()
        guard let card else { return }
        let hosting = NSHostingController(rootView: MeetingCallCardView(card: card, meetings: meetings, openSettings: openSettings))
        // A .nonactivatingPanel set after init does not stop the click from activating the app, and on macOS 26
        // that activation closes the menu that the click opened.
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentViewController = hosting
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hosting.view.layoutSubtreeIfNeeded()
        panel.setContentSize(hosting.view.fittingSize)

        guard let screen = NSScreen.main else { return }
        let resting = NSPoint(
            x: screen.visibleFrame.maxX - panel.frame.width - Self.margin,
            y: screen.visibleFrame.maxY - panel.frame.height - Self.margin
        )
        panel.setFrameOrigin(NSPoint(x: resting.x + travel, y: resting.y))
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        self.panel = panel
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.enterDuration
            context.timingFunction = Self.easeOut
            panel.animator().alphaValue = 1
            panel.animator().setFrameOrigin(resting)
        }
    }

    private func dismiss() {
        guard let panel else { return }
        self.panel = nil
        let exit = NSPoint(x: panel.frame.origin.x + travel, y: panel.frame.origin.y)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.exitDuration
            context.timingFunction = Self.easeOut
            panel.animator().alphaValue = 0
            panel.animator().setFrameOrigin(exit)
        } completionHandler: {
            panel.orderOut(nil)
        }
    }

    /// Reduce Motion keeps the fade and drops the travel.
    private var travel: CGFloat {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Self.travel
    }
}

struct MeetingCallCardView: View {
    let card: MeetingCallCard
    let meetings: MeetingCoordinator
    let openSettings: () -> Void

    var body: some View {
        Group {
            switch card {
            case let .offer(app, event, _):
                offer(app, event: event, recording: meetings.live?.record.title)
            case let .startedAutomatically(app, cancelEndsAt):
                started(app, cancelEndsAt: cancelEndsAt)
            case let .callEnded(app, silent, _, stopsAt):
                ended(app, silent: silent, stopsAt: stopsAt)
            case let .noSpeech(after, stopsAt):
                noSpeech(after: after, stopsAt: stopsAt)
            case let .fewWords(meetingID, title, recorded):
                fewWords(meetingID: meetingID, title: title, recorded: recorded)
            case let .reminder(event):
                MeetingReminderCard(event: event, recording: meetings.live?.record.title, meetings: meetings, openSettings: openSettings)
            case let .microphoneSwitched(app, from, to, _):
                microphoneSwitched(app, from: from, to: to)
            case let .microphoneOffer(app, from, to, _, _):
                microphoneOffer(app, from: from, to: to)
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
    }

    /// "Record Weekly product sync?" for a call of a calendar event. During
    /// another recording, the card says that a yes stops it.
    private func offer(_ app: MeetingCallApp, event: MeetingEvent?, recording: String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                AppGlyph()
                Heading(
                    title: event.map { "Record \($0.title)?" } ?? "Record this \(app.callName)?",
                    detail: recording.map { "This stops the recording of \($0)." } ?? "\(app.name) is using the microphone."
                )
                Spacer(minLength: 0)
                if recording == nil {
                    Menu {
                        Button("Never Ask for \(app.name)") { meetings.neverAsk(for: app) }
                        Divider()
                        Button("Meeting Settings…", action: openSettings)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("More")
                }
            }
            HStack(spacing: 8) {
                Button {
                    Task { await meetings.recordOfferedCall() }
                } label: {
                    if recording == nil {
                        Label("Record", systemImage: "record.circle")
                    } else {
                        Text("Stop and Record")
                    }
                }
                .buttonStyle(.borderedProminent)
                Button(recording == nil ? "Not Now" : "Keep Recording") { meetings.declineOffer() }
            }
            .controlSize(.large)
            .buttonBorderShape(.roundedRectangle)
        }
        .frame(width: 328, alignment: .leading)
    }

    private func started(_ app: MeetingCallApp, cancelEndsAt: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                AppGlyph()
                Text("Recording \(app.callName)")
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                Button("Cancel") {
                    Task { await meetings.cancelAutomaticRecording() }
                }
                .controlSize(.large)
                .buttonBorderShape(.roundedRectangle)
            }
            CancelTrack(endsAt: cancelEndsAt)
                .accessibilityLabel("Time left to cancel")
        }
        .frame(width: 272, alignment: .leading)
    }

    private func ended(_ app: MeetingCallApp, silent: Bool, stopsAt: Date?) -> some View {
        let title = silent ? "No sound from \(app.name)" : "\(app.name) left the call"
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                AppGlyph()
                if let stopsAt {
                    CountdownHeading(title: title, stopsAt: stopsAt)
                } else {
                    Heading(title: title, detail: "Suniye is still recording.")
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Button(stopsAt == nil ? "Stop Recording" : "Stop Now") {
                    Task { await meetings.stopEndedCall() }
                }
                .buttonStyle(.borderedProminent)
                Button("Keep Recording") { meetings.keepRecording() }
            }
            .controlSize(.large)
            .buttonBorderShape(.roundedRectangle)
        }
        .frame(width: 328, alignment: .leading)
    }

    private func noSpeech(after: TimeInterval, stopsAt: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                AppGlyph()
                CountdownHeading(title: "No speech for \(MeetingDurationText.text(after))", stopsAt: stopsAt)
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Button("Stop Now") {
                    Task { await meetings.stopWithoutSpeech() }
                }
                .buttonStyle(.borderedProminent)
                Button("Keep Recording") { meetings.keepRecording() }
            }
            .controlSize(.large)
            .buttonBorderShape(.roundedRectangle)
        }
        .frame(width: 328, alignment: .leading)
    }

    private func fewWords(meetingID: UUID, title: String, recorded: TimeInterval) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                AppGlyph()
                Heading(title: "Only a few words were recorded", detail: "\(title) · \(MeetingDurationText.text(recorded))")
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Button("Keep Meeting") { meetings.keepMeetingWithFewWords() }
                    .buttonStyle(.borderedProminent)
                Button("Move to Trash") { moveToTrash(meetingID) }
                    .disabled(meetings.record(meetingID).map(meetings.canMoveToTrash) != true)
            }
            .controlSize(.large)
            .buttonBorderShape(.roundedRectangle)
        }
        .frame(width: 328, alignment: .leading)
    }

    private func microphoneSwitched(_ app: MeetingCallApp, from: String, to: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                AppGlyph()
                Heading(
                    title: "Switched to \(to)",
                    detail: "\(app.name) uses this microphone. No speech came from \(from) for 3 minutes."
                )
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Button("OK") { meetings.dismissMicrophoneCard(card: card) }
                    .buttonStyle(.borderedProminent)
                Button("Undo") {
                    Task { await meetings.undoMicrophoneSwitch(card: card) }
                }
            }
            .controlSize(.large)
            .buttonBorderShape(.roundedRectangle)
        }
        .frame(width: 328, alignment: .leading)
    }

    private func microphoneOffer(_ app: MeetingCallApp, from: String, to: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                AppGlyph()
                Heading(title: "No sound from \(from)", detail: "\(app.name) uses \(to).")
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Button("Switch") {
                    Task { await meetings.switchMicrophone(card: card) }
                }
                .buttonStyle(.borderedProminent)
                Button("Not Now") { meetings.dismissMicrophoneCard(card: card) }
            }
            .controlSize(.large)
            .buttonBorderShape(.roundedRectangle)
        }
        .frame(width: 328, alignment: .leading)
    }

    /// The card takes no focus, so a failure is an alert of the app.
    private func moveToTrash(_ id: UUID) {
        MeetingActions.endEditing()
        Task {
            do {
                try await meetings.trashMeetingWithFewWords(id)
            } catch {
                let failure = MeetingActions.trashFailure(error)
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = failure.title
                alert.informativeText = failure.message
                alert.runModal()
            }
        }
    }
}

/// "Weekly product sync", "Starts in 1 min · Zoom", and its buttons.
private struct MeetingReminderCard: View {
    let event: MeetingEvent
    let recording: String?
    let meetings: MeetingCoordinator
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                AppGlyph()
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    Heading(title: event.title, detail: detail(at: context.date))
                }
                Spacer(minLength: 0)
                if recording == nil {
                    menu
                }
            }
            HStack(spacing: 8) {
                Button(recordTitle) {
                    Task { await meetings.recordReminder(joins: true) }
                }
                .buttonStyle(.borderedProminent)
                Button(recording == nil ? "Not Now" : "Keep Recording") { meetings.dismissReminder() }
            }
            .controlSize(.large)
            .buttonBorderShape(.roundedRectangle)
        }
        .frame(width: 328, alignment: .leading)
    }

    private var menu: some View {
        Menu {
            if event.callLink != nil {
                Button("Record Without Joining") {
                    Task { await meetings.recordReminder(joins: false) }
                }
                Button("Join Without Recording") { meetings.joinReminder() }
            }
            Button("Don’t Remind for This Event") { meetings.stopReminding() }
            Divider()
            Button("Meeting Settings…", action: openSettings)
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 16))
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("More")
    }

    private var recordTitle: String {
        switch (recording != nil, event.callLink != nil) {
        case (false, true): return "Join and Record"
        case (false, false): return "Record"
        case (true, true): return "Stop, Join and Record"
        case (true, false): return "Stop and Record"
        }
    }

    /// "Starts in 1 min · Zoom", and during another recording ". This stops
    /// the recording of Weekly product sync."
    private func detail(at date: Date) -> String {
        let time: String
        if event.start > date {
            time = "Starts in \(Int((event.start.timeIntervalSince(date) / 60).rounded(.up))) min"
        } else {
            let passed = Int(date.timeIntervalSince(event.start) / 60)
            time = passed == 0 ? "Starts now" : "Started \(passed) min ago"
        }
        let line = [time, event.callLink?.service.name ?? event.location].compactMap { $0 }.joined(separator: " · ")
        guard let recording else { return line }
        return "\(line). This stops the recording of \(recording)."
    }
}

/// The app icon, as in the main window's sidebar. A macOS icon has a clear
/// margin of 100/1024 of its side around its tile. The margin draws outside
/// the layout frame, so the tile lines up with the buttons under it.
private struct AppGlyph: View {
    private static let side: CGFloat = 30
    private static let margin = side * 100 / 1024

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .frame(width: Self.side, height: Self.side)
            .padding(-Self.margin)
            .accessibilityHidden(true)
    }
}

private struct Heading: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            Text(numbers: detail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// "Recording stops in 30 s.", counted down each second.
private struct CountdownHeading: View {
    let title: String
    let stopsAt: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let seconds = max(0, Int(stopsAt.timeIntervalSince(context.date).rounded(.up)))
            Heading(title: title, detail: "Recording stops in \(seconds) s.")
        }
    }
}

/// Empties at the rate of the time left to cancel.
private struct CancelTrack: View {
    let endsAt: Date
    @State private var fraction: CGFloat = 1

    var body: some View {
        GeometryReader { proxy in
            Capsule()
                .fill(Color.primary.opacity(0.08))
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary)
                        .frame(width: proxy.size.width * fraction)
                }
        }
        .frame(height: 2)
        .onAppear {
            withAnimation(.linear(duration: max(0, endsAt.timeIntervalSinceNow))) {
                fraction = 0
            }
        }
    }
}
