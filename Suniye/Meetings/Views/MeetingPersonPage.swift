import SwiftUI

/// The page of a person or of a company: the open action items of their
/// meetings, their events of today and tomorrow, their recorded meetings,
/// and an Ask about their meetings.
struct MeetingPersonPage: View {
    enum Subject {
        case person(MeetingPerson)
        case company(MeetingCompany)
    }

    let meetings: MeetingCoordinator
    let appState: AppState
    let subject: Subject
    @State private var actions = MeetingActions()
    @State private var texts: [UUID: MeetingListText] = [:]
    @State private var rows: [MeetingActionItemRow] = []
    /// The checks of this visit of the page.
    @State private var checks = MeetingItemChecks()

    var body: some View {
        VStack(spacing: 0) {
            DetailScrollContainer {
                MeetingBackLink(title: "People") {
                    meetings.listScope = .people(isCompany ? .companies : .people)
                }
                header
                actionItems
                meetingList
            }
            .aboveMeetingAsk()
            MeetingLibraryAsk(meetings: meetings, appState: appState, scope: scope, placeholder: "Ask about \(name)")
                .id(scope)
                .padding(.horizontal, AppMetrics.detailPaddingHorizontal)
                .padding(.bottom, AppMetrics.detailPaddingBottom)
                .layoutPriority(1)
        }
        .meetingActionDialogs(actions, meetings: meetings)
        .task(id: ListTextLoad(value: meetingIDs, revision: meetings.listTextRevision)) {
            let loaded = await meetings.actionItemGroups(of: records).flatMap(\.rows)
            if !Task.isCancelled {
                rows = loaded
                checks.publish(loaded)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            MeetingInitials(name: name, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                DetailPageTitle(title: name)
                    .lineLimit(1)
                Text(numbers: meta)
                    .font(AppTypography.body)
                    .foregroundStyle(MainWindowPalette.secondaryText)
                    .textSelection(.enabled)
            }
        }
    }

    /// The open items, and the ones checked in this visit.
    @ViewBuilder
    private var actionItems: some View {
        let shown = rows.filter { !$0.item.isDone || checks.checkedHere.contains($0.id) }
        if !shown.isEmpty {
            LazyVStack(alignment: .leading, spacing: 0) {
                sectionHeader("Open action items")
                ForEach(shown) { row in
                    if let record = meetings.record(row.meetingID) {
                        MeetingActionItemRowView(
                            row: row,
                            detail: "\(record.title) · \(MeetingDayText.text(record.startedAt, now: meetings.agenda.today))",
                            done: checks.isDone(row),
                            canCheck: meetings.canCheckActionItems(of: record.id),
                            reminders: meetings.reminderSync,
                            toggle: { checks.toggle(row, done: $0, from: .personPage, meetings: meetings) },
                            open: { open(record.id, tab: .summary) },
                            addToReminders: { actions.addToReminders(row.meetingID, key: row.item.key, meetings: meetings) }
                        )
                    }
                }
            }
        }
    }

    /// Their live recording, their events of today and tomorrow, then their
    /// recorded meetings, newest first.
    private var meetingList: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            sectionHeader("Meetings")
            if let live = meetings.live, meetingIDs.contains(live.id) {
                LiveMeetingRow(session: live) { open(live.id, tab: nil) }
            }
            ForEach(upcoming, id: \.id) { event in
                MeetingComingUpRow(
                    event: event,
                    detail: detail(of: event),
                    now: meetings.agenda.now,
                    canRecord: meetings.live == nil,
                    open: { actions.open(event, meetings: meetings) },
                    record: { actions.record(event, meetings: meetings) }
                )
            }
            ForEach(records.filter { $0.id != meetings.live?.id }, id: \.id) { record in
                let isToday = Calendar.autoupdatingCurrent.isDate(record.startedAt, inSameDayAs: meetings.agenda.today)
                MeetingRow(record: record, snippet: snippet(for: record, isToday: isToday), showsDay: !isToday) {
                    open(record.id, tab: nil)
                }
                .task(id: ListTextLoad(value: record, revision: meetings.listTextRevision)) {
                    texts[record.id] = await meetings.listText(for: record.id)
                }
                .contextMenu {
                    MeetingMenuItems(record: record, meetings: meetings, actions: actions, isLive: false, includesOpen: true)
                }
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(AppTypography.caption)
            .tracking(0.8)
            .foregroundStyle(MainWindowPalette.tertiaryText)
            .padding(.bottom, 4)
    }

    /// "Today · in 1 h 30 min · Google Meet", "Tomorrow · Zoom".
    private func detail(of event: MeetingEvent) -> String {
        let now = meetings.agenda.now
        let day = MeetingEventText.day(of: event, now: now)
        let when = Calendar.autoupdatingCurrent.isDate(event.start, inSameDayAs: now)
            ? "\(day) · \(MeetingEventText.countdown(to: event, at: now))"
            : day
        return [when, event.callLink?.service.name ?? event.location].compactMap { $0 }.joined(separator: " · ")
    }

    /// "Today · " and the snippet for a meeting of today, whose row shows its
    /// time; the snippet for an older one, whose row shows its day.
    private func snippet(for record: MeetingRecord, isToday: Bool) -> String? {
        let snippet = texts[record.id]?.snippet(for: record.status)
        guard isToday else { return snippet }
        return ["Today", snippet].compactMap { $0 }.joined(separator: " · ")
    }

    /// `tab`: nil for the meeting page's own first tab.
    private func open(_ id: UUID, tab: MeetingTab?) {
        meetings.openMeetingTab = tab
        meetings.openMeetingID = id
    }

    // MARK: - Subject

    private var isCompany: Bool {
        if case .company = subject { return true }
        return false
    }

    private var name: String {
        switch subject {
        case let .person(person): person.name
        case let .company(company): company.name
        }
    }

    private var scope: MeetingLibraryScope {
        switch subject {
        case let .person(person): .person(person.key)
        case let .company(company): .company(company.domain)
        }
    }

    private var meetingIDs: [UUID] {
        switch subject {
        case let .person(person): person.meetingIDs
        case let .company(company): company.meetingIDs
        }
    }

    /// The recorded meetings of the subject, newest first.
    private var records: [MeetingRecord] {
        let ids = Set(meetingIDs)
        return meetings.recordedMeetings.filter { ids.contains($0.id) }
    }

    /// "priya.shah@northwind.dev · Northwind · 12 meetings", or
    /// "northwind.dev · 6 people · 18 meetings".
    private var meta: String {
        let count = meetingIDs.count == 1 ? "1 meeting" : "\(meetingIDs.count) meetings"
        switch subject {
        case let .person(person):
            return [person.email, person.company?.name, count].compactMap { $0 }.joined(separator: " · ")
        case let .company(company):
            return [company.domain, MeetingPeopleText.people(company.peopleCount), count].joined(separator: " · ")
        }
    }

    private var upcoming: [MeetingEvent] {
        meetings.agenda.upcoming.filter { event in
            switch subject {
            case let .person(person): meetings.people.event(event, has: person.key)
            case let .company(company): meetings.people.event(event, hasCompany: company.domain)
            }
        }
    }
}
