import XCTest
import OSCCodec
import TotalMixOSC
import UDPTransport
@testable import BridgeEngine

/// The engine's side of `TotalMixWatch`, with a stand-in for TotalMix FX on this computer's own ports and a clock
/// that the test moves.
final class EngineWatchTests: XCTestCase {
    #if !os(Windows)
    /// TotalMix FX as far as this needs: it counts the times it is asked for its state, and answers while it is on.
    private final class Mixer: @unchecked Sendable {
        let socket: UDPSocket
        private let enginePort: UInt16, lock = NSLock()
        private var count = 0, answers = true

        init(enginePort: UInt16) throws {
            socket = try UDPSocket(listeningOn: 0, localOnly: true)
            self.enginePort = enginePort
            socket.startReceiving { [weak self] bytes, _ in
                guard let self, let packet = try? OSCPacket(decoding: bytes), packet.messages.contains(where: { $0.address == "/sendall" }) else { return }
                self.lock.lock()
                self.count += 1
                let answers = self.answers, channels = 39 + self.count
                self.lock.unlock()
                if answers { self.answer(channels: channels) }
            }
        }

        var asked: Int { lock.lock(); defer { lock.unlock() }; return count }
        var isOn: Bool {
            get { lock.lock(); defer { lock.unlock() }; return answers }
            set { lock.lock(); answers = newValue; lock.unlock() }
        }

        /// Enough channels with a setting that only a whole answer has, so that the engine doesn't ask again, and one more each
        /// time, so that a test can see that the engine has taken the answer.
        func answer(channels: Int) {
            for channel in 0..<channels {
                for (name, value) in [("name", OSCArgument.string("In \(channel)")), ("stereo", .float(0)), ("color", .float(1)), ("mute", .float(0))] {
                    try? socket.send(OSCMessage("/input/\(channel)/\(name)", [value]).encoded(), to: "127.0.0.1", port: enginePort)
                }
            }
        }
    }

    private final class TestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var time = 0.0
        var now: Double {
            get { lock.lock(); defer { lock.unlock() }; return time }
            set { lock.lock(); time = newValue; lock.unlock() }
        }
    }

    private func wait(_ what: String, line: UInt = #line, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, !condition() { Thread.sleep(forTimeInterval: 0.005) }
        XCTAssertTrue(condition(), what, line: line)
    }

    /// Several of the engine's steps, for what must not happen.
    private func letItRun() { Thread.sleep(forTimeInterval: 0.15) }

    private func start() throws -> (engine: BridgeEngine, mixer: Mixer, clock: TestClock) {
        var probe: UDPSocket? = try UDPSocket(listeningOn: 0, localOnly: true)
        let port = try XCTUnwrap(probe?.localPort)
        probe = nil
        let mixer = try Mixer(enginePort: port), clock = TestClock()
        let endpoint = TotalMixEndpoint(host: "127.0.0.1", incomingPort: mixer.socket.localPort, outgoingPort: port)
        let engine = BridgeEngine(settings: BridgeSettings(endpoint: endpoint, rotoPortName: "No such port here"), clock: { clock.now })
        engine.start()
        wait("connected") { engine.status.totalMixAnswering && engine.status.channelCount == 40 }
        letItRun()
        return (engine, mixer, clock)
    }
    #endif

    func testASilentMixerIsAskedAndStaysConnectedIfItAnswers() throws {
        #if os(Windows)
        throw XCTSkip("No UDP sockets on Windows yet")
        #else
        let (engine, mixer, clock) = try start()
        defer { engine.stop() }
        let first = mixer.asked
        XCTAssertEqual(first, 1, "as it starts")
        clock.now = TotalMixWatch.silence - 0.1
        letItRun()
        XCTAssertEqual(mixer.asked, first, "not silent for long enough")
        clock.now = TotalMixWatch.silence
        wait("answered") { mixer.asked == first + 1 && engine.status.channelCount == 41 }
        clock.now += TotalMixWatch.answer + 0.1
        letItRun()
        XCTAssertTrue(engine.status.totalMixAnswering, "it answered")
        XCTAssertEqual(mixer.asked, first + 1, "once for this silence")
        #endif
    }

    func testAMixerThatDoesNotAnswerIsGoneAndComesBack() throws {
        #if os(Windows)
        throw XCTSkip("No UDP sockets on Windows yet")
        #else
        let (engine, mixer, clock) = try start()
        defer { engine.stop() }
        mixer.isOn = false
        let first = mixer.asked
        clock.now = TotalMixWatch.silence
        wait("asked") { mixer.asked > first }
        XCTAssertTrue(engine.status.totalMixAnswering, "it has time to answer")
        clock.now += TotalMixWatch.answer
        XCTAssertFalse(engine.status.totalMixAnswering)
        // It is asked again until it answers.
        let asked = mixer.asked
        clock.now += 2
        wait("asked again") { mixer.asked > asked }
        XCTAssertFalse(engine.status.totalMixAnswering)
        mixer.isOn = true
        clock.now += 2
        wait("back") { engine.status.totalMixAnswering }
        #endif
    }

    func testItIsNotAskedWhileAControlIsMoving() throws {
        #if os(Windows)
        throw XCTSkip("No UDP sockets on Windows yet")
        #else
        let (engine, mixer, clock) = try start()
        defer { engine.stop() }
        let first = mixer.asked
        clock.now = TotalMixWatch.silence - 0.5
        engine.fromRoto([0xBF, 12, 64])
        clock.now = TotalMixWatch.silence + 0.4
        letItRun()
        XCTAssertEqual(mixer.asked, first, "a knob was turned 0.9 s ago")
        clock.now = TotalMixWatch.silence + 0.5
        wait("asked in the pause") { mixer.asked == first + 1 }
        #endif
    }
}
