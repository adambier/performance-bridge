import Foundation

/// What the clock source is doing, for the app's settings.
public enum ClockState: Equatable, Sendable {
    /// The tempo is set by hand.
    case off
    /// The source isn't connected, or sends no clock. The instruments keep the tempo in `beatsPerMinute`.
    case silent(beatsPerMinute: Double)
    /// Its ticks come in, but not for long enough yet to tell the tempo.
    case listening
    /// It gives this tempo.
    case following(beatsPerMinute: Double, isStarted: Bool)
}

#if os(macOS)
import AudioToolbox
import CoreMIDI

/// The tempo in use, written by the clock's thread or the main one and read by each instrument's audio thread, which
/// never waits for the lock: where it isn't free, that thread goes on with the line it had.
final class SharedTempo: @unchecked Sendable {
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private let line: UnsafeMutablePointer<TempoLine>
    /// The tempo set by hand, for an instrument that doesn't follow the clock.
    private let byHand: UnsafeMutablePointer<Double>

    init() {
        (lock, line, byHand) = (.allocate(capacity: 1), .allocate(capacity: 1), .allocate(capacity: 1))
        lock.initialize(to: os_unfair_lock())
        line.initialize(to: TempoLine())
        byHand.initialize(to: TempoLine().tempo)
    }

    deinit {
        lock.deallocate()
        line.deallocate()
        byHand.deallocate()
    }

    func setByHand(_ tempo: Double) {
        os_unfair_lock_lock(lock)
        byHand.pointee = tempo
        os_unfair_lock_unlock(lock)
    }

    func set(_ new: TempoLine) {
        os_unfair_lock_lock(lock)
        line.pointee = new
        os_unfair_lock_unlock(lock)
    }

    /// Puts the line in `copy`, as an instrument that uses it so is told it, unless it is being written just now.
    func read(into copy: inout TempoLine, as use: ClockUse) {
        guard os_unfair_lock_trylock(lock) else { return }
        copy = line.pointee.used(as: use, byHand: byHand.pointee)
        os_unfair_lock_unlock(lock)
    }
}

/// What the plugins of one audio engine are told of the tempo, for the buffer being rendered. `begin` is called on the audio
/// thread before each buffer, and the plugins ask through the two blocks while it renders (Apple's headers: they may be
/// called "at the beginning of each render cycle").
///
/// Its memory is never given back (under 200 bytes for each start of the audio), as a plugin may still hold a block.
struct TempoFeed: @unchecked Sendable {
    private struct State {
        var line = TempoLine(), position = BeatPosition()
        /// The buffer's first sample, and how long the buffer before it was, in seconds.
        var sample = 0.0, sinceLast = 0.0
        let rate: Double
    }

    private let state: UnsafeMutablePointer<State>
    /// What the plugins take from the clock: one byte, written on the main thread, which the audio thread may see a buffer late.
    private let use: UnsafeMutablePointer<ClockUse>
    private let source: Unmanaged<SharedTempo>
    private static let beatsPerBar = 4.0

    init(source: SharedTempo, rate: Double, use: ClockUse = .tempoAndTransport) {
        state = .allocate(capacity: 1)
        state.initialize(to: State(rate: rate))
        self.use = .allocate(capacity: 1)
        self.use.initialize(to: use)
        // Never released, like the memory: the audio thread may still be on its way out.
        self.source = .passRetained(source)
    }

    /// Changes what the plugins take from the clock, while they play.
    func setUse(_ new: ClockUse) { use.pointee = new }

    /// Takes the buffer about to be rendered: when it will be heard, in seconds of the system's uptime, its first sample, and
    /// how many there are.
    func begin(at time: Double, sample: Double, frames: UInt32) {
        source._withUnsafeGuaranteedRef { $0.read(into: &state.pointee.line, as: use.pointee) }
        state.pointee.position.advance(along: state.pointee.line, to: time, sinceLast: state.pointee.sinceLast)
        state.pointee.sample = sample
        state.pointee.sinceLast = Double(frames) / state.pointee.rate
    }

    /// Gives a plugin the tempo and the position, in 4/4.
    func attach(to plugin: AUAudioUnit) {
        let state = state
        plugin.musicalContextBlock = { tempo, numerator, denominator, beat, toNextBeat, bar in
            let line = state.pointee.line, now = state.pointee.position.beat
            tempo?.pointee = line.tempo
            numerator?.pointee = Self.beatsPerBar
            denominator?.pointee = 4
            beat?.pointee = now
            toNextBeat?.pointee = Int(((now.rounded(.up) - now) / line.beatsPerSecond * state.pointee.rate).rounded())
            bar?.pointee = (now / Self.beatsPerBar).rounded(.down) * Self.beatsPerBar
            return true
        }
        plugin.transportStateBlock = { flags, sample, cycleStart, cycleEnd in
            let position = state.pointee.position
            var now: AUHostTransportStateFlags = position.isMoving ? .moving : []
            if position.hasChanged { now.insert(.changed) }
            flags?.pointee = now
            sample?.pointee = state.pointee.sample
            cycleStart?.pointee = 0
            cycleEnd?.pointee = 0
            return true
        }
    }
}

