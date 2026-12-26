import AudioToolbox
import CoreAudio
import Foundation

struct AudioDevice: Identifiable, Equatable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let model: String
    let transport: UInt32
    let isDefault: Bool
    let volume: Double?
    let canSetVolume: Bool
    let isMuted: Bool
    let canMute: Bool
    var isHeadphoneJack = false
    var iconName = ""

    var isBuiltIn: Bool { transport == kAudioDeviceTransportTypeBuiltIn }
    var isAirPlay: Bool { transport == kAudioDeviceTransportTypeAirPlay }
    var isBluetooth: Bool {
        transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    private var identity: String {
        [name, model, uid, iconName].joined(separator: " ").lowercased()
    }

    var isBuiltInSpeaker: Bool {
        guard isBuiltIn, !isHeadphoneJack else { return false }
        let info = identity
        return !["headphone", "headset", "line out", "lineout", "\u{8033}\u{6a5f}", "\u{8033}\u{673a}"].contains(where: info.contains)
    }

    var isAirPods: Bool {
        // Core Audio can expose a product name or icon even when the user renamed the device.
        let info = identity.replacingOccurrences(of: " ", with: "")
        return info.contains("airpods") || info.contains("airpodpro") || info.contains("airpodmax")
    }

    var isHomePod: Bool {
        let info = identity
        return isAirPlay && (info.contains("homepod") || info.contains("audioaccessory"))
    }
}

private typealias Address = AudioObjectPropertyAddress

private func global(_ selector: UInt32) -> Address {
    Address(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
}

private func output(_ selector: UInt32, _ channel: UInt32 = kAudioObjectPropertyElementMain) -> Address {
    Address(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: channel)
}

/// The HAL owns device IDs. Never treat a previously observed ID as a persistent identity.
private struct HALDevice {
    let id: AudioObjectID

    private func read<T>(_ property: Address, initial: T) -> T? {
        var property = property
        var value = initial
        var count = UInt32(MemoryLayout<T>.size)
        let result = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &property, 0, nil, &count, $0)
        }
        guard result == noErr, count == MemoryLayout<T>.size else { return nil }
        return value
    }

    func number(_ property: Address) -> UInt32? {
        read(property, initial: UInt32(0))
    }

    private func string(_ selector: UInt32) -> String {
        let ref = read(global(selector), initial: Optional<Unmanaged<CFString>>.none)
        guard let ref = ref ?? nil else { return "" }
        return ref.takeRetainedValue() as String
    }

    private var iconName: String {
        let ref = read(global(kAudioDevicePropertyIcon), initial: Optional<Unmanaged<CFURL>>.none)
        guard let ref = ref ?? nil else { return "" }
        return (ref.takeRetainedValue() as URL).lastPathComponent
    }

    func ids(_ property: Address) -> [UInt32] {
        var property = property
        var size: UInt32 = 0
        let stride = UInt32(MemoryLayout<UInt32>.stride)
        guard AudioObjectGetPropertyDataSize(id, &property, 0, nil, &size) == noErr,
              size > 0, size.isMultiple(of: stride) else { return [] }
        var items = [UInt32](repeating: 0, count: Int(size / stride))
        let result = items.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(id, &property, 0, nil, &size, $0.baseAddress!)
        }
        return result == noErr ? Array(items.prefix(Int(size / stride))) : []
    }

    private func writable(_ property: Address) -> Bool {
        var property = property
        var flag = DarwinBoolean(false)
        return AudioObjectIsPropertySettable(id, &property, &flag) == noErr && flag.boolValue
    }

    func write<T>(_ value: T, to property: Address) -> Bool {
        var property = property
        return withUnsafePointer(to: value) {
            AudioObjectSetPropertyData(id, &property, 0, nil, UInt32(MemoryLayout<T>.size), $0) == noErr
        }
    }

    struct Level {
        let property: Address
        let value: Float32
        let writable: Bool
    }

    private func level(_ property: Address) -> Level? {
        guard let value = read(property, initial: Float32(0)), value.isFinite else { return nil }
        return Level(property: property, value: min(1, max(0, value)), writable: writable(property))
    }

    // Prefer controls that preserve channel balance. Some drivers only expose a stereo pair.
    var levels: [Level] {
        var fallback: Level?
        for selector in [kAudioDevicePropertyVolumeScalar, kAudioHardwareServiceDeviceProperty_VirtualMainVolume] {
            guard let main = level(output(selector)) else { continue }
            if main.writable { return [main] }
            fallback = main
        }
        let preferred = ids(output(kAudioDevicePropertyPreferredChannelsForStereo))
        let pair: [UInt32] = preferred.count == 2 ? preferred : [1, 2]
        let channels = pair.compactMap { level(output(kAudioDevicePropertyVolumeScalar, $0)) }
        if let fallback, channels.isEmpty || !channels.allSatisfy(\.writable) { return [fallback] }
        return channels
    }

    func snapshot(defaultID: AudioDeviceID?) -> AudioDevice? {
        let streams = ids(output(kAudioDevicePropertyStreams))
        guard !streams.isEmpty, number(global(kAudioDevicePropertyDeviceIsAlive)) != 0 else { return nil }
        let transport = number(global(kAudioDevicePropertyTransportType)) ?? kAudioDeviceTransportTypeUnknown
        let builtIn = transport == kAudioDeviceTransportTypeBuiltIn
        let jack = builtIn && (
            number(output(kAudioDevicePropertyDataSource)) == kAudioStreamTerminalTypeHeadphones ||
            streams.contains { HALDevice(id: $0).number(global(kAudioStreamPropertyTerminalType)) == kAudioStreamTerminalTypeHeadphones }
        )
        let name = string(kAudioObjectPropertyName)
        let model = [string(kAudioObjectPropertyModelName), string(kAudioDevicePropertyModelUID)]
            .filter { !$0.isEmpty }.joined(separator: " ")
        let uid = string(kAudioDevicePropertyDeviceUID)
        let controls = levels
        let mute = output(kAudioDevicePropertyMute)
        let muted = number(mute)
        return AudioDevice(
            id: id, uid: uid, name: name, model: model, transport: transport, isDefault: id == defaultID,
            volume: controls.map(\.value).max().map(Double.init),
            canSetVolume: !uid.isEmpty && !controls.isEmpty && controls.allSatisfy(\.writable),
            isMuted: muted == 1, canMute: !uid.isEmpty && muted != nil && writable(mute),
            isHeadphoneJack: jack, iconName: builtIn ? "" : iconName
        )
    }
}

