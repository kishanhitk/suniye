import Foundation
import SuniyeControl

/// Text for people by default; with --json one JSON object on stdout, the
/// result as the app sent it, or `{"error": {...}}`.
enum Output {
    static func json(_ data: Data) {
        if let object = try? JSONSerialization.jsonObject(with: data),
           let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            FileHandle.standardOutput.write(pretty)
        } else {
            FileHandle.standardOutput.write(data)
        }
        FileHandle.standardOutput.write(Data("\n".utf8))
    }

    static func json<Value: Encodable>(_ value: Value) throws {
        json(try ControlProtocol.makeEncoder().encode(value))
    }

    static func error(_ error: ControlError, json: Bool) {
        guard json else {
            var text = "suniye: \(error.message)"
            if let matches = error.matches, !matches.isEmpty {
                text += "\nMatches: " + matches.joined(separator: ", ")
            }
            if let allowed = error.allowed, !allowed.isEmpty {
                text += "\nAllowed: " + allowed.joined(separator: ", ")
            }
            FileHandle.standardError.write(Data((text + "\n").utf8))
            return
        }
        struct Envelope: Encodable {
            let error: ControlError
        }
        if let data = try? ControlProtocol.makeEncoder().encode(Envelope(error: error)) {
            Output.json(data)
        }
    }

    static func line(_ text: String = "") {
        print(text)
    }

    static func decode<Value: Decodable>(_ type: Value.Type, _ data: Data) throws -> Value {
        do {
            return try ControlProtocol.makeDecoder().decode(type, from: data)
        } catch {
            throw ControlError(.internal, "The answer from Suniye has an unexpected shape: \(error)")
        }
    }

    /// The first 8 characters: enough to name a meeting or a dictation.
    static func shortID(_ id: String) -> String {
        String(id.prefix(8))
    }

    static func date(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    static func duration(_ seconds: Int?) -> String {
        guard let seconds else { return "-" }
        let hours = seconds / 3600
        let minutes = seconds % 3600 / 60
        return hours > 0 ? "\(hours) h \(minutes) min" : "\(max(minutes, seconds > 0 ? 1 : 0)) min"
    }
}
