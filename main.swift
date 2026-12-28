import AppKit
import SwiftUI

// caret2 <process of WindowServer> <view> <what happens after the focus is gone>: measures the load of WindowServer while a text
// input has the focus and after it, and prints what still moves in the window.
let server = CommandLine.arguments[1], name = CommandLine.arguments[2], after = CommandLine.arguments[3]
let words = "The quick brown fox jumps over the lazy dog"

func used() -> Double {
    let ps = Process(), pipe = Pipe()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps"); ps.arguments = ["-o", "time=", "-p", server]; ps.standardOutput = pipe
    try! ps.run(); let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }
}
func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] { ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) } }
func layers(_ layer: CALayer?, _ depth: Int = 0) -> [(Int, CALayer)] { guard let layer else { return [] }; return [(depth, layer)] + (layer.sublayers ?? []).flatMap { layers($0, depth + 1) } }

final class Input: ObservableObject { @Published var text = words }
struct Field: View { @StateObject var input = Input(); var body: some View { TextField("Ask", text: $input.text, axis: .vertical).lineLimit(1 ... 5).frame(width: 400) } }

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 500, height: 400), styleMask: [.titled, .closable], backing: .buffered, defer: false)
let content = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 400)); window.contentView = content
func add(_ view: NSView, height: CGFloat = 300) { view.frame = NSRect(x: 20, y: 60, width: 460, height: height); content.addSubview(view) }
func scroll(_ text: NSTextView) { let s = NSScrollView(); text.frame = NSRect(x: 0, y: 0, width: 460, height: 300); s.documentView = text; add(s) }
let button = NSButton(title: "Button", target: nil, action: nil); button.frame = NSRect(x: 20, y: 10, width: 100, height: 30); content.addSubview(button)
let reader = NSTextView(frame: NSRect(x: 140, y: 5, width: 300, height: 40)); reader.string = "A text with no cursor"; reader.isEditable = false; content.addSubview(reader)
switch name {
case "plain": let t = NSTextView(); t.string = words; scroll(t)
case "field": let f = NSTextField(string: words); add(f, height: 24)
case "swiftfield": add(NSHostingView(rootView: Field()), height: 60)
case "editor": add(NSHostingView(rootView: TextEditor(text: .constant(words))))
default: fatalError(name)
}
func input() -> NSView? { all(NSTextField.self, in: content).first { $0.isEditable } ?? all(NSTextView.self, in: content).first { $0.isEditable } }
func cursors() -> [NSTextInsertionIndicator] { all(NSTextInsertionIndicator.self, in: window.contentView!.superview!) }
func say(_ text: String) { print("\(name)/\(after) \(text)"); fflush(stdout) }
func state() -> String {
    let c = cursors().map { "cursor mode=\(["automatic", "hidden", "visible"][$0.displayMode.rawValue]) hidden=\($0.isHidden) frame=\($0.frame.integral)" }
    return "focus=\(type(of: window.firstResponder!)); \(c.isEmpty ? "no cursor view" : c.joined(separator: " | "))"
}
func moving() {
    let tree = layers(window.contentView!.superview!.layer)
    let animated = tree.filter { !($0.1.animationKeys() ?? []).isEmpty }
    say("      \(tree.count) layers in the window, \(animated.count) with an animation")
    for (depth, layer) in animated.prefix(8) {
        let keys = layer.animationKeys()!.map { key in let a = layer.animation(forKey: key)!; return "\(key) \(type(of: a)) \(a.duration) s x\(a.repeatCount)" }
        say("        depth \(depth) \(type(of: layer)) \(layer.name ?? "-") of \(layer.delegate.map { "\(type(of: $0))" } ?? "-") hidden=\(layer.isHidden) opacity=\(layer.opacity) \(layer.frame.integral): \(keys.joined(separator: ", "))")
    }
    for cursor in cursors() { for (depth, layer) in layers(cursor.layer) { say("        in the cursor: depth \(depth) \(type(of: layer)) \(layer.name ?? "-") hidden=\(layer.isHidden) opacity=\(layer.opacity) \(layer.frame.integral) keys=\(layer.animationKeys() ?? [])") } }
    let others = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).filter { ($0[kCGWindowOwnerPID as String] as? Int32) != getpid() }
    say("      other windows on the screen: \(others.map { "\($0[kCGWindowOwnerName as String] ?? "?") level \($0[kCGWindowLayer as String] ?? "?")" }.joined(separator: ", "))")
}
func wait(_ seconds: Double, _ then: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: then) }
func measure(_ title: String, from delay: Double, _ then: @escaping () -> Void) {
    wait(delay) { let a = used(), t = Date(); wait(3) { say("\(title): WindowServer \(Int(100 * (used() - a) / Date().timeIntervalSince(t)))%; \(state())"); then() } }
}
/// What a clean-up of the app could do.
func clean() {
    switch after {
    case "detach": cursors().forEach { $0.removeFromSuperview() }
    case "animations": cursors().forEach { layers($0.layer).forEach { $0.1.removeAllAnimations() } }
    case "mode": cursors().forEach { $0.displayMode = .hidden }
    case "resize": if let t = input() { let size = t.frame.size; t.setFrameSize(NSSize(width: size.width - 1, height: size.height)); t.setFrameSize(size) }
    case "redraw": input()?.needsDisplay = true
    case "layout": input()?.needsLayout = true
    case "timer": (input() as? NSTextView)?.updateInsertionPointStateAndRestartTimer(false)
    case "gone": input()?.enclosingScrollView?.removeFromSuperview() ?? input()?.removeFromSuperview()
    default: break
    }
}
app.finishLaunching(); app.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil); window.makeFirstResponder(nil)
measure("no focus yet", from: 1) {
    guard let view = input() else { say("no input"); exit(1) }
    window.makeFirstResponder(view)
    if after == "options" { wait(0.5) { cursors().forEach { $0.automaticModeOptions = [] } } }
    measure("the focus, first seconds", from: 0.5) { measure("the focus, later", from: 4) {
        window.makeFirstResponder(after == "button" ? button : after == "reader" ? reader : nil)
        wait(0.3) { clean() }
        measure("the focus is gone, first seconds", from: 1) { moving(); measure("the focus is gone, later", from: 5) {
            guard after != "gone" else { exit(0) }
            window.makeFirstResponder(view)
            measure("the focus again", from: 3) { exit(0) }
        } }
    } }
}
app.run()
