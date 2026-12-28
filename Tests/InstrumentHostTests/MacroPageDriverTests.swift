import XCTest
@testable import InstrumentHost
import RotoControl

final class MacroPageDriverTests: XCTestCase {
    private func mapped(_ number: Int, on knob: Int? = nil) -> RotoInput {
        .message(.controlMapped(RotoControlMapping(parameterIndex: number, parameterHash: .macroParameter(number),
                                                   kind: .knob, control: knob ?? number - 1, isMacro: true)))
    }

    /// A driver in PLUGIN mode whose knobs have been asked for, all at 0, with an instrument loaded before that.
    private func ready(_ count: Int = 4) -> MacroPageDriver {
        var driver = MacroPageDriver()
        _ = driver.setInstrument(name: "Synth", layout: .macros(count))
        _ = driver.setValues([Double](repeating: 0, count: count), texts: [String](repeating: "", count: count), now: 0)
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
        _ = driver.setValues([0, 0, 0, 0], texts: noTexts, now: 0)
        _ = driver.enterPluginMode()
        XCTAssertNil(driver.fromDevice(.control(.knob(0, position: 13388)), now: 0).turn, "where MIX mode left it")
        _ = driver.fromDevice(mapped(1), now: 0.1)
        XCTAssertEqual(driver.fromDevice(.control(.knob(0, position: 9000)), now: 1).turn?.knob, 0)
    }

    func testANewInstrumentsKnobsWaitForItsValues() {
        var driver = ready()
        // Another instrument, loaded in PLUGIN mode: the device asks for its knobs before a value has been read.
        _ = driver.setInstrument(name: "Other", layout: KnobLayout(KnobLayout.macros(3).contents, revision: 1))
        for number in 1...3 {
            XCTAssertEqual(driver.fromDevice(mapped(number), now: 1), .init(), "not sent to 0")
        }
        XCTAssertEqual(driver.fromDevice(mapped(4), now: 1).messages, [blank(4)], "one that controls nothing has no value to wait for")
        XCTAssertNil(driver.fromDevice(.control(.knob(0, position: 9000)), now: 1).turn, "where the last instrument left it")
        XCTAssertEqual(driver.setValues([0, 0, 0, 0], texts: noTexts, revision: 0, now: 1.1), [], "the last instrument's")
        XCTAssertEqual(driver.setValues([0.5, 1, 0], texts: ["a", "b", "c"], revision: 1, now: 1.3),
                       [.message(.learnParameter(.macro(1, name: "Macro 1", position: 8192))),
                        .message(.learnParameter(.macro(2, name: "Macro 2", position: 16383))),
                        .message(.learnParameter(.macro(3, name: "Macro 3", position: 0)))])
        XCTAssertNil(driver.fromDevice(.control(.knob(1, position: 3000)), now: 1.4).turn, "on its way there")
        XCTAssertEqual(driver.fromDevice(.control(.knob(1, position: 16000)), now: 2).turn, KnobTurn(knob: 1, value: 16000.0 / 16383, revision: 1))
    }

