import XCTest
import RotoControl
import ArturiaControl
@testable import ArturiaNameRelay

final class ArturiaNameRelayTests: XCTestCase {
    // The plugin's messages, in the KeyLab mk3's format; Analog Lab V's id is 1.
    private func connect(_ on: Bool = true, id: UInt8 = 1) -> [UInt8] {
        [0xF0, 0x00, 0x20, 0x6B, 0x7F, 0x42, 0x00, id, 0x05, on ? 1 : 0, 0xF7]
    }
    private func value(_ item: UInt8, _ value: UInt8, id: UInt8 = 1) -> [UInt8] {
        ArturiaMk3Message.knobValue(item: Int(item), value: Int(value), id: Int(id))
    }
    private func preset(_ name: String, _ kind: String = "Classic Synth Keys", id: UInt8 = 1, picture: UInt8 = 34) -> [UInt8] {
        [0xF0, 0x00, 0x20, 0x6B, 0x7F, 0x42, 0x00, id, 0x04, 0x10, 0x00] + Array(name.utf8) + [0x00, 0x01, 0x00, 0x00, 0x03]
            + Array(kind.utf8) + [0x00, 0x04, 0x00, 0x00, 0x05, 0x7F, 0x7F, 0x7F, 0x00, 0x06, picture, 0x00, 0xF7]
    }
    private func screen(_ name: String, _ valueText: String, value: UInt8, id: UInt8 = 1) -> [UInt8] {
        [0xF0, 0x00, 0x20, 0x6B, 0x7F, 0x42, 0x00, id, 0x04, 0x1C, 0x00] + Array(valueText.utf8) + [0x00, 0x01]
            + Array(name.utf8) + [0x00, 0x02, value, 0x00, 0xF7]
    }

    // The host's messages, as the Bitwig extension lays them out.
    private func learn(_ number: Int, _ name: String, position: Int = 0) -> [UInt8] {
        RotoOutgoing.learnParameter(.macro(number, name: name, position: position)).bytes
    }
    private func mapped(_ number: Int, _ name: String) -> [UInt8] {
        RotoOutgoing.mappedControlName(parameterIndex: number, hash: .macroParameter(number), name: name).bytes
    }
    private func plugin(_ index: Int, _ name: String) -> [UInt8] {
        RotoOutgoing.pluginDetails(.macro(index: index, name: name, pages: 3)).bytes
    }
    private func select(_ index: Int, page: Int = 0) -> [UInt8] {
        RotoOutgoing.dawSelectPlugin(index: index, macroPage: page, force: false).bytes
    }

    private let hostNames = ["Brightness", "Timbre", "Time", "Movement", "FXA Dry/Wet", "FXB Dry/Wet", "Delay Volume", "Reverb Volume"]

    /// A relay in PLUGIN mode whose host has selected Analog Lab V and described its first page.
    private func relayWithHost(pluginName: String = "Analog Lab V", page: Int = 0, names: [String]? = nil) -> ArturiaNameRelay {
        var relay = ArturiaNameRelay()
        relay.isInPluginMode = true
        _ = relay.fromHost(RotoOutgoing.pluginCount(1).bytes, now: 0)
        _ = relay.fromHost(plugin(0, pluginName), now: 0)
        _ = relay.fromHost(select(0, page: page), now: 0)
        for (offset, name) in (names ?? hostNames).enumerated() {
            _ = relay.fromHost(learn(offset + 1, ""), now: 0)
            _ = relay.fromHost(mapped(offset + 1, name), now: 0)
            _ = relay.fromHost(learn(offset + 1, name), now: 0)
        }
        return relay
    }

    /// The plugin connects as it was seen to: zeros first, the real values, then the preset.
    private func connectPlugin(_ relay: inout ArturiaNameRelay, at time: TimeInterval = 10) -> ArturiaNameRelayOutput {
        var output = relay.fromInstrument(connect(), now: time)
        for item in 0..<9 { output.add(relay.fromInstrument(value(UInt8(item), 0), now: time + 0.1)) }
        for (item, real) in [28, 54, 80, 0, 0, 0, 0, 25, 109].enumerated() {
            output.add(relay.fromInstrument(value(UInt8(item), UInt8(real)), now: time + 0.2))
        }
        output.add(relay.fromInstrument(preset("Classic Jun Keys"), now: time + 0.6))
        return output
    }

    /// The message seen when the plugin connects and when it loads a preset.
    private let loadMark: [UInt8] = [0xF0, 0x00, 0x20, 0x6B, 0x7F, 0x42, 0x00, 0x01, 0x03, 0x0F, 0x01, 0x01, 0x01, 0x00, 0xF7]

    /// The keyboard's encoder is pressed on a preset scrolled to, as it was seen: the mark, zeros,
    /// the real values, and the preset's screen again.
    private func loadPreset(_ relay: inout ArturiaNameRelay, _ name: String, _ kind: String, values real: [Int], at time: TimeInterval) -> ArturiaNameRelayOutput {
        var output = relay.fromInstrument(loadMark, now: time)
        for item in 0..<9 { output.add(relay.fromInstrument(value(UInt8(item), 0), now: time + 0.005)) }
        for (item, real) in real.enumerated() { output.add(relay.fromInstrument(value(UInt8(item), UInt8(real)), now: time + 0.01)) }
        output.add(relay.fromInstrument(preset(name, kind), now: time + 0.03))
        return output
    }

