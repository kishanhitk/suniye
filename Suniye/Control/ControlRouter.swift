import Foundation
import SuniyeAnalytics
import SuniyeControl

/// Answers the requests of the suniye command line tool through the same app
/// code that the windows use, so a change from the command line has the same
/// effects as one made in Settings.
@MainActor
final class ControlRouter {
    static let meetingsLoadTimeout: Duration = .seconds(15)

    let appState: AppState
    /// This app's command line tool, for `status`.
    let toolPath: String

    init(appState: AppState, toolPath: String) {
        self.appState = appState
        self.toolPath = toolPath
    }

    var meetings: MeetingCoordinator {
        appState.meetings
    }

    /// One request line in, one response line out. The log line and the
    /// analytics event name the request only by fixed labels.
    func handle(_ line: Data) async -> Data {
        let clock = ContinuousClock()
        let started = clock.now
        var methodLabel = "invalid_request"
        var requestID: Int?
        let response: Data
        let result: String
        do {
            let head: ControlRequestHead
            do {
                head = try ControlProtocol.makeDecoder().decode(ControlRequestHead.self, from: line)
            } catch {
                throw ControlError(.invalidRequest, "The request is not a JSON-RPC object.")
            }
            requestID = head.id
            methodLabel = "unknown"
            guard head.protocolVersion == ControlProtocol.version else {
                throw ControlError(
                    .versionMismatch,
                    "This Suniye speaks protocol \(ControlProtocol.version). Use the suniye command inside this app.",
                    protocolVersion: ControlProtocol.version
                )
            }
            guard let name = head.method, let method = ControlMethod(rawValue: name) else {
                throw ControlError(.unknownMethod, "This Suniye has no such method.")
            }
            methodLabel = method.rawValue
            try checkAccess(method)
            if method.needsMeetings {
                guard await meetings.waitUntilStarted(timeout: Self.meetingsLoadTimeout) else {
                    throw ControlError(.starting, "Suniye is still loading its meetings. Try again in a moment.")
                }
                // The person may have turned access off while the request waited.
                try checkAccess(method)
            }
            response = try await dispatch(method, line: line, id: head.id ?? 0)
            result = "ok"
        } catch let error as ControlError {
            response = ControlResponse.failure(id: requestID, error: error)
            result = error.code.rawValue
        } catch {
            AppLogger.shared.log(.error, "control request method=\(methodLabel) failed error=\(error.localizedDescription)")
            response = ControlResponse.failure(id: requestID, error: ControlError(.internal, "Suniye could not answer: \(error.localizedDescription)"))
            result = ControlErrorCode.internal.rawValue
        }
        let elapsed = started.duration(to: clock.now)
        let milliseconds = elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000
        AppLogger.shared.log(.info, "control request method=\(methodLabel) result=\(result) ms=\(milliseconds)")
        appState.trackCommandLineRequest(method: SafeLabel(methodLabel), result: SafeLabel(result))
        return response
    }

    private func checkAccess(_ method: ControlMethod) throws {
        guard !method.needsAccess || appState.commandLineAccessEnabled else {
            throw ControlError(
                .accessOff,
                "Command line access is off. A person turns it on in Suniye: Settings, General, Command line access."
            )
        }
    }

    private func dispatch(_ method: ControlMethod, line: Data, id: Int) async throws -> Data {
        switch method {
        case .appStatus:
            return try reply(id, status())
        case .appVersion:
            return try reply(id, version())
        case .appOpen:
            return try reply(id, open(params(OpenParams.self, line)))
        case .meetingsList:
            return try reply(id, listMeetings(params(ListParams.self, line)))
        case .meetingsShow:
            return try reply(id, await showMeeting(params(MeetingShowParams.self, line)))
        case .meetingsSearch:
            return try reply(id, await searchMeetings(params(SearchParams.self, line)))
        case .meetingsRename:
            return try reply(id, await renameMeeting(params(MeetingRenameParams.self, line)))
        case .meetingsNotesAppend:
            return try reply(id, await appendNotes(params(NotesAppendParams.self, line)))
        case .historyList:
            return try reply(id, listHistory(params(ListParams.self, line)))
        case .historyShow:
            return try reply(id, showHistory(params(IDParams.self, line)))
        case .historySearch:
            return try reply(id, searchHistory(params(SearchParams.self, line)))
        case .promptsList:
            return try reply(id, listPrompts())
        case .promptsShow:
            return try reply(id, showPrompt(params(PromptShowParams.self, line)))
        case .promptsSet:
            return try reply(id, setPrompt(params(PromptText.self, line)))
        case .promptsReset:
            return try reply(id, resetPrompt(params(TargetParams.self, line)))
        case .vocabularyList:
            return try reply(id, vocabulary())
        case .vocabularyAdd:
            return try reply(id, addVocabulary(params(WordsParams.self, line)))
        case .vocabularyRemove:
            return try reply(id, removeVocabulary(params(WordsParams.self, line)))
        case .templatesList:
            return try reply(id, await listTemplates())
        case .templatesShow:
            return try reply(id, await showTemplate(params(IDParams.self, line)))
        case .templatesSet:
            return try reply(id, await setTemplate(params(TemplateSetParams.self, line)))
        case .settingsList:
            return try reply(id, listSettings())
        case .settingsGet:
            return try reply(id, getSetting(params(KeyParams.self, line)))
        case .settingsSet:
            return try reply(id, await setSetting(params(SettingSetParams.self, line)))
        }
    }

    private func params<Params: Decodable>(_ type: Params.Type, _ line: Data) throws -> Params {
        do {
            return try ControlProtocol.makeDecoder().decode(ControlRequestParams<Params>.self, from: line).params
        } catch {
            throw ControlError(.invalidRequest, "The request has params this method does not take.")
        }
    }

    private func reply<Result: Encodable>(_ id: Int, _ result: Result) throws -> Data {
        try ControlResponse.success(id: id, result: result)
    }

    // MARK: - Shared rules

    /// A record, an ID start of 4 or more characters, or a word such as
    /// `latest`: the one match, or `not_found` / `ambiguous_id`.
    static func resolve<Item>(
        _ text: String,
        in items: [Item],
        newestWord: String,
        noun: String,
        id: (Item) -> UUID
    ) throws -> Item {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if key == newestWord {
            guard let newest = items.first else {
                throw ControlError(.notFound, "There is no \(noun) yet.")
            }
            return newest
        }
        guard key.count >= 4 else {
            throw ControlError(.invalidValue, "Give \(newestWord), or 4 or more characters of a \(noun) ID.")
        }
        let matches = items.filter { id($0).uuidString.lowercased().hasPrefix(key) }
        guard let first = matches.first else {
            throw ControlError(.notFound, "No \(noun) has an ID that starts with \(key).")
        }
        guard matches.count == 1 else {
            throw ControlError(
                .ambiguousID,
                "\(matches.count) \(noun)s have an ID that starts with \(key). Give more characters.",
                matches: matches.prefix(5).map { id($0).uuidString.lowercased() }
            )
        }
        return first
    }

    /// `summaryFailed` as `summary-failed`: the spelling the command uses.
    static func kebabCase(_ name: String) -> String {
        var result = ""
        for character in name {
            if character.isUppercase {
                result += "-" + character.lowercased()
            } else {
                result.append(character)
            }
        }
        return result
    }

    static func idText(_ id: UUID) -> String {
        id.uuidString.lowercased()
    }
}
