// sbdev host: a prototype that hosts an Arturia instrument's Audio Unit itself, plays it from MIDI
// keyboards through an audio device, and shows its macros on the Roto-Control's PLUGIN mode,
// with no DAW in between (docs/OWN-HOST-PROTOTYPE.md has what was run).
//
// Threads: CoreMIDI's thread passes each channel message straight to the Audio Unit; Core Audio's
// thread renders, with a notify callback that only counts; `queue` owns the Roto-Control, its
// driver, and the macros' values; the main thread owns the windows and reads the saved state.

import Foundation
import RotoControl
import ArturiaControl
import ArturiaRotoDriver
import MIDITransport

let ownHostUsage = """
    Usage: sbdev host NAME [options]

      Loads the instrument Audio Unit called NAME (part of a name is enough, e.g. Pigments), shows
      its window, plays it from MIDI keyboards, and shows its macros on a Roto-Control in PLUGIN
      mode. Quit Performance Bridge and Bitwig Studio first. A prototype.

      --device NAME    the audio output device (default: the Mac's default output)
      --buffer N       the buffer in samples (default 64)
      --midi NAME      take MIDI from this source only (default: every source but the Roto-Control's)
      --effect NAME    place this effect Audio Unit after the instrument, and show its window
      --outputs A-B    the pair of the device's outputs to play to, e.g. 3-4 (default 1-2)
      --separate       ask macOS to load the instrument in a process of its own
      --second NAME    a second instrument in this same program, played by the same keyboards and
                       mixed into the same outputs; the Roto-Control stays with the first
      --look           load the instrument with no window or sound, say yes or no about its preset
                       and macros, and quit
      --load FILE      restore a state saved with --save
      --save FILE      save the instrument's state on quitting (keep such files in hw-tests/)
      --roto NAME      the Roto-Control's MIDI port (default "Roto")
      --no-roto        leave the Roto-Control alone
      --check          a check with nobody playing: muted, plays notes from a virtual MIDI source,
                       reports what was heard and how long reads take, and quits
    """

let ownHostCommandHelp = """
      status        prints the audio counts, the MIDI counts by channel, and the macros
      read          reads the preset's name and macro labels now
      find A, B     says whether each text is readable in the instrument's state
      load FILE     restores a saved state now
      mark <text>   prints a line with the time and the text
      help          this list
      quit          saves (with --save) and exits
    """

/// The preset's name and macro labels in the state an Arturia instrument gives its host: the
/// text form `ArturiaPresetFile` reads, under the key "Controller State".
func ownHostPreset(inState state: [String: Any]) -> ArturiaPresetFile? {
    switch state["Controller State"] {
    case let data as Data: return ArturiaPresetFile(bytes: Array(data))
    case let text as String: return ArturiaPresetFile(bytes: Array(text.utf8))
    default: return nil
    }
}

#if canImport(AVFoundation) && canImport(AppKit) && canImport(CoreAudioKit) && canImport(CoreMIDI)
import AppKit
import AVFoundation
import CoreAudioKit
import CoreMIDI

private struct OwnHostOptions {
    var name = ""
    var device: String?
    var buffer: UInt32 = 64
    var midi: String?
    var effect: String?
    var firstOutput = 1
    var separate = false
    var second: String?
    var look = false
    var load: String?
    var save: String?
    var roto: String? = "Roto"
    var check = false
}

private func parseOwnHostOptions(_ arguments: ArraySlice<String>) -> OwnHostOptions {
    var options = OwnHostOptions()
    var words: [String] = []
    var rest = arguments
    func value(_ option: String) -> String {
        guard let text = rest.popFirst() else { fail("\(option) needs a value.\n\n\(ownHostUsage)") }
        return text
    }
    while let argument = rest.popFirst() {
        switch argument {
        case "--device": options.device = value(argument)
        case "--buffer":
            guard let size = UInt32(value(argument)), size >= 16, size <= 4096 else { fail("--buffer needs a number from 16 to 4096.") }
            options.buffer = size
        case "--midi": options.midi = value(argument)
        case "--effect": options.effect = value(argument)
        case "--outputs":
            let pair = value(argument).split(separator: "-").compactMap { Int($0) }
            guard pair.count == 2, pair[0] >= 1, pair[1] == pair[0] + 1 else { fail("--outputs needs two neighboring outputs, e.g. 3-4.") }
            options.firstOutput = pair[0]
        case "--separate": options.separate = true
        case "--second": options.second = value(argument)
        case "--look": options.look = true
        case "--load": options.load = (value(argument) as NSString).expandingTildeInPath
        case "--save": options.save = (value(argument) as NSString).expandingTildeInPath
        case "--roto": options.roto = value(argument)
        case "--no-roto": options.roto = nil
        case "--check": options.check = true
        case "-h", "--help": print(ownHostUsage + "\n\nCommands while it runs:\n" + ownHostCommandHelp); exit(0)
        default:
            guard !argument.hasPrefix("-") else { fail("Unknown option \(argument).\n\n\(ownHostUsage)") }
            words.append(argument)
        }
    }
    guard !words.isEmpty else { fail(ownHostUsage) }
    options.name = words.joined(separator: " ")
    return options
}

// MARK: - The log

private let ownHostStart = DispatchTime.now().uptimeNanoseconds
private let ownHostLogLock = NSLock()

private func ownHostNow() -> TimeInterval {
    // Read first: a global is set when it is first used, which must not be after the time now.
    let start = ownHostStart
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
}

private func ownHostLog(_ text: String) {
    ownHostLogLock.lock()
    print(String(format: "%9.3f  ", ownHostNow()) + text)
    flushOutput()
    ownHostLogLock.unlock()
}

// MARK: - Audio counts

