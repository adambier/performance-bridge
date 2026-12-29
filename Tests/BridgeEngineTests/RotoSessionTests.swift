import XCTest
import InstrumentHost
import OSCCodec
import RotoControl
import RotoDriver
import RotoRelay
import SurfaceCore
import TotalMixOSC
@testable import BridgeEngine

/// A stand-in Roto-Control and a stand-in host around a `RotoSession`, with what each has received.
private struct Rig {
    var hub = SurfaceHub()
    var session: RotoSession
    var now = 0.0
    var device: [UInt8] = []
    var host: [UInt8] = []
    var core = CoreOutput()
    var turns: [KnobTurn] = []
    let id = SurfaceID("roto")
    /// The stand-in instrument.
    let synth = UUID()

    static let pluginMode = sx(0x0B, 0x01, 0x00), mixMode = sx(0x0C, 0x01, 0, 0, 0, 0)
    static let transport = sx(0x0A, 0x0A), dawStarted = sx(0x0A, 0x01)
    static let noPlugins = RotoOutgoing.pluginCount(0).bytes + RotoOutgoing.firstPlugin(0).bytes + RotoOutgoing.pluginDetailsEnd.bytes

    static func sx(_ body: UInt8...) -> [UInt8] { [0xF0, 0x00, 0x22, 0x03, 0x02] + body + [0xF7] }

    init(relays: Bool = true, hostHasMixMode: Bool = false, connect: Bool = true, owner: RotoPluginModeOwner = .program) {
        session = RotoSession(id: id, relays: relays, hostHasMixMode: hostHasMixMode, pluginModeOwner: owner)
        _ = hub.addSurface(id, capabilities: RotoDriver.capabilities, now: 0)
        for channel in 0..<4 {
            _ = hub.handle(.channel(bus: .input, channel: channel, parameter: "name", value: .text("In \(channel)")), now: 0)
        }
        for (channel, name) in [(0, "Main"), (2, "Phones")] {
            _ = hub.handle(.channel(bus: .output, channel: channel, parameter: "name", value: .text(name)), now: 0)
        }
        _ = hub.handle(.other(path: "controlroom/mainout", value: .number(0)), now: 0)
        guard connect else { return }
        _ = session.start(now: 0)
        fromDevice(Self.sx(0x0A, 0x02) + Self.sx(0x0A, 0x0C))
        fromDevice(Self.mixMode)
        wait(1)
        clear()
    }

    mutating func clear() { device = []; host = []; core = CoreOutput(); turns = [] }
    mutating func take(_ step: RotoSessionStep) {
        device += step.toDevice
        host += step.toHost
        core.append(step.core)
        turns += step.turns.map(\.content)
    }
    /// Loads a stand-in instrument with two macros.
    mutating func loadInstrument() {
        take(session.setInstruments([(synth, "Synth")], selected: synth))
        take(session.setInstrumentLoaded(synth, layout: .macros(2)))
        take(session.setInstrumentValues(synth, [0, 0], texts: ["", ""], now: now))
    }
    mutating func setOwner(_ owner: RotoPluginModeOwner) { take(session.setPluginModeOwner(owner, hub: &hub, now: now)) }
    mutating func fromDevice(_ bytes: [UInt8]) { take(session.fromDevice(bytes, hub: &hub, now: now)) }
    mutating func fromHost(_ bytes: [UInt8]) { take(session.fromHost(bytes, hub: &hub, now: now)) }
    mutating func wait(_ seconds: Double) {
        for _ in 0..<Int((seconds * 100).rounded()) {
            now += 0.01
            _ = hub.tick(now: now)
            take(session.tick(hub: &hub, now: now))
        }
    }
    /// TotalMix FX changes something, and the hub's updates go out as the engine sends them.
    mutating func totalMix(_ event: TotalMixEvent) {
        let output = hub.handle(event, now: now)
        for (surface, updates) in output.updates where surface == id { device += session.render(updates, hub: hub, now: now) }
    }
    func deviceHas(_ message: [UInt8]) -> Bool { contains(device, message) }
    func contains(_ bytes: [UInt8], _ part: [UInt8]) -> Bool {
        guard !part.isEmpty, bytes.count >= part.count else { return false }
        return (0...(bytes.count - part.count)).contains { Array(bytes[$0..<($0 + part.count)]) == part }
    }
    /// Whether the driver has drawn its page: the first channel's name is on its way to the device.
    var pageDrawn: Bool { contains(device, Array("In 0".utf8)) }
}

final class RotoSessionTests: XCTestCase {
    private let rename = TotalMixEvent.channel(bus: .input, channel: 0, parameter: "name", value: .text("Renamed"))

    func testWithoutARelayTheDriverAnswersPluginModeAsBefore() {
        var rig = Rig(relays: false)
        rig.fromDevice(Rig.pluginMode)
        XCTAssertEqual(rig.device, Rig.noPlugins)
        XCTAssertEqual(rig.host, [])
        rig.fromHost(Rig.dawStarted)
        XCTAssertEqual(rig.host, [], "no relay, no host")
        rig.clear()
        rig.fromDevice(Rig.mixMode)
        XCTAssertTrue(rig.pageDrawn)
    }

    func testMixModeStaysWithTheDriverWhileAHostTalks() {
        var rig = Rig()
        rig.fromHost(Rig.dawStarted + Rig.sx(0x0B, 0x02, 0x03) + [0xBF, 12, 0x40])
        XCTAssertEqual(rig.device, [], "nothing of the host's reaches the device")
        XCTAssertEqual(rig.host, [], "and it isn't told of MIX mode")
        rig.fromDevice([0xBF, 20, 0x7F])
        XCTAssertEqual(rig.core.messages.count, 1, "a mute goes to TotalMix FX")
        XCTAssertEqual(rig.host, [])
    }