    func testHostMessagesPassUnchangedWithoutThePlugin() {
        var relay = ArturiaNameRelay()
        relay.isInPluginMode = true
        _ = relay.fromHost(plugin(0, "Analog Lab V"), now: 0)
        let selected = relay.fromHost(select(0), now: 0)
        XCTAssertEqual(selected.message, select(0))
        XCTAssertEqual(selected.output, ArturiaNameRelayOutput())
        XCTAssertEqual(relay.tick(now: 1).notes, [], "the plugin may still be connecting")
        XCTAssertEqual(relay.tick(now: 5).notes.count, 1, "says that the plugin has not connected")
        XCTAssertEqual(relay.tick(now: 6).notes, [], "once")
        let learned = relay.fromHost(learn(5, "FXA Dry/Wet", position: 300), now: 0)
        XCTAssertEqual(learned.message, learn(5, "FXA Dry/Wet", position: 300))
        XCTAssertEqual(learned.output, ArturiaNameRelayOutput())
        XCTAssertFalse(relay.isActive)
    }

    func testPresetNameIsSentOnceThePluginConnects() {
        var relay = relayWithHost()
        let output = connectPlugin(&relay)
        XCTAssertTrue(relay.isActive)
        XCTAssertEqual(output.toDevice, [RotoOutgoing.currentTrackName("ClsscJunKeys").bytes])
        XCTAssertEqual(output.toInstrument, [])
    }

    func testScrollingThroughPresetsChangesNothing() {
        var relay = relayWithHost()
        _ = connectPlugin(&relay)
        relay.fromKeyboard([0xB0, 93, 70], now: 20)
        _ = relay.fromInstrument(screen("Chorus Mix", "55 %", value: 70), now: 20.05)
        // The encoder is turned past two presets and left; the plugin shows the loaded one again.
        XCTAssertEqual(relay.fromInstrument(preset("Classic Keys"), now: 30).toDevice, [])
        XCTAssertEqual(relay.fromInstrument(preset("Classic Lately", "Plucked Bass"), now: 30.5).toDevice, [])
        XCTAssertEqual(relay.tick(now: 32).toInstrument, [], "nothing is asked while another preset is on the screen")
        XCTAssertEqual(relay.fromInstrument(preset("Classic Jun Keys*"), now: 35).toDevice, [])
        XCTAssertEqual(relay.presetName, "Classic Jun Keys")
        XCTAssertEqual(relay.name(forItem: 4), "Chorus Mix")
    }

    func testPressingTheEncoderLoadsThePresetScrolledTo() {
        var relay = relayWithHost()
        _ = connectPlugin(&relay)
        relay.fromKeyboard([0xB0, 93, 70], now: 20)
        _ = relay.fromInstrument(screen("Chorus Mix", "55 %", value: 70), now: 20.05)
        _ = relay.fromInstrument(preset("Classic Keys"), now: 30)
        let loaded = loadPreset(&relay, "Classic Keys", "Classic Synth Keys", values: [39, 11, 127, 27, 0, 0, 0, 0, 109], at: 31)
        XCTAssertEqual(loaded.toDevice, [mapped(5, "FXA Dry/Wet"), RotoOutgoing.currentTrackName("Classic Keys").bytes])
        XCTAssertEqual(relay.presetName, "Classic Keys")
        XCTAssertFalse(relay.isChangedByUser)
        XCTAssertEqual(relay.tick(now: 31.2).toInstrument, [], "the plugin's messages have only just stopped")
        XCTAssertEqual(relay.tick(now: 31.6).toInstrument, [[0xB0, 74, 39]])
    }

    func testValuesWithoutTheMarkAreNotALoad() {
        var relay = relayWithHost()
        _ = connectPlugin(&relay)
        // As seen on 2026-11-29 (docs/ARTURIA.md, test 15, run 1): while the encoder scrolled, the
        // plugin sent the loaded preset's values with no `03 0F`; the next screen was a scroll.
        _ = relay.fromInstrument(preset("Classic Keys"), now: 30)
        var output = ArturiaNameRelayOutput()
        for (item, real) in [28, 54, 80, 0, 0, 0, 0, 25, 109].enumerated() {
            output.add(relay.fromInstrument(value(UInt8(item), UInt8(real)), now: 31))
        }
        output.add(relay.fromInstrument(preset("Classic Lead", "Solo Lead"), now: 31.5))
        output.add(relay.tick(now: 33))
        XCTAssertEqual(output.toDevice, [])
        XCTAssertEqual(output.toInstrument, [], "nothing is asked again")
        XCTAssertEqual(relay.presetName, "Classic Jun Keys")
    }

