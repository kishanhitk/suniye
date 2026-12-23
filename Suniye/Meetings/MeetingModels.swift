import Foundation
import SuniyeAnalytics

/// The microphone is "You"; the audio of every other app (the call) is "Them".
enum MeetingTrack: String, Codable, CaseIterable, Comparable, Sendable {
    case you
    case them

    /// The call track sorts first, so that lines and chunks with one start
    /// come in the same order everywhere.
    static func < (lhs: MeetingTrack, rhs: MeetingTrack) -> Bool {
        lhs == .them && rhs == .you
    }

    var speakerLabel: String {
        switch self {
        case .you:
            return "You"
        case .them:
            return "Them"
        }
    }
}

/// Who speaks. In a meeting with a call track: "You", and "Them" or the
/// first name of the other person of a 1:1 calendar meeting. In an imported
/// transcript: the name that the file gives each line.
enum MeetingSpeakerLabels: Equatable, Sendable {
    case call(them: String)
    case named

    static let unknownSpeaker = "Speaker"

    /// The label of the call track; nil for named speakers.
    var them: String? {
        if case let .call(them) = self { them } else { nil }
    }

    func label(track: MeetingTrack, speaker: String?) -> String {
        switch self {
        case let .call(them):
            track == .you ? MeetingTrack.you.speakerLabel : them
        case .named:
            speaker ?? Self.unknownSpeaker
        }
    }

    func label(_ segment: MeetingSegment) -> String {
        label(track: segment.track, speaker: segment.speaker)
    }

    /// "Priya" for "Priya Shah", "dev.malhotra" for an attendee known only
    /// by "dev.malhotra@northwind.dev".
    static func firstName(of name: String) -> String {
        let word = name.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? name
        return word.split(separator: "@").first.map(String.init) ?? word
    }
}

struct MeetingSegment: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let track: MeetingTrack
    /// Sample positions in the track's audio file. Both files hold the same
    /// moment at the same position; `MeetingTimeline` maps a position to the
    /// wall clock.
    let audioStart: Int
    let audioEnd: Int
    let text: String
    /// The name that an imported transcript gives the line; nil for a
    /// recorded line and for an imported line with no name.
    let speaker: String?
    /// The end of the chunk that this is a part of; nil for a whole chunk and
    /// in a finished transcript. See `MeetingTranscript.lines(ofParts:)`.
    let chunkEnd: Int?

    init(id: UUID, track: MeetingTrack, audioStart: Int, audioEnd: Int, text: String, speaker: String? = nil, chunkEnd: Int? = nil) {
        self.id = id
        self.track = track
        self.audioStart = audioStart
        self.audioEnd = audioEnd
        self.text = text
        self.speaker = speaker
        self.chunkEnd = chunkEnd
    }

    func withText(_ text: String) -> MeetingSegment {
        MeetingSegment(id: id, track: track, audioStart: audioStart, audioEnd: audioEnd, text: text, speaker: speaker, chunkEnd: chunkEnd)
    }

    func isInTheChunk(of part: MeetingSegment) -> Bool {
        chunkEnd != nil && chunkEnd == part.chunkEnd && track == part.track
    }
}

enum MeetingStatus: String, Codable, Sendable {
    /// Notes typed on an event page before any recording. A recording of
    /// the event takes this record and its notes.
    case planned
    case recording
    case paused
    case finishing
    case summarizing
    case done
    case summaryFailed
    case noSpeech
    /// The transcript did not finish: the app ended while it finished, or
    /// part of the audio got no text. The user starts the finish again,
    /// because the finish itself may have ended the app.
    case interrupted
    /// The app quit or crashed during the recording. The audio is saved, and
    /// the transcript waits for the user: a launch does not load a speech
    /// model and run for minutes with no click.
    case notTranscribed

    /// Titles of the states without a summary, for the meeting page and the
    /// meetings list.
    static let summaryFailedTitle = "Couldn’t write the summary"
    static let noSpeechTitle = "Too little speech to summarize"
    static let interruptedTitle = "A transcript did not finish"
    static let notTranscribedTitle = "A meeting stopped when Suniye quit"

    /// A summary can be written again: the transcript is final and no
    /// summary runs.
    var canRegenerate: Bool {
        switch self {
        case .done, .summaryFailed, .noSpeech:
            return true
        case .planned, .recording, .paused, .finishing, .summarizing, .interrupted, .notTranscribed:
            return false
        }
    }

    /// A transcript pass ran to its end.
    var hasFinalTranscript: Bool {
        switch self {
        case .summarizing, .done, .summaryFailed, .noSpeech:
            return true
        case .planned, .recording, .paused, .finishing, .interrupted, .notTranscribed:
            return false
        }
    }

