import AudioToolbox
import CoreAudio
import Foundation
import IOKit

enum AudioDeviceChangeReason: String, Equatable, Sendable {
    case devices
    case defaultInput
    case defaultOutput
    case serviceRestarted
    case selectedDeviceAlive
    case selectedDeviceFormat
    case selectedDeviceChanged
    case inputMuted
    case ioStoppedAbnormally
    case processorOverload
}

protocol AudioDeviceMonitorProtocol: AnyObject {
    var onChange: ((AudioDeviceChangeReason) -> Void)? { get set }
    func start()
    func stop()
    func watch(deviceID: AudioObjectID?)
}

final class CoreAudioDeviceMonitor: AudioDeviceMonitorProtocol {
    var onChange: ((AudioDeviceChangeReason) -> Void)?

    private struct Listener {
        let objectID: AudioObjectID
        var address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
    }

    private let queue = DispatchQueue(label: "dev.suniye.audio.devices", qos: .userInitiated)
    private let queueKey = DispatchSpecificKey<Void>()
    private var systemListeners: [Listener] = []
    private var deviceListeners: [Listener] = []
    private var started = false

    init() {
        queue.setSpecific(key: queueKey, value: ())
    }

    deinit {
        stop()
    }

    func start() {
        perform {
            guard !self.started else { return }
            self.started = true
            let system = AudioObjectID(kAudioObjectSystemObject)
            self.systemListeners = [
                self.makeListener(objectID: system, selector: kAudioHardwarePropertyDevices, reason: .devices),
                self.makeListener(objectID: system, selector: kAudioHardwarePropertyDefaultInputDevice, reason: .defaultInput),
                self.makeListener(objectID: system, selector: kAudioHardwarePropertyDefaultOutputDevice, reason: .defaultOutput),
                self.makeListener(objectID: system, selector: kAudioHardwarePropertyServiceRestarted, reason: .serviceRestarted),
                self.makeListener(objectID: system, selector: kAudioHardwarePropertyProcessInputMute, reason: .inputMuted),
            ].compactMap { $0 }
        }
    }

    func stop() {
        perform {
            self.remove(&self.deviceListeners)
            self.remove(&self.systemListeners)
            self.started = false
        }
    }

    func watch(deviceID: AudioObjectID?) {
        perform {
            self.remove(&self.deviceListeners)
            guard let deviceID else { return }
            self.deviceListeners = [
                self.makeListener(objectID: deviceID, selector: kAudioDevicePropertyDeviceIsAlive, reason: .selectedDeviceAlive),
                self.makeListener(
                    objectID: deviceID,
                    selector: kAudioDevicePropertyNominalSampleRate,
                    scope: kAudioDevicePropertyScopeInput,
                    reason: .selectedDeviceFormat
                ),
                self.makeListener(
                    objectID: deviceID,
                    selector: kAudioDevicePropertyStreamConfiguration,
                    scope: kAudioDevicePropertyScopeInput,
                    reason: .selectedDeviceFormat
                ),
                self.makeListener(objectID: deviceID, selector: kAudioDevicePropertyDeviceHasChanged, reason: .selectedDeviceChanged),
                self.makeListener(objectID: deviceID, selector: kAudioDevicePropertyIOStoppedAbnormally, reason: .ioStoppedAbnormally),
                self.makeListener(objectID: deviceID, selector: kAudioDeviceProcessorOverload, reason: .processorOverload),
            ].compactMap { $0 }
        }
    }

    private func makeListener(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        reason: AudioDeviceChangeReason
    ) -> Listener? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(objectID, &address) else {
            return nil
        }

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.onChange?(reason)
        }
        guard AudioObjectAddPropertyListenerBlock(objectID, &address, queue, block) == noErr else {
            return nil
        }
        return Listener(objectID: objectID, address: address, block: block)
    }

    private func remove(_ listeners: inout [Listener]) {
        for listener in listeners {
            var address = listener.address
            AudioObjectRemovePropertyListenerBlock(listener.objectID, &address, queue, listener.block)
        }
        listeners.removeAll()
    }

    private func perform(_ work: @escaping () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            work()
        } else {
            queue.sync(execute: work)
        }
    }
}

struct CoreAudioRouteResolution {
    let inputDeviceID: AudioObjectID
    let route: AudioDeviceRoute
}

protocol AudioCaptureHardwareCatalogProtocol {
    func availableInputDevices() -> [AudioInputDevice]
    func resolveDeviceRoute(preferredInputDeviceID: String?) throws -> CoreAudioRouteResolution
    func deviceID(forUID uid: String) -> AudioObjectID?
    func processIsRunningInput() -> Bool?
    func processInputIsMuted() -> Bool?
}

struct CoreAudioCaptureHardwareCatalog: AudioCaptureHardwareCatalogProtocol {
    func availableInputDevices() -> [AudioInputDevice] {
        CoreAudioDeviceCatalog.availableInputDevices()
    }