    func testPluginModeGoesToAHostAndTheDriverHoldsItsOutput() {
        var rig = Rig()
        rig.fromHost(Rig.dawStarted)
        rig.fromDevice(Rig.pluginMode)
        XCTAssertEqual(rig.host, Rig.pluginMode)
        XCTAssertEqual(rig.device, [], "the driver leaves the answer to the host")
        let list = Rig.sx(0x0B, 0x02, 0x01)
        rig.fromHost(list + [0xBF, 12, 0x40])
        XCTAssertEqual(rig.device, list + [0xBF, 12, 0x40])
        rig.clear()
        rig.totalMix(rename)
        rig.wait(3)
        XCTAssertEqual(rig.device, [], "no page, light, or late answer of the driver's")
        rig.fromDevice([0xBF, 12, 0x22, 0xBF, 44, 0x01, 0xBF, 20, 0x7F])
        XCTAssertEqual(rig.host, [0xBF, 12, 0x22, 0xBF, 44, 0x01, 0xBF, 20, 0x7F])
        XCTAssertEqual(rig.core.messages, [], "knobs and switches don't reach TotalMix FX")
    }

    func testBackInMixModeTheDriverDrawsWhatChangedMeanwhile() {
        var rig = Rig()
        rig.fromHost(Rig.dawStarted)
        for round in 0..<3 {
            rig.fromDevice(Rig.pluginMode)
            rig.fromHost(Rig.sx(0x0B, 0x02, 0x01))
            rig.totalMix(.channel(bus: .input, channel: 1, parameter: "name", value: .text("New \(round)")))
            rig.clear()
            rig.fromDevice(Rig.mixMode)
            rig.wait(0.2)
            XCTAssertTrue(rig.pageDrawn, "round \(round)")
            XCTAssertTrue(rig.deviceHas(Array("New \(round)".utf8)))
            XCTAssertEqual(rig.host, [], "the host isn't told")
            rig.clear()
            rig.fromHost([0xBF, 12, 0x11])
            XCTAssertEqual(rig.device, [])
        }
    }

    func testTheHostsTrackPageIsReplayedOnComingBack() {
        var rig = Rig()
        let count = Rig.sx(0x0A, 0x04, 0x00, 0x02)
        rig.fromHost(count)
        rig.fromDevice(Rig.pluginMode)
        XCTAssertEqual(rig.device, count)
    }

    func testWithNoHostTheDriverAnswersAtOnceAndALateHostTakesOver() {
        var rig = Rig()
        rig.fromDevice(Rig.pluginMode)
        XCTAssertEqual(rig.device, Rig.noPlugins)
        XCTAssertEqual(rig.host, Rig.pluginMode, "passed on in case someone listens")
        rig.wait(3)
        XCTAssertEqual(rig.device, Rig.noPlugins, "answered once")
        rig.clear()
        rig.fromHost(Rig.dawStarted)
        XCTAssertEqual(rig.host, Rig.pluginMode, "a host that starts now is told the mode")
        rig.fromHost(Rig.sx(0x0B, 0x02, 0x01))
        XCTAssertEqual(rig.device, Rig.sx(0x0B, 0x02, 0x01))
    }

    func testAHostThatIsGoneIsAnsweredForAfterTheTimeout() {
        var rig = Rig()
        rig.fromHost(Rig.sx(0x0A, 0x04, 0x00, 0x02))
        XCTAssertTrue(rig.session.hostAnswers)
        rig.fromDevice(Rig.pluginMode)
        rig.clear()
        rig.wait(RotoSession.hostTimeout - 0.05)
        XCTAssertEqual(rig.device, [])
        rig.wait(0.1)
        XCTAssertEqual(rig.device, Rig.noPlugins)
        XCTAssertFalse(rig.session.hostAnswers)
        rig.fromDevice(Rig.mixMode)
        rig.clear()
        rig.fromDevice(Rig.pluginMode)
        XCTAssertEqual(rig.device, Rig.noPlugins, "its old track page is forgotten")
    }

    func testEveryUnansweredMessageIsAnsweredForAGoneHost() {
        var rig = Rig()
        rig.fromHost(Rig.dawStarted)
        rig.fromDevice(Rig.pluginMode)
        rig.wait(0.5)
        rig.fromDevice(Rig.transport)
        rig.clear()
        rig.wait(1)
        XCTAssertTrue(rig.deviceHas(Rig.noPlugins))
        XCTAssertTrue(rig.deviceHas(RotoOutgoing.transportStatus(RotoTransportStatus()).bytes))
    }

    func testWithNoHostTheRestOfPluginModeIsAsWithoutARelay() {
        var plain = Rig(relays: false), relayed = Rig()
        for message in [Rig.pluginMode, Rig.sx(0x0C, 0x07, 0x00), Rig.sx(0x0A, 0x09, 0x00, 0x02), Rig.mixMode] {
            plain.fromDevice(message)
            relayed.fromDevice(message)
        }
        XCTAssertFalse(plain.device.isEmpty)
        XCTAssertEqual(relayed.device, plain.device)
    }

    func testOtherMIDIOnThePortIsNoHost() {
        var rig = Rig()
        rig.fromHost([0xFE, 0xF8, 0xBF, 12, 0x40])
        XCTAssertFalse(rig.session.hostAnswers)
        rig.fromDevice(Rig.pluginMode)
        XCTAssertEqual(rig.device, Rig.noPlugins, "answered at once")
    }

    func testLeavingPluginModeBeforeTheTimeoutLeavesMixModeAlone() {
        for mix in [false, true] {
            var rig = Rig(hostHasMixMode: mix)
            rig.fromHost(Rig.dawStarted)
            rig.fromDevice(Rig.pluginMode)
            rig.fromDevice(Rig.mixMode)
            rig.wait(0.2)
            rig.clear()
            rig.wait(2)
            XCTAssertFalse(rig.deviceHas(Rig.noPlugins), "host has MIX mode: \(mix)")
        }
    }

