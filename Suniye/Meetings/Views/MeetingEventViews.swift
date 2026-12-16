import SwiftUI

/// How the meeting screens write an event's times and people.
enum MeetingEventText {
    /// "2:30 to 3:00 PM", or "11:30 AM to 12:30 PM".
    static func timeRange(_ event: MeetingEvent) -> String {
        let calendar = Calendar.autoupdatingCurrent
        let samePeriod = (calendar.component(.hour, from: event.start) < 12) == (calendar.component(.hour, from: event.end) < 12)
        let start = samePeriod
            ? event.start.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
            : event.start.formatted(date: .omitted, time: .shortened)
        return "\(start) to \(event.end.formatted(date: .omitted, time: .shortened))"
    }

    /// "Today", "Tomorrow", or the date.
    static func day(of event: MeetingEvent, now: Date) -> String {
        let calendar = Calendar.autoupdatingCurrent
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(event.start, inSameDayAs: tomorrow) {
            return "Tomorrow"
        }
        return TranscriptBrowser.dayTitle(for: event.start, now: now, calendar: calendar)
    }

    /// "in 4 min", "in 1 h 5 min", or "now" once it started.
    static func countdown(to event: MeetingEvent, at now: Date) -> String {
        guard event.start > now else { return "now" }
        return "in " + MeetingDurationText.text(ceil(event.start.timeIntervalSince(now) / 60) * 60)
    }

    /// "6 people", with the user; nil for an event without a guest list.
    static func people(_ event: MeetingEvent) -> String? {
        switch event.attendees.count {
        case 0: return nil
        case 1: return "1 person"
        case let count: return "\(count) people"
        }
    }

    /// "Priya Shah, Arjun Rao, Meera Iyer +2": the other people, `limit` of
    /// them by name.
    static func names(_ event: MeetingEvent, limit: Int? = nil) -> String? {
        let names = event.others.map(\.name)
        guard !names.isEmpty else { return nil }
        guard let limit, names.count > limit else { return names.joined(separator: ", ") }
        return names.prefix(limit).joined(separator: ", ") + " +\(names.count - limit)"
    }
}

/// "With Priya Shah, Arjun Rao, Meera Iyer +2". A click on a cut list shows
/// every name.
struct MeetingAttendeesLine: View {
    static let shownNames = 3

    let event: MeetingEvent
    var limit: Int? = MeetingAttendeesLine.shownNames
    @State private var showsAll = false

    var body: some View {
        if let names = MeetingEventText.names(event, limit: limit) {
            let isCut = limit.map { event.others.count > $0 } ?? false
            Button {
                showsAll = true
            } label: {
                Text("With \(names)")
                    .font(AppTypography.body)
                    .foregroundStyle(MainWindowPalette.secondaryText)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.plain)
            .disabled(!isCut)
            .popover(isPresented: $showsAll, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(event.others.enumerated()), id: \.offset) { _, person in
                        Text(person.name)
                    }
                }
                .padding(14)
            }
        }
    }
}

/// Link to Event: the events near the meeting, or every event of its day.
struct MeetingLinkSheet: View {
    let meetings: MeetingCoordinator
    let record: MeetingRecord
    @Environment(\.dismiss) private var dismiss
    @State private var events: [MeetingEvent]?
    @State private var showsWholeDay = false
    @State private var chosen: MeetingEventID?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Link to an event")
                .font(AppTypography.cardTitle)
            if let events {
                if events.isEmpty {
                    Text(showsWholeDay ? "No events on this day." : "No events near this meeting.")
                        .foregroundStyle(MainWindowPalette.secondaryText)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(events) { event in
                                row(event)
                            }
                        }
                    }
                    .frame(maxHeight: 360)
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                ProgressView()
                    .controlSize(.small)
            }
            HStack {
                if !showsWholeDay {
                    Button(Calendar.autoupdatingCurrent.isDateInToday(record.startedAt) ? "Show All of Today" : "Show All of That Day") {
                        showsWholeDay = true
                    }
                        .buttonStyle(.link)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Link") {
                    guard let event = events?.first(where: { $0.id == chosen }) else { return }
                    Task {
                        await meetings.link(record.id, to: event)
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen == nil)
            }
        }
        .padding(20)
        .frame(width: 420)
        .task(id: showsWholeDay) {
            let found = showsWholeDay
                ? await meetings.agenda.meetings(onDayOf: record.startedAt)
                : await meetings.agenda.meetings(near: record.startedAt, to: record.endedAt ?? meetings.agenda.now)
            events = found.filter { $0.id != record.event?.id }
            if chosen == nil || !(events ?? []).contains(where: { $0.id == chosen }) {
                chosen = events?.first?.id
            }
        }
    }

    private func row(_ event: MeetingEvent) -> some View {
        Button {
            chosen = event.id
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: chosen == event.id ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(chosen == event.id ? Color.accentColor : MainWindowPalette.secondaryText)
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.title)
                        .font(AppTypography.bodyMedium)
                        .lineLimit(1)
                    Text(numbers: [MeetingEventText.timeRange(event), MeetingEventText.people(event)].compactMap { $0 }.joined(separator: " · "))
                        .font(AppTypography.body)
                        .foregroundStyle(MainWindowPalette.secondaryText)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 10)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(chosen == event.id ? Color.accentColor.opacity(0.1) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen == event.id ? .isSelected : [])
    }
}
