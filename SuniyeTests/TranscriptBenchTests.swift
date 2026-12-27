import AppKit
import QuartzCore
import XCTest
@testable import Suniye

/// Main-thread time of the meeting transcript against its number of lines,
/// for the live page (lines come at the end) and the finished page (each time
/// is a link). It writes one tab-separated row per line count to the file
/// that BENCH_OUT names.
@MainActor
final class TranscriptBenchTests: XCTestCase {
    private static let counts = [250, 750, 1500, 3000]
    /// About 750 lines come in an hour of a two-person call.
    private static let secondsPerLine = 4.8
    /// Line lengths in characters, from the 4-hour test meeting (mean 64).
    private static let lengths = [24, 41, 60, 60, 75, 33, 117, 52, 88, 64, 19, 70, 95, 47, 58]
    private static let words = "the release moves to the next week because the phone timeout still fails on two carriers and we need one more test run before we ship".split(separator: " ").map(String.init)

    func testMainThreadTimeAgainstLines() throws {
        var rows = ["lines\tbuild ms\tappend ms\tlayout display ms\tupdate ms\tsame lines ms\tappend no scroll ms\tmiddle change ms\tat end\tvisible"
            + "\tlive children\tfinished children\tchildren ms\tper child ms\twalk s\tcached frame ok\ttext view freed"]
        for count in Self.counts {
            rows.append(row(count))
        }
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["BENCH_OUT"], "BENCH_OUT names the file of the rows")
        try (rows.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    /// One live update as the page makes it: the pane builds its lines twice
    /// (`lines.isEmpty` and the view's argument) from new values, then the
    /// view renders them, and the window lays out and draws.
    private func row(_ count: Int) -> String {
        let record = MeetingRecord(title: "Bench", startedAt: Date(timeIntervalSince1970: 0), tracks: [.you, .them], templateID: "automatic")
        let segments = Self.segments(count + 20)
        func lines(_ shown: Int) -> [MeetingTranscriptLine] {
            MeetingTranscriptLine.lines(of: segments.prefix(shown).map { $0.withText(String(decoding: Array($0.text.utf8), as: UTF8.self)) }, in: record)
        }
        let build = median((0 ..< 3).map { _ in milliseconds { _ = lines(count) } })

        let live = TranscriptWindow()
        live.coordinator.render(lines(count), hasSpeakers: true, canSeek: false, followsEnd: true, into: live.text)
        live.layOut()
        var append: [Double] = []
        var layout: [Double] = []
        var update: [Double] = []
        var atEnd = true
        for added in 1 ... 5 {
            atEnd = atEnd && live.text.isScrolledToEnd
            var shown: [MeetingTranscriptLine] = []
            let built = milliseconds { _ = lines(count + added); shown = lines(count + added) }
            append.append(milliseconds {
                live.coordinator.render(shown, hasSpeakers: true, canSeek: false, followsEnd: true, into: live.text)
                live.coordinator.mark([], follow: MeetingTranscriptFollow(), in: live.text)
            })
            layout.append(milliseconds { live.layOut() })
            update.append(built + append.last! + layout.last!)
        }
        let same = median((0 ..< 3).map { _ in
            let shown = lines(count + 5)
            return milliseconds { live.coordinator.render(shown, hasSpeakers: true, canSeek: false, followsEnd: true, into: live.text) }
        })
        let appendNoScroll = median((6 ... 8).map { added in
            let shown = lines(count + added)
            return milliseconds { live.coordinator.render(shown, hasSpeakers: true, canSeek: false, followsEnd: false, into: live.text) }
        })
        var middle = lines(count + 8)
        let changed = middle[count / 2]
        middle[count / 2] = MeetingTranscriptLine(id: changed.id, time: changed.time, kind: changed.kind, text: changed.text + " Changed.")
        live.text.scrollToEnd()
        live.layOut()
        atEnd = atEnd && live.text.isScrolledToEnd
        let middleChange = milliseconds {
            live.coordinator.render(middle, hasSpeakers: true, canSeek: false, followsEnd: true, into: live.text)
            live.layOut()
        }
        let visible = live.window.occlusionState.contains(.visible)
        let liveChildren = live.text.accessibilityArrayAttributeCount(.children)
        live.window.close()

        weak var freed: MeetingTranscriptTextView?
        var children = 0
        var childrenTime = 0.0
        var perChild = 0.0
        var frameOK = false
        autoreleasepool {
            let finished = TranscriptWindow()
            freed = finished.text
            finished.coordinator.render(lines(count), hasSpeakers: true, canSeek: true, followsEnd: false, into: finished.text)
            finished.layOut()
            childrenTime = milliseconds { children = finished.text.accessibilityArrayAttributeCount(.children) }
            // An accessibility client reads each child by its index, as a walk of the page does.
            let sampled = min(children, 60)
            let walk = milliseconds {
                for index in 0 ..< sampled {
                    _ = finished.text.accessibilityArrayAttributeValues(.children, index: index, maxCount: 1)
                }
            }
            perChild = sampled > 0 ? walk / Double(sampled) : 0
            // A child read before a scroll and a narrower window must give its place after them.
            let kept = finished.text.accessibilityArrayAttributeValues(.children, index: 0, maxCount: 1).first as? NSObject
            finished.text.scroll(NSPoint(x: 0, y: 2000))
            finished.window.setContentSize(NSSize(width: 600, height: 640))
            finished.layOut()
            // An edit of one attribute makes the next read build new children.
            finished.text.textStorage?.addAttribute(NSAttributedString.Key("BenchTouch"), value: true, range: NSRange(location: 0, length: 1))
            let fresh = finished.text.accessibilityArrayAttributeValues(.children, index: 0, maxCount: 1).first as? NSObject
            let keptPlace = kept?.accessibilityAttributeValue(.position) as? NSValue
            let freshPlace = fresh?.accessibilityAttributeValue(.position) as? NSValue
            frameOK = keptPlace != nil && keptPlace == freshPlace
            finished.window.close()
        }

        return ["\(count)", format(build), format(median(append)), format(median(layout)), format(median(update)), format(same), format(appendNoScroll),
                format(middleChange), "\(atEnd)", "\(visible)", "\(liveChildren)", "\(children)", format(childrenTime), format(perChild),
                format(perChild * Double(children) / 1000), "\(frameOK)", "\(freed == nil)"]
            .joined(separator: "\t")
    }

    @MainActor private struct TranscriptWindow {
        let window: NSWindow
        let text: MeetingTranscriptTextView
        let coordinator = MeetingTranscriptView.Coordinator()

        init() {
            let scroll = MeetingTranscriptView.scrollView()
            window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 820, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let content = window.contentView!
            scroll.frame = content.bounds
            scroll.autoresizingMask = [.width, .height]
            content.addSubview(scroll)
            window.orderFrontRegardless()
            text = scroll.documentView as! MeetingTranscriptTextView
            coordinator.attach(to: text)
        }

        func layOut() {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
        }
    }

    private static func segments(_ count: Int) -> [MeetingSegment] {
        let step = Int(secondsPerLine * Double(MeetingAudioFormat.sampleRate))
        return (0 ..< count).map { index in
            MeetingSegment(
                id: UUID(),
                track: index % 3 == 0 ? .you : .them,
                audioStart: index * step,
                audioEnd: index * step + step - MeetingAudioFormat.sampleRate,
                text: text(index)
            )
        }
    }

    private static func text(_ index: Int) -> String {
        let length = lengths[index % lengths.count]
        var text = ""
        var word = index
        while text.count < length {
            text += (text.isEmpty ? "" : " ") + words[word % words.count]
            word += 7
        }
        return text.prefix(1).uppercased() + text.dropFirst() + "."
    }

    private func milliseconds(_ body: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        body()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    private func format(_ value: Double) -> String {
        String(format: "%.1f", value)
    }
}
