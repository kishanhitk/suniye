import SwiftUI

/// The button left of the search field: what the Meetings page lists.
struct MeetingScopeMenu: View {
    @Binding var scope: MeetingListScope
    /// The open action items of every meeting.
    let openActionItems: Int
    /// Each folder with the count of its meetings, in the order they were
    /// made.
    let folders: [(folder: MeetingFolder, count: Int)]
    /// The people of the most meetings.
    let people: [MeetingPerson]
    let newFolder: () -> Void

    /// The whole title when it fits; else the menu takes the width it gets,
    /// and its title ends with "…".
    var body: some View {
        ViewThatFits(in: .horizontal) {
            menu
                .fixedSize()
            menu
        }
    }

    private var menu: some View {
        Menu {
            choice(.all)
            choice(.openActionItems)
                .badge(openActionItems)
            Section("Folders") {
                ForEach(folders, id: \.folder.id) { entry in
                    choice(.folder(entry.folder.id))
                        .badge(entry.count)
                }
                Button("New Folder…", action: newFolder)
            }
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
            Text(title(of: scope))
        }
    }

    private func title(of scope: MeetingListScope) -> String {
        switch scope {
        case .all: "All meetings"
        case .openActionItems: "Open action items"
        case .trash: "Trash"
        case .people, .person, .company: "People"
        case let .folder(id): folders.first { $0.folder.id == id }?.folder.name ?? ""
        }
    }

    private func choice(_ value: MeetingListScope) -> some View {
        Button {
            scope = value
        } label: {
            if value == scope {
                Label(title(of: value), systemImage: "checkmark")
            } else {
                Text(title(of: value))
            }
        }
    }
}
