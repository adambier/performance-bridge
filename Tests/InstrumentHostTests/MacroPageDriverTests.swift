import XCTest
@testable import InstrumentHost
import RotoControl

final class MacroPageDriverTests: XCTestCase {
    private func mapped(_ number: Int) -> RotoInput {
        .message(.controlMapped(RotoControlMapping(parameterIndex: number, parameterHash: .macroParameter(number),
                                                   kind: .knob, control: number - 1, isMacro: true)))
    }

    /// A driver in PLUGIN mode whose knobs have been asked for, all at 0.
    private func ready(_ count: Int = 4) -> MacroPageDriver {
        var driver = MacroPageDriver()
        _ = driver.setInstrument(name: "Synth", layout: .macros(count))
        _ = driver.enterPluginMode()
        for number in 1...count { _ = driver.fromDevice(mapped(number), now: 0) }
        return driver
    }

    private func listing(_ pages: Int, round: Int = 0) -> MacroPageMessage {
        .message(.pluginDetails(MacroPageDriver.details(name: "Synth", pages: pages, round: round)))
    }

    private func blank(_ number: Int) -> MacroPageMessage { .message(.learnParameter(.macro(number, name: "", position: 0))) }

    private let noTexts = ["", "", "", ""]
    private let noPlugins: [MacroPageMessage] = [.message(.pluginCount(0)), .message(.firstPlugin(0)), .message(.pluginDetailsEnd),
                                                 .message(.currentTrackName(""))]

    func testNothingIsSentOutsidePluginMode() {
        var driver = MacroPageDriver()
        XCTAssertEqual(driver.setInstrument(name: "Synth", layout: .macros(4)), [])
        XCTAssertEqual(driver.setPreset(name: "Glass", labels: ["Timbre", nil, "", "Space"]), [])
        XCTAssertEqual(driver.setValues([1, 1, 1, 1], texts: noTexts, now: 0), [])
        XCTAssertEqual(driver.names, ["Timbre", "Macro 2", "Macro 3", "Space"])
        XCTAssertNil(driver.fromDevice(.control(.knob(0, position: 9)), now: 0).turn)
        XCTAssertEqual(driver.clearInstrument(), [])
    }

    func testPluginModeListsTheInstrumentAndThePresetsName() {
        var driver = MacroPageDriver()
        _ = driver.setInstrument(name: "Synth", layout: .macros(4))
        _ = driver.setPreset(name: "Glass", labels: [])
        let sent = driver.enterPluginMode()
        XCTAssertTrue(sent.contains(listing(1)))
        XCTAssertEqual(sent.last, .message(.currentTrackName("Glass")))
    }

    func testWithNoInstrumentThePageIsBlank() {
        var driver = MacroPageDriver()
        XCTAssertEqual(driver.enterPluginMode(), noPlugins)
        XCTAssertTrue(driver.setInstrument(name: "Synth", layout: .macros(2)).contains(.message(.pluginCount(1))), "loaded in PLUGIN mode")
        XCTAssertEqual(driver.clearInstrument(), noPlugins, "ended in PLUGIN mode")
        XCTAssertEqual(driver.clearInstrument(), [])
        XCTAssertEqual(driver.setValues([1, 1], texts: ["", ""], now: 1), [], "a late reading of a closed instrument")
        XCTAssertEqual(driver.setPreset(name: "Glass", labels: []), [])
    }

    func testAnInstrumentWithNoMacrosHasEmptyKnobs() {
        var driver = MacroPageDriver()
        _ = driver.setInstrument(name: "Synth", layout: .macros(0))
        XCTAssertTrue(driver.enterPluginMode().contains(.message(.pluginCount(1))))
        XCTAssertEqual(driver.fromDevice(mapped(1), now: 0).messages, [blank(1)])
        XCTAssertNil(driver.fromDevice(.control(.knob(0, position: 9)), now: 0).turn)
    }

