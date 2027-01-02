import Foundation

/// A person of the recorded meetings: an attendee who is not the user.
struct MeetingPerson: Identifiable, Equatable {
    /// The email address, lowercased, or "name:" and the lowercased name
    /// for an attendee with no address.
    let key: String
    /// The name in the newest meeting.
    let name: String
    let email: String?
    let company: MeetingCompanyName?
    /// Newest first.
    let meetingIDs: [UUID]
    let latest: Date

    var id: String { key }
}

/// The company of an email domain: "northwind.dev" is "Northwind".
struct MeetingCompanyName: Equatable {
    let domain: String
    let name: String
}

struct MeetingCompany: Identifiable, Equatable {
    let domain: String
    let name: String
    let peopleCount: Int
    /// Newest first. A meeting with more than one person of the company
    /// counts once.
    let meetingIDs: [UUID]
    let latest: Date

    var id: String { domain }
}

/// The people and companies of the recorded meetings, from the attendees of
/// their events. Nothing comes from outside the Mac.
struct MeetingPeople: Equatable {
    /// The newest meeting first; between two people with the same newest
    /// meeting, more meetings first.
    let people: [MeetingPerson]
    /// In the order of `people`.
    let companies: [MeetingCompany]
    /// The user's email addresses, lowercased.
    let me: Set<String>

    /// `recorded`: the recorded meetings, newest first.
    init(recorded: [MeetingRecord], me: Set<String>) {
        self.me = me
        var personKeys: [String] = []
        var domains: [String] = []
        var found: [String: FoundPerson] = [:]
        var foundCompanies: [String: FoundCompany] = [:]
        for record in recorded {
            guard let event = record.event else { continue }
            var seenKeys: Set<String> = []
            var seenDomains: Set<String> = []
            for attendee in Self.others(in: event, me: me) {
                let key = Self.key(of: attendee)
                guard seenKeys.insert(key).inserted else { continue }
                if found[key] == nil {
                    personKeys.append(key)
                    found[key] = FoundPerson(attendee: attendee, latest: record.startedAt)
                }
                found[key]?.meetingIDs.append(record.id)
                guard let company = found[key]?.company else { continue }
                if foundCompanies[company.domain] == nil {
                    domains.append(company.domain)
                    foundCompanies[company.domain] = FoundCompany(name: company, latest: record.startedAt)
                }
                foundCompanies[company.domain]?.personKeys.insert(key)
                if seenDomains.insert(company.domain).inserted {
                    foundCompanies[company.domain]?.meetingIDs.append(record.id)
                }
            }
        }
        people = personKeys.compactMap { found[$0]?.person(key: $0) }
            .sorted { ($0.latest, $0.meetingIDs.count) > ($1.latest, $1.meetingIDs.count) }
        companies = domains.compactMap { foundCompanies[$0]?.company }
            .sorted { ($0.latest, $0.meetingIDs.count) > ($1.latest, $1.meetingIDs.count) }
    }

    private struct FoundPerson {
        let attendee: MeetingAttendee
        let company: MeetingCompanyName?
        let latest: Date
        var meetingIDs: [UUID] = []

        init(attendee: MeetingAttendee, latest: Date) {
            self.attendee = attendee
            company = attendee.email.flatMap(MeetingPeople.company(ofAddress:))
            self.latest = latest
        }

        func person(key: String) -> MeetingPerson {
            MeetingPerson(key: key, name: attendee.name, email: attendee.email, company: company, meetingIDs: meetingIDs, latest: latest)
        }
    }

    private struct FoundCompany {
        let name: MeetingCompanyName
        let latest: Date
        var personKeys: Set<String> = []
        var meetingIDs: [UUID] = []

        var company: MeetingCompany {
            MeetingCompany(domain: name.domain, name: name.name, peopleCount: personKeys.count, meetingIDs: meetingIDs, latest: latest)
        }
    }

    func person(_ key: String) -> MeetingPerson? {
        people.first { $0.key == key }
    }

    func company(_ domain: String) -> MeetingCompany? {
        companies.first { $0.domain == domain }
    }

    /// The people of the most meetings; between two, the newest meeting
    /// first.
    func mostMet(_ count: Int) -> [MeetingPerson] {
        Array(people.sorted { ($0.meetingIDs.count, $0.latest) > ($1.meetingIDs.count, $1.latest) }.prefix(count))
    }

    /// The attendees of `event` who are not the user.
    func others(in event: MeetingEvent) -> [MeetingAttendee] {
        Self.others(in: event, me: me)
    }

    /// `event` has the person of `key`.
    func event(_ event: MeetingEvent?, has key: String) -> Bool {
        guard let event else { return false }
        return others(in: event).contains { Self.key(of: $0) == key }
    }

    /// `event` has a person of the company of `domain`.
    func event(_ event: MeetingEvent?, hasCompany domain: String) -> Bool {
        guard let event else { return false }
        return others(in: event).contains { $0.email.map(Self.domain(ofAddress:)) == domain }
    }

    static func key(of attendee: MeetingAttendee) -> String {
        attendee.email.map { $0.lowercased() } ?? "name:" + attendee.name.lowercased()
    }

    /// The lowercased first word of a name; nil for an email address and for
    /// the label of an unnamed call track.
    static func firstName(of name: String) -> String? {
        guard !name.contains("@"), name != MeetingTrack.them.speakerLabel,
              let first = name.split(whereSeparator: \.isWhitespace).first
        else { return nil }
        return first.lowercased()
    }

    static func isMe(_ attendee: MeetingAttendee, me: Set<String>) -> Bool {
        attendee.isMe || attendee.email.map { me.contains($0.lowercased()) } == true
    }

    private static func others(in event: MeetingEvent, me: Set<String>) -> [MeetingAttendee] {
        event.attendees.filter { !isMe($0, me: me) }
    }

    // MARK: - Companies

    /// Mail services for anyone: their addresses have no company.
    private static let personalDomains: Set<String> = [
        "gmail.com", "googlemail.com", "icloud.com", "me.com", "mac.com", "outlook.com", "hotmail.com", "live.com",
        "proton.me", "protonmail.com", "aol.com", "gmx.com", "fastmail.com", "hey.com", "zoho.com",
    ]

    /// The second label of a country domain: "acme.co.uk" and "acme.com.au"
    /// are "Acme".
    private static let countrySecondLabels: Set<String> = ["co", "com", "net", "org", "ac", "edu", "gov", "ne", "or"]

    static func domain(ofAddress address: String) -> String {
        String(address.split(separator: "@").last ?? "").lowercased()
    }

    /// Nil for an address of a mail service for anyone, such as gmail.com or
    /// any yahoo domain.
    static func company(ofAddress address: String) -> MeetingCompanyName? {
        let domain = domain(ofAddress: address)
        let labels = domain.split(separator: ".").map(String.init)
        guard labels.count >= 2, !personalDomains.contains(domain) else { return nil }
        let isCountrySuffix = labels.count >= 3 && labels[labels.count - 1].count == 2 && countrySecondLabels.contains(labels[labels.count - 2])
        let suffixLength = isCountrySuffix ? 2 : 1
        let label = labels[labels.count - suffixLength - 1]
        guard label != "yahoo" else { return nil }
        return MeetingCompanyName(domain: domain, name: label.prefix(1).uppercased() + label.dropFirst())
    }
}
