import Foundation

/// Runs a recipe on one meeting. The model follows the recipe on the whole
/// transcript when it fits, else on parts whose replies it joins. Code keeps
/// only the sentences that a line or a note line supports, as for a
/// question. "Shorter summary" writes the summary again from the summary and
/// the notes.
actor MeetingRecipeWriter {
    static let recipeOutputTokens = 800

    private let model: MeetingSummaryModel

    init(model: MeetingSummaryModel) {
        self.model = model
    }

    func run(_ recipe: MeetingAskRecipe, on input: MeetingAskInput) async throws -> MeetingAnswerResult {
        do {
            return try await write(recipe, on: input)
        } catch let MeetingSummaryError.failed(failure) {
            throw MeetingAnswerError.failed(failure)
        }
    }

    /// The new summary body, with the notes lines word for word, as the
    /// summary writer keeps them.
    func shorterSummary(_ recipe: MeetingAskRecipe, of summary: MeetingAskSummary, notes: [String]) async throws -> String {
        do {
            let budget = MeetingSummaryWriter.budget(context: await model.contextTokens(), output: MeetingSummaryWriter.summaryOutputTokens)
            guard try await model.tokens(in: MeetingRecipePrompt.rewrite(recipe, summary: "", notes: []).text) <= budget else {
                throw MeetingAnswerError.questionTooLong
            }
            let request = MeetingRecipePrompt.rewrite(recipe, summary: summary.body, notes: notes)
            guard try await model.tokens(in: request.text) <= budget else {
                throw MeetingAnswerError.meetingTooLong
            }
            let reply = try await model.reply(to: request)
            try Task.checkCancellation()
            let body = MeetingSummaryText.body(reply)
            guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MeetingAnswerError.failed(.empty)
            }
            return MeetingSummaryText.keeping(summary.noteLines, in: body)
        } catch let MeetingSummaryError.failed(failure) {
            throw MeetingAnswerError.failed(failure)
        }
    }

    private func write(_ recipe: MeetingAskRecipe, on input: MeetingAskInput) async throws -> MeetingAnswerResult {
        let budget = MeetingSummaryWriter.budget(context: await model.contextTokens(), output: Self.recipeOutputTokens)
        let lines = input.lines.map(\.prompt)
        let notes = MeetingTerms(lines: input.notes)
        let transcript = MeetingTerms(lines: input.lines.map(\.text))
        func request(_ step: MeetingRecipePrompt.Step, _ indices: Range<Int>, notes: [String] = input.notes) -> MeetingSummaryRequest {
            MeetingRecipePrompt.recipe(recipe, step: step, transcript: lines[indices].joined(separator: "\n"), notes: notes, speakerLabels: input.speakerLabels)
        }
        func check(_ reply: String, lines kept: [Int], keepsFrame: Bool) -> MeetingAnswerResult {
            MeetingAnswerCheck(
                lines: input.lines,
                transcript: transcript,
                kept: kept,
                candidates: kept,
                notes: notes,
                noteCandidates: Array(input.notes.indices),
                keepsFrame: keepsFrame
            ).result(of: reply)
        }
        guard try await model.tokens(in: request(.whole, 0 ..< 0, notes: []).text) <= budget else {
            throw MeetingAnswerError.questionTooLong
        }
        let all = input.lines.indices
        let whole = request(.whole, all)
        let result: MeetingAnswerResult
        if try await model.tokens(in: whole.text) <= budget {
            let reply = try await model.reply(to: whole)
            try Task.checkCancellation()
            result = check(reply, lines: Array(all), keepsFrame: true)
        } else {
            guard try await model.tokens(in: request(.part, 0 ..< 0).text) <= budget else {
                throw MeetingAnswerError.meetingTooLong
            }
            let index = Dictionary(uniqueKeysWithValues: input.lines.enumerated().map { ($0.element.id, $0.offset) })
            var parts: [Checked] = []
            for range in try await split(lines, budget: budget, request: { request(.part, $0) }) {
                let reply = try await model.reply(to: request(.part, range))
                try Task.checkCancellation()
                parts.append(Checked(reply: reply, lines: Array(range), answer: check(reply, lines: Array(range), keepsFrame: false).answer))
            }
            let joined = try await join(parts.filter { !$0.answer.sentences.isEmpty }, recipe: recipe, budget: budget) { group, reply in
                let lines = Set(group.flatMap { $0.answer.sentences.compactMap { $0.cite.flatMap { index[$0.line] } } }).sorted()
                return Checked(reply: reply, lines: lines, answer: check(reply, lines: lines, keepsFrame: false).answer)
            }
            result = check(joined?.reply ?? "", lines: joined?.lines ?? [], keepsFrame: true)
        }
        AppLogger.shared.log(.info, "meeting recipe answered lines=\(input.lines.count) sentences=\(result.sentences.count) kept=\(result.answer.sentences.count)")
        return result
    }

    /// The line ranges, in time order, whose request fits `budget`: by an
    /// estimate from one count of all lines, then by the model's count.
    private func split(_ lines: [String], budget: Int, request: (Range<Int>) -> MeetingSummaryRequest) async throws -> [Range<Int>] {
        let all = lines.joined(separator: "\n")
        let tokensPerCharacter = Double(try await model.tokens(in: all)) / Double(max(1, all.count))
        let room = budget - (try await model.tokens(in: request(0 ..< 0).text))
        var parts: [Range<Int>] = []
        var start = 0
        while start < lines.count {
            var end = start
            var used = 0
            while end < lines.count {
                let tokens = Int((Double(lines[end].count + 1) * tokensPerCharacter).rounded(.up))
                guard end == start || used + tokens <= room else { break }
                used += tokens
                end += 1
            }
            while end - start > 1, try await model.tokens(in: request(start ..< end).text) > budget {
                end -= 1
            }
            guard try await model.tokens(in: request(start ..< end).text) <= budget else {
                throw MeetingAnswerError.meetingTooLong
            }
            parts.append(start ..< end)
            start = end
        }
        return parts
    }

    /// A reply of a part or a join, with the lines that it may cite and
    /// what the check kept of it.
    private struct Checked {
        let reply: String
        let lines: [Int]
        let answer: MeetingAnswer
    }

    /// Joins the checked answers of the parts in rounds: each round joins the
    /// runs of neighbor answers that fit one request and carries an answer
    /// that fits with no neighbor to the next round. Each join reply is
    /// checked against the lines that its group cited before it goes on. A
    /// round that joins nothing ends the recipe.
    private func join(
        _ answers: [Checked],
        recipe: MeetingAskRecipe,
        budget: Int,
        check: ([Checked], String) -> Checked
    ) async throws -> Checked? {
        func request(_ group: ArraySlice<Checked>) -> MeetingSummaryRequest {
            MeetingRecipePrompt.join(recipe, replies: group.map { $0.answer.text { "[\($0.time)]" } })
        }
        var answers = answers
        while answers.count > 1 {
            var joined: [Checked] = []
            var start = 0
            while start < answers.count {
                var end = start + 1
                while end < answers.count, try await model.tokens(in: request(answers[start ... end]).text) <= budget {
                    end += 1
                }
                if end - start < 2 {
                    joined.append(answers[start])
                } else {
                    let reply = try await model.reply(to: request(answers[start ..< end]))
                    try Task.checkCancellation()
                    let checked = check(Array(answers[start ..< end]), reply)
                    if !checked.answer.sentences.isEmpty {
                        joined.append(checked)
                    }
                }
                start = end
            }
            guard joined.count < answers.count else { throw MeetingAnswerError.meetingTooLong }
            answers = joined
        }
        return answers.first
    }
}