    func testTransportGoesToTheHostFromMixModeOrIsAnsweredByTheDriver() {
        var rig = Rig()
        let status = RotoOutgoing.transportStatus(RotoTransportStatus()).bytes
        rig.fromDevice(Rig.transport)
        XCTAssertEqual(rig.device, status, "no host: the driver's answer, as before")
        rig.fromDevice(Rig.mixMode)
        rig.fromHost(Rig.dawStarted)
        rig.clear()
        rig.fromDevice(Rig.transport)
        XCTAssertEqual(rig.host, Rig.transport)
        XCTAssertEqual(rig.device, [])
        rig.fromHost(status)
        rig.fromDevice([0xBF, 28, 0x7F])
        XCTAssertEqual(rig.host, Rig.transport + [0xBF, 28, 0x7F])
        XCTAssertEqual(rig.device, status)
        rig.clear()
        rig.fromHost([0xBF, 28, 0x7F, 0xBF, 12, 0x7F])
        XCTAssertEqual(rig.device, [0xBF, 28, 0x7F], "its lights, but not its knobs")
        rig.fromDevice([0xBF, 20, 0x7F])
        XCTAssertEqual(rig.core.messages.count, 1, "the mutes are still TotalMix FX's")
        rig.core = CoreOutput()
        rig.fromDevice([0xBF, 12, 0x20, 0xBF, 44, 0x00])
        rig.wait(0.1)
        XCTAssertFalse(rig.core.messages.isEmpty, "and so are the knobs, if the device sends them")
    }

    /// The device says SET PLUGIN MODE right after CONNECTED, here in one delivery.
    func testARestartInPluginModeEndsWithTheHost() {
        var rig = Rig()
        rig.fromHost(Rig.dawStarted)
        rig.fromDevice(Rig.pluginMode)
        rig.fromHost(Rig.sx(0x0B, 0x02, 0x01))
        rig.clear()
        rig.fromDevice(Rig.sx(0x0A, 0x02) + Rig.sx(0x0A, 0x0C) + Rig.pluginMode)
        XCTAssertTrue(rig.session.isInPluginMode)
        XCTAssertEqual(rig.host, Rig.pluginMode)
        rig.fromHost(Rig.sx(0x0B, 0x02, 0x01))
        rig.clear()
        rig.totalMix(rename)
        rig.wait(3)
        XCTAssertEqual(rig.device, [])
    }

    func testUnpluggingKeepsTheHostAndStartsAgain() {
        var rig = Rig()
        rig.fromHost(Rig.sx(0x0A, 0x04, 0x00, 0x02))
        rig.fromDevice(Rig.pluginMode)
        rig.session.disconnect()
        XCTAssertFalse(rig.session.isInPluginMode)
        rig.wait(3)
        rig.clear()
        XCTAssertEqual(rig.session.start(now: rig.now), RotoOutgoing.dawStarted.bytes)
        rig.fromDevice(Rig.sx(0x0A, 0x02) + Rig.sx(0x0A, 0x0C) + Rig.pluginMode)
        XCTAssertTrue(rig.deviceHas(Rig.sx(0x0A, 0x04, 0x00, 0x02)), "the host's track page, over the driver's")
    }

    func testMixModeCanGoToTheHostAndComeBack() {
        var rig = Rig()
        rig.fromHost(Rig.dawStarted)
        rig.clear()
        rig.take(rig.session.setHostHasMixMode(true, hub: &rig.hub, now: rig.now))
        XCTAssertEqual(rig.host, Rig.mixMode, "the host is told the mode, to draw its page")
        let count = Rig.sx(0x0A, 0x04, 0x00, 0x02)
        rig.fromHost(count)
        rig.totalMix(rename)
        rig.wait(1)
        rig.fromDevice([0xBF, 20, 0x7F])
        XCTAssertEqual(rig.device, count, "the driver holds its output")
        XCTAssertEqual(rig.core.messages, [])
        rig.clear()
        rig.take(rig.session.setHostHasMixMode(false, hub: &rig.hub, now: rig.now))
        rig.wait(0.2)
        XCTAssertTrue(rig.deviceHas(Array("Renamed".utf8)), "the driver draws its page")
        XCTAssertEqual(rig.host, [])
    }

    func testConnectingWithMixModeAtTheHostDrawsNoPage() {
        var rig = Rig(hostHasMixMode: true, connect: false)
        _ = rig.session.start(now: 0)
        rig.fromHost(Rig.dawStarted)
        rig.clear()
        rig.fromDevice(Rig.sx(0x0A, 0x02) + Rig.sx(0x0A, 0x0C))
        rig.wait(1)
        XCTAssertFalse(rig.pageDrawn)
        XCTAssertEqual(rig.host, Rig.mixMode + Self.ping, "the host is told, though the device says nothing in MIX mode, and asked if it is there")
    }

    /// A knob held in MIX mode when PLUGIN mode takes over: its release goes to the host, and
    /// back in MIX mode TotalMix FX moves the knob again.
    func testAKnobHeldWhenTheHostTakesOverMovesAgainInMixMode() {
        for relays in [false, true] {
            var rig = Rig(relays: relays)
            rig.fromDevice([0xBF, 52, 0x7F])
            rig.fromDevice(Rig.pluginMode)
            rig.fromDevice([0xBF, 52, 0x00])
            rig.fromDevice(Rig.mixMode)
            rig.wait(1)
            rig.clear()
            rig.totalMix(.mix(bus: .input, channel: 0, output: 0, parameter: "faderlin", value: .number(0.5)))
            rig.wait(0.5)
            XCTAssertTrue(rig.deviceHas([0xBF, 12]), "the knob moves; relay: \(relays)")
        }
    }

    // MARK: The app's own instrument

    private let onePlugin = RotoOutgoing.pluginCount(1).bytes

    func testTheAppsInstrumentAnswersPluginModeAndIsToldWhenItEnds() {
        for relays in [false, true] {
            var rig = Rig(relays: relays, owner: .instruments)
            rig.loadInstrument()
            XCTAssertEqual(rig.device, [], "MIX mode is not touched")
            rig.fromDevice(Rig.pluginMode)
            XCTAssertTrue(rig.deviceHas(onePlugin))
            XCTAssertTrue(rig.session.pages.isInPluginMode)
            XCTAssertTrue(rig.session.isInPluginMode)
            rig.clear()
            rig.totalMix(rename)
            rig.wait(3)
            XCTAssertEqual(rig.device, [], "the driver holds its output, and nothing is answered late")
            // A knob counts only once the device has asked for it (CONTROL MAPPED).
            rig.fromDevice([0xBF, 12, 0x20, 0xBF, 44, 0x00])
            XCTAssertEqual(rig.turns.map(\.knob), [])
            rig.fromDevice([0xF0, 0x00, 0x22, 0x03, 0x02, 0x0B, 0x0B, 0, 1, 1, 2, 3, 4, 5, 6, 0, 0, 1, 0xF7])
            rig.fromDevice([0xBF, 12, 0x40, 0xBF, 44, 0x00])
            XCTAssertEqual(rig.turns.map(\.knob), [0])
            XCTAssertEqual(rig.core.messages, [], "TotalMix FX hears nothing of it")
            rig.clear()
            rig.fromDevice(Rig.mixMode)
            rig.wait(0.2)
            XCTAssertFalse(rig.session.pages.isInPluginMode)
            XCTAssertTrue(rig.pageDrawn || rig.deviceHas(Array("Renamed".utf8)))
            rig.clear()
            rig.take(rig.session.setInstrumentPreset(rig.synth, name: "Glass", labels: ["Shine"]))
            rig.take(rig.session.setInstrumentValues(rig.synth, [1, 1], texts: ["", ""], now: rig.now))
            XCTAssertEqual(rig.device, [], "nothing in MIX mode")
            rig.fromDevice([0xBF, 20, 0x7F])
            XCTAssertEqual(rig.core.messages.count, 1, "the mutes are TotalMix FX's")
            XCTAssertEqual(rig.host, [], "the program is told nothing")
        }
    }

