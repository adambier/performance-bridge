#if os(macOS)
import AVFoundation
import Foundation

/// The parameters of a loaded instrument that are on the knobs (its macros and the controls the user has
/// assigned), as fractions of their range, read on a queue of their own.
///
/// How they are read and set rests on what Pigments 7.0.1 has been observed to do
/// (docs/INSTRUMENT-HOST.md): it takes a value sent through the schedule block and keeps its old one
/// when `AUParameter.value` alone is set; and `AudioUnitGetParameter` follows a preset change, where
/// `AUParameter.value` and `AUParameter`'s names keep what they first had.
///
/// A version 3 Audio Unit is read and set through `AUParameter` alone: Model D 1.6.0 has been observed to
/// refuse its parameters' addresses in `AudioUnitGetParameter` (error -10878).
final class HostedKnobs: @unchecked Sendable {
    /// Held here, so that it stays until the last question to it is over.
    private let host: AVAudioUnit
    private let unit: AudioUnit
    private let macros: [AUParameter]
    /// The macros of a preset with two parts, and all that part 2 has, for an instrument with parts (Analog Lab V).
    private let parts: (both: [AUParameter], second: [AUParameter])?
    /// Whether the preset used part 2 when last read; only on the knobs' own queue.
    private var usesPart2 = false
    /// What the app has set since the instrument was loaded, under the lock: such a value says nothing of the preset.
    private var setByApp: Set<AUParameterAddress> = []
    private let schedule: AUScheduleParameterBlock
    private let isVersion3: Bool
    private let queue = DispatchQueue(label: "Performance Bridge knobs", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private let lock = NSLock()
    private var isClosed = false
    /// When the question that the plugin is being asked now began, under a lock of its own: the other one is also held while the
    /// plugin is given a value, and the main thread looks at this all the time.
    private var askedAt: Double?
    private let askedLock = NSLock()
    private var isFast = false
    private var ticks = 0
    private var lastNames: Names?
    /// The values and texts last read, so that a text is asked for again only when it may have changed, with
    /// the revision they belong to and the tick at which every text was last asked for.
    private var lastValues: [Double] = [], lastTexts: [String] = [], lastRevision: Int?, lastAllTexts = 0
    /// What each knob controls, `nil` for nothing, with its readings; both under the lock.
    private var parameters: [AUParameter?] = []
    private var readings = MacroReadings(count: 0)
    private var revision = 0

    /// The names the plugin gives a host now.
    struct Names: Equatable, Sendable {
        /// Whether these are the macros of a preset with two parts.
        var areOfBothParts = false
        /// Every macro's, also of one whose knob has something else.
        var macros: [String]
        /// The assigned controls', by number.
        var controls: [UInt64: String]
    }

    init(unit: AVAudioUnit, macros: [AUParameter], parts: (both: [AUParameter], second: [AUParameter])? = nil,
         isVersion3: Bool, schedule: @escaping AUScheduleParameterBlock) {
        (host, self.unit) = (unit, unit.audioUnit)
        self.isVersion3 = isVersion3
        self.macros = macros
        self.parts = parts
        self.schedule = schedule
    }

    /// Takes what each knob controls, `nil` for nothing, as of `revision` (`KnobLayout.revision`). A changed
    /// list needs a new revision: `read()` goes by it to tell whether its last values still belong to the knobs.
    func setParameters(_ new: [AUParameter?], revision: Int) {
        lock.lock()
        defer { lock.unlock() }
        readings = readings.rearranged(new.map { parameter in
            parameter.flatMap { wanted in parameters.firstIndex { $0?.address == wanted.address } }
        })
        parameters = new
        self.revision = revision
    }

    /// Starts reading: values and texts every 20 ms while `setFast(true)`, and otherwise four times a
    /// second; the plugin's names twice a second, reported when they change. Whether part 2 is in use is read
    /// ten times a second, so that few turns reach the macros of the preset before. Both closures are called
    /// on the knobs' own queue. The values come with the revision they belong to.
    func start(onValues: @escaping @Sendable ([Double], [String], Int) -> Void, onNames: @escaping @Sendable (Names) -> Void) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.setAsked(InstrumentPlayer.now())
            defer { self.setAsked(nil) }
            self.ticks += 1
            if self.fast || self.ticks % 12 == 1, let read = self.read(), !self.closed { onValues(read.values, read.texts, read.revision) }
            let hasOtherParts = self.ticks % 5 == 1 && self.readParts()
            if hasOtherParts || self.ticks % 25 == 1, let names = self.names(), names != self.lastNames {
                self.lastNames = names
                onNames(names)
            }
        }
        timer.resume()
        self.timer = timer
    }

    private func setAsked(_ time: Double?) {
        askedLock.lock()
        askedAt = time
        askedLock.unlock()
    }

    /// For how long the plugin hasn't answered a question about its parameters, in seconds.
    func silence(now: Double) -> Double {
        askedLock.lock()
        defer { askedLock.unlock() }
        return askedAt.map { now - $0 } ?? 0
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

    /// Sets what a knob controls, and returns its number; from any thread. Does nothing once closed, for a
    /// knob that controls nothing, for a turn made with another revision, or where the plugin gives no usable range.
    @discardableResult
    func set(_ knob: Int, to fraction: Double, revision: Int? = nil) -> UInt64? {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed, revision ?? self.revision == self.revision,
              parameters.indices.contains(knob), let parameter = parameters[knob] else { return nil }
        // As when reading: a plugin may give a range that isn't a number, or none.
        let span = parameter.maxValue - parameter.minValue
        guard fraction.isFinite, span.isFinite, span > 0 else { return nil }
        let share = min(max(fraction, 0), 1), value = parameter.minValue + AUValue(share) * span
        readings.didSet(knob, to: share)
        setByApp.insert(parameter.address)
        if isVersion3 {
            // Not here: setting through `AUParameter` has been observed to wait for a process that is stopped
            // (docs/INSTRUMENT-HOST.md, section 3), and this is the main thread, with the lock.
            let box = ParameterBox(parameter: parameter)
            queue.async { [weak self] in
                guard let self, !self.closed else { return }
                self.setAsked(InstrumentPlayer.now())
                box.parameter.value = value
                self.setAsked(nil)
            }
        } else {
            schedule(AUEventSampleTimeImmediate, 0, parameter.address, value)
        }
        return parameter.address
    }

    private struct ParameterBox: @unchecked Sendable { let parameter: AUParameter }

    /// Reads the value of a parameter that may not be on a knob, as a fraction of its range (0 if it can't be
    /// read), and the name the plugin gives it now, and hands them over, all on the knobs' own queue: an
    /// instrument that is stuck may not answer.
    func readFractionAndName(of parameter: AUParameter, then: @escaping @Sendable (Double, String) -> Void) {
        let box = ParameterBox(parameter: parameter)
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            self.setAsked(InstrumentPlayer.now())
            defer { self.setAsked(nil) }
            let parameter = box.parameter
            let name = self.names(of: [parameter])?.first ?? ""
            guard let value = self.value(of: parameter) else { return then(0, name) }
            let span = parameter.maxValue - parameter.minValue, share = Double((value - parameter.minValue) / span)
            then(span > 0 && share.isFinite ? min(max(share, 0), 1) : 0, name)
        }
    }

    /// A parameter's value as the plugin gives it now, or `nil` if it gives none.
    private func value(of parameter: AUParameter) -> AUValue? {
        if isVersion3 { return parameter.value }
        // A number too long for a version 2 instrument is none of its own.
        guard let id = AudioUnitParameterID(exactly: parameter.address) else { return nil }
        var value: AUValue = 0
        return AudioUnitGetParameter(unit, id, kAudioUnitScope_Global, 0, &value) == noErr ? value : nil
    }

    /// Asks for an answer after all questions before, and returns what waits for it until a certain time and says whether it came.
    func ask() -> (DispatchTime) -> Bool {
        let done = DispatchSemaphore(value: 0)
        queue.async { done.signal() }
        return { done.wait(timeout: $0) == .success }
    }

    /// Stops reading and setting. A question that the instrument is being asked now may go on: nothing waits for it, since the
    /// instrument may be stuck, and the instrument stays until it is over.
    func close() {
        lock.lock()
        isClosed = true
        lock.unlock()
        timer?.cancel()
        timer = nil
        // The plugin itself is let go on the main thread, as it was made there.
        queue.async { [self] in DispatchQueue.main.async { withExtendedLifetime(self) {} } }
    }

    /// The values, as `MacroReadings` takes them, and the plugin's own texts for them, or `nil` if the instrument doesn't answer.
    /// A knob that controls nothing reads 0.
    private func read() -> (values: [Double], texts: [String], revision: Int)? {
        lock.lock()
        let (parameters, revision) = (self.parameters, self.revision)
        lock.unlock()
        var values: [Double] = [], texts: [String] = []
        // Twice a second all the texts, since a new preset may show the same value differently.
        let asksAll = revision != lastRevision || ticks - lastAllTexts >= 24
        for (knob, parameter) in parameters.enumerated() {
            guard let parameter else {
                values.append(0)
                texts.append("")
                continue
            }
            guard var value = self.value(of: parameter) else { return nil }
            let span = parameter.maxValue - parameter.minValue
            // A plugin may give a value or a range that isn't a number.
            let share = Double((value - parameter.minValue) / span)
            let reported = span > 0 && share.isFinite ? min(max(share, 0), 1) : 0
            lock.lock()
            guard revision == self.revision else {
                lock.unlock()
                return nil
            }
            let fraction = readings.value(knob, reported: reported)
            // Under the lock, so that it can't follow a newer value from `set`.
            if !isVersion3, !isClosed, span > 0, span.isFinite, let again = readings.valueToResend(knob) {
                schedule(AUEventSampleTimeImmediate, 0, parameter.address, parameter.minValue + AUValue(again) * span)
            }
            lock.unlock()
            if fraction != reported { value = parameter.minValue + AUValue(fraction) * span }
            values.append(fraction)
            texts.append(asksAll || fraction != lastValues[knob] ? parameter.string(fromValue: &value) : lastTexts[knob])
        }
        if asksAll { lastAllTexts = ticks }
        (lastValues, lastTexts, lastRevision) = (values, texts, revision)
        return (values, texts, revision)
    }

    /// Reads whether the preset uses part 2, and says whether that changed.
    private func readParts() -> Bool {
        guard let parts else { return false }
        lock.lock()
        let telling = InstrumentMacros.telling(parts.second.map(\.address), set: setByApp, onKnobs: parameters.compactMap { $0?.address })
        lock.unlock()
        let second = parts.second.filter { telling.contains($0.address) }, values = second.compactMap { value(of: $0) }
        // Where a value can't be read, what was known before stays.
        guard values.count == second.count else { return false }
        let before = usesPart2
        usesPart2 = InstrumentMacros.usesPart2(values)
        return usesPart2 != before
    }

    private func names() -> Names? {
        let macros = usesPart2 ? parts?.both ?? macros : macros
        lock.lock()
        let isMacro = Set(macros.map(\.address)), assigned = parameters.compactMap { $0 }.filter { !isMacro.contains($0.address) }
        lock.unlock()
        guard let macroNames = names(of: macros), let controlNames = names(of: assigned) else { return nil }
        let numbers = (macros + assigned).map(\.address)
        return Names(areOfBothParts: usesPart2, macros: macroNames, controls: Dictionary(zip(numbers, macroNames + controlNames), uniquingKeysWith: { first, _ in first }))
    }

    private func names(of parameters: [AUParameter]) -> [String]? {
        if isVersion3 { return parameters.map(\.displayName) }
        var names: [String] = []
        for parameter in parameters {
            var info = AudioUnitParameterInfo(), size = UInt32(MemoryLayout<AudioUnitParameterInfo>.size)
            guard let id = AudioUnitParameterID(exactly: parameter.address),
                  AudioUnitGetProperty(unit, kAudioUnitProperty_ParameterInfo, kAudioUnitScope_Global, id, &info, &size) == noErr else { return nil }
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
