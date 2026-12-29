import Foundation

// The one tempo of every instrument and effect: set by hand, or followed from a MIDI clock. No Apple code.

/// Where the tempo comes from.
public struct TempoSettings: Codable, Equatable, Sendable {
    /// The tempos that can be set by hand, in beats (quarter notes) a minute.
    public static let range = 20.0...400.0

    /// The tempo set by hand. With a clock source it holds until the clock has given one.
    public var beatsPerMinute = 120.0
    /// The MIDI source whose clock is followed, or `nil` for the tempo set by hand.
    public var clockSource: KeyboardID?

    /// 120, by hand.
    public init() {}

    /// Reads the settings, with a tempo within the range.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        beatsPerMinute = Self.held(try values.decodeIfPresent(Double.self, forKey: .beatsPerMinute) ?? beatsPerMinute)
        clockSource = try values.decodeIfPresent(KeyboardID.self, forKey: .clockSource)
    }

    /// The nearest tempo that can be set, to a hundredth; 120 for what isn't a number.
    public static func held(_ tempo: Double) -> Double {
        tempo.isNaN ? 120 : (min(max(tempo, range.lowerBound), range.upperBound) * 100).rounded() / 100
    }
}

/// The tempo and the position as a line through time: what a plugin is told is read off it for each buffer.
struct TempoLine: Equatable, Sendable {
    /// The tempo that plugins are told. It stays put while a clock only jitters, since a delay that follows the
    /// tempo would change its pitch with each small change.
    var tempo = 120.0
    /// The position, in beats, at `time` (seconds of the system's uptime).
    var beat = 0.0, time = 0.0
    /// How fast the position moves: for a clock the measured speed, which differs a little from `tempo`.
    var beatsPerSecond = 2.0
    /// Whether the clock runs. Otherwise the position stands still, as in a DAW that is stopped.
    var isMoving = false

    /// The position at a time.
    func beat(at now: Double) -> Double { isMoving ? max(0, beat + (now - time) * beatsPerSecond) : beat }
}

/// What one instrument and its effects take from the MIDI clock that all of them can follow.
public enum ClockUse: String, Codable, CaseIterable, Sendable {
    /// Its tempo, and its start, stop, and position.
    case tempoAndTransport
    /// Its tempo alone. The position stands still, as with the tempo set by hand.
    case tempo
    /// Nothing: the tempo set by hand.
    case none
}

extension TempoLine {
    /// What an instrument is told that takes this much of the line, with the tempo set by hand.
    func used(as use: ClockUse, byHand: Double) -> TempoLine {
        switch use {
        case .tempoAndTransport: return self
        case .tempo: return TempoLine(tempo: tempo, beatsPerSecond: tempo / 60)
        case .none: return TempoLine(tempo: byHand, beatsPerSecond: byHand / 60)
        }
    }
}

/// The position a plugin is told at the start of each buffer: it follows the line without ever stepping back or skipping,
/// except where the position itself has jumped (e.g., at a clock's start).
struct BeatPosition: Equatable, Sendable {
    /// How far off the line it may be, in beats, before it jumps there.
    static let jump = 0.25
    /// The most of a buffer's own length by which it is brought nearer the line at each buffer.
    static let share = 0.1

    private(set) var beat = 0.0
    private(set) var isMoving = false
    /// Whether it has started, stopped, or jumped with this buffer.
    private(set) var hasChanged = false

    /// Goes on to the buffer that starts at `time`; `sinceLast` is how long the buffer before it was, in seconds.
    mutating func advance(along line: TempoLine, to time: Double, sinceLast: Double) {
        let target = line.beat(at: time), step = sinceLast * line.beatsPerSecond
        let error = target - (beat + (isMoving ? step : 0))
        let jumps = line.isMoving != isMoving || abs(error) > Self.jump
        if jumps {
            beat = target
        } else if isMoving {
            beat += step + min(max(error, -Self.share * step), Self.share * step)
        }
        (hasChanged, isMoving) = (jumps, line.isMoving)
    }
}

/// A message of a MIDI clock.
enum ClockMessage: Equatable, Sendable {
    /// One of the 24 in each beat.
    case tick
    /// From the beginning: the next tick is the first beat.
    case start
    /// On from where it stopped.
    case resume
    /// Stops where it is.
    case stop
    /// Goes to a position, in sixteenth notes from the beginning.
    case position(Int)

    /// Calls `body` with each clock message in a run of CoreMIDI's words (Universal MIDI Packets that carry MIDI 1.0).
    static func forEach(in words: UnsafeBufferPointer<UInt32>, _ body: (ClockMessage) -> Void) {
        var index = 0
        while index < words.count {
            let word = words[index]
            index += KeyboardMessages.length(of: word)
            guard word >> 28 == 1 else { continue }
            switch UInt8(truncatingIfNeeded: word >> 16) {
            case 0xF8: body(.tick)
            case 0xFA: body(.start)
            case 0xFB: body(.resume)
            case 0xFC: body(.stop)
            case 0xF2: body(.position(Int(word >> 8 & 0x7F) | Int(word & 0x7F) << 7))
            default: break
            }
        }
    }
}

