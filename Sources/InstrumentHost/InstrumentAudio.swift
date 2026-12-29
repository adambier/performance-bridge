#if os(macOS)
import AVFoundation
import CoreAudio
import Foundation

/// What the audio thread counts: plain numbers in fixed memory. That thread takes no lock and
/// allocates nothing, and a reader may see a count one cycle old.
struct RenderCounts {
    var cycles: UInt64 = 0
    /// Cycles whose rendering took longer than the cycle lasts.
    var late: UInt64 = 0
    /// Cycles that did not begin at the sample where the one before ended.
    var gaps: UInt64 = 0
    var longestTicks: UInt64 = 0
    var totalTicks: UInt64 = 0
    var frames: UInt32 = 0
    var began: UInt64 = 0
    var nextSample: Double = -1
    /// Clock ticks that one sample lasts.
    var ticksPerSample: Double = 0
    /// Overloads Core Audio has reported.
    var overloads: UInt64 = 0
    /// What the plugins are told of the tempo, and the seconds that a clock tick lasts.
    var tempo: TempoFeed?
    var secondsPerTick: Double = 0
}

private let countRender: AURenderCallback = { context, flags, time, _, frames, _ in
    let counts = context.assumingMemoryBound(to: RenderCounts.self)
    if flags.pointee.contains(.unitRenderAction_PreRender) {
        counts.pointee.began = mach_absolute_time()
        let sample = time.pointee.mSampleTime
        if counts.pointee.nextSample >= 0, abs(sample - counts.pointee.nextSample) > 0.5 { counts.pointee.gaps += 1 }
        counts.pointee.nextSample = sample + Double(frames)
        counts.pointee.frames = frames
        if let tempo = counts.pointee.tempo {
            // When the buffer will be heard, as near as Core Audio says.
            let ticks = time.pointee.mFlags.contains(.hostTimeValid) ? time.pointee.mHostTime : counts.pointee.began
            tempo.begin(at: Double(ticks) * counts.pointee.secondsPerTick, sample: sample, frames: frames)
        }
    } else if flags.pointee.contains(.unitRenderAction_PostRender) {
        let took = mach_absolute_time() - counts.pointee.began
        counts.pointee.cycles += 1
        counts.pointee.totalTicks += took
        if took > counts.pointee.longestTicks { counts.pointee.longestTicks = took }
        if Double(took) > Double(frames) * counts.pointee.ticksPerSample { counts.pointee.late += 1 }
    }
    return noErr
}

/// Core Audio's audio thread has been observed to wait for an overload listener to return, and a slow
/// one to cause the next overload (docs/OWN-HOST-PROTOTYPE.md on the branch `own-host`, run 1). So
/// this only counts.
private let countOverload: AudioObjectPropertyListenerProc = { _, _, _, context in
    context?.assumingMemoryBound(to: RenderCounts.self).pointee.overloads += 1
    return noErr
}

/// Why the audio could not start.
struct InstrumentAudioError: Error {
    /// What went wrong, as a sentence for the user.
    var text: String
}

/// One run of an instrument through its effects and one pair of a device's outputs. For other settings, stop it and
/// make another. Everything but the counting is on the main thread.
@MainActor
final class InstrumentAudio {
    /// The device it plays to.
    let device: AudioOutputDevice
    private let deviceID: AudioObjectID
    private let engine = AVAudioEngine()
    private let instrument: AVAudioUnit
    private var effects: [AVAudioUnit] = []
    /// The effects that didn't take the audio format, by ID, and why. The sound goes past them.
    private(set) var refused: [UUID: String] = [:]
    private let counts: UnsafeMutablePointer<RenderCounts>
    private var configurationObserver: NSObjectProtocol?
    private var isStopped = false
    /// Whether it plays to the Mac's default output, whichever that is.
    private let follows: Bool
    /// The device's sample rate when it started.
    let sampleRate: Double
    /// Whether the device took the buffer size asked for. Otherwise it plays with its own.
    private(set) var hasBufferSize = true

