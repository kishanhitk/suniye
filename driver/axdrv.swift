// axdrv: drives one app process through the accessibility API, without the mouse
// or the keyboard of the desktop. Every command takes the process ID first.
import AppKit
import ApplicationServices
import CoreGraphics

setvbuf(stdout, nil, _IOLBF, 0)

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(code)
}

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

func string(_ element: AXUIElement, _ name: String) -> String? {
    guard let value = attribute(element, name) else { return nil }
    if let text = value as? String { return text.isEmpty ? nil : text }
    if let attributed = value as? NSAttributedString { return attributed.string.isEmpty ? nil : attributed.string }
    if let number = value as? NSNumber { return number.stringValue }
    return nil
}

func children(_ element: AXUIElement) -> [AXUIElement] {
    (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
}

func actions(_ element: AXUIElement) -> [String] {
    var names: CFArray?
    guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
    return (names as? [String]) ?? []
}

struct Node {
    let element: AXUIElement
    let path: String
    let depth: Int
    var role: String { string(element, kAXRoleAttribute) ?? "?" }
    var subrole: String? { string(element, kAXSubroleAttribute) }
    var title: String? { string(element, kAXTitleAttribute) }
    var desc: String? { string(element, kAXDescriptionAttribute) }
    var value: String? { string(element, kAXValueAttribute) }
    var help: String? { string(element, kAXHelpAttribute) }
    var identifier: String? { string(element, kAXIdentifierAttribute) }
    var placeholder: String? { string(element, kAXPlaceholderValueAttribute) }
    var enabled: Bool { (attribute(element, kAXEnabledAttribute) as? Bool) ?? true }
    var texts: [String] { [title, desc, value, identifier, placeholder, help].compactMap { $0 } }

    var line: String {
        var parts = [path, role + (subrole.map { "/" + $0 } ?? "")]
        if let title { parts.append("title=\(quoted(title))") }
        if let desc { parts.append("desc=\(quoted(desc))") }
        if let value { parts.append("value=\(quoted(value))") }
        if let placeholder { parts.append("placeholder=\(quoted(placeholder))") }
        if let identifier { parts.append("id=\(identifier)") }
        if let help { parts.append("help=\(quoted(help))") }
        if !enabled { parts.append("[disabled]") }
        return String(repeating: "  ", count: depth) + parts.joined(separator: " ")
    }
}

func quoted(_ text: String) -> String {
    let flat = text.replacingOccurrences(of: "\n", with: "\\n")
    return "\"" + (flat.count > 400 ? String(flat.prefix(400)) + "…" : flat) + "\""
}

/// The menu bar is never read: its Apple menu lists the user's recent apps and
/// documents. The app's own menus are reached through `extra`.
func walk(_ root: AXUIElement, path: String = "", depth: Int = 0, maxDepth: Int = 60, visit: (Node) -> Bool) {
    var stack: [(AXUIElement, String, Int)] = [(root, path, depth)]
    while let (element, path, depth) = stack.popLast() {
        let node = Node(element: element, path: path.isEmpty ? "r" : path, depth: depth)
        let role = node.role
        // While the screen is locked, the children of an app are the app itself, without end.
        if role == "AXMenuBar" || (depth > 0 && role == "AXApplication") { continue }
        guard visit(node), depth < maxDepth else { continue }
        let kids = children(element)
        for (index, kid) in kids.enumerated().reversed() {
            stack.append((kid, (path.isEmpty ? "" : path + ".") + String(index), depth + 1))
        }
    }
}

struct Query {
    var text: String?
    var exact = false
    var role: String?
    var path: String?
    var nth = 0
    var window: String?

    func matches(_ node: Node) -> Bool {
        if let path { return node.path == path }
        if let role, node.role != role, node.subrole != role { return false }
        guard let text else { return role != nil }
        let needle = text.lowercased()
        return node.texts.contains { exact ? $0.lowercased() == needle : $0.lowercased().contains(needle) }
    }
}

func parse(_ args: ArraySlice<String>) -> (Query, [String]) {
    var query = Query()
    var rest: [String] = []
    var iterator = args.makeIterator()
    while let arg = iterator.next() {
        switch arg {
        case "--text": query.text = iterator.next()
        case "--exact": query.text = iterator.next(); query.exact = true
        case "--role": query.role = iterator.next()
        case "--path": query.path = iterator.next()
        case "--nth": query.nth = Int(iterator.next() ?? "0") ?? 0
        case "--window": query.window = iterator.next()
        default: rest.append(arg)
        }
    }
    return (query, rest)
}

func app(_ pid: pid_t) -> AXUIElement {
    let element = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(element, 10)
    return element
}

/// The windows of the app, or the one whose title has `window`; the app itself
/// when the query names no window, so menus and menu bar extras are found too.
/// A window in another Space is not in AXWindows; the main and focused
/// windows are still there.
func allWindows(_ application: AXUIElement) -> [AXUIElement] {
    var windows = (attribute(application, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    for name in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
        if let value = attribute(application, name), CFGetTypeID(value) == AXUIElementGetTypeID() {
            let window = value as! AXUIElement
            if !windows.contains(where: { CFEqual($0, window) }) { windows.append(window) }
        }
    }
    return windows
}

func roots(_ pid: pid_t, window: String?) -> [AXUIElement] {
    let application = app(pid)
    let windows = allWindows(application)
    guard let window else {
        let kids = children(application)
        return [application] + windows.filter { window in !kids.contains { CFEqual($0, window) } }
    }
    let picked = window.isEmpty ? windows : windows.filter { (string($0, kAXTitleAttribute) ?? "").lowercased().contains(window.lowercased()) }
    if picked.isEmpty { fail("no window with \(quoted(window)); windows: \(windows.map { string($0, kAXTitleAttribute) ?? "" })", code: 4) }
    return picked
}

func find(_ pid: pid_t, _ query: Query) -> [Node] {
    var found: [Node] = []
    for root in roots(pid, window: query.window) {
        walk(root) { node in
            if query.matches(node) { found.append(node) }
            return true
        }
    }
    return found
}

func one(_ pid: pid_t, _ query: Query, wait seconds: Double = 0) -> Node {
    let end = Date().addingTimeInterval(seconds)
    repeat {
        let found = find(pid, query)
        if found.count > query.nth { return found[query.nth] }
        if Date() >= end {
            fail("no element for \(query.text.map(quoted) ?? query.path ?? query.role ?? "?") (found \(found.count), nth \(query.nth))", code: 4)
        }
        usleep(250_000)
    } while true
}

func perform(_ node: Node, _ action: String) {
    let result = AXUIElementPerformAction(node.element, action as CFString)
    guard result == .success else { fail("\(action) failed (\(result.rawValue)) on \(node.line)") }
    print("\(action): \(node.line.trimmingCharacters(in: .whitespaces))")
}

func setValue(_ node: Node, _ text: String) {
    AXUIElementSetAttributeValue(node.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    let result = AXUIElementSetAttributeValue(node.element, kAXValueAttribute as CFString, text as CFString)
    guard result == .success else { fail("set value failed (\(result.rawValue)) on \(node.line)") }
    print("set: \(node.line.trimmingCharacters(in: .whitespaces))")
}

let keyCodes: [String: CGKeyCode] = [
    "return": 36, "tab": 48, "space": 49, "delete": 51, "escape": 53, "left": 123, "right": 124, "down": 125, "up": 126,
    "a": 0, "c": 8, "d": 2, "e": 14, "f": 3, "g": 5, "j": 38, "k": 40, "n": 45, "o": 31, "r": 15, "s": 1, "t": 17, "v": 9, "w": 13, "z": 6,
    "comma": 43, "period": 47, "slash": 44, "1": 18, "2": 19, "3": 20, "forwarddelete": 117, "home": 115, "end": 119,
]

/// Key events go to the process only, through `CGEventPostToPid`, never to the
/// focused app of the desktop.
func postKey(_ pid: pid_t, _ spec: String) {
    var flags: CGEventFlags = []
    var key = spec.lowercased()
    for (name, flag) in [("cmd+", CGEventFlags.maskCommand), ("shift+", .maskShift), ("opt+", .maskAlternate), ("ctrl+", .maskControl)] {
        while key.hasPrefix(name) { flags.insert(flag); key.removeFirst(name.count) }
    }
    guard let code = keyCodes[key] else { fail("unknown key \(spec); known: \(keyCodes.keys.sorted())") }
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
        event.flags = flags
        event.postToPid(pid)
        usleep(20_000)
    }
}

func postText(_ pid: pid_t, _ text: String) {
    for character in text.utf16 {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)!
            var unit = character
            event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &unit)
            event.postToPid(pid)
        }
        usleep(8_000)
    }
}

