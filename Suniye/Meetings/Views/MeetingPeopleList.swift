import SwiftUI

/// The People page: the people or the companies of the recorded meetings,
/// newest meeting first.
struct MeetingPeopleList: View {
    let meetings: MeetingCoordinator
    let tab: MeetingPeopleTab
    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        DetailScrollContainer {
            MeetingBackLink(title: "Meetings") {
                meetings.listScope = .all
            }
            HStack(alignment: .center) {
                DetailPageTitle(title: "People")
                Spacer()
                Picker("List", selection: Binding(get: { tab }, set: { meetings.listScope = .people($0) })) {
                    Text("People").tag(MeetingPeopleTab.people)
                    Text("Companies").tag(MeetingPeopleTab.companies)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            TranscriptSearchBar(
                searchText: $searchText,
                isSearchFocused: $isSearchFocused,
                placeholder: tab == .people ? "Search people" : "Search companies"
            )
            switch tab {
            case .people: peopleList
            case .companies: companyList
            }
        }
        .onChange(of: tab) {
            searchText = ""
        }
    }

    @ViewBuilder
    private var peopleList: some View {
        let people = meetings.people.people.filter { matches($0.name) || $0.email.map(matches) == true }
        if meetings.people.people.isEmpty {
            EmptyStateCard(icon: "person.2", title: "No People Yet", detail: "The people of your meetings’ calendar events show here.")
        } else if people.isEmpty {
            EmptyStateCard(icon: "magnifyingglass", title: "No Matches", detail: "No people match this search.")
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(people) { person in
                    MeetingPersonRow(
                        name: person.name,
                        detail: person.company?.name,
                        counts: MeetingPeopleText.meetings(person.meetingIDs.count, latest: person.latest, now: meetings.agenda.today)
                    ) {
                        meetings.listScope = .person(person.key)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var companyList: some View {
        let companies = meetings.people.companies.filter { matches($0.name) || matches($0.domain) }
        if meetings.people.companies.isEmpty {
            EmptyStateCard(icon: "building.2", title: "No Companies Yet", detail: "Companies come from the email addresses of the people of your meetings.")
        } else if companies.isEmpty {
            EmptyStateCard(icon: "magnifyingglass", title: "No Matches", detail: "No companies match this search.")
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(companies) { company in
                    MeetingPersonRow(
                        name: company.name,
                        detail: nil,
                        counts: MeetingPeopleText.people(company.peopleCount) + " · "
                            + MeetingPeopleText.meetings(company.meetingIDs.count, latest: company.latest, now: meetings.agenda.today)
                    ) {
                        meetings.listScope = .company(company.domain)
                    }
                }
            }
        }
    }

    private func matches(_ text: String) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}

/// How the people screens write their counts.
enum MeetingPeopleText {
    /// "12 meetings · Today", "1 meeting · 10 Nov".
    static func meetings(_ count: Int, latest: Date, now: Date) -> String {
        (count == 1 ? "1 meeting" : "\(count) meetings") + " · " + MeetingDayText.text(latest, now: now)
    }

    /// "6 people", "1 person".
    static func people(_ count: Int) -> String {
        count == 1 ? "1 person" : "\(count) people"
    }

    /// "PS" for "Priya Shah", "A" for "arjun@example.com".
    static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace)
        guard let first = words.first?.first else { return "" }
        guard words.count > 1, let last = words.last?.first else { return String(first).uppercased() }
        return (String(first) + String(last)).uppercased()
    }
}

/// The initials of a person or company in a circle.
struct MeetingInitials: View {
    let name: String
    var size: CGFloat = 32

    var body: some View {
        Text(MeetingPeopleText.initials(name))
            .font(.system(size: size * 0.38, weight: .semibold))
            .foregroundStyle(MainWindowPalette.secondaryText)
            .frame(width: size, height: size)
            .background(Circle().fill(Color.primary.opacity(0.08)))
            .accessibilityHidden(true)
    }
}

/// One person or company: initials, name, company, and "12 meetings · Today".
private struct MeetingPersonRow: View {
    let name: String
    let detail: String?
    let counts: String
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .center, spacing: 12) {
                MeetingInitials(name: name)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(AppTypography.bodyMedium)
                        .lineLimit(1)
                    if let detail {
                        Text(detail)
                            .font(AppTypography.body)
                            .foregroundStyle(MainWindowPalette.secondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 12)
                Text(numbers: counts)
                    .font(AppTypography.body)
                    .foregroundStyle(MainWindowPalette.secondaryText)
            }
            .padding(.vertical, AppMetrics.listRowVerticalPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle(pressedScale: 0.995))
    }
}
