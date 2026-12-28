import AppKit
import SwiftUI

// caret <process of WindowServer> <view>: one view in a window in front. Prints the text cursors in it and the load of WindowServer
// before the view has the focus, with it, and after it.
enum AppTypography { static let transcriptsHeadlineTracking = -0.4 }
let server = CommandLine.arguments[1], name = CommandLine.arguments[2]
let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 20), .foregroundColor: NSColor.labelColor]
let words = "The quick brown fox jumps over the lazy dog"

func used() -> Double {
    let ps = Process(), pipe = Pipe()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps"); ps.arguments = ["-o", "time=", "-p", server]; ps.standardOutput = pipe
    try! ps.run(); let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }
}
func texts(_ view: NSView) -> [NSTextView] { ((view as? NSTextView).map { [$0] } ?? []) + view.subviews.flatMap(texts) }
func cursors(_ view: NSView) -> [NSTextInsertionIndicator] { ((view as? NSTextInsertionIndicator).map { [$0] } ?? []) + view.subviews.flatMap(cursors) }
func animations(_ layer: CALayer?) -> [String] {
    guard let layer else { return [] }
    let own = (layer.animationKeys() ?? []).map { key -> String in
        let a = layer.animation(forKey: key)!
        let parts = (a as? CAAnimationGroup)?.animations?.map { part -> String in
            guard let k = part as? CAKeyframeAnimation else { return "\(part)" }
            return "\(k.keyPath ?? "?") values=\((k.values ?? []).map { "\($0)" }.joined(separator: ",")) times=\((k.keyTimes ?? []).map { "\($0)" }.joined(separator: ",")) mode=\(k.calculationMode.rawValue) frames=\(k.preferredFrameRateRange)"
        } ?? []
        return "\(key) \(type(of: a)) \(a.duration) s, repeat \(a.repeatCount) [\(parts.joined(separator: "; "))]"
    }
    return own + (layer.sublayers ?? []).flatMap(animations)
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 500, height: 400), styleMask: [.titled, .closable], backing: .buffered, defer: false)
let content = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 400)); window.contentView = content
func add(_ view: NSView) { view.frame = NSRect(x: 20, y: 60, width: 460, height: 300); content.addSubview(view) }
func scroll(_ text: NSTextView) { let s = NSScrollView(); text.frame = NSRect(x: 0, y: 0, width: 460, height: 300); s.documentView = text; add(s) }
switch name {
case "nothing": break
case "plain": let t = NSTextView(); t.string = words; scroll(t)
case "plain2": let t = NSTextView(usingTextLayoutManager: true); t.string = words; scroll(t)
case "readonly": let t = NSTextView(); t.string = words; t.isEditable = false; scroll(t)
case "attributed": let t = NSTextView(); t.typingAttributes = attributes; t.textStorage?.setAttributedString(NSAttributedString(string: words, attributes: attributes)); scroll(t)
case "title": add(NSHostingView(rootView: MeetingTitleField(title: "Weekly product sync", rename: { _ in }).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)))
case "transcript":
    let t = MeetingTextView(usingTextLayoutManager: true); let s = MeetingTextView.scrollable(t)
    t.textStorage?.setAttributedString(NSAttributedString(string: words, attributes: attributes)); add(s)
case "editor": add(NSHostingView(rootView: TextEditor(text: .constant(words))))
default: fatalError(name)
}
func report(_ title: String, _ load: Double) {
    let all = cursors(content).map { c in "cursor mode=\(["automatic", "hidden", "visible"][c.displayMode.rawValue]) hidden=\(c.isHidden) frame=\(c.frame.integral)\(animations(c.layer).isEmpty ? " still" : " RUNS")" }
    print("\(name), \(title): WindowServer \(Int(load))%; key=\(window.isKeyWindow) focus=\(type(of: window.firstResponder!)); \(all.isEmpty ? "no cursor view" : all.joined(separator: " | "))")
    if title == "no focus yet" { for a in cursors(content).flatMap({ animations($0.layer) }) { print("      \(a)") } }
    fflush(stdout)
}
func wait(_ seconds: Double, _ then: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: then) }
func measure(_ title: String, _ then: @escaping () -> Void) {
    wait(1.5) { let a = used(), t = Date(); wait(4) { report(title, 100 * (used() - a) / Date().timeIntervalSince(t)); then() } }
}
app.finishLaunching(); app.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil); window.makeFirstResponder(nil)
measure("no focus yet") {
    guard let text = texts(content).first else { exit(0) }
    window.makeFirstResponder(text)
    measure("with the focus") {
        window.makeFirstResponder(nil)
        measure("the focus is gone") {
            window.makeFirstResponder(text)
            wait(1) { report("the focus again", 0); exit(0) }
        }
    }
}
app.run()