    func testLearnOnTheDeviceAssignsAKnob() {
        var rig = Rig(owner: .instruments)
        rig.loadInstrument()
        rig.fromDevice(Rig.pluginMode)
        XCTAssertEqual(rig.session.fromDevice(Rig.sx(0x0B, 0x09, 0x01), hub: &rig.hub, now: rig.now).learning, true)
        let control = PluginControl(number: 70, name: "Cutoff")
        XCTAssertFalse(rig.session.offerInstrumentControl(rig.synth, control, value: 0.5).toDevice.isEmpty)
        let step = rig.session.fromDevice(Rig.sx(0x0B, 0x11, 0x00, 0x05), hub: &rig.hub, now: rig.now)
        XCTAssertEqual(step.learnedKnob, OfInstrument(id: rig.synth, content: LearnedKnob(knob: 5, control: control)))
        XCTAssertEqual(step.pageRound, 1)
        let end = rig.session.fromDevice(Rig.sx(0x0B, 0x09, 0x00), hub: &rig.hub, now: rig.now)
        XCTAssertEqual(end.learning, false)
        XCTAssertNil(end.pageRound, "said once")
        XCTAssertFalse(end.toDevice.isEmpty, "the page is listed again")
    }

    func testAPickOnTheDeviceGivesTheKnobsToAnotherInstrument() {
        var rig = Rig(owner: .instruments)
        rig.loadInstrument()
        let other = UUID()
        rig.take(rig.session.setInstruments([(rig.synth, "Synth"), (other, "Organ")], selected: rig.synth))
        rig.take(rig.session.setInstrumentLoaded(other, layout: .macros(2)))
        rig.take(rig.session.setInstrumentValues(other, [0, 0], texts: ["", ""], now: rig.now))
        rig.fromDevice(Rig.pluginMode)
        XCTAssertTrue(rig.deviceHas(RotoOutgoing.pluginCount(2).bytes))
        let step = rig.session.fromDevice(Rig.sx(0x0B, 0x07, 0x01), hub: &rig.hub, now: rig.now)
        XCTAssertEqual(step.chosenInstrument, other)
        XCTAssertTrue(rig.contains(step.toDevice, RotoOutgoing.dawSelectPlugin(index: 1, macroPage: 0, force: false).bytes))
        rig.fromDevice([0xF0, 0x00, 0x22, 0x03, 0x02, 0x0B, 0x0B, 0, 1, 1, 2, 3, 4, 5, 6, 0, 0, 1, 0xF7])
        XCTAssertEqual(rig.session.fromDevice([0xBF, 12, 0x01, 0xBF, 44, 0x00], hub: &rig.hub, now: rig.now).turns.map(\.id), [other])
    }

    func testAnInstrumentThatEndsLeavesABlankPage() {
        var rig = Rig(owner: .instruments)
        rig.loadInstrument()
        rig.fromDevice(Rig.pluginMode)
        rig.clear()
        rig.take(rig.session.setInstrumentLoaded(rig.synth, layout: nil))
        XCTAssertTrue(rig.deviceHas(Rig.noPlugins))
        rig.clear()
        rig.loadInstrument()
        XCTAssertTrue(rig.deviceHas(onePlugin), "loaded again")
    }

    /// The transport switches are the program's while the app's instrument has PLUGIN mode, and nothing else is.
    func testTheTransportSwitchesGoToTheProgramWhileTheInstrumentHasPluginMode() {
        let status = RotoOutgoing.transportStatus(RotoTransportStatus()).bytes
        for mode in [Rig.mixMode, Rig.pluginMode] {
            var rig = Rig(owner: .instruments)
            rig.loadInstrument()
            rig.fromDevice(mode)
            rig.wait(0.2)
            rig.clear()
            rig.fromDevice(Rig.transport)
            XCTAssertEqual(rig.device, status, "no program: the driver's answer")
            rig.fromDevice(mode)
            rig.fromHost(Rig.dawStarted)
            rig.wait(0.2)
            rig.clear()
            rig.fromDevice(Rig.transport)
            XCTAssertEqual(rig.host, Rig.transport)
            XCTAssertEqual(rig.device, [])
            rig.fromHost(status + [0xBF, 28, 0x7F, 0xBF, 12, 0x11, 0xBF, 20, 0x7F] + Rig.sx(0x0B, 0x02, 0x03))
            XCTAssertEqual(rig.device, status + [0xBF, 28, 0x7F], "its status and lights only")
            rig.clear()
            rig.fromDevice([0xBF, 28, 0x7F, 0xBF, 28, 0x00])
            XCTAssertEqual(rig.host, [0xBF, 28, 0x7F, 0xBF, 28, 0x00])
            rig.fromDevice(mode)
            rig.clear()
            rig.fromDevice([0xBF, 28, 0x7F])
            rig.fromHost([0xBF, 28, 0x7F])
            XCTAssertEqual(rig.host + rig.device, [], "until the switches are no longer shown")
        }
    }

