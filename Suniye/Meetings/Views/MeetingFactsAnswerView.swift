import SwiftUI

/// The answer of Ask your meetings to a question about the meetings
/// themselves, written again from the meetings at each change: a new title
/// or invitation shows at once.
struct MeetingFactsAnswerView: View {
    let meetings: MeetingCoordinator
    let facts: MeetingFacts
    let answer: MeetingLibraryAnswer

    var body: some View {
        let shown = meetings.factsAnswer(facts, of: answer)
        VStack(alignment: .leading, spacing: 10) {
            Text(numbers: shown.heading)
                .font(AppTypography.bodyMedium)
            if !shown.rows.isEmpty {
                MeetingAnswerScroll {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(shown.rows) { row in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(numbers: row.text)
                                Spacer(minLength: 0)
                                if let id = row.meeting {
                                    Button("Open Meeting") { meetings.openSummary(of: id) }
                                        .buttonStyle(.link)
                                }
                            }
                        }
                    }
                }
            }
            if !shown.notes.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(shown.notes, id: \.self) { Text(numbers: $0) }
                }
                .foregroundStyle(MainWindowPalette.secondaryText)
            }
            MeetingAnswerCopyButton(text: shown.text)
        }
    }
}
