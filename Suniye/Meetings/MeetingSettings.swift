import Foundation

/// What Suniye does when a call app starts a call.
enum MeetingCallStartAction: String, Codable, CaseIterable, Sendable {
    case ask
    case recordAutomatically
    case doNothing
}

/// How long a meeting's audio stays on the Mac after its transcript is
/// ready.
enum MeetingAudioRetention: String, Codable, CaseIterable, Sendable {
    case untilTranscript
    case sevenDays
    case thirtyDays

    /// Days after the end of the meeting; nil deletes the audio when the
    /// transcript is ready.
    var days: Int? {
        switch self {
        case .untilTranscript:
            return nil
        case .sevenDays:
            return 7
        case .thirtyDays:
            return 30
        }
    }
}

/// How long a meeting's transcript stays on the Mac. Its audio goes with it.
enum MeetingTranscriptRetention: String, Codable, CaseIterable, Sendable {
    case untilDeleted
    case sevenDays
    case thirtyDays
    case ninetyDays
    case oneHundredEightyDays
    case oneYear

    /// Days after `MeetingRecord.transcriptStart`; nil keeps the transcript.
    var days: Int? {
        switch self {
        case .untilDeleted:
            return nil
        case .sevenDays:
            return 7
        case .thirtyDays:
            return 30
        case .ninetyDays:
            return 90
        case .oneHundredEightyDays:
            return 180
        case .oneYear:
            return 365
        }
    }

    /// "30 days", "1 year"; nil keeps the transcript.
    var period: String? {
        days.map { $0 == 365 ? "1 year" : "\($0) days" }
    }
}

/// The model that writes summaries. `automatic` is an on-device model; each
/// other choice sends the transcript and the notes to a service.
enum MeetingSummaryModelChoice: String, Codable, CaseIterable, Sendable {
    case automatic
    case chatGPT
    case apiEndpoint
}

struct MeetingSettings: Codable, Equatable, Sendable {
    var callStartAction = MeetingCallStartAction.ask
    /// Bundle IDs of the call apps that get no offer card and no automatic
    /// recording.
    var neverAskBundleIDs: [String] = []
    /// The template of new meetings: a template's ID, or Automatic.
    var templateID = MeetingTemplate.automaticID
    /// The speech model that writes the transcripts; nil is the dictation
    /// model.
    var transcriptModel: ASRModelID?
    var audioRetention = MeetingAudioRetention.untilTranscript
    var transcriptRetention = MeetingTranscriptRetention.untilDeleted
    /// A recording of a supported call keeps stills of its window.
    var takeSnapshots = false
    var summaryModel = MeetingSummaryModelChoice.automatic
    /// The ChatGPT model for summaries; nil is the default model.
    var chatGPTModel: String?
    /// The model ID for summaries through the API endpoint.
    var apiSummaryModelID = ""
    /// The host of the API endpoint when the user agreed to send meeting
    /// text to it.
    var apiSummaryAgreedHost: String?
    /// The user connected the calendar. Suniye reads it while macOS allows.
    var calendarConnected = false
    /// The calendars that the user turned off; a new calendar is on.
    var hiddenCalendarIDs: [String] = []
    var remindBeforeMeetings = true
    var showNextMeetingInMenuBar = false
    /// The user answered the "Connect your calendar" card.
    var calendarCardAnswered = false
    /// Events that get no reminder.
    var unremindedEventIDs: [MeetingEventID] = []
    /// The user's email addresses, lowercased: each address that a calendar
    /// event marked as the user. None is ever removed.
    var selfAddresses: [String] = []
    /// After each summary, a Markdown file of the meeting goes to
    /// `markdownCopyFolder`.
    var markdownCopy = false
    var markdownCopyFolder: String?
    /// Deleted meetings whose Markdown copies are not deleted yet.
    var markdownCopyDeletes: [MeetingCopyDelete] = []

    init() {}

