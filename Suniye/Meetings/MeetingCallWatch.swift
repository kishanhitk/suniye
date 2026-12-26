import Foundation

/// A call app or browser that holds the microphone, as call detection
/// reports it.
struct MeetingCallApp: Equatable, Sendable {
    let name: String
    let bundleID: String
    let isBrowser: Bool

    /// "Zoom call", or "call in Chrome" for a browser.
    var callName: String {
        isBrowser ? "call in \(name)" : "\(name) call"
    }

    var title: String {
        callName.prefix(1).uppercased() + callName.dropFirst()
    }
}

/// The apps whose microphone use means a call.
enum MeetingCallApps {
    static let callApps: [String: String] = [
        "us.zoom.xos": "Zoom",
        "com.microsoft.teams2": "Microsoft Teams",
        "com.microsoft.teams": "Microsoft Teams",
        "com.apple.FaceTime": "FaceTime",
        "com.tinyspeck.slackmacgap": "Slack",
        "com.cisco.webexmeetingsapp": "Webex",
        "Cisco-Systems.Spark": "Webex",
        "com.hnc.Discord": "Discord",
        "net.whatsapp.WhatsApp": "WhatsApp",
        "com.skype.skype": "Skype",
        "ru.keepcoder.Telegram": "Telegram",
    ]

    static let browsers: [String: String] = [
        "com.google.Chrome": "Chrome",
        "com.apple.Safari": "Safari",
        "com.microsoft.edgemac": "Microsoft Edge",
        "com.brave.Browser": "Brave",
        "company.thebrowser.Browser": "Arc",
        "org.mozilla.firefox": "Firefox",
        "com.vivaldi.Vivaldi": "Vivaldi",
        "com.operasoftware.Opera": "Opera",
    ]

    /// Processes that capture for an app but do not carry its bundle ID.
    static let hosts: [String: String] = [
        "com.apple.WebKit.GPU": "com.apple.Safari",
        "avconferenced": "com.apple.FaceTime",
    ]

    /// Parts of the window title of a browser tab that is in a call.
    static let meetingTitles = ["meet –", "meet -", "google meet", "zoom meeting", "zoom webinar", "microsoft teams", "| teams", "webex", "jitsi", "whereby"]

    /// The app that a process belongs to. A helper process carries its
    /// app's bundle ID with a suffix, for example "com.google.Chrome.helper".
    static func app(forProcess identifier: String) -> MeetingCallApp? {
        if let bundleID = hosts[identifier] {
            return app(bundleID: bundleID)
        }
        let bundleID = (Array(callApps.keys) + Array(browsers.keys)).first { identifier == $0 || identifier.hasPrefix($0 + ".") }
        return bundleID.flatMap(app(bundleID:))
    }

    static func titleShowsMeeting(_ title: String) -> Bool {
        let lowered = title.lowercased()
        return meetingTitles.contains { lowered.contains($0) }
    }

    private static func app(bundleID: String) -> MeetingCallApp? {
        if let name = callApps[bundleID] {
            return MeetingCallApp(name: name, bundleID: bundleID, isBrowser: false)
        }
        return browsers[bundleID].map { MeetingCallApp(name: $0, bundleID: bundleID, isBrowser: true) }
    }
}

/// A call app or browser that holds the microphone, as one read sees it.
struct MicrophoneUser: Equatable, Sendable {
    let app: MeetingCallApp
    /// The app's audio output runs. It can run and play silence.
    let runsOutput: Bool
}

/// When calls start and end, from reads of the call apps and browsers that
/// hold the microphone.
///
/// - An app's use of the microphone becomes a call after `callAppDelay`: for
///   a call app, or a browser whose window title names a call service. Any
///   other browser needs `browserDelay`.
/// - A call ends when its app releases the microphone.
/// - While a meeting records, it follows one call: the call it started
///   for, or else a call that goes on at its start or starts later. That
///   call also ends when its app's audio output stays off for
///   `silentCallLimit`, counted from the moment the recording follows it.
/// - A recording for a calendar event with a call link follows only a call
///   of that call service. Another call asks, as a new call does.
/// - A call that starts while the followed call goes on asks whether to
///   stop the recording and record it.
/// - A call that the coordinator cannot take now starts again at the next
///   read, with the recording state of that read (`postponeCall`).
/// - After a sleep, the wake starts one call again while it goes on: the
///   newest call that waited for the stop of the sleep, or else the call
///   that the recording followed, or else the call of the offer that the
///   sleep closed.
/// - After the followed call ended, a call that starts waits for the
///   recording to stop, unless the user keeps the recording or the
///   coordinator follows it (`followWaitingCall`): then the recording
///   follows it. Keep Recording ends the wait of every call; a follow ends
///   only the wait of the followed call.
struct MeetingCallWatch {
    static let callAppDelay: TimeInterval = 2
    static let browserDelay: TimeInterval = 20
    static let silentCallLimit: TimeInterval = 120