    /// States that only a running session can be in. A record found in one of
    /// them at launch belongs to a session that ended without saving.
    var needsRecovery: Bool {
        switch self {
        case .recording, .paused, .finishing:
            return true
        case .planned, .summarizing, .done, .summaryFailed, .noSpeech, .interrupted, .notTranscribed:
            return false
        }
    }
}

enum MeetingTitleSource: String, Codable, Sendable {
    case placeholder
    case generated
    /// The title of the calendar event: it wins over a generated title.
    case event
    case user
}

/// A pause on the wall clock, in seconds from the meeting start. The audio
/// files hold no samples for it.
struct MeetingPause: Codable, Equatable, Sendable {
    let start: Double
    var end: Double?
    /// The meeting had ended at `start`, and Continue Recording or a rejoin
    /// started it again at `end`. The meeting length leaves this time out.
    var endedMeeting = false

    init(start: Double, end: Double? = nil, endedMeeting: Bool = false) {
        self.start = start
        self.end = end
        self.endedMeeting = endedMeeting
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        start = try container.decode(Double.self, forKey: .start)
        end = try container.decodeIfPresent(Double.self, forKey: .end)
        endedMeeting = try container.decodeIfPresent(Bool.self, forKey: .endedMeeting) ?? false
    }
}

/// A stretch in which the "You" track records silence on purpose, in sample
/// positions of the audio files.
struct MeetingMicrophoneSilence: Codable, Equatable, Identifiable, Sendable {
    enum Cause: String, Codable, Sendable {
        /// A Suniye dictation: the dictated words are not meeting talk.
        case dictation
        /// Mute Microphone.
        case mute
    }

    let id: UUID
    let cause: Cause
    let start: Int
    /// Nil while it goes on.
    var end: Int?
}

