import XCTest
@testable import ArturiaControl

/// The file contents below are made up in the layout read from Arturia's files (docs/ARTURIA.md,
/// section 4); none is copied from them.
final class ArturiaFilesTests: XCTestCase {
    /// A string as the preset files write one: its length, a space, and its bytes.
    private func string(_ text: String, paddedTo length: Int? = nil) -> [UInt8] {
        var bytes = Array(text.utf8)
        if let length { bytes += [UInt8](repeating: 0, count: max(length - bytes.count, 0)) }
        return Array("\(bytes.count) ".utf8) + bytes
    }

    /// A made-up preset file.
    private func preset(name: String, subtype: String? = nil, type: String? = "Keys", labels: [String],
                        values: [Double] = [0, 0, 0, 0], volume: Double? = nil, padded: Bool = true,
                        labelKey: (Int) -> String = { "Macro\($0)_Name" }, version: String? = nil, effects: [Double] = []) -> [UInt8] {
        var bytes = Array("22 serialization::archive 10 0 7 0 7 ".utf8) + string(name) + Array(" 4 Bank 0 ".utf8)
        if let version { bytes += Array("23 A made-up description 1639054181 ".utf8) + string(version) + Array(" ".utf8) }
        bytes += Array("18 OriginalPresetName ".utf8) + string(name)
        if let subtype { bytes += Array(" 7 Subtype ".utf8) + string(subtype) }
        if let type { bytes += Array(" 4 Type ".utf8) + string(type) }
        bytes += Array(" 15 Aftertouch Type 0 6 Legato 1".utf8)
        for (index, value) in values.enumerated() { bytes += Array(" 6 Macro\(index + 1) \(value)".utf8) }
        if let volume { bytes += Array(" 12 MasterVolume \(volume)".utf8) }
        for (index, label) in labels.enumerated() {
            bytes += Array(" ".utf8) + string(labelKey(index + 1)) + Array(" ".utf8) + string(label, paddedTo: padded ? 16 : nil)
        }
        for (index, value) in effects.enumerated() { bytes += Array(" ".utf8) + string("FX\(index + 1)_ModuleType") + Array(" \(value)".utf8) }
        return bytes + Array(" 11 MicroTuning 0\n".utf8)
    }

    func testPresetFile() {
        let file = ArturiaPresetFile(bytes: preset(name: "Glass Threads", subtype: "Evolving Keys",
                                                   labels: ["Timbre", "Time", "Inharmonicity", "Delay"],
                                                   values: [0, 0.8, 0, 0.272], volume: 0.544))
        XCTAssertEqual(file, ArturiaPresetFile(name: "Glass Threads", kind: "Evolving Keys",
                                               macroLabels: ["Timbre", "Time", "Inharmonicity", "Delay"],
                                               macroValues: [0, 0.8, 0, 0.272], masterVolume: 0.544))
        // No subtype: the type. Labels without padding, as some instruments write them.
        let plain = ArturiaPresetFile(bytes: preset(name: "Start", type: "Template", labels: ["Brightness", "", "Time", "Movement"], padded: false))
        XCTAssertEqual(plain?.kind, "Template")
        XCTAssertEqual(plain?.macroLabels, ["Brightness", "", "Time", "Movement"])
        XCTAssertNil(plain?.masterVolume)
        // Neither, and fewer labels.
        let bare = ArturiaPresetFile(bytes: preset(name: "Bare", type: nil, labels: ["One"]))
        XCTAssertEqual(bare?.kind, "")
        XCTAssertEqual(bare?.macroLabels, ["One", nil, nil, nil])
        // Not a preset file, and one cut short.
        XCTAssertNil(ArturiaPresetFile(bytes: Array("<?xml version=\"1.0\"?>".utf8)))
        XCTAssertNil(ArturiaPresetFile(bytes: Array("22 serialization::archive 10 0 7 0 7 30 Short".utf8)))
        XCTAssertNil(ArturiaPresetFile(bytes: []))
    }

    func testALengthThatWouldOverflowIsRefused() {
        // A length too large to add to the position must not stop the program.
        _ = ArturiaPresetFile(bytes: Array("22 serialization::archive 1 2 3 4 5 9223372036854775807 x".utf8))
    }