    func testThePresetNameReturnsAfterTheHostsTrackNameAndAfterMixMode() {
        var relay = relayWithHost()
        _ = connectPlugin(&relay)
        let name = RotoOutgoing.currentTrackName("ClsscJunKeys").bytes
        // A track selected in the host (as Bitwig sends it, docs/ARTURIA.md, test 15) and the host's
        // own track name: each passes, and the preset's name follows it.
        let track: [UInt8] = [0xF0, 0x00, 0x22, 0x03, 0x02, 0x0C, 0x04, 0x00, 0x00]
            + Array("Inst 1".utf8) + [UInt8](repeating: 0, count: 7) + [0x0F, 0x00, 0xF7]
        let selected = relay.fromHost(track, now: 20)
        XCTAssertEqual(selected.message, track)
        XCTAssertEqual(selected.output.toDevice, [name])
        let named = relay.fromHost(RotoOutgoing.currentTrackName("Inst 1").bytes, now: 21)
        XCTAssertEqual(named.output.toDevice, [name])
        // MIX mode and back to PLUGIN mode.
        relay.isInPluginMode = false
        XCTAssertEqual(relay.tick(now: 22).toDevice, [])
        relay.isInPluginMode = true
        XCTAssertEqual(relay.tick(now: 23).toDevice, [name])
        XCTAssertEqual(relay.tick(now: 24).toDevice, [], "once")
    }

    func testTheAsteriskIsOnlyForTheUsersChanges() {
        var relay = relayWithHost()
        _ = connectPlugin(&relay)
        // The asking marks the preset in the plugin; the device is not told.
        XCTAssertEqual(relay.tick(now: 11.2).toInstrument, [[0xB0, 74, 28]])
        XCTAssertEqual(relay.fromInstrument(preset("Classic Jun Keys*"), now: 11.25).toDevice, [])
        _ = relay.fromInstrument(screen("Brightness", "0.220", value: 28), now: 11.26)
        XCTAssertFalse(relay.isChangedByUser)
        // A knob dragged in the plugin's window.
        let dragged = relay.fromInstrument(value(1, 62), now: 40)
        XCTAssertEqual(dragged.toDevice, [RotoOutgoing.currentTrackName("ClsscJunKys*").bytes])
        XCTAssertTrue(relay.isChangedByUser)
        // Loading another preset takes it away.
        _ = relay.fromInstrument(preset("Classic Keys"), now: 50)
        _ = loadPreset(&relay, "Classic Keys", "Classic Synth Keys", values: [39, 11, 127, 27, 0, 0, 0, 0, 109], at: 51)
        XCTAssertFalse(relay.isChangedByUser)
        // A knob of the Roto-Control, and of the keyboard.
        XCTAssertEqual(relay.fromDevice([0xBF, 12, 40], now: 60).toDevice, [RotoOutgoing.currentTrackName("ClassicKeys*").bytes])
        var other = relayWithHost()
        _ = connectPlugin(&other)
        other.fromKeyboard([0xB0, 93, 70], now: 20)
        XCTAssertTrue(other.isChangedByUser)
    }

    func testAsksOnlyAfterThePresetScreenAndWithTheRealValues() {
        var relay = relayWithHost()
        _ = relay.fromInstrument(connect(), now: 10)
        for item in 0..<9 { _ = relay.fromInstrument(value(UInt8(item), 0), now: 10.1) }
        XCTAssertEqual(relay.tick(now: 12).toInstrument, [], "no preset screen yet: the zeros are not trusted")
        _ = relay.fromInstrument(value(0, 28), now: 12.1)
        _ = relay.fromInstrument(preset("Classic Jun Keys"), now: 12.5)
        XCTAssertEqual(relay.tick(now: 12.7).toInstrument, [], "the plugin's messages have only just stopped")
        XCTAssertEqual(relay.tick(now: 13.1).toInstrument, [[0xB0, 74, 28]])
        XCTAssertEqual(relay.tick(now: 13.2).toInstrument, [], "one at a time")
    }

    func testAnAnswerRenamesTheKnobAndTheNextIsAsked() {
        var relay = relayWithHost()
        _ = connectPlugin(&relay)
        XCTAssertEqual(relay.tick(now: 11.2).toInstrument, [[0xB0, 74, 28]])
        let answer = relay.fromInstrument(screen("Brightness", "0.223", value: 28), now: 11.25)
        XCTAssertEqual(answer.toDevice, [], "the same name as the host's: nothing to send")
        XCTAssertEqual(relay.fromInstrument(screen("Brightness", "0.223", value: 28), now: 11.28).toDevice, [])
        XCTAssertEqual(relay.tick(now: 11.3).toInstrument, [], "waits for the answer's copies")
        XCTAssertEqual(relay.tick(now: 11.5).toInstrument, [[0xB0, 71, 54]])
        _ = relay.fromInstrument(screen("Timbre", "0.425", value: 54), now: 11.55)
        XCTAssertEqual(relay.tick(now: 11.8).toInstrument, [[0xB0, 76, 80]])
        _ = relay.fromInstrument(screen("Time", "0.630", value: 80), now: 11.85)
        XCTAssertEqual(relay.tick(now: 12.1).toInstrument, [[0xB0, 77, 0]])
        _ = relay.fromInstrument(screen("Movement", "0.00", value: 0), now: 12.15)
        XCTAssertEqual(relay.tick(now: 12.4).toInstrument, [[0xB0, 93, 0]])
        let effect = relay.fromInstrument(screen("Chorus Mix", "0 %", value: 0), now: 12.45)
        XCTAssertEqual(effect.toDevice, [mapped(5, "Chorus Mix")])
        XCTAssertEqual(relay.name(forItem: 4), "Chorus Mix")
    }