    func testControlMappedIsAnsweredWithNameAndPosition() {
        var driver = MacroPageDriver()
        _ = driver.setInstrument(name: "Synth", layout: .macros(4))
        _ = driver.setPreset(name: "Glass", labels: ["Timbre"])
        _ = driver.setValues([1, 0, 0, 0], texts: noTexts, now: 0)
        _ = driver.enterPluginMode()
        XCTAssertEqual(driver.fromDevice(mapped(1), now: 0).messages,
                       [.message(.learnParameter(.macro(1, name: "Timbre", position: 16383)))])
        XCTAssertEqual(driver.fromDevice(mapped(5), now: 0).messages, [blank(5)])
    }

    func testAKnobSetsItsMacroAtFullResolution() {
        var driver = ready()
        XCTAssertEqual(driver.fromDevice(.control(.knob(2, position: 5000)), now: 1).turn, KnobTurn(knob: 2, value: 5000.0 / 16383))
        XCTAssertNil(driver.fromDevice(.control(.knob(5, position: 5000)), now: 1).turn)
    }

    func testAPluginValueMovesTheKnobOnlyAfterTheHold() {
        var driver = ready()
        XCTAssertEqual(driver.setValues([0.5, 0, 0, 0], texts: noTexts, now: 1), [.knob(0, position: 8192)])
        _ = driver.fromDevice(.control(.knob(0, position: 4000)), now: 2)
        XCTAssertEqual(driver.setValues([1, 0, 0, 0], texts: noTexts, now: 2.1), [])
        XCTAssertEqual(driver.setValues([1, 0, 0, 0], texts: noTexts, now: 2.3), [.knob(0, position: 16383)])
    }

    func testAValueThatIsNotANumberIsTakenAsZero() {
        var driver = ready()
        _ = driver.setValues([.nan, .infinity, -.infinity, 0.5], texts: noTexts, now: 0)
        XCTAssertEqual(driver.fromDevice(mapped(1), now: 1).messages, [.message(.learnParameter(.macro(1, name: "Macro 1", position: 0)))])
        XCTAssertEqual(RotoFeedback.position(.nan), 0)
        XCTAssertEqual(RotoFeedback.position(.infinity), 16383)
    }

    func testAKnobCountsOnlyOnceTheDeviceHasAskedForIt() {
        var driver = MacroPageDriver()
        _ = driver.setInstrument(name: "Synth", layout: .macros(4))
        _ = driver.enterPluginMode()
        XCTAssertNil(driver.fromDevice(.control(.knob(0, position: 13388)), now: 0).turn, "where MIX mode left it")
        _ = driver.fromDevice(mapped(1), now: 0.1)
        XCTAssertEqual(driver.fromDevice(.control(.knob(0, position: 9000)), now: 1).turn?.knob, 0)
    }

    func testATouchedKnobIsNotMoved() {
        var driver = ready()
        _ = driver.fromDevice(.control(.touch(0, touched: true)), now: 1)
        XCTAssertEqual(driver.setValues([0.5, 0, 0, 0], texts: noTexts, now: 3), [])
        _ = driver.fromDevice(.control(.touch(0, touched: false)), now: 4)
        XCTAssertEqual(driver.setValues([0.5, 0, 0, 0], texts: noTexts, now: 4.1), [.knob(0, position: 8192)])
        _ = driver.fromDevice(.control(.touch(9, touched: true)), now: 5)
    }

    func testAPluginEchoDoesNotMoveTheKnob() {
        var driver = ready()
        let value = driver.fromDevice(.control(.knob(0, position: 4001)), now: 2).turn?.value ?? 0
        XCTAssertEqual(driver.setValues([Double(Float(value)), 0, 0, 0], texts: noTexts, now: 3), [])
    }

    func testAPresetChangeRenamesOnlyWhatChanged() {
        var driver = ready()
        XCTAssertEqual(driver.setPreset(name: "Glass", labels: ["Timbre", nil, nil, nil]),
                       [.message(.mappedControlName(parameterIndex: 1, hash: .macroParameter(1), name: "Timbre")),
                        .message(.currentTrackName("Glass"))])
        XCTAssertEqual(driver.setPreset(name: "Glass", labels: ["Timbre"]), [])
    }