    func testAnInstrumentLoadedOutsidePluginModeAnswersAtOnce() {
        var driver = MacroPageDriver()
        _ = driver.setInstrument(name: "Synth", layout: .macros(1))
        _ = driver.setValues([1], texts: [""], now: 0)
        _ = driver.enterPluginMode()
        XCTAssertEqual(driver.fromDevice(mapped(1), now: 1).messages, [.message(.learnParameter(.macro(1, name: "Macro 1", position: 16383)))])
        XCTAssertNotNil(driver.fromDevice(.control(.knob(0, position: 100)), now: 2).turn)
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
        XCTAssertEqual(driver.fromDevice(mapped(9, on: 0), now: 1).messages, [.message(.learnParameter(.macro(9, name: "Macro 9", position: 16383)))])
        XCTAssertEqual(driver.fromDevice(mapped(11, on: 2), now: 1).messages, [.message(.learnParameter(.macro(11, name: "", position: 0)))])
        XCTAssertEqual(driver.fromDevice(.control(.knob(0, position: 0)), now: 2).turn, KnobTurn(knob: 8, value: 0))
        XCTAssertNil(driver.fromDevice(.control(.knob(2, position: 5)), now: 2).turn)
        values = [Double](repeating: 0.5, count: 10)
        XCTAssertEqual(driver.setValues(values, texts: texts, now: 3), [.knob(0, position: 8192)], "only this page's, once asked for")
        XCTAssertEqual(driver.setPreset(name: nil, labels: ["Grit"] + [String?](repeating: nil, count: 7) + ["Air"]),
                       [.message(.mappedControlName(parameterIndex: 9, hash: .macroParameter(9), name: "Air"))])
        driver.leavePluginMode()
        XCTAssertTrue(driver.enterPluginMode().contains(.message(.dawSelectPlugin(index: 0, macroPage: 1, force: false))), "back on its page")
        _ = driver.setInstrument(name: "Other", layout: .macros(4))
        XCTAssertEqual(driver.pageIndex, 0)
    }

    /// Under Bitwig's hash the device numbered every page's knobs 1 to 8 (docs/ROTO-CONTROL.md, test 22).
    func testAPageNumberedFromOneIsAnsweredAsAsked() {
        var driver = ready(12)
        _ = driver.fromDevice(.message(.macroPage(1)), now: 1)
        XCTAssertEqual(driver.fromDevice(mapped(2), now: 1).messages, [.message(.learnParameter(.macro(2, name: "Macro 10", position: 0)))])
        XCTAssertEqual(driver.fromDevice(.control(.knob(1, position: 16383)), now: 2).turn, KnobTurn(knob: 9, value: 1))
        XCTAssertEqual(driver.fromDevice(mapped(3, on: 0), now: 2), .init(), "another knob's number")
    }

    /// The device has been observed to send no page index with an arrow button, only its page message and then
    /// CONTROL MAPPED for knobs 9 to 16 (2026-12-26): the numbers alone say which page it shows.
    func testThePageIsKnownFromTheNumbersAlone() {
        var driver = ready(16)
        _ = driver.fromDevice(.message(.pageRight), now: 1)
        for number in 9...16 {
            XCTAssertEqual(driver.fromDevice(mapped(number, on: number - 9), now: 1).messages,
                           [.message(.learnParameter(.macro(number, name: "Macro \(number)", position: 0)))])
        }
        XCTAssertEqual(driver.pageIndex, 1)
        XCTAssertEqual(driver.fromDevice(.control(.knob(2, position: 16383)), now: 2).turn, KnobTurn(knob: 10, value: 1))
        _ = driver.fromDevice(.message(.pageLeft), now: 3)
        XCTAssertEqual(driver.fromDevice(mapped(1), now: 3).messages, [.message(.learnParameter(.macro(1, name: "Macro 1", position: 0)))])
        XCTAssertEqual(driver.pageIndex, 0)
        XCTAssertEqual(driver.fromDevice(mapped(17, on: 0), now: 4), .init(), "there is no third page")
    }

    /// On the second page CONTROL LEARNED has been observed to count on from the first: 10 for its third knob
    /// (2026-12-26).
    func testAKnobLearnedOnTheSecondPageIsCountedFromTheFirst() {
        var driver = ready(16)
        for number in 9...16 { _ = driver.fromDevice(mapped(number, on: number - 9), now: 1) }
        _ = driver.fromDevice(.message(.learnMode(true)), now: 2)
        _ = driver.offer(cutoff, value: 0.5)
        XCTAssertEqual(driver.fromDevice(learned(10), now: 3).learned, LearnedKnob(knob: 10, control: cutoff))
        _ = driver.offer(cutoff, value: 0.5)
        XCTAssertNil(driver.fromDevice(learned(KnobLayout.maximumKnobs), now: 4).learned, "there is no fifth page")
    }