    enum Event: Equatable {
        /// A call started while no meeting records or while the followed call
        /// goes on, or a call that waited for the recording to stop goes on.
        /// `confirmed` is false for a browser whose window title names no
        /// call service.
        case callStarted(MeetingCallApp, confirmed: Bool)
        /// The recording follows this call from now on.
        case followed(MeetingCallApp)
        /// A call started after the followed call ended, and waits for the
        /// recording to stop.
        case callWaits(MeetingCallApp, confirmed: Bool)
        /// A call that the recording does not follow ended.
        case callEnded(MeetingCallApp)
        /// The call that the recording follows ended at `endedAt`, on the
        /// clock of `update`: when its app released the microphone, or, when
        /// `silent`, when its audio output last ran.
        case recordedCallEnded(MeetingCallApp, endedAt: TimeInterval, silent: Bool)
        /// The audio output of a silent end's call runs again.
        case recordedCallResumed(MeetingCallApp)
    }

    private struct Holder {
        let app: MeetingCallApp
        let since: TimeInterval
        var lastOutput: TimeInterval
        var isCall = false
        var confirmed = false
        /// The call started after the followed call ended.
        var waits = false
        /// The coordinator could not take the call's start.
        var startsAgain = false
    }

    private var holders: [String: Holder] = [:]
    private var isRecording = false
    private var recordedCall: MeetingCallApp?
    /// The call service of the recording's event: nil follows any call.
    private var followedService: MeetingCallService?
    /// When the recording started to follow `recordedCall`: a silent end
    /// counts from then, not from before the recording.
    private var followedSince: TimeInterval = 0
    private var silentEndReported = false
    /// The followed call ended, and the user did not keep the recording.
    private var followedCallEnded = false
    /// The call that starts again after the wake (`systemDidWake()`).
    private var callAfterWake: String?

    /// True while an app holds the microphone.
    var isWatching: Bool {
        !holders.isEmpty
    }

    /// The call that the recording follows while it goes on.
    var followedCall: MeetingCallApp? {
        followedCallEnded ? nil : recordedCall
    }

    /// True while an app's use of the microphone waits for its delay, or a
    /// call waits to start again.
    var isTiming: Bool {
        holders.values.contains { !$0.isCall || $0.startsAgain }
    }

    /// `call` is the call that the new recording is for, or nil: then it
    /// follows a call of `service` that goes on, or of any service.
    mutating func recordingStarted(call: MeetingCallApp?, service: MeetingCallService?, at now: TimeInterval) -> [Event] {
        isRecording = true
        callAfterWake = nil
        followedService = service
        followedCallEnded = false
        stopWaiting()
        if let call {
            follow(call, at: now)
            return []
        }
        recordedCall = nil
        let calls = holders.values.filter { $0.isCall && follows($0.app) }
        guard let first = calls.min(by: { ($0.app.isBrowser ? 1 : 0, $0.since) < ($1.app.isBrowser ? 1 : 0, $1.since) }) else { return [] }
        follow(first.app, at: now)
        return [.followed(first.app)]
    }

    /// With `keepsCallForWake`, the newest waiting call, or else the
    /// followed call, replaces the offered call of the sleep.
    mutating func recordingStopped(keepsCallForWake: Bool = false) {
        if keepsCallForWake, let call = newestWaitingCall?.app ?? followedCall {
            callAfterWake = call.bundleID
        }
        isRecording = false
        recordedCall = nil
        followedService = nil
        followedCallEnded = false
    }

    /// The newest call that waited for the recording to stop and goes on,
    /// as Keep Recording picks it. Call it after `recordingStopped()`.
    mutating func waitingCallStarted() -> [Event] {
        guard !isRecording else { return [] }
        let newest = newestWaitingCall
        stopWaiting()
        return newest.map { [.callStarted($0.app, confirmed: $0.confirmed)] } ?? []
    }

    /// Keep Recording after the followed call ended: the recording follows
    /// the newest call that waits. With none, it follows the next call that
    /// starts, or, after a silent end, the same call.
    mutating func keepRecording(at now: TimeInterval) -> [Event] {
        followedCallEnded = false
        guard let newest = newestWaitingCall else { return [] }
        stopWaiting()
        return followAgain(newest.app, at: now)
    }

    /// The recording follows `app`, a call that waits. The other calls that
    /// wait go on waiting for the recording to stop. Nothing happens when
    /// `app` does not wait.
    mutating func followWaitingCall(_ app: MeetingCallApp, at now: TimeInterval) -> [Event] {
        guard holders[app.bundleID]?.waits == true else { return [] }
        holders[app.bundleID]?.waits = false
        return followAgain(app, at: now)
    }