struct MeetingRecord: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var title: String
    var titleSource: MeetingTitleSource
    let startedAt: Date
    /// The tracks that recorded. A meeting with a call track shows who
    /// speaks: page, export and summary.
    let tracks: [MeetingTrack]
    var endedAt: Date?
    var callAppName: String?
    var callAppBundleID: String?
    var status: MeetingStatus
    var templateID: String
    var pauses: [MeetingPause]
    /// The call played on speakers at some point, so the microphone may have
    /// heard it and the transcript needs the echo filter.
    var callPlayedOnSpeakers: Bool
    /// The audio position where the call that the meeting followed ended: the
    /// transcript keeps no line that starts at or after it.
    var transcriptEnd: Int?
    /// Why the last finish of the transcript failed; nil when the app closed
    /// while it finished.
    var transcriptFailure: String?
    /// Why the last summary failed, for the meeting page.
    var summaryFailure: MeetingSummaryFailure?
    /// The model of the last summary run, done or failed.
    var summaryEngine: MeetingSummaryEngine?
    /// The user asked for this meeting's next summary from an on-device
    /// model, whatever the setting says. Kept until that summary ends, so a
    /// quit does not send the meeting to a service.
    var summaryOnThisMac = false
    /// When the user first changed a transcript line; nil until then, and
    /// again after Transcribe Again.
    var transcriptEditedAt: Date?
    /// When the user first changed the summary; nil until then, and again
    /// after a new summary.
    var summaryEditedAt: Date?
    var microphoneSilences: [MeetingMicrophoneSilence] = []
    /// The calendar event of the meeting, as it was when the meeting linked
    /// to it.
    var event: MeetingEvent?
    /// When the user moved the meeting to the Trash; nil outside the Trash.
    var trashedAt: Date?
    /// On a planned record: the earlier meeting that the user linked the
    /// event to as its follow-up. The Last time card reads it.
    var followUpOf: UUID?
    /// An imported transcript whose file names who speaks.
    var namedSpeakers = false
    /// When the last recording, Finish Transcript or an import wrote the
    /// transcript. Transcribe Again does not change it.
    var transcriptWrittenAt: Date?
    /// When Keep transcripts deleted the transcript and the audio.
    var transcriptDeletedAt: Date?
    /// The audio position of the first sample in the audio files. Above 0
    /// only when a continuation found no audio and started new files.
    var audioStart = 0
    /// The audio position where the last recording of the meeting starts.
    /// The transcript lines before it are final: no pass or read filter
    /// changes them.
    var recordingStart = 0

    init(
        id: UUID = UUID(),
        title: String,
        titleSource: MeetingTitleSource = .placeholder,
        startedAt: Date,
        tracks: [MeetingTrack],
        endedAt: Date? = nil,
        callAppName: String? = nil,
        callAppBundleID: String? = nil,
        status: MeetingStatus = .recording,
        templateID: String,
        pauses: [MeetingPause] = [],
        callPlayedOnSpeakers: Bool = false
    ) {
        self.id = id
        self.title = title
        self.titleSource = titleSource
        self.startedAt = startedAt
        self.tracks = tracks
        self.endedAt = endedAt
        self.callAppName = callAppName
        self.callAppBundleID = callAppBundleID
        self.status = status
        self.templateID = templateID
        self.pauses = pauses
        self.callPlayedOnSpeakers = callPlayedOnSpeakers
    }

    /// A missing key keeps its default, and a summary failure or model that
    /// this build does not know is none: a record that another build saved
    /// still loads.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        titleSource = try container.decode(MeetingTitleSource.self, forKey: .titleSource)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        tracks = try container.decode([MeetingTrack].self, forKey: .tracks)
        endedAt = try container.decodeIfPresent(Date.self, forKey: .endedAt)
        callAppName = try container.decodeIfPresent(String.self, forKey: .callAppName)
        callAppBundleID = try container.decodeIfPresent(String.self, forKey: .callAppBundleID)
        status = try container.decode(MeetingStatus.self, forKey: .status)
        templateID = try container.decode(String.self, forKey: .templateID)
        pauses = try container.decodeIfPresent([MeetingPause].self, forKey: .pauses) ?? []
        callPlayedOnSpeakers = try container.decodeIfPresent(Bool.self, forKey: .callPlayedOnSpeakers) ?? false
        transcriptEnd = try container.decodeIfPresent(Int.self, forKey: .transcriptEnd)
        transcriptFailure = try container.decodeIfPresent(String.self, forKey: .transcriptFailure)
        summaryFailure = try container.decodeIfPresent(String.self, forKey: .summaryFailure)
            .flatMap(MeetingSummaryFailure.init(rawValue:))
        summaryEngine = try container.decodeIfPresent(String.self, forKey: .summaryEngine)
            .flatMap(MeetingSummaryEngine.init(rawValue:))
        summaryOnThisMac = try container.decodeIfPresent(Bool.self, forKey: .summaryOnThisMac) ?? false
        transcriptEditedAt = try container.decodeIfPresent(Date.self, forKey: .transcriptEditedAt)
        summaryEditedAt = try container.decodeIfPresent(Date.self, forKey: .summaryEditedAt)
        microphoneSilences = try container.decodeIfPresent([MeetingMicrophoneSilence].self, forKey: .microphoneSilences) ?? []
        event = try container.decodeIfPresent(MeetingEvent.self, forKey: .event)
        trashedAt = try container.decodeIfPresent(Date.self, forKey: .trashedAt)
        followUpOf = try container.decodeIfPresent(UUID.self, forKey: .followUpOf)
        namedSpeakers = try container.decodeIfPresent(Bool.self, forKey: .namedSpeakers) ?? false
        transcriptWrittenAt = try container.decodeIfPresent(Date.self, forKey: .transcriptWrittenAt)
        transcriptDeletedAt = try container.decodeIfPresent(Date.self, forKey: .transcriptDeletedAt)
        audioStart = try container.decodeIfPresent(Int.self, forKey: .audioStart) ?? 0
        recordingStart = try container.decodeIfPresent(Int.self, forKey: .recordingStart) ?? 0
    }

    var duration: TimeInterval? {
        endedAt.map { $0.timeIntervalSince(startedAt) }
    }

    /// Takes the fields that a continuation of the meeting changes from
    /// `other`, and keeps the rest, such as a title that changed meanwhile.
    mutating func takeRecordingState(of other: MeetingRecord) {
        pauses = other.pauses
        status = other.status
        endedAt = other.endedAt
        transcriptEnd = other.transcriptEnd
        transcriptFailure = other.transcriptFailure
        callPlayedOnSpeakers = other.callPlayedOnSpeakers
        audioStart = other.audioStart
        recordingStart = other.recordingStart
    }

    /// The duration without the time between an end and a continuation.
    var meetingLength: TimeInterval? {
        duration.map { duration in
            pauses.filter(\.endedMeeting).reduce(duration) { $0 - (($1.end ?? $1.start) - $1.start) }
        }
    }

    var hasCallTrack: Bool {
        tracks.contains(.them)
    }

    /// Nil for a recording without a call track and for an imported
    /// transcript without names: its transcript does not say who speaks.
    var speakerLabels: MeetingSpeakerLabels? {
        if namedSpeakers {
            return .named
        }
        guard hasCallTrack else { return nil }
        return .call(them: event?.otherPerson.map(MeetingSpeakerLabels.firstName) ?? MeetingTrack.them.speakerLabel)
    }

    /// A final transcript that Keep transcripts did not delete.
    var hasTranscript: Bool {
        status.hasFinalTranscript && transcriptDeletedAt == nil
    }

    /// A summary needs the transcript, so none is written after it goes.
    var canRegenerate: Bool {
        status.canRegenerate && transcriptDeletedAt == nil
    }

    /// The time that Keep transcripts counts from, so a transcript that an
    /// import or Finish Transcript just wrote for an old meeting stays.
    var transcriptStart: Date {
        transcriptWrittenAt ?? endedAt ?? startedAt
    }

    var transcriptDeletedText: String? {
        transcriptDeletedAt.map { "The transcript was deleted on \($0.formatted(date: .long, time: .omitted))." }
    }

    var askUnavailableText: String? {
        transcriptDeletedAt == nil ? nil : "The transcript was deleted, so Ask can’t answer about this meeting."
    }

    /// The title before a summary or an event names the meeting: "Zoom call",
    /// or "Meeting" without a call.
    var placeholderTitle: String {
        guard let callAppName, let callAppBundleID else { return MeetingRecord.defaultTitle }
        return MeetingCallApp(name: callAppName, bundleID: callAppBundleID, isBrowser: MeetingCallApps.browsers[callAppBundleID] != nil).title
    }

    static let defaultTitle = "Meeting"

    /// The template the summary uses: Automatic resolves to a template here,
    /// from the title that the user typed or the event's title, never from a
    /// title that a summary wrote.
    var summaryTemplateID: String {
        guard templateID == MeetingTemplate.automaticID else { return templateID }
        let title = titleSource == .user ? title : event?.title ?? ""
        return MeetingTemplate.automaticChoice(title: title, event: event)
    }

    /// The record that keeps the notes of `event` before it records.
    static func planned(for event: MeetingEvent, templateID: String) -> MeetingRecord {
        var record = MeetingRecord(title: event.title, startedAt: event.start, tracks: [], status: .planned, templateID: templateID)
        record.link(to: event)
        return record
    }

    /// Takes the event's title, unless the user typed one, and its people.
    /// Nil unlinks: the title of the event goes too.
    mutating func link(to event: MeetingEvent?) {
        self.event = event
        if let event {
            guard titleSource != .user else { return }
            title = event.title
            titleSource = .event
        } else if titleSource == .event {
            title = placeholderTitle
            titleSource = .placeholder
        }
    }

    /// Ends the open microphone silence at `position`, and opens `next`. A
    /// silence that ends where it starts goes.
    mutating func switchMicrophoneSilence(to next: MeetingMicrophoneSilence?, at position: Int) {
        if let open = microphoneSilences.indices.last, microphoneSilences[open].end == nil {
            if position > microphoneSilences[open].start {
                microphoneSilences[open].end = position
            } else {
                microphoneSilences.removeLast()
            }
        }
        if let next {
            microphoneSilences.append(next)
        }
    }

    /// Ends the meeting `seconds` after its start on the wall clock. A pause
    /// or a microphone silence that runs past that moment ends there, and a
    /// later one goes.
    mutating func end(atWallSeconds seconds: Double) {
        pauses = pauses.compactMap { pause in
            guard pause.start < seconds else { return nil }
            return MeetingPause(start: pause.start, end: min(pause.end ?? seconds, seconds), endedMeeting: pause.endedMeeting)
        }
        let end = MeetingTimeline(pauses: pauses).audioPosition(forWallSeconds: seconds)
        microphoneSilences = microphoneSilences.compactMap { silence in
            guard silence.start < end else { return nil }
            var ended = silence
            ended.end = min(silence.end ?? end, end)
            return ended
        }
        endedAt = startedAt.addingTimeInterval(seconds)
    }
}

/// Maps a position in a track's audio file to the meeting's wall clock. The
/// files skip paused time, so every closed pause that starts at or before
/// the moment shifts it later by the pause length.
struct MeetingTimeline: Equatable, Sendable {
    let pauses: [MeetingPause]

    func wallSeconds(forSample position: Int) -> Double {
        wallSeconds(forAudioSeconds: Double(position) / Double(MeetingAudioFormat.sampleRate))
    }

    func audioPosition(forWallSeconds wall: Double) -> Int {
        Int((audioSeconds(forWallSeconds: wall) * Double(MeetingAudioFormat.sampleRate)).rounded())
    }

    /// The audio position, in seconds, of a moment on the wall clock: the
    /// paused time before that moment does not count.
    func audioSeconds(forWallSeconds wall: Double) -> Double {
        let paused = pauses.reduce(0) { total, pause in
            total + max(0, min(pause.end ?? wall, wall) - pause.start)
        }
        return max(0, wall - paused)
    }

    func wallSeconds(forAudioSeconds audio: Double) -> Double {
        var wall = audio
        for pause in pauses.sorted(by: { $0.start < $1.start }) {
            guard let end = pause.end, pause.start <= wall else { break }
            wall += end - pause.start
        }
        return wall
    }
}
