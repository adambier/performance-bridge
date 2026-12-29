import XCTest
@testable import InstrumentHost

final class InstrumentPartsTests: XCTestCase {
    // MARK: Names

    /// A made-up preset in the text form, not one of a maker's.
    private func archive(_ name: String, macro1: String?) -> String {
        func text(_ value: String) -> String { "\(value.utf8.count) \(value)" }
        var body = "22 serialization::archive 10 0 1 0 1 \(text(name)) "
        if let macro1 { body += "\(text("Macro1_Name")) \(text(macro1)) " }
        return body + "0"
    }

    func testAPresetIsReadFromAState() {
        let expected = InstrumentStatePreset(name: "Test Tone", macroLabels: ["Shine", nil, nil, nil])
        let text = archive("Test Tone", macro1: "Shine")
        XCTAssertEqual(preset(in: ["Controller State": Data(text.utf8)]), expected)
        XCTAssertEqual(preset(in: ["Controller State": text]), expected)
        XCTAssertEqual(preset(in: ["Controller State": archive("Test Tone", macro1: "")])?.macroLabels, [nil, nil, nil, nil])
        XCTAssertNil(preset(in: ["Controller State": Data([1, 2, 3])]))
        XCTAssertNil(preset(in: ["data": Data(text.utf8)]))
        XCTAssertNil(preset(in: [:]))
    }

    private func preset(in state: [String: Any]) -> InstrumentStatePreset? { PresetReaders.read(state)?.preset }

    func testEachReaderKnowsOnlyItsOwnStates() {
        let arturia: [String: Any] = ["Controller State": archive("Test Tone", macro1: "Shine")]
        for (state, owner) in [(arturia, 0), (airteqState([["Shine", "Grit"]]), 1)] {
            XCTAssertEqual(PresetReaders.all.indices.filter { PresetReaders.all[$0].preset(in: state) != nil }, [owner])
        }
        XCTAssertEqual(PresetReaders.read(arturia)?.missesNotices, false)
        XCTAssertEqual(PresetReaders.read(airteqState([["Shine", "Grit"]]))?.missesNotices, true)
        XCTAssertNil(PresetReaders.read(["data": Data([1, 2, 3])]))
    }

    func testEmptyLabelsGetTheInstrumentsOwnDefaults() {
        func labels(_ subtype: String?, _ given: [String?]) -> [String?]? {
            var text = "22 serialization::archive 10 0 7 0 7 9 Test Tone"
            for (index, label) in given.enumerated() {
                guard let label else { continue }
                // Filled up with 0 bytes, as Memory V's have been observed to be.
                let filled = label + String(repeating: "\0", count: 20 - label.utf8.count)
                text += " 11 Macro\(index + 1)_Name 20 \(filled)"
            }
            var state: [String: Any] = ["Controller State": Data((text + " 0 ").utf8)]
            state["subtype"] = subtype.map { $0.utf8.reduce(0) { $0 << 8 | Int($1) } }
            return preset(in: state)?.macroLabels
        }
        let empty = ["", "", "", ""], defaults = ["Brightness", "Timbre", "Time", "Movement"]
        for subtype in ["JUP8", "MemV", "PrLF", "PSUB", "SEM3", "STHX"] { XCTAssertEqual(labels(subtype, empty), defaults, subtype) }
        XCTAssertEqual(labels("MemV", ["Shine", "", "  ", "Grit"]), ["Shine", "Timbre", "Time", "Grit"], "a preset's own come first")
        XCTAssertEqual(labels("MemV", [nil, nil, nil, nil]), [nil, nil, nil, nil], "labels that aren't there are unknown")
        XCTAssertEqual(labels("Dx71", empty), [nil, nil, nil, nil], "DX7 V shows \"Macro 1\" and so on")
        XCTAssertEqual(labels(nil, empty), [nil, nil, nil, nil])
        XCTAssertEqual(InstrumentMacros.names(plugin: ["Macro1", "Macro2", "Macro3", "Macro4"], labels: labels("MemV", empty) ?? []), defaults)
    }

