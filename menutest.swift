// menutest <variant>: one card panel like Suniye's call card, with a "More" menu, in an accessory app. It prints the
// events that can end a menu, with the ms since the start, so that a log shows what closes the menu.
// Variants:
//   swiftui     SwiftUI Menu in a borderless non-activating NSPanel (as in Suniye)
//   popup       AppKit pull-down NSPopUpButton in the same panel
//   nsmenu      AppKit NSButton that opens an NSMenu with popUp(positioning:at:in:) in the same panel
//   activating  SwiftUI Menu in a borderless panel without .nonactivatingPanel
//   regular     the swiftui variant in an app with the regular activation policy
//   key         the swiftui variant in a panel that can become key
//   swiftui-init the swiftui variant in a panel that gets its style mask at init, not after
//   popup-init  the popup variant in a panel that gets its style mask at init
//   nsmenu-down the nsmenu variant, with the menu opened at mouse down
import AppKit
import SwiftUI

setvbuf(stdout, nil, _IOLBF, 0)
let variant = CommandLine.arguments.dropFirst().first ?? "swiftui"
func log(_ text: String) { print(String(format: "%.0f ", Date().timeIntervalSince1970 * 1000) + text) }

final class DownButton: NSButton {
    var onDown: () -> Void = {}
    override func mouseDown(with event: NSEvent) { onDown() }
}

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

struct Card: View {
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Menu check").font(.headline)
                Text("Starts in 1 min · Zoom").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Menu {
                Button("Record Without Joining") { log("item: Record Without Joining") }
                Button("Don’t Remind for This Event") { log("item: Don’t Remind for This Event") }
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 16)).foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More")
        }
        .frame(width: 328, alignment: .leading)
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

final class AppKitCard: NSView {
    let target = Target()
    init(popup: Bool) {
        super.init(frame: NSRect(x: 0, y: 0, width: 356, height: 72))
        let title = NSTextField(labelWithString: "Menu check")
        title.frame = NSRect(x: 14, y: 40, width: 200, height: 18)
        addSubview(title)
        let menu = NSMenu()
        for name in ["Record Without Joining", "Don’t Remind for This Event"] {
            let item = NSMenuItem(title: name, action: #selector(Target.chose(_:)), keyEquivalent: "")
            item.target = target
            menu.addItem(item)
        }
        let control: NSButton
        if popup {
            let button = NSPopUpButton(frame: NSRect(x: 310, y: 34, width: 32, height: 28), pullsDown: true)
            button.isBordered = false
            button.menu = menu
            button.insertItem(withTitle: "", at: 0)
            button.item(at: 0)?.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
            control = button
        } else if variant == "nsmenu-down" {
            let button = DownButton(image: NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)!, target: nil, action: nil)
            button.frame = NSRect(x: 310, y: 34, width: 32, height: 28)
            button.isBordered = false
            button.onDown = { [unowned button] in
                log("mouse down action: popUp")
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height), in: button)
                log("popUp returned")
            }
            control = button
        } else {
            let button = NSButton(image: NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)!, target: target, action: #selector(Target.open(_:)))
            button.frame = NSRect(x: 310, y: 34, width: 32, height: 28)
            button.isBordered = false
            target.menu = menu
            control = button
        }
        control.setAccessibilityLabel("More")
        addSubview(control)
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class Target: NSObject {
    var menu: NSMenu?
    @objc func chose(_ item: NSMenuItem) { log("item: \(item.title)") }
    @objc func open(_ sender: NSButton) {
        log("button action: popUp")
        menu?.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
        log("popUp returned")
    }
}

let app = NSApplication.shared
app.setActivationPolicy(variant == "regular" ? .regular : .accessory)

let panel: NSPanel
let nonactivating = variant != "activating"
let style: NSWindow.StyleMask = nonactivating ? [.borderless, .nonactivatingPanel] : [.borderless]
let appKit = ["popup", "nsmenu", "popup-init", "nsmenu-down"].contains(variant)
switch variant {
case "swiftui-init", "popup-init":
    panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 356, height: 72), styleMask: style, backing: .buffered, defer: false)
    if variant == "popup-init" {
        let controller = NSViewController()
        controller.view = AppKitCard(popup: true)
        panel.contentViewController = controller
    } else {
        panel.contentViewController = NSHostingController(rootView: Card())
    }
case "popup", "nsmenu", "nsmenu-down":
    let controller = NSViewController()
    controller.view = AppKitCard(popup: variant == "popup")
    panel = NSPanel(contentViewController: controller)
case "key":
    panel = KeyPanel(contentViewController: NSHostingController(rootView: Card()))
default:
    panel = NSPanel(contentViewController: NSHostingController(rootView: Card()))
}
if !variant.hasSuffix("-init") { panel.styleMask = style }
panel.isFloatingPanel = true
panel.level = .statusBar
panel.backgroundColor = appKit ? .windowBackgroundColor : .clear
panel.isOpaque = false
panel.hasShadow = true
panel.hidesOnDeactivate = false
panel.isReleasedWhenClosed = false
panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
if !appKit, let hosting = panel.contentViewController?.view { panel.setContentSize(hosting.fittingSize) }
if let screen = NSScreen.main {
    panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.maxX - panel.frame.width - 12, y: screen.visibleFrame.maxY - panel.frame.height - 12))
}
panel.orderFrontRegardless()

let center = NotificationCenter.default
let names: [(Notification.Name, String)] = [
    (NSApplication.didBecomeActiveNotification, "app became active"),
    (NSApplication.didResignActiveNotification, "app resigned active"),
    (NSWindow.didBecomeKeyNotification, "window became key"),
    (NSWindow.didResignKeyNotification, "window resigned key"),
    (NSMenu.didBeginTrackingNotification, "menu began tracking"),
    (NSMenu.didEndTrackingNotification, "menu ended tracking"),
]
for (name, text) in names {
    center.addObserver(forName: name, object: nil, queue: nil) { note in
        let what = (note.object as? NSWindow).map { " \(type(of: $0)) level \($0.level.rawValue)" } ?? ""
        var extra = ""
        if name == NSMenu.didEndTrackingNotification {
            let event = app.currentEvent
            extra = "; items \((note.object as? NSMenu)?.items.count ?? -1), current event \(event.map { "type \($0.type.rawValue) in \($0.window.map { "\(type(of: $0)) level \($0.level.rawValue)" } ?? "no window") at \(String(format: "%.0f", $0.timestamp * 1000)) ms uptime" } ?? "none")"
        }
        log("\(text)\(what); active \(app.isActive), key window \(app.keyWindow.map { "\(type(of: $0))" } ?? "none")\(extra)")
    }
}
NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil) { note in
    let other = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    log("front app: \(other?.localizedName ?? "?")")
}
NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { event in
    log("\(event.type == .leftMouseDown ? "mouse down" : "mouse up") in \(event.window.map { "\(type(of: $0))" } ?? "no window"); active \(app.isActive)")
    return event
}
log("variant \(variant), panel \(type(of: panel)), canBecomeKey \(panel.canBecomeKey), policy \(app.activationPolicy().rawValue)")
app.run()