    func testAGoneProgramsTransportIsAnsweredWhileTheInstrumentHasPluginMode() {
        var rig = Rig(owner: .instruments)
        rig.loadInstrument()
        rig.fromHost(Rig.dawStarted)
        rig.fromDevice(Rig.pluginMode)
        rig.fromDevice(Rig.transport)
        rig.clear()
        rig.wait(RotoSession.hostTimeout + 0.1)
        XCTAssertEqual(rig.device, RotoOutgoing.transportStatus(RotoTransportStatus()).bytes)
        XCTAssertTrue(rig.session.pages.isInPluginMode)
    }

    func testUnpluggingInPluginModeEndsThePage() {
        var rig = Rig(owner: .instruments)
        rig.loadInstrument()
        rig.fromDevice(Rig.pluginMode)
        rig.session.disconnect()
        XCTAssertFalse(rig.session.pages.isInPluginMode)
        _ = rig.session.start(now: rig.now)
        rig.clear()
        rig.fromDevice(Rig.sx(0x0A, 0x02) + Rig.sx(0x0A, 0x0C) + Rig.pluginMode)
        XCTAssertTrue(rig.deviceHas(onePlugin))
    }

    func testPluginModeGoesFromTheInstrumentToAProgramAndBack() {
        var rig = Rig(owner: .instruments)
        rig.loadInstrument()
        let tracks = Rig.sx(0x0A, 0x04, 0x00, 0x02)
        rig.fromHost(Rig.dawStarted + tracks + Rig.sx(0x0B, 0x02, 0x03))
        XCTAssertEqual(rig.host, [], "a program on the port isn't told that the device is there")
        rig.fromDevice(Rig.pluginMode)
        rig.clear()
        rig.fromHost(Rig.sx(0x0B, 0x02, 0x03) + [0xBF, 12, 0x11])
        XCTAssertEqual(rig.device, [], "nor does it reach the device")

        rig.setOwner(.program)
        XCTAssertEqual(rig.host, Rig.pluginMode, "what a program is sent when the device enters PLUGIN mode")
        XCTAssertEqual(rig.device, tracks, "with its own track page")
        rig.clear()
        rig.fromHost(Rig.sx(0x0B, 0x02, 0x01))
        rig.fromDevice([0xBF, 12, 0x22, 0xBF, 44, 0x01])
        XCTAssertEqual(rig.device, Rig.sx(0x0B, 0x02, 0x01))
        XCTAssertEqual(rig.host, [0xBF, 12, 0x22, 0xBF, 44, 0x01])
        XCTAssertTrue(rig.turns.isEmpty)
        rig.clear()
        rig.take(rig.session.setInstrumentValues(rig.synth, [1, 1], texts: ["", ""], now: rig.now))
        rig.take(rig.session.setInstrumentPreset(rig.synth, name: "Glass", labels: ["Shine"]))
        XCTAssertEqual(rig.device, [], "the instrument is held back")

        rig.setOwner(.instruments)
        XCTAssertTrue(rig.deviceHas(onePlugin))
        XCTAssertTrue(rig.deviceHas(Array("Glass".utf8)), "with what changed meanwhile")
        XCTAssertEqual(rig.host, [])
        rig.wait(3)
        XCTAssertFalse(rig.deviceHas(Rig.noPlugins), "no late answer in the program's place")
    }

    func testThePresetsNameIsBlankedForTheNextOwner() {
        let blank = RotoOutgoing.currentTrackName("").bytes
        // In PLUGIN mode: at once.
        var rig = Rig(owner: .instruments)
        rig.loadInstrument()
        rig.take(rig.session.setInstrumentPreset(rig.synth, name: "Glass", labels: []))
        rig.fromDevice(Rig.pluginMode)
        rig.clear()
        rig.setOwner(.program)
        XCTAssertEqual(rig.device, blank + Rig.noPlugins)
        rig.clear()
        rig.fromDevice(Rig.pluginMode)
        XCTAssertEqual(rig.device, Rig.noPlugins, "once")

        // In MIX mode: when PLUGIN mode is next entered.
        rig.setOwner(.instruments)
        rig.fromDevice(Rig.mixMode)
        rig.clear()
        rig.setOwner(.program)
        XCTAssertFalse(rig.deviceHas(blank))
        rig.fromDevice(Rig.pluginMode)
        XCTAssertTrue(rig.deviceHas(blank))
        XCTAssertEqual(rig.host, Rig.pluginMode, "the program is sent nothing more")
    }

    func testChangingTheOwnerInMixModeSendsNothing() {
        var rig = Rig()
        rig.loadInstrument()
        rig.fromHost(Rig.dawStarted)
        for owner in [RotoPluginModeOwner.instruments, .program, .instruments] { rig.setOwner(owner) }
        XCTAssertEqual(rig.device, [])
        XCTAssertEqual(rig.host, [])
        rig.fromDevice(Rig.pluginMode)
        XCTAssertTrue(rig.deviceHas(onePlugin))
    }

    func testWithNoProgramOnThePortTheDriverAnswersAfterAChangeOfOwner() {
        var rig = Rig(owner: .instruments)
        rig.loadInstrument()
        rig.fromDevice(Rig.pluginMode)
        rig.clear()
        rig.setOwner(.program)
        XCTAssertEqual(rig.device, Rig.noPlugins)
    }

    /// MIX mode, PLUGIN mode, and the transport switches each have an owner of their own.
    func testAProgramHasMixModeWhileTheInstrumentHasPluginMode() {
        var rig = Rig(hostHasMixMode: true, owner: .instruments)
        rig.loadInstrument()
        rig.fromHost(Rig.dawStarted)
        rig.clear()
        XCTAssertTrue(rig.session.hostHasMixMode)
        rig.fromDevice([0xBF, 20, 0x7F])
        XCTAssertEqual(rig.host, [0xBF, 20, 0x7F])
        XCTAssertEqual(rig.core.messages, [], "nothing for TotalMix FX")
        rig.clear()
        rig.fromDevice(Rig.pluginMode)
        XCTAssertTrue(rig.deviceHas(onePlugin))
        XCTAssertEqual(rig.host, [], "the program isn't told of PLUGIN mode")
        rig.clear()
        rig.fromHost([0xBF, 12, 0x11] + Rig.sx(0x0A, 0x04, 0x00, 0x02))
        XCTAssertEqual(rig.device, [], "and its MIX page stays off the instrument's")
        rig.fromDevice(Rig.mixMode)
        XCTAssertFalse(rig.session.pages.isInPluginMode)
        XCTAssertEqual(rig.host, Rig.mixMode, "the program draws MIX mode again")
        rig.totalMix(rename)
        rig.wait(1)
        XCTAssertEqual(rig.device, [])
        rig.setOwner(.program)
        rig.setOwner(.instruments)
        XCTAssertTrue(rig.session.hostHasMixMode, "PLUGIN mode's owner doesn't touch it")
        XCTAssertEqual(rig.device, [])
    }