/// Use from the main queue. Listening never starts audio IO or changes the default output.
@MainActor
final class AudioHardware {
    private let system = HALDevice(id: AudioObjectID(kAudioObjectSystemObject))
    private var callback: (() -> Void)?
    private var subscriptions: [AudioObjectID: [Address]] = [:]
    private lazy var listener: AudioObjectPropertyListenerBlock = { [weak self] count, properties in
        let restarted = UnsafeBufferPointer(start: properties, count: Int(count)).contains(where: {
            $0.mSelector == kAudioHardwarePropertyServiceRestarted
        })
        // All listener blocks are registered on DispatchQueue.main.
        MainActor.assumeIsolated {
            guard let self else { return }
            if restarted { self.removeListeners() }
            self.callback?()
        }
    }

    isolated deinit { removeListeners() }

    func observe(_ onChange: @escaping () -> Void) {
        callback = onChange
        _ = devices()
    }

    func devices() -> [AudioDevice] {
        let ids = system.ids(global(kAudioHardwarePropertyDevices))
        let defaultID = system.number(global(kAudioHardwarePropertyDefaultOutputDevice))
        if callback != nil { updateListeners(ids) }
        return ids.compactMap { HALDevice(id: $0).snapshot(defaultID: defaultID) }
    }

    private func liveTarget(_ device: AudioDevice) -> AudioDevice? {
        let connected = devices()
        guard !device.uid.isEmpty, !connected.contains(where: \.isAirPods),
              let live = connected.first(where: { $0.id == device.id && $0.uid == device.uid }),
              live.isBuiltInSpeaker || (live.isAirPlay && live.isDefault && live.name == device.name) else { return nil }
        return live
    }

    @discardableResult
    func setVolume(_ value: Double, for device: AudioDevice) -> Bool {
        guard value.isFinite, liveTarget(device)?.canSetVolume == true else { return false }
        let target = HALDevice(id: device.id)
        let controls = target.levels
        guard let peak = controls.map(\.value).max(), controls.allSatisfy(\.writable) else { return false }
        let volume = Float32(min(1, max(0, value)))
        for (index, control) in controls.enumerated() {
            let balance = peak > 0 ? control.value / peak : 1
            if !target.write(volume * balance, to: control.property) {
                // A partial stereo write should not leave one side much louder.
                for previous in controls.prefix(index) { _ = target.write(previous.value, to: previous.property) }
                return false
            }
        }
        return true
    }

    @discardableResult
    func setMuted(_ muted: Bool, for device: AudioDevice) -> Bool {
        guard liveTarget(device)?.canMute == true else { return false }
        return HALDevice(id: device.id).write(UInt32(muted ? 1 : 0), to: output(kAudioDevicePropertyMute))
    }

    private func updateListeners(_ ids: [AudioDeviceID]) {
        if subscriptions[system.id] == nil {
            subscribe(system.id, [
                global(kAudioHardwarePropertyDevices),
                global(kAudioHardwarePropertyDefaultOutputDevice),
                global(kAudioHardwarePropertyServiceRestarted)
            ])
        }
        for id in Set(subscriptions.keys).subtracting(ids).subtracting([system.id]) { unsubscribe(id) }
        for id in ids where subscriptions[id] == nil {
            subscribe(id, [
                global(kAudioDevicePropertyDeviceIsAlive), global(kAudioObjectPropertyName),
                global(kAudioObjectPropertyControlList), output(kAudioDevicePropertyStreams),
                output(kAudioDevicePropertyDataSource), output(kAudioDevicePropertyMute),
                output(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementWildcard),
                output(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
            ])
        }
    }

    private func subscribe(_ id: AudioObjectID, _ addresses: [Address]) {
        subscriptions[id] = addresses.filter { property in
            var property = property
            return AudioObjectAddPropertyListenerBlock(id, &property, .main, listener) == noErr
        }
    }

    private func unsubscribe(_ id: AudioObjectID) {
        for var property in subscriptions.removeValue(forKey: id) ?? [] {
            AudioObjectRemovePropertyListenerBlock(id, &property, .main, listener)
        }
    }

    private func removeListeners() {
        for id in Array(subscriptions.keys) { unsubscribe(id) }
    }
}
