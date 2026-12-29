import XCTest
@testable import InstrumentHost

final class KnobAssignmentTests: XCTestCase {
    private let cutoff = PluginControl(number: 7, name: "Cutoff"), decay = PluginControl(number: 9, name: "Decay")
    private let synth = InstrumentID(type: 1, subtype: 2, manufacturer: 3, name: "Synth", maker: "Maker")

    // MARK: What the knobs control

    func testAssignmentsGoOverTheMacrosAndClearingBringsThemBack() {
        var knobs = KnobAssignments()
        knobs.assign(cutoff, to: 1)
        knobs.assign(decay, to: 3)
        let controls = [cutoff, decay]
        XCTAssertEqual(knobs.layout(macroCount: 2, controls: controls).contents, [.macro(0), .control(cutoff), .empty, .control(decay)])
        XCTAssertTrue(knobs.coversMacros(2))
        knobs.restoreMacros(2)
        XCTAssertEqual(knobs.layout(macroCount: 2, controls: controls).contents, [.macro(0), .macro(1), .empty, .control(decay)])
        XCTAssertFalse(knobs.coversMacros(2))
        knobs.clear(3)
        XCTAssertEqual(knobs.layout(macroCount: 2, controls: controls), .macros(2))
    }

    func testAControlMustMatchByNumberAndName() {
        var knobs = KnobAssignments()
        knobs.assign(cutoff, to: 0)
        let renumbered = [PluginControl(number: 7, name: "Drive"), PluginControl(number: 8, name: "Cutoff")]
        let layout = knobs.layout(macroCount: 1, controls: renumbered)
        XCTAssertEqual(layout.contents, [.missing(cutoff)])
        XCTAssertFalse(layout[0].isUsed)
        XCTAssertEqual(knobs.layout(macroCount: 1, controls: [cutoff]).contents, [.control(cutoff)], "found again")
    }

    func testANameTypedStaysWithItsControl() {
        var knobs = KnobAssignments()
        knobs.assign(cutoff, to: 1)
        let layout = knobs.layout(macroCount: 1, controls: [cutoff, decay])
        XCTAssertEqual(knobs.labels(layout, macros: ["Shine"], controls: [7: "Tone"]), ["Shine", "Tone"], "the plugin's name now")
        XCTAssertEqual(knobs.labels(layout, macros: [nil], controls: [:]), [nil, "Cutoff"])
        knobs.rename(1, to: "  Mine ")
        knobs.assign(cutoff, to: 1)
        XCTAssertEqual(knobs.labels(layout, macros: [nil], controls: [7: "Tone"]), [nil, "Mine"])
        knobs.rename(1, to: " ")
        XCTAssertNil(knobs[1]?.label)
        knobs.rename(1, to: "Mine")
        knobs.assign(decay, to: 1)
        XCTAssertNil(knobs[1]?.label, "another control")
    }

    func testEachChangeDoesWhatItsNameForUndoSays() {
        var knobs = KnobAssignments()
        func make(_ change: KnobChange) -> String {
            knobs = change.applied(to: knobs, macroCount: 2)
            return change.title(macroCount: 2)
        }
        XCTAssertEqual(make(.assign(cutoff, 1)), "Assign Knob 2")
        XCTAssertEqual(make(.assign(decay, 10)), "Assign Knob 3 on Page 2")
        XCTAssertEqual(make(.rename(10, "Mine")), "Rename Knob 3 on Page 2")
        XCTAssertEqual(knobs.all, [KnobAssignment(knob: 1, control: cutoff), KnobAssignment(knob: 10, control: decay, label: "Mine")])
        XCTAssertEqual(make(.restoreMacros), "Restore All Macros")
        XCTAssertEqual(knobs.all.map(\.knob), [10])
        XCTAssertEqual(make(.clear(10)), "Clear Knob 3 on Page 2")
        XCTAssertEqual(make(.assign(cutoff, 0)), "Assign Knob 1")
        XCTAssertEqual(make(.clear(0)), "Restore Macro 1", "a macro comes back there")
        XCTAssertEqual(knobs, KnobAssignments())
    }