    func testValueTextIsHeldToTwelveASecondAndEndsOnTheLast() {
        var driver = ready()
        func texts(_ text: String) -> [String] { [text, "", "", ""] }
        XCTAssertEqual(driver.setValues([0, 0, 0, 0], texts: texts("1"), now: 1), [.message(.showValue(.knob, control: 0, text: "1"))])
        XCTAssertEqual(driver.setValues([0, 0, 0, 0], texts: texts("2"), now: 1.02), [])
        XCTAssertEqual(driver.setValues([0, 0, 0, 0], texts: texts("2"), now: 1.1), [.message(.showValue(.knob, control: 0, text: "2"))])
    }

    func testComingBackToPluginModeSendsNoKnobUntilItIsAskedFor() {
        var driver = ready()
        driver.leavePluginMode()
        XCTAssertEqual(driver.setValues([1, 0, 0, 0], texts: noTexts, now: 1), [])
        _ = driver.enterPluginMode()
        XCTAssertEqual(driver.setValues([0.5, 0, 0, 0], texts: noTexts, now: 2), [])
        XCTAssertEqual(driver.fromDevice(mapped(1), now: 2).messages, [.message(.learnParameter(.macro(1, name: "Macro 1", position: 8192)))])
    }

    func testAtMostSixteenMacros() {
        var driver = ready(8)
        XCTAssertEqual(driver.names.last, "Macro 8")
        XCTAssertEqual(driver.fromDevice(.control(.knob(7, position: 0)), now: 1).turn, KnobTurn(knob: 7, value: 0))
        _ = driver.setInstrument(name: "Synth", layout: .macros(20))
        XCTAssertEqual(driver.layout.contents.count, 16)
    }

    func testTheSecondPageHasMacrosNineAndUp() {
        var driver = MacroPageDriver()
        XCTAssertEqual(driver.setInstrument(name: "Synth", layout: .macros(10)), [])
        XCTAssertTrue(driver.enterPluginMode().contains(listing(2)))
        let texts = [String](repeating: "", count: 10)
        var values = [Double](repeating: 0, count: 10)
        values[8] = 1
        _ = driver.setValues(values, texts: texts, now: 0)
        for number in 1...8 { _ = driver.fromDevice(mapped(number), now: 0) }
        XCTAssertEqual(driver.fromDevice(.message(.macroPage(1)), now: 1).messages, [])
        XCTAssertNil(driver.fromDevice(.control(.knob(0, position: 0)), now: 1).turn, "a late turn on the first page")
        XCTAssertEqual(driver.fromDevice(mapped(1), now: 1).messages, [.message(.learnParameter(.macro(1, name: "Macro 9", position: 16383)))])
        XCTAssertEqual(driver.fromDevice(mapped(3), now: 1).messages, [.message(.learnParameter(.macro(3, name: "", position: 0)))])
        XCTAssertEqual(driver.fromDevice(.control(.knob(0, position: 0)), now: 2).turn, KnobTurn(knob: 8, value: 0))
        XCTAssertNil(driver.fromDevice(.control(.knob(2, position: 5)), now: 2).turn)
        values = [Double](repeating: 0.5, count: 10)
        XCTAssertEqual(driver.setValues(values, texts: texts, now: 3), [.knob(0, position: 8192)], "only this page's, once asked for")
        XCTAssertEqual(driver.setPreset(name: nil, labels: ["Grit"] + [String?](repeating: nil, count: 7) + ["Air"]),
                       [.message(.mappedControlName(parameterIndex: 1, hash: .macroParameter(1), name: "Air"))])
        driver.leavePluginMode()
        XCTAssertTrue(driver.enterPluginMode().contains(.message(.dawSelectPlugin(index: 0, macroPage: 1, force: false))), "back on its page")
        _ = driver.setInstrument(name: "Other", layout: .macros(4))
        XCTAssertEqual(driver.pageIndex, 0)
    }