func windowList(_ pid: pid_t) -> [[String: Any]] {
    let all = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    return all.filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
}

func idleSeconds() -> Double {
    var iterator: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"), &iterator) == KERN_SUCCESS else { return 0 }
    defer { IOObjectRelease(iterator) }
    let entry = IOIteratorNext(iterator)
    defer { IOObjectRelease(entry) }
    guard let value = IORegistryEntryCreateCFProperty(entry, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber else { return 0 }
    return value.doubleValue / 1_000_000_000
}

/// A key event that the driver posts to a process also resets HIDIdleTime. The
/// driver keeps the time of its last event and the user's idle time at that
/// moment, so that `humanIdleSeconds` counts the user's input only.
let ownInputFile = NSHomeDirectory() + "/Library/Caches/suniye-e2e-own-input.json"

func humanIdleSeconds() -> Double {
    let hid = idleSeconds()
    guard let data = FileManager.default.contents(atPath: ownInputFile),
          let state = try? JSONSerialization.jsonObject(with: data) as? [String: Double],
          let posted = state["posted"], let idleThen = state["humanIdle"] else { return hid }
    let since = Date().timeIntervalSince1970 - posted
    // The last HID event is the driver's own when it is not later than the post.
    return hid + 0.5 >= since ? since + idleThen : hid
}

/// While the screen is locked, no window of an app can be driven.
func screenIsLocked() -> Bool {
    (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
}

func recordOwnInput(_ post: () -> Void) {
    let idleThen = humanIdleSeconds()
    post()
    let state = ["posted": Date().timeIntervalSince1970, "humanIdle": idleThen]
    FileManager.default.createFile(atPath: ownInputFile, contents: try? JSONSerialization.data(withJSONObject: state))
}

/// Visible text of a window in reading order: one line per text, value or
/// labeled control. Containers print nothing.
func pageText(_ pid: pid_t, window: String?) {
    for root in roots(pid, window: window ?? "") {
        walk(root) { node in
            let role = node.role
            let label = [node.title, node.desc].compactMap { $0 }.first
            switch role {
            case "AXStaticText", "AXHeading":
                if let text = node.value ?? label { print(String(repeating: "  ", count: node.depth / 4) + text) }
            case "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField":
                print("[field \(label ?? node.placeholder ?? "")] \(node.value ?? "")")
            case "AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXLink", "AXDisclosureTriangle":
                var text = "[\(role.dropFirst(2).lowercased()) \(label ?? node.help ?? node.identifier ?? "")"
                if let value = node.value, role != "AXButton" { text += " = \(value)" }
                print(text + (node.enabled ? "]" : " (disabled)]"))
            case "AXMenuItem":
                if let label { print("[menu item \(label)\(node.enabled ? "" : " (disabled)")]") }
            case "AXImage":
                if let label { print("[image \(label)]") }
            case "AXSlider", "AXProgressIndicator", "AXValueIndicator":
                print("[\(role.dropFirst(2).lowercased()) \(label ?? "") = \(node.value ?? "")]")
            default:
                break
            }
            return true
        }
    }
}

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    fail("""
    usage: axdrv <command> ...
      idle                               seconds since the user's last input (the driver's own key events do not count),
                                         0 while the screen is locked
      locked                             1 while the screen is locked
      front                              pid and name of the frontmost app
      activate <pid>                     make that app the frontmost app
      trusted                            whether this process may use accessibility
      windows <pid>                      window ID, on screen, bounds and title of each window
      tree <pid> [--window T] [--depth N] the accessibility tree, one element a line, with its path
      text <pid> [--window T]            the visible text of the windows, in reading order
      find <pid> QUERY                   the elements that match
      press <pid> QUERY [--wait S]       AXPress on the match
      action <pid> NAME QUERY            any other action (AXShowMenu, AXIncrement, AXConfirm, AXCancel, AXRaise)
      set <pid> QUERY VALUE              set the value of a text field
      get <pid> QUERY ATTRIBUTE          print one attribute
      caret <pid> QUERY OFFSET           put the caret of a text area at that character offset
      select <pid> QUERY                 set AXSelected on the row that holds the match (a file in an open panel)
      wait <pid> QUERY [--wait S]        wait until a match exists (default 30 s)
      gone <pid> QUERY [--wait S]        wait until no match exists (default 30 s)
      key <pid> SPEC                     post a key to the process only (return, escape, cmd+s ...)
      type <pid> TEXT                    post text to the process only
      shot <pid> FILE [--window T]       picture of one window (screencapture -l), even when it is covered
      extra <pid>                        open the menu of the app's menu bar extra (status item)
      fullscreen                         1 when the front app's focused window is in full screen
      elpid <pid> QUERY                  pid of the process that owns the match
      appmenu <pid> TITLE                press one item of the app's own menus (never the Apple menu), e.g. "Quit Suniye E2E m3"
    QUERY: --text T (substring of title, description, value, id, placeholder or help) | --exact T |
           --role AXButton | --path r.0.3 | --nth N | --window T
    """, code: 2)
}

let command = arguments[1]
let pidArg = arguments.count > 2 ? pid_t(arguments[2]) : nil
func pid() -> pid_t {
    guard let pidArg else { fail("this command needs a pid", code: 2) }
    return pidArg
}
func waitArg(_ rest: [String], default value: Double) -> Double {
    if let index = rest.firstIndex(of: "--wait"), index + 1 < rest.count { return Double(rest[index + 1]) ?? value }
    return value
}

switch command {
case "idle":
    print(screenIsLocked() ? 0 : Int(humanIdleSeconds()))
case "locked":
    print(screenIsLocked() ? 1 : 0)
case "front":
    let front = NSWorkspace.shared.frontmostApplication
    print("\(front?.processIdentifier ?? 0) \(front?.localizedName ?? "")")
case "fullscreen":
    // 1 when the focused window of the front app is in full screen (reads only that flag).
    guard let front = NSWorkspace.shared.frontmostApplication else { fail("no front app", code: 4) }
    let window = attribute(app(front.processIdentifier), kAXFocusedWindowAttribute)
    let full = window.flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? attribute($0 as! AXUIElement, "AXFullScreen") as? Bool : nil } ?? false
    print(full ? 1 : 0)
case "elpid":
    // The process that owns the match, for example the open panel service of a sheet.
    let (query, rest) = parse(arguments.dropFirst(3))
    var owner: pid_t = 0
    AXUIElementGetPid(one(pid(), query, wait: waitArg(rest, default: 0)).element, &owner)
    print(owner)
case "activate":
    guard let running = NSRunningApplication(processIdentifier: pid()) else { fail("no app with pid \(pid())") }
    running.activate()
    print("activated \(running.localizedName ?? "")")
case "extra":
    guard let bar = attribute(app(pid()), "AXExtrasMenuBar"), let item = children(bar as! AXUIElement).first else { fail("no menu bar extra", code: 4) }
    perform(Node(element: item, path: "extra", depth: 0), kAXPressAction)
case "appmenu":
    // One item of the app's own menus (About, Settings…, Quit, Edit, Window, Help).
    // The Apple menu (the first item of the menu bar) is never read.
    guard arguments.count > 3 else { fail("appmenu needs an item title", code: 2) }
    guard let bar = attribute(app(pid()), kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { fail("no menu bar", code: 4) }
    var pressed = false
    for item in children(bar as! AXUIElement).dropFirst() where !pressed {
        for menu in children(item) where !pressed {
            for entry in children(menu) where string(entry, kAXTitleAttribute) == arguments[3] {
                perform(Node(element: entry, path: "appmenu", depth: 0), kAXPressAction)
                pressed = true
                break
            }
        }
    }
    if !pressed { fail("no app menu item \(quoted(arguments[3]))", code: 4) }
case "trusted":
    print(AXIsProcessTrusted() ? "yes" : "no")
case "windows":
    for info in windowList(pid()) {
        let bounds = info[kCGWindowBounds as String] as? [String: Any] ?? [:]
        print("\(info[kCGWindowNumber as String] ?? 0) onscreen=\(info[kCGWindowIsOnscreen as String] as? Bool ?? false) \(bounds["X"] ?? 0),\(bounds["Y"] ?? 0) \(bounds["Width"] ?? 0)x\(bounds["Height"] ?? 0) \(quoted(info[kCGWindowName as String] as? String ?? ""))")
    }
case "tree":
    let (query, rest) = parse(arguments.dropFirst(3))
    let maxDepth = rest.firstIndex(of: "--depth").flatMap { Int(rest[$0 + 1]) } ?? 60
    for root in roots(pid(), window: query.window) {
        walk(root, maxDepth: maxDepth) { node in print(node.line); return true }
    }
case "text":
    let (query, _) = parse(arguments.dropFirst(3))
    pageText(pid(), window: query.window)
case "find":
    let (query, _) = parse(arguments.dropFirst(3))
    for node in find(pid(), query) { print(node.line.trimmingCharacters(in: .whitespaces) + "  actions=\(actions(node.element))") }
case "press":
    let (query, rest) = parse(arguments.dropFirst(3))
    perform(one(pid(), query, wait: waitArg(rest, default: 0)), kAXPressAction)
case "action":
    guard arguments.count > 3 else { fail("action needs a name", code: 2) }
    let (query, rest) = parse(arguments.dropFirst(4))
    perform(one(pid(), query, wait: waitArg(rest, default: 0)), arguments[3])
case "set":
    let (query, rest) = parse(arguments.dropFirst(3))
    guard let value = rest.last else { fail("set needs a value", code: 2) }
    setValue(one(pid(), query), value)
case "select":
    // Selects the row that holds the match (a file in an open panel, a list row).
    let (query, rest) = parse(arguments.dropFirst(3))
    var element = one(pid(), query, wait: waitArg(rest, default: 0)).element
    while string(element, kAXRoleAttribute) != "AXRow" {
        guard let parent = attribute(element, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else {
            fail("the match is in no row")
        }
        element = parent as! AXUIElement
    }
    // A table or outline takes the selection through its AXSelectedRows; a
    // row's own AXSelected does not reach the delegate of an open panel.
    var result = AXError.failure
    if let parent = attribute(element, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() {
        result = AXUIElementSetAttributeValue(parent as! AXUIElement, kAXSelectedRowsAttribute as CFString, [element] as CFArray)
    }
    if result != .success {
        result = AXUIElementSetAttributeValue(element, kAXSelectedAttribute as CFString, kCFBooleanTrue)
    }
    guard result == .success else { fail("select failed (\(result.rawValue))") }
    print("selected: \(Node(element: element, path: "row", depth: 0).line)")
case "caret":
    // Puts the caret of a text area at a character offset, as a click there would; no text changes.
    let (query, rest) = parse(arguments.dropFirst(3))
    guard let offset = rest.last.flatMap({ Int($0) }) else { fail("caret needs an offset", code: 2) }
    let node = one(pid(), query)
    AXUIElementSetAttributeValue(node.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    var range = CFRange(location: offset, length: 0)
    guard let value = AXValueCreate(.cfRange, &range) else { fail("no range value") }
    let result = AXUIElementSetAttributeValue(node.element, kAXSelectedTextRangeAttribute as CFString, value)
    guard result == .success else { fail("caret failed (\(result.rawValue)) on \(node.line)") }
    print("caret \(offset): \(node.line.trimmingCharacters(in: .whitespaces))")
case "get":
    let (query, rest) = parse(arguments.dropFirst(3))
    guard let name = rest.last else { fail("get needs an attribute", code: 2) }
    let node = one(pid(), query)
    print(attribute(node.element, name).map { "\($0)" } ?? "nil")
case "wait":
    let (query, rest) = parse(arguments.dropFirst(3))
    print(one(pid(), query, wait: waitArg(rest, default: 30)).line.trimmingCharacters(in: .whitespaces))
case "gone":
    let (query, rest) = parse(arguments.dropFirst(3))
    let end = Date().addingTimeInterval(waitArg(rest, default: 30))
    while !find(pid(), query).isEmpty {
        if Date() >= end { fail("still there: \(query.text ?? query.path ?? "?")", code: 4) }
        usleep(250_000)
    }
    print("gone")
case "key":
    guard arguments.count > 3 else { fail("key needs a spec", code: 2) }
    recordOwnInput { postKey(pid(), arguments[3]) }
case "type":
    guard arguments.count > 3 else { fail("type needs text", code: 2) }
    recordOwnInput { postText(pid(), arguments[3]) }
case "shot":
    let (query, rest) = parse(arguments.dropFirst(3))
    guard let file = rest.first else { fail("shot needs a file", code: 2) }
    var windows = windowList(pid())
    if let title = query.window {
        windows = title.isEmpty ? windows : windows.filter { ($0[kCGWindowName as String] as? String ?? "").lowercased().contains(title.lowercased()) }
    }
    // On a Space that is not visible, a window is not on screen, and the app also has helper windows with no name.
    let named = windows.filter { !(($0[kCGWindowName as String] as? String) ?? "").isEmpty }
    let shown = named.first { ($0[kCGWindowIsOnscreen as String] as? Bool) == true }
    guard let id = (shown ?? named.first ?? windows.first)?[kCGWindowNumber as String] as? Int else { fail("no window to picture", code: 4) }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    task.arguments = ["-x", "-o", "-l", String(id), file]
    try task.run()
    task.waitUntilExit()
    guard task.terminationStatus == 0, FileManager.default.fileExists(atPath: file) else { fail("screencapture failed") }
    print(file)
default:
    fail("unknown command \(command)", code: 2)
}
