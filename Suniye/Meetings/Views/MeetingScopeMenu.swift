import SwiftUI

/// The button left of the search field: what the Meetings page lists.
struct MeetingScopeMenu: View {
    @Binding var scope: MeetingListScope
    /// The open action items of every meeting.
    let openActionItems: Int
    /// The people of the most meetings.
    let people: [MeetingPerson]

    var body: some View {
        Menu {
            choice(.all)
            choice(.openActionItems)
                .badge(openActionItems)
            if !people.isEmpty {
                Section("People") {
                    ForEach(people) { person in
                        Button(person.name) { scope = .person(person.key) }
                            .badge(person.meetingIDs.count)
                    }
                    Button("All People…") { scope = .people(.people) }
                }
            }
            Divider()
            choice(.trash)
        } label: {
            Text(Self.title(of: scope))
        }
        .fixedSize()
    }

    static func title(of scope: MeetingListScope) -> String {
        switch scope {
        case .all: "All meetings"
        case .openActionItems: "Open action items"
        case .trash: "Trash"
        case .people, .person, .company: "People"
        }
    }

    private func choice(_ value: MeetingListScope) -> some View {
        Button {
            scope = value
        } label: {
            if value == scope {
                Label(Self.title(of: value), systemImage: "checkmark")
            } else {
                Text(Self.title(of: value))
            }
        }
    }
}