    // MARK: Both arrow buttons

    private static let mixTracks = Rig.sx(0x0C, 0x05, 0x00), mixReturns = Rig.sx(0x0C, 0x05, 0x01)

    private func arrowsRig(owner: RotoPluginModeOwner = .program, host: Bool = true) -> Rig {
        var rig = Rig(owner: owner)
        rig.take(rig.session.setArrowsChooseMixer(true, hub: &rig.hub, now: rig.now))
        if host { rig.fromHost(Rig.dawStarted) }
        rig.clear()
        return rig
    }

    func testBothArrowsGiveMixModeToTheProgramAndBack() {
        for owner in [RotoPluginModeOwner.program, .instruments] {
            var rig = arrowsRig(owner: owner)
            for round in 0..<2 {
                rig.clear()
                let given = rig.session.fromDevice(Self.mixReturns, hub: &rig.hub, now: rig.now)
                XCTAssertNil(given.hostHasMixMode, "not reported until the program answers")
                XCTAssertTrue(rig.session.hostHasMixMode, "round \(round)")
                XCTAssertEqual(given.toHost, Rig.mixMode, "the program is told of its tracks, not of its returns")
                XCTAssertEqual(given.toDevice, [])
                let count = Rig.sx(0x0A, 0x04, 0x00, 0x02)
                let answered = rig.session.fromHost(count, hub: &rig.hub, now: rig.now)
                XCTAssertEqual(answered.hostHasMixMode, true)
                rig.take(answered)
                rig.totalMix(rename)
                rig.wait(3)
                XCTAssertEqual(rig.device, count, "the program answered, so it keeps MIX mode")
                rig.fromDevice([0xBF, 20, 0x7F])
                XCTAssertEqual(rig.core.messages, [])
                rig.clear()
                let back = rig.session.fromDevice(Self.mixTracks, hub: &rig.hub, now: rig.now)
                XCTAssertEqual(back.hostHasMixMode, false)
                XCTAssertEqual(back.toHost, [])
                rig.take(back)
                rig.wait(0.2)
                XCTAssertTrue(rig.deviceHas(Array("Renamed".utf8)), "TotalMix FX's page")
                rig.fromDevice([0xBF, 20, 0x7F])
                XCTAssertEqual(rig.core.messages.count, 1)
            }
        }
    }

    func testTheProgramIsNeverToldOfTheReturnTracksWhileTheArrowsChooseTheMixer() {
        var rig = arrowsRig()
        rig.fromDevice(Self.mixReturns)
        rig.fromHost(Rig.sx(0x0A, 0x04, 0x00, 0x02))
        rig.fromDevice(Rig.pluginMode)
        rig.clear()
        rig.fromDevice(Rig.sx(0x0C, 0x01, 0x01, 0x02, 0x00, 0x03))
        XCTAssertEqual(rig.host, Rig.sx(0x0C, 0x01, 0x00, 0x02, 0x00, 0x03))
        rig.take(rig.session.setArrowsChooseMixer(false, hub: &rig.hub, now: rig.now))
        rig.clear()
        rig.fromDevice(Self.mixReturns)
        XCTAssertEqual(rig.host, Self.mixReturns, "without the shortcut the press is the program's own")
        XCTAssertTrue(rig.session.hostHasMixMode)
    }

    /// An accidental press must not leave a mixer with nobody behind it.
    func testTheArrowsLeaveMixModeWithTotalMixFXWhileNoProgramAnswers() {
        var rig = arrowsRig(host: false)
        rig.fromDevice(Self.mixReturns)
        XCTAssertFalse(rig.session.hostHasMixMode)
        XCTAssertEqual(rig.host, [])
        rig.fromDevice([0xBF, 20, 0x7F])
        XCTAssertEqual(rig.core.messages.count, 1)

        // One that was heard and is gone.
        rig = arrowsRig()
        rig.fromDevice(Self.mixReturns)
        XCTAssertTrue(rig.session.hostHasMixMode)
        rig.wait(RotoSession.hostTimeout - 0.05)
        XCTAssertTrue(rig.session.hostHasMixMode)
        rig.clear()
        rig.wait(0.3)
        XCTAssertFalse(rig.session.hostHasMixMode)
        XCTAssertFalse(rig.session.hostAnswers)
        XCTAssertTrue(rig.pageDrawn)
    }

    /// MIX mode kept with a program from the last launch, which isn't running now.
    func testAPressAlwaysBringsTotalMixFXBackWithoutAProgram() {
        for set in [Self.mixReturns, Self.mixTracks] {
            var rig = Rig(hostHasMixMode: true)
            rig.take(rig.session.setArrowsChooseMixer(true, hub: &rig.hub, now: rig.now))
            rig.fromDevice([0xBF, 20, 0x7F])
            XCTAssertEqual(rig.core.messages, [], "the user's choice stands until then")
            rig.fromDevice(set)
            rig.wait(RotoSession.hostTimeout + 0.1)
            XCTAssertFalse(rig.session.hostHasMixMode)
            rig.fromDevice([0xBF, 20, 0x7F])
            XCTAssertEqual(rig.core.messages.count, 1)
        }
    }

    private static let ping = Rig.sx(0x0A, 0x02), pong = Rig.sx(0x0A, 0x03, 0x02)

    /// Lets `seconds` pass with a program that answers each PING DAW, as the Bitwig Studio extension does.
    private func waitAnswering(_ rig: inout Rig, _ seconds: Int) {
        for _ in 0..<(seconds * 10) {
            rig.host = []
            rig.wait(0.1)
            if rig.contains(rig.host, Self.ping) { rig.fromHost(Self.pong + Rig.sx(0x0C, 0x0B, 0x2F, 0x73)) }
        }
    }

