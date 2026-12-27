import Foundation

// The params and results of each method. Keys go on the wire in snake case.

// MARK: - App

public struct StatusResult: Codable, Equatable, Sendable {
    public var appVersion: String
    public var build: String
    public var variant: String
    public var commandLineAccess: Bool
    public var setupComplete: Bool
    public var microphone: String
    public var accessibility: String
    public var dictationModel: String
    public var dictationModelState: String
    public var magicFormat: Bool
    public var magicFormatEngine: String
    public var apiKey: String
    public var meeting: String
    public var recordingMeetingId: String?
    public var cliPath: String

    public init(
        appVersion: String,
        build: String,
        variant: String,
        commandLineAccess: Bool,
        setupComplete: Bool,
        microphone: String,
        accessibility: String,
        dictationModel: String,
        dictationModelState: String,
        magicFormat: Bool,
        magicFormatEngine: String,
        apiKey: String,
        meeting: String,
        recordingMeetingId: String?,
        cliPath: String
    ) {
        self.appVersion = appVersion
        self.build = build
        self.variant = variant
        self.commandLineAccess = commandLineAccess
        self.setupComplete = setupComplete
        self.microphone = microphone
        self.accessibility = accessibility
        self.dictationModel = dictationModel
        self.dictationModelState = dictationModelState
        self.magicFormat = magicFormat
        self.magicFormatEngine = magicFormatEngine
        self.apiKey = apiKey
        self.meeting = meeting
        self.recordingMeetingId = recordingMeetingId
        self.cliPath = cliPath
    }
}

public struct VersionResult: Codable, Equatable, Sendable {
    public var appVersion: String
    public var build: String
    public var protocolVersion: Int
    public var variant: String

    public init(appVersion: String, build: String, protocolVersion: Int, variant: String) {
        self.appVersion = appVersion
        self.build = build
        self.protocolVersion = protocolVersion
        self.variant = variant
    }

    enum CodingKeys: String, CodingKey {
        case appVersion
        case build
        case protocolVersion = "protocol"
        case variant
    }
}

public struct OpenParams: Codable, Sendable {
    public var page: String

    public init(page: String) {
        self.page = page
    }
}

public struct DoneResult: Codable, Equatable, Sendable {
    public var done: Bool

    public init() {
        done = true
    }
}

// MARK: - Meetings

public struct ListParams: Codable, Sendable {
    public var since: Date?
    public var limit: Int?
    public var all: Bool?
    /// Dictation history only: the bundle ID of the app it went to.
    public var app: String?

    public init(since: Date? = nil, limit: Int? = nil, all: Bool? = nil, app: String? = nil) {
        self.since = since
        self.limit = limit
        self.all = all
        self.app = app
    }

    public static let defaultLimit = 20
}

public struct MeetingItem: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var startedAt: Date
    public var endedAt: Date?
    public var durationSeconds: Int?
    public var status: String
    public var callApp: String?
    public var hasSummary: Bool

    public init(
        id: String,
        title: String,
        startedAt: Date,
        endedAt: Date?,
        durationSeconds: Int?,
        status: String,
        callApp: String?,
        hasSummary: Bool
    ) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.durationSeconds = durationSeconds
        self.status = status
        self.callApp = callApp
        self.hasSummary = hasSummary
    }
}

public struct MeetingsListResult: Codable, Equatable, Sendable {
    public var meetings: [MeetingItem]

    public init(meetings: [MeetingItem]) {
        self.meetings = meetings
    }
}

public enum MeetingPart: String, Codable, CaseIterable, Sendable {
    case summary
    case notes
    case transcript
    case all
}

public struct MeetingShowParams: Codable, Sendable {
    public var id: String
    public var part: MeetingPart
    public var fromMs: Int?
    public var toMs: Int?

    public init(id: String, part: MeetingPart, fromMs: Int? = nil, toMs: Int? = nil) {
        self.id = id
        self.part = part
        self.fromMs = fromMs
        self.toMs = toMs
    }
}