    func testMatchingByNameKindAndValues() {
        let lead = ArturiaPresetFile(name: "Welcome", kind: "Dirty Lead", macroLabels: ["Timbre", "Time", "Deep", "FX"],
                                     macroValues: [0.628, 0, 0, 0.1], masterVolume: 0.636)
        let template = ArturiaPresetFile(name: "Welcome", kind: "Template", macroLabels: ["Timbre", "Time", "Unison", "Reverb"],
                                         macroValues: [0, 0, 0, 0], masterVolume: 0.673)
        let both = [lead, template]
        // The name alone leaves two presets with different labels.
        XCTAssertNil(ArturiaPresetMatch.macroLabels(among: both, name: "Welcome", kind: ""))
        // The type settles it.
        XCTAssertEqual(ArturiaPresetMatch.macroLabels(among: both, name: "Welcome", kind: "Template"), template.macroLabels)
        XCTAssertEqual(ArturiaPresetMatch.macroLabels(among: both, name: "Welcome", kind: "Dirty Lead"), lead.macroLabels)
        // So do the values, within 1 of the file's (0.673 × 127 is 85.5; 86 has been seen).
        XCTAssertEqual(ArturiaPresetMatch.macroLabels(among: both, name: "Welcome", kind: "", macroValues: [0, 0, 0, 0], volume: 86),
                       template.macroLabels)
        XCTAssertEqual(ArturiaPresetMatch.macroLabels(among: both, name: "Welcome", kind: "", macroValues: [80, nil, nil, nil]),
                       lead.macroLabels)
        // A type neither has is no filter; values that fit neither give nothing.
        XCTAssertNil(ArturiaPresetMatch.macroLabels(among: both, name: "Welcome", kind: "Pad"))
        XCTAssertNil(ArturiaPresetMatch.macroLabels(among: both, name: "Welcome", kind: "", macroValues: [40, 0, 0, 0]))
        // Presets that agree on their labels need no telling apart.
        var twin = lead
        twin.kind = "Pad"
        XCTAssertEqual(ArturiaPresetMatch.macroLabels(among: [lead, twin], name: "Welcome", kind: ""), lead.macroLabels)
        // No such name.
        XCTAssertNil(ArturiaPresetMatch.macroLabels(among: both, name: "Goodbye", kind: ""))
        XCTAssertNil(ArturiaPresetMatch.macroLabels(among: [], name: "Welcome", kind: ""))
    }

    func testANameIsSentCutTo15Characters() {
        XCTAssertTrue(ArturiaPresetMatch.name("Hang Me Some Melodies", matchesSent: "Hang Me Some Me"))
        XCTAssertTrue(ArturiaPresetMatch.name("Hanging Threads", matchesSent: "Hanging Threads"))
        XCTAssertFalse(ArturiaPresetMatch.name("Welcome Back", matchesSent: "Welcome"), "a short name is whole")
        XCTAssertFalse(ArturiaPresetMatch.name("Welcome", matchesSent: "Welcome Back"))
        let melodies = ArturiaPresetFile(name: "Hang Me Some Melodies", kind: "Bells", macroLabels: ["Timbre", "Pluck It", "Lo-Fi", "Delay"])
        XCTAssertEqual(ArturiaPresetMatch.macroLabels(among: [melodies], name: "Hang Me Some Me", kind: "Bells"), melodies.macroLabels)
    }

    func testParameterFiles() {
        let midi = """
            <rootnode>
            \t<midiconfig name="Default">
            \t\t<assignment controller="93" channel="0" paramid="9" min="0.000000" max="1.000000" isrelative="0"/>
            \t</midiconfig>
            \t<midiconfig name="KeyLab">
                    <assignment controller="16" paramid="3" isrelative="0" min="0.000000" max="1.000000" channel="0"/>
                    <assignment controller="17" paramid="0" isrelative="0" min="0.000000" max="1.000000" channel="0"/>
                    <assignment controller="74" paramid="1" isrelative="0" min="0.000000" max="1.000000" channel="0"/>
                    <assignment controller="93" paramid="2" isrelative="0" min="0.000000" max="1.000000" channel="0"/>
                    <assignment controller="85" paramid="40" isrelative="0" min="0.000000" max="1.000000" channel="0"/>
            \t</midiconfig>
            \t<midiconfig name="Other">
            \t\t<assignment controller="16" paramid="1" isrelative="0"/>
            \t</midiconfig>
            </rootnode>
            """
        let names = """
            <rootnode>
            <vst>
            <param name="Volume" display_name="Main Volume"/>
            <param name="M1" display_name="Macro 1"/>
            <param name="Cut" display_name="Cutoff"/>
            <param name="Res" display_name="Resonance"/>
            </vst>
            <other>
            <param name="X" display_name="Not This"/>
            </other>
            </rootnode>
            """
        XCTAssertEqual(ArturiaParameterFiles.assignments(inMIDIConfigurations: midi), [16: 3, 17: 0, 74: 1, 93: 2, 85: 40])
        XCTAssertEqual(ArturiaParameterFiles.assignments(inMIDIConfigurations: midi, configuration: "Default"), [93: 9])
        XCTAssertEqual(ArturiaParameterFiles.assignments(inMIDIConfigurations: midi, configuration: "Missing"), [:])
        XCTAssertEqual(ArturiaParameterFiles.displayNames(inParameterNames: names), ["Main Volume", "Macro 1", "Cutoff", "Resonance"])
        // A parameter number past the list has no name.
        XCTAssertEqual(ArturiaParameterFiles.names(midiConfigurations: midi, parameterNames: names),
                       [16: "Resonance", 17: "Main Volume", 74: "Macro 1", 93: "Cutoff"])
        XCTAssertEqual(ArturiaParameterFiles.names(midiConfigurations: "", parameterNames: names), [:])
        XCTAssertEqual(ArturiaParameterFiles.displayNames(inParameterNames: "<rootnode/>"), [])
    }