/// What the render callback counts. Plain numbers in fixed memory: the audio thread takes no lock
/// and allocates nothing, and a reader may see a count one cycle old.
private struct OwnHostRenderCounts {
    var cycles: UInt64 = 0
    /// Cycles whose rendering took longer than the cycle lasts.
    var late: UInt64 = 0
    /// Cycles that did not begin at the sample where the one before ended.
    var gaps: UInt64 = 0
    var longestTicks: UInt64 = 0
    var totalTicks: UInt64 = 0
    /// Cycles whose rendering took more than half of the time available.
    var overHalf: UInt64 = 0
    var frames: UInt32 = 0
    var began: UInt64 = 0
    var nextSample: Double = -1
    /// Ticks one sample lasts.
    var ticksPerSample: Double = 0
}

private let ownHostRenderNotify: AURenderCallback = { context, flags, time, _, frames, _ in
    let counts = context.assumingMemoryBound(to: OwnHostRenderCounts.self)
    if flags.pointee.contains(.unitRenderAction_PreRender) {
        counts.pointee.began = mach_absolute_time()
        let sample = time.pointee.mSampleTime
        if counts.pointee.nextSample >= 0, abs(sample - counts.pointee.nextSample) > 0.5 { counts.pointee.gaps += 1 }
        counts.pointee.nextSample = sample + Double(frames)
        counts.pointee.frames = frames
    } else if flags.pointee.contains(.unitRenderAction_PostRender) {
        let took = mach_absolute_time() - counts.pointee.began
        counts.pointee.cycles += 1
        counts.pointee.totalTicks += took
        if Double(took) * 2 > Double(frames) * counts.pointee.ticksPerSample { counts.pointee.overHalf += 1 }
        if took > counts.pointee.longestTicks { counts.pointee.longestTicks = took }
        if Double(took) > Double(frames) * counts.pointee.ticksPerSample { counts.pointee.late += 1 }
    }
    return noErr
}

private func ownHostMilliseconds(ticks: UInt64) -> Double {
    var base = mach_timebase_info_data_t()
    mach_timebase_info(&base)
    return Double(ticks) * Double(base.numer) / Double(base.denom) / 1e6
}

// MARK: - The audio device

private enum OwnHostDevice {
    static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func read<Value>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: Value) -> Value? {
        var address = address(selector), size = UInt32(MemoryLayout<Value>.size), value = initial
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        return status == noErr ? value : nil
    }

    static func name(_ device: AudioObjectID) -> String {
        var address = address(kAudioObjectPropertyName), size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var name: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr, let name else { return "(unnamed)" }
        return name.takeRetainedValue() as String
    }

    static func outputs() -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else { return [] }
        return devices.filter {
            var streams = Self.address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput), size: UInt32 = 0
            return AudioObjectGetPropertyDataSize($0, &streams, 0, nil, &size) == noErr && size > 0
        }
    }

    static func find(_ name: String?) -> AudioObjectID {
        guard let name else {
            guard let device = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0)), device != 0 else {
                fail("The Mac has no default output device.")
            }
            return device
        }
        let devices = outputs()
        let matches = devices.filter { Self.name($0).localizedCaseInsensitiveContains(name) }
        guard let device = matches.first(where: { Self.name($0).caseInsensitiveCompare(name) == .orderedSame }) ?? (matches.count == 1 ? matches[0] : nil) else {
            fail("No single output device matches \"\(name)\". The output devices are: " + devices.map(Self.name).joined(separator: ", "))
        }
        return device
    }
}

private func ownHostComponent(_ name: String, type: OSType, kind: String) -> AVAudioUnitComponent {
    let any = AudioComponentDescription(componentType: type, componentSubType: 0, componentManufacturer: 0, componentFlags: 0, componentFlagsMask: 0)
    let matches = AVAudioUnitComponentManager.shared().components(matching: any).filter { $0.name.localizedCaseInsensitiveContains(name) }
    guard let found = matches.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) ?? (matches.count == 1 ? matches[0] : nil) else {
        fail(matches.isEmpty ? "No \(kind) Audio Unit's name contains \"\(name)\"." : "More than one \(kind) matches: " + matches.map(\.name).joined(separator: ", "))
    }
    return found
}

// MARK: - MIDI in

/// Every wanted MIDI source, passed to the Audio Unit one channel message at a time, unchanged and
/// on CoreMIDI's thread. SysEx and clock are left out.
private final class OwnHostMIDI: @unchecked Sendable {
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private let only: String?
    private let excluded: String?
    private let send: AUScheduleMIDIEventBlock
    private let second: AUScheduleMIDIEventBlock?
    private var connected: Set<MIDIEndpointRef> = []
    /// Messages passed on, by status (8–E, less 8) × 16 + channel; then those for CC 74 by channel.
    private let counts = UnsafeMutablePointer<UInt64>.allocate(capacity: 8 * 16 + 16)

    init(only: String?, excluded: String?, send: @escaping AUScheduleMIDIEventBlock, second: AUScheduleMIDIEventBlock?) {
        self.second = second
        self.only = only
        self.excluded = excluded
        self.send = send
        counts.initialize(repeating: 0, count: 8 * 16 + 16)
    }

