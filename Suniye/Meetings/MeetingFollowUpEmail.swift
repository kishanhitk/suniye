import Foundation
import Observation

/// One address of the To field.
struct MeetingMailRecipient: Equatable, Hashable, Sendable {
    let name: String
    let address: String

    /// The name, or the address when the calendar has no other name.
    var label: String {
        name.isEmpty ? address : name
    }
}

/// The follow-up email of a meeting, written by the app from the summary.
enum MeetingFollowUpEmail {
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

    /// The summary's "Decisions" and the open items of its action sections,
    /// in the words of the user, who sends the email, with dates in place of
    /// "tomorrow" and the like of a meeting of an earlier day.
    static func body(summary: String, of meeting: MeetingRecord, now: Date, calendar: Calendar) -> String {
        let dated = { MeetingTime.dated($0, startedAt: meeting.startedAt, endedAt: meeting.endedAt, now: now, calendar: calendar) }
        let decisions = MeetingActionItems.openSectionItems(named: ["decisions"], in: summary).map { line(dated($0)) }
        let steps = MeetingActionItems.openSectionItems(named: MeetingActionItems.sectionNames, in: summary).map { line(dated($0)) }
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

    /// One item with no final period, so that all lines end the same way.
    /// "..." and "5 p.m." keep theirs.
    private static func line(_ item: String) -> String {
        var text = MeetingPronouns.firstPerson(MeetingPronouns.withoutLabels(item))
        if text.hasSuffix("."), !text.dropLast().hasSuffix("."), text.split(separator: " ").last?.contains(/\p{L}\.\p{L}/) != true {
            text.removeLast()
        }
        return text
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
    var text: String
    private(set) var openFailed = false

    /// What the last commit left in the field: text that is not an address.
    private var invalidText: String?
    private let meetings: MeetingCoordinator
    private let id: UUID

    init(meetings: MeetingCoordinator, record: MeetingRecord, body: String) {
        self.meetings = meetings
        id = record.id
        recipients = MeetingFollowUpEmail.recipients(of: record.event, people: meetings.people)
        subject = MeetingFollowUpEmail.subject(title: record.title)
        text = body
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
        guard commitAddresses() else { return false }
        openFailed = !meetings.openEmail(to: recipients.map(\.address), subject: subject, body: text)
        return !openFailed
    }
}
