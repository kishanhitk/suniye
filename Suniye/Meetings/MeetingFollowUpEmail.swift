import Foundation
import Observation
import SuniyeAnalytics

/// The follow-up email draft in the interactive slot of `MeetingModelWork`.
struct MeetingEmailDraftWork: Sendable {
    let id = UUID()
    let engine: MeetingSummaryEngine
    let summary: String
}

/// One address of the To field.
struct MeetingMailRecipient: Equatable, Hashable, Sendable {
    let name: String
    let address: String

    /// The name, or the address when the calendar has no other name.
    var label: String {
        name.isEmpty ? address : name
    }
}

/// The follow-up email of a meeting, written by a model from the summary, or
/// from the summary's sections.
enum MeetingFollowUpEmail {
    /// The engines whose email eval passed. Any other engine gets the
    /// sections draft, with no request.
    static let modelEngines: Set<MeetingSummaryEngine> = [.localModel]
    static let outputTokens = 600

    static func subject(title: String) -> String {
        "Notes from \(title)"
    }

    /// The people of the event with an email address, without the user,
    /// each address once.
    static func recipients(of event: MeetingEvent?, people: MeetingPeople) -> [MeetingMailRecipient] {
        var seen: Set<String> = []
        return (event.map(people.others(in:)) ?? []).compactMap { attendee in
            guard let address = attendee.email, seen.insert(address.lowercased()).inserted else { return nil }
            return MeetingMailRecipient(name: attendee.name == address ? "" : attendee.name, address: address)
        }
    }

    /// The summary goes without its done tasks and with no task marks, so
    /// a done task cannot reach the email and no task mark reaches the model.
    static func request(summary: String) -> MeetingSummaryRequest {
        MeetingSummaryRequest(
            kind: .followUpEmail,
            instructions: "You write a short follow-up email from the user to the people in a meeting, from the summary of the meeting.",
            input: """
            Rules:
            - Start with a one-line greeting.
            - Then thank them in one sentence, and list what the meeting agreed and who does what next.
            - Keep each task with the words and the owner that the summary gives it.
            - End with a one-line closing.
            - Use only what the summary says. Do not add a name, a date, a number or a task that the summary does not have.
            - Write only the email: no subject line and no text before or after it.

            <summary>
            \(MeetingActionItems.withOpenTasksOnly(summary))
            </summary>
            """
        )
    }

    enum DraftError: Error {
        case summaryTooLong
    }

    /// The model's email. Throws `DraftError`, or `MeetingSummaryError` when
    /// the model fails.
    static func modelDraft(summary: String, on model: MeetingSummaryModel) async throws -> String {
        let request = request(summary: summary)
        let budget = MeetingSummaryWriter.budget(context: await model.contextTokens(), output: outputTokens)
        guard try await model.tokens(in: request.text) <= budget else {
            throw DraftError.summaryTooLong
        }
        return try await model.reply(to: request)
    }

    /// The email from the summary's "Decisions" and the open items of its
    /// action sections, with no model.
    static func sectionsDraft(summary: String) -> String {
        let decisions = MeetingActionItems.sectionItems(named: ["decisions"], in: summary).map(\.text)
        let steps = MeetingActionItems.sectionItems(named: MeetingActionItems.sectionNames, in: summary)
            .filter { !$0.isDone }
            .map(\.text)
        guard !decisions.isEmpty || !steps.isEmpty else {
            return "Hi all,\n\nThanks for your time."
        }
        var parts = ["Hi all,"]
        if !decisions.isEmpty {
            parts.append((["Thanks for your time. Here is what we agreed:"] + decisions.map { "- \($0)" }).joined(separator: "\n"))
        } else {
            parts.append("Thanks for your time.")
        }
        if !steps.isEmpty {
            parts.append((["Next steps:"] + steps.map { "- \($0)" }).joined(separator: "\n"))
        }
        parts.append("Thanks")
        return parts.joined(separator: "\n\n")
    }
}