    func testAKnobLeftUnansweredIsAskedOnceMoreAfterTheOthers() {
        var relay = relayWithHost()
        _ = connectPlugin(&relay)
        let wait = ArturiaNameRelay.askTimeoutSeconds
        XCTAssertEqual(relay.tick(now: 11.2).toInstrument, [[0xB0, 74, 28]])
        XCTAssertEqual(relay.tick(now: 11.15 + wait).toInstrument, [], "the answer is still awaited")
        // No answer: the next knob is asked, and the rest are answered.
        let rest: [(controller: UInt8, value: UInt8, name: String)] = [
            (71, 54, "Timbre"), (76, 80, "Time"), (77, 0, "Movement"), (93, 0, "Chorus Mix"),
            (18, 0, "Phaser Mix"), (19, 0, "Delay Volume"), (16, 25, "Reverb Volume"),
        ]
        var time = 11.25 + wait
        for knob in rest {
            XCTAssertEqual(relay.tick(now: time).toInstrument, [[0xB0, knob.controller, knob.value]])
            _ = relay.fromInstrument(screen(knob.name, "", value: knob.value), now: time + 0.03)
            time += 0.3
        }
        let again = relay.tick(now: time)
        XCTAssertEqual(again.toInstrument, [[0xB0, 74, 28]], "the first knob, once more")
        XCTAssertEqual(again.notes, ["asking again for knob 1's name with its value, 28"])
        XCTAssertEqual(relay.tick(now: time + wait + 0.1).toInstrument, [], "not a third time")
        XCTAssertEqual(relay.tick(now: time + wait + 1).toInstrument, [])
    }

    func testALateAnswerIsNotAskedAgain() {
        var relay = relayWithHost()
        _ = connectPlugin(&relay)
        let wait = ArturiaNameRelay.askTimeoutSeconds
        XCTAssertEqual(relay.tick(now: 11.2).toInstrument, [[0xB0, 74, 28]])
        XCTAssertEqual(relay.tick(now: 11.25 + wait).toInstrument, [[0xB0, 71, 54]])
        // Knob 1's answer comes after the wait, as in docs/ARTURIA.md, test 15; knob 2's never.
        _ = relay.fromInstrument(screen("Brightness", "0.220", value: 28), now: 11.26 + wait)
        XCTAssertEqual(relay.name(forItem: 0), "Brightness")
        var time = 11.7 + wait
        var asked: [[UInt8]] = []
        while time < 12 + 10 * wait {
            asked += relay.tick(now: time).toInstrument
            time += 0.05
        }
        XCTAssertEqual(asked.filter { $0[1] == 74 }, [], "knob 1 has its name")
        XCTAssertEqual(asked.filter { $0[1] == 71 }, [[0xB0, 71, 54]], "knob 2, once more")
    }

    func testHostNamesAreReplacedOnceKnown() {
        var relay = relayWithHost()
        _ = connectPlugin(&relay)
        // The keyboard's fifth encoder is turned, and the plugin answers it.
        relay.fromKeyboard([0xB0, 93, 70], now: 20)
        let answer = relay.fromInstrument(screen("Distortion Mix", "55 %", value: 70), now: 20.05)
        // The turn is the user's change of the preset, so its name gets the asterisk.
        XCTAssertEqual(answer.toDevice, [mapped(5, RotoNameFit.fit("Distortion Mix")), RotoOutgoing.currentTrackName("ClsscJunKys*").bytes])
        // The host describes the knob again: its name is replaced, the rest kept.
        let again = relay.fromHost(learn(5, "FXA Dry/Wet", position: 9000), now: 21)
        XCTAssertEqual(again.message, learn(5, RotoNameFit.fit("Distortion Mix"), position: 9000))
        XCTAssertEqual(again.output.toDevice, [])
        XCTAssertEqual(relay.fromHost(learn(6, "FXB Dry/Wet"), now: 21).message, learn(6, "FXB Dry/Wet"))
    }