    /// Starts playing. `onConfigurationChange` is called when macOS has stopped the audio because the
    /// device's settings changed. `volume` is 0 for a silent check. The plugins are told the tempo in `tempo`, if any.
    init(instrument: AVAudioUnit, effects offered: [(id: UUID, unit: AVAudioUnit)] = [], tempo: SharedTempo? = nil, clockUse: ClockUse = .tempoAndTransport, uid: String?, missingName: String?, firstOutput: Int, bufferSize: Int, volume: Float,
         onConfigurationChange: @escaping @MainActor () -> Void) throws {
        guard let found = AudioHardware.output(uid: uid) else {
            throw InstrumentAudioError(text: uid == nil ? "This Mac has no output device." : "“\(missingName ?? "The output device")” isn’t connected.")
        }
        (deviceID, device) = found
        self.instrument = instrument
        follows = uid == nil
        guard let rate = AudioHardware.read(deviceID, kAudioDevicePropertyNominalSampleRate, Float64(0)), rate > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2), let output = engine.outputNode.audioUnit else {
            throw InstrumentAudioError(text: "“\(device.name)” gave no sample rate.")
        }
        // Before the instrument is touched, since a missing output is looked for again every 2 s.
        guard firstOutput == 1 || (firstOutput > 1 && firstOutput < device.channels) else {
            throw InstrumentAudioError(text: "“\(device.name)” has no outputs \(firstOutput) and \(firstOutput + 1).")
        }
        guard instrument.auAudioUnit.outputBusses.count > 0 else { throw InstrumentAudioError(text: "The instrument has no audio output.") }
        sampleRate = rate
        counts = .allocate(capacity: 1)
        counts.initialize(to: RenderCounts())
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        counts.pointee.secondsPerTick = Double(base.numer) / Double(base.denom) / 1e9
        counts.pointee.ticksPerSample = 1e9 * Double(base.denom) / Double(base.numer) / rate