public struct TranscriptLine: Codable, Equatable, Sendable {
    /// The time the meeting page shows next to the line.
    public var time: String
    /// Wall time from the meeting start, paused time included.
    public var startMs: Int
    public var endMs: Int
    /// "You" or "Them"; nil when the meeting had no call track.
    public var speaker: String?
    public var text: String

    public init(time: String, startMs: Int, endMs: Int, speaker: String?, text: String) {
        self.time = time
        self.startMs = startMs
        self.endMs = endMs
        self.speaker = speaker
        self.text = text
    }
}

public struct MeetingShowResult: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var status: String
    public var part: MeetingPart
    public var hasSummary: Bool
    public var summary: String?
    public var notes: String?
    public var lines: [TranscriptLine]?
    public var markdown: String?

    public init(
        id: String,
        title: String,
        status: String,
        part: MeetingPart,
        hasSummary: Bool,
        summary: String? = nil,
        notes: String? = nil,
        lines: [TranscriptLine]? = nil,
        markdown: String? = nil
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.part = part
        self.hasSummary = hasSummary
        self.summary = summary
        self.notes = notes
        self.lines = lines
        self.markdown = markdown
    }
}

public struct SearchParams: Codable, Sendable {
    public var text: String
    public var limit: Int?

    public init(text: String, limit: Int? = nil) {
        self.text = text
        self.limit = limit
    }
}

public struct MeetingMatch: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var startedAt: Date
    public var line: String

    public init(id: String, title: String, startedAt: Date, line: String) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.line = line
    }
}

public struct MeetingsSearchResult: Codable, Equatable, Sendable {
    public var matches: [MeetingMatch]

    public init(matches: [MeetingMatch]) {
        self.matches = matches
    }
}

public struct MeetingRenameParams: Codable, Sendable {
    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

public struct MeetingResult: Codable, Equatable, Sendable {
    public var meeting: MeetingItem

    public init(meeting: MeetingItem) {
        self.meeting = meeting
    }
}

public struct NotesAppendParams: Codable, Sendable {
    public var id: String
    public var text: String

    public init(id: String, text: String) {
        self.id = id
        self.text = text
    }
}

public struct NotesAppendResult: Codable, Equatable, Sendable {
    public var id: String
    public var notesCharacters: Int

    public init(id: String, notesCharacters: Int) {
        self.id = id
        self.notesCharacters = notesCharacters
    }
}

// MARK: - Dictation history

public struct DictationItem: Codable, Equatable, Sendable {
    public var id: String
    public var createdAt: Date
    public var words: Int
    public var durationSeconds: Double
    public var app: String?
    public var polished: Bool
    public var preview: String

    public init(id: String, createdAt: Date, words: Int, durationSeconds: Double, app: String?, polished: Bool, preview: String) {
        self.id = id
        self.createdAt = createdAt
        self.words = words
        self.durationSeconds = durationSeconds
        self.app = app
        self.polished = polished
        self.preview = preview
    }

    public static let previewCharacters = 80
}

public struct HistoryListResult: Codable, Equatable, Sendable {
    public var dictations: [DictationItem]

    public init(dictations: [DictationItem]) {
        self.dictations = dictations
    }
}

public struct IDParams: Codable, Sendable {
    public var id: String

    public init(id: String) {
        self.id = id
    }
}

public struct DictationDetail: Codable, Equatable, Sendable {
    public var id: String
    public var createdAt: Date
    public var text: String
    /// The text before Magic Format changed it.
    public var rawText: String?
    public var words: Int
    public var durationSeconds: Double
    public var app: String?
    public var polished: Bool

    public init(
        id: String,
        createdAt: Date,
        text: String,
        rawText: String?,
        words: Int,
        durationSeconds: Double,
        app: String?,
        polished: Bool
    ) {
        self.id = id
        self.createdAt = createdAt
        self.text = text
        self.rawText = rawText
        self.words = words
        self.durationSeconds = durationSeconds
        self.app = app
        self.polished = polished
    }
}

// MARK: - Prompts

public struct PromptItem: Codable, Equatable, Sendable {
    public var target: String
    public var appName: String?
    public var active: Bool
    public var edited: Bool

