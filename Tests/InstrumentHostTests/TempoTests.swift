import XCTest
@testable import InstrumentHost

final class TempoTests: XCTestCase {
    /// Ticks at a tempo, each off by up to `jitter` seconds either way, the same each time the test runs.
    private struct Clock {
        var time = 100.0, jitter = 0.0, seed: UInt64 = 7
        mutating func noise() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return (Double(seed >> 33) / Double(UInt32.max >> 1) * 2 - 1) * jitter
        }
        mutating func run(_ follower: inout ClockFollower, beats: Double, tempo: Double, each: (ClockFollower) -> Void = { _ in }) {
            for _ in 0..<Int(beats * 24) {
                time += 60 / tempo / 24
                follower.take(.tick, at: time + noise())
                each(follower)
            }
        }
    }

    func testASteadyClockGivesItsTempo() {
        for tempo in [40.0, 97.3, 120, 240] {
            var follower = ClockFollower(fallback: 100), clock = Clock()
            clock.run(&follower, beats: 0.5, tempo: tempo)
            XCTAssertNil(follower.tempo, "too early to say")
            XCTAssertEqual(follower.line(at: clock.time).tempo, 100)
            clock.run(&follower, beats: 4, tempo: tempo)
            XCTAssertEqual(try XCTUnwrap(follower.tempo), tempo, accuracy: 0.051)
        }
    }

    func testAJitteringClockGivesOneTempo() {
        var follower = ClockFollower(fallback: 100), clock = Clock(jitter: 0.001)
        clock.run(&follower, beats: 8, tempo: 128)
        var tempos = Set<Double>()
        clock.run(&follower, beats: 200, tempo: 128) { tempos.insert($0.tempo ?? 0) }
        XCTAssertEqual(tempos.count, 1, "\(tempos)")
        XCTAssertEqual(try XCTUnwrap(tempos.first), 128, accuracy: 0.11)
    }

    func testANewTempoIsFollowedWithinAFewBeats() {
        for new in [130.0, 90, 122] {
            var follower = ClockFollower(fallback: 100), clock = Clock(jitter: 0.0005)
            clock.run(&follower, beats: 16, tempo: 120)
            clock.run(&follower, beats: 6, tempo: new)
            XCTAssertEqual(try XCTUnwrap(follower.tempo), new, accuracy: 0.2)
        }
    }

    func testThePositionFollowsStartStopAndContinue() {
        var follower = ClockFollower(fallback: 100), clock = Clock()
        clock.run(&follower, beats: 4, tempo: 120)
        XCTAssertFalse(follower.line(at: clock.time).isMoving, "a clock that wasn't started")
        XCTAssertEqual(follower.line(at: clock.time).beat(at: clock.time), 0)
        follower.take(.start, at: clock.time + 0.001)
        XCTAssertFalse(follower.line(at: clock.time).isMoving, "until its first tick")
        clock.run(&follower, beats: 1 / 24, tempo: 120)
        XCTAssertEqual(follower.line(at: clock.time).beat(at: clock.time), 0, accuracy: 0.001, "the first tick is the first beat")
        clock.run(&follower, beats: 2, tempo: 120)
        let line = follower.line(at: clock.time)
        XCTAssertTrue(line.isMoving)
        XCTAssertEqual(line.beat(at: clock.time), 2, accuracy: 0.001)
        XCTAssertEqual(line.beat(at: clock.time + 0.25), 2.5, accuracy: 0.001)
        follower.take(.stop, at: clock.time + 0.001)
        clock.run(&follower, beats: 3, tempo: 120)
        let stopped = follower.line(at: clock.time)
        XCTAssertFalse(stopped.isMoving)
        XCTAssertEqual(stopped.beat(at: clock.time + 5), 2 + 1 / 24, accuracy: 0.001, "the tick that comes next when it goes on")
        follower.take(.resume, at: clock.time + 0.001)
        clock.run(&follower, beats: 1 / 24, tempo: 120)
        XCTAssertEqual(follower.line(at: clock.time).beat(at: clock.time), 2 + 1 / 24, accuracy: 0.001)
        follower.take(.stop, at: clock.time)
        follower.take(.position(16), at: clock.time)
        XCTAssertEqual(follower.line(at: clock.time).beat(at: clock.time), 4, accuracy: 0.001)
    }

    func testAClockThatIsGoneLeavesItsTempoAndStopsThePosition() {
        var follower = ClockFollower(fallback: 100), clock = Clock()
        follower.take(.start, at: clock.time)
        clock.run(&follower, beats: 4, tempo: 140)
        XCTAssertTrue(follower.isRunning(at: clock.time + 0.4))
        let gone = follower.line(at: clock.time + 0.6)
        XCTAssertFalse(gone.isMoving)
        XCTAssertEqual(gone.tempo, 140, accuracy: 0.051)
        clock.time += 10
        clock.run(&follower, beats: 4, tempo: 90)
        XCTAssertEqual(try XCTUnwrap(follower.tempo), 90, accuracy: 0.051)
        XCTAssertTrue(follower.line(at: clock.time).isMoving)
    }

    func testTicksAtOneTimeDoNoHarm() {
        var follower = ClockFollower(fallback: 100)
        for _ in 0..<200 { follower.take(.tick, at: 5) }
        XCTAssertNil(follower.tempo)
        XCTAssertTrue(follower.line(at: 5).beat(at: 5).isFinite)
    }

    func testClockMessagesAreReadFromCoreMIDIsWords() {
        // A note, a tick, a start, and a song position of 1 × 128 + 4, with a two-word message between them.
        let words: [UInt32] = [0x2090_3C64, 0x10F8_0000, 0x4090_3C00, 0xF8F8_F8F8, 0x10FA_0000, 0x10F2_0401, 0x10FB_0000, 0x10FC_0000, 0x10FE_0000]
        var found: [ClockMessage] = []
        words.withUnsafeBufferPointer { ClockMessage.forEach(in: $0) { found.append($0) } }
        XCTAssertEqual(found, [.tick, .start, .position(132), .resume, .stop])
    }

    /// What a plugin is told, buffer by buffer, goes on without a step back or a jump, also as the clock jitters.
    func testThePositionIsSmoothFromBufferToBuffer() {
        var follower = ClockFollower(fallback: 100), clock = Clock(jitter: 0.001)
        follower.take(.start, at: clock.time)
        clock.run(&follower, beats: 4, tempo: 120)
        var position = BeatPosition(), now = clock.time
        let buffer = 64.0 / 48000
        position.advance(along: follower.line(at: now), to: now, sinceLast: 0)
        XCTAssertTrue(position.isMoving && position.hasChanged)
        for _ in 0..<20 {
            var next = clock
            let line = follower.line(at: now)
            next.run(&follower, beats: 1 / 24, tempo: 120)
            while now < next.time {
                let before = position.beat
                now += buffer
                position.advance(along: line, to: now, sinceLast: buffer)
                XCTAssertFalse(position.hasChanged)
                XCTAssertEqual(position.beat - before, buffer * 2, accuracy: buffer * 2 * 0.15)
            }
            clock = next
        }
        XCTAssertEqual(position.beat, follower.line(at: now).beat(at: now), accuracy: 0.01)
        position.advance(along: TempoLine(), to: now, sinceLast: buffer)
        XCTAssertTrue(position.hasChanged && !position.isMoving)
        XCTAssertEqual(position.beat, 0)
        position.advance(along: TempoLine(), to: now + 1, sinceLast: buffer)
        XCTAssertFalse(position.hasChanged)
        XCTAssertEqual(position.beat, 0, "it stands still")
    }

    func testATempoSetByHandIsHeldToWhatThereIs() {
        XCTAssertEqual(TempoSettings.held(1), 20)
        XCTAssertEqual(TempoSettings.held(1000), 400)
        XCTAssertEqual(TempoSettings.held(98.7654), 98.77)
        XCTAssertEqual(TempoSettings.held(.nan), 120)
    }

    func testEveryNoteSentIsLetGoOnce() {
        var notes = SentNotes()
        for bytes: (UInt8, UInt8, UInt8) in [(0x90, 60, 100), (0x9F, 127, 1), (0x90, 61, 0), (0x80, 62, 0), (0xB0, 63, 1), (0x91, 64, 9), (0x91, 63, 9)] {
            notes.sent(bytes)
        }
        var sent: [[UInt8]] = []
        notes.silence { sent.append([$0.0, $0.1, $0.2]) }
        XCTAssertEqual(sent.filter { $0[0] >> 4 == 8 }, [[0x80, 60, 0], [0x81, 63, 0], [0x81, 64, 0], [0x8F, 127, 0]])
        for controller: UInt8 in [64, 66, 123, 120] {
            XCTAssertEqual(sent.filter { $0[0] >> 4 == 0xB && $0[1] == controller }.map { $0[0] & 15 }, [0, 1, 15], "the channels used")
        }
        sent = []
        notes.silence { sent.append([$0.0, $0.1, $0.2]) }
        XCTAssertEqual(sent.map { $0[0] }, [0xB0, 0xB0, 0xB0, 0xB0], "no note a second time")
    }

    func testAnInstrumentTakesOnlyWhatItUsesOfTheClock() {
        let line = TempoLine(tempo: 90, beat: 8, time: 100, beatsPerSecond: 1.5001, isMoving: true)
        XCTAssertEqual(line.used(as: .tempoAndTransport, byHand: 120), line)
        XCTAssertEqual(line.used(as: .tempo, byHand: 120), TempoLine(tempo: 90, beatsPerSecond: 1.5))
        XCTAssertEqual(line.used(as: .none, byHand: 120), TempoLine(tempo: 120, beatsPerSecond: 2))
    }

    func testTheUseOfTheClockIsSaved() throws {
        var setup = InstrumentSetup()
        XCTAssertEqual(setup.clockUse, .tempoAndTransport)
        setup.clockUse = .tempo
        let data = try PropertyListEncoder().encode(setup)
        XCTAssertEqual(try PropertyListDecoder().decode(InstrumentSetup.self, from: data).clockUse, .tempo)
        // One that an earlier version saved, and one with a choice that this version doesn't know.
        var values = try XCTUnwrap(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        for value in [nil, "position"] as [String?] {
            values["clockUse"] = value
            let read = try PropertyListDecoder().decode(InstrumentSetup.self, from: try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0))
            XCTAssertEqual(read.clockUse, .tempoAndTransport)
        }
    }
}