    // MARK: Assigning

    private let cutoff = PluginControl(number: 7, name: "Cutoff")

    /// Four macros and the cutoff on knob 6.
    private var withCutoff: KnobLayout { KnobLayout(KnobLayout.macros(4).contents + [.empty, .control(cutoff)], revision: 1) }

    /// A driver with every knob of the first page asked for, assigning, and knob 6 chosen at 9 s.
    private func choosing() -> MacroPageDriver {
        var driver = ready()
        for number in 5...8 { _ = driver.fromDevice(mapped(number), now: 0) }
        XCTAssertEqual(driver.setAssigning(true), [.message(.currentTrackName("Assign Knobs"))])
        XCTAssertEqual(driver.fromDevice(.control(.knob(5, position: 3000)), now: 9),
                       .init(messages: [.message(.learnParameter(.macro(6, name: "Learning...", position: 3000))), moveText(5),
                                        .message(.currentTrackName("Knob 6: move"))], chosen: 5))
        return driver
    }

    private func moveText(_ knob: Int) -> MacroPageMessage { .message(.showValue(.knob, control: knob, text: "Learning...")) }
    private func named(_ number: Int, _ name: String) -> MacroPageMessage {
        .message(.mappedControlName(parameterIndex: number, hash: .macroParameter(number), name: name))
    }

    func testTheChosenKnobSaysWhatToDoAndGetsItsNameBack() {
        var driver = choosing()
        XCTAssertEqual(driver.fromDevice(.control(.knob(5, position: 3200)), now: 9.05), .init(), "one text at most every 1/12 s")
        XCTAssertEqual(driver.fromDevice(.control(.knob(5, position: 3300)), now: 9.1), .init(messages: [moveText(5)]))
        XCTAssertEqual(driver.fromDevice(.control(.knob(0, position: 100)), now: 10).messages,
                       [.message(.learnParameter(.macro(6, name: "", position: 3300))), named(1, "Learning..."), moveText(0),
                        .message(.currentTrackName("Knob 1: move"))])
        XCTAssertEqual(driver.setPreset(name: "Glass", labels: ["Timbre"]), [], "a new name waits")
        XCTAssertEqual(driver.setAssigning(false), [named(1, "Timbre"), .message(.currentTrackName("Glass"))])
    }

    func testTheMenuTextsFitTheDevice() {
        XCTAssertLessThan(MacroPageDriver.assigningText.count, RotoSysEx.nameFieldLength)
        XCTAssertLessThan(MacroPageDriver.chosenText.count, RotoSysEx.nameFieldLength)
        XCTAssertLessThan("Knob 8: move".count, RotoSysEx.nameFieldLength)
    }

    func testAKnobIsChosenOnceUntilAnotherIsTurned() {
        var driver = choosing()
        XCTAssertEqual(driver.fromDevice(.control(.knob(5, position: 3100)), now: 9), .init())
        XCTAssertEqual(driver.fromDevice(.control(.knob(0, position: 100)), now: 9).chosen, 0, "a macro's knob too")
        XCTAssertEqual(driver.setPreset(name: "Glass", labels: []), [], "the preset's name waits")
        XCTAssertEqual(driver.setAssigning(false), [named(1, "Macro 1"), .message(.currentTrackName("Glass"))])
    }

    func testAnEmptyKnobIsChosenOnlyOnceTheDeviceHasAskedForIt() {
        var driver = MacroPageDriver()
        _ = driver.setInstrument(name: "Synth", layout: .macros(4))
        _ = driver.enterPluginMode()
        _ = driver.setAssigning(true)
        XCTAssertNil(driver.fromDevice(.control(.knob(5, position: 3000)), now: 0).chosen, "where MIX mode left it")
        XCTAssertEqual(driver.fromDevice(mapped(6), now: 0.1).messages, [blank(6)])
        XCTAssertNil(driver.fromDevice(.control(.touch(5, touched: true)), now: 1).chosen, "a touch alone chooses nothing")
        XCTAssertEqual(driver.fromDevice(.control(.knob(5, position: 3000)), now: 1).chosen, 5)
    }