    func testAKnobTurnedOnAPageThatIsNotThereMovesNothing() {
        var driver = ready(4)
        for number in 1...8 { _ = driver.fromDevice(mapped(number, on: number - 1), now: 1) }
        XCTAssertNotNil(driver.fromDevice(.control(.knob(0, position: 100)), now: 2).turn)
        for number in 9...16 { XCTAssertEqual(driver.fromDevice(mapped(number, on: number - 9), now: 3), .init()) }
        XCTAssertNil(driver.fromDevice(.control(.knob(0, position: 200)), now: 4).turn, "not the first page's knob")
        _ = driver.fromDevice(mapped(1, on: 0), now: 5)
        XCTAssertNotNil(driver.fromDevice(.control(.knob(0, position: 100)), now: 6).turn, "back on the first page")
    }

    /// A knob learned on a page the app doesn't have yet adds the page, which is listed and shown once LEARN is off.
    /// Until 2026-12-26 it was dropped, with the device showing it as learned.
    func testAKnobLearnedPastTheLastPageAddsItsPage() {
        var driver = ready(4)
        _ = driver.fromDevice(.message(.learnMode(true)), now: 1)
        _ = driver.offer(cutoff, value: 0.5)
        XCTAssertEqual(driver.fromDevice(learned(9), now: 2).learned, LearnedKnob(knob: 9, control: cutoff))
        XCTAssertEqual(driver.pageIndex, 0, "the page isn't there yet")
        XCTAssertEqual(driver.fromDevice(.control(.touch(1, touched: true)), now: 2), .init())
        var assignments = KnobAssignments()
        assignments.assign(cutoff, to: 9)
        let layout = assignments.layout(macroCount: 4, controls: [cutoff], revision: 1)
        XCTAssertEqual(layout.pageCount, 2)
        XCTAssertEqual(driver.setLayout(layout, labels: []), [], "nothing while LEARN is on")
        XCTAssertEqual(driver.pageIndex, 1)
        let sent = driver.fromDevice(.message(.learnMode(false)), now: 3).messages
        XCTAssertTrue(sent.contains(.message(.dawSelectPlugin(index: 0, macroPage: 1, force: false))))
        XCTAssertTrue(sent.contains { if case .message(.pluginDetails(let details)) = $0 { return details.macroPages == 2 } else { return false } })
        _ = driver.fromDevice(mapped(10, on: 1), now: 4)
        let told = driver.setValues([Double](repeating: 0.5, count: 10), texts: [String](repeating: "", count: 10), revision: 1, now: 5)
        XCTAssertEqual(told.count, 1, "the new knob's name and position")
    }

    /// The numbers of a page the app doesn't have say too that they run on, so the page is still followed once LEARN
    /// has added it.
    func testThePageIsFollowedAfterLearnAddsOne() {
        var driver = ready(4)
        for number in 9...16 { _ = driver.fromDevice(mapped(number, on: number - 9), now: 1) }
        _ = driver.fromDevice(.message(.learnMode(true)), now: 2)
        _ = driver.offer(cutoff, value: 0.5)
        _ = driver.fromDevice(learned(10), now: 3)
        var assignments = KnobAssignments()
        assignments.assign(cutoff, to: 10)
        _ = driver.setLayout(assignments.layout(macroCount: 4, controls: [cutoff], revision: 1), labels: [])
        XCTAssertEqual(driver.pageIndex, 1)
        for number in 1...8 { _ = driver.fromDevice(mapped(number), now: 4) }
        XCTAssertEqual(driver.pageIndex, 0, "back on the first page")
        let sent = driver.fromDevice(.message(.learnMode(false)), now: 5).messages
        XCTAssertTrue(sent.contains(.message(.dawSelectPlugin(index: 0, macroPage: 0, force: false))))
    }