    private mutating func followAgain(_ app: MeetingCallApp, at now: TimeInterval) -> [Event] {
        followedCallEnded = false
        guard isRecording else { return [] }
        follow(app, at: now)
        return [.followed(app)]
    }

    /// `bundleID` holds the microphone in a confirmed call: its delay ended
    /// and it did not let go since.
    func holdsConfirmedCall(_ bundleID: String) -> Bool {
        holders[bundleID].map { $0.isCall && $0.confirmed } ?? false
    }

    mutating func postponeCall(_ app: MeetingCallApp) {
        guard holders[app.bundleID]?.isCall == true else { return }
        holders[app.bundleID]?.startsAgain = true
    }

    /// Before the stop of the sleep.
    mutating func systemWillSleep(offered: MeetingCallApp?) {
        if let offered {
            callAfterWake = offered.bundleID
        }
    }

    /// The call that the sleep kept starts again at the next read when it
    /// still holds the microphone. The other calls stop waiting.
    mutating func systemDidWake() {
        guard let id = callAfterWake else { return }
        callAfterWake = nil
        stopWaiting()
        guard holders[id]?.isCall == true else { return }
        holders[id]?.startsAgain = true
    }

    /// For a detector that stops reading: the next read starts every timer
    /// again.
    mutating func forgetHolders() {
        holders = [:]
    }

    /// `showsMeeting` reads a browser's window titles; it runs only for a
    /// browser whose use of the microphone is not a call yet.
    mutating func update(_ users: [MicrophoneUser], at now: TimeInterval, showsMeeting: (MeetingCallApp) -> Bool) -> [Event] {
        var events: [Event] = []
        let present = Set(users.map(\.app.bundleID))
        for (id, holder) in holders where !present.contains(id) {
            holders[id] = nil
            if recordedCall?.bundleID == id {
                recordedCall = nil
                followedCallEnded = true
                events.append(.recordedCallEnded(holder.app, endedAt: now, silent: false))
            } else if holder.isCall {
                events.append(.callEnded(holder.app))
            }
        }
        for user in users {
            var holder = holders[user.app.bundleID] ?? Holder(app: user.app, since: now, lastOutput: now)
            if user.runsOutput {
                holder.lastOutput = now
                if silentEndReported, recordedCall?.bundleID == user.app.bundleID {
                    silentEndReported = false
                    followedCallEnded = false
                    events.append(.recordedCallResumed(user.app))
                }
            }
            if !holder.isCall {
                let confirmed = !user.app.isBrowser || showsMeeting(user.app)
                if now - holder.since >= (confirmed ? Self.callAppDelay : Self.browserDelay) {
                    holder.isCall = true
                    holder.confirmed = confirmed
                    events += callStarted(&holder, at: now)
                }
            } else if holder.startsAgain {
                holder.startsAgain = false
                events += callStarted(&holder, at: now)
            }
            holders[user.app.bundleID] = holder
        }
        if let call = recordedCall, !silentEndReported, let holder = holders[call.bundleID] {
            let lastOutput = max(holder.lastOutput, followedSince)
            if now - lastOutput >= Self.silentCallLimit {
                silentEndReported = true
                followedCallEnded = true
                events.append(.recordedCallEnded(call, endedAt: lastOutput, silent: true))
            }
        }
        return events
    }

    private mutating func callStarted(_ holder: inout Holder, at now: TimeInterval) -> [Event] {
        guard isRecording else { return [.callStarted(holder.app, confirmed: holder.confirmed)] }
        if followedCallEnded {
            holder.waits = true
            return [.callWaits(holder.app, confirmed: holder.confirmed)]
        }
        guard recordedCall?.bundleID != holder.app.bundleID else { return [] }
        guard recordedCall == nil, follows(holder.app) else { return [.callStarted(holder.app, confirmed: holder.confirmed)] }
        follow(holder.app, at: now)
        return [.followed(holder.app)]
    }

    private func follows(_ app: MeetingCallApp) -> Bool {
        followedService.map { $0.runs(in: app) } ?? true
    }

    private var newestWaitingCall: Holder? {
        holders.values.filter(\.waits).max { $0.since < $1.since }
    }

    private mutating func stopWaiting() {
        for id in holders.keys {
            holders[id]?.waits = false
        }
    }

    private mutating func follow(_ app: MeetingCallApp, at now: TimeInterval) {
        holders[app.bundleID]?.startsAgain = false
        recordedCall = app
        followedSince = now
        silentEndReported = false
    }
}