    func resolveDeviceRoute(preferredInputDeviceID: String?) throws -> CoreAudioRouteResolution {
        try CoreAudioDeviceCatalog.resolveDeviceRoute(preferredInputDeviceID: preferredInputDeviceID)
    }

    func deviceID(forUID uid: String) -> AudioObjectID? {
        CoreAudioDeviceCatalog.deviceID(forUID: uid)
    }

    func processIsRunningInput() -> Bool? {
        CoreAudioDeviceCatalog.processIsRunningInput()
    }

    func processInputIsMuted() -> Bool? {
        CoreAudioDeviceCatalog.processInputIsMuted()
    }
}

enum CoreAudioDeviceCatalog {
    static func availableInputDevices() -> [AudioInputDevice] {
        inputDevices().map(\.device)
    }

    static func resolveDeviceRoute(preferredInputDeviceID: String?) throws -> CoreAudioRouteResolution {
        let inputs = inputDevices()
        let resolution = try AudioInputResolver.resolve(
            preferredInputDeviceID: preferredInputDeviceID,
            devices: inputs.map(\.device)
        )
        guard let resolvedInputID = inputs.first(where: { $0.device.id == resolution.device.id })?.objectID else {
            throw AudioCaptureServiceError.noInputDevice
        }
        let outputID = defaultDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice)
        let route = AudioDeviceRoute(
            preferredInputDeviceID: preferredInputDeviceID,
            effectiveInputDeviceID: resolution.device.id,
            effectiveInputName: resolution.device.name,
            inputTransport: resolution.device.transport,
            outputTransport: outputID.map(transport(for:)) ?? .other,
            nominalInputSampleRate: max(8_000, Int(nominalSampleRate(for: resolvedInputID).rounded())),
            inputChannelCount: inputChannelCount(for: resolvedInputID),
            standIn: resolution.standIn,
            inputIsSystemDefault: resolution.device.isDefault
        )
        return CoreAudioRouteResolution(inputDeviceID: resolvedInputID, route: route)
    }

    /// Whether a built-in input is the internal microphone that a closed lid
    /// switches off. A headphone-jack microphone stays on: Apple silicon lists it
    /// as its own device, Intel Macs as an external-mic or line-in data source.
    static func isLidSwitchedMicrophone(uid: String, dataSource: UInt32?) -> Bool {
        let externalMicrophone: UInt32 = 0x656D_6963 // 'emic'
        let lineIn: UInt32 = 0x6C69_6E65 // 'line'
        return !uid.contains("HeadphoneInput") && dataSource != externalMicrophone && dataSource != lineIn
    }

    private static func inputDevices() -> [(objectID: AudioObjectID, device: AudioInputDevice)] {
        let defaultID = defaultDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice)
        let lidClosed = isLidClosed()
        return allDeviceIDs()
            .filter { inputChannelCount(for: $0) > 0 && isAlive($0) }
            .compactMap { deviceID in
                guard let uid = stringProperty(deviceID, selector: kAudioDevicePropertyDeviceUID),
                      let name = stringProperty(deviceID, selector: kAudioObjectPropertyName) else {
                    return nil
                }
                let transport = transport(for: deviceID)
                let switchedOff = lidClosed
                    && transport == .builtIn
                    && isLidSwitchedMicrophone(
                        uid: uid,
                        dataSource: uint32Property(
                            deviceID,
                            selector: kAudioDevicePropertyDataSource,
                            scope: kAudioDevicePropertyScopeInput
                        )
                    )
                return (deviceID, AudioInputDevice(
                    id: uid,
                    name: name,
                    isDefault: deviceID == defaultID,
                    transport: transport,
                    availability: switchedOff ? .offWithLidClosed : .available
                ))
            }
            .sorted {
                if $0.device.isDefault != $1.device.isDefault {
                    return $0.device.isDefault
                }
                return $0.device.name.localizedCaseInsensitiveCompare($1.device.name) == .orderedAscending
            }
    }

    /// MacBooks disconnect the built-in microphone in hardware while the lid is
    /// closed, but CoreAudio still lists it, often as the default input.
    private static func isLidClosed() -> Bool {
        let rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard rootDomain != IO_OBJECT_NULL else {
            return false
        }
        defer { IOObjectRelease(rootDomain) }
        let state = IORegistryEntryCreateCFProperty(
            rootDomain,
            "AppleClamshellState" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue()
        return state as? Bool ?? false
    }

    static func processIsRunningInput() -> Bool? {
        ownProcessObject().flatMap { uint32Property($0, selector: kAudioProcessPropertyIsRunningInput) }.map { $0 != 0 }
    }

    /// Whether an app other than Suniye plays, also when it plays silence.
    static func anotherProcessIsRunningOutput() -> Bool {
        let own = ownProcessObject()
        return systemObjects(kAudioHardwarePropertyProcessObjectList).contains { process in
            process != own && uint32Property(process, selector: kAudioProcessPropertyIsRunningOutput) == 1
        }
    }

    /// The object of Suniye in the process list of Core Audio.
    static func ownProcessObject() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid = ProcessInfo.processInfo.processIdentifier
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &pid,
            &size,
            &object
        )
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    static func processInputIsMuted() -> Bool? {
        uint32Property(
            AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyProcessInputMute
        ).map { $0 != 0 }
    }

    static func deviceID(forUID uid: String) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uid = uid as CFString
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &uid) {
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                UInt32(MemoryLayout<CFString>.size),
                $0,
                &size,
                &device
            )
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    /// Leaves out the device that Suniye makes for the call track of a
    /// meeting. A read of its channels waits as long as macOS asks the user
    /// about system audio.
    static func allDeviceIDs() -> [AudioObjectID] {
        let values = systemObjects(kAudioHardwarePropertyDevices)
        guard #available(macOS 14.4, *) else { return values }
        let own = SystemAudioTap.aggregateUIDs.compactMap(deviceID(forUID:))
        return values.filter { !own.contains($0) }
    }

    /// The objects that a property of the audio system lists.
    static func systemObjects(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &dataSize) == noErr else {
            return []
        }
        var values = Array(repeating: AudioObjectID(), count: Int(dataSize) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &dataSize, &values) == noErr else {
            return []
        }
        return values
    }

    static func inputChannelCount(for deviceID: AudioObjectID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr, dataSize > 0 else {
            return 0
        }
        let pointer = UnsafeMutableRawPointer.allocate(byteCount: Int(dataSize), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { pointer.deallocate() }
        let list = pointer.bindMemory(to: AudioBufferList.self, capacity: 1)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, list) == noErr else {
            return 0
        }
        return UnsafeMutableAudioBufferListPointer(list).reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func nominalSampleRate(for deviceID: AudioObjectID) -> Double {
        doubleProperty(
            deviceID,
            selector: kAudioDevicePropertyNominalSampleRate,
            scope: kAudioDevicePropertyScopeInput
        ) ?? 16_000
    }

    /// The default output device's transport and its data source, such as
    /// 'ispk' (built-in speakers) or 'hdpn' (headphone jack).
    static func defaultOutput() -> (transport: AudioDeviceTransport, dataSource: UInt32?)? {
        guard let deviceID = defaultDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice) else { return nil }
        return (
            transport(for: deviceID),
            uint32Property(deviceID, selector: kAudioDevicePropertyDataSource, scope: kAudioDevicePropertyScopeOutput)
        )
    }

    static func transport(for deviceID: AudioObjectID) -> AudioDeviceTransport {
        guard let raw = uint32Property(deviceID, selector: kAudioDevicePropertyTransportType) else {
            return .other
        }
        switch raw {
        case kAudioDeviceTransportTypeBuiltIn:
            return .builtIn
        case kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeThunderbolt:
            return .usb
        case kAudioDeviceTransportTypeBluetooth:
            return .bluetooth
        case kAudioDeviceTransportTypeBluetoothLE:
            return .bluetoothLE
        case kAudioDeviceTransportTypeContinuityCaptureWired,
             kAudioDeviceTransportTypeContinuityCaptureWireless:
            return .continuity
        case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate:
            return aggregateContainsBluetooth(deviceID) ? .bluetooth : .aggregate
        case kAudioDeviceTransportTypeVirtual:
            return .virtual
        default:
            return .other
        }
    }

    private static func aggregateContainsBluetooth(_ deviceID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioAggregateDevicePropertyActiveSubDeviceList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectHasProperty(deviceID, &address),
              AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return false
        }
        var subdevices = Array(
            repeating: AudioObjectID(kAudioObjectUnknown),
            count: Int(dataSize) / MemoryLayout<AudioObjectID>.size
        )
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, &subdevices) == noErr else {
            return false
        }
        return subdevices.contains { subdevice in
            let subTransport = uint32Property(subdevice, selector: kAudioDevicePropertyTransportType)
            return subTransport == kAudioDeviceTransportTypeBluetooth || subTransport == kAudioDeviceTransportTypeBluetoothLE
        }
    }

    private static func defaultDeviceID(selector: AudioObjectPropertySelector) -> AudioObjectID? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &value) == noErr,
              value != kAudioObjectUnknown else {
            return nil
        }
        return value
    }

    private static func isAlive(_ deviceID: AudioObjectID) -> Bool {
        uint32Property(deviceID, selector: kAudioDevicePropertyDeviceIsAlive).map { $0 != 0 } ?? true
    }

    private static func stringProperty(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var unmanagedValue: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<CFString>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &unmanagedValue) == noErr,
              let value = unmanagedValue?.takeRetainedValue() else {
            return nil
        }
        return value as String
    }

    private static func uint32Property(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }

    private static func doubleProperty(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Double = 0
        var size = UInt32(MemoryLayout<Double>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }
}
