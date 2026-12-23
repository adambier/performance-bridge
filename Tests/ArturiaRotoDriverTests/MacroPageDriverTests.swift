import XCTest
@testable import ArturiaRotoDriver
import RotoControl

final class MacroPageDriverTests: XCTestCase {
    private func mapped(_ number: Int) -> RotoInput {
        .message(.controlMapped(RotoControlMapping(parameterIndex: number, parameterHash: .macroParameter(number),
                                                   kind: .knob, control: number - 1, isMacro: true)))
    }

    /// A driver in PLUGIN mode whose four knobs have been asked for, all at 0.
    private func ready() -> MacroPageDriver {
        var driver = MacroPageDriver(pluginName: "Pigments")
        _ = driver.fromDevice(.message(.pluginMode), now: 0)
        for number in 1...4 { _ = driver.fromDevice(mapped(number), now: 0) }
        return driver
    }

    private let noTexts = ["", "", "", ""]

    func testNothingIsSentOutsidePluginMode() {
        var driver = MacroPageDriver(pluginName: "Pigments")
        XCTAssertEqual(driver.setPreset(name: "Glass", labels: ["Timbre", nil, "", "Space"]), MacroPageOutput())
        XCTAssertEqual(driver.setValues([1, 1, 1, 1], texts: noTexts, now: 0), MacroPageOutput())
        XCTAssertEqual(driver.names, ["Timbre", "Macro 2", "Macro 3", "Space"])
    }

    func testPluginModeListsOnePluginAndThePresetsName() {
        var driver = MacroPageDriver(pluginName: "Pigments")
        _ = driver.setPreset(name: "Glass", labels: [])
        let sent = driver.fromDevice(.message(.pluginMode), now: 0).toDevice
        XCTAssertTrue(sent.contains(.message(.pluginDetails(.macro(index: 0, name: "Pigments", pages: 1)))))
        XCTAssertEqual(sent.last, .message(.currentTrackName("Glass")))
    }

    func testControlMappedIsAnsweredWithNameAndPosition() {
        var driver = MacroPageDriver(pluginName: "Pigments")
        _ = driver.setPreset(name: "Glass", labels: ["Timbre"])
        _ = driver.setValues([1, 0, 0, 0], texts: noTexts, now: 0)
        _ = driver.fromDevice(.message(.pluginMode), now: 0)
        XCTAssertEqual(driver.fromDevice(mapped(1), now: 0).toDevice,
                       [.message(.learnParameter(.macro(1, name: "Timbre", position: 16383)))])
        XCTAssertEqual(driver.fromDevice(mapped(5), now: 0), MacroPageOutput())
    }

    func testAKnobSetsItsMacroAtFullResolution() {
        var driver = ready()
        let turned = driver.fromDevice(.control(.knob(2, position: 5000)), now: 1).turned
        XCTAssertEqual(turned, .init(macro: 2, value: 5000.0 / 16383))
        XCTAssertNil(driver.fromDevice(.control(.knob(5, position: 5000)), now: 1).turned)
    }

    func testAPluginValueMovesTheKnobOnlyAfterTheHold() {
        var driver = ready()
        XCTAssertEqual(driver.setValues([0.5, 0, 0, 0], texts: noTexts, now: 1).toDevice, [.knob(0, position: 8192)])
        _ = driver.fromDevice(.control(.knob(0, position: 4000)), now: 2)
        XCTAssertEqual(driver.setValues([1, 0, 0, 0], texts: noTexts, now: 2.1).toDevice, [])
        XCTAssertEqual(driver.setValues([1, 0, 0, 0], texts: noTexts, now: 2.3).toDevice, [.knob(0, position: 16383)])
    }

    func testAPluginEchoDoesNotMoveTheKnob() {
        var driver = ready()
        let value = driver.fromDevice(.control(.knob(0, position: 4001)), now: 2).turned?.value ?? 0
        XCTAssertEqual(driver.setValues([Double(Float(value)), 0, 0, 0], texts: noTexts, now: 3).toDevice, [])
    }

    func testAPresetChangeRenamesOnlyWhatChanged() {
        var driver = ready()
        let sent = driver.setPreset(name: "Glass", labels: ["Timbre", nil, nil, nil]).toDevice
        XCTAssertEqual(sent, [.message(.mappedControlName(parameterIndex: 1, hash: .macroParameter(1), name: "Timbre")),
                              .message(.currentTrackName("Glass"))])
        XCTAssertEqual(driver.setPreset(name: "Glass", labels: ["Timbre"]).toDevice, [])
    }

    func testValueTextIsHeldToTwelveASecondAndEndsOnTheLast() {
        var driver = ready()
        func texts(_ text: String) -> [String] { [text, "", "", ""] }
        XCTAssertEqual(driver.setValues([0, 0, 0, 0], texts: texts("1"), now: 1).toDevice, [.message(.showValue(.knob, control: 0, text: "1"))])
        XCTAssertEqual(driver.setValues([0, 0, 0, 0], texts: texts("2"), now: 1.02).toDevice, [])
        XCTAssertEqual(driver.setValues([0, 0, 0, 0], texts: texts("2"), now: 1.1).toDevice, [.message(.showValue(.knob, control: 0, text: "2"))])
    }

    func testEightMacrosFillThePage() {
        var driver = MacroPageDriver(pluginName: "Serum 2", macroCount: 8)
        _ = driver.setPreset(name: nil, labels: ["PLUCK"])
        XCTAssertEqual(driver.names.count, 8)
        XCTAssertEqual(driver.names[7], "Macro 8")
        _ = driver.setValues([0, 0, 0, 0, 0, 0, 0, 1], texts: [String](repeating: "", count: 8), now: 0)
        _ = driver.fromDevice(.message(.pluginMode), now: 0)
        XCTAssertEqual(driver.fromDevice(mapped(8), now: 0).toDevice,
                       [.message(.learnParameter(.macro(8, name: "Macro 8", position: RotoSysEx.maximum14Bit)))])
        XCTAssertEqual(driver.fromDevice(.control(.knob(7, position: 0)), now: 1).turned, .init(macro: 7, value: 0))
    }
}