    func testAnotherPresetRestoresTheHostNamesAndAsksAgain() {
        var relay = relayWithHost()
        _ = connectPlugin(&relay)
        relay.fromKeyboard([0xB0, 93, 70], now: 20)
        _ = relay.fromInstrument(screen("Chorus Mix", "55 %", value: 70), now: 20.05)
        _ = relay.fromInstrument(preset("Classic Lead", "Solo Lead"), now: 30)
        XCTAssertEqual(relay.fromInstrument(loadMark, now: 30.7).toDevice, [], "the mark alone is not a load")
        let changed = loadPreset(&relay, "Classic Lead", "Solo Lead", values: [39, 11, 127, 27, 12, 0, 0, 0, 109], at: 30.7)
        XCTAssertEqual(changed.toDevice, [mapped(5, "FXA Dry/Wet"), RotoOutgoing.currentTrackName("Classic Lead").bytes])
        XCTAssertEqual(relay.tick(now: 31).toInstrument, [], "the plugin's messages have only just stopped")
        XCTAssertEqual(relay.tick(now: 31.3).toInstrument, [[0xB0, 74, 39]])
    }

    func testAClickInThePluginsWindowLoadsThePresetNamedAfterItsValues() {
        var relay = relayWithHost()
        _ = connectPlugin(&relay)
        // The encoder is left on another preset; then a third is clicked in the plugin's window.
        // As seen on 2026-11-29: the screen shown before, the mark, zeros, the real values, and
        // the clicked preset's screen, within 35 ms.
        _ = relay.fromInstrument(preset("Classic Keys"), now: 30)
        var clicked = relay.fromInstrument(preset("Classic Keys"), now: 40)
        clicked.add(loadPreset(&relay, "Classic Lead", "Solo Lead", values: [52, 96, 65, 9, 0, 0, 0, 0, 109], at: 40.001))
        XCTAssertEqual(clicked.toDevice, [RotoOutgoing.currentTrackName("Classic Lead").bytes],
                       "neither the preset shown before nor an asterisk reaches the device")
        XCTAssertEqual(relay.presetName, "Classic Lead")
        XCTAssertFalse(relay.isChangedByUser)
        XCTAssertEqual(relay.tick(now: 40.6).toInstrument, [[0xB0, 74, 52]], "the new preset's names are asked")
    }

    func testValuesWithNoPresetScreenAfterThemKeepThePreset() {
        var relay = relayWithHost()
        _ = connectPlugin(&relay)
        _ = relay.fromInstrument(preset("Classic Keys"), now: 30)
        var output = ArturiaNameRelayOutput()
        for (item, real) in [39, 11, 127, 27, 0, 0, 0, 0, 109].enumerated() {
            output.add(relay.fromInstrument(value(UInt8(item), UInt8(real)), now: 31))
        }
        output.add(relay.tick(now: 32.1))
        XCTAssertFalse(output.toDevice.contains(RotoOutgoing.currentTrackName("Classic Keys").bytes))
        XCTAssertEqual(relay.presetName, "Classic Jun Keys", "the preset scrolled to is not taken for it")
    }

    func testTheSamePresetMarkedAsChangedKeepsTheNames() {
        var relay = relayWithHost()
        _ = connectPlugin(&relay)
        relay.fromKeyboard([0xB0, 93, 70], now: 20)
        _ = relay.fromInstrument(screen("Chorus Mix", "55 %", value: 70), now: 20.05)
        let marked = relay.fromInstrument(preset("Classic Jun Keys*"), now: 22)
        XCTAssertEqual(marked.toDevice, [])
        XCTAssertEqual(relay.name(forItem: 4), "Chorus Mix")
    }

    func testNothingIsPutInOnAnotherPageOrForAnotherPlugin() {
        var second = relayWithHost(page: 1)
        _ = connectPlugin(&second)
        XCTAssertFalse(second.isActive)
        XCTAssertEqual(second.tick(now: 12).toInstrument, [])

        var other = relayWithHost(pluginName: "Pigments")
        XCTAssertEqual(connectPlugin(&other).toDevice, [])
        XCTAssertFalse(other.isActive)

        var pigments = relayWithHost()
        _ = pigments.fromInstrument(connect(id: 13), now: 10)
        _ = pigments.fromInstrument(preset("Welcome", "Template", id: 13), now: 10.5)
        XCTAssertFalse(pigments.isActive, "the plugin on the KeyLab port is not Analog Lab V")
    }

    func testAPageChangeFromTheDeviceStopsTheNames() {
        var relay = relayWithHost()
        _ = connectPlugin(&relay)
        relay.fromKeyboard([0xB0, 93, 70], now: 20)
        _ = relay.fromInstrument(screen("Chorus Mix", "55 %", value: 70), now: 20.05)
        XCTAssertEqual(relay.fromDevice([0xF0, 0x00, 0x22, 0x03, 0x02, 0x0B, 0x10, 0x01, 0xF7], now: 25).toDevice, [])
        XCTAssertEqual(relay.fromHost(learn(5, "Env Amp Atk"), now: 25.1).message, learn(5, "Env Amp Atk"))
        // Back on the first page, the name is put in again.
        _ = relay.fromDevice([0xF0, 0x00, 0x22, 0x03, 0x02, 0x0B, 0x10, 0x00, 0xF7], now: 26)
        XCTAssertEqual(relay.fromHost(learn(5, "FXA Dry/Wet"), now: 26.1).message, learn(5, "Chorus Mix"))
    }