    public init(target: String, appName: String?, active: Bool, edited: Bool) {
        self.target = target
        self.appName = appName
        self.active = active
        self.edited = edited
    }
}

public struct PromptsListResult: Codable, Equatable, Sendable {
    public var prompts: [PromptItem]

    public init(prompts: [PromptItem]) {
        self.prompts = prompts
    }
}

public struct PromptShowParams: Codable, Sendable {
    public var target: String
    /// The shipped default instead of the current text.
    public var shipped: Bool?

    public init(target: String, shipped: Bool? = nil) {
        self.target = target
        self.shipped = shipped
    }
}

public struct PromptText: Codable, Equatable, Sendable {
    public var target: String
    public var text: String

    public init(target: String, text: String) {
        self.target = target
        self.text = text
    }
}

public struct TargetParams: Codable, Sendable {
    public var target: String

    public init(target: String) {
        self.target = target
    }
}

public struct PromptState: Codable, Equatable, Sendable {
    public var target: String
    public var edited: Bool

    public init(target: String, edited: Bool) {
        self.target = target
        self.edited = edited
    }
}

// MARK: - Vocabulary

public struct WordsParams: Codable, Sendable {
    public var words: [String]

    public init(words: [String]) {
        self.words = words
    }
}

public struct VocabularyResult: Codable, Equatable, Sendable {
    public var words: [String]
    public var learned: [String]

    public init(words: [String], learned: [String]) {
        self.words = words
        self.learned = learned
    }
}

// MARK: - Templates

public struct TemplateItem: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var builtIn: Bool
    public var edited: Bool
    public var isDefault: Bool

    public init(id: String, name: String, builtIn: Bool, edited: Bool, isDefault: Bool) {
        self.id = id
        self.name = name
        self.builtIn = builtIn
        self.edited = edited
        self.isDefault = isDefault
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case builtIn
        case edited
        case isDefault = "default"
    }
}

public struct TemplatesListResult: Codable, Equatable, Sendable {
    public var templates: [TemplateItem]

    public init(templates: [TemplateItem]) {
        self.templates = templates
    }
}

public struct TemplateDetail: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var sections: String

    public init(id: String, name: String, sections: String) {
        self.id = id
        self.name = name
        self.sections = sections
    }
}

public struct TemplateSetParams: Codable, Sendable {
    public var id: String
    public var sections: String

    public init(id: String, sections: String) {
        self.id = id
        self.sections = sections
    }
}

// MARK: - Settings

public enum SettingChange: String, Codable, Sendable {
    /// Every value can be set.
    case yes
    /// Only the values in `values` can be set now.
    case someValues = "some_values"
    /// Phase 2 sets it, behind the approval card in the app.
    case approval
    case no
}

public struct SettingItem: Codable, Equatable, Sendable {
    public var key: String
    public var title: String
    public var hint: String?
    public var value: String?
    public var change: SettingChange
    /// The values a set takes now.
    public var values: [String]?

    public init(key: String, title: String, hint: String?, value: String?, change: SettingChange, values: [String]?) {
        self.key = key
        self.title = title
        self.hint = hint
        self.value = value
        self.change = change
        self.values = values
    }
}

public struct SettingsListResult: Codable, Equatable, Sendable {
    public var settings: [SettingItem]

    public init(settings: [SettingItem]) {
        self.settings = settings
    }
}

public struct KeyParams: Codable, Sendable {
    public var key: String

    public init(key: String) {
        self.key = key
    }
}

public struct InputDeviceItem: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var available: Bool
    public var selected: Bool

    public init(id: String, name: String, available: Bool, selected: Bool) {
        self.id = id
        self.name = name
        self.available = available
        self.selected = selected
    }
}

public struct SettingValueResult: Codable, Equatable, Sendable {
    public var key: String
    public var title: String
    public var value: String?
    public var values: [String]?
    /// `input-device` only.
    public var devices: [InputDeviceItem]?

    public init(key: String, title: String, value: String?, values: [String]? = nil, devices: [InputDeviceItem]? = nil) {
        self.key = key
        self.title = title
        self.value = value
        self.values = values
        self.devices = devices
    }
}

public struct SettingSetParams: Codable, Sendable {
    public var key: String
    public var value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}
