#if os(macOS)
import AVFoundation
import Foundation

/// A loaded instrument's macros, as fractions of their range, read on a queue of their own.
///
/// How they are read and set rests on what Pigments 7.0.1 has been observed to do
/// (docs/INSTRUMENT-HOST.md): it takes a value sent through the schedule block and keeps its old one
/// when `AUParameter.value` alone is set; and `AudioUnitGetParameter` follows a preset change, where
/// `AUParameter.value` and `AUParameter`'s names keep what they first had.
final class HostedMacros: @unchecked Sendable {
    private let unit: AudioUnit
    private let parameters: [AUParameter]
    private let schedule: AUScheduleParameterBlock
    private let queue = DispatchQueue(label: "Performance Bridge macros", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private let lock = NSLock()
    private var isClosed = false
    private var isFast = false
    private var ticks = 0
    private var lastNames: [String]?
    /// The values and texts last read, so that a text is asked for again only when it may have changed.
    private var lastValues: [Double] = [], lastTexts: [String] = []
    private var readings: MacroReadings

    /// How many macros there are.
    var count: Int { parameters.count }

    init(unit: AudioUnit, parameters: [AUParameter], schedule: @escaping AUScheduleParameterBlock) {
        self.unit = unit
        self.parameters = parameters
        self.schedule = schedule
        readings = MacroReadings(count: parameters.count)
    }

    /// Starts reading: values and texts every 20 ms while `setFast(true)`, and otherwise four times a
    /// second; the plugin's names twice a second, reported when they change. Both closures are
    /// called on the macros' own queue.
    func start(onValues: @escaping @Sendable ([Double], [String]) -> Void, onNames: @escaping @Sendable ([String]) -> Void) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.ticks += 1
            if self.fast || self.ticks % 12 == 1, let read = self.read(), !self.closed { onValues(read.values, read.texts) }
            if self.ticks % 25 == 1, let names = self.names(), names != self.lastNames {
                self.lastNames = names
                onNames(names)
            }
        }
        timer.resume()
        self.timer = timer
    }

    private var fast: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isFast
    }

    private var closed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isClosed
    }

    /// Whether the values are on the Roto-Control's knobs now and must follow at once.
    func setFast(_ on: Bool) {
        lock.lock()
        isFast = on
        lock.unlock()
    }

    /// Sets a macro; from any thread. Does nothing once closed.
    func set(_ macro: Int, to fraction: Double) {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed, parameters.indices.contains(macro) else { return }
        let parameter = parameters[macro]
        readings.didSet(macro, to: fraction)
        schedule(AUEventSampleTimeImmediate, 0, parameter.address,
                 parameter.minValue + AUValue(fraction) * (parameter.maxValue - parameter.minValue))
    }

    /// Stops reading and setting. Neither touches the instrument once this has returned.
    func close() {
        abandon()
        queue.sync {}
    }

    /// Stops without waiting, for an instrument that doesn't answer.
    func abandon() {
        lock.lock()
        isClosed = true
        lock.unlock()
        timer?.cancel()
        timer = nil
    }

    /// The values, as `MacroReadings` takes them, and the plugin's own texts for them, or `nil` if the instrument doesn't answer.
    private func read() -> (values: [Double], texts: [String])? {
        var values: [Double] = [], texts: [String] = []
        // Now and then all the texts, since a new preset may show the same value differently.
        let asksAll = ticks % 25 == 1 || lastTexts.count != parameters.count
        for (macro, parameter) in parameters.enumerated() {
            var value: AudioUnitParameterValue = 0
            guard AudioUnitGetParameter(unit, AudioUnitParameterID(parameter.address), kAudioUnitScope_Global, 0, &value) == noErr else { return nil }
            let span = parameter.maxValue - parameter.minValue
            // A plugin may give a value or a range that isn't a number.
            let share = Double((value - parameter.minValue) / span)
            let reported = span > 0 && share.isFinite ? min(max(share, 0), 1) : 0
            lock.lock()
            let fraction = readings.value(macro, reported: reported)
            lock.unlock()
            if fraction != reported { value = parameter.minValue + AUValue(fraction) * span }
            values.append(fraction)
            texts.append(asksAll || fraction != lastValues[macro] ? parameter.string(fromValue: &value) : lastTexts[macro])
        }
        (lastValues, lastTexts) = (values, texts)
        return (values, texts)
    }

    /// The names the plugin gives a host now.
    private func names() -> [String]? {
        var names: [String] = []
        for parameter in parameters {
            var info = AudioUnitParameterInfo(), size = UInt32(MemoryLayout<AudioUnitParameterInfo>.size)
            guard AudioUnitGetProperty(unit, kAudioUnitProperty_ParameterInfo, kAudioUnitScope_Global,
                                       AudioUnitParameterID(parameter.address), &info, &size) == noErr else { return nil }
            guard info.flags.contains(.flag_HasCFNameString), let name = info.cfNameString else {
                names.append(parameter.displayName)
                continue
            }
            names.append(name.takeUnretainedValue() as String)
            if info.flags.contains(.flag_CFNameRelease) { name.release() }
        }
        return names
    }
}
#endif