        do {
            try Self.setFormat(format, of: instrument)
            var id = deviceID
            try Self.check(AudioUnitSetProperty(output, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id,
                                                UInt32(MemoryLayout<AudioObjectID>.size)), "“\(device.name)” can’t be used")
            var address = AudioHardware.address(kAudioDevicePropertyBufferFrameSize)
            var frames = UInt32(min(max(bufferSize, device.bufferRange.lowerBound), device.bufferRange.upperBound))
            hasBufferSize = AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &frames) == noErr
            let feed = tempo.map { TempoFeed(source: $0, rate: rate, use: clockUse) }
            refused = Self.connect(instrument, through: offered, in: engine, format: format, feed: feed)
            effects = offered.filter { refused[$0.id] == nil }.map(\.unit)
            engine.connect(engine.mainMixerNode, to: engine.outputNode, format: format)
            counts.pointee.tempo = feed
            engine.mainMixerNode.outputVolume = volume
            if firstOutput > 1 {
                var map = [Int32](repeating: -1, count: device.channels)
                map[firstOutput - 1] = 0
                map[firstOutput] = 1
                try Self.check(AudioUnitSetProperty(output, kAudioOutputUnitProperty_ChannelMap, kAudioUnitScope_Global, 0, &map,
                                                    UInt32(map.count * MemoryLayout<Int32>.size)), "The outputs couldn’t be chosen")
            }
            AudioUnitAddRenderNotify(output, countRender, counts)
            var overload = AudioHardware.address(kAudioDeviceProcessorOverload)
            AudioObjectAddPropertyListener(deviceID, &overload, countOverload, counts)
            configurationObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { _ in
                MainActor.assumeIsolated { onConfigurationChange() }
            }
            do { try engine.start() } catch {
                throw InstrumentAudioError(text: "The audio couldn’t start: \(error.localizedDescription)")
            }
        } catch {
            stop()
            throw error
        }
    }

    /// Connects the instrument through the effects, in order, to the engine's mixer, and gives them all `feed`. Returns the effects
    /// that didn't take the format, which are left out, and why.
    static func connect(_ instrument: AVAudioUnit, through offered: [(id: UUID, unit: AVAudioUnit)], in engine: AVAudioEngine, format: AVAudioFormat,
                        feed: TempoFeed?) -> [UUID: String] {
        var refused: [UUID: String] = [:]
        var last: AVAudioNode = instrument
        engine.attach(instrument)
        // Before the engine starts, since a plugin may keep the blocks it finds then (Apple's header).
        feed?.attach(to: instrument.auAudioUnit)
        for (id, effect) in offered {
            do { try setFormat(format, ofEffect: effect) } catch {
                refused[id] = (error as? InstrumentAudioError)?.text ?? error.localizedDescription
                continue
            }
            feed?.attach(to: effect.auAudioUnit)
            engine.attach(effect)
            engine.connect(last, to: effect, format: format)
            last = effect
        }
        engine.connect(last, to: engine.mainMixerNode, format: format)
        return refused
    }

    /// Gives the instrument the engine's format before the engine does. `AVAudioEngine.connect` throws no Swift error, so
    /// a format refused there may end the app (an inference: no instrument has been seen to refuse one).
    private static func setFormat(_ format: AVAudioFormat, of instrument: AVAudioUnit) throws {
        let plugin = instrument.auAudioUnit, bus = plugin.outputBusses[0]
        guard bus.format != format else { return }
        // A bus takes no other format while the instrument is ready to render.
        if plugin.renderResourcesAllocated { plugin.deallocateRenderResources() }
        do { try bus.setFormat(format) } catch {
            throw InstrumentAudioError(text: "The instrument didn’t take the audio format (stereo, \(Int(format.sampleRate)) Hz; error \((error as NSError).code)).")
        }
    }

    /// The same for an effect, which has an input too.
    private static func setFormat(_ format: AVAudioFormat, ofEffect effect: AVAudioUnit) throws {
        let plugin = effect.auAudioUnit
        guard plugin.inputBusses.count > 0, plugin.outputBusses.count > 0 else { throw InstrumentAudioError(text: "It has no audio input or output.") }
        if plugin.renderResourcesAllocated { plugin.deallocateRenderResources() }
        do {
            for bus in [plugin.inputBusses[0], plugin.outputBusses[0]] where bus.format != format { try bus.setFormat(format) }
        } catch {
            throw InstrumentAudioError(text: "It didn’t take the audio format (stereo, \(Int(format.sampleRate)) Hz; error \((error as NSError).code)).")
        }
    }

    /// Changes what the plugins take from the MIDI clock, without a gap in the sound.
    func setClockUse(_ use: ClockUse) { counts.pointee.tempo?.setUse(use) }

    /// Why the audio must be started again, or `nil` while it plays where it should (`AudioCheck`).
    var reasonToRestart: String? {
        AudioCheck.reasonToRestart(isRunning: engine.isRunning, rate: AudioHardware.read(deviceID, kAudioDevicePropertyNominalSampleRate, Float64(0)),
                                   startedRate: sampleRate, follows: follows, device: deviceID, standard: follows ? AudioHardware.standardOutput() : nil)
    }

    /// The loudest sample leaving the instrument, for a silent check.
    func measurePeak(_ report: @escaping @Sendable (Float) -> Void) {
        instrument.installTap(onBus: 0, bufferSize: 4096, format: nil) { buffer, _ in
            var peak: Float = 0
            for channel in 0..<Int(buffer.format.channelCount) {
                for frame in 0..<Int(buffer.frameLength) { peak = max(peak, abs(buffer.floatChannelData?[channel][frame] ?? 0)) }
            }
            report(peak)
        }
    }

    /// The counts so far.
    var now: RenderCounts { counts.pointee }

    /// The counts as a line for the log.
    var report: String {
        let now = counts.pointee
        func milliseconds(_ ticks: Double) -> String { String(format: "%.3f ms", ticks / max(now.ticksPerSample, 1e-9) / sampleRate * 1000) }
        return "\(now.overloads) overloads, \(now.late) late cycles, \(now.gaps) gaps in \(now.cycles) cycles of \(now.frames) samples; "
            + "average \(milliseconds(Double(now.totalTicks) / Double(max(now.cycles, 1)))), longest \(milliseconds(Double(now.longestTicks)))"
            + " of \(milliseconds(Double(now.frames) * now.ticksPerSample))"
    }

    /// Makes no more sound and listens for nothing, for an instrument that doesn't answer, which is left as it is.
    /// The engine is paused away from the main thread, since that may wait for a cycle that waits for the
    /// instrument: `onPaused` is called there once it renders no more, and never if the engine waits for good.
    /// Keep this object: letting the engine go could wait too.
    func abandon(onPaused: @escaping @Sendable () -> Void) {
        guard !isStopped else { return }
        // Nothing here touches the engine from now on.
        isStopped = true
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        engine.mainMixerNode.outputVolume = 0
        let left = LeftEngine(engine: engine, deviceID: deviceID, counts: counts)
        DispatchQueue(label: "Performance Bridge audio left behind").async {
            left.pause()
            onPaused()
        }
    }

    /// What pausing an engine needs away from the main thread.
    private struct LeftEngine: @unchecked Sendable {
        let engine: AVAudioEngine
        let deviceID: AudioObjectID
        let counts: UnsafeMutablePointer<RenderCounts>

        func pause() {
            var overload = AudioHardware.address(kAudioDeviceProcessorOverload)
            AudioObjectRemovePropertyListener(deviceID, &overload, countOverload, counts)
            // Not `stop()`, which releases the engine's resources and so may ask the instrument (an inference).
            engine.pause()
        }
    }

    /// Stops the sound and lets the instrument go. Safe to call twice.
    func stop() {
        guard !isStopped else { return }
        isStopped = true
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        engine.stop()
        var overload = AudioHardware.address(kAudioDeviceProcessorOverload)
        AudioObjectRemovePropertyListener(deviceID, &overload, countOverload, counts)
        if let output = engine.outputNode.audioUnit { AudioUnitRemoveRenderNotify(output, countRender, counts) }
        for unit in [instrument] + effects where unit.engine === engine { engine.detach(unit) }
        // The counts' memory (under 100 bytes, and a small tempo feed) is never freed: a callback may still be on its way out.
    }

    private static func check(_ status: OSStatus, _ what: String) throws {
        guard status == noErr else { throw InstrumentAudioError(text: "\(what) (error \(status)).") }
    }
}
#endif
