import AppKit
import ApplicationServices
import CoreAudio
import Darwin

/// The Core Audio process list: the call apps and browsers that hold the
/// microphone and play sound. It also listens for input devices that start
/// or stop running, so that the detector reads nothing while no input runs.
/// Nothing here opens a device.
@MainActor
final class CoreAudioMicrophoneUsers: MicrophoneUserReading {
    /// A browser that does not answer an Accessibility request in this time
    /// counts as showing no call.
    static let accessibilityTimeout: Float = 0.25

    var onInputActivityChanged: (() -> Void)?

    /// The owner of each Core Audio process that was identified: a call app
    /// or browser, or any other app. A process keeps its object ID while it
    /// runs, so `read()` asks only the call apps and browsers whether they
    /// run audio.
    private var ownersByProcess: [AudioObjectID: ProcessOwner] = [:]

    private enum ProcessOwner {
        case callApp(MeetingCallApp)
        case other
    }
    private var watchedDevices: [AudioObjectID] = []
    private var listening = false
    /// One block for both properties: a new device list registers the device
    /// listeners again; a device that starts or stops running only tells the
    /// detector.
    private lazy var listener: AudioObjectPropertyListenerBlock = { [weak self] _, addresses in
        let deviceListChanged = addresses.pointee.mSelector == kAudioHardwarePropertyDevices
        MainActor.assumeIsolated {
            if deviceListChanged {
                self?.devicesChanged()
            } else {
                self?.onInputActivityChanged?()
            }
        }
    }

    var anyInputRunning: Bool {
        inputDevices().contains { uint32($0, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1 }
    }

    func startListening() {
        guard !listening else { return }
        listening = true
        var address = Self.address(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
        watchDevices()
    }

    func stopListening() {
        guard listening else { return }
        listening = false
        var address = Self.address(kAudioHardwarePropertyDevices)
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
        unwatchDevices()
    }

    func read() -> [MicrophoneUser] {
        let processes = objectList(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
        let current = Set(processes)
        ownersByProcess = ownersByProcess.filter { current.contains($0.key) }
        var apps: [String: MeetingCallApp] = [:]
        var input: Set<String> = []
        var output: Set<String> = []
        for process in processes {
            guard let app = app(of: process) else { continue }
            apps[app.bundleID] = app
            if uint32(process, kAudioProcessPropertyIsRunningInput) == 1 {
                input.insert(app.bundleID)
            }
            if uint32(process, kAudioProcessPropertyIsRunningOutput) == 1 {
                output.insert(app.bundleID)
            }
        }
        return input.sorted().compactMap { id in
            apps[id].map { MicrophoneUser(app: $0, runsOutput: output.contains(id)) }
        }
    }

    func inputDevices(of app: MeetingCallApp) -> [String]? {
        let processes = objectList(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
        var devices: [String] = []
        for process in processes {
            let runsInput = uint32(process, kAudioProcessPropertyIsRunningInput)
            guard let owner = owner(of: process) else {
                guard runsInput == 0 else { return nil }
                continue
            }
            guard case let .callApp(found) = owner, found.bundleID == app.bundleID else { continue }
            guard let runsInput else { return nil }
            guard runsInput == 1 else { continue }
            guard let used = inputDeviceIDs(of: process) else { return nil }
            var recordsFromOne = false
            for device in used {
                guard let records = hasInputStreams(device) else { return nil }
                guard records else { continue }
                guard let uid = Self.deviceUID(of: device) else { return nil }
                recordsFromOne = true
                if !devices.contains(uid) {
                    devices.append(uid)
                }
            }
            guard recordsFromOne else { return nil }
        }
        return devices.isEmpty ? nil : devices
    }

    func showsMeeting(_ browser: MeetingCallApp) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID).contains { app in
            let element = AXUIElementCreateApplication(app.processIdentifier)
            return Self.elements(of: element, kAXWindowsAttribute).contains { window in
                Self.string(of: window, kAXTitleAttribute).map(MeetingCallApps.titleShowsMeeting) ?? false
            }
        }
    }

    // MARK: - Listeners

    private func devicesChanged() {
        unwatchDevices()
        watchDevices()
        onInputActivityChanged?()
    }

    private func watchDevices() {
        watchedDevices = inputDevices()
        var address = Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        for device in watchedDevices {
            AudioObjectAddPropertyListenerBlock(device, &address, .main, listener)
        }
    }

    private func unwatchDevices() {
        var address = Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        for device in watchedDevices {
            AudioObjectRemovePropertyListenerBlock(device, &address, .main, listener)
        }
        watchedDevices = []
    }

    private func inputDevices() -> [AudioObjectID] {
        CoreAudioDeviceCatalog.availableInputDevices().compactMap { CoreAudioDeviceCatalog.deviceID(forUID: $0.id) }
    }

    // MARK: - Reads

    private static func elements(of element: AXUIElement, _ attribute: String) -> [AXUIElement] {
        AXUIElementSetMessagingTimeout(element, accessibilityTimeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private static func string(of element: AXUIElement, _ attribute: String) -> String? {
        AXUIElementSetMessagingTimeout(element, accessibilityTimeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func app(of process: AudioObjectID) -> MeetingCallApp? {
        guard case let .callApp(app) = owner(of: process) else { return nil }
        return app
    }

    /// Nil when the bundle ID read fails; a failed read is not kept.
    private func owner(of process: AudioObjectID) -> ProcessOwner? {
        if let known = ownersByProcess[process] {
            return known
        }
        guard let bundleID = bundleID(of: process) else { return nil }
        let identifier = bundleID.isEmpty ? int32(process, kAudioProcessPropertyPID).flatMap(processName) : bundleID
        let owner = identifier.flatMap(MeetingCallApps.app(forProcess:)).map(ProcessOwner.callApp) ?? .other
        ownersByProcess[process] = owner
        return owner
    }

    /// Empty for a process with no bundle ID; nil when the read fails.
    private func bundleID(of process: AudioObjectID) -> String? {
        var address = Self.address(kAudioProcessPropertyBundleID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String? ?? ""
    }

    private func processName(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// The devices that a process uses for input. Voice processing lists its
    /// output device here too, as the echo reference.
    private func inputDeviceIDs(of process: AudioObjectID) -> [AudioObjectID]? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyDevices,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(process, &address, 0, nil, &size) == noErr else { return nil }
        var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard size == 0 || AudioObjectGetPropertyData(process, &address, 0, nil, &size, &devices) == noErr else { return nil }
        return devices
    }

    /// Nil when the read fails.
    private func hasInputStreams(_ device: AudioObjectID) -> Bool? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr else { return nil }
        return size > 0
    }

    private static func deviceUID(of device: AudioObjectID) -> String? {
        var address = Self.address(kAudioDevicePropertyDeviceUID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr,
              let uid = value?.takeRetainedValue() as String?, !uid.isEmpty else { return nil }
        return uid
    }

    private func objectList(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = Self.address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &objects) == noErr else { return [] }
        return objects
    }

    private func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = Self.address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private func int32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Int32? {
        uint32(object, selector).map { Int32(bitPattern: $0) }
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
}
