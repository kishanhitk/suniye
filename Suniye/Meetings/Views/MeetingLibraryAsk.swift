import SwiftUI

/// Ask your meetings, at the bottom of the Meetings page: the answer, the
/// Ask at work or its failure, above the field.
struct MeetingLibraryAsk: View {
    let meetings: MeetingCoordinator
    let appState: AppState
    @State private var question = ""
    @FocusState private var focused: Bool
    @State private var showsModelPanel = false
    /// The recipe editor shows; true when it starts with a new recipe.
    @State private var recipeEditor: Bool?

    var body: some View {
        let availability = MeetingSummaryAvailability(
            choice: meetings.settings.summaryModel,
            apple: appState.appleMagicFormatAvailability,
            localModel: appState.localGemmaMagicFormatAvailability
        )
        VStack(spacing: 10) {
            panel(availability)
            MeetingAskComposer(
                placeholder: "Ask your meetings",
                text: $question,
                focus: $focused,
                hasModel: (availability != .needsDownload && availability != .unavailable) || meetings.libraryMeetings.isEmpty,
                canAsk: true,
                recipes: meetings.asks.recipes.filter { $0.scope == .allMeetings },
                chips: [],
                ask: { text in
                    if ask(.question(text)) {
                        question = ""
                    }
                },
                run: { recipe in _ = ask(.recipe(recipe.request)) },
                newRecipe: { recipeEditor = true },
                editRecipes: { recipeEditor = false },
                showNeedsModel: { showsModelPanel = true }
            )
        }
        .sheet(isPresented: Binding(get: { recipeEditor != nil }, set: { if !$0 { recipeEditor = nil } })) {
            MeetingRecipeEditor(asks: meetings.asks, startsWithNewRecipe: recipeEditor == true, newRecipeScope: .allMeetings)
        }
        .onChange(of: availability) { _, availability in
            if case .ready = availability {
                showsModelPanel = false
            }
        }
        // An Ask that stops with no answer and no failure (Cancel, or a
        // change of a meeting that it reads) gives its question back, unless
        // the user types the next one.
        .onChange(of: meetings.asks.libraryQuestionBack, initial: true) { _, back in
            guard back != nil, let asked = meetings.asks.takeLibraryQuestionBack(), question.isEmpty else { return }
            question = asked
        }
    }

    private func ask(_ request: MeetingLibraryRequest) -> Bool {
        let asked = meetings.askLibrary(request)
        showsModelPanel = !asked
        return asked
    }

    @ViewBuilder
    private func panel(_ availability: MeetingSummaryAvailability) -> some View {
        let asks = meetings.asks
        if let working = asks.libraryWorking {
            MeetingAskCard(title: working.request.title) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Reading your meetings…")
                        .foregroundStyle(MainWindowPalette.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Cancel") {
                        asks.cancel()
                        focused = true
                    }
                    .keyboardShortcut(question.hasPrefix("/") && focused ? nil : .cancelAction)
                }
            }
        } else if showsModelPanel, availability == .needsDownload || availability == .unavailable {
            MeetingAskModelCard(availability: availability, appState: appState) { showsModelPanel = false }
        } else if let failure = asks.libraryFailure {
            MeetingAskCard(title: failure.submission.request.title, close: asks.closeLibrary) {
                MeetingAskFailureContent(
                    error: failure.error,
                    hosted: !failure.submission.engine.isOnDevice,
                    canRunOnThisMac: asks.onThisMacEngine != nil,
                    appState: appState,
                    tryAgain: meetings.tryAgainLibrary,
                    askOnThisMac: meetings.askLibraryOnThisMac
                )
            }
        } else if let answer = asks.libraryAnswer {
            MeetingAskCard(title: answer.request.title, close: asks.closeLibrary) {
                switch answer.content {
                case .noMeetings:
                    Text(MeetingLibraryPrompt.noMeetings)
                case let .answer(sentences) where sentences.sentences.isEmpty:
                    Text(MeetingLibraryPrompt.notSaid)
                case let .answer(text):
                    MeetingAnswerText(
                        sentences: text.sentences,
                        label: label,
                        source: { answer.lines[$0.line] },
                        open: meetings.openMeeting(at:)
                    )
                    MeetingAnswerCopyButton(text: text.text { "(\(label($0)))" })
                }
            }
        }
    }

    /// "Weekly product sync · Today · 00:47".
    private func label(_ cite: MeetingAnswer.Cite) -> String {
        guard let record = meetings.record(cite.meetingID) else { return cite.time }
        return "\(record.title) · \(Self.day(record.startedAt)) · \(cite.time)"
    }

    private static func day(_ date: Date, calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(date) {
            return "Today"
        }
        if calendar.isDateInYesterday(date) {
            return "Yesterday"
        }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
}
