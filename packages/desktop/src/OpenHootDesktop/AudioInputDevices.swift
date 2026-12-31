import CoreAudio
import Foundation
import Observation
import OpenHootContracts
import OpenHootInterface

package struct AudioInputDevice: Identifiable, Equatable, Sendable {
    package let uid: String
    package let objectID: AudioDeviceID
    package let name: String
    package var transport = "unknown"
    package var id: String { uid }
}

package struct AudioInputSnapshot: Equatable, Sendable {
    package var devices: [AudioInputDevice]
    package var defaultID: AudioDeviceID?
    package var defaultDevice: AudioInputDevice? { devices.first { $0.objectID == defaultID } }

    package func selectedDevice(uid: String) throws -> AudioInputDevice {
        if uid.isEmpty {
            guard let device = defaultDevice else { throw AudioInputError.noDefault }
            return device
        }
        guard let device = devices.first(where: { $0.uid == uid }) else {
            throw AudioInputError.disconnected
        }
        return device
    }
}

package enum AudioInputError: LocalizedError, AppTextError, Equatable {
    case noDefault, disconnected, silent, unavailable, notResponding
    case selectionFailed(OSStatus)

    package var errorDescription: String? { message.text }
    package var message: AppText {
        switch self {
        case .noDefault: AppText("没有可用的系统默认麦克风", "No system default microphone is available.")
        case .silent: AppText("这个麦克风没有声音", "This microphone is sending silent audio.")
        case .unavailable:
            AppText(
                "麦克风音频暂不可用，请检查输入设备后重新开始采集。",
                "Microphone audio is unavailable. Check the input device and start capturing again.")
        case .notResponding:
            AppText("麦克风没有响应，请退出并重新打开 OpenHoot", "The microphone is not responding. Quit and reopen OpenHoot.")
        case .disconnected:
            AppText(
                "所选麦克风未连接，请在设置中选择其他设备",
                "The selected microphone is disconnected. Choose another input in Settings.")
        case .selectionFailed(let status):
            AppText("无法使用所选麦克风（\(status)）", "Cannot use the selected microphone (\(status)).")
        }
    }
}

/// Device metadata only: enumeration never opens an input or requests microphone permission.
package enum AudioInputHardware {
    static var defaultInput: AudioDeviceID? {
        uint32(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice)
    }

    package static func snapshot() -> AudioInputSnapshot {
        var address = property(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else {
            return .init(devices: [], defaultID: nil)
        }
        guard size >= MemoryLayout<AudioDeviceID>.size else {
            return .init(devices: [], defaultID: nil)
        }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        let status = ids.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, $0.baseAddress!)
        }
        guard status == noErr else { return .init(devices: [], defaultID: nil) }
        let devices = ids.compactMap { id -> AudioInputDevice? in
            guard uint32(id, kAudioDevicePropertyDeviceIsAlive) == 1, hasInput(id),
                let uid = string(id, kAudioDevicePropertyDeviceUID),
                let name = string(id, kAudioObjectPropertyName)
            else { return nil }
            return .init(uid: uid, objectID: id, name: name, transport: transport(id))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return .init(devices: devices, defaultID: defaultInput)
    }

    /// Coarse connection type for runtime logs. Never the device name, which can identify a person.
    package static func transport(_ id: AudioDeviceID) -> String {
        switch uint32(id, kAudioDevicePropertyTransportType) {
        case kAudioDeviceTransportTypeBuiltIn: "built_in"
        case kAudioDeviceTransportTypeUSB: "usb"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "bluetooth"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate,
            kAudioDeviceTransportTypeAutoAggregate:
            "virtual"
        case nil: "unknown"
        default: "other"
        }
    }

    static var defaultOutputTransport: String? {
        uint32(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice).map(transport)
    }

    package static func property(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func uint32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector)
        -> UInt32?
    {
        var address = property(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr
            ? value : nil
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector)
        -> String?
    {
        var address = property(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value?.takeRetainedValue() as String?
    }

    private static func hasInput(_ id: AudioObjectID) -> Bool {
        var address = property(
            kAudioDevicePropertyStreamConfiguration, scope: kAudioDevicePropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr,
            size >= MemoryLayout<AudioBufferList>.size
        else { return false }
        let storage = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { storage.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, storage) == noErr else {
            return false
        }
        return UnsafeMutableAudioBufferListPointer(
            storage.assumingMemoryBound(to: AudioBufferList.self)
        )
        .contains { $0.mNumberChannels > 0 }
    }
}

/// Owns matching add/remove calls, independently of the UI actor or the microphone's audio queue.
package final class AudioInputObservation: @unchecked Sendable {
    private var selectors: [AudioObjectPropertySelector] = []
    private let queue = DispatchQueue(label: "openhoot.input-device-changes")
    private let listener: AudioObjectPropertyListenerBlock

    package init(onChange: @escaping @Sendable () -> Void) {
        listener = { _, _ in onChange() }
        for selector in [
            kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice,
            kAudioHardwarePropertyDefaultOutputDevice,
        ] {
            var address = AudioInputHardware.property(selector)
            if AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, queue, listener) == noErr
            {
                selectors.append(selector)
            }
        }
    }

    deinit {
        for selector in selectors {
            var address = AudioInputHardware.property(selector)
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, queue, listener)
        }
    }
}

@MainActor @Observable
package final class AudioInputDevices {
    package private(set) var snapshot: AudioInputSnapshot
    @ObservationIgnored private var observation: AudioInputObservation?

    /// A fixed device list without a live Core Audio subscription.
    init(snapshot: AudioInputSnapshot) {
        self.snapshot = snapshot
    }

    package convenience init() {
        self.init(snapshot: AudioInputHardware.snapshot())
        observation = AudioInputObservation { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
    }

    private func refresh() {
        let latest = AudioInputHardware.snapshot()
        if snapshot != latest { snapshot = latest }
    }
}