    /// A missing key keeps its default, so settings that one build saved
    /// still load after a later build adds a key. A transcript model that
    /// this build does not know is the dictation model, and an unknown audio,
    /// summary or transcript choice is the default.
    init(from decoder: Decoder) throws {
        self.init()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        callStartAction = try container.decodeIfPresent(MeetingCallStartAction.self, forKey: .callStartAction) ?? callStartAction
        neverAskBundleIDs = try container.decodeIfPresent([String].self, forKey: .neverAskBundleIDs) ?? neverAskBundleIDs
        templateID = try container.decodeIfPresent(String.self, forKey: .templateID) ?? templateID
        transcriptModel = try container.decodeIfPresent(String.self, forKey: .transcriptModel).flatMap(ASRModelID.init(rawValue:))
        audioRetention = try container.decodeIfPresent(String.self, forKey: .audioRetention)
            .flatMap(MeetingAudioRetention.init(rawValue:)) ?? audioRetention
        transcriptRetention = try container.decodeIfPresent(String.self, forKey: .transcriptRetention)
            .flatMap(MeetingTranscriptRetention.init(rawValue:)) ?? transcriptRetention
        takeSnapshots = try container.decodeIfPresent(Bool.self, forKey: .takeSnapshots) ?? takeSnapshots
        summaryModel = try container.decodeIfPresent(String.self, forKey: .summaryModel)
            .flatMap(MeetingSummaryModelChoice.init(rawValue:)) ?? summaryModel
        chatGPTModel = try container.decodeIfPresent(String.self, forKey: .chatGPTModel)
        apiSummaryModelID = try container.decodeIfPresent(String.self, forKey: .apiSummaryModelID) ?? apiSummaryModelID
        apiSummaryAgreedHost = try container.decodeIfPresent(String.self, forKey: .apiSummaryAgreedHost)
        calendarConnected = try container.decodeIfPresent(Bool.self, forKey: .calendarConnected) ?? calendarConnected
        hiddenCalendarIDs = try container.decodeIfPresent([String].self, forKey: .hiddenCalendarIDs) ?? hiddenCalendarIDs
        remindBeforeMeetings = try container.decodeIfPresent(Bool.self, forKey: .remindBeforeMeetings) ?? remindBeforeMeetings
        showNextMeetingInMenuBar = try container.decodeIfPresent(Bool.self, forKey: .showNextMeetingInMenuBar) ?? showNextMeetingInMenuBar
        calendarCardAnswered = try container.decodeIfPresent(Bool.self, forKey: .calendarCardAnswered) ?? calendarCardAnswered
        unremindedEventIDs = try container.decodeIfPresent([MeetingEventID].self, forKey: .unremindedEventIDs) ?? unremindedEventIDs
        selfAddresses = try container.decodeIfPresent([String].self, forKey: .selfAddresses) ?? selfAddresses
        markdownCopy = try container.decodeIfPresent(Bool.self, forKey: .markdownCopy) ?? markdownCopy
        markdownCopyFolder = try container.decodeIfPresent(String.self, forKey: .markdownCopyFolder)
        markdownCopyDeletes = try container.decodeIfPresent([MeetingCopyDelete].self, forKey: .markdownCopyDeletes) ?? markdownCopyDeletes
    }
}

struct MeetingCopyDelete: Codable, Equatable, Sendable {
    let id: UUID
    let title: String
}

/// The transcript model cannot write a transcript now.
enum MeetingTranscriptModelError: LocalizedError, Equatable {
    case notDownloaded(String)

    var errorDescription: String? {
        switch self {
        case let .notDownloaded(name):
            return "\(name) is not downloaded. Download it in Settings, or choose another transcript model."
        }
    }
}

final class MeetingSettingsStore {
    private let userDefaults: UserDefaults
    private let key = "dev.suniye.meeting.settings"

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }

    func load() -> MeetingSettings {
        guard let data = userDefaults.data(forKey: key) else { return MeetingSettings() }
        do {
            return try JSONDecoder().decode(MeetingSettings.self, from: data)
        } catch {
            AppLogger.shared.log(.error, "meeting settings unreadable error=\(error.localizedDescription)")
            return MeetingSettings()
        }
    }

    func save(_ settings: MeetingSettings) {
        do {
            userDefaults.set(try JSONEncoder().encode(settings), forKey: key)
        } catch {
            AppLogger.shared.log(.error, "meeting settings not saved error=\(error.localizedDescription)")
        }
    }
}