    func testAnAssignedKnobWaitsUntilItIsLetGo() {
        var driver = choosing()
        _ = driver.fromDevice(.control(.touch(5, touched: true)), now: 9)
        _ = driver.setLayout(withCutoff, labels: [nil, nil, nil, nil, nil, "Cutoff"])
        _ = driver.setAssigning(false)
        let values = [0, 0, 0, 0, 0, 1.0], texts = [String](repeating: "", count: 6)
        XCTAssertEqual(driver.setValues(values, texts: texts, revision: 1, now: 20), [], "touched")
        _ = driver.fromDevice(.control(.touch(5, touched: false)), now: 21)
        XCTAssertEqual(driver.setValues(values, texts: texts, revision: 1, now: 21.1),
                       [.message(.learnParameter(.macro(6, name: "Cutoff", position: 16383)))])
    }

    func testAnAssignedKnobGoesToItsControlsValueAndNeverTheOtherWay() {
        var driver = choosing()
        let labels: [String?] = [nil, nil, nil, nil, nil, "Cutoff"]
        XCTAssertEqual(driver.setLayout(withCutoff, labels: labels), [.message(.currentTrackName("Assign Knobs"))])
        _ = driver.setAssigning(false)
        XCTAssertNil(driver.fromDevice(.control(.knob(5, position: 3200)), now: 9.1).turn, "still turning")
        let values = [0, 0, 0, 0, 0, 1.0], texts = [String](repeating: "", count: 6)
        XCTAssertEqual(driver.setValues(values, texts: texts, revision: 1, now: 9.2), [], "held")
        XCTAssertEqual(driver.setValues([0, 0, 0, 0], texts: noTexts, revision: 0, now: 9.5), [], "read before the change")
        XCTAssertEqual(driver.setValues(values, texts: texts, revision: 1, now: 9.5),
                       [.message(.learnParameter(.macro(6, name: "Cutoff", position: 16383)))])
        XCTAssertNil(driver.fromDevice(.control(.knob(5, position: 3300)), now: 9.6).turn, "the knob isn't there yet")
        XCTAssertEqual(driver.setValues(values, texts: texts, revision: 1, now: 10), [.knob(5, position: 16383)])
        XCTAssertEqual(driver.fromDevice(.control(.knob(5, position: 16000)), now: 11).turn,
                       KnobTurn(knob: 5, value: 16000.0 / 16383, revision: 1))
    }

    func testAClearedKnobIsBlankedAndAMacroComesBack() {
        var driver = choosing()
        _ = driver.setLayout(withCutoff, labels: [])
        _ = driver.setAssigning(false)
        _ = driver.setValues([0, 0, 0, 0, 0, 1], texts: [String](repeating: "", count: 6), revision: 1, now: 10)
        _ = driver.setLayout(KnobLayout(KnobLayout.macros(4).contents, revision: 2), labels: [])
        XCTAssertEqual(driver.setValues([0, 0, 0, 0], texts: noTexts, revision: 2, now: 11), [blank(6)])
        _ = driver.setLayout(KnobLayout([.control(cutoff)], revision: 3), labels: ["Mine"])
        XCTAssertEqual(driver.setValues([0], texts: [""], revision: 3, now: 12).first,
                       .message(.learnParameter(.macro(1, name: "Mine", position: 0))))
        _ = driver.setLayout(KnobLayout(KnobLayout.macros(4).contents, revision: 4), labels: ["Timbre"])
        XCTAssertEqual(driver.setValues([1, 0, 0, 0], texts: noTexts, revision: 4, now: 13).first,
                       .message(.learnParameter(.macro(1, name: "Timbre", position: 16383))))
    }