    func start() {
        let counts = counts, send = send, second = second
        var status = MIDIClientCreateWithBlock("sbdev host" as CFString, &client) { [weak self] note in
            guard note.pointee.messageID == .msgSetupChanged else { return }
            DispatchQueue.main.async { self?.connectSources() }
        }
        guard status == noErr else { fail("CoreMIDI gave no client (status \(status)).") }
        status = MIDIInputPortCreateWithProtocol(client, "sbdev host in" as CFString, ._1_0, &port) { list, _ in
            for packet in list.unsafeSequence() {
                let offset = MemoryLayout<MIDIEventPacket>.offset(of: \MIDIEventPacket.words) ?? 12
                let words = UnsafeRawPointer(packet).advanced(by: offset).assumingMemoryBound(to: UInt32.self)
                var index = 0
                let count = Int(packet.pointee.wordCount)
                while index < count {
                    let word = words[index]
                    let type = word >> 28
                    // Words in a message, by its type (the UMP format).
                    index += type <= 2 || type == 6 || type == 7 ? 1 : type == 3 || type == 4 || (8...10).contains(type) ? 2 : type == 11 || type == 12 ? 3 : 4
                    guard type == 2 else { continue }
                    let bytes = (UInt8(truncatingIfNeeded: word >> 16), UInt8(truncatingIfNeeded: word >> 8), UInt8(truncatingIfNeeded: word))
                    let kind = Int(bytes.0 >> 4), channel = Int(bytes.0 & 0x0F)
                    guard kind >= 8, kind <= 14 else { continue }
                    counts[(kind - 8) * 16 + channel] += 1
                    if kind == 0xB, bytes.1 == 74 { counts[8 * 16 + channel] += 1 }
                    withUnsafeBytes(of: bytes) { raw in
                        let start = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
                        send(AUEventSampleTimeImmediate, 0, kind == 0xC || kind == 0xD ? 2 : 3, start)
                        second?(AUEventSampleTimeImmediate, 0, kind == 0xC || kind == 0xD ? 2 : 3, start)
                    }
                }
            }
        }
        guard status == noErr else { fail("CoreMIDI gave no input port (status \(status)).") }
        connectSources()
        if connected.isEmpty { ownHostLog("MIDI: no source to play from\(only.map { " matches \"\($0)\"" } ?? "").") }
    }

    private static func name(_ endpoint: MIDIEndpointRef) -> String {
        var name: Unmanaged<CFString>?
        MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &name)
        return (name?.takeRetainedValue() as String?) ?? "(unnamed)"
    }

    private func connectSources() {
        let all = (0..<MIDIGetNumberOfSources()).map { MIDIGetSource($0) }
        connected.formIntersection(all)
        let exact = all.filter { source in only.map { Self.name(source).caseInsensitiveCompare($0) == .orderedSame } ?? false }
        for source in all where !connected.contains(source) {
            let name = Self.name(source)
            if let only {
                guard exact.isEmpty ? name.localizedCaseInsensitiveContains(only) : exact.contains(source) else { continue }
            } else if name.localizedCaseInsensitiveContains("Roto-Control") || excluded.map({ name.localizedCaseInsensitiveContains($0) }) ?? false {
                continue
            }
            let status = MIDIPortConnectSource(port, source, nil)
            if status == noErr { connected.insert(source) }
            ownHostLog("MIDI from \"\(name)\"" + (status == noErr ? "" : ": could not listen (status \(status))"))
        }
    }

    /// The messages passed on so far, by channel.
    func report() -> [String] {
        let kinds = ["note off", "note on", "poly pressure", "CC", "program", "pressure", "bend"]
        return (0..<16).compactMap { channel in
            var parts = kinds.indices.compactMap { kind -> String? in
                let count = counts[kind * 16 + channel]
                return count == 0 ? nil : "\(kinds[kind]) \(count)"
            }
            if counts[8 * 16 + channel] > 0 { parts.append("(CC 74: \(counts[8 * 16 + channel]))") }
            return parts.isEmpty ? nil : "channel \(channel + 1): " + parts.joined(separator: ", ")
        }
    }
}

// MARK: - The macros

/// The instrument's macros, as fractions of their range.
///
/// A value is set through the Audio Unit's schedule block: Pigments 7.0.1 has been observed to
/// take a value set that way (its text and its saved state follow), and to keep its old one when it
/// is set with `AUParameter.value` or `AudioUnitSetParameter` alone. A value is read with
/// `AudioUnitGetParameter`, since `AUParameter.value` has been observed to lag behind it.
private struct OwnHostMacros: @unchecked Sendable {
    let unit: AudioUnit
    let parameters: [AUParameter]
    let schedule: AUScheduleParameterBlock

    var values: [Double] {
        parameters.map { parameter in
            var value: AudioUnitParameterValue = 0
            AudioUnitGetParameter(unit, AudioUnitParameterID(parameter.address), kAudioUnitScope_Global, 0, &value)
            let span = parameter.maxValue - parameter.minValue
            return span > 0 ? Double((value - parameter.minValue) / span) : 0
        }
    }

    /// The names the plugin gives a host now, asked for each time: `AUParameter` keeps the first.
    var names: [String] {
        parameters.map { parameter in
            var info = AudioUnitParameterInfo(), size = UInt32(MemoryLayout<AudioUnitParameterInfo>.size)
            guard AudioUnitGetProperty(unit, kAudioUnitProperty_ParameterInfo, kAudioUnitScope_Global,
                                       AudioUnitParameterID(parameter.address), &info, &size) == noErr else { return parameter.displayName }
            guard info.flags.contains(.flag_HasCFNameString), let name = info.cfNameString else { return parameter.displayName }
            let text = name.takeUnretainedValue() as String
            if info.flags.contains(.flag_CFNameRelease) { name.release() }
            return text
        }
    }

    /// The plugin's own text for each value. The value is read here and passed in, since
    /// `AUParameter` has been observed to keep an old one after a preset change.
    var texts: [String] {
        parameters.map { parameter in
            var value: AudioUnitParameterValue = 0
            AudioUnitGetParameter(unit, AudioUnitParameterID(parameter.address), kAudioUnitScope_Global, 0, &value)
            return parameter.string(fromValue: &value)
        }
    }

    func set(_ macro: Int, to fraction: Double) {
        guard parameters.indices.contains(macro) else { return }
        let parameter = parameters[macro]
        schedule(AUEventSampleTimeImmediate, 0, parameter.address,
                 parameter.minValue + AUValue(fraction) * (parameter.maxValue - parameter.minValue))
    }
}

// MARK: - The Roto-Control