    func testTheOtherLabelSpellingsEffectsAndVersion() {
        let cz = ArturiaPresetFile(bytes: preset(name: "Motor", labels: ["Timbre", "Time"], labelKey: { "Macro\($0)Name" }))
        XCTAssertEqual(cz?.macroLabels, ["Timbre", "Time", nil, nil])
        let dx = ArturiaPresetFile(bytes: preset(name: "Slap", labels: ["Cutoff"], labelKey: { "Macro \($0) Name" }))
        XCTAssertEqual(dx?.macroLabels, ["Cutoff", nil, nil, nil])
        let file = ArturiaPresetFile(bytes: preset(name: "Glass", labels: [], version: "7.0.1.6772",
                                                   effects: [13.0 / 23, 15.0 / 23, 0, 0, 0, 0, 8.0 / 23, 1.0 / 23, 0]))
        XCTAssertEqual(file?.savedVersion, "7.0.1.6772")
        XCTAssertEqual(file?.effectSlots.count, 9)
        XCTAssertEqual(file.flatMap(ArturiaEffects.pigmentsEffects), [1: 13, 2: 15, 3: 0, 4: 0, 5: 0, 6: 0, 7: 8, 8: 1, 9: 0])
        XCTAssertNil(ArturiaPresetFile(bytes: preset(name: "Old", labels: []))?.savedVersion)
    }

    func testPigmentsEffectCountsByVersion() {
        XCTAssertEqual(ArturiaEffects.pigmentsEffectCount(version: "1.2.0.574"), 13)
        XCTAssertEqual(ArturiaEffects.pigmentsEffectCount(version: "1.89"), 13)
        XCTAssertEqual(ArturiaEffects.pigmentsEffectCount(version: "2.89.9"), 14)
        XCTAssertEqual(ArturiaEffects.pigmentsEffectCount(version: "2.90.0.1294"), 18)
        XCTAssertEqual(ArturiaEffects.pigmentsEffectCount(version: "3.7"), 19)
        XCTAssertEqual(ArturiaEffects.pigmentsEffectCount(version: "5.89"), 21)
        XCTAssertEqual(ArturiaEffects.pigmentsEffectCount(version: "5.90.2.5335"), 22)
        XCTAssertEqual(ArturiaEffects.pigmentsEffectCount(version: "6.79"), 22)
        XCTAssertEqual(ArturiaEffects.pigmentsEffectCount(version: "1.90.1.65535"), 14)
        XCTAssertEqual(ArturiaEffects.pigmentsEffectCount(version: "3.2.0.1778"), 18)
        XCTAssertEqual(ArturiaEffects.pigmentsEffectCount(version: "3.2.2.1594"), 19)
        XCTAssertEqual(ArturiaEffects.pigmentsEffectCount(version: "3.8.1.2824"), 21)
        XCTAssertEqual(ArturiaEffects.pigmentsEffectCount(version: "6.1.1.6031"), 22, "6.1 comes before 6.80")
        XCTAssertEqual(ArturiaEffects.pigmentsEffectCount(version: "6.80.2.5886"), 23)
        XCTAssertEqual(ArturiaEffects.pigmentsEffectCount(version: "7.0.1.6772"), 23)
        XCTAssertNil(ArturiaEffects.pigmentsEffectCount(version: nil))
        XCTAssertNil(ArturiaEffects.pigmentsEffectCount(version: "7.x"))
        // A file saved by 6.0 counts in 22nds; a value that is not a whole number of them gives nothing.
        let old = ArturiaPresetFile(name: "Hanging Threads", kind: "", macroLabels: [], effectSlots: [1: 13.0 / 22, 7: 8.0 / 22],
                                    savedVersion: "6.0.3.6106")
        XCTAssertEqual(ArturiaEffects.pigmentsEffects(in: old), [1: 13, 7: 8])
        var odd = old
        odd.effectSlots[2] = 0.125
        XCTAssertNil(ArturiaEffects.pigmentsEffects(in: odd))
    }

    func testChoosingEffectsAsLabelsAreChosen() {
        let first = ArturiaPresetFile(name: "Welcome", kind: "Template", macroLabels: ["Timbre"], effectSlots: [1: 8.0 / 23],
                                      savedVersion: "7.0.0.6700")
        var second = first
        second.kind = "Pad"
        second.effectSlots = [1: 1.0 / 23]
        let both = [first, second]
        // The labels agree; the effects need the type.
        XCTAssertEqual(ArturiaPresetMatch.macroLabels(among: both, name: "Welcome", kind: ""), ["Timbre"])
        XCTAssertNil(ArturiaPresetMatch.choice(among: both, name: "Welcome", kind: "", by: ArturiaEffects.pigmentsEffects))
        XCTAssertEqual(ArturiaPresetMatch.choice(among: both, name: "Welcome", kind: "Pad", by: ArturiaEffects.pigmentsEffects), [1: 1])
    }
}
