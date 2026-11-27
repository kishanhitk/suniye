import Foundation

/// The protocol between the suniye command line tool and the app. One
/// connection carries one request line and one response line, each a JSON-RPC
/// 2.0 object. A removed or renamed field needs a new `version`.
public enum ControlProtocol {
    public static let version = 1
    /// The largest request line the app reads.
    public static let maximumRequestBytes = 1 << 20
    /// The tool starts the app with this argument; such a start opens no window.
    public static let launchedByToolArgument = "--launched-by-cli"

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(ControlDates.string(from: date))
        }
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let date = ControlDates.date(from: text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an ISO 8601 date: \(text)")
            }
            return date
        }
        return decoder
    }

    /// One request line, ending with a newline.
    public static func requestLine<Params: Encodable>(id: Int = 1, method: ControlMethod, params: Params) throws -> Data {
        var line = try makeEncoder().encode(ControlRequest(id: id, method: method.rawValue, params: params))
        line.append(0x0A)
        return line
    }
}

/// ISO 8601 with the local offset, as the user reads times on this Mac.
public enum ControlDates {
    public static func string(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    public static func date(from text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) {
            return date
        }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }
}

/// Every method the app serves. Logs and analytics name a request only by
/// these values, so no text that a caller sends reaches them.
public enum ControlMethod: String, CaseIterable, Codable, Sendable {
    case appStatus = "app.status"
    case appVersion = "app.version"
    case appOpen = "app.open"
    case meetingsList = "meetings.list"
    case meetingsShow = "meetings.show"
    case meetingsSearch = "meetings.search"
    case meetingsRename = "meetings.rename"
    case meetingsNotesAppend = "meetings.notes.append"
    case historyList = "history.list"
    case historyShow = "history.show"
    case historySearch = "history.search"
    case promptsList = "prompts.list"
    case promptsShow = "prompts.show"
    case promptsSet = "prompts.set"
    case promptsReset = "prompts.reset"
    case vocabularyList = "vocabulary.list"
    case vocabularyAdd = "vocabulary.add"
    case vocabularyRemove = "vocabulary.remove"
    case templatesList = "templates.list"
    case templatesShow = "templates.show"
    case templatesSet = "templates.set"
    case settingsList = "settings.list"
    case settingsGet = "settings.get"
    case settingsSet = "settings.set"

    /// Methods that answer while Command line access is off.
    public var needsAccess: Bool {
        switch self {
        case .appStatus, .appVersion:
            return false
        default:
            return true
        }
    }

    /// Methods that read or change meetings, which load after launch.
    public var needsMeetings: Bool {
        rawValue.hasPrefix("meetings.")
    }
}

public enum ControlErrorCode: String, Codable, CaseIterable, Sendable {
    case usage
    case notInApp = "not_in_app"
    case pathTooLong = "path_too_long"
    case appNotRunning = "app_not_running"
    case timeout
    case invalidRequest = "invalid_request"
    case unknownMethod = "unknown_method"
    case versionMismatch = "version_mismatch"
    case accessOff = "access_off"
    case starting
    case notFound = "not_found"
    case ambiguousID = "ambiguous_id"
    case invalidValue = "invalid_value"
    case needsApproval = "needs_approval"
    case readOnly = "read_only"
    case unreadable
    case saveFailed = "save_failed"
    case fileExists = "file_exists"
    case `internal`

    /// The JSON-RPC error code: -32700 for a line that is not JSON, -32601
    /// for an unknown method, -32000 for the app's own errors.
    public var rpcCode: Int {
        switch self {
        case .invalidRequest:
            return -32700
        case .unknownMethod:
            return -32601
        default:
            return -32000
        }
    }
}

/// An error with the details a caller can act on.
public struct ControlError: Error, Codable, Equatable, Sendable {
    public var code: ControlErrorCode
    public var message: String
    /// IDs that an ID start matches.
    public var matches: [String]?
    /// Values that a setting or a page takes.
    public var allowed: [String]?
    /// The app's protocol, for `version_mismatch`.
    public var protocolVersion: Int?

    public init(
        _ code: ControlErrorCode,
        _ message: String,
        matches: [String]? = nil,
        allowed: [String]? = nil,
        protocolVersion: Int? = nil
    ) {
        self.code = code
        self.message = message
        self.matches = matches
        self.allowed = allowed
        self.protocolVersion = protocolVersion
    }

    enum CodingKeys: String, CodingKey {
        case code
        case message
        case matches
        case allowed
        case protocolVersion = "protocol"
    }
}

public struct ControlRequest<Params: Encodable>: Encodable {
    public let jsonrpc = "2.0"
    public let id: Int
    public let protocolVersion = ControlProtocol.version
    public let method: String
    public let params: Params

    enum CodingKeys: String, CodingKey {
        case jsonrpc
        case id
        case protocolVersion = "protocol"
        case method
        case params
    }
}

/// The parts of a request that every method has.
public struct ControlRequestHead: Decodable, Sendable {
    public let id: Int?
    public let protocolVersion: Int?
    public let method: String?

    enum CodingKeys: String, CodingKey {
        case id
        case protocolVersion = "protocol"
        case method
    }
}

public struct ControlRequestParams<Params: Decodable>: Decodable {
    public let params: Params
}

public struct EmptyParams: Codable, Sendable {
    public init() {}
}

/// A response line: a result or an error.
public enum ControlResponse {
    public static func success<Result: Encodable>(id: Int, result: Result) throws -> Data {
        var line = try ControlProtocol.makeEncoder().encode(Success(id: id, result: result))
        line.append(0x0A)
        return line
    }

    public static func failure(id: Int?, error: ControlError) -> Data {
        let body = Failure(
            id: id,
            error: Failure.Body(code: error.code.rpcCode, message: error.message, data: error)
        )
        // Encoding these plain fields cannot fail.
        var line = (try? ControlProtocol.makeEncoder().encode(body)) ?? Data()
        line.append(0x0A)
        return line
    }

    /// The result object or the error of a response line, as the app sent it.
    public static func parse(_ line: Data) throws -> Result<Data, ControlError> {
        guard let object = try JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            throw ControlError(.internal, "The answer is not a JSON object.")
        }
        if let error = object["error"] as? [String: Any] {
            let data = error["data"].flatMap { try? JSONSerialization.data(withJSONObject: $0) }
            if let data, let decoded = try? ControlProtocol.makeDecoder().decode(ControlError.self, from: data) {
                return .failure(decoded)
            }
            return .failure(ControlError(.internal, error["message"] as? String ?? "The app gave an error with no message."))
        }
        guard let result = object["result"] else {
            throw ControlError(.internal, "The answer has no result.")
        }
        return .success(try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes]))
    }

    struct Success<Result: Encodable>: Encodable {
        let jsonrpc = "2.0"
        let id: Int
        let result: Result
    }

    struct Failure: Encodable {
        struct Body: Encodable {
            let code: Int
            let message: String
            let data: ControlError
        }

        let jsonrpc = "2.0"
        let id: Int?
        let error: Body
    }
}
