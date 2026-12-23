import ApplicationServices
import Foundation

// Asks an app a small question every 10 ms and writes each answer that took longer than the limit: "<time> <seconds>".
// Usage: stalls <pid> <limit in ms>. It ends with the app or with a signal.
let pid = pid_t(CommandLine.arguments[1])!, limit = Double(CommandLine.arguments[2])! / 1_000
let app = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(app, 120)
setvbuf(stdout, nil, _IOLBF, 0)
while kill(pid, 0) == 0 {
    let started = Date()
    var value: CFTypeRef?
    _ = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value)
    let took = Date().timeIntervalSince(started)
    if took > limit { print(String(format: "%.3f %.3f", started.timeIntervalSince1970, took)) }
    usleep(10_000)
}