/// The tempo of every instrument, from the settings: by hand, or from a MIDI source's clock. Used on the main thread; the
/// clock's messages come in on CoreMIDI's.
@MainActor
public final class TempoKeeper {
    let shared = SharedTempo()
    /// Called when `state` changes.
    public var onState: ((ClockState) -> Void)?
    /// Called with a line for a log.
    public var onLog: ((String) -> Void)?
    /// What the clock source is doing.
    public private(set) var state = ClockState.off { didSet { if state != oldValue { onState?(state) } } }

    private var settings = TempoSettings()
    private var input: ClockInput?
    private var timer: Timer?

    /// Makes one at 120, by hand.
    public init() {}

    /// Takes the settings. The clock starts anew only for another source.
    public func set(_ new: TempoSettings) {
        let old = settings
        settings = new
        shared.setByHand(new.beatsPerMinute)
        guard let source = new.clockSource else {
            stop()
            state = .off
            // The position stands still, as in a DAW that is stopped.
            shared.set(TempoLine(tempo: new.beatsPerMinute, beatsPerSecond: new.beatsPerMinute / 60))
            return
        }
        guard input == nil || source != old.clockSource || new.beatsPerMinute != old.beatsPerMinute else { return }
        stop()
        onLog?("Tempo: listening for a clock from \"\(source.name)\"")
        input = ClockInput(source: source, fallback: new.beatsPerMinute, tempo: shared)
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        look()
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        input?.close()
        input = nil
    }

    private func look() {
        guard let new = input?.look() else { return }
        guard new != state else { return }
        state = new
        switch new {
        case .following(let tempo, let isStarted): onLog?("Tempo: \(tempo) from the clock, \(isStarted ? "started" : "stopped")")
        case .silent(let tempo): onLog?("Tempo: no clock; staying at \(tempo)")
        case .listening, .off: break
        }
    }
}

/// One MIDI source's clock, followed on CoreMIDI's own thread. Made and closed on the main thread.
private final class ClockInput: @unchecked Sendable {
    private let source: KeyboardID
    private let tempo: SharedTempo
    private var client = MIDIClientRef(), port = MIDIPortRef()
    private var connected: MIDIEndpointRef?
    private let lock = NSLock()
    private var follower: ClockFollower
    private var isClosed = false

    init(source: KeyboardID, fallback: Double, tempo: SharedTempo) {
        self.source = source
        self.tempo = tempo
        follower = ClockFollower(fallback: fallback)
        MIDIClientCreateWithBlock("Performance Bridge clock" as CFString, &client) { [weak self] note in
            guard note.pointee.messageID == .msgSetupChanged else { return }
            DispatchQueue.main.async { self?.connect() }
        }
        MIDIInputPortCreateWithProtocol(client, "Performance Bridge clock in" as CFString, ._1_0, &port) { [weak self] list, _ in
            self?.take(list)
        }
        connect()
    }

    private func take(_ list: UnsafePointer<MIDIEventList>) {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return }
        var hasClock = false
        for packet in list.unsafeSequence() {
            let stamp = packet.pointee.timeStamp
            // A time of 0 means now.
            let time = Double(AudioConvertHostTimeToNanos(stamp == 0 ? mach_absolute_time() : stamp)) / 1e9
            let offset = MemoryLayout<MIDIEventPacket>.offset(of: \MIDIEventPacket.words) ?? 12
            let words = UnsafeRawPointer(packet).advanced(by: offset).assumingMemoryBound(to: UInt32.self)
            ClockMessage.forEach(in: UnsafeBufferPointer(start: words, count: Int(packet.pointee.wordCount))) { message in
                follower.take(message, at: time)
                hasClock = true
            }
        }
        if hasClock { tempo.set(follower.line(at: InstrumentPlayer.now())) }
    }

    /// Listens to the source once it is there: the one with its unique ID or, on another port, with its name.
    private func connect() {
        guard port != 0 else { return }
        let sources = KeyboardInput.sources()
        let found = (sources.first { $0.id.uniqueID == source.uniqueID } ?? sources.first { $0.id.name == source.name })?.ref
        guard found != connected else { return }
        if let connected { MIDIPortDisconnectSource(port, connected) }
        connected = found.flatMap { MIDIPortConnectSource(port, $0, nil) == noErr ? $0 : nil }
    }

    /// What the clock is doing, several times a second. One that has gone stops the position here, since no message says so.
    func look() -> ClockState {
        lock.lock()
        defer { lock.unlock() }
        let now = InstrumentPlayer.now(), line = follower.line(at: now)
        tempo.set(line)
        guard follower.isRunning(at: now) else { return .silent(beatsPerMinute: line.tempo) }
        return follower.tempo.map { .following(beatsPerMinute: $0, isStarted: follower.isStarted) } ?? .listening
    }

    func close() {
        lock.lock()
        isClosed = true
        lock.unlock()
        if port != 0 { MIDIPortDispose(port); port = 0 }
        if client != 0 { MIDIClientDispose(client); client = 0 }
    }
}
#endif