    func testAProgramThatQuitsLosesMixMode() {
        for byArrows in [true, false] {
            var rig = arrowsRig()
            if byArrows {
                rig.fromDevice(Self.mixReturns)
            } else {
                rig.take(rig.session.setHostHasMixMode(true, hub: &rig.hub, now: rig.now))
            }
            waitAnswering(&rig, 60)
            XCTAssertTrue(rig.session.hostHasMixMode, "it answers, so it keeps MIX mode")
            XCTAssertEqual(rig.device, [], "neither its answer nor its meter thresholds reach the device")
            rig.wait(5)
            XCTAssertTrue(rig.session.hostHasMixMode, "a few seconds' silence is no sign")
            rig.wait(3.5)
            XCTAssertFalse(rig.session.hostHasMixMode)
            XCTAssertFalse(rig.session.hostAnswers)
            XCTAssertTrue(rig.pageDrawn)
            rig.clear()
            rig.fromDevice([0xBF, 20, 0x7F])
            XCTAssertEqual(rig.core.messages.count, 1, "the knobs' switches are TotalMix FX's again")
            rig.wait(10)
            XCTAssertEqual(rig.host, [], "no more pings")
        }
    }

    func testTheEndOfAProgramIsReportedOnce() {
        var rig = arrowsRig()
        rig.fromDevice(Self.mixReturns)
        waitAnswering(&rig, 4)
        var reports: [Bool] = []
        for _ in 0..<200 {
            rig.now += 0.1
            if let hasIt = rig.session.tick(hub: &rig.hub, now: rig.now).hostHasMixMode { reports.append(hasIt) }
        }
        XCTAssertEqual(reports, [false])
    }

    /// Any Roto-Control SysEx message shows that it is there, and one that has never answered PING DAW is not judged by it.
    func testOnlyAnUnansweredPingCountsAgainstAProgram() {
        var rig = arrowsRig()
        rig.fromDevice(Self.mixReturns)
        rig.fromHost(Rig.sx(0x0A, 0x04, 0x00, 0x02))
        rig.wait(30)
        XCTAssertTrue(rig.session.hostHasMixMode, "it has never answered one")
        rig.fromHost(Self.pong)
        for _ in 0..<10 {
            rig.wait(3)
            rig.fromHost(Rig.sx(0x0A, 0x04, 0x00, 0x02))
        }
        XCTAssertTrue(rig.session.hostHasMixMode, "it still talks")
    }

    /// It quit unnoticed while TotalMix FX had MIX mode, and Settings then gives it MIX mode.
    func testAChoiceInSettingsIsUndoneForAProgramThatHasQuit() {
        var rig = arrowsRig()
        rig.wait(60)
        rig.take(rig.session.setHostHasMixMode(true, hub: &rig.hub, now: rig.now))
        rig.wait(RotoSession.hostTimeout + 0.1)
        XCTAssertFalse(rig.session.hostHasMixMode)
        XCTAssertFalse(rig.session.hostAnswers)
    }

    func testAProgramThatIsHeardAgainWaitsToBeGivenMixMode() {
        var rig = arrowsRig()
        rig.fromDevice(Self.mixReturns)
        waitAnswering(&rig, 4)
        rig.wait(9)
        XCTAssertFalse(rig.session.hostHasMixMode)
        rig.fromHost(Self.pong)
        XCTAssertFalse(rig.session.hostHasMixMode)
        rig.fromDevice(Self.mixTracks)
        XCTAssertFalse(rig.session.hostHasMixMode, "the device still showed the DAW's track set")
        rig.fromDevice(Self.mixReturns)
        XCTAssertTrue(rig.session.hostHasMixMode)
    }

    func testANewProgramIsNotJudgedByTheLastOnesAnswers() {
        var rig = arrowsRig()
        rig.fromDevice(Self.mixReturns)
        waitAnswering(&rig, 4)
        rig.fromHost(Rig.dawStarted)
        rig.wait(30)
        XCTAssertTrue(rig.session.hostHasMixMode)
    }

    /// The Mac slept: the time that passed is not the program's.
    func testALongGapDoesNotCountAgainstAProgram() {
        var rig = arrowsRig()
        rig.fromDevice(Self.mixReturns)
        waitAnswering(&rig, 4)
        rig.now += 3600
        waitAnswering(&rig, 10)
        XCTAssertTrue(rig.session.hostHasMixMode)
    }

    func testNoPingsWhileTotalMixFXHasMixMode() {
        var rig = arrowsRig()
        rig.wait(10)
        XCTAssertEqual(rig.host, [])
        rig = Rig(hostHasMixMode: true)
        rig.wait(10)
        XCTAssertEqual(rig.host, [], "nor to a program that was never heard")
        XCTAssertTrue(rig.session.hostHasMixMode, "the user's choice stands")
    }

    /// The program quits, and PLUGIN mode or the transport switches are asked for before that is noticed.
    func testAProgramThatQuitsLosesMixModeInPluginModeToo() {
        for message in [Rig.pluginMode, Rig.transport] {
            var rig = arrowsRig()
            rig.fromDevice(Self.mixReturns)
            waitAnswering(&rig, 4)
            rig.fromDevice(message)
            rig.wait(9)
            XCTAssertFalse(rig.session.hostHasMixMode)
            rig.clear()
            rig.fromDevice(Rig.mixMode)
            rig.wait(0.2)
            XCTAssertTrue(rig.pageDrawn)
        }
    }

    func testAReplugDoesNotCancelTheWayBack() {
        var rig = arrowsRig()
        rig.fromDevice(Self.mixReturns)
        rig.wait(0.3)
        rig.session.disconnect()
        rig.wait(1)
        XCTAssertFalse(rig.session.hostHasMixMode)
    }

    func testTransportAskedForWhileWaitingIsAnswered() {
        var rig = arrowsRig()
        rig.fromDevice(Self.mixReturns)
        rig.wait(0.3)
        rig.fromDevice(Rig.transport)
        rig.clear()
        rig.wait(1)
        XCTAssertTrue(rig.deviceHas(RotoOutgoing.transportStatus(RotoTransportStatus()).bytes))
    }