/// The Roto-Control and its driver. Everything runs on `queue`.
private final class OwnHostRoto: @unchecked Sendable {
    let queue = DispatchQueue(label: "sbdev host roto", qos: .userInteractive)
    private var driver: MacroPageDriver
    private var local = RelayLocalOwner()
    private var decoder = RotoInputDecoder()
    private var device: MIDIConnection?
    private let macros: OwnHostMacros
    private var timer: DispatchSourceTimer?
    private var turns = 0
    private var lastTurnLogged: TimeInterval = -1

    init(pluginName: String, macros: OwnHostMacros) {
        driver = MacroPageDriver(pluginName: pluginName, macroCount: macros.parameters.count)
        self.macros = macros
    }

    func start(port: String) {
        queue.sync {
            do {
                device = try MIDIConnection(clientName: "sbdev host roto", sourceName: port, destinationName: port) { [weak self] bytes in
                    self?.queue.async { self?.fromDevice(bytes) }
                }
            } catch {
                ownHostLog("Roto-Control: \(error) Going on without it.")
                return
            }
            ownHostLog("Roto-Control: \"\(device!.source.name)\"")
            send(local.handshake.start().map { .message($0) })
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    func close() { queue.sync { timer?.cancel(); device?.close(); device = nil } }

    private func tick() {
        guard driver.isInPluginMode else { return }
        send(driver.setValues(macros.values, texts: macros.texts, now: ownHostNow()).toDevice)
    }

    private func fromDevice(_ bytes: [UInt8]) {
        for input in decoder.feed(bytes) {
            let wasInPluginMode = driver.isInPluginMode
            // The values are read first, so that a mode change or CONTROL MAPPED shows them as they are.
            if case .message = input {
                _ = driver.setValues(macros.values, texts: macros.texts, now: ownHostNow())
            }
            let output = driver.fromDevice(input, now: ownHostNow())
            if wasInPluginMode != driver.isInPluginMode { ownHostLog("Roto-Control: now in \(driver.isInPluginMode ? "PLUGIN" : "MIX") mode") }
            if let turn = output.turned {
                macros.set(turn.macro, to: turn.value)
                turns += 1
                if ownHostNow() - lastTurnLogged > 0.5 { ownHostLog("Roto-Control: knob \(turn.macro + 1) turned") }
                lastTurnLogged = ownHostNow()
            }
            send(output.toDevice)
            if case .message(let message) = input {
                if case .controlMapped(let mapping) = message { ownHostLog("Roto-Control: asked for macro \(mapping.parameterIndex)") }
                if arturiaIsForLocalOwner(message, inPluginMode: driver.isInPluginMode) {
                    send(local.react(to: message).map { .message($0) })
                }
            }
        }
    }

    /// Shows a preset's name, if known, and labels, then calls `done` on this queue once they are sent.
    func show(name: String?, labels: [String?], done: @escaping @Sendable (_ names: [String], _ sent: Int) -> Void) {
        queue.async { [self] in
            let messages = driver.setPreset(name: name, labels: labels).toDevice
            send(messages)
            done(driver.names, messages.count)
        }
    }

    func report() -> String {
        queue.sync {
            "macros: " + zip(driver.names, macros.texts).map { "\"\($0)\" \($1)" }.joined(separator: ", ")
                + "; Roto-Control \(device == nil ? "not connected" : driver.isInPluginMode ? "in PLUGIN mode" : "not in PLUGIN mode"), \(turns) knob messages"
        }
    }

    private func send(_ messages: [ArturiaRotoDeviceMessage]) {
        guard let device else { return }
        for message in messages {
            do { try device.send(message.bytes) } catch { ownHostLog("Roto-Control: could not send: \(error)") }
            // The pause after a SysEx message that every sbdev command keeps.
            if message.bytes.first == 0xF0 { Thread.sleep(forTimeInterval: 0.005) }
        }
    }
}

// MARK: - The host

private final class OwnHost: NSObject, NSWindowDelegate, @unchecked Sendable {
    /// How long the instrument's notices of a new preset must have stopped before the state is read.
    static let quietSeconds = 0.1

    let options: OwnHostOptions
    let engine = AVAudioEngine()
    let counts = UnsafeMutablePointer<OwnHostRenderCounts>.allocate(capacity: 1)
    var device = AudioObjectID(0)
    let overloadQueue = DispatchQueue(label: "sbdev host overloads", qos: .userInteractive)
    /// Written only on `overloadQueue`; a reader may see it a moment late.
    let overloadCount = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    var overloads: Int { overloadCount.pointee }
    var overloadsLogged = 0
    var instrument: AVAudioUnit!
    var effect: AVAudioUnit?
    var second: AVAudioUnit?
    var processWatches: [DispatchSourceProcess] = []
    var lateLogged: UInt64 = 0
    var gapsLogged: UInt64 = 0
    var windows: [NSWindow] = []
    var midi: OwnHostMIDI!
    var roto: OwnHostRoto!
    var macros: OwnHostMacros!
    /// The first notice of a preset change not yet read, and the number of notices so far.
    var firstNotice: TimeInterval?
    var notices = 0
    var shownPreset: ArturiaPresetFile?
    /// For an instrument whose state holds no Arturia preset.
    var usesPluginNames = false
    var pluginNames: [String]?
    var lastValues: [AudioUnitParameterValue] = []
    var signalSource: DispatchSourceSignal?
    var activity: NSObjectProtocol?
    var reads: [Double] = []
    var checkPort: VirtualMIDIPort?
    var peak: Float = 0 // on the main queue
    var isQuitting = false

    init(options: OwnHostOptions) {
        self.options = options
        counts.initialize(to: OwnHostRenderCounts())
        overloadCount.initialize(to: 0)
    }

    // MARK: Starting

    func start() {
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Playing an instrument")
        let component = ownHostComponent(options.name, type: kAudioUnitType_MusicDevice, kind: "instrument")
        ownHostLog("Loading \(component.manufacturerName) \(component.name) \(component.versionString)")
        let hostsBefore = Self.hostProcesses()
        load(component, separate: options.separate) { unit in
            self.instrument = unit
            // macOS may load it in this process all the same; this is how it says so.
            let own = Self.hostProcesses().subtracting(hostsBefore).sorted()
            ownHostLog("Loaded in \(unit.auAudioUnit.isLoadedInProcess ? "this process" : "a separate process")"
                + (own.isEmpty ? "" : "; new process: " + own.joined(separator: ", ")))
            for pid in own.compactMap({ $0.split(separator: " ").first.flatMap { pid_t($0) } }) {
                let watch = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
                watch.setEventHandler { ownHostLog("PROCESS \(pid) ENDED, the one the instrument ran in") }
                watch.resume()
                self.processWatches.append(watch)
            }
            if self.options.look { return self.look(component.name) }
            if let name = self.options.second {
                let second = ownHostComponent(name, type: kAudioUnitType_MusicDevice, kind: "instrument")
                ownHostLog("Loading \(second.manufacturerName) \(second.name) \(second.versionString)")
                return self.load(second) { unit in
                    self.second = unit
                    self.run(component.name)
                }
            }
            guard let name = self.options.effect else { return self.run(component.name) }
            let effect = ownHostComponent(name, type: kAudioUnitType_Effect, kind: "effect")
            ownHostLog("Loading \(effect.manufacturerName) \(effect.name) \(effect.versionString)")
            self.load(effect) { unit in
                self.effect = unit
                self.run(component.name)
            }
        }
    }

    /// The processes macOS runs Audio Units in, as "pid name".
    private static func hostProcesses() -> Set<String> {
        let ps = Process(), pipe = Pipe()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "pid=,comm="]
        ps.standardOutput = pipe
        guard (try? ps.run()) != nil else { return [] }
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return Set(text.split(separator: "\n").compactMap { line in
            let words = line.split(separator: " ", maxSplits: 1)
            guard words.count == 2, words[1].contains("AUHosting") else { return nil }
            return "\(words[0]) \((String(words[1]) as NSString).lastPathComponent)"
        })
    }

    /// `--look`: yes or no about the preset and the macros; nothing from the state itself.
    private func look(_ name: String) {
        let preset = instrument.auAudioUnit.fullState.flatMap { ownHostPreset(inState: $0) }
        let names = (instrument.auAudioUnit.parameterTree?.allParameters ?? []).map(\.displayName)
        let macros = names.filter { $0.lowercased().hasPrefix("macro") }
        func answer(_ yes: Bool) -> String { yes ? "yes" : "no" }
        ownHostLog("look: \(name) | preset read: \(answer(preset != nil)) | has a name: \(answer(!(preset?.name ?? "").isEmpty))"
            + " | macro labels: \(preset?.macroLabels.filter { !($0 ?? "").isEmpty }.count ?? 0) of \(preset?.macroLabels.count ?? 0)"
            + " | parameters: \(names.count), macros: \(macros.isEmpty ? "none so named" : macros.prefix(8).joined(separator: ", "))")
        _exit(0)
    }

    private func load(_ component: AVAudioUnitComponent, separate: Bool = false, then: @escaping (AVAudioUnit) -> Void) {
        AVAudioUnit.instantiate(with: component.audioComponentDescription, options: separate ? .loadOutOfProcess : []) { unit, error in
            DispatchQueue.main.async {
                guard let unit else { fail("Could not load \(component.name): \(error?.localizedDescription ?? "no error given").") }
                then(unit)
            }
        }
    }

    private func run(_ name: String) {
        let unit = instrument.auAudioUnit
        startAudio()
        let all = unit.parameterTree?.allParameters ?? []
        var macros = (1...8).compactMap { number in all.first { $0.displayName == "Macro \(number)" } }
        if macros.count < 8 { macros = Array(macros.prefix(4)) }
        // After the macros are found: a restored preset has been observed to give them names of its own.
        if let path = options.load { restore(path) }
        ownHostLog("\(all.count) parameters; macros found: \(macros.count)")
        guard macros.count >= 4 else { fail("This instrument has no parameters named \"Macro 1\" to \"Macro 4\".") }
        // Pigments 7.0.1 has been observed to send this notice at each preset change made in its window,
        // and to report none, or one, of the parameters the change moved.
        AudioUnitAddPropertyListener(instrument.audioUnit, kAudioUnitProperty_PresentPreset, { context, _, _, _, _ in
            let now = ownHostNow()
            let host = Unmanaged<OwnHost>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { host.presetChanged(at: now) }
        }, Unmanaged.passUnretained(self).toOpaque())
        // The instrument's own process ended.
        NotificationCenter.default.addObserver(forName: NSNotification.Name(kAudioComponentInstanceInvalidationNotification as String), object: nil, queue: nil) { _ in
            ownHostLog("THE INSTRUMENT'S PROCESS ENDED (macOS's notice)")
        }
        self.macros = OwnHostMacros(unit: instrument.audioUnit, parameters: macros, schedule: unit.scheduleParameterBlock)
        roto = OwnHostRoto(pluginName: name, macros: self.macros)
        if let port = options.roto { roto.start(port: port) }
        guard let send = unit.scheduleMIDIEventBlock else { fail("The Audio Unit takes no MIDI.") }
        if options.check {
            do { checkPort = try VirtualMIDIPort(clientName: "sbdev host check", name: "sbdev host check") { _ in } } catch { fail("\(error)") }
        }
        midi = OwnHostMIDI(only: options.check ? "sbdev host check" : options.midi, excluded: options.roto, send: send, second: second?.auAudioUnit.scheduleMIDIEventBlock)
        midi.start()
        showWindow(of: unit, title: name)
        if let effect { showWindow(of: effect.auAudioUnit, title: effect.name) }
        if let second { showWindow(of: second.auAudioUnit, title: second.name) }
        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in
            let overloads = self.overloads
            if overloads > self.overloadsLogged {
                ownHostLog("AUDIO OVERLOAD: \(overloads - self.overloadsLogged) new, \(overloads) in all")
                self.overloadsLogged = overloads
            }
            let now = self.counts.pointee
            if now.late > self.lateLogged || now.gaps > self.gapsLogged {
                ownHostLog("AUDIO: \(now.late - self.lateLogged) new late cycles, \(now.gaps - self.gapsLogged) new gaps")
                (self.lateLogged, self.gapsLogged) = (now.late, now.gaps)
            }
        }
        // Common modes, so that it runs while a control in the window is held too.
        RunLoop.main.add(timer, forMode: .common)
        readPreset(after: nil)
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in self.watchPlugin() }
        signal(SIGINT, SIG_IGN)
        // Control-C also ends a `tee` the log goes through; the state must still be saved.
        signal(SIGPIPE, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        source.setEventHandler { self.quit() }
        source.resume()
        signalSource = source
        readCommands()
        if options.check { runCheck() } else { ownHostLog("Ready. Type `help` for commands, `quit` to stop.") }
    }

