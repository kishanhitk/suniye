import AppKit

// linkbox <out.png> <plain|words> <width> [dark]: draws an answer with wrapped links, as MeetingAnswerText builds it.
let out = CommandLine.arguments[1], form = CommandLine.arguments[2], width = CGFloat(Double(CommandLine.arguments[3])!)
let dark = CommandLine.arguments.count > 4

final class LinkLayoutManager: NSLayoutManager {
    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int, forCharacterRange charRange: NSRange, color: NSColor) {
        guard let storage = textStorage, let container = textContainers.first else { return }
        let glyphs = glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
        var rects: [NSRect] = []
        enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, line, _ in
            var row = NSIntersectionRange(self.characterRange(forGlyphRange: line, actualGlyphRange: nil), charRange)
            // The space at which the line wraps is as wide as the rest of the line.
            while row.length > 0, (storage.string as NSString).character(at: NSMaxRange(row) - 1) == 0x20, NSMaxRange(row) < NSMaxRange(charRange) { row.length -= 1 }
            guard row.length > 0 else { return }
            self.enumerateEnclosingRects(forGlyphRange: self.glyphRange(forCharacterRange: row, actualCharacterRange: nil), withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in rects.append(rect) }
        }
        guard !rects.isEmpty else { return }
        super.fillBackgroundRectArray(rects, count: rects.count, forCharacterRange: charRange, color: color)
    }
}

/// Cuts each box to the used part of its rows.
final class UsedLayoutManager: NSLayoutManager {
    override func fillBackgroundRectArray(_ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange characters: NSRange, color: NSColor) {
        guard textStorage?.attribute(.backgroundColor, at: characters.location, effectiveRange: nil) as? NSColor == color else {
            return super.fillBackgroundRectArray(rects, count: count, forCharacterRange: characters, color: color)
        }
        let origin = firstTextView?.textContainerOrigin ?? .zero
        var boxes: [NSRect] = []
        enumerateLineFragments(forGlyphRange: glyphRange(forCharacterRange: characters, actualCharacterRange: nil)) { _, used, _, _, _ in
            let row = used.offsetBy(dx: origin.x, dy: origin.y)
            boxes += UnsafeBufferPointer(start: rects, count: count).map { $0.intersection(row) }.filter { !$0.isEmpty }
        }
        if ProcessInfo.processInfo.environment["SHOW"] != nil { print((0 ..< count).map { rects[$0] }, "->", boxes) }
        super.fillBackgroundRectArray(boxes, count: boxes.count, forCharacterRange: characters, color: color)
    }
}

let app = NSApplication.shared
app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
_ = view.layoutManager
if form == "words" { view.textContainer?.replaceLayoutManager(LinkLayoutManager()) }
if form.hasPrefix("used") { view.textContainer?.replaceLayoutManager(UsedLayoutManager()) }
view.isEditable = false
view.isVerticallyResizable = false
view.drawsBackground = true
view.textContainerInset = form == "used-inset" ? NSSize(width: 20, height: 12) : .zero
view.textContainer?.lineFragmentPadding = 0
view.textContainer?.widthTracksTextView = true
view.linkTextAttributes = [.foregroundColor: NSColor.secondaryLabelColor, .cursor: NSCursor.pointingHand]
let font = NSFont.preferredFont(forTextStyle: .body)
let plain: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
let chip: [NSAttributedString.Key: Any] = [
    .font: NSFont.monospacedDigitSystemFont(ofSize: font.pointSize - 1, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor,
    .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.12), .link: URL(string: "suniye-cite:0")!,
]
let text = NSMutableAttributedString()
let bullet = "•\u{2002}"
let item = NSMutableParagraphStyle()
item.headIndent = (bullet as NSString).size(withAttributes: [.font: font]).width
for (index, row) in [
    ("The price is 13 dollars for each technician and month", "Coolair pilot · 19 December · 04:41"),
    ("Priya changes the button before the demo on Thursday", "App Launch and Payment Strategy Decisions · Today · 00:13"),
    ("Yes", "Standup · Today · Summary"),
    ("The contract goes to legal by Thursday, and Marta sends the revised version to all partners", "Payment Gateway and Offsite Planning · 9 January · 1:02:41"),
    ("प्रिया गुरुवार को बटन बदलेगी", "दूसरा QA · 23 December · 12:07"),
].enumerated() {
    let start = text.length
    text.append(NSAttributedString(string: (index == 0 ? "" : "\n") + bullet + row.0 + "\u{00A0}", attributes: plain))
    text.append(NSAttributedString(string: "\u{202F}\(row.1)\u{202F}", attributes: chip))
    text.append(NSAttributedString(string: ".", attributes: plain))
    text.addAttribute(.paragraphStyle, value: item, range: NSRange(location: start, length: text.length - start))
}
view.textStorage?.setAttributedString(text)
let layout = view.layoutManager!
layout.ensureLayout(for: view.textContainer!)
view.frame.size.height = ceil(layout.usedRect(for: view.textContainer!).height) + 2 * view.textContainerInset.height
if form == "used-select" { view.setSelectedRange(NSRange(location: 30, length: 160)) }
let scale: CGFloat = 2
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale), pixelsHigh: Int(view.bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
bitmap.size = view.bounds.size
view.cacheDisplay(in: view.bounds, to: bitmap)
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print(form, view.bounds.size, type(of: layout))