    func testTheFirstDifferenceSaysWhereSomethingChanged() {
        var before = KnobAssignments()
        before.assign(cutoff, to: 1)
        var after = before
        XCTAssertNil(after.firstDifference(from: before))
        after.assign(decay, to: 9)
        XCTAssertEqual(after.firstDifference(from: before), 9)
        after.rename(1, to: "Mine")
        XCTAssertEqual(after.firstDifference(from: before), 1)
        XCTAssertEqual(before.firstDifference(from: after), 1)
    }

    func testPagesAreAddedOnlyWhenFull() {
        func pages(_ contents: [KnobContent]) -> [Int] {
            [KnobLayout(contents).pageCount, KnobLayout(contents).pageCountWithRoom]
        }
        XCTAssertEqual(pages([]), [1, 1])
        XCTAssertEqual(pages(KnobLayout.macros(7).contents), [1, 1])
        XCTAssertEqual(pages(KnobLayout.macros(8).contents), [1, 2])
        XCTAssertEqual(pages([.empty] + KnobLayout.macros(8).contents), [2, 2], "an empty knob on the first page")
        XCTAssertEqual(pages([KnobContent](repeating: .control(cutoff), count: 40)), [4, 4])
    }

    // MARK: The file

    private func withStore(_ body: (KnobAssignmentStore) throws -> Void) rethrows {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("knobs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(KnobAssignmentStore(folder: folder))
    }

    func testEachInstrumentKeepsItsOwn() throws {
        try withStore { store in
            XCTAssertEqual(try store.load(), [:])
            var knobs = KnobAssignments()
            knobs.assign(cutoff, to: 5)
            knobs.rename(5, to: "Größe")
            let other = InstrumentID(type: 1, subtype: 9, manufacturer: 3, name: "Other", maker: "Maker")
            try store.save([synth: knobs, other: KnobAssignments()])
            XCTAssertEqual(try store.load(), [synth: knobs])
        }
    }

    func testUnreadableFilesAreAllKept() throws {
        try withStore { store in
            try store.save([:])
            for (text, name) in [("one", "Knob Assignments (unreadable).plist"), ("two", "Knob Assignments (unreadable 2).plist")] {
                try Data(text.utf8).write(to: store.file)
                XCTAssertThrowsError(try store.load()) { XCTAssertEqual($0 as? KnobAssignmentStore.Unreadable, .init(keptAs: name)) }
                XCTAssertEqual(try Data(contentsOf: store.folder.appendingPathComponent(name)), Data(text.utf8))
            }
            XCTAssertEqual(try store.load(), [:])
        }
    }

    /// A file from a version of the app with more knobs, say: the next save leaves out what this one can't use.
    func testAFileWithAssignmentsThatCannotBeUsedIsCopiedOnce() throws {
        try withStore { store in
            var knobs = KnobAssignments()
            knobs.assign(cutoff, to: 5)
            try store.save([synth: knobs])
            XCTAssertEqual(try store.load(), [synth: knobs])
            let copy = store.folder.appendingPathComponent("Knob Assignments (copy).plist")
            XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path), "nothing was left out")
            let text = try String(contentsOf: store.file, encoding: .utf8)
            let later = text.replacingOccurrences(of: "<integer>5</integer>", with: "<integer>40</integer>")
            XCTAssertNotEqual(text, later)
            try Data(later.utf8).write(to: store.file)
            for _ in 1...2 { XCTAssertEqual(try store.load(), [synth: KnobAssignments()]) }
            XCTAssertEqual(try Data(contentsOf: copy), Data(later.utf8))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.folder.path).count, 2, "one copy")
        }
    }

    func testAssignmentsForKnobsThatDoNotExistAreLeftOut() {
        let all = [KnobAssignment(knob: -1, control: cutoff), KnobAssignment(knob: 32, control: cutoff),
                   KnobAssignment(knob: 2, control: cutoff), KnobAssignment(knob: 2, control: decay)]
        XCTAssertEqual(KnobAssignments(all).all, [KnobAssignment(knob: 2, control: cutoff)])
    }

    // MARK: Which control moved

    private func waiting() -> MoveDetector {
        var detector = MoveDetector()
        detector.start(now: 0)
        return detector
    }

    func testAControlOfferedOnceCanBeOfferedAgain() {
        var detector = waiting()
        detector.value(7, now: 1)
        XCTAssertEqual(detector.result(now: 1.3), 7)
        detector.start(now: 1.3)
        detector.value(7, now: 1.4)
        XCTAssertNil(detector.result(now: 1.7), "still being moved")
        detector.value(7, now: 11)
        XCTAssertEqual(detector.result(now: 11.3), 7)
    }

    func testOneControlMovedIsTakenOnce() {
        var detector = waiting()
        detector.touch(7)
        detector.value(7, now: 1)
        XCTAssertNil(detector.result(now: 1.1), "others may follow")
        XCTAssertEqual(detector.result(now: 1.3), 7)
        detector.value(9, now: 2)
        XCTAssertNil(detector.result(now: 3), "no longer waiting")
    }

    func testAPresetChangeAssignsNothing() {
        // With a touch for each, as Model D has been observed to report one.
        var detector = waiting()
        for control in 1...68 { detector.touch(UInt64(control)); detector.value(UInt64(control), now: 1); detector.release(UInt64(control)) }
        XCTAssertNil(detector.result(now: 1.3))
        detector.value(3, now: 1.5)
        XCTAssertNil(detector.result(now: 2), "a late one")
        detector.value(7, now: 4)
        XCTAssertEqual(detector.result(now: 4.3), 7, "it still waits")
        // One control alone, but with the plugin's notice.
        detector = waiting()
        detector.touch(7)
        detector.value(7, now: 1)
        detector.presetChanged(now: 1.1)
        detector.value(7, now: 1.2)
        XCTAssertNil(detector.result(now: 1.6))
    }

    func testTheTouchedOneOfAFewIsTaken() {
        var detector = waiting()
        detector.touch(7)
        for control in [7, 8, 9] { detector.value(UInt64(control), now: 1) }
        XCTAssertEqual(detector.result(now: 1.3), 7)
        detector = waiting()
        detector.value(7, now: 1)
        detector.value(8, now: 1)
        XCTAssertNil(detector.result(now: 1.3), "neither was touched")
    }

    func testWhatTheAppSetsAndWhatMovesByItselfDoNotCount() {
        var detector = MoveDetector()
        detector.value(4, now: 9.9)
        detector.start(now: 10)
        detector.didSet(7, now: 10)
        detector.value(7, now: 10.1)
        detector.value(4, now: 10.1)
        XCTAssertNil(detector.result(now: 10.5))
        detector.touch(4)
        detector.value(4, now: 11)
        XCTAssertEqual(detector.result(now: 11.3), 4, "unless the user takes hold of it")
    }

    func testReadingsFollowTheirControlToAnotherKnob() {
        var readings = MacroReadings(count: 2)
        _ = readings.value(1, reported: 0.2)
        readings.didSet(1, to: 0.8)
        var moved = readings.rearranged([1, nil])
        XCTAssertEqual(moved.value(0, reported: 0.2), 0.8)
        XCTAssertEqual(moved.value(1, reported: 0.3), 0.3)
    }

    // MARK: Effects' controls

    func testAnEffectsControlGoesBeforeTheInstrumentsAndIsClearedWithIt() {
        let id = UUID(), mix = PluginControl(number: 7, name: "Cutoff", effect: id)
        var knobs = AssignedKnobs()
        knobs = KnobChange.assign(cutoff, 2).applied(to: knobs, macroCount: 2)
        knobs = KnobChange.assign(mix, 2).applied(to: knobs, macroCount: 2)
        XCTAssertEqual(knobs.own[2]?.control, cutoff, "another copy of the instrument keeps it")
        XCTAssertEqual(knobs.all.all, [KnobAssignment(knob: 2, control: mix)])
        XCTAssertEqual(knobs.all.layout(macroCount: 2, controls: [cutoff, mix]).contents, [.macro(0), .macro(1), .control(mix)])
        XCTAssertEqual(knobs.all.layout(macroCount: 2, controls: [cutoff])[2], .missing(mix), "the instrument's control of that number and name is another")

        let renamed = KnobChange.rename(2, "Wet").applied(to: knobs, macroCount: 2)
        XCTAssertEqual([renamed.own[2]?.label, renamed.effects[2]?.label], [nil, "Wet"])
        let layout = knobs.all.layout(macroCount: 2, controls: [cutoff, mix])
        XCTAssertEqual(knobs.all.labels(layout, macros: [], controls: [7: "Instrument’s"], effects: [id: [7: "Effect’s"]]), [nil, nil, "Effect’s"])
        XCTAssertEqual(knobs.all.labels(layout, macros: [], controls: [7: "Instrument’s"]), [nil, nil, "Cutoff"])

        XCTAssertEqual(KnobChange.clear(2).applied(to: knobs, macroCount: 2), AssignedKnobs())
        XCTAssertEqual(KnobChange.restoreMacros.applied(to: knobs, macroCount: 3), AssignedKnobs())
        XCTAssertEqual(KnobChange.assign(decay, 2).applied(to: knobs, macroCount: 2).all.all, [KnobAssignment(knob: 2, control: decay)])
    }

    func testEffectsControlsAreSavedWithTheSetupAndGoWithTheirEffect() throws {
        let effect = EffectSetup(effect: InstrumentID(type: 1, subtype: 2, manufacturer: 3, name: "Delay", maker: "Maker"))
        var setup = InstrumentSetup(), knobs = KnobAssignments()
        knobs.assign(PluginControl(number: 7, name: "Mix", effect: effect.id), to: 3)
        setup.effectKnobs = knobs
        XCTAssertEqual(setup.effectKnobs, KnobAssignments(), "no such effect")
        setup.effects = [effect]
        setup.effectKnobs = knobs
        var read = try PropertyListDecoder().decode(InstrumentSetup.self, from: try PropertyListEncoder().encode(setup))
        XCTAssertEqual(read, setup)
        XCTAssertEqual(read.effectKnobs, knobs)
        read.effects[0].isOn = false
        XCTAssertEqual(read.effectKnobs, knobs)
        read.effects = []
        XCTAssertEqual(read.effectKnobs, KnobAssignments())
        // A setup of an earlier version.
        var values = try XCTUnwrap(try PropertyListSerialization.propertyList(from: try PropertyListEncoder().encode(setup), format: nil) as? [String: Any])
        values["effectKnobs"] = nil
        let old = try PropertyListDecoder().decode(InstrumentSetup.self, from: try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0))
        XCTAssertEqual(old.effects.count, 1)
        XCTAssertEqual(old.effectKnobs, KnobAssignments())
    }

    func testValuesOfSeveralPluginsGoAsOneList() {
        let id = UUID(), values = EffectValues()
        let layout = KnobLayout([.macro(0), .control(PluginControl(number: 1, name: "Mix", effect: id)), .control(cutoff)], revision: 4)
        values.setLayout(layout, now: 10)
        func merged(_ now: Double, revision: Int = 4) -> [Double]? { values.merged([0.1, 0, 0.3], ["a", "", "c"], revision: revision, now: now)?.values }
        XCTAssertNil(merged(10.5), "the effect hasn't reported yet")
        XCTAssertEqual(merged(11), [0.1, 0, 0.3], "and isn't waited for any longer")
        values.take([0, 0.9, 0], ["", "b", ""], from: id, revision: 3)
        XCTAssertNil(merged(10.5), "that was of an earlier layout")
        values.take([0, 0.2, 0], ["", "b", ""], from: id, revision: 4)
        XCTAssertEqual(merged(10.5), [0.1, 0.2, 0.3])
        XCTAssertEqual(values.merged([0.1, 0, 0.3], ["a", "", "c"], revision: 4, now: 10.5)?.texts, ["a", "b", "c"])
        XCTAssertNil(merged(10.5, revision: 5))
        values.setLayout(KnobLayout([.macro(0)], revision: 5), now: 12)
        XCTAssertEqual(values.merged([0.1], ["a"], revision: 5, now: 12)?.values, [0.1])
    }
}
