import Foundation
#if os(macOS)
import CoreAudio
#endif

/// Where the sound of a recording comes from.
nonisolated struct AudioSources: Equatable, Sendable {
    /// Also what the Mac plays, in a file with two sides.
    var mac = false
    /// The microphone. Nil follows the choice of the system.
    var input: String?
    /// The speakers or headphones that are listened to. Nil means everything the Mac plays, wherever it goes.
    var output: String?
}

nonisolated struct AudioDevice: Identifiable, Hashable, Sendable {
    /// Stays the same after the device was unplugged and the Mac restarted.
    let id: String
    let name: String
}

#if os(macOS)
nonisolated extension AudioDevice {
    enum Direction { case input, output }

    static func all(_ direction: Direction) -> [AudioDevice] {
        objects().compactMap { object in
            guard channels(object, direction) > 0, !isPrivate(object), let id = text(object, kAudioDevicePropertyDeviceUID), let name = text(object, kAudioObjectPropertyName) else { return nil }
            return AudioDevice(id: id, name: name)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Nil when the device is not connected now.
    static func object(_ id: String) -> AudioObjectID? { objects().first { text($0, kAudioDevicePropertyDeviceUID) == id } }

    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func objects() -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var (address, size) = (address(kAudioHardwarePropertyDevices), UInt32(0))
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var found = [AudioObjectID](repeating: kAudioObjectUnknown, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &found) == noErr else { return [] }
        // One may have been unplugged between the two questions.
        return Array(found.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func text(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var (address, value, size) = (address(selector), Unmanaged<CFString>?.none, UInt32(MemoryLayout<Unmanaged<CFString>?>.size))
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func channels(_ object: AudioObjectID, _ direction: Direction) -> Int {
        var (address, size) = (address(kAudioDevicePropertyStreamConfiguration, direction == .input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput), UInt32(0))
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { memory.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, memory) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(memory.assumingMemoryBound(to: AudioBufferList.self)).reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// Apps join devices for their own use, as Noter does while it records. The user did not make them and would not know them.
    private static func isPrivate(_ object: AudioObjectID) -> Bool {
        var (address, value, size) = (address(kAudioAggregateDevicePropertyComposition), Unmanaged<CFDictionary>?.none, UInt32(MemoryLayout<Unmanaged<CFDictionary>?>.size))
        guard AudioObjectHasProperty(object, &address), AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return false }
        return (value?.takeRetainedValue() as? [String: Any])?[kAudioAggregateDeviceIsPrivateKey] as? Int == 1
    }
}
#endif
