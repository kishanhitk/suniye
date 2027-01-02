import SwiftUI

/// The Ask of a list, at the bottom of its page: the answer, the Ask at work
/// or its failure of `scope`, above the field of `scope`.
struct MeetingLibraryAsk: View {
    let meetings: MeetingCoordinator
    let appState: AppState
    let scope: MeetingLibraryScope
    let placeholder: String
    @FocusState private var focused: Bool

    var body: some View {
        let availability = MeetingSummaryAvailability(
            choice: meetings.settings.summaryModel,
            apple: appState.appleMagicFormatAvailability,
            localModel: appState.localGemmaMagicFormatAvailability
        )
        // The body reads the draft, so the field shows a question that comes
        // back while the page shows.
        let _ = meetings.asks.libraryDraft(in: scope)
        let question = Binding(get: { meetings.asks.libraryDraft(in: scope) }, set: { meetings.asks.setLibraryDraft($0, in: scope) })
        VStack(spacing: 10) {
            panel(availability)
            MeetingAskComposer(
                placeholder: placeholder,
                text: question,
                focus: $focused,
                // The lists of the saved summaries need no model.
                hasModel: (availability != .needsDownload && availability != .unavailable) || meetings.libraryMeetings(in: scope).isEmpty
                    || meetings.libraryMeetings(of: .transcriptsAndSummaries, in: scope).contains { $0.summaryEngine != nil },
                canAsk: true,
                ask: { text in
                    if ask(.question(text)) {
                        question.wrappedValue = ""
                    }
                },
                showNeedsModel: { meetings.asks.showNeedsModel(in: scope) }
            )
        }
        .onChange(of: availability) { _, availability in
            if case .ready = availability {
                meetings.asks.modelBecameReady()
            }
        }
    }

    private func ask(_ request: MeetingAskRequest) -> Bool {
        meetings.askLibrary(request, in: scope)
    }

    @ViewBuilder
    private func panel(_ availability: MeetingSummaryAvailability) -> some View {
        let asks = meetings.asks
        if let request = asks.workingLibraryRequest(in: scope) {
            MeetingAskCard(title: request.title) {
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
                    .keyboardShortcut(.cancelAction)
                }
            }
        } else if asks.needsModel.contains(scope), availability == .needsDownload || availability == .unavailable {
            MeetingAskModelCard(availability: availability, appState: appState) { asks.closeNeedsModel(in: scope) }
        } else if let failure = asks.libraryFailure, failure.submission.scope == scope {
            MeetingAskCard(title: failure.submission.request.title, close: asks.closeLibrary) {
                MeetingAskFailureContent(
                    error: failure.error,
                    hosted: !failure.submission.engine.isOnDevice,
                    canRunOnThisMac: asks.onThisMacEngine != nil,
                    appState: appState,
                    tryAgain: {
                        if await !meetings.tryAgainLibrary() {
                            asks.showNeedsModel(in: scope)
                        }
                    },
                    askOnThisMac: meetings.askLibraryOnThisMac
                )
            }
        } else if let answer = asks.libraryAnswer, answer.scope == scope {
            MeetingAskCard(title: answer.request.title, close: asks.closeLibrary) {
                switch answer.content {
                case .noMeetings:
                    Text(MeetingLibraryPrompt.noMeetings)
                case let .noMeetingsFrom(time):
                    Text(MeetingLibraryPrompt.noMeetings(from: time))
                case let .answer(sentences) where sentences.sentences.isEmpty:
                    Text(MeetingLibraryPrompt.notFound)
                case let .answer(text):
                    let linkText = meetings.linkText(in: answer)
                    MeetingAnswerScroll {
                        MeetingAnswerText(
                            sentences: text.sentences,
                            label: linkText,
                            source: { answer.lines[$0.line] },
                            meeting: meetings.linkMeetings(),
                            open: open
                        )
                    }
                    if let coverage = answer.coverage {
                        Text(coverage)
                            .foregroundStyle(MainWindowPalette.secondaryText)
                    }
                    MeetingAnswerCopyButton(text: [text.text { "(\(linkText($0)))" }, answer.coverage].compactMap(\.self).joined(separator: "\n\n"))
                case let .openWork(ask):
                    MeetingOpenWorkAnswer(meetings: meetings, ask: ask, meetingIDs: answer.meetings)
                        .id(ask)
                }
            }
        }
    }

    private func open(_ target: MeetingAnswer.Sentence.Target) {
        switch target {
        case let .line(cite): meetings.openMeeting(at: cite)
        case let .summary(meeting): meetings.openSummary(of: meeting)
        }
    }
}