/// A `mailto:` URL (RFC 6068).
enum MeetingMail {
    /// "name@host.tld": one "@", no spaces, a dot in the host.
    static func isAddress(_ text: String) -> Bool {
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, let host = parts.last, !parts[0].isEmpty,
              !text.contains(where: \.isWhitespace) else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        return labels.count >= 2 && labels.allSatisfy { !$0.isEmpty }
    }

    /// The longest body, in characters, that the email app takes whole
    /// from a `mailto:` URL.
    static let bodyLimit = 5_000

    static func carries(_ body: String) -> Bool {
        body.count <= bodyLimit
    }

    /// Nil `body`: the URL has no body.
    static func url(to addresses: [String], subject: String, body: String?) -> URL? {
        let to = addresses.map { encode($0, keeping: "@") }.joined(separator: ",")
        guard let body else {
            return URL(string: "mailto:\(to)?subject=\(encode(subject))")
        }
        let lines = body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
        return URL(string: "mailto:\(to)?subject=\(encode(subject))&body=\(encode(lines))")
    }

    private static func encode(_ text: String, keeping kept: String = "") -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        allowed.insert(charactersIn: kept)
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }
}

/// The state of one follow-up email sheet.
@MainActor
@Observable
final class MeetingFollowUpEmailEditor {
    var recipients: [MeetingMailRecipient]
    /// Addresses that are not chips yet.
    var addressText = ""
    var subject: String
    var text = ""
    /// Nil while the model writes the body.
    private(set) var draft: MeetingEmailDraft?
    private(set) var openFailed = false

    /// What the last commit left in the field: text that is not an address.
    private var invalidText: String?
    private let meetings: MeetingCoordinator
    private let id: UUID
    private let summary: String

    init(meetings: MeetingCoordinator, record: MeetingRecord, summary: String) {
        self.meetings = meetings
        id = record.id
        self.summary = summary
        recipients = MeetingFollowUpEmail.recipients(of: record.event, people: meetings.people)
        subject = MeetingFollowUpEmail.subject(title: record.title)
    }

    var isWriting: Bool {
        draft == nil
    }

    /// The meeting went to the Trash or was deleted.
    var meetingIsGone: Bool {
        meetings.record(id) == nil
    }

    /// The field holds the text that the last commit refused, unchanged.
    var showsInvalidAddress: Bool {
        invalidText != nil && invalidText == addressText
    }

    /// The body is too long for a `mailto:` URL: Open in Mail copies it for
    /// the user to paste.
    var isLong: Bool {
        !MeetingMail.carries(text)
    }

    /// Puts the subject, a blank line and the body on the clipboard.
    func copy() {
        meetings.copyText("Subject: \(subject)\n\n\(text)")
    }

    /// Fills the body. A cancel of the caller's task ends the model step.
    func write() async {
        guard let body = try? await meetings.followUpEmail(id, summary: summary) else { return }
        text = body.text
        draft = body.draft
    }

    /// Makes a chip of each address in the field, once. False when text that
    /// is not an address stays in the field.
    @discardableResult
    func commitAddresses() -> Bool {
        var invalid: [String] = []
        for part in addressText.split(separator: ",") {
            let address = part.trimmingCharacters(in: .whitespaces)
            guard !address.isEmpty else { continue }
            guard MeetingMail.isAddress(address) else {
                invalid.append(address)
                continue
            }
            if !recipients.contains(where: { $0.address.lowercased() == address.lowercased() }) {
                recipients.append(MeetingMailRecipient(name: "", address: address))
            }
        }
        addressText = invalid.joined(separator: ", ")
        invalidText = invalid.isEmpty ? nil : addressText
        return invalid.isEmpty
    }

    func remove(_ recipient: MeetingMailRecipient) {
        recipients.removeAll { $0 == recipient }
    }

    /// Opens the email in the email app; false when no app opened it, or
    /// when the field holds text that is not an address.
    func open() -> Bool {
        guard let draft, commitAddresses() else { return false }
        openFailed = !meetings.openEmail(to: recipients.map(\.address), subject: subject, body: text, draft: draft)
        return !openFailed
    }
}
