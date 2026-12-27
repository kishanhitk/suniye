import AppKit
import SwiftUI

struct MeetingTranscriptLine: Equatable {
    struct Speaker: Equatable {
        let track: MeetingTrack
        /// "You", "Them", the first name of the other person of a 1:1, or
        /// the name that an imported transcript gives the line.
        let label: String
    }

    enum Kind: Equatable {
        /// What a track said. The speaker is nil when the transcript does not
        /// say who speaks, so no line has a speaker.
        case speech(speaker: Speaker?)
        /// The "You" track records silence from here on purpose. The line
        /// cannot be edited and does not play.
        case silence(MeetingMicrophoneSilence.Cause)
    }

    let id: UUID
    let time: String
    let kind: Kind
    let text: String

    var isSpeech: Bool {
        if case .speech = kind {
            return true
        }
        return false
    }

    /// The live and the final transcript both take their times, speakers and
    /// silence lines from here. A silence line that starts after `through`
    /// is left out: the live transcript shows a line only when no line
    /// before it can still come. A dictation shows when it ends, with its
    /// length: no line decodes while it runs.
    static func lines(of segments: [MeetingSegment], in record: MeetingRecord, through: Int = .max) -> [MeetingTranscriptLine] {
        let timeline = MeetingTimeline(pauses: record.pauses)
        let labels = record.speakerLabels
        func time(_ position: Int) -> String {
            MeetingTranscript.clock(timeline.wallSeconds(forSample: position))
        }
        let speech = segments.map { segment in
            (position: segment.audioStart, line: MeetingTranscriptLine(
                id: segment.id,
                time: time(segment.audioStart),
                kind: .speech(speaker: labels.map { Speaker(track: segment.track, label: $0.label(segment)) }),
                text: segment.text
            ))
        }
        let silences = record.microphoneSilences.filter { $0.start <= through && ($0.cause == .mute || $0.end != nil) }.map { silence in
            (position: silence.start, line: MeetingTranscriptLine(
                id: silence.id,
                time: time(silence.start),
                kind: .silence(silence.cause),
                text: text(of: silence)
            ))
        }
        // A silence line goes after the speech lines that start with it.
        return (speech + silences).enumerated()
            .sorted { ($0.element.position, $0.offset) < ($1.element.position, $1.offset) }
            .map(\.element.line)
    }

    private static func text(of silence: MeetingMicrophoneSilence) -> String {
        switch silence.cause {
        case .dictation:
            let samples = (silence.end ?? silence.start) - silence.start
            return "Dictation, \(length(max(1, Int((Double(samples) / Double(MeetingAudioFormat.sampleRate)).rounded()))))"
        case .mute:
            return "Microphone muted"
        }
    }

    /// "14 s", "2 min", "1 min 5 s".
    private static func length(_ seconds: Int) -> String {
        let minutes = seconds / 60
        let rest = seconds % 60
        if minutes == 0 {
            return "\(rest) s"
        }
        return rest == 0 ? "\(minutes) min" : "\(minutes) min \(rest) s"
    }
}

extension MeetingMicrophoneSilence.Cause {
    /// The symbol of a silence line, in the speaker's column.
    var symbolName: String {
        switch self {
        case .dictation:
            return "mic"
        case .mute:
            return "mic.slash"
        }
    }
}

/// The Transcript tab while the meeting records.
struct MeetingLiveTranscriptPane: View {
    let session: MeetingSession
    /// The lines of a cited time: the view scrolls to them.
    var reveal: MeetingTranscriptReveal?

    var body: some View {
        if let failure = session.transcriptFailure {
            VStack(alignment: .leading, spacing: 6) {
                Text("The transcript comes after you stop.")
                Text(failure)
            }
            .font(AppTypography.body)
            .foregroundStyle(MainWindowPalette.secondaryText)
        } else if lines.isEmpty {
            Text("Lines show a few seconds after people speak.")
                .font(AppTypography.body)
                .foregroundStyle(MainWindowPalette.secondaryText)
        } else {
            MeetingTranscriptView(
                lines: lines,
                hasSpeakers: session.record.speakerLabels != nil,
                marked: reveal?.lines ?? [],
                follow: MeetingTranscriptFollow(reveals: reveal?.count ?? 0),
                followsEnd: true
            )
                .padding(.horizontal, -MeetingTranscriptView.markOverhang)
        }
    }