    /// A state laid out as Airteq's has been observed to be, with made-up contents.
    private func airteqState(_ macros: [[String]], maker: String = "Airteq 1.0", cut: Int = 0) -> [String: Any] {
        func number(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        func text(_ text: String) -> [UInt8] { number(text.utf8.count) + Array(text.utf8) }
        func record(_ name: String, _ macros: [[String]]) -> [UInt8] {
            // Joined from a list: a long sum of arrays is too slow for the compiler to check.
            var parts: [[UInt8]] = [text("2026/01/01"), text(maker), [9, 9, 9], Array("tdtM".utf8), number(20), text(name)]
            parts += [number(1), number(2), text("Not"), text("These"), number(2)]
            parts += [Array("PrsU".utf8), [UInt8](repeating: 0, count: 7)]
            for pair in macros { parts += [number(1), number(2), pair.flatMap(text), number(2), number(1)] }
            let body = Array(parts.joined())
            return Array("XFTP".utf8) + number(body.count) + body
        }
        let bytes = [UInt8](repeating: 7, count: 20) + record("Test Tone", macros) + record("Another", [["Wrong", "Wrong"]])
        // After other bytes, since a `Data` needn't start at 0.
        return ["jucePluginState": Data([1, 2, 3] + bytes.dropLast(cut)).dropFirst(3)]
    }

    func testAirteqsNamesAreReadFromItsState() {
        func labels(_ macros: [[String]]) -> [String?]? { preset(in: airteqState(macros))?.macroLabels }
        XCTAssertEqual(preset(in: airteqState([["Shine", "Grit"]])),
                       InstrumentStatePreset(name: "Test Tone", macroLabels: ["Shine", "Grit"]))
        XCTAssertEqual(labels([["Shine", ""]]), ["Shine", nil])
        XCTAssertEqual(labels([["", "Größe"]]), [nil, "Größe"])
        XCTAssertEqual(labels([["", ""]]), [], "no names")
        XCTAssertEqual(labels([["Shine", "Grit"], ["Air", "Dust"]]), [], "unclear which")
        XCTAssertEqual(labels([["Shi\u{1}ne", "Grit"]]), [], "not a text")
        XCTAssertEqual(InstrumentMacros.names(plugin: ["Macro 1", "Macro 2"], labels: ["Shine", nil]), ["Shine", nil])
    }

    func testAStateThatIsNotAirteqsGivesNothing() {
        XCTAssertNil(preset(in: airteqState([["Shine", "Grit"]], maker: "Another 1.0")))
        XCTAssertNil(preset(in: ["jucePluginState": Data()]))
        XCTAssertNil(preset(in: ["jucePluginState": Data("XFTP".utf8)]))
        // Cut short anywhere, it gives the names or nothing, and never crashes.
        let whole = (airteqState([["Shine", "Grit"]])["jucePluginState"] as? Data)?.count ?? 0
        for cut in 0...whole {
            let preset = self.preset(in: airteqState([["Shine", "Grit"]], cut: cut))
            if let preset { XCTAssertEqual(preset.macroLabels, ["Shine", "Grit"]) }
        }
    }

    func testMacrosAreFoundUnderBothNames() {
        XCTAssertEqual(InstrumentMacros.indices(in: ["Volume", "Macro 1", "Macro 2", "Macro 3", "Macro 4"]), [1, 2, 3, 4])
        XCTAssertEqual(InstrumentMacros.indices(in: ["Macro4", "Macro3", "Macro2", "Macro1"]), [3, 2, 1, 0])
        XCTAssertEqual(InstrumentMacros.indices(in: ["Macro 1", "Macro 1", "Macro 2", "Macro 2"]), [0, 2], "each once")
        XCTAssertEqual(InstrumentMacros.indices(in: (1...20).map { "Macro \($0)" }).count, 16)
        XCTAssertEqual(InstrumentMacros.indices(in: ["Macro 10", "Macro 1 Amount", "Macros"]), [])
        XCTAssertEqual(InstrumentMacros.indices(in: []), [])
    }

    func testMacrosAreFoundUnderNamesOfTheirOwn() {
        let macros = ["Brightness", "Timbre", "Time", "Movement"]
        XCTAssertEqual(InstrumentMacros.indices(in: ["Volume", "Time"] + macros + ["FX1 Dry/Wet"]), [2, 3, 4, 5])
        XCTAssertEqual(InstrumentMacros.indices(in: ["Brightness", "Volume"] + macros), [2, 3, 4, 5], "all four, in a row")
        XCTAssertEqual(InstrumentMacros.indices(in: ["Brightness", "Timbre", "Dynamics", "St. Width"]), [0, 1, 2, 3])
        XCTAssertEqual(InstrumentMacros.indices(in: ["Volume", "Morph", "Color", "Time", "Motion", "FX A"]), [1, 2, 3, 4])
        XCTAssertEqual(InstrumentMacros.indices(in: ["Volume", "Tone", "Timbre", "Time", "Key Release Noise"]), [1, 2, 3], "Clavinet V")
        XCTAssertEqual(InstrumentMacros.indices(in: ["Volume", "Tone", "Timbre", "Time"]), [1, 2, 3], "at the end of the list")
        XCTAssertEqual(InstrumentMacros.indices(in: ["Volume", "Tone", "Timbre"]), [])
        XCTAssertEqual(InstrumentMacros.indices(in: ["MIDI Mode", "Timbre", "Drive/Reed", "Tremolo", "Vibrato", "Vibrato On/Off"]),
                       [1, 2, 3, 4], "VOX Continental V2")
        XCTAssertEqual(InstrumentMacros.indices(in: macros + ["Macro 1", "Macro 2"]), [4, 5], "\"Macro 1\" first")
        XCTAssertEqual(InstrumentMacros.indices(in: ["Brightness", "Stereo Width", "Reverb Level", "Algorithm"]), [])
        XCTAssertEqual(InstrumentMacros.indices(in: ["Volume", "Brightness", "Timbre", "Time"]), [])
        XCTAssertEqual(InstrumentMacros.names(plugin: macros, labels: [nil, "Grit", nil, nil]), ["Brightness", "Grit", "Time", "Movement"])
    }

    /// Analog Lab V's list as it has been observed around its macros, with a part 1 that a preset has named.
    private func analogLabNames(part1: [Int: String], part2InUse: Bool = false, both: [String]) -> [String] {
        let first = (0..<20).map { "P1 " + (part1[$0] ?? "Param\($0)") }
        let second = (0..<20).map { part2InUse && $0 % 2 == 1 ? "P2 Name \($0)" : "P2 Param\($0)" }
        // Three names of part 1 that stand elsewhere in the list, too few to be the part itself.
        return ["Volume", "P1 Volume", "P1 Pan", "P1 Active", "Tempo"] + first + second + both + ["Last"]
    }

    func testAnalogLabVsMacrosAreFoundByItsParts() {
        let numbers = ["Macro 1", "Macro 2", "Macro 3", "Macro 4"], shared = ["Brightness", "Timbre", "Time", "Movement"]
        let named = [0: "Volume", 1: "Color", 2: "FX A", 3: "Morph", 5: "Time", 7: "Motion"]
        for names in [analogLabNames(part1: named, both: numbers), analogLabNames(part1: named, part2InUse: true, both: shared),
                      analogLabNames(part1: [:], both: numbers)] {
            let parts = InstrumentMacros.parts(in: names)
            XCTAssertEqual(parts, InstrumentMacros.Parts(first: [6, 8, 10, 12], both: [45, 46, 47, 48], second: 25..<45))
            XCTAssertEqual(InstrumentMacros.indices(in: names), [6, 8, 10, 12])
            XCTAssertEqual(InstrumentMacros.indices(in: names, maximum: 2), [6, 8])
        }
        // The order of its VST3: more of each part after the twenty. The numbered four are found as before.
        let vst3 = (0..<24).map { "P1 Param\($0)" } + (0..<20).map { "P2 Param\($0)" } + ["P2 Volume", "P2 Pan", "P2 Active", "P2 Send"] + numbers
        XCTAssertNil(InstrumentMacros.parts(in: vst3))
        XCTAssertEqual(InstrumentMacros.indices(in: vst3), [48, 49, 50, 51])
        // Cut off before the four, one part short, and other instruments.
        XCTAssertNil(InstrumentMacros.parts(in: Array(analogLabNames(part1: named, both: numbers).prefix(48))))
        XCTAssertNil(InstrumentMacros.parts(in: (0..<60).map { "P1 Param\($0)" }))
        XCTAssertNil(InstrumentMacros.parts(in: numbers))
        XCTAssertNil(InstrumentMacros.parts(in: []))
    }

    func testAnalogLabVsOtherKnobsAndItsSlidersComeAfterTheMacros() {
        let later = ["P1 Volume", "P1 Pan", "P1 Active", "P1 Send Delay", "P1 Send Reverb", "P2 Volume", "P2 Pan", "P2 Active", "P2 Send Delay", "P2 Send Reverb",
                     "FXA Dry/Wet", "FXA Active", "FXB Dry/Wet", "Delay Volume", "Reverb Volume", "Master Bass", "Master Mid", "Master Treble"]
        let names = analogLabNames(part1: [1: "Color"], both: ["Macro 1", "Macro 2", "Macro 3", "Macro 4"]) + later
        let start = names.count - later.count, place = { (name: String) in start + later.firstIndex(of: name)! }
        let knobs = ["FXA Dry/Wet", "FXB Dry/Wet", "Delay Volume", "Reverb Volume"].map(place)
        let parts = InstrumentMacros.parts(in: names)
        XCTAssertEqual(parts?.first, [6, 8, 10, 12] + knobs + Array(16...23))
        XCTAssertEqual((16...23).map { names[$0] }, (11...18).map { "P1 Param\($0)" })
        XCTAssertEqual(parts?.both, [45, 46, 47, 48] + knobs + ["P1 Volume", "P1 Send Delay", "P1 Send Reverb", "P2 Volume", "P2 Send Delay", "P2 Send Reverb",
                                                              "Master Bass", "Master Mid"].map(place))
        XCTAssertEqual(InstrumentMacros.indices(in: names), parts?.first, "two pages of eight")
        // One of them missing.
        XCTAssertEqual(InstrumentMacros.parts(in: names.filter { $0 != "Delay Volume" })?.first, [6, 8, 10, 12])
    }

    func testWhatIsNoMacroIsNotCalledOne() {
        XCTAssertEqual([0, 3, 4, 7, 8, 15].map { InstrumentMacros.title($0, hasWindowKnobs: true) }, ["Macro 1", "Macro 4", "Knob 5", "Knob 8", "Slider 1", "Slider 8"])
        XCTAssertEqual(InstrumentMacros.title(8), "Macro 9")
        XCTAssertEqual(KnobChange.clear(8).title(macroCount: 16, hasWindowKnobs: true), "Restore Slider 1")
    }

    func testAnalogLabVsNamesFollowThePresetsParts() {
        let knobs = ["FXA Dry/Wet", "FXB Dry/Wet", "Delay Volume", "Reverb Volume"]
        XCTAssertEqual(InstrumentMacros.names(ofParts: ["P1 Color", "P1 Param3", "P1 Time", "P1 Motion"] + knobs + ["P1 Attack", "P1 Param12"], areBoth: false, labels: []),
                       ["Color", nil, "Time", "Motion"] + knobs + ["Attack", "Slider 2"])
        XCTAssertEqual(InstrumentMacros.names(ofParts: ["Brightness", "Timbre", "Time", "Movement"] + knobs + ["P1 Volume", "P2 Volume"], areBoth: true, labels: []),
                       ["Brightness", "Timbre", "Time", "Movement"] + knobs + ["P1 Volume", "P2 Volume"])
        XCTAssertEqual(InstrumentMacros.names(ofParts: ["", "", "", "", ""], areBoth: false, labels: []), [nil, nil, nil, nil, nil], "before the plugin has given any")
    }

    func testPart2IsInUseWhereAnyOfItsValuesIsNotZero() {
        XCTAssertFalse(InstrumentMacros.usesPart2([Float](repeating: 0, count: 20)))
        XCTAssertTrue(InstrumentMacros.usesPart2([Float](repeating: 0, count: 19) + [0.4]))
        XCTAssertFalse(InstrumentMacros.usesPart2([]))
    }

    func testAPart2ControlTheAppHasSetTellsNothing() {
        XCTAssertEqual(InstrumentMacros.telling([1, 2, 3, 4], set: [2], onKnobs: [9, 3]), [1, 4])
    }

    func testPart1sNamesLoseTheirPrefix() {
        XCTAssertEqual(InstrumentMacros.names(plugin: ["P1 Color", "P1 Morph", "P1 Time", "P1 Param7"], labels: []), ["Color", "Morph", "Time", nil])
        // Only where every name has it, and only "P1 ".
        XCTAssertEqual(InstrumentMacros.names(plugin: ["P1 Color", "Morph"], labels: []), ["P1 Color", "Morph"])
        XCTAssertEqual(InstrumentMacros.names(plugin: ["P2 Color", "P2 Morph"], labels: []), ["P2 Color", "P2 Morph"])
        XCTAssertEqual(InstrumentMacros.names(plugin: ["Brightness", "Timbre", "Time", "Movement"], labels: []), ["Brightness", "Timbre", "Time", "Movement"])
    }

    func testMiniFreakVsFourMacrosAreFoundAfterItsOwnTwo() {
        let shared = ["Brightness", "Timbre", "Macro 1", "Macro 2"]
        XCTAssertEqual(InstrumentMacros.indices(in: ["Cutoff", "Macro 1", "Macro 2", "Uni Spread"] + shared), [4, 5, 6, 7])
        XCTAssertEqual(InstrumentMacros.indices(in: ["Macro 1", "Macro 2"] + shared, maximum: 3), [2, 3, 4])
        XCTAssertEqual(InstrumentMacros.names(plugin: shared, labels: [nil, nil, nil, nil]), shared, "none is a default name in its place")
        XCTAssertEqual(InstrumentMacros.indices(in: ["Macro 1", "Macro 2", "Macro 3", "Macro 4", "Brightness", "Timbre", "Time", "Movement"]),
                       [0, 1, 2, 3], "CZ V and DX7 V")
    }

    func testMacrosAreFoundInAGroup() {
        let names = ["Volume", "Macros: Shine", "Macros: Grit", "Macros: Air", "A Macro Shine: Amount 1", "Macros: Later"]
        XCTAssertEqual(InstrumentMacros.indices(in: names), [1, 2, 3], "the first ones in a row")
        XCTAssertEqual(InstrumentMacros.indices(in: names, maximum: 2), [1, 2])
        XCTAssertEqual(InstrumentMacros.indices(in: names + ["Macro 1"]), [6], "\"Macro 1\" first")
        XCTAssertEqual(InstrumentMacros.indices(in: ["Macros:", "Midi Split: Macro Shine A On"]), [])
        XCTAssertEqual(InstrumentMacros.names(plugin: Array(names[1...3]), labels: []), ["Shine", "Grit", "Air"])
        XCTAssertEqual(InstrumentMacros.names(plugin: Array(names[1...3]), labels: [nil, "Fuzz"]), ["Shine", "Fuzz", "Air"])
    }

    func testMacrosNamedMacroPluginAreFoundAndHaveNoNameOfTheirOwn() {
        let names = (1...8).map { "MACRO PLUGIN \($0)" }
        XCTAssertEqual(InstrumentMacros.indices(in: names + ["Disabled"]), Array(0..<8))
        XCTAssertEqual(InstrumentMacros.names(plugin: Array(names.prefix(2)), labels: []), [nil, nil])
        XCTAssertEqual(InstrumentMacros.names(plugin: ["MACRO PLUGIN 1", "2: Grit"], labels: []), [nil, "Grit"])
    }

    func testAValueSetIsKeptUntilThePluginReportsAChange() {
        var readings = MacroReadings(count: 2)
        XCTAssertEqual(readings.value(0, reported: 0.2), 0.2)
        readings.didSet(0, to: 0.6)
        XCTAssertEqual(readings.value(0, reported: 0.2), 0.6, "the plugin still reports the old value")
        XCTAssertEqual(readings.value(0, reported: 0.2), 0.6)
        XCTAssertEqual(readings.value(1, reported: 0.4), 0.4, "the other macro is as reported")
        XCTAssertEqual(readings.value(0, reported: 0.6), 0.6)
        XCTAssertEqual(readings.value(0, reported: 0.2), 0.2, "moved in the plugin since")
        readings.didSet(0, to: 0.9)
        XCTAssertEqual(readings.value(0, reported: 0.5), 0.5, "a change to another value is the plugin's")
        XCTAssertEqual(readings.value(0, reported: 0.5), 0.5)
        readings.didSet(5, to: 1)
        XCTAssertEqual(readings.value(5, reported: 0.1), 0.1, "no such macro")
    }

    func testAValueThePluginMayHaveLostIsSentAgain() {
        var readings = MacroReadings(count: 2)
        _ = readings.value(0, reported: 0.2)
        XCTAssertNil(readings.valueToResend(0), "nothing was set")
        readings.didSet(0, to: 0.6)
        _ = readings.value(0, reported: 0.2)
        XCTAssertEqual(readings.valueToResend(0), 0.6)
        XCTAssertNil(readings.valueToResend(1), "the other macro")
        _ = readings.value(0, reported: 0.6)
        XCTAssertNil(readings.valueToResend(0), "it has arrived")
        readings.didSet(0, to: 0.9)
        _ = readings.value(0, reported: 0.3)
        XCTAssertNil(readings.valueToResend(0), "the plugin has changed it since")
        XCTAssertNil(readings.valueToResend(5), "no such macro")
    }

    func testTheLastValueOfATurnIsSentAgainWhenOnlyTheOneBeforeArrived() {
        var readings = MacroReadings(count: 1)
        _ = readings.value(0, reported: 0.2)
        for value in [0.3, 0.4, 0.5] { readings.didSet(0, to: value) }
        XCTAssertEqual(readings.value(0, reported: 0.4), 0.5, "the plugin is on its way")
        XCTAssertEqual(readings.valueToResend(0), 0.5)
        XCTAssertEqual(readings.value(0, reported: 0.5), 0.5)
        XCTAssertNil(readings.valueToResend(0))
        XCTAssertEqual(readings.value(0, reported: 0.4), 0.4, "moved in the plugin after the turn")
        for value in [0.6, 0.7] { readings.didSet(0, to: value) }
        XCTAssertEqual(readings.value(0, reported: 0.9), 0.9, "a value not in the turn is the plugin's")
        XCTAssertNil(readings.valueToResend(0))
    }

    func testAPluginThatReportsLateIsSentAValueOnlyAFewTimes() {
        var readings = MacroReadings(count: 1)
        _ = readings.value(0, reported: 0.2)
        func sent() -> Int {
            (0..<20).filter { _ in
                XCTAssertEqual(readings.value(0, reported: 0.2), 0.6)
                return readings.valueToResend(0) != nil
            }.count
        }
        readings.didSet(0, to: 0.6)
        XCTAssertEqual(sent(), 5)
        XCTAssertEqual(sent(), 0)
        readings.didSet(0, to: 0.6)
        XCTAssertEqual(sent(), 5, "a new turn starts anew")
    }

    func testAValueSetBeforeAnyReportIsKept() {
        var readings = MacroReadings(count: 1)
        readings.didSet(0, to: 0.6)
        XCTAssertEqual(readings.value(0, reported: 0), 0.6)
        XCTAssertEqual(readings.value(0, reported: 0.1), 0.1)
    }

    /// CZ V's and DX7 V's preset files spell the labels' fields in ways of their own (docs/ARTURIA.md, section 4).
    func testEachSpellingOfTheLabelsIsRead() {
        for spelling in ["Macro1_Name", "Macro1Name", "Macro 1 Name"] {
            let state = archive("Test Tone", macro1: "Shine").replacingOccurrences(of: "11 Macro1_Name", with: "\(spelling.count) \(spelling)")
            XCTAssertEqual(preset(in: ["Controller State": state])?.macroLabels, ["Shine", nil, nil, nil], spelling)
        }
    }

    func testALabelFilledUpWithSpacesIsTrimmed() {
        XCTAssertEqual(preset(in: ["Controller State": archive("Test Tone", macro1: "Shine     ")])?.macroLabels.first, "Shine")
        XCTAssertEqual(preset(in: ["Controller State": archive("Test Tone", macro1: "    ")])?.macroLabels.first, .some(nil))
    }

    func testTheMacrosOwnNumbersAreTakenOffTheirNames() {
        func names(_ plugin: String...) -> [String?] { InstrumentMacros.names(plugin: plugin, labels: []) }
        XCTAssertEqual(names("1: Shine", "2: Grit", "3: Air"), ["Shine", "Grit", "Air"])
        XCTAssertEqual(names("1 - Cutoff", "2-Drive", "3 – Air"), ["Cutoff", "Drive", "Air"])
        XCTAssertEqual(names("01. Cutoff", "[2] Drive", "Macro 3: Air"), ["Cutoff", "Drive", "Air"])
        XCTAssertEqual(names("1: Cutoff", "Macro 2", "", "4: Macro 4"), ["Cutoff", nil, nil, nil])
        XCTAssertEqual(names("M1: -", "M2: Drive"), [nil, "Drive"])
        XCTAssertEqual(names("1: Cutoff"), ["Cutoff"])
        // Names that only begin with a number.
        XCTAssertEqual(names("Rate", "2-Step", "3rd Osc"), ["Rate", "2-Step", "3rd Osc"])
        XCTAssertEqual(names("Macro 1", "2-Step"), [nil, "2-Step"])
        XCTAssertEqual(names("1.5 Detune", "2.5 Detune"), ["1.5 Detune", "2.5 Detune"])
        XCTAssertEqual(names("2: Cutoff", "1: Drive"), ["2: Cutoff", "1: Drive"], "not their own numbers")
        XCTAssertEqual(InstrumentMacros.names(plugin: ["Macro 1", "Macro 2"], labels: ["1: Shine", "2: Air"]), ["Shine", "Air"])
        XCTAssertEqual(InstrumentMacros.indices(in: ["Volume", "M1: -", "M2: Drive"]), [1, 2])
        XCTAssertEqual(InstrumentMacros.indices(in: ["01 empty", "02 empty", "03 empty", "Gain"]), [0, 1, 2])
        XCTAssertEqual(names("Shine", "02 empty", "3: Air"), ["Shine", nil, "3: Air"])
    }

    func testAPresetsLabelWinsOverThePluginsName() {
        XCTAssertEqual(InstrumentMacros.names(plugin: ["Macro1", "GRIT", "", "Macro 4", "Macro 1"], labels: ["Shine", nil, "Air"]),
                       ["Shine", "GRIT", "Air", nil, "Macro 1"])
    }

    // MARK: The setup

    private func inTemporaryFolder(_ body: (InstrumentSetupStore) throws -> Void) rethrows {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(InstrumentSetupStore(folder: folder.appendingPathComponent("App")))
    }

    private let synth = InstrumentID(type: 1, subtype: 2, manufacturer: 3, name: "Synth", maker: "Maker")

    func testTheSetupIsSavedAndReadBack() throws {
        try inTemporaryFolder { store in
            XCTAssertNil(try store.load())
            var rack = InstrumentRack()
            let first = try XCTUnwrap(rack.add(synth, sound: KeptSound(id: UUID(), state: Data([1, 2]))) { _ in 8 })
            _ = rack.add(synth, sound: nil) { _ in 8 }
            rack.change(first) {
                $0.outputUID = "uid"
                $0.firstOutput = 3
                $0.isActive = false
                var effect = EffectSetup(effect: synth)
                (effect.isOn, effect.state) = (false, Data([3]))
                $0.effects = [effect]
                $0.setPlays(false, KeyboardID(uniqueID: 5, name: "Keys DAW"))
            }
            rack.bufferSize = 128
            rack.tempo.beatsPerMinute = 93.5
            rack.tempo.clockSource = KeyboardID(uniqueID: 6, name: "Drums")
            rack.select(first)
            try store.save(rack)
            XCTAssertEqual(try store.load(), rack)
        }
    }

    func testASetupWithFewerFieldsGetsTheDefaults() throws {
        let old: [String: Any] = ["outputName": "Interface", "firstOutput": Int.max]
        let data = try PropertyListSerialization.data(fromPropertyList: old, format: .binary, options: 0)
        let setup = try PropertyListDecoder().decode(InstrumentSetup.self, from: data)
        XCTAssertEqual(setup.outputName, "Interface")
        XCTAssertEqual(setup.bufferSize, InstrumentSetup().bufferSize)
        XCTAssertEqual(setup.excludedKeyboards, [])
        XCTAssertEqual(setup.firstOutput, 4096, "held to what a device could have")
        let empty = try PropertyListSerialization.data(fromPropertyList: [String: Any](), format: .binary, options: 0)
        XCTAssertThrowsError(try PropertyListDecoder().decode(InstrumentSetup.self, from: empty), "not a setup")
    }

    func testAnUnreadableFileIsKept() throws {
        try inTemporaryFolder { store in
            try store.save(InstrumentRack())
            try Data([9]).write(to: store.file)
            XCTAssertThrowsError(try store.load())
            XCTAssertEqual(try Data(contentsOf: store.unreadableFile), Data([9]))
            XCTAssertNil(try store.load())
        }
    }

    func testTheLoadingMark() throws {
        try inTemporaryFolder { store in
            XCTAssertFalse(store.endedWhileLoading)
            try store.beginLoading()
            XCTAssertTrue(store.endedWhileLoading)
            store.endLoading()
            XCTAssertFalse(store.endedWhileLoading)
        }
    }

    func testTheRecentInstrumentsAreTheNewestFirstEachOnce() {
        func instrument(_ code: UInt32) -> InstrumentID { InstrumentID(type: 1, subtype: code, manufacturer: 3, name: "\(code)", maker: "Maker") }
        var recents: [InstrumentID] = []
        for code: UInt32 in [1, 2, 3, 1, 4, 5, 6] { recents = instrument(code).addedToRecents(recents) }
        XCTAssertEqual(recents.map(\.subtype), [6, 5, 4, 1, 3])
        XCTAssertEqual(instrument(6).addedToRecents(recents), recents)
    }

    func testAnotherInstrumentStartsWithoutTheState() {
        var setup = InstrumentSetup()
        setup.choose(synth)
        setup.state = Data([1])
        var renamed = synth
        renamed.name = "Synth 2"
        setup.choose(renamed)
        XCTAssertNotNil(setup.state, "the same instrument under a new name")
        setup.choose(InstrumentID(type: 1, subtype: 9, manufacturer: 3, name: "Other", maker: "Maker"))
        XCTAssertNil(setup.state)
    }

    func testEachInstrumentGetsItsLastStateBack() throws {
        let other = InstrumentID(type: 1, subtype: 9, manufacturer: 3, name: "Other", maker: "Maker")
        try inTemporaryFolder { store in
            var setup = InstrumentSetup()
            setup.bufferSize = 256
            try store.choose(synth, in: &setup)
            XCTAssertNil(setup.state, "nothing saved yet")
            setup.state = Data([1])
            try store.choose(other, in: &setup)
            XCTAssertEqual(setup.instrument, other)
            XCTAssertNil(setup.state, "not the state of the one before")
            setup.state = Data([2])
            var renamed = synth
            renamed.name = "Synth 2"
            try store.choose(renamed, in: &setup)
            XCTAssertEqual(setup.state, Data([1]), "also under a new name")
            setup.state = Data([3])
            try store.choose(nil, in: &setup)
            XCTAssertNil(setup.state)
            try store.choose(other, in: &setup)
            XCTAssertEqual(setup.state, Data([2]))
            try store.choose(synth, in: &setup)
            XCTAssertEqual(setup.state, Data([3]), "the last one, also after None")
            XCTAssertEqual(setup.bufferSize, 256, "the rest is kept")
        }
    }

    func testChoosingTheSameInstrumentKeepsItsState() throws {
        try inTemporaryFolder { store in
            var setup = InstrumentSetup()
            try store.choose(synth, in: &setup)
            setup.state = Data([1])
            try store.choose(synth, in: &setup)
            XCTAssertEqual(setup.state, Data([1]))
        }
    }

    func testADiscardedStateDoesNotComeBack() throws {
        try inTemporaryFolder { store in
            var setup = InstrumentSetup()
            try store.choose(synth, in: &setup)
            setup.state = Data([1])
            try store.choose(nil, in: &setup)
            try store.choose(synth, in: &setup)
            let sound = setup.soundID
            try store.discardState(in: &setup)
            XCTAssertNil(setup.state)
            XCTAssertNotEqual(setup.soundID, sound, "what it is given next is another sound")
            XCTAssertEqual(try Data(contentsOf: store.discardedStateFile(of: synth, sound: sound)), Data([1]), "set aside, not lost")
            XCTAssertEqual(setup.instrument, synth)
            try store.choose(nil, in: &setup)
            try store.choose(synth, in: &setup)
            XCTAssertNil(setup.state)
        }
    }

    func testTwoCopiesOfAnInstrumentKeepTheirSoundsApart() throws {
        try inTemporaryFolder { store in
            var rack = InstrumentRack()
            func add() -> UUID? { rack.add(synth, sound: store.keptSound(of: synth, inUse: rack.soundIDs(of: synth))) { _ in 8 } }
            func remove(_ id: UUID) throws {
                try store.keepState(of: XCTUnwrap(rack[id]))
                rack.remove(id)
            }
            let first = try XCTUnwrap(add()), second = try XCTUnwrap(add())
            rack.change(first) { $0.state = Data([1]) }
            rack.change(second) { $0.state = Data([2]) }
            try remove(first)
            try remove(second)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.statesFolder.path).count, 2)
            let sounds = try [XCTUnwrap(add()), XCTUnwrap(add()), XCTUnwrap(add())].map { rack[$0]?.state }
            XCTAssertEqual(Set(sounds.prefix(2)), [Data([1]), Data([2])], "each once")
            XCTAssertNil(sounds[2], "none is given to two")
        }
    }

    func testTheSoundKeptByAnEarlierVersionComesBack() throws {
        try inTemporaryFolder { store in
            try FileManager.default.createDirectory(at: store.statesFolder, withIntermediateDirectories: true)
            // As that version named it, with one that it set aside.
            try Data([1]).write(to: store.statesFolder.appendingPathComponent("1-2-3.plist"))
            try Data([9]).write(to: store.statesFolder.appendingPathComponent("1-2-3.discarded.plist"))
            let sound = try XCTUnwrap(store.keptSound(of: synth))
            XCTAssertEqual(sound.state, Data([1]))
            XCTAssertNil(store.keptSound(of: synth, inUse: [sound.id]))
        }
    }

    func testTheSoundKeptLastComesBackFirst() throws {
        try inTemporaryFolder { store in
            var setups = [Data([1]), Data([2]), Data([3])].map { state in
                var setup = InstrumentSetup()
                (setup.instrument, setup.state) = (synth, state)
                return setup
            }
            for (setup, age) in zip(setups, [30.0, 10, 20]) {
                try store.keepState(of: setup)
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: store.stateFile(of: synth, sound: setup.soundID).path)
            }
            XCTAssertEqual(store.keptSound(of: synth)?.state, Data([2]))
            XCTAssertEqual(store.keptSound(of: synth, inUse: [setups[1].soundID])?.state, Data([3]))
            // One set aside doesn't take the place of another that was.
            let sound = setups[0].soundID
            try store.discardState(in: &setups[0])
            (setups[0].soundID, setups[0].state) = (sound, Data([4]))
            try store.discardState(in: &setups[0])
            let files = try FileManager.default.contentsOfDirectory(at: store.statesFolder, includingPropertiesForKeys: nil)
            XCTAssertEqual(Set(try files.filter { $0.lastPathComponent.hasSuffix(".discarded.plist") }.map { try Data(contentsOf: $0) }), [Data([1]), Data([4])])
        }
    }

    func testAnUnreadableFileDoesNotBringBackAnOlderSetup() throws {
        try inTemporaryFolder { store in
            try store.save(InstrumentRack())
            try PropertyListEncoder().encode(InstrumentSetup()).write(to: store.oldFile)
            try Data([9]).write(to: store.file)
            XCTAssertThrowsError(try store.load(), "the user is told")
            XCTAssertNil(try store.load(), "and then starts with none")
        }
    }

    func testAStateThatCannotBeSavedStopsTheChoice() throws {
        let other = InstrumentID(type: 1, subtype: 9, manufacturer: 3, name: "Other", maker: "Maker")
        try inTemporaryFolder { store in
            var setup = InstrumentSetup()
            setup.choose(synth)
            setup.state = Data([1])
            try store.save(InstrumentRack())
            // A file where the folder should be.
            try Data().write(to: store.statesFolder)
            XCTAssertThrowsError(try store.choose(other, in: &setup))
            XCTAssertEqual(setup.instrument, synth, "its sound would be lost")
            XCTAssertEqual(setup.state, Data([1]))
            XCTAssertThrowsError(try store.discardState(in: &setup))
            XCTAssertEqual(setup.state, Data([1]))
        }
    }

    func testKeyboardsPlayUnlessTurnedOff() {
        var setup = InstrumentSetup()
        let keys = KeyboardID(uniqueID: 1, name: "Keys")
        XCTAssertFalse(setup.excludes(keys))
        setup.setPlays(false, keys)
        setup.setPlays(false, keys)
        XCTAssertEqual(setup.excludedKeyboards.count, 1)
        XCTAssertTrue(setup.excludes(KeyboardID(uniqueID: 2, name: "Keys")), "the same keyboard on another port")
        setup.setPlays(true, KeyboardID(uniqueID: 2, name: "Keys"))
        XCTAssertFalse(setup.excludes(keys))
    }

    func testSavingWaitsUntilChangesAndPlayingSettle() {
        var schedule = SaveSchedule()
        XCTAssertFalse(schedule.isDue(now: 100, lastPlayed: nil))
        schedule.changed(now: 100)
        XCTAssertFalse(schedule.isDue(now: 101.9, lastPlayed: nil))
        XCTAssertTrue(schedule.isDue(now: 102, lastPlayed: 50))
        XCTAssertFalse(schedule.isDue(now: 102, lastPlayed: 101))
        schedule.changed(now: 159)
        XCTAssertTrue(schedule.isDue(now: 160, lastPlayed: 160), "the longest wait")
        schedule.saved()
        XCTAssertFalse(schedule.isDue(now: 300, lastPlayed: nil))
    }

    // MARK: Keyboards

    func testTheRotoControlAndTheAppsOwnPortAreNotOffered() {
        XCTAssertFalse(KeyboardMessages.isOffered("Roto-Control", ownPortName: nil))
        XCTAssertFalse(KeyboardMessages.isOffered("Performance Bridge", ownPortName: "Performance Bridge"))
        XCTAssertTrue(KeyboardMessages.isOffered("KeyLab 61 mk3 MIDI", ownPortName: "Performance Bridge"))
    }

    func testOnlyChannelMessagesPass() {
        let words: [UInt32] = [
            0x2090_3C64,                            // note on
            0x10F8_0000,                            // clock
            0x3016_0102, 0x0304_0506,               // SysEx, whose second word must not be read as a message
            0x3016_0102, 0x2090_4040,
            0x4090_3C00, 0x2090_0000,               // a MIDI 2.0 note
            0x20C1_0500, 0x20E2_0040,               // program, bend
            0x2090_3C00,
        ]
        var seen: [[UInt8]] = []
        words.withUnsafeBufferPointer { buffer in
            KeyboardMessages.forEach(in: buffer) { bytes, count in seen.append(Array([bytes.0, bytes.1, bytes.2].prefix(count))) }
        }
        XCTAssertEqual(seen, [[0x90, 0x3C, 0x64], [0xC1, 5], [0xE2, 0, 0x40], [0x90, 0x3C, 0]])
    }

    // MARK: The instrument's process

    func testTheProcessALoadStartedIsTheInstruments() {
        var processes = InstrumentProcesses()
        processes.began(1, running: [10])
        processes.loaded(1, running: [10, 20])
        XCTAssertEqual(processes.owned[1], [20])
        // macOS uses the same one for the next instrument, or a new one, and the last one's may still be there.
        processes.released(1)
        processes.began(2, running: [10, 20])
        processes.loaded(2, running: [10, 20])
        XCTAssertEqual(processes.owned[2], [20])
        processes.released(2)
        processes.began(3, running: [10, 20])
        processes.loaded(3, running: [10, 20, 30])
        XCTAssertEqual(processes.owned[3], [20, 30], "either")
        processes.released(3)
        processes.began(4, running: [10, 30])
        processes.loaded(4, running: [10, 40])
        XCTAssertEqual(processes.owned[4], [40], "those that have ended don't count")
    }

    func testTheProcessOfADroppedLoadCounts() {
        // Another instrument was chosen while the first was loading, and macOS puts it in the first one's process,
        // while another program starts one of its own.
        var over = InstrumentProcesses()
        over.began(1, running: [])
        over.began(2, running: [20])
        over.dropped(1, running: [20])
        over.loaded(2, running: [20, 99])
        XCTAssertEqual(over.owned[2], [20, 99], "so neither is ended")

        var pending = InstrumentProcesses()
        pending.began(1, running: [])
        pending.began(2, running: [20])
        pending.loaded(2, running: [20])
        XCTAssertEqual(pending.owned[2], [20], "the first load isn't over yet")
        pending.dropped(1, running: [20, 30])
        XCTAssertEqual(pending.owned[2], [20], "a process that came later isn't the loaded instrument's")
        pending.released(2)
        pending.began(3, running: [20, 30])
        pending.loaded(3, running: [30])
        XCTAssertEqual(pending.owned[3], [30], "but may be the next one's")
    }

    func testALoadIsGivenUpOnlyWhereAnotherIsStuck() {
        XCTAssertNil(LoadCheck.problem("Pigments", stuck: 0), "it may only be slow")
        XCTAssertEqual(LoadCheck.problem("Pigments", stuck: 1)?.hasPrefix("Pigments didn’t load."), true)
        var processes = InstrumentProcesses()
        processes.began(1, running: [])
        XCTAssertEqual(processes.unanswered(before: 1), 0, "the load itself doesn't count")
        processes.began(2, running: [7])
        XCTAssertEqual(processes.unanswered(before: 2), 1)
        processes.dropped(1, running: [7])
        XCTAssertEqual(processes.unanswered(before: 2), 0)
    }

    func testAProcessLeftByAFailedLoadCounts() {
        var processes = InstrumentProcesses()
        processes.began(1, running: [])
        processes.dropped(1, running: [20])
        // The second try has the same number.
        processes.began(1, running: [20])
        processes.loaded(1, running: [20])
        XCTAssertEqual(processes.owned[1], [20])
    }

    func testANoticeThatAProcessEndedCountsWhereItMayBeThePlugins() {
        XCTAssertFalse(InstrumentProcesses.mayHaveEnded([20, 30], running: [20, 30, 40], isVersion3: false), "all still run")
        XCTAssertTrue(InstrumentProcesses.mayHaveEnded([20, 30], running: [30, 40], isVersion3: false))
        XCTAssertTrue(InstrumentProcesses.mayHaveEnded([], running: [30], isVersion3: false), "its process wasn’t found")
        XCTAssertTrue(InstrumentProcesses.mayHaveEnded([20], running: [20], isVersion3: true), "those are another plugin’s")
    }

    func testOnlyAPluginsOwnProcessMayBeEnded() {
        var processes = InstrumentProcesses()
        processes.began(1, running: [])
        processes.loaded(1, running: [20])
        processes.began(2, running: [20])
        processes.loaded(2, running: [20, 30])
        XCTAssertEqual(processes.certain(1, running: [20, 30]), 20)
        XCTAssertEqual(processes.certain(2, running: [20, 30]), 30)
        XCTAssertNil(processes.certain(2, running: [20]), "it has ended")
        // No new process, so the third may be in either.
        processes.began(3, running: [20, 30])
        processes.loaded(3, running: [20, 30])
        XCTAssertEqual(processes.owned[3], [20, 30])
        for load in 1...3 { XCTAssertNil(processes.certain(load, running: [20, 30]), "\(load)") }
        processes.released(3)
        XCTAssertEqual(processes.certain(1, running: [20, 30]), 20)
        processes.released(1)
        processes.began(4, running: [20, 30])
        processes.loaded(4, running: [20, 30, 40])
        XCTAssertEqual(processes.owned[4], [20, 40], "what the first left behind may be used again")
        XCTAssertNil(processes.certain(4, running: [20, 30, 40]))
        XCTAssertEqual(processes.certain(4, running: [30, 40]), 40, "once that one has ended")
    }

    // MARK: The output

    func testTheAudioFollowsTheDefaultOutputOnlyWhenItPlaysToIt() {
        func reason(isRunning: Bool = true, rate: Double? = 48000, follows: Bool = true, standard: UInt32? = 5) -> String? {
            AudioCheck.reasonToRestart(isRunning: isRunning, rate: rate, startedRate: 48000, follows: follows, device: 5, standard: standard)
        }
        XCTAssertNil(reason())
        XCTAssertNotNil(reason(standard: 6))
        XCTAssertNil(reason(follows: false, standard: 6), "a device the user chose is kept")
        XCTAssertNil(reason(standard: nil), "macOS names none just now")
        XCTAssertNotNil(reason(isRunning: false))
        XCTAssertNotNil(reason(rate: 44100, follows: false))
        XCTAssertNotNil(reason(rate: nil, follows: false), "the device is gone")
    }
}