    func testARenamedKnobIsToldItsNameAlone() {
        var driver = choosing()
        _ = driver.setLayout(withCutoff, labels: [])
        _ = driver.setValues([0, 0, 0, 0, 0, 0], texts: [String](repeating: "", count: 6), revision: 1, now: 10)
        XCTAssertEqual(driver.setLayout(withCutoff, labels: [nil, nil, nil, nil, nil, "Mine"]),
                       [.message(.mappedControlName(parameterIndex: 6, hash: .macroParameter(6), name: "Mine"))])
    }

    func testAMissingControlLeavesTheKnobBlankAndStill() {
        var driver = MacroPageDriver()
        _ = driver.setInstrument(name: "Synth", layout: KnobLayout([.missing(cutoff)]))
        _ = driver.enterPluginMode()
        XCTAssertEqual(driver.fromDevice(mapped(1), now: 0).messages, [blank(1)])
        XCTAssertNil(driver.fromDevice(.control(.knob(0, position: 0)), now: 1).turn)
    }

    func testAFullPageGetsAnotherOnlyWhileAssigning() {
        var driver = ready(8)
        func pages(_ count: Int) -> MacroPageMessage { listing(count) }
        XCTAssertTrue(driver.setAssigning(true).contains(pages(2)))
        _ = driver.fromDevice(.message(.macroPage(1)), now: 1)
        XCTAssertEqual(driver.fromDevice(mapped(1), now: 1).messages, [blank(1)])
        XCTAssertEqual(driver.fromDevice(.control(.knob(0, position: 50)), now: 2).chosen, 8)
        let more = driver.setAssigning(false)
        XCTAssertTrue(more.contains(pages(1)))
        XCTAssertTrue(more.contains(.message(.dawSelectPlugin(index: 0, macroPage: 0, force: true))), "off the page that is gone")
        _ = driver.setAssigning(true)
        _ = driver.setLayout(KnobLayout(KnobLayout.macros(8).contents + [.control(cutoff)], revision: 1), labels: [])
        XCTAssertEqual(driver.setAssigning(false).last, .message(.currentTrackName("")))
        XCTAssertEqual(driver.layout.pageCount(isAssigning: false), 2, "it stays once something is on it")
    }

    // MARK: LEARN on the device (docs/ROTO-CONTROL.md, test 24)

    private func learned(_ knob: Int) -> RotoInput { .message(.controlLearned(.knob, control: knob)) }

    /// CONTROL MAPPED for a control that knob 6 learned in `round`.
    private func mappedOffer(round: Int) -> RotoInput {
        .message(.controlMapped(RotoControlMapping(parameterIndex: MacroPageDriver.firstOffered + round * MacroPageDriver.offeredPerRound,
                                                   parameterHash: .macroParameter(1), kind: .knob, control: 5, isMacro: true)))
    }

    func testLearnOffersTheMovedControlAndSaysWhichKnobTookIt() {
        var driver = ready()
        XCTAssertEqual(driver.offer(cutoff, value: 1), [], "not in learn mode")
        XCTAssertEqual(driver.fromDevice(.message(.learnMode(true)), now: 1), .init(learning: true))
        guard case .message(.learnParameter(let first))? = driver.offer(cutoff, value: 1).first else { return XCTFail("no LEARN PARAM") }
        XCTAssertEqual(first.name, cutoff.name)
        XCTAssertEqual(first.position, 16383)
        XCTAssertTrue(first.isMacro)
        XCTAssertGreaterThan(first.index, 8, "not one of the page's own")
        XCTAssertEqual(driver.fromDevice(learned(5), now: 2).learned, LearnedKnob(knob: 5, control: cutoff))
        guard case .message(.learnParameter(let second))? = driver.offer(cutoff, value: 0).first else { return XCTFail("no LEARN PARAM") }
        XCTAssertNotEqual(first.index, second.index, "another number for the next knob")
    }

