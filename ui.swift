// ui: reads and presses the windows of one app through the accessibility API. For a disposable machine.
import AppKit
import ApplicationServices

setvbuf(stdout, nil, _IOLBF, 0)

func fail(_ text: String, _ code: Int32 = 1) -> Never {
    print(text)
    exit(code)
}

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func string(_ element: AXUIElement, _ name: String) -> String? {
    let value = attribute(element, name)
    let text = value as? String ?? (value as? NSAttributedString)?.string ?? (value as? NSNumber)?.stringValue
    return text?.isEmpty == false ? text : nil
}

func children(_ element: AXUIElement) -> [AXUIElement] { attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
func role(_ element: AXUIElement) -> String { string(element, kAXRoleAttribute) ?? "?" }

let nameAttributes = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXIdentifierAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute]
func names(_ element: AXUIElement) -> [String] { nameAttributes.compactMap { string(element, $0) } }

func application(_ pid: pid_t, timeout: Float = 10) -> AXUIElement {
    let element = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(element, timeout)
    return element
}

/// The elements of all windows and open menus, in reading order. The menu bar is left out.
func elements(_ pid: pid_t) -> [AXUIElement] {
    let app = application(pid)
    var roots = attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
    for kid in children(app) where role(kid) != "AXMenuBar" && !roots.contains(where: { CFEqual($0, kid) }) { roots.append(kid) }
    var found: [AXUIElement] = [], stack = Array(roots.reversed())
    while found.count < 20_000, let element = stack.popLast() {
        found.append(element)
        stack += children(element).reversed()
    }
    return found
}

let pressable: Set<String> = ["AXButton", "AXMenuItem", "AXMenuButton", "AXRadioButton", "AXCheckBox", "AXPopUpButton", "AXLink"]

func fits(_ text: String, _ name: String) -> Bool { name.hasSuffix("*") ? text.hasPrefix(name.dropLast()) : text == name }

/// The first enabled control with this name. A star at the end of the name stands for any text. A click also goes to a
/// text field, and to a dimmed one, as a user can click it.
func control(_ pid: pid_t, _ name: String, forClick: Bool, wait seconds: Double) -> AXUIElement? {
    let end = Date().addingTimeInterval(seconds)
    repeat {
        let found = elements(pid).first {
            let isField = forClick && role($0) == "AXTextField"
            guard isField || pressable.contains(role($0)) && attribute($0, kAXEnabledAttribute) as? Bool != false else { return false }
            return names($0).contains { fits($0, name) }
        }
        if found != nil || Date() >= end { return found }
        usleep(250_000)
    } while true
}

func printTexts(_ pid: pid_t) {
    for element in elements(pid) {
        let role = role(element), label = names(element).first
        switch role {
        case "AXStaticText", "AXHeading":
            if let text = string(element, kAXValueAttribute) ?? label { print(text) }
        case "AXTextField", "AXTextArea", "AXSearchField":
            print("[field \(string(element, kAXPlaceholderValueAttribute) ?? label ?? "")] \(string(element, kAXValueAttribute) ?? "")")
        case "AXImage", "AXProgressIndicator":
            if let label { print("[\(role.dropFirst(2)) \(label)]") }
        case _ where pressable.contains(role):
            print("[\(role.dropFirst(2)) \(names(element).joined(separator: " | "))]\(attribute(element, kAXEnabledAttribute) as? Bool == false ? " (off)" : "")")
        case "AXWindow":
            print("--- window \(label ?? "")")
        default: break
        }
    }
}

func press(_ element: AXUIElement, _ name: String) {
    let status = AXUIElementPerformAction(element, kAXPressAction as CFString)
    // A press that opens a dialog or a menu reports an error although it acts.
    print("pressed \(name)\(status == .success ? "" : " (status \(status.rawValue))")")
}

/// What stands at this point of the screen: the accessibility element, and the windows over it, front first.
func printPoint(_ point: CGPoint) {
    var element: AXUIElement?, owner: pid_t = 0
    let status = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element)
    if let element {
        AXUIElementGetPid(element, &owner)
        print("the element there: \(NSRunningApplication(processIdentifier: owner)?.localizedName ?? "process \(owner)"), \(role(element)), \(names(element).joined(separator: " | "))")
    } else {
        print("no element there (status \(status.rawValue))")
    }
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    for window in list {
        guard let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }), bounds.contains(point) else { continue }
        print("a window there: \(window[kCGWindowOwnerName as String] ?? "?"), layer \(window[kCGWindowLayer as String] ?? "?"), \(Int(bounds.width)) x \(Int(bounds.height))")
    }
}

/// A real click of the mouse on the control, at this share of its width.
func click(_ element: AXUIElement, _ name: String, at share: Double) {
    var point = CGPoint.zero, size = CGSize.zero
    guard let corner = attribute(element, kAXPositionAttribute), let extent = attribute(element, kAXSizeAttribute),
          AXValueGetValue(corner as! AXValue, .cgPoint, &point), AXValueGetValue(extent as! AXValue, .cgSize, &size) else { fail("no place of \(name)") }
    let place = CGPoint(x: point.x + size.width * share, y: point.y + size.height / 2)
    printPoint(place)
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: place, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(80_000)
    }
    print("clicked \(name) at \(Int(place.x)), \(Int(place.y))")
}