    /// A knob learned says which page the device shows, also if the device sent nothing on the way there.
    func testAKnobLearnedSaysWhichPageIsShown() {
        var driver = ready(16)
        for number in 9...16 { _ = driver.fromDevice(mapped(number, on: number - 9), now: 1) }
        _ = driver.fromDevice(.message(.learnMode(true)), now: 2)
        _ = driver.offer(cutoff, value: 0.5)
        _ = driver.fromDevice(learned(1), now: 3)
        XCTAssertEqual(driver.pageIndex, 0)
    }

    func testANameIsNotSentForAKnobNotYetAskedFor() {
        var driver = ready(12)
        _ = driver.fromDevice(.message(.macroPage(1)), now: 1)
        let labels = [String?](repeating: nil, count: 8) + ["Air", "Grit"]
        let sent = driver.setPreset(name: nil, labels: labels)
        XCTAssertEqual(sent, [], "page 1's numbers would be wrong here")
        XCTAssertEqual(driver.fromDevice(mapped(9, on: 0), now: 1).messages, [.message(.learnParameter(.macro(9, name: "Air", position: 0)))])
    }

    func testAButtonsMappingIsNotAnswered() {
        var driver = ready()
        let button = RotoControlMapping(parameterIndex: 1, parameterHash: .macroParameter(1), kind: .switch, control: 0, isMacro: true)
        XCTAssertEqual(driver.fromDevice(.message(.controlMapped(button)), now: 1), .init())
    }

    func testTheLargestSavedRoundCanBeCountedOnFrom() {
        var driver = ready()
        driver.setPageRound(.max)
        _ = driver.fromDevice(.message(.learnMode(true)), now: 1)
        _ = driver.fromDevice(learned(0), now: 2)
        XCTAssertGreaterThan(driver.pageRound, 0)
    }

    // MARK: Assigning

    private let cutoff = PluginControl(number: 7, name: "Cutoff")

    /// Four macros and the cutoff on knob 6.
    private var withCutoff: KnobLayout { KnobLayout(KnobLayout.macros(4).contents + [.empty, .control(cutoff)], revision: 1) }

    /// A driver with every knob of the first page asked for, and the blank knob 6 turned at 9 s.
    private func turned() -> MacroPageDriver {
        var driver = ready()
        for number in 5...8 { _ = driver.fromDevice(mapped(number), now: 0) }
        XCTAssertEqual(driver.fromDevice(.control(.knob(5, position: 3000)), now: 9), .init(), "it controls nothing")
        return driver
    }

    /// Analog Lab V: another four macros behind the same knobs. A turn that began on the old ones doesn't reach them.
    func testOtherMacrosOnTheSameKnobsAreToldLikeNewControls() {
        var driver = ready()
        _ = driver.fromDevice(.control(.touch(0, touched: true)), now: 9)
        let labels: [String?] = ["Heart", "Scream", "Wind", "Reverb"], values = [0.1, 0, 0, 1]
        let layout = KnobLayout(KnobLayout.macros(4).contents, macroSet: 1, revision: 1)
        XCTAssertEqual(driver.setLayout(layout, labels: labels), [], "they wait for the values")
        XCTAssertEqual(driver.setValues([1, 1, 1, 1], texts: noTexts, revision: 0, now: 9.1), [], "read before the change")
        XCTAssertEqual(driver.setValues(values, texts: noTexts, revision: 1, now: 9.2), [
            .message(.learnParameter(.macro(2, name: "Scream", position: 0))),
            .message(.learnParameter(.macro(3, name: "Wind", position: 0))),
            .message(.learnParameter(.macro(4, name: "Reverb", position: 16383))),
        ], "knob 1 is held")
        XCTAssertNil(driver.fromDevice(.control(.knob(0, position: 13000)), now: 9.3).turn, "a turn begun on the old macro")
        _ = driver.fromDevice(.control(.touch(0, touched: false)), now: 9.4)
        XCTAssertEqual(driver.setValues(values, texts: noTexts, revision: 1, now: 12),
                       [.message(.learnParameter(.macro(1, name: "Heart", position: RotoFeedback.position(0.1))))])
        XCTAssertEqual(driver.fromDevice(.control(.knob(0, position: 1700)), now: 13).turn, KnobTurn(knob: 0, value: 1700.0 / 16383, revision: 1))
    }