    func testAKnobTheUserTurnedIsNotAsked() {
        var relay = relayWithHost()
        _ = connectPlugin(&relay)
        _ = relay.fromDevice([0xBF, 12, 40], now: 10.7)
        XCTAssertEqual(relay.tick(now: 11.2).toInstrument, [[0xB0, 71, 54]], "knob 1 is skipped")
    }

    func testDisconnectingRestoresTheHostNames() {
        var relay = relayWithHost()
        _ = connectPlugin(&relay)
        relay.fromKeyboard([0xB0, 93, 70], now: 20)
        _ = relay.fromInstrument(screen("Chorus Mix", "55 %", value: 70), now: 20.05)
        XCTAssertEqual(relay.fromInstrument(connect(false), now: 30).toDevice, [mapped(5, "FXA Dry/Wet")])
        XCTAssertFalse(relay.isConnected)
    }

    func testNothingIsSentToTheDeviceInMixMode() {
        var relay = relayWithHost()
        relay.isInPluginMode = false
        XCTAssertEqual(connectPlugin(&relay).toDevice, [])
        XCTAssertEqual(relay.tick(now: 12).toInstrument, [])
    }

    // MARK: Names by the host's own names

    func testFixedLabelInstrumentsMacrosGetTheirLabelsWithNoKeyLabPort() {
        var relay = ArturiaNameRelay()
        relay.hasKeyLabPort = false
        relay.isInPluginMode = true
        _ = relay.fromHost(plugin(0, "Memory V"), now: 0)
        _ = relay.fromHost(select(0), now: 0)
        // Memory V's host names have no space; Jup-8000 V's have one.
        XCTAssertEqual(relay.fromHost(learn(1, "Macro1"), now: 0).message, learn(1, "Brightness"))
        XCTAssertEqual(relay.fromHost(learn(4, "Macro4"), now: 0).message, learn(4, "Movement"))
        XCTAssertEqual(relay.fromHost(learn(5, "Cutoff"), now: 0).message, learn(5, "Cutoff"), "other names are left")

        // Analog Lab V selected with no KeyLab port: nothing is said of a port there isn't.
        var lab = ArturiaNameRelay()
        lab.hasKeyLabPort = false
        lab.isInPluginMode = true
        _ = lab.fromHost(plugin(0, "Analog Lab V"), now: 0)
        _ = lab.fromHost(select(0), now: 0)
        _ = lab.tick(now: 1)
        XCTAssertEqual(lab.tick(now: 10).notes, [], "nothing is said of a KeyLab port there isn't")
        lab.hasKeyLabPort = true
        _ = lab.tick(now: 15)
        XCTAssertEqual(lab.tick(now: 20).notes.count, 1, "with one, it is said")

        for name in ArturiaNameRelay.fixedLabelInstruments {
            var other = relayWithHost(pluginName: name, names: ["Macro 1", "Macro 2", "Macro 3", "Macro 4"])
            XCTAssertEqual(other.fromHost(learn(2, "Macro 2"), now: 1).message, learn(2, "Timbre"), name)
        }
        // Another plugin keeps its names.
        var other = relayWithHost(pluginName: "Mini V4", names: ["Macro 1"])
        XCTAssertEqual(other.fromHost(learn(1, "Macro 1"), now: 1).message, learn(1, "Macro 1"))
    }

    /// Pigments on the KeyLab port (its id, 13, and its preset screen's number, 45), loaded with
    /// "Hanging Threads", and the host's names for its macros and two effect slots.
    private func relayWithPigments(hostNames names: [String]) -> ArturiaNameRelay {
        var relay = relayWithHost(pluginName: "Pigments", names: names)
        _ = relay.fromInstrument(connect(id: 13), now: 10)
        for (item, real) in [0, 101, 0, 35, 64, 64, 64, 64, 69].enumerated() {
            _ = relay.fromInstrument(value(UInt8(item), UInt8(real), id: 13), now: 10.2)
        }
        _ = relay.fromInstrument(preset("Hanging Threads", "Evolving Keys", id: 13, picture: 45), now: 10.6)
        return relay
    }

