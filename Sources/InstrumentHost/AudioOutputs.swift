import Foundation

/// An audio device with outputs, as the Instruments settings list it.
public struct AudioOutputDevice: Hashable, Sendable {
    /// The ID that stays the same between launches.
    public var uid: String
    /// The name macOS shows.
    public var name: String
    /// How many outputs it has.
    public var channels: Int
    /// The buffer sizes it takes, in samples.
    public var bufferRange: ClosedRange<Int>

    /// Makes a description.
    public init(uid: String, name: String, channels: Int, bufferRange: ClosedRange<Int>) {
        self.uid = uid
        self.name = name
        self.channels = channels
        self.bufferRange = bufferRange
    }

    /// The first output of each neighboring pair: 1, 3, 5, and so on.
    public var pairs: [Int] { Self.pairs(of: channels) }

    /// The first output of each neighboring pair of a device with so many outputs.
    static func pairs(of channels: Int) -> [Int] { Array(stride(from: 1, to: max(channels, 2), by: 2)) }
}

/// Whether the audio is to be started again.
enum AudioCheck {
    /// Why it is, for the log, or `nil` while it plays where it should. `follows` is whether it plays to the Mac's
    /// default output rather than to a device the user chose, and `standard` is that output now, `nil` if macOS
    /// names none: then the audio stays where it is.
    static func reasonToRestart(isRunning: Bool, rate: Double?, startedRate: Double,
                                follows: Bool, device: UInt32, standard: UInt32?) -> String? {
        if !isRunning { return "the audio isn’t running" }
        if rate != startedRate { return "the output device’s sample rate changed, or it is gone" }
        if follows, let standard, standard != device { return "the Mac’s default output changed" }
        return nil
    }
}

#if os(macOS)
import CoreAudio

/// Core Audio's device properties, as the host needs them.
enum AudioHardware {
    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func read<Value>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: Value) -> Value? {
        var address = address(selector), size = UInt32(MemoryLayout<Value>.size), value = initial
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        return status == noErr ? value : nil
    }

    static func text(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector), size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var text: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &text) == noErr else { return nil }
        return text?.takeRetainedValue() as String?
    }

    private static func devices() -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else { return [] }
        return Array(devices.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func outputChannels(_ device: AudioObjectID) -> Int {
        var address = address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { memory.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, memory) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(memory.assumingMemoryBound(to: AudioBufferList.self))
            .reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func describe(_ device: AudioObjectID) -> AudioOutputDevice? {
        let channels = outputChannels(device)
        guard channels > 0, let uid = text(device, kAudioDevicePropertyDeviceUID) else { return nil }
        let range = read(device, kAudioDevicePropertyBufferFrameSizeRange, AudioValueRange())
        let low = Int(range?.mMinimum ?? 16), high = Int(range?.mMaximum ?? 4096)
        return AudioOutputDevice(uid: uid, name: text(device, kAudioObjectPropertyName) ?? "Unnamed device",
                                 channels: channels, bufferRange: low...max(low, high))
    }

    /// Every device with outputs, by its ID in this launch.
    static func outputs() -> [(id: AudioObjectID, device: AudioOutputDevice)] {
        devices().compactMap { id in describe(id).map { (id, $0) } }
    }

    /// The Mac's default output, or `nil` if it has none.
    static func standardOutput() -> AudioObjectID? {
        let id = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0))
        return id == 0 ? nil : id
    }

    /// The device with a unique ID, or the Mac's default output for `nil`.
    static func output(uid: String?) -> (id: AudioObjectID, device: AudioOutputDevice)? {
        guard let uid else {
            guard let id = standardOutput() else { return nil }
            return describe(id).map { (id, $0) }
        }
        return outputs().first { $0.device.uid == uid }
    }
}

extension AudioOutputDevice {
    /// The Mac's devices with outputs, now.
    public static func all() -> [AudioOutputDevice] { AudioHardware.outputs().map(\.device) }
    /// The Mac's default output, if it has one.
    public static func systemDefault() -> AudioOutputDevice? { AudioHardware.output(uid: nil)?.device }
}
#else
extension AudioOutputDevice {
    /// None on this platform.
    public static func all() -> [AudioOutputDevice] { [] }
    /// None on this platform.
    public static func systemDefault() -> AudioOutputDevice? { nil }
}
#endif