/// Follows a MIDI clock: its tempo and position from the times of its ticks, which arrive unevenly.
///
/// A straight line is fitted through the ticks of the last four beats. With ticks a millisecond off, that gives the
/// tempo to about 0.02 beats a minute (computed, not measured on a device). When several ticks in a row are off to the same
/// side, the clock itself has changed speed, and the line starts anew from those. Pure; times are in seconds.
struct ClockFollower: Sendable {
    /// The ticks in a beat, as MIDI has it.
    static let ticksPerBeat = 24
    /// The most ticks the line is fitted through.
    static let window = 4 * ticksPerBeat
    /// The longest between two ticks before the clock counts as gone.
    static let lostSeconds = 0.5
    /// How far ticks must be off, and how many in a row to the same side, for a change of speed.
    static let offSeconds = 0.0025, offCount = 6

    /// The tempo given out, `nil` until the clock has run for a beat. It is kept while the clock is away.
    private(set) var tempo: Double?
    /// Whether the clock was started and hasn't been stopped.
    private(set) var isStarted = false
    /// The tempo to go by until the clock has given one.
    private let fallback: Double

    /// The times of the last ticks, the newest last, and the newest one's number.
    private var times: [Double] = [], newest = 0
    /// The number of the tick at which the position is 0, while the clock is started.
    private var origin = 0
    /// The position while it isn't, in ticks.
    private var held = 0
    /// How many ticks in a row were off, and to which side.
    private var offRun = 0
    /// The fitted line: when the newest tick should have come, and the seconds between ticks.
    private var fit: (time: Double, interval: Double)?

    /// A follower that has heard nothing; `fallback` is the tempo set by hand.
    init(fallback: Double) { self.fallback = fallback }

    /// Whether ticks are coming in.
    func isRunning(at now: Double) -> Bool { times.last.map { now - $0 <= Self.lostSeconds } ?? false }

    /// Takes one message, with the time it came.
    mutating func take(_ message: ClockMessage, at time: Double) {
        switch message {
        case .tick:
            tick(time)
        case .start:
            (isStarted, origin, held) = (true, newest + 1, 0)
        case .resume:
            guard !isStarted else { return }
            (isStarted, origin) = (true, newest + 1 - held)
        case .stop:
            guard isStarted else { return }
            // The next tick would have been this one: a clock goes on from where it stopped.
            (isStarted, held) = (false, max(0, newest + 1 - origin))
        case .position(let sixteenths):
            held = sixteenths * Self.ticksPerBeat / 4
            if isStarted { origin = newest + 1 - held }
        }
    }

    private mutating func tick(_ time: Double) {
        newest += 1
        // A time before the last one's can only be a driver's.
        let time = max(time, times.last ?? time)
        if let last = times.last, time - last > Self.lostSeconds { (times, offRun, fit) = ([], 0, nil) }
        if let fit {
            let off = time - (fit.time + fit.interval)
            offRun = abs(off) < Self.offSeconds ? 0 : (off > 0) == (offRun > 0) ? offRun + offRun.signum() : off > 0 ? 1 : -1
        }
        times.append(time)
        if times.count > Self.window { times.removeFirst(times.count - Self.window) }
        if abs(offRun) >= Self.offCount {
            times.removeFirst(times.count - Self.offCount)
            offRun = 0
        }
        fitLine()
    }

    /// Fits the line (least squares) and gives out a new tempo if the one before is no longer near enough. How near
    /// depends on how many ticks there are: few of them say little.
    private mutating func fitLine() {
        let count = Double(times.count)
        guard times.count >= 2, let first = times.first else { return }
        let middle = (count - 1) / 2
        var sum = 0.0, products = 0.0
        // From the first time, so that small differences aren't lost in large numbers.
        for (index, time) in times.enumerated() {
            sum += time - first
            products += (Double(index) - middle) * (time - first)
        }
        let interval = products / (count * (count * count - 1) / 12)
        guard interval > 0 else { return }
        fit = (first + sum / count + middle * interval, interval)
        guard times.count >= Self.ticksPerBeat else { return }
        let measured = 60 / (interval * Double(Self.ticksPerBeat))
        guard TempoSettings.range.contains(measured) else { return }
        let tolerance = 0.07 * measured / 120 * pow(Double(Self.window) / count, 1.5)
        if tempo.map({ abs($0 - measured) > tolerance }) ?? true { tempo = (measured * 10).rounded() / 10 }
    }

    /// What plugins are told from `now` on. A clock that has gone leaves its tempo, and the position stands still.
    func line(at now: Double) -> TempoLine {
        let tempo = tempo ?? fallback
        var line = TempoLine(tempo: tempo, beat: Double(held) / Double(Self.ticksPerBeat), time: now, beatsPerSecond: tempo / 60, isMoving: false)
        guard isStarted else { return line }
        line.beat = Double(max(0, newest - origin)) / Double(Self.ticksPerBeat)
        // Right after a start the first tick is still to come.
        guard isRunning(at: now), newest >= origin, let fit else { return line }
        // The first few ticks say too little about the speed.
        if times.count >= Self.offCount { line.beatsPerSecond = 1 / (fit.interval * Double(Self.ticksPerBeat)) }
        (line.time, line.isMoving) = (times.count >= Self.offCount ? fit.time : times.last ?? now, true)
        return line
    }
}