/// The action of a view that VoiceOver lists by this name, for example Stop of the recording pill.
func perform(_ pid: pid_t, _ name: String) {
    for element in elements(pid) {
        var list: CFArray?
        guard AXUIElementCopyActionNames(element, &list) == .success else { continue }
        if let action = (list as? [String] ?? []).first(where: { $0.hasPrefix("Name:\(name)\n") }) {
            return print("action \(name), status \(AXUIElementPerformAction(element, action as CFString).rawValue)")
        }
    }
    fail("no action \(name)")
}

/// The owner, layer and size of each window on the screen, front first.
func printWindows() {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    for window in list {
        let bounds = window[kCGWindowBounds as String] as? [String: Double] ?? [:]
        print("\(window[kCGWindowOwnerName as String] ?? "?"), layer \(window[kCGWindowLayer as String] ?? "?"), \(Int(bounds["Width"] ?? 0)) x \(Int(bounds["Height"] ?? 0))")
    }
}

func fnKey(down: Bool) {
    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 63, keyDown: down) else { fail("no event") }
    event.type = .flagsChanged
    event.flags = down ? .maskSecondaryFn : []
    event.post(tap: .cghidEventTap)
}

/// One key with the Command key, or alone.
func key(_ code: CGKeyCode, command: Bool) {
    for down in [true, false] {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { fail("no event") }
        event.flags = command ? .maskCommand : []
        event.post(tap: .cghidEventTap)
        usleep(80_000)
    }
}

/// Types the text into the field that has the focus, as a keyboard does.
func type(_ text: String) {
    for character in text {
        var units = Array(String(character).utf16)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { fail("no event") }
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            event.post(tap: .cghidEventTap)
            usleep(15_000)
        }
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
func argument(_ index: Int) -> String {
    guard index < arguments.count else { fail("usage: ui text|ping|close <pid> | has|wait|press|menu|action <pid> <name> [seconds] | click <pid> <name> <seconds> [share of the width] | fn <seconds> | key <code> [command] | type <text> | windows | trusted", 2) }
    return arguments[index]
}
func pid() -> pid_t {
    guard let pid = pid_t(argument(1)) else { fail("no process", 2) }
    return pid
}
func seconds(_ index: Int) -> Double { index < arguments.count ? Double(arguments[index]) ?? 0 : 0 }

switch argument(0) {
case "trusted":
    print(AXIsProcessTrusted() ? "accessibility: yes" : "!! no accessibility")
    print(CGPreflightScreenCaptureAccess() ? "pictures of the screen: yes" : "!! no pictures of the screen")
case "windows":
    printWindows()
case "text":
    printTexts(pid())
case "ping":
    // How long the main thread of the app needs for one small answer.
    let app = application(pid(), timeout: 2), from = Date()
    var value: AnyObject?
    let status = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
    let took = Int(Date().timeIntervalSince(from) * 1_000)
    print(status == .success ? "answers in \(took) ms" : "NO ANSWER in \(took) ms (status \(status.rawValue))")
case "has", "wait":
    let end = Date().addingTimeInterval(seconds(3))
    while !elements(pid()).contains(where: { names($0).contains { $0.contains(argument(2)) } }) {
        if Date() >= end { exit(1) }
        usleep(250_000)
    }
case "press", "click":
    let clicks = argument(0) == "click"
    guard let found = control(pid(), argument(2), forClick: clicks, wait: seconds(3)) else { fail("no control \(argument(2))") }
    if clicks { click(found, argument(2), at: arguments.count > 4 ? seconds(4) : 0.5) } else { press(found, argument(2)) }
case "close":
    let window = elements(pid()).first { string($0, kAXSubroleAttribute) == kAXCloseButtonSubrole }
    guard let window else { fail("no window to close") }
    press(window, "the close button")
case "menu":
    // The menu of the icon in the menu bar. The press waits until the menu closes, so it gets a short limit.
    guard let bar = attribute(application(pid()), "AXExtrasMenuBar"), let icon = children(bar as! AXUIElement).first else { fail("no icon in the menu bar") }
    AXUIElementSetMessagingTimeout(icon, 1)
    AXUIElementPerformAction(icon, kAXPressAction as CFString)
    let items = children(icon).flatMap(children)
    guard let item = items.first(where: { names($0).contains(argument(2)) }) else { fail("no menu item \(argument(2)); there are: \(items.compactMap { names($0).first }.joined(separator: " | "))") }
    press(item, argument(2))
case "action":
    perform(pid(), argument(2))
case "key":
    key(CGKeyCode(argument(1)) ?? 0, command: arguments.contains("command"))
case "type":
    type(argument(1))
case "fn":
    fnKey(down: true)
    usleep(UInt32(seconds(1) * 1_000_000))
    fnKey(down: false)
    // An event of a process that has ended can get lost.
    usleep(500_000)
default:
    fail("no such command", 2)
}
