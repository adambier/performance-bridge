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
}

private let countRender: AURenderCallback = { context, flags, time, _, frames, _ in
    let counts = context.assumingMemoryBound(to: RenderCounts.self)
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

/// One run of an instrument through one pair of a device's outputs. For other settings, stop it and
/// make another. Everything but the counting is on the main thread.
@MainActor
final class InstrumentAudio {
    /// The device it plays to.
    let device: AudioOutputDevice
    private let deviceID: AudioObjectID
    private let engine = AVAudioEngine()
    private let instrument: AVAudioUnit
    private let counts: UnsafeMutablePointer<RenderCounts>
    private var configurationObserver: NSObjectProtocol?
    private var isStopped = false
    /// The device's sample rate when it started.
    let sampleRate: Double
    /// Whether the device took the buffer size asked for. Otherwise it plays with its own.
    private(set) var hasBufferSize = true

    /// Starts playing. `onConfigurationChange` is called when macOS has stopped the audio because the
    /// device's settings changed. `volume` is 0 for a silent check.
    init(instrument: AVAudioUnit, uid: String?, missingName: String?, firstOutput: Int, bufferSize: Int, volume: Float,
         onConfigurationChange: @escaping @MainActor () -> Void) throws {
        guard let found = AudioHardware.output(uid: uid) else {
            throw InstrumentAudioError(text: uid == nil ? "This Mac has no output device." : "“\(missingName ?? "The output device")” isn’t connected.")
        }
        (deviceID, device) = found
        self.instrument = instrument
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
        counts.pointee.ticksPerSample = 1e9 * Double(base.denom) / Double(base.numer) / rate

        do {
            var id = deviceID
            try Self.check(AudioUnitSetProperty(output, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id,
                                                UInt32(MemoryLayout<AudioObjectID>.size)), "“\(device.name)” can’t be used")
            var address = AudioHardware.address(kAudioDevicePropertyBufferFrameSize)
            var frames = UInt32(min(max(bufferSize, device.bufferRange.lowerBound), device.bufferRange.upperBound))
            hasBufferSize = AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &frames) == noErr
            engine.attach(instrument)
            engine.connect(instrument, to: engine.mainMixerNode, format: format)
            engine.connect(engine.mainMixerNode, to: engine.outputNode, format: format)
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

    /// Whether the engine is still running on a device that is still there at the rate it started with.
    var isSound: Bool {
        engine.isRunning && AudioHardware.read(deviceID, kAudioDevicePropertyNominalSampleRate, Float64(0)) == sampleRate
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

    /// Makes no more sound and listens for nothing, without touching the instrument: for one that doesn't
    /// answer. The engine stays as it is.
    func silence() {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        engine.mainMixerNode.outputVolume = 0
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
        if instrument.engine === engine { engine.detach(instrument) }
        // The counts' memory (under 100 bytes) is never freed: a callback may still be on its way out.
    }

    private static func check(_ status: OSStatus, _ what: String) throws {
        guard status == noErr else { throw InstrumentAudioError(text: "\(what) (error \(status)).") }
    }
}
#endif
