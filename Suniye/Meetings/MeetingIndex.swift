import Foundation
import SQLite3

/// One transcript line in the index of finished meetings.
struct MeetingIndexLine: Hashable, Sendable {
    let meetingID: UUID
    /// The line's place in its meeting's transcript, from 0.
    let position: Int
    let segmentID: UUID
    let track: MeetingTrack
    let audioStart: Int
    /// The time that the meeting page shows for the line.
    let seconds: Int
    let text: String
    /// The name that an imported transcript gives the line.
    let speaker: String?

    /// The final transcript of a meeting as the index holds it, with the
    /// times that the meeting page shows. `segments`: as the store holds
    /// them.
    static func lines(of record: MeetingRecord, segments: [MeetingSegment]) -> [MeetingIndexLine] {
        let timeline = MeetingTimeline(pauses: record.pauses)
        return MeetingTranscript.final(segments, of: record).enumerated().map { position, segment in
            MeetingIndexLine(
                meetingID: record.id,
                position: position,
                segmentID: segment.id,
                track: segment.track,
                audioStart: segment.audioStart,
                seconds: Int(timeline.wallSeconds(forSample: segment.audioStart).rounded(.down)),
                text: segment.text,
                speaker: segment.speaker
            )
        }
    }
}

/// The transcript lines of the finished meetings, searchable by their terms
/// (`MeetingTerms`), in `meetings-index.sqlite` in the store's folder. Ask
/// your meetings reads it; the meetings themselves stay in their folders.
actor MeetingIndex {
    /// The lines that one search returns at most.
    static let searchLimit = 200

    private let fileURL: URL
    private var database: OpaquePointer?
    /// The number of the last write that ended, as the coordinator numbers
    /// its writes; the launch check is write 1.
    private var written = 0
    private var waiters: [UUID: (write: Int, continuation: CheckedContinuation<Void, Never>)] = [:]
    /// The meetings whose last write failed: the index can hold text that
    /// their transcript no longer has, so no search returns their lines.
    private(set) var unusable: Set<UUID> = []

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    init(store: MeetingStore) {
        self.init(fileURL: store.rootDirectory.appendingPathComponent("meetings-index.sqlite"))
    }

    deinit {
        sqlite3_close(database)
    }

    /// The digest that the launch check compares: the lines' segment IDs,
    /// tracks, times, speakers and texts, in order. A line without a speaker
    /// reads as before speakers were stored, so recorded meetings are not
    /// indexed again.
    static func digest(_ lines: [MeetingIndexLine]) -> String {
        MeetingTextDigest.text(lines.map { "\($0.segmentID)\t\($0.track.rawValue)\t\($0.audioStart)\t\($0.seconds)\t\($0.speaker.map { "\($0)\t" } ?? "")\($0.text)" }.joined(separator: "\n"))
    }

    // MARK: - Launch check

    /// Removes every meeting that is not in `ids`, the finished meetings.
    func removeAll(except ids: Set<UUID>) {
        for id in indexedMeetings().subtracting(ids) {
            remove(id)
        }
    }

    /// Write `write` ended: the reads that wait for it go on.
    func ended(_ write: Int) {
        written = max(written, write)
        for (id, waiter) in waiters where waiter.write <= written {
            waiters[id] = nil
            waiter.continuation.resume()
        }
    }

    /// Returns once write `write` and the writes before it have ended, or at
    /// once when the task is cancelled.
    func wait(through write: Int) async {
        guard written < write else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume()
                } else {
                    waiters[id] = (write, continuation)
                }
            }
        } onCancel: {
            Task { await self.stopWaiting(id) }
        }
    }

    private func stopWaiting(_ id: UUID) {
        waiters.removeValue(forKey: id)?.continuation.resume()
    }

    // MARK: - Writes

    /// Puts the final transcript of a finished meeting in the index, unless
    /// the index holds it already.
    func sync(_ record: MeetingRecord, segments: [MeetingSegment]) {
        let lines = MeetingIndexLine.lines(of: record, segments: segments)
        guard unusable.contains(record.id) || digest(of: record.id) != Self.digest(lines) else { return }
        replace(record.id, lines: lines)
    }

    /// Puts the meeting's lines in place of the ones that the index holds.
    func replace(_ id: UUID, lines: [MeetingIndexLine]) {
        guard let database = open() else {
            unusable.insert(id)
            return
        }
        let tagger = MeetingTerms.tagger()
        do {
            try execute("BEGIN IMMEDIATE")
            try delete(id)
            let insert = try prepare("INSERT INTO lines (meeting, position, segment, track, start, seconds, text, terms, speaker) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)")
            defer { sqlite3_finalize(insert) }
            for line in lines {
                sqlite3_reset(insert)
                bind(insert, 1, id.uuidString)
                sqlite3_bind_int64(insert, 2, Int64(line.position))
                bind(insert, 3, line.segmentID.uuidString)
                bind(insert, 4, line.track.rawValue)
                sqlite3_bind_int64(insert, 5, Int64(line.audioStart))
                sqlite3_bind_int64(insert, 6, Int64(line.seconds))
                bind(insert, 7, line.text)
                bind(insert, 8, MeetingTerms.terms(in: line.text, tagger: tagger).sorted().joined(separator: " "))
                // A reset keeps the bindings of the line before.
                if let speaker = line.speaker {
                    bind(insert, 9, speaker)
                } else {
                    sqlite3_bind_null(insert, 9)
                }
                guard sqlite3_step(insert) == SQLITE_DONE else { throw IndexError(database) }
            }
            let meeting = try prepare("INSERT INTO meetings (id, digest) VALUES (?, ?)")
            defer { sqlite3_finalize(meeting) }
            bind(meeting, 1, id.uuidString)
            bind(meeting, 2, Self.digest(lines))
            guard sqlite3_step(meeting) == SQLITE_DONE else { throw IndexError(database) }
            try execute("COMMIT")
            unusable.remove(id)
        } catch {
            try? execute("ROLLBACK")
            unusable.insert(id)
            fail("replace", error)
        }
    }

    /// The meeting's transcript cannot be read: no search returns its lines
    /// until a sync puts them in again.
    func hide(_ id: UUID) {
        unusable.insert(id)
    }

    /// Merges the full-text index after a delete: its old segments still
    /// hold the deleted terms, and `secure_delete` zeros the pages that the
    /// merge frees. A failure keeps `pending` for the next purge.
    func purge() {
        guard open() != nil else { return }
        do {
            guard try count("SELECT pending FROM index_state") == 1 else { return }
            try execute("BEGIN IMMEDIATE")
            try execute("INSERT INTO lines_fts (lines_fts) VALUES ('optimize')")
            try execute("UPDATE index_state SET pending = 0")
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            fail("purge", error)
        }
    }

    func remove(_ id: UUID) {
        guard open() != nil else {
            unusable.insert(id)
            return
        }
        do {
            try execute("BEGIN IMMEDIATE")
            try delete(id)
            try execute("COMMIT")
            unusable.remove(id)
        } catch {
            try? execute("ROLLBACK")
            unusable.insert(id)
            fail("remove", error)
        }
    }

    // MARK: - Reads

    /// A line that a search finds.
    struct Found: Sendable {
        let line: MeetingIndexLine
        /// The weight of the wanted terms that the line holds.
        let score: Double
    }

    /// A search that could not read the index, or that none of its meetings
    /// can answer because their writes failed.
    struct SearchError: Error {}

    /// The lines of `meetings`, by their place in the Ask's order, that hold
    /// a wanted term (`MeetingLineSearch.wanted`), weighed by the rarity of
    /// the term over the same meetings, so a meeting that the Ask does not
    /// read changes nothing. Between lines of the same score, the lines of
    /// the meeting with the lower place come first. The best lines for the
    /// terms of the question come first, then the best other lines for the
    /// terms of the search words; at most `searchLimit` from each. Reads in
    /// one turn of the actor, so no write comes between the reads.
    func candidates(question: Set<String>, searchWords: Set<String>, in meetings: [UUID: Int]) throws -> [Found] {
        guard !meetings.isEmpty else { return [] }
        let usable = Set(meetings.keys).subtracting(unusable)
        guard !usable.isEmpty else {
            AppLogger.shared.log(.error, "meeting index search has no usable meeting meetings=\(meetings.count)")
            throw SearchError()
        }
        guard open() != nil else { throw SearchError() }
        do {
            return try candidates(question: question, searchWords: searchWords, usable: usable, places: meetings)
        } catch {
            fail("search", error)
            throw SearchError()
        }
    }

    private func candidates(question: Set<String>, searchWords: Set<String>, usable: Set<UUID>, places: [UUID: Int]) throws -> [Found] {
        let list = usable.map { "'\($0.uuidString)'" }.joined(separator: ",")
        let counts = Counts(
            lineCount: try count("SELECT count(*) FROM lines WHERE meeting IN (\(list))"),
            terms: try holders(of: question.union(searchWords), in: usable).mapValues { $0.values.reduce(0, +) }
        )
        let weights = MeetingLineSearch.wanted(question: question, searchWords: searchWords, in: counts)
            .reduce(into: [String: Double]()) { $0[$1.key] = $1.value * counts.weight($1.key) }
        var found: [Found] = []
        var seen: Set<MeetingIndexLine> = []
        for search in [question, searchWords.subtracting(question)] {
            let searched = search.filter { weights[$0] != nil }
            guard !searched.isEmpty else { continue }
            let matches = try rows(matching: searched, in: list)
            let best = matches
                .map { row in (row: row, score: Self.score(row.terms, searched, weights), place: places[row.line.meetingID] ?? Int.max) }
                .sorted {
                    if $0.score != $1.score { return $0.score > $1.score }
                    if $0.place != $1.place { return $0.place < $1.place }
                    return ($0.row.line.meetingID.uuidString, $0.row.line.position) < ($1.row.line.meetingID.uuidString, $1.row.line.position)
                }
                .prefix(Self.searchLimit)
            for match in best where seen.insert(match.row.line).inserted {
                found.append(Found(line: match.row.line, score: Self.score(match.row.terms, weights.keys, weights)))
            }
        }
        return found
    }

    /// How many lines of each of `meetings` hold each of `terms`. A meeting
    /// whose write failed holds none.
    func lineCounts(of terms: Set<String>, in meetings: Set<UUID>) throws -> [String: [UUID: Int]] {
        guard open() != nil else { throw SearchError() }
        do {
            return try holders(of: terms, in: meetings.subtracting(unusable))
        } catch {
            fail("line counts", error)
            throw SearchError()
        }
    }

    /// For each of `meetings` with a line that holds one of `terms`: its line
    /// with the most of them that are not `names`, then with the most of
    /// them, the first one of equals, and those it holds. A meeting whose
    /// write failed has none.
    func bestLines(holding terms: Set<String>, names: Set<String>, in meetings: Set<UUID>) throws -> [UUID: (line: MeetingIndexLine, terms: Set<String>)] {
        let usable = meetings.subtracting(unusable)
        guard !usable.isEmpty, !terms.isEmpty else { return [:] }
        guard open() != nil else { throw SearchError() }
        do {
            var best: [UUID: (line: MeetingIndexLine, terms: Set<String>)] = [:]
            for row in try rows(matching: terms, in: usable.map { "'\($0.uuidString)'" }.joined(separator: ",")) {
                let held = row.terms.intersection(terms)
                if let found = best[row.line.meetingID] {
                    let rank = { (terms: Set<String>) in (terms.subtracting(names).count, terms.count) }
                    if rank(found.terms) > rank(held) || rank(found.terms) == rank(held) && found.line.position < row.line.position {
                        continue
                    }
                }
                best[row.line.meetingID] = (row.line, held)
            }
            return best
        } catch {
            fail("best lines", error)
            throw SearchError()
        }
    }

    /// The lines with one of `terms` from the one of `later`, by their place
    /// in the Ask's order, whose best line holds the most of them. A term
    /// weighs more the fewer of `meetings` hold it, and a rare term far more
    /// than some common ones. Empty when that line holds no more than one term
    /// of two meetings can weigh: two texts about other things share a word.
    func closest(to terms: Set<String>, among later: [UUID: Int], of meetings: Set<UUID>) throws -> [Found] {
        let usable = meetings.subtracting(unusable)
        let list = usable.intersection(later.keys).map { "'\($0.uuidString)'" }.joined(separator: ",")
        guard !list.isEmpty else { return [] }
        guard open() != nil else { throw SearchError() }
        do {
            let weight = { (holders: Int) in pow(log(1 + Double(usable.count) / Double(holders)), 2) }
            let weights = try holders(of: terms, in: usable).mapValues { weight($0.count) }
            guard !weights.isEmpty else { return [] }
            let found = try rows(matching: weights.keys, in: list).map { Found(line: $0.line, score: Self.score($0.terms, weights.keys, weights)) }
            let place = { (found: Found) in later[found.line.meetingID] ?? Int.max }
            guard let best = found.min(by: { $0.score != $1.score ? $0.score > $1.score : place($0) < place($1) }), best.score > weight(2) else { return [] }
            return found.filter { $0.line.meetingID == best.line.meetingID }
        } catch {
            fail("closest", error)
            throw SearchError()
        }
    }

    /// For each of `terms`, the ones of `meetings` that hold it, with the
    /// number of their lines that do. The full-text index has no vowel signs
    /// of Hindi, so it takes "मिला" for "मेला": the line must hold the whole
    /// term.
    private func holders(of terms: Set<String>, in meetings: Set<UUID>) throws -> [String: [UUID: Int]] {
        try terms.reduce(into: [:]) { holders, term in
            let statement = try prepare(
                "SELECT l.meeting, count(*) FROM lines_fts f JOIN lines l ON l.id = f.rowid WHERE lines_fts MATCH ? AND instr(' ' || l.terms || ' ', ?) GROUP BY l.meeting"
            )
            defer { sqlite3_finalize(statement) }
            bind(statement, 1, Self.phrase(term))
            bind(statement, 2, " \(term) ")
            var step = sqlite3_step(statement)
            while step == SQLITE_ROW {
                if let id = UUID(uuidString: column(statement, 0)), meetings.contains(id) {
                    holders[term, default: [:]][id] = Int(sqlite3_column_int64(statement, 1))
                }
                step = sqlite3_step(statement)
            }
            guard step == SQLITE_DONE else { throw IndexError(database) }
        }
    }

    /// The lines with one of `terms`. `list`: the quoted IDs of their
    /// meetings.
    private func rows(matching terms: some Sequence<String>, in list: String) throws -> [(line: MeetingIndexLine, terms: Set<String>)] {
        try rows(
            """
            SELECT l.meeting, l.position, l.segment, l.track, l.start, l.seconds, l.text, l.terms, l.speaker FROM lines_fts f
            JOIN lines l ON l.id = f.rowid
            WHERE lines_fts MATCH ? AND l.meeting IN (\(list))
            """,
            text: terms.sorted().map(Self.phrase).joined(separator: " OR ")
        )
    }

    private static func score(_ held: Set<String>, _ terms: some Sequence<String>, _ weights: [String: Double]) -> Double {
        terms.compactMap { held.contains($0) ? weights[$0] : nil }.weightSum
    }

    /// Each line with the `before` lines before it and the `after` lines
    /// after it in its meeting, in order; read in one turn of the actor, so
    /// no write comes between them.
    func windows(around found: [MeetingIndexLine], before: Int, after: Int) throws -> [[MeetingIndexLine]] {
        guard open() != nil else { throw SearchError() }
        do {
            return try found.map { line in
                try rows(
                    "SELECT meeting, position, segment, track, start, seconds, text, terms, speaker FROM lines WHERE meeting = ? AND position BETWEEN \(max(0, line.position - before)) AND \(line.position + after) ORDER BY position",
                    text: line.meetingID.uuidString
                ).map(\.line)
            }
        } catch {
            fail("windows", error)
            throw SearchError()
        }
    }

    /// The number of lines of some meetings, and of those lines that hold
    /// each term.
    struct Counts: MeetingTermCounts, Sendable {
        let lineCount: Int
        let terms: [String: Int]

        func count(of term: String) -> Int {
            terms[term] ?? 0
        }
    }

    // MARK: - SQLite

    /// The SQLite result code only: the message can quote a search, which
    /// holds the words of a question.
    private struct IndexError: Error, CustomStringConvertible {
        let code: Int32

        init(_ database: OpaquePointer?) {
            code = database.map { sqlite3_extended_errcode($0) } ?? SQLITE_CANTOPEN
        }

        var description: String {
            "sqlite=\(code)"
        }
    }

    private static let schema = """
    CREATE TABLE IF NOT EXISTS meetings (id TEXT PRIMARY KEY, digest TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS lines (
        id INTEGER PRIMARY KEY, meeting TEXT NOT NULL, position INTEGER NOT NULL, segment TEXT NOT NULL,
        track TEXT NOT NULL, start INTEGER NOT NULL, seconds INTEGER NOT NULL, text TEXT NOT NULL, terms TEXT NOT NULL, speaker TEXT
    );
    CREATE INDEX IF NOT EXISTS lines_meeting ON lines (meeting, position);
    CREATE VIRTUAL TABLE IF NOT EXISTS lines_fts USING fts5(terms, content='lines', content_rowid='id', tokenize='unicode61 remove_diacritics 0');
    CREATE TRIGGER IF NOT EXISTS lines_insert AFTER INSERT ON lines BEGIN
        INSERT INTO lines_fts (rowid, terms) VALUES (new.id, new.terms);
    END;
    CREATE TRIGGER IF NOT EXISTS lines_delete AFTER DELETE ON lines BEGIN
        INSERT INTO lines_fts (lines_fts, rowid, terms) VALUES ('delete', old.id, old.terms);
    END;
    CREATE TABLE IF NOT EXISTS index_state (id INTEGER PRIMARY KEY CHECK (id = 1), pending INTEGER NOT NULL, cleaned INTEGER NOT NULL);
    INSERT OR IGNORE INTO index_state VALUES (1, 0, 0);
    """

    /// The database, opened and given its tables on first use; nil when it
    /// cannot open, and Ask your meetings then fails.
    private func open() -> OpaquePointer? {
        if let database {
            return database
        }
        do {
            // A Mac with no meeting has no meetings folder yet.
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            fail("folder", error)
            return nil
        }
        var opened: OpaquePointer?
        guard sqlite3_open_v2(fileURL.path, &opened, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            fail("open", IndexError(opened))
            sqlite3_close(opened)
            return nil
        }
        database = opened
        do {
            // The system default can be FAST, which leaves deleted text in
            // free pages.
            try execute("PRAGMA secure_delete = ON")
            try execute(Self.schema)
            if try count("SELECT COUNT(*) FROM pragma_table_info('lines') WHERE name = 'speaker'") == 0 {
                try execute("ALTER TABLE lines ADD COLUMN speaker TEXT")
            }
        } catch {
            fail("schema", error)
            sqlite3_close(opened)
            database = nil
            return nil
        }
        cleanOnce()
        return database
    }

    /// A file written before `secure_delete` can hold deleted text in free
    /// pages and in old full-text segments. A failure, often too little free
    /// disk for VACUUM, tries again at the next open.
    private func cleanOnce() {
        do {
            guard try count("SELECT cleaned FROM index_state") == 0 else { return }
            try execute("INSERT INTO lines_fts (lines_fts) VALUES ('optimize')")
            try execute("VACUUM")
            try execute("UPDATE index_state SET cleaned = 1, pending = 0")
        } catch {
            let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }
            let free = FreeDiskSpace.bytes(at: fileURL)
            AppLogger.shared.log(.error, "meeting index not cleaned error=\(error) index_bytes=\(size.map(String.init) ?? "unknown") free_bytes=\(free.map(String.init) ?? "unknown")")
        }
    }

    /// A term as an FTS5 string, which matches the term as it is.
    private static func phrase(_ term: String) -> String {
        "\"\(term.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    private func digest(of id: UUID) -> String? {
        guard open() != nil, let statement = try? prepare("SELECT digest FROM meetings WHERE id = ?") else { return nil }
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, id.uuidString)
        return sqlite3_step(statement) == SQLITE_ROW ? column(statement, 0) : nil
    }

    private func indexedMeetings() -> Set<UUID> {
        guard open() != nil, let statement = try? prepare("SELECT id FROM meetings") else { return [] }
        defer { sqlite3_finalize(statement) }
        var ids: Set<UUID> = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let id = UUID(uuidString: column(statement, 0)) {
                ids.insert(id)
            }
        }
        return ids
    }

    private func delete(_ id: UUID) throws {
        try run("DELETE FROM lines WHERE meeting = ?", id)
        if sqlite3_changes(database) > 0 {
            try execute("UPDATE index_state SET pending = 1")
        }
        try run("DELETE FROM meetings WHERE id = ?", id)
    }

    private func run(_ sql: String, _ id: UUID) throws {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, id.uuidString)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw IndexError(database) }
    }

    /// The rows of `sql`, which selects meeting, position, segment, track,
    /// start, seconds, text, terms and speaker, in that order.
    private func rows(_ sql: String, text: String) throws -> [(line: MeetingIndexLine, terms: Set<String>)] {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, text)
        var rows: [(line: MeetingIndexLine, terms: Set<String>)] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE {
                return rows
            }
            guard step == SQLITE_ROW else { throw IndexError(database) }
            guard let meeting = UUID(uuidString: column(statement, 0)),
                  let segment = UUID(uuidString: column(statement, 2)),
                  let track = MeetingTrack(rawValue: column(statement, 3)) else { continue }
            let line = MeetingIndexLine(
                meetingID: meeting,
                position: Int(sqlite3_column_int64(statement, 1)),
                segmentID: segment,
                track: track,
                audioStart: Int(sqlite3_column_int64(statement, 4)),
                seconds: Int(sqlite3_column_int64(statement, 5)),
                text: column(statement, 6),
                speaker: sqlite3_column_text(statement, 8).map { String(cString: $0) }
            )
            rows.append((line, Set(column(statement, 7).split(separator: " ").map(String.init))))
        }
    }

    private func count(_ sql: String) throws -> Int {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw IndexError(database) }
        return Int(sqlite3_column_int64(statement, 0))
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw IndexError(database) }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { throw IndexError(database) }
        return statement
    }

    private func bind(_ statement: OpaquePointer?, _ index: Int32, _ text: String) {
        sqlite3_bind_text(statement, index, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }

    private func column(_ statement: OpaquePointer?, _ index: Int32) -> String {
        sqlite3_column_text(statement, index).map { String(cString: $0) } ?? ""
    }

    private func fail(_ step: String, _ error: Error) {
        AppLogger.shared.log(.error, "meeting index \(step) failed error=\(error)")
    }
}
