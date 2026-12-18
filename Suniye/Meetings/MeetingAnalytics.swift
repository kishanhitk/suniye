import SuniyeAnalytics

extension MeetingTracks {
    init(_ tracks: [MeetingTrack]) {
        switch (tracks.contains(.you), tracks.contains(.them)) {
        case (true, true):
            self = .youThem
        case (true, false):
            self = .you
        case (false, true):
            self = .them
        case (false, false):
            self = .noTrack
        }
    }
}

extension MeetingCallCard {
    /// Nil for the reminder: its answers are not counted.
    var analyticsKind: MeetingCallCardKind? {
        switch self {
        case .offer:
            return .offer
        case .startedAutomatically:
            return .started
        case .callEnded:
            return .callEnded
        case .noSpeech:
            return .noSpeech
        case .fewWords:
            return .fewWords
        case .reminder:
            return nil
        }
    }
}

extension MeetingAskOutcome {
    init(_ error: MeetingAnswerError) {
        switch error {
        case .questionTooLong: self = .questionTooLong
        case .meetingTooLong: self = .meetingTooLong
        case .failed: self = .failed
        }
    }
}

extension MeetingAskKind {
    init(_ request: MeetingAskRequest) {
        switch request {
        case .question: self = .question
        case let .recipe(recipe): self = recipe.rewritesSummary ? .shorterSummary : .recipe
        case .missed: self = .missed
        }
    }
}