    func testNothingElseIsSentInLearnMode() {
        var driver = ready()
        _ = driver.fromDevice(.message(.learnMode(true)), now: 1)
        XCTAssertEqual(driver.setValues([1, 1, 1, 1], texts: ["a", "b", "c", "d"], now: 2), [])
        XCTAssertEqual(driver.setPreset(name: "Glass", labels: ["Timbre"]), [])
        XCTAssertEqual(driver.setLayout(withCutoff, labels: []), [])
        XCTAssertEqual(driver.fromDevice(.control(.knob(0, position: 900)), now: 3), .init())
        XCTAssertEqual(driver.setInstrument(name: "Synth", layout: .macros(4)), [])
        XCTAssertTrue(driver.fromDevice(.message(.learnMode(false)), now: 4).messages.contains(listing(1)), "listed once it ends")
    }

    func testAPageIsListedUnderANewHashOnlyAfterAKnobIsLearned() {
        var driver = ready()
        _ = driver.fromDevice(.message(.learnMode(true)), now: 1)
        XCTAssertEqual(driver.fromDevice(.message(.learnMode(false)), now: 2), .init(messages: [.message(.currentTrackName(""))], learning: false))
        XCTAssertEqual(driver.pageRound, 0)
        _ = driver.fromDevice(.message(.learnMode(true)), now: 3)
        _ = driver.offer(cutoff, value: 0.5)
        _ = driver.fromDevice(learned(5), now: 4)
        XCTAssertEqual(driver.pageRound, 1, "kept at once, in case the app ends now")
        _ = driver.setLayout(withCutoff, labels: [])
        let after = driver.fromDevice(.message(.learnMode(false)), now: 5)
        XCTAssertTrue(after.messages.contains(listing(1, round: 1)))
        XCTAssertEqual(driver.pageRound, 1)
        // The device's late answer for the hash before is not taken for one of this hash.
        XCTAssertEqual(driver.fromDevice(mappedOffer(round: 0), now: 5.1), .init())
        XCTAssertEqual(driver.pageRound, 1)
        // The assigned knob waits for its control's value.
        XCTAssertEqual(driver.fromDevice(mapped(6), now: 5.2).messages, [])
        XCTAssertEqual(driver.setValues([0, 0, 0, 0, 0, 1], texts: ["", "", "", "", "", "9"], revision: 1, now: 5.3),
                       [.message(.learnParameter(.macro(6, name: cutoff.name, position: 16383)))])
    }

    func testAHashTheDeviceHasLearnedUnderBeforeIsLeft() {
        var driver = ready()
        let answer = driver.fromDevice(mappedOffer(round: 0), now: 1)
        XCTAssertTrue(answer.messages.contains(listing(1, round: 1)))
        XCTAssertEqual(driver.pageRound, 1)
        driver.setPageRound(7)
        XCTAssertTrue(driver.enterPluginMode().contains(listing(1, round: 7)))
    }

    func testLearnOffEndsAssigningBegunInTheApp() {
        var driver = choosing()
        _ = driver.fromDevice(.message(.learnMode(true)), now: 10)
        XCTAssertNil(driver.chosenKnob)
        _ = driver.fromDevice(.message(.learnMode(false)), now: 11)
        XCTAssertFalse(driver.isAssigning)
    }

    func testAButtonLearnedAssignsNothing() {
        var driver = ready()
        _ = driver.fromDevice(.message(.learnMode(true)), now: 1)
        _ = driver.offer(cutoff, value: 0)
        XCTAssertNil(driver.fromDevice(.message(.controlLearned(.switch, control: 2)), now: 2).learned)
        XCTAssertEqual(driver.pageRound, 1, "but the device has stored it")
    }

    func testLeavingPluginModeEndsLearning() {
        var driver = ready()
        _ = driver.fromDevice(.message(.learnMode(true)), now: 1)
        driver.leavePluginMode()
        XCTAssertFalse(driver.isLearning)
        XCTAssertTrue(driver.enterPluginMode().contains(listing(1)))
    }

    func testAnotherInstrumentEndsAssigning() {
        var driver = choosing()
        _ = driver.setInstrument(name: "Other", layout: KnobLayout())
        XCTAssertFalse(driver.isAssigning)
        XCTAssertNil(driver.chosenKnob)
    }
}