    func testPigmentsNamesComeFromThePresetsFile() {
        // The extension has been observed to cut a name to 12 characters: "FX A1 Dry/We".
        var relay = relayWithPigments(hostNames: ["Macro 1", "Macro 2", "Macro 3", "Macro 4", "FX A1 Dry/We", "FX A2 Dry/We",
                                                  "FX AUX1 Dry/", "FX B1 Bypass"])
        XCTAssertEqual(relay.instrument, "Pigments")
        let preset = ArturiaNameRelayPreset(instrument: "Pigments", name: "Hanging Threads", kind: "Evolving Keys")
        XCTAssertEqual(relay.presetToRead, preset)
        XCTAssertEqual(relay.presetValues.macros, [0, 101, 0, 35])
        XCTAssertEqual(relay.presetValues.volume, 69)
        // Compressor in A1, Pitch Shift Delay in A2, B1 empty, Delay in AUX1; the fourth label empty.
        let output = relay.setPresetFile(preset, macroLabels: ["Timbre", "Time", "Inharmonicity", ""],
                                         effects: [1: 13, 2: 15, 4: 0, 7: 8])
        XCTAssertNil(relay.presetToRead, "read once")
        let wanted = RotoNameFit.fit(["Timbre", "Time", "Inharmonicity", "", "A1 Compressor", "A2 Pitch Shift Delay",
                                      "AUX1 Delay", ""], to: [Int](repeating: 12, count: 8))
        XCTAssertEqual(output.toDevice, [mapped(1, wanted[0]), mapped(2, wanted[1]), mapped(3, wanted[2]), mapped(5, wanted[4]),
                                         mapped(6, wanted[5]), mapped(7, wanted[6])])
        XCTAssertEqual(relay.fromHost(learn(4, "Macro 4"), now: 12).message, learn(4, "Macro 4"), "an empty label leaves the host's")
        XCTAssertEqual(relay.fromHost(learn(8, "FX B1 Bypass"), now: 12).message, learn(8, "FX B1 Bypass"), "an empty slot too")
        XCTAssertFalse(relay.isActive, "the asking is for Analog Lab V alone")
        XCTAssertEqual(relay.tick(now: 15).toInstrument, [])

        // Another preset: the last names stay while its file is read, then give way to its own.
        let changed = loadPreset(&relay, "Welcome", "Template", values: [0, 0, 0, 0, 64, 64, 64, 64, 85], at: 20)
        XCTAssertEqual(changed.toDevice, [], "no host names in between (seen for about 60 ms, 2026-11-30)")
        XCTAssertEqual(relay.presetToRead?.name, "Welcome")
        let welcome = ArturiaNameRelayPreset(instrument: "Pigments", name: "Welcome", kind: "Template")
        XCTAssertEqual(relay.setPresetFile(welcome, macroLabels: ["Timbre", "Time", "Unison", "Reverb"], effects: [7: 8, 8: 1]).toDevice,
                       [mapped(3, "Unison"), mapped(4, "Reverb"), mapped(5, "FX A1 Dry/We"), mapped(6, "FX A2 Dry/We")],
                       "AUX1's Delay is unchanged; A1 and A2 are empty")

        // A preset whose file is not read in time: the host's names come back after a second.
        _ = loadPreset(&relay, "Glass", "Pad", values: [1, 2, 3, 4, 64, 64, 64, 64, 85], at: 30)
        XCTAssertEqual(relay.tick(now: 30.9).toDevice, [], "still waiting")
        XCTAssertEqual(relay.tick(now: 31.1).toDevice.prefix(2), [mapped(1, "Macro 1"), mapped(2, "Macro 2")])
    }

    func testThePluginListDescribedAgainKeepsTheNames() {
        var relay = relayWithPigments(hostNames: ["Macro 1"])
        let preset = ArturiaNameRelayPreset(instrument: "Pigments", name: "Hanging Threads", kind: "Evolving Keys")
        XCTAssertEqual(relay.setPresetFile(preset, macroLabels: ["Timbre", nil, nil, nil], effects: nil).toDevice, [mapped(1, "Timbre")])
        // As seen when a page was added: the plugin count, then the plugin's details again, here
        // with a tick between them.
        XCTAssertEqual(relay.fromHost(RotoOutgoing.pluginCount(1).bytes, now: 20).output.toDevice, [])
        XCTAssertEqual(relay.tick(now: 20.02).toDevice, [])
        XCTAssertEqual(relay.fromHost(plugin(0, "Pigments"), now: 20.04).output.toDevice, [])
        XCTAssertEqual(relay.fromHost(learn(1, "Macro 1"), now: 20).message, learn(1, "Timbre"))
    }

    func testALoadThatChangesFewValuesIsKnownByItsMark() {
        // As seen with Pigments from "Welcome" to "1986 Lead Arp" (2026-11-30): the screen shown
        // before, `03 0F`, three values, and then the loaded preset's screen 14 ms after `03 0F`.
        var relay = relayWithPigments(hostNames: ["Macro 1"])
        let first = ArturiaNameRelayPreset(instrument: "Pigments", name: "Hanging Threads", kind: "Evolving Keys")
        _ = relay.setPresetFile(first, macroLabels: ["Timbre", nil, nil, nil], effects: nil)
        _ = relay.fromInstrument(preset("Hanging Threads", "Evolving Keys", id: 13, picture: 45), now: 20)
        _ = relay.fromInstrument(loadMark, now: 20.002)
        for (item, real) in [(8, 92), (0, 57), (4, 104)] {
            _ = relay.fromInstrument(value(UInt8(item), UInt8(real), id: 13), now: 20.004)
        }
        _ = relay.fromInstrument(preset("1986 Lead Arp", "Arpeggio", id: 13, picture: 45), now: 20.016)
        XCTAssertEqual(relay.presetName, "1986 Lead Arp")
        XCTAssertEqual(relay.presetToRead?.name, "1986 Lead Arp")
        // Another screen within 0.25 s of the same `03 0F` is not another load.
        _ = relay.fromInstrument(preset("Hanging On", "Percussive Keys", id: 13, picture: 45), now: 20.1)
        XCTAssertEqual(relay.presetName, "1986 Lead Arp")

        // A screen scrolled to later, with no `03 0F` just before it, is not a load.
        _ = relay.fromInstrument(preset("Hanging On", "Percussive Keys", id: 13, picture: 45), now: 20.4)
        XCTAssertEqual(relay.presetName, "1986 Lead Arp")
        // Nor is one 0.3 s after `03 0F` (later than any load's screen).
        _ = relay.fromInstrument(loadMark, now: 30)
        _ = relay.fromInstrument(preset("Hanging On", "Percussive Keys", id: 13, picture: 45), now: 30.3)
        XCTAssertEqual(relay.presetName, "1986 Lead Arp")
    }