    func testPluginModeEnteredWhileWaitingIsAnswered() {
        var rig = arrowsRig()
        rig.fromDevice(Self.mixReturns)
        rig.wait(0.5)
        rig.fromDevice(Rig.pluginMode)
        rig.clear()
        rig.wait(1)
        XCTAssertTrue(rig.deviceHas(Rig.noPlugins))
        XCTAssertFalse(rig.session.hostHasMixMode)
    }

    /// Two quick actions can arrive together; the second belongs to the owner the first one chose.
    func testAModeMessageDeliveredWithAPressGoesToTheNewOwner() {
        let pan = Rig.sx(0x0C, 0x01, 0x01, 0x01, 0x00, 0x00)
        var rig = arrowsRig()
        rig.fromDevice(Self.mixReturns + pan)
        XCTAssertEqual(rig.host, Rig.mixMode + Rig.sx(0x0C, 0x01, 0x00, 0x01, 0x00, 0x00))
        XCTAssertEqual(rig.device, [], "the driver draws nothing")
        rig.fromHost(Rig.sx(0x0A, 0x04, 0x00, 0x02))
        rig.clear()
        rig.fromDevice(Self.mixTracks + pan)
        XCTAssertEqual(rig.host, [])
        XCTAssertFalse(rig.session.hostHasMixMode)
    }

    func testTurningTheShortcutOnShowsTheProgramsAudioTracks() {
        var rig = Rig(hostHasMixMode: true)
        rig.fromHost(Rig.dawStarted)
        rig.fromDevice(Self.mixReturns)
        rig.clear()
        rig.take(rig.session.setArrowsChooseMixer(true, hub: &rig.hub, now: rig.now))
        XCTAssertEqual(rig.host, Rig.mixMode)
    }

    /// The set the device is on when it connects or comes back to MIX mode is not a press.
    func testOnlyAPressChangesTheMixer() {
        var rig = arrowsRig()
        rig.fromDevice(Rig.sx(0x0C, 0x01, 0x01, 0, 0, 0))
        XCTAssertFalse(rig.session.hostHasMixMode)
        rig.take(rig.session.setHostHasMixMode(true, hub: &rig.hub, now: rig.now))
        rig.fromDevice(Rig.mixMode)
        XCTAssertTrue(rig.session.hostHasMixMode)
        rig.clear()
        // Chosen on the Mac with the device on MIX-TRACKS: a press brings the screen in step and the page back.
        let step = rig.session.fromDevice(Self.mixReturns, hub: &rig.hub, now: rig.now)
        XCTAssertNil(step.hostHasMixMode)
        XCTAssertEqual(step.toHost, Rig.mixMode)
    }

    func testTheArrowsAreTotalMixFXsWithoutTheShortcut() {
        var rig = Rig()
        rig.fromHost(Rig.dawStarted)
        rig.clear()
        rig.fromDevice(Self.mixReturns)
        XCTAssertFalse(rig.session.hostHasMixMode)
        XCTAssertEqual(rig.host, [])
    }

    func testTheOptionsAndThePortsName() {
        var settings = BridgeSettings()
        settings.takeRotoHostOptions(from: ["app"])
        XCTAssertNil(settings.rotoHostPortName, "off unless asked for")
        var plain = BridgeSettings()
        plain.takeRotoHostOptions(from: ["app", "--daw"])
        XCTAssertEqual(plain.rotoHostPortName, "Performance Bridge")
        XCTAssertFalse(plain.rotoHostHasMixMode)
        settings.takeRotoHostOptions(from: ["app", "--mix-to-daw", "--log-relay"])
        XCTAssertEqual(settings.rotoHostPortName, "Performance Bridge")
        XCTAssertTrue(settings.rotoHostHasMixMode)
        XCTAssertTrue(settings.logsRotoRelay)
        XCTAssertNil(BridgeSettings.defaultRotoHostPortName.range(of: settings.rotoPortName, options: .caseInsensitive),
                     "the engine must not take its own port for the Roto-Control")
    }

    // MARK: MIDI mode (docs/ROTO-CONTROL.md, test 22)

    /// What the Roto-Control was observed to send in MIDI mode, with one setup of Adam's: knob 1 as
    /// control change 99 and two switches as bank select and program change, all on channel 1.
    private static let midiModeMessages: [[UInt8]] = [
        [0xB0, 99, 71], [0xB0, 99, 72], [0xB0, 99, 99], [0xB0, 99, 44],
        [0xB0, 0, 0], [0xB0, 32, 3, 0xC0, 21], [0xB0, 0, 0], [0xB0, 32, 0], [0xC0, 20],
    ]

    /// The rigs MIDI mode can be entered from: MIX mode, the transport switches, and PLUGIN mode with
    /// each owner.
    private func rigsBeforeMIDIMode() -> [(name: String, rig: Rig)] {
        [("MIX", RotoPluginModeOwner.program, [[UInt8]]()), ("transport", .program, [Rig.transport]),
         ("PLUGIN, program", .program, [Rig.pluginMode]), ("MIX, instrument", .instruments, []),
         ("PLUGIN, instrument", .instruments, [Rig.pluginMode, Rig.sx(0x0B, 0x05, 0x01)])].map { name, owner, messages in
            var rig = Rig(owner: owner)
            if owner == .instruments { rig.loadInstrument() }
            messages.forEach { rig.fromDevice($0) }
            rig.wait(3)
            rig.clear()
            return (name, rig)
        }
    }

    func testMIDIModeMessagesMoveNothing() {
        for (name, rig) in rigsBeforeMIDIMode() {
            var rig = rig
            for message in Self.midiModeMessages { rig.fromDevice(message) }
            XCTAssertTrue(rig.core.messages.isEmpty, name)
            XCTAssertTrue(rig.turns.isEmpty, name)
            XCTAssertEqual(rig.device, [], name)
            XCTAssertEqual(rig.host, [], name)
        }
    }

    /// A MIDI setup is the user's to edit. One that uses channel 16 and the control changes of MIX mode
    /// can't be told from MIX mode, unless the device says that it has left it.
    func testAMIDISetupOnMIXModesOwnControlChangesWouldMoveAFader() {
        var rig = Rig()
        rig.wait(3)
        rig.clear()
        rig.fromDevice([0xBF, 12, 100, 0xBF, 44, 0])
        XCTAssertFalse(rig.core.messages.isEmpty)
    }
}
