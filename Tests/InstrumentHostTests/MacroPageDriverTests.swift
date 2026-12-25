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
        _ = driver.setInstrument(name: "Synth", macroCount: count)
        _ = driver.enterPluginMode()
        for number in 1...count { _ = driver.fromDevice(mapped(number), now: 0) }
        return driver
    }

    private let noTexts = ["", "", "", ""]
    private let noPlugins: [MacroPageMessage] = [.message(.pluginCount(0)), .message(.firstPlugin(0)), .message(.pluginDetailsEnd),
                                                 .message(.currentTrackName(""))]

    func testNothingIsSentOutsidePluginMode() {
        var driver = MacroPageDriver()
        XCTAssertEqual(driver.setInstrument(name: "Synth", macroCount: 4), [])
        XCTAssertEqual(driver.setPreset(name: "Glass", labels: ["Timbre", nil, "", "Space"]), [])
        XCTAssertEqual(driver.setValues([1, 1, 1, 1], texts: noTexts, now: 0), [])
        XCTAssertEqual(driver.names, ["Timbre", "Macro 2", "Macro 3", "Space"])
        XCTAssertNil(driver.fromDevice(.control(.knob(0, position: 9)), now: 0).turn)
        XCTAssertEqual(driver.clearInstrument(), [])
    }

    func testPluginModeListsTheInstrumentAndThePresetsName() {
        var driver = MacroPageDriver()
        _ = driver.setInstrument(name: "Synth", macroCount: 4)
        _ = driver.setPreset(name: "Glass", labels: [])
        let sent = driver.enterPluginMode()
        XCTAssertTrue(sent.contains(.message(.pluginDetails(.macro(index: 0, name: "Synth", pages: 1)))))
        XCTAssertEqual(sent.last, .message(.currentTrackName("Glass")))
    }

    func testWithNoInstrumentThePageIsBlank() {
        var driver = MacroPageDriver()
        XCTAssertEqual(driver.enterPluginMode(), noPlugins)
        XCTAssertTrue(driver.setInstrument(name: "Synth", macroCount: 2).contains(.message(.pluginCount(1))), "loaded in PLUGIN mode")
        XCTAssertEqual(driver.clearInstrument(), noPlugins, "ended in PLUGIN mode")
        XCTAssertEqual(driver.clearInstrument(), [])
        XCTAssertEqual(driver.setValues([1, 1], texts: ["", ""], now: 1), [], "a late reading of a closed instrument")
        XCTAssertEqual(driver.setPreset(name: "Glass", labels: []), [])
    }

    func testAnInstrumentWithNoMacrosHasNoKnobs() {
        var driver = MacroPageDriver()
        _ = driver.setInstrument(name: "Synth", macroCount: 0)
        XCTAssertTrue(driver.enterPluginMode().contains(.message(.pluginCount(1))))
        XCTAssertEqual(driver.fromDevice(mapped(1), now: 0).messages, [])
        XCTAssertNil(driver.fromDevice(.control(.knob(0, position: 9)), now: 0).turn)
    }

    func testControlMappedIsAnsweredWithNameAndPosition() {
        var driver = MacroPageDriver()
        _ = driver.setInstrument(name: "Synth", macroCount: 4)
        _ = driver.setPreset(name: "Glass", labels: ["Timbre"])
        _ = driver.setValues([1, 0, 0, 0], texts: noTexts, now: 0)
        _ = driver.enterPluginMode()
        XCTAssertEqual(driver.fromDevice(mapped(1), now: 0).messages,
                       [.message(.learnParameter(.macro(1, name: "Timbre", position: 16383)))])
        XCTAssertEqual(driver.fromDevice(mapped(5), now: 0).messages, [])
    }

    func testAKnobSetsItsMacroAtFullResolution() {
        var driver = ready()
        XCTAssertEqual(driver.fromDevice(.control(.knob(2, position: 5000)), now: 1).turn, MacroTurn(macro: 2, value: 5000.0 / 16383))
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
        _ = driver.setInstrument(name: "Synth", macroCount: 4)
        _ = driver.enterPluginMode()
        XCTAssertNil(driver.fromDevice(.control(.knob(0, position: 13388)), now: 0).turn, "where MIX mode left it")
        _ = driver.fromDevice(mapped(1), now: 0.1)
        XCTAssertEqual(driver.fromDevice(.control(.knob(0, position: 9000)), now: 1).turn?.macro, 0)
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
        XCTAssertEqual(driver.fromDevice(.control(.knob(7, position: 0)), now: 1).turn, MacroTurn(macro: 7, value: 0))
        _ = driver.setInstrument(name: "Synth", macroCount: 20)
        XCTAssertEqual(driver.macroCount, 16)
    }

    func testTheSecondPageHasMacrosNineAndUp() {
        var driver = MacroPageDriver()
        XCTAssertEqual(driver.setInstrument(name: "Synth", macroCount: 10), [])
        XCTAssertTrue(driver.enterPluginMode().contains(.message(.pluginDetails(.macro(index: 0, name: "Synth", pages: 2)))))
        let texts = [String](repeating: "", count: 10)
        var values = [Double](repeating: 0, count: 10)
        values[8] = 1
        _ = driver.setValues(values, texts: texts, now: 0)
        for number in 1...8 { _ = driver.fromDevice(mapped(number), now: 0) }
        XCTAssertEqual(driver.fromDevice(.message(.macroPage(1)), now: 1).messages, [])
        XCTAssertNil(driver.fromDevice(.control(.knob(0, position: 0)), now: 1).turn, "a late turn on the first page")
        XCTAssertEqual(driver.fromDevice(mapped(1), now: 1).messages, [.message(.learnParameter(.macro(1, name: "Macro 9", position: 16383)))])
        XCTAssertEqual(driver.fromDevice(mapped(3), now: 1).messages, [.message(.learnParameter(.macro(3, name: "", position: 0)))])
        XCTAssertEqual(driver.fromDevice(.control(.knob(0, position: 0)), now: 2).turn, MacroTurn(macro: 8, value: 0))
        XCTAssertNil(driver.fromDevice(.control(.knob(2, position: 5)), now: 2).turn)
        values = [Double](repeating: 0.5, count: 10)
        XCTAssertEqual(driver.setValues(values, texts: texts, now: 3), [.knob(0, position: 8192)], "only this page's, once asked for")
        XCTAssertEqual(driver.setPreset(name: nil, labels: ["Grit"] + [String?](repeating: nil, count: 7) + ["Air"]),
                       [.message(.mappedControlName(parameterIndex: 1, hash: .macroParameter(1), name: "Air"))])
        driver.leavePluginMode()
        XCTAssertTrue(driver.enterPluginMode().contains(.message(.dawSelectPlugin(index: 0, macroPage: 1, force: false))), "back on its page")
        _ = driver.setInstrument(name: "Other", macroCount: 4)
        XCTAssertEqual(driver.pageIndex, 0)
    }
}