    // MARK: Audio

    private func startAudio() {
        device = OwnHostDevice.find(options.device)
        guard let output = engine.outputNode.audioUnit else { fail("The audio engine has no output unit.") }
        var status = AudioUnitSetProperty(output, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, UInt32(MemoryLayout<AudioObjectID>.size))
        guard status == noErr else { fail("Could not use \(OwnHostDevice.name(device)) (status \(status)).") }
        var address = OwnHostDevice.address(kAudioDevicePropertyBufferFrameSize), frames = options.buffer
        status = AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &frames)
        if status != noErr { ownHostLog("Audio: the device refused a buffer of \(frames) (status \(status))") }
        guard let rate = OwnHostDevice.read(device, kAudioDevicePropertyNominalSampleRate, Float64(0)), rate > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { fail("Could not read the device's sample rate.") }

        engine.attach(instrument)
        var last: AVAudioNode = instrument
        if let effect {
            engine.attach(effect)
            engine.connect(instrument, to: effect, format: format)
            last = effect
        }
        engine.connect(last, to: engine.mainMixerNode, format: format)
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: format)
        if let second {
            engine.attach(second)
            engine.connect(second, to: engine.mainMixerNode, format: format)
        }
        if options.firstOutput > 1 { choosePair(output) }
        if options.check {
            engine.mainMixerNode.outputVolume = 0
            last.installTap(onBus: 0, bufferSize: 4096, format: nil) { buffer, _ in
                var peak: Float = 0
                for channel in 0..<Int(buffer.format.channelCount) {
                    for frame in 0..<Int(buffer.frameLength) { peak = max(peak, abs(buffer.floatChannelData?[channel][frame] ?? 0)) }
                }
                DispatchQueue.main.async { self.peak = max(self.peak, peak) }
            }
        }
        counts.pointee.ticksPerSample = 1e6 / ownHostMilliseconds(ticks: 1_000_000) * 1000 / rate
        AudioUnitAddRenderNotify(output, ownHostRenderNotify, counts)
        var overload = OwnHostDevice.address(kAudioDeviceProcessorOverload)
        // Core Audio's audio thread waits for this block to return (seen in a sample of the running
        // program), so it only counts, on a queue of its own. Run on the main queue, one overload
        // at a preset change caused the next, and the sound stopped (docs/OWN-HOST-PROTOTYPE.md, run 1).
        let count = overloadCount
        AudioObjectAddPropertyListenerBlock(device, &overload, overloadQueue) { _, _ in count.pointee += 1 }
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { _ in
            ownHostLog("Audio: the device's settings changed; starting again")
            self.counts.pointee.nextSample = -1
            do { try self.engine.start() } catch { ownHostLog("Audio: could not start again: \(error.localizedDescription)") }
        }
        do { try engine.start() } catch { fail("Could not start the audio: \(error.localizedDescription)") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let rate = OwnHostDevice.read(self.device, kAudioDevicePropertyNominalSampleRate, Float64(0)) ?? 0
            let frames = OwnHostDevice.read(self.device, kAudioDevicePropertyBufferFrameSize, UInt32(0)) ?? 0
            ownHostLog("Audio: \"\(OwnHostDevice.name(self.device))\", \(Int(rate)) Hz, buffer \(frames) samples; each cycle renders \(self.counts.pointee.frames)")
        }
    }

    /// Sends the mix to the chosen pair of the device's outputs, and nothing to the others.
    private func choosePair(_ output: AudioUnit) {
        var streams = OwnHostDevice.address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &size) == noErr, size > 0 else { fail("Could not count the device's outputs.") }
        let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { memory.deallocate() }
        guard AudioObjectGetPropertyData(device, &streams, 0, nil, &size, memory) == noErr else { fail("Could not count the device's outputs.") }
        let channels = UnsafeMutableAudioBufferListPointer(memory.assumingMemoryBound(to: AudioBufferList.self)).reduce(0) { $0 + Int($1.mNumberChannels) }
        guard options.firstOutput < channels else { fail("The device has \(channels) outputs.") }
        var map = [Int32](repeating: -1, count: channels)
        map[options.firstOutput - 1] = 0
        map[options.firstOutput] = 1
        let status = AudioUnitSetProperty(output, kAudioOutputUnitProperty_ChannelMap, kAudioUnitScope_Global, 0, &map, UInt32(channels * 4))
        guard status == noErr else { fail("Could not choose the outputs (status \(status)).") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            var back = [Int32](repeating: -9, count: channels), size = UInt32(channels * 4)
            let status = AudioUnitGetProperty(output, kAudioOutputUnitProperty_ChannelMap, kAudioUnitScope_Global, 0, &back, &size)
            ownHostLog("Audio: outputs \(back.indices.filter { back[$0] >= 0 }.map { String($0 + 1) }.joined(separator: "-")) of \(channels)" + (status == noErr ? "" : " (status \(status))"))
        }
    }

    private func audioReport() -> String {
        let now = counts.pointee
        return String(format: "audio: %d overloads, %llu late cycles, %llu gaps, in %llu cycles; the average took %.3f ms, %llu took over half the time, the longest took %.3f ms of %.3f ms", overloads, now.late, now.gaps,
                      now.cycles, ownHostMilliseconds(ticks: now.totalTicks / max(now.cycles, 1)), now.overHalf, ownHostMilliseconds(ticks: now.longestTicks), ownHostMilliseconds(ticks: UInt64(Double(now.frames) * now.ticksPerSample)))
    }

    // MARK: The window

    private func showWindow(of unit: AUAudioUnit, title: String) {
        unit.requestViewController { controller in
            DispatchQueue.main.async {
                guard let controller else { ownHostLog("\(title) gave no window."); return }
                let window = NSWindow(contentViewController: controller)
                window.title = title
                window.isReleasedWhenClosed = false
                window.delegate = self
                window.makeKeyAndOrderFront(nil)
                if !self.options.check { NSApplication.shared.activate(ignoringOtherApps: true) }
                self.windows.append(window)
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        // The instrument's window closes the program; an effect's or a second instrument's only itself.
        if let window = notification.object as? NSWindow, window.title != effect?.name, window.title != second?.name { quit() }
    }

    // MARK: The state

    /// The instrument says its preset has changed: reads it once the notices stop, and looks again
    /// 1 s later in case the state had not followed yet.
    func presetChanged(at time: TimeInterval) {
        notices += 1
        let notice = notices
        if firstNotice == nil { firstNotice = time }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.quietSeconds) {
            guard notice == self.notices else { return }
            let first = self.firstNotice
            self.firstNotice = nil
            self.readPreset(after: first)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard notice == self.notices, let state = self.instrument.auAudioUnit.fullState, let preset = ownHostPreset(inState: state),
                  preset.name != self.shownPreset?.name || preset.macroLabels != self.shownPreset?.macroLabels else { return }
            ownHostLog("State: it had not followed the notice yet; reading it again")
            self.readPreset(after: time)
        }
    }

    /// Reads the preset's name and labels, shows them, and logs how long it took and what the
    /// audio did meanwhile. Overloads are reported a moment late, so they are counted 0.5 s on.
    func readPreset(after notice: TimeInterval?) {
        let overloadsBefore = overloads, before = counts.pointee
        let began = ownHostNow()
        let state = instrument.auAudioUnit.fullState
        let ended = ownHostNow()
        let milliseconds = (ended - began) * 1000
        reads.append(milliseconds)
        let cause = notice == nil ? "asked" : "new preset"
        guard let state else { return ownHostLog("State: none given (\(cause))") }
        guard let preset = ownHostPreset(inState: state) else {
            // Only the keys and their sizes: what another maker's state holds is not looked into.
            let keys = state.keys.sorted().map { key in "\(key) \((state[key] as? Data).map { "\($0.count) bytes" } ?? "(\(type(of: state[key]!)))")" }
            ownHostLog("State: read in \(String(format: "%.1f", milliseconds)) ms (\(cause)), no Arturia preset; its keys: " + keys.joined(separator: ", "))
            usesPluginNames = true
            return showPluginNames()
        }
        shownPreset = preset
        roto.show(name: preset.name, labels: preset.macroLabels) { names, sent in
            let now = ownHostNow()
            var text = "State: \"\(preset.name)\", knobs \(names.joined(separator: " | ")) (\(cause)); read in \(String(format: "%.1f", milliseconds)) ms, \(sent) messages sent"
            if let notice { text += String(format: "; shown %.3f s after the notice", now - notice) }
            ownHostLog(text)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let after = self.counts.pointee
            if self.overloads > overloadsBefore || after.late > before.late || after.gaps > before.gaps {
                ownHostLog("State: within 0.5 s of that read, \(self.overloads - overloadsBefore) overloads, \(after.late - before.late) late cycles, \(after.gaps - before.gaps) gaps")
            }
        }
    }

    /// For an instrument whose state holds no Arturia preset: the names it gives a host, shown when
    /// they change.
    private func showPluginNames() {
        let names = macros.names
        guard names != pluginNames else { return }
        ownHostLog("Names from the plugin: \(names.joined(separator: " | "))" + (pluginNames == nil ? "" : " (changed)"))
        pluginNames = names
        roto.show(name: nil, labels: names) { _, _ in }
    }

    /// Twice a second for such an instrument: its names, and whether many parameters moved at
    /// once, which marks a preset change even if the instrument gives no notice of one.
    private func watchPlugin() {
        guard usesPluginNames else { return }
        showPluginNames()
        let values = (instrument.auAudioUnit.parameterTree?.allParameters ?? []).map { parameter in
            var value: AudioUnitParameterValue = 0
            AudioUnitGetParameter(instrument.audioUnit, AudioUnitParameterID(parameter.address), kAudioUnitScope_Global, 0, &value)
            return value
        }
        let moved = zip(values, lastValues).filter { $0 != $1 }.count
        lastValues = values
        if moved >= 10 {
            ownHostLog("\(moved) parameters changed within 0.5 s; preset notices so far: \(notices)")
            readPreset(after: nil)
        }
    }

    /// Whether each text appears, readable, anywhere in the state; only yes or no is logged.
    private func find(_ texts: [String]) {
        guard let state = instrument.auAudioUnit.fullState else { return ownHostLog("find: no state given") }
        var parts: [Data] = []
        func collect(_ value: Any) {
            switch value {
            case let data as Data: parts.append(data)
            case let text as String: parts.append(Data(text.utf8))
            case let inner as [String: Any]: inner.values.forEach(collect)
            default: break
            }
        }
        collect(state)
        let encodings: [String.Encoding] = [.utf8, .utf16LittleEndian]
        for text in texts where !text.isEmpty {
            let forms = [text, text.uppercased(), text.lowercased(), text.capitalized].flatMap { form in encodings.compactMap { form.data(using: $0) } }
            let found = parts.contains { part in forms.contains { part.range(of: $0) != nil } }
            ownHostLog("find: \"\(text)\" readable in the state: \(found ? "yes" : "no")")
        }
    }

    private func restore(_ path: String) {
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            guard let state = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { fail("\(path) holds no saved state.") }
            instrument.auAudioUnit.fullState = state
            ownHostLog("Restored \(path) (\(data.count) bytes)")
        } catch {
            fail("Could not read \(path): \(error.localizedDescription)")
        }
    }

    @discardableResult
    private func save(_ path: String) -> Bool {
        do {
            guard let state = instrument.auAudioUnit.fullState else { ownHostLog("Not saved: the instrument gave no state."); return false }
            let data = try PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
            ownHostLog("Saved \(path) (\(data.count) bytes)")
            return true
        } catch {
            ownHostLog("Could not save \(path): \(error.localizedDescription)")
            return false
        }
    }

    // MARK: Commands

    private func readCommands() {
        Thread.detachNewThread {
            while let line = readLine() { DispatchQueue.main.async { self.run(command: line) } }
        }
    }

    private func run(command line: String) {
        let words = line.split(separator: " ").map(String.init)
        switch words.first?.lowercased() {
        case nil: break
        case "quit", "exit", "q": quit()
        case "help", "?": print(ownHostCommandHelp); flushOutput()
        case "status": report()
        case "read": readPreset(after: nil)
        case "find": find(words.dropFirst().joined(separator: " ").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        case "load": restore((words.dropFirst().joined(separator: " ") as NSString).expandingTildeInPath)
        case "mark": ownHostLog("mark  " + words.dropFirst().joined(separator: " "))
        default: ownHostLog("Unknown command. Type `help`.")
        }
    }

    private func report() {
        ownHostLog(audioReport())
        let channels = midi.report()
        ownHostLog("MIDI passed on: " + (channels.isEmpty ? "none" : "\n             " + channels.joined(separator: "\n             ")))
        ownHostLog(roto.report())
        ownHostLog("preset notices from the instrument: \(notices)")
        let sorted = reads.sorted()
        if let longest = sorted.last {
            ownHostLog(String(format: "state reads: %d, median %.1f ms, longest %.1f ms", sorted.count, sorted[sorted.count / 2], longest))
        }
    }

    func quit() {
        guard !isQuitting else { return }
        isQuitting = true
        report()
        let saved = options.save.map(save) ?? true
        roto.close()
        engine.stop()
        flushOutput()
        // Not `exit`, which has been observed to abort in clean-up while the instrument is still loaded.
        _exit(saved ? 0 : 1)
    }

    // MARK: --check

    /// Plays two notes on two channels with bend, pressure, and CC 74, and reports the loudest sample.
    private func runCheck() {
        func send(_ bytes: [UInt8]) { do { try checkPort?.send(bytes) } catch { ownHostLog("check: \(error)") } }
        func after(_ seconds: Double, _ work: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work) }
        after(2) {
            ownHostLog("check: loudest sample before any note \(self.peak)")
            self.peak = 0
            for channel in UInt8(1)...2 {
                send([0xE0 | channel, 0, 0x40]); send([0xB0 | channel, 74, 64]); send([0xD0 | channel, 40])
                send([0x90 | channel, 48 + 7 * channel, 90])
            }
        }
        after(4) {
            for channel in UInt8(1)...2 { send([0x80 | channel, 48 + 7 * channel, 0]) }
            ownHostLog("check: loudest sample while notes were held \(self.peak)")
            for _ in 0..<10 { self.readPreset(after: nil) }
        }
        after(5) {
            func look(_ when: String) {
                let saved = self.instrument.auAudioUnit.fullState.flatMap { ownHostPreset(inState: $0) }?.macroValues[0] ?? -1
                ownHostLog("check: Macro 1 \(when): value \(self.macros.values[0]), text \"\(self.macros.texts[0])\", in the state \(saved)")
            }
            look("before setting it")
            self.macros.set(0, to: 0.625)
            after(0.2) { look("0.2 s after setting it to 0.625") }
        }
        // The arrow for the next preset at the top of Pigments 7.0.1's window, in its default size.
        for time in [6.0, 7.5, 9.0] {
            after(time) {
                guard self.shownPreset != nil, let window = self.windows.first, let content = window.contentView else { return }
                let point = NSPoint(x: 778, y: content.frame.height - 23)
                func click(_ type: NSEvent.EventType) -> NSEvent? {
                    NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
                }
                guard let view = content.hitTest(point), let move = click(.mouseMoved), let down = click(.leftMouseDown), let up = click(.leftMouseUp) else { return }
                ownHostLog("check: clicking the next preset")
                send([0x91, 55, 90])
                view.mouseMoved(with: move)
                after(0.05) { view.mouseDown(with: down) }
                after(0.1) { view.mouseUp(with: up) }
                after(1.2) { send([0x81, 55, 0]) }
            }
        }
        after(10.5) { self.quit() }
    }
}

func ownHost(_ arguments: ArraySlice<String>) -> Never {
    let host = OwnHost(options: parseOwnHostOptions(arguments))
    let application = NSApplication.shared
    application.setActivationPolicy(.regular)
    host.start()
    application.run()
    _ = host
    exit(0)
}
#else
func ownHost(_ arguments: ArraySlice<String>) -> Never {
    if arguments.contains("-h") || arguments.contains("--help") { print(ownHostUsage); exit(0) }
    fail("sbdev host needs macOS.")
}
#endif