    private var lines: [MeetingTranscriptLine] {
        MeetingTranscriptLine.lines(of: session.lines, in: session.record, through: session.linesCompleteThrough)
    }
}

/// "Finishing the transcript…" and the minutes of audio done, while the
/// transcript is written after the recording.
struct MeetingTranscriptProgressView: View {
    /// Nil until the transcript reports its first step.
    let progress: MeetingTranscriptProgress?
    /// The transcript waits for the transcript of another meeting: no bar yet.
    var isWaiting = false
    var title = "Finishing the transcript…"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(isWaiting ? "Waiting for another transcript…" : title)
                    .font(AppTypography.body)
                    .foregroundStyle(MainWindowPalette.secondaryText)
            }
            if !isWaiting {
                ProgressView(value: progress?.fraction ?? 0)
                    .progressViewStyle(.linear)
                    .frame(width: 280)
            }
            if !isWaiting, let progress {
                Text(numbers: progress.minutesText)
                    .font(AppTypography.caption)
                    .foregroundStyle(MainWindowPalette.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The transcript as one text view, so a selection can cross lines and ⌘F
/// opens the native find bar. The text of a line can be edited; its time and
/// speaker cannot, and Return ends the edit. While the meeting's audio is on
/// the Mac, a click on a time plays from there, and the lines that play are
/// marked.
struct MeetingTranscriptView: NSViewRepresentable {
    let lines: [MeetingTranscriptLine]
    /// The transcript says who speaks: each line of speech has a speaker.
    let hasSpeakers: Bool
    /// False while a transcript pass or a summary runs.
    var isEditable = false
    /// The lines that play.
    var marked: Set<UUID> = []
    /// Changes at each start of the playback, each move of its position and
    /// each Show in Transcript, so the view follows the marked lines again
    /// after the user scrolled.
    var follow = MeetingTranscriptFollow()
    /// Plays from the line with this id; nil when no audio can play.
    var seek: ((UUID) -> Void)?
    /// New lines come at the end while the meeting records: the view follows
    /// them while it is scrolled to the end.
    var followsEnd = false
    /// The text of each line that the user touched since the lines were last
    /// drawn, and whether the edit ended. An empty text is a line to delete
    /// when the edit ends.
    var edited: (_ texts: [UUID: String], _ ended: Bool) -> Void = { _, _ in }

    /// The text starts this far in from each side, so the band of a marked
    /// line reaches past the text. The page puts the view as far out.
    static let markOverhang: CGFloat = 6

    static func scrollView() -> NSScrollView {
        MeetingTextView.scrollable(MeetingTranscriptTextView(usingTextLayoutManager: true))
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = Self.scrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        if let textView = scrollView.documentView as? MeetingTranscriptTextView {
            context.coordinator.attach(to: textView)
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? MeetingTranscriptTextView else { return }
        context.coordinator.edited = edited
        context.coordinator.seek = seek
        textView.isEditable = isEditable
        context.coordinator.render(lines, hasSpeakers: hasSpeakers, canSeek: seek != nil, followsEnd: followsEnd, into: textView)
        context.coordinator.mark(marked, follow: follow, in: textView)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var edited: (_ texts: [UUID: String], _ ended: Bool) -> Void = { _, _ in }
        var seek: ((UUID) -> Void)?
        /// The lines as the text view shows them.
        private var rendered: [MeetingTranscriptLine] = []
        /// The times are links that play.
        private var canSeek = false
        /// The lines that the user touched since the last full draw.
        private var touched: Set<UUID> = []
        /// The drawn lines have a speaker field.
        private var hasSpeakers = true
        /// Where the text of each line starts: after the widest speaker, or
        /// in the speaker's column when no line has a speaker.
        private var column = Coordinator.column(for: [], hasSpeakers: true)
        private var marked: Set<UUID> = []
        private var follow = MeetingTranscriptFollow()
        /// False after the user scrolls, until the playback starts or moves.
        private var following = true
        /// After a Show in Transcript, new lines at the end do not scroll the
        /// view until the user scrolls to the end.
        private var endHeld = false
        private weak var textView: MeetingTranscriptTextView?

        /// Sets up the text view and follows its edits, also those that an
        /// undo or a redo makes: the text view sends no change notice for them.
        func attach(to textView: MeetingTranscriptTextView) {
            Self.configure(textView)
            textView.delegate = self
            self.textView = textView
            NotificationCenter.default.addObserver(self, selector: #selector(undoManagerChanged(_:)), name: .NSUndoManagerDidUndoChange, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(undoManagerChanged(_:)), name: .NSUndoManagerDidRedoChange, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(scrolledByUser), name: NSScrollView.willStartLiveScrollNotification, object: textView.enclosingScrollView)
            NotificationCenter.default.addObserver(self, selector: #selector(userScrollEnded), name: NSScrollView.didEndLiveScrollNotification, object: textView.enclosingScrollView)
            NotificationCenter.default.addObserver(self, selector: #selector(textChanged(_:)), name: NSTextStorage.didProcessEditingNotification, object: textView.textStorage)
        }

        @objc private func textChanged(_ notification: Notification) {
            textView?.dropAccessibilityChildren()
        }

        @objc private func undoManagerChanged(_ notification: Notification) {
            guard let textView, let undoManager = textView.undoManager, notification.object as AnyObject? === undoManager else { return }
            report(textView, ended: false)
        }

        @objc private func scrolledByUser() {
            following = false
            textView?.cancelPendingScroll()
        }

        @objc private func userScrollEnded() {
            if textView?.isScrolledToEnd == true {
                endHeld = false
            }
        }

        private static func configure(_ textView: NSTextView) {
            textView.isEditable = false
            textView.isSelectable = true
            textView.isRichText = false
            textView.allowsUndo = true
            textView.drawsBackground = false
            textView.usesFindBar = true
            textView.isIncrementalSearchingEnabled = true
            textView.textContainerInset = NSSize(width: MeetingTranscriptView.markOverhang, height: 4)
            textView.textContainer?.lineFragmentPadding = 0
            // A time keeps its own look as a link; only the pointer changes,
            // and the tooltip is its own, not the link's address.
            textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
            textView.displaysLinkToolTips = false
        }

        /// Draws the lines again when they changed. The lines that the user
        /// edits come back the same, so typing never redraws. A change of the
        /// links alone changes the times in place: an edit that waits for its
        /// save keeps its lines and its undo. Lines added at the end are
        /// appended, so a selection stays.
        func render(_ lines: [MeetingTranscriptLine], hasSpeakers: Bool, canSeek: Bool, followsEnd: Bool, into textView: MeetingTranscriptTextView) {
            guard let storage = textView.textStorage else { return }
            let follows = followsEnd && !endHeld && textView.isScrolledToEnd
            let added = Array(lines.dropFirst(rendered.count))
            if hasSpeakers == self.hasSpeakers, lines.count > rendered.count, touched.isEmpty, lines.starts(with: rendered),
               Self.column(for: added, hasSpeakers: hasSpeakers) <= column {
                let end = storage.length
                storage.append(Self.text(for: added, column: column))
                Self.setLinks(canSeek, in: storage, from: canSeek == self.canSeek ? end : 0)
                rendered = lines
            } else if lines != rendered || hasSpeakers != self.hasSpeakers {
                self.hasSpeakers = hasSpeakers
                column = Self.column(for: lines, hasSpeakers: hasSpeakers)
                storage.setAttributedString(Self.text(for: lines, column: column))
                Self.setLinks(canSeek, in: storage)
                rendered = lines
                touched = []
                textView.undoManager?.removeAllActions(withTarget: textView)
                textView.undoManager?.removeAllActions(withTarget: storage)
                textView.marked = Self.ranges(of: marked, in: storage)
            } else if canSeek != self.canSeek {
                Self.setLinks(canSeek, in: storage)
            }
            self.canSeek = canSeek
            if follows {
                textView.scrollToEnd()
            }
        }

        /// Marks the lines that play. The view scrolls to them when they
        /// change or the playback moves, unless the user scrolled since the
        /// playback last started or moved.
        func mark(_ lines: Set<UUID>, follow: MeetingTranscriptFollow, in textView: MeetingTranscriptTextView) {
            let moved = follow != self.follow
            if follow.reveals != self.follow.reveals {
                endHeld = true
            }
            if moved {
                self.follow = follow
                following = true
            }
            let changed = lines != marked
            if changed, let storage = textView.textStorage {
                marked = lines
                textView.marked = Self.ranges(of: lines, in: storage)
            }
            if following, moved || changed {
                textView.scrollToMarked()
            }
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let url = link as? URL, let id = Self.lineID(seeking: url) else { return false }
            seek?(id)
            return true
        }

        // MARK: - Edits

        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString text: String?) -> Bool {
            guard let text else { return true }
            guard let storage = textView.textStorage, let editable = Self.editableRange(in: storage, around: range, hasSpeakers: hasSpeakers),
                  NSMaxRange(range) <= NSMaxRange(editable), range.location >= editable.location else {
                NSSound.beep()
                return false
            }
            if text.contains(where: \.isNewline) {
                let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
                textView.insertText(line, replacementRange: range)
                return false
            }
            var typing = Self.textAttributes(column: column)
            typing[.paragraphStyle] = storage.attribute(.paragraphStyle, at: editable.location, effectiveRange: nil)
            textView.typingAttributes = typing
            return true
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)),
                 #selector(NSResponder.insertParagraphSeparator(_:)), #selector(NSResponder.cancelOperation(_:)):
                textView.window?.makeFirstResponder(nil)
                return true
            default:
                return false
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            report(textView, ended: false)
        }

        func textDidEndEditing(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView, !touched.isEmpty else { return }
            report(textView, ended: true)
        }

        private func report(_ textView: NSTextView, ended: Bool) {
            guard let storage = textView.textStorage else { return }
            // An edit moves the lines after it.
            self.textView?.marked = Self.ranges(of: marked, in: storage)
            let current = Self.lineTexts(in: storage, hasSpeakers: hasSpeakers)
            for (id, text) in current where rendered.first(where: { $0.id == id })?.text != text {
                touched.insert(id)
            }
            guard !touched.isEmpty else { return }
            let texts = current.filter { touched.contains($0.key) }
            rendered = rendered.map { line in
                guard let text = texts[line.id] else { return line }
                return MeetingTranscriptLine(id: line.id, time: line.time, kind: line.kind, text: text)
            }
            edited(texts, ended)
        }

        // MARK: - Text

        private static let lineID = NSAttributedString.Key("SuniyeMeetingLineID")

        private static let speakerStart: CGFloat = 64
        private static let narrowestColumn: CGFloat = 116
        private static let widestColumn: CGFloat = 264
        private static let speakerGap: CGFloat = 12

        /// After the widest speaker of `lines`, from 116 to 264 pt. With no
        /// speakers, the text takes the speaker's column.
        static func column(for lines: [MeetingTranscriptLine], hasSpeakers: Bool) -> CGFloat {
            guard hasSpeakers else { return speakerStart }
            let labels = Set(lines.compactMap { line -> String? in
                guard case let .speech(speaker?) = line.kind else { return nil }
                return speaker.label
            })
            let widest = labels.map(textStart(after:)).max() ?? 0
            return min(widestColumn, max(narrowestColumn, widest))
        }

        private static func textStart(after label: String) -> CGFloat {
            (speakerStart + NSAttributedString(string: label, attributes: [.font: speakerFont]).size().width + speakerGap).rounded(.up)
        }

        /// `textStart` is where the first row's text starts: the column, or
        /// further right after a speaker wider than the column.
        private static func paragraph(column: CGFloat, textStart: CGFloat? = nil) -> NSParagraphStyle {
            let paragraph = NSMutableParagraphStyle()
            paragraph.tabStops = [NSTextTab(textAlignment: .left, location: speakerStart), NSTextTab(textAlignment: .left, location: max(column, textStart ?? column))]
            // A tab in the text needs a stop after the last one, or TextKit 2
            // lays out nothing after it.
            paragraph.defaultTabInterval = speakerGap
            paragraph.headIndent = column
            paragraph.paragraphSpacing = 10
            return paragraph
        }

        private static var speakerFont: NSFont {
            NSFont.systemFont(ofSize: bodyFont.pointSize, weight: .semibold)
        }

        private static var bodyFont: NSFont {
            NSFont.preferredFont(forTextStyle: .body)
        }

        static func textAttributes(column: CGFloat) -> [NSAttributedString.Key: Any] {
            [.font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph(column: column)]
        }

        /// A line of speech carries its id on its time. It has a speaker
        /// field only when the transcript has speakers. A silence line has no
        /// id, so no edit, mark or link reaches it.
        static func text(for lines: [MeetingTranscriptLine], column: CGFloat) -> NSAttributedString {
            let output = NSMutableAttributedString()
            let columnParagraph = paragraph(column: column)
            var wider: [String: NSParagraphStyle] = [:]
            for line in lines {
                var paragraph = columnParagraph
                if case let .speech(speaker?) = line.kind, textStart(after: speaker.label) > column {
                    paragraph = wider[speaker.label] ?? Self.paragraph(column: column, textStart: textStart(after: speaker.label))
                    wider[speaker.label] = paragraph
                }
                let textAttributes: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
                var time: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedSystemFont(ofSize: bodyFont.pointSize, weight: .regular),
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .paragraphStyle: paragraph,
                ]
                switch line.kind {
                case let .speech(speaker):
                    time[lineID] = line.id
                    output.append(NSAttributedString(string: line.time + "\t", attributes: time))
                    if let speaker {
                        output.append(NSAttributedString(string: speaker.label + "\t", attributes: [
                            .font: speakerFont,
                            .foregroundColor: speaker.track == .you ? NSColor.controlAccentColor : NSColor.secondaryLabelColor,
                            .paragraphStyle: paragraph,
                        ]))
                    }
                    output.append(NSAttributedString(string: line.text + "\n", attributes: textAttributes))
                case let .silence(cause):
                    output.append(NSAttributedString(string: line.time + "\t", attributes: time))
                    output.append(silenceGlyph(cause, paragraph: paragraph))
                    output.append(NSAttributedString(string: "\t" + line.text + "\n", attributes: [
                        .font: bodyFont,
                        .foregroundColor: NSColor.secondaryLabelColor,
                        .paragraphStyle: paragraph,
                    ]))
                }
            }
            return output
        }

        /// The symbol in the speaker's column of a silence line.
        private static func silenceGlyph(_ cause: MeetingMicrophoneSilence.Cause, paragraph: NSParagraphStyle) -> NSAttributedString {
            let configuration = NSImage.SymbolConfiguration(pointSize: bodyFont.pointSize, weight: .regular)
                .applying(NSImage.SymbolConfiguration(hierarchicalColor: .secondaryLabelColor))
            guard let image = NSImage(systemSymbolName: cause.symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else {
                return NSAttributedString()
            }
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = NSRect(x: 0, y: (bodyFont.capHeight - image.size.height) / 2, width: image.size.width, height: image.size.height)
            let glyph = NSMutableAttributedString(attachment: attachment)
            glyph.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: glyph.length))
            return glyph
        }

        /// The text of the line of speech that holds `range`, to the line
        /// end. Nil when `range` is in more than one line or in a silence
        /// line.
        static func editableRange(in storage: NSTextStorage, around range: NSRange, hasSpeakers: Bool) -> NSRange? {
            let string = storage.string as NSString
            let start = string.paragraphRange(for: NSRange(location: range.location, length: 0))
            let end = string.paragraphRange(for: NSRange(location: NSMaxRange(range), length: 0))
            guard start == end, start.location < string.length, storage.attribute(lineID, at: start.location, effectiveRange: nil) != nil else { return nil }
            return textRange(ofParagraph: start, in: string, hasSpeakers: hasSpeakers)
        }

        /// After the tab of the time, and of the speaker when the transcript
        /// has speakers. Text that an edit puts at the start of the text
        /// takes the attributes of the field before it, so no attribute
        /// marks where the text starts.
        private static func textRange(ofParagraph paragraph: NSRange, in string: NSString, hasSpeakers: Bool) -> NSRange? {
            var start = paragraph.location
            for _ in 0 ..< (hasSpeakers ? 2 : 1) {
                let tab = string.range(of: "\t", range: NSRange(location: start, length: NSMaxRange(paragraph) - start))
                guard tab.location != NSNotFound else { return nil }
                start = NSMaxRange(tab)
            }
            var end = NSMaxRange(paragraph)
            if end > start, string.character(at: end - 1) == 0x0A {
                end -= 1
            }
            return NSRange(location: start, length: end - start)
        }

        /// The text of each line, by line id.
        static func lineTexts(in storage: NSTextStorage, hasSpeakers: Bool) -> [UUID: String] {
            let string = storage.string as NSString
            var texts: [UUID: String] = [:]
            forEachLine(in: storage) { id, paragraph in
                if let range = textRange(ofParagraph: paragraph, in: string, hasSpeakers: hasSpeakers) {
                    texts[id] = string.substring(with: range)
                }
            }
            return texts
        }

        /// The ranges of the lines with these ids, each line with its time
        /// and speaker.
        static func ranges(of ids: Set<UUID>, in storage: NSTextStorage) -> [NSRange] {
            guard !ids.isEmpty else { return [] }
            var ranges: [NSRange] = []
            forEachLine(in: storage) { id, paragraph in
                if ids.contains(id) {
                    ranges.append(paragraph)
                }
            }
            return ranges
        }

        /// Makes the time of each line from `location` on a link that plays
        /// from that line, or plain text again.
        private static func setLinks(_ on: Bool, in storage: NSTextStorage, from location: Int = 0) {
            let string = storage.string as NSString
            storage.beginEditing()
            forEachLine(in: storage, from: location) { id, paragraph in
                let tab = string.range(of: "\t", range: paragraph)
                guard tab.location != NSNotFound else { return }
                let time = NSRange(location: paragraph.location, length: tab.location - paragraph.location)
                if on {
                    storage.addAttributes([.link: seekURL(id), .toolTip: "Play from \(string.substring(with: time))"], range: time)
                } else {
                    storage.removeAttribute(.link, range: time)
                    storage.removeAttribute(.toolTip, range: time)
                }
            }
            storage.endEditing()
        }

        private static func forEachLine(in storage: NSTextStorage, from start: Int = 0, _ body: (UUID, NSRange) -> Void) {
            let string = storage.string as NSString
            var location = start
            while location < string.length {
                let paragraph = string.paragraphRange(for: NSRange(location: location, length: 0))
                if let id = storage.attribute(lineID, at: paragraph.location, effectiveRange: nil) as? UUID {
                    body(id, paragraph)
                }
                location = NSMaxRange(paragraph)
            }
        }

        private static let seekScheme = "suniye-play"

        static func seekURL(_ id: UUID) -> URL {
            URL(string: "\(seekScheme):\(id.uuidString)")!
        }

        static func lineID(seeking url: URL) -> UUID? {
            guard url.scheme == seekScheme else { return nil }
            return UUID(uuidString: String(url.absoluteString.dropFirst(seekScheme.count + 1)))
        }
    }
}

/// What makes the transcript follow its marked lines again.
struct MeetingTranscriptFollow: Equatable {
    /// The playback's starts and moves.
    var moves = 0
    /// The Show in Transcript requests.
    var reveals = 0
}

/// The transcript's text view. It draws a band behind each line that plays.
final class MeetingTranscriptTextView: MeetingTextView {
    /// The ranges of the lines that play.
    var marked: [NSRange] = [] {
        didSet {
            if marked != oldValue {
                needsDisplay = true
            }
        }
    }

    private static let markColor = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return NSColor.controlAccentColor.withAlphaComponent(dark ? 0.2 : 0.09)
    }

    /// AppKit builds an element for each link of the text at each read of
    /// the children, also to answer a read of one child by its index.
    private var accessibilityChildrenCache: [Any]?

    override func accessibilityChildren() -> [Any]? {
        if let accessibilityChildrenCache {
            return accessibilityChildrenCache
        }
        let children = super.accessibilityChildren()
        accessibilityChildrenCache = children
        return children
    }

    // A read of one child gets it from the kept list. The default reads
    // all the children, which converts the whole Swift list at each read.
    override func accessibilityArrayAttributeCount(_ attribute: NSAccessibility.Attribute) -> Int {
        guard attribute == .children else { return super.accessibilityArrayAttributeCount(attribute) }
        return accessibilityChildren()?.count ?? 0
    }

    override func accessibilityArrayAttributeValues(_ attribute: NSAccessibility.Attribute, index: Int, maxCount: Int) -> [Any] {
        guard attribute == .children else {
            return super.accessibilityArrayAttributeValues(attribute, index: index, maxCount: maxCount)
        }
        let children = accessibilityChildren() ?? []
        guard children.indices.contains(index) else { return [] }
        return Array(children[index...].prefix(maxCount < 0 ? .max : maxCount))
    }

    func dropAccessibilityChildren() {
        accessibilityChildrenCache = nil
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        Self.markColor.setFill()
        for band in bands(layingOut: false) where band.intersects(rect) {
            NSBezierPath(roundedRect: band, xRadius: 6, yRadius: 6).fill()
        }
    }

    /// The last line is in sight, or the text is shorter than the view.
    var isScrolledToEnd: Bool {
        guard let visible = enclosingScrollView?.documentVisibleRect else { return true }
        return visible.maxY >= bounds.maxY - 8
    }

    func scrollToEnd() {
        if let layoutManager = textLayoutManager, let content = layoutManager.textContentManager {
            layoutManager.ensureLayout(for: content.documentRange)
        }
        textLayoutManager?.textViewportLayoutController.layoutViewport()
        scrollToEndOfDocument(nil)
    }

    /// A view that is not in sight yet scrolls once it has a visible height.
    private var scrollsWhenShown = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        scrollIfShown()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        scrollIfShown()
    }

    func cancelPendingScroll() {
        scrollsWhenShown = false
    }

    private func scrollIfShown() {
        guard scrollsWhenShown, window != nil, let visible = enclosingScrollView?.documentVisibleRect, visible.height > 0 else { return }
        scrollToMarked()
    }

    /// Scrolls a marked line that is out of sight to a third of the way down.
    func scrollToMarked() {
        guard window != nil, let visible = enclosingScrollView?.documentVisibleRect, visible.height > 0 else {
            scrollsWhenShown = true
            return
        }
        scrollsWhenShown = false
        guard let band = bands(layingOut: true).first, !visible.contains(band) else { return }
        // The view grows to the laid-out text only when its viewport lays
        // out; until then the scroll stops at its old height.
        textLayoutManager?.textViewportLayoutController.layoutViewport()
        scroll(NSPoint(x: 0, y: max(0, band.minY - visible.height / 3)))
    }

    /// Each marked line across the whole view, 5 pt above its first row and
    /// below its last, so two marked lines in a row meet. A drawing lays out
    /// no text: the lines that it shows are laid out. Text laid out alone
    /// gets an estimated place until the text above it is laid out, so a
    /// layout runs from the start.
    func bands(layingOut: Bool) -> [NSRect] {
        guard let layoutManager = textLayoutManager, let content = layoutManager.textContentManager else { return [] }
        let top = textContainerOrigin.y
        return marked.compactMap { range in
            guard let start = content.location(content.documentRange.location, offsetBy: range.location),
                  let end = content.location(start, offsetBy: range.length),
                  let textRange = NSTextRange(location: start, end: end)
            else { return nil }
            if layingOut, let fromStart = NSTextRange(location: content.documentRange.location, end: end) {
                layoutManager.ensureLayout(for: fromStart)
            }
            var rows = NSRect.null
            layoutManager.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
                rows = rows.union(frame)
                return true
            }
            guard !rows.isNull else { return nil }
            return NSRect(x: bounds.minX, y: top + rows.minY - 5, width: bounds.width, height: rows.height + 10)
        }
    }
}
