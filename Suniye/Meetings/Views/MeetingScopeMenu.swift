import SwiftUI

/// The button left of the search field: what the Meetings page lists.
struct MeetingScopeMenu: View {
    @Binding var scope: MeetingListScope
    /// The open action items of every meeting.
    let openActionItems: Int

    var body: some View {
        Menu {
            choice(.all)
            choice(.openActionItems)
                .badge(openActionItems)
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