enum MeetingRecipePrompt {
    enum Step: Equatable {
        case whole
        case part
    }

    static let nothing = "This meeting has nothing for this recipe."

    static func recipe(_ recipe: MeetingAskRecipe, step: Step, transcript: String, notes: [String], speakerLabels: MeetingSpeakerLabels?) -> MeetingSummaryRequest {
        let block: String
        let kind: MeetingSummaryRequest.Kind
        switch step {
        case .whole:
            block = "<transcript>\n\(transcript)\n</transcript>"
            kind = .recipe
        case .part:
            block = "<transcript_part>\n\(transcript)\n</transcript_part>\n\nThis is one part of the transcript. Follow the instructions for this part only."
            kind = .recipePart
        }
        return MeetingSummaryRequest(
            kind: kind,
            instructions: "You follow instructions on a meeting transcript.",
            input: """
            \(block)

            <notes>
            \(notes.isEmpty ? "(none)" : notes.joined(separator: "\n"))
            </notes>

            Instructions:
            \(recipe.instructions)

            Rules:
            - Use only the transcript and the notes. Do not guess.
            - After each fact from the transcript, write the time of its line in square brackets as the line shows it: [mm:ss], or [h:mm:ss] after one hour. A fact from the notes gets no time.
            - Start each list item with "- ".
            \(MeetingSummaryPrompt.speakerRule(speakerLabels))
            - Write in the language of the transcript.
            """
        )
    }

    static func join(_ recipe: MeetingAskRecipe, replies: [String]) -> MeetingSummaryRequest {
        let results = replies.enumerated().map { "<result part=\"\($0.offset + 1)\">\n\($0.element)\n</result>" }.joined(separator: "\n")
        return MeetingSummaryRequest(
            kind: .recipeJoin,
            instructions: "You join the results of instructions on the parts of one meeting.",
            input: """
            \(results)

            These are the results of the instructions on the parts of one meeting, in meeting order.

            Instructions:
            \(recipe.instructions)

            Rules:
            - Join the results into one result that follows the instructions.
            - Keep each time in square brackets as it is, after its fact.
            - Leave out repeats. Add nothing that the results do not say.
            - Start each list item with "- ".
            """
        )
    }

    static func rewrite(_ recipe: MeetingAskRecipe, summary: String, notes: [String]) -> MeetingSummaryRequest {
        MeetingSummaryRequest(
            kind: .rewrite,
            instructions: "You edit the summary of a meeting.",
            input: """
            <summary>
            \(summary)
            </summary>

            <notes>
            \(notes.isEmpty ? "(none)" : notes.joined(separator: "\n"))
            </notes>

            Instructions:
            \(recipe.instructions)

            Rules:
            - Use only the summary and the notes.
            - Write Markdown: each heading starts with "## ", each list item with "- ".
            - Write in the language of the summary.
            """
        )
    }
}