    func testAnAssignedControlStaysWhereTheMacrosChange() {
        let assigned = KnobLayout([.macro(0), .control(cutoff)]), other = KnobLayout([.macro(0), .control(cutoff)], macroSet: 1)
        XCTAssertTrue(other.differs(from: assigned, at: 0))
        XCTAssertFalse(other.differs(from: assigned, at: 1))
        XCTAssertFalse(assigned.differs(from: assigned, at: 0))
    }

    func testAnAssignedKnobWaitsUntilItIsLetGo() {
        var driver = turned()
        _ = driver.fromDevice(.control(.touch(5, touched: true)), now: 9)
        _ = driver.setLayout(withCutoff, labels: [nil, nil, nil, nil, nil, "Cutoff"])
        let values = [0, 0, 0, 0, 0, 1.0], texts = [String](repeating: "", count: 6)
        XCTAssertEqual(driver.setValues(values, texts: texts, revision: 1, now: 20), [], "touched")
        _ = driver.fromDevice(.control(.touch(5, touched: false)), now: 21)
        XCTAssertEqual(driver.setValues(values, texts: texts, revision: 1, now: 21.1),
                       [.message(.learnParameter(.macro(6, name: "Cutoff", position: 16383)))])
    }

    func testAnAssignedKnobGoesToItsControlsValueAndNeverTheOtherWay() {
        var driver = turned()
        let labels: [String?] = [nil, nil, nil, nil, nil, "Cutoff"]
        XCTAssertEqual(driver.setLayout(withCutoff, labels: labels), [], "it waits for the control's value")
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
        var driver = turned()
        _ = driver.setLayout(withCutoff, labels: [])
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
        var driver = turned()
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

    func testAControlPastAFullPageAddsAPage() {
        var driver = ready(8)
        let nine = KnobLayout(KnobLayout.macros(8).contents + [.control(cutoff)], revision: 1)
        XCTAssertTrue(driver.setLayout(nine, labels: []).contains(listing(2)))
        _ = driver.fromDevice(.message(.macroPage(1)), now: 1)
        XCTAssertEqual(driver.fromDevice(mapped(2), now: 1).messages, [blank(2)])
        let fewer = driver.setLayout(KnobLayout(KnobLayout.macros(8).contents, revision: 2), labels: [])
        XCTAssertTrue(fewer.contains(listing(1)))
        XCTAssertTrue(fewer.contains(.message(.dawSelectPlugin(index: 0, macroPage: 0, force: true))), "off the page that is gone")
    }

    func testLearnOnTheSecondPageAssignsItsOwnKnob() {
        var driver = ready(12)
        _ = driver.fromDevice(.message(.macroPage(1)), now: 1)
        _ = driver.fromDevice(.message(.learnMode(true)), now: 2)
        _ = driver.offer(cutoff, value: 0)
        XCTAssertEqual(driver.fromDevice(learned(13), now: 3).learned, LearnedKnob(knob: 13, control: cutoff))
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

    func testLearnShowsTheNameTheControlHasNow() {
        var driver = ready()
        _ = driver.fromDevice(.message(.learnMode(true)), now: 1)
        func shown(_ name: String) -> String? {
            guard case .message(.learnParameter(let details))? = driver.offer(cutoff, name: name, value: 0).first else { return nil }
            return details.name
        }
        XCTAssertEqual(shown("Timbre"), "Timbre")
        XCTAssertEqual(shown(" "), cutoff.name, "a plugin that gives no name")
        _ = driver.offer(cutoff, name: "Timbre", value: 0)
        XCTAssertEqual(driver.fromDevice(learned(5), now: 2).learned, LearnedKnob(knob: 5, control: cutoff), "kept by its own name")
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
}