    func testTheAskingsMarkIsNotALoad() {
        var relay = relayWithHost()
        _ = connectPlugin(&relay)
        // As seen: a question, then `03 0F` with no values and the same preset's screen marked as changed.
        XCTAssertEqual(relay.tick(now: 11.2).toInstrument, [[0xB0, 74, 28]])
        _ = relay.fromInstrument(loadMark, now: 11.21)
        _ = relay.fromInstrument(preset("Classic Jun Keys*"), now: 11.21)
        _ = relay.fromInstrument(screen("Brightness", "0.220", value: 28), now: 11.22)
        // A preset scrolled to just after it is not a load.
        _ = relay.fromInstrument(preset("Classic Keys"), now: 11.35)
        XCTAssertEqual(relay.presetName, "Classic Jun Keys")
    }

    func testTheUsersChangeStaysMarkedAfterTheSamePresetsScreen() {
        var relay = relayWithHost()
        _ = connectPlugin(&relay)
        _ = relay.fromInstrument(value(1, 62), now: 40)
        _ = relay.fromInstrument(loadMark, now: 40.01)
        _ = relay.fromInstrument(preset("Classic Jun Keys*"), now: 40.02)
        XCTAssertTrue(relay.isChangedByUser)
    }

    func testALoadKnownByItsMarkAsksOnlyWithItsOwnValues() {
        var relay = relayWithHost()
        _ = connectPlugin(&relay)
        for t in stride(from: 11.2, through: 14.0, by: 0.05) { _ = relay.tick(now: t) }
        for item in 0..<8 { _ = relay.fromInstrument(screen("N\(item)", "1", value: 0), now: 14.0) }
        _ = relay.fromInstrument(preset("Classic Jun Keys"), now: 20)
        _ = relay.fromInstrument(loadMark, now: 20.002)
        for (item, real) in [(8, 92), (2, 57), (4, 104)] { _ = relay.fromInstrument(value(UInt8(item), UInt8(real)), now: 20.004) }
        _ = relay.fromInstrument(preset("Classic Keys"), now: 20.016)
        XCTAssertEqual(relay.presetName, "Classic Keys")
        var asked: [[UInt8]] = []
        for t in stride(from: 20.4, through: 26.0, by: 0.05) { asked += relay.tick(now: t).toInstrument }
        // Only the knobs whose values this preset reported (items 2 and 4), not the last preset's.
        XCTAssertFalse(asked.isEmpty)
        XCTAssertEqual(Set(asked.map { $0[2] }), [57, 104])
    }

    func testTheExtensionsFittedNamesAreRecognized() {
        // As the extension sent them in docs/ARTURIA.md, test 16.
        let forms = ArturiaNameRelay.receivedForms(of: ["FX A1 Dry/Wet": "A1 Compressor", "FX AUX1 Dry/Wet": "AUX1 Delay"])
        XCTAssertEqual(forms["FX A1Dry/Wet"], "A1 Compressor")
        XCTAssertEqual(forms["FXAUX1Dr/Wet"], "AUX1 Delay")
        XCTAssertEqual(forms["FX A1 Dry/We"], "A1 Compressor", "cut")
    }

    func testPigmentsFileNamesNeedPigmentsOnBothSides() {
        // The host has Pigments selected, but Analog Lab V is on the KeyLab port.
        var relay = relayWithHost(pluginName: "Pigments", names: ["Macro 1"])
        _ = connectPlugin(&relay)
        XCTAssertNil(relay.presetToRead)
        // Pigments is on the KeyLab port, and the host has another plugin selected.
        var other = relayWithPigments(hostNames: ["Macro 1"])
        _ = other.fromHost(plugin(1, "Mini V4"), now: 11)
        _ = other.fromHost(select(1), now: 11)
        _ = other.fromHost(learn(1, "Macro 1"), now: 11)
        let preset = ArturiaNameRelayPreset(instrument: "Pigments", name: "Hanging Threads", kind: "Evolving Keys")
        XCTAssertEqual(other.setPresetFile(preset, macroLabels: ["Timbre", nil, nil, nil], effects: nil).toDevice, [])
        XCTAssertEqual(other.fromHost(learn(1, "Macro 1"), now: 12).message, learn(1, "Macro 1"))
    }
}
