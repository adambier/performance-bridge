import XCTest
@testable import InstrumentHost
import RotoControl

final class InstrumentPagesTests: XCTestCase {
    private let synth = UUID(), organ = UUID(), drums = UUID()
    private var all: [(id: UUID, name: String)] { [(synth, "Synth"), (organ, "Organ"), (drums, "Drums")] }

    private func mapped(_ number: Int) -> RotoInput {
        .message(.controlMapped(RotoControlMapping(parameterIndex: number, parameterHash: .macroParameter(number), kind: .knob, control: number - 1, isMacro: true)))
    }

    private func pick(_ place: Int) -> RotoInput { .message(.selectPlugin(place)) }

    /// Three instruments, all loaded, with one macro each; the first is chosen.
    private func ready(inPluginMode: Bool = true) -> InstrumentPages {
        var pages = InstrumentPages()
        _ = pages.setInstruments(all, selected: synth)
        for (index, item) in all.enumerated() {
            _ = pages.load(item.id, layout: .macros(1))
            _ = pages.setValues(item.id, [Double(index + 1) / 4], texts: [""], now: 0)
        }
        if inPluginMode { _ = pages.enterPluginMode() }
        return pages
    }

    private func details(_ messages: [MacroPageMessage]) -> [RotoPluginDetails] {
        messages.compactMap { if case .message(.pluginDetails(let details)) = $0 { return details } else { return nil } }
    }

    private func selection(_ messages: [MacroPageMessage]) -> Int? {
        messages.compactMap { if case .message(.dawSelectPlugin(let index, _, _)) = $0 { return index } else { return nil } }.last
    }

    func testEveryInstrumentIsListedAndTheChosenOneSelected() {
        var pages = ready(inPluginMode: false)
        XCTAssertEqual(pages.select(organ), [])
        let sent = pages.enterPluginMode()
        XCTAssertEqual(sent.first, .message(.pluginCount(3)))
        XCTAssertEqual(details(sent).map(\.name), ["Synth", "Organ", "Drums"])
        XCTAssertEqual(details(sent).map(\.index), [0, 1, 2])
        XCTAssertEqual(Set(details(sent).map(\.hash)).count, 3, "a hash of its own for each")
        XCTAssertEqual(selection(sent), 1)
    }

    func testAPickOnTheDeviceMovesTheKnobsWithoutANewList() {
        var pages = ready()
        let answer = pages.fromDevice(pick(2), now: 1)
        XCTAssertEqual(answer.chosen, drums)
        XCTAssertEqual(details(answer.messages), [])
        XCTAssertEqual(selection(answer.messages), 2)
        XCTAssertEqual(answer.messages.last, .message(.currentTrackName("")))
        XCTAssertNil(pages.fromDevice(.control(.knob(0, position: 0)), now: 1).turn, "until the device has asked for its knob")
        XCTAssertEqual(pages.fromDevice(mapped(1), now: 1).messages,
                       [.message(.learnParameter(.macro(1, name: "Macro 1", position: RotoFeedback.position(0.75))))])
        XCTAssertNotNil(pages.fromDevice(.control(.knob(0, position: 12000)), now: 2).turn)
        XCTAssertEqual(pages.setValues(synth, [1], texts: [""], now: 9), [], "the others don't move the knobs")
        XCTAssertFalse(pages.setValues(drums, [1], texts: [""], now: 9).isEmpty)
    }

    func testAPickOfTheSameInstrumentIsAnsweredAndOneThatIsNotThereIsNot() {
        var pages = ready()
        XCTAssertEqual(selection(pages.fromDevice(pick(0), now: 1).messages), 0)
        XCTAssertEqual(pages.fromDevice(pick(3), now: 1), MacroPageDriver.Answer())
        XCTAssertEqual(pages.selectedID, synth)
    }

    func testChoosingInTheAppListsAgain() {
        var pages = ready()
        let sent = pages.select(organ)
        XCTAssertEqual(details(sent).count, 3)
        XCTAssertEqual(selection(sent), 1)
        XCTAssertEqual(pages.select(organ), [], "chosen already")
    }

    func testAnInstrumentThatStoppedKeepsItsPlaceWithBlankKnobs() {
        var pages = ready()
        let sent = pages.unload(synth)
        XCTAssertEqual(details(sent).map(\.name), ["Synth", "Organ", "Drums"])
        XCTAssertEqual(selection(sent), 0, "the knobs don't go to another unasked")
        XCTAssertEqual(pages.fromDevice(mapped(1), now: 1).messages, [.message(.learnParameter(.macro(1, name: "", position: 0)))])
        XCTAssertNil(pages.fromDevice(.control(.knob(0, position: 9)), now: 1).turn)
        XCTAssertEqual(pages.unload(organ), [], "nothing new in the list")
        XCTAssertEqual(pages.unload(drums).first, .message(.pluginCount(0)), "none is loaded")
        XCTAssertEqual(pages.load(organ, layout: .macros(1)).first, .message(.pluginCount(3)))
        XCTAssertEqual(pages.selectedID, synth)
    }

    func testAChangedListIsSentAgain() {
        var pages = ready()
        let sent = pages.setInstruments([all[1], all[0]], selected: nil)
        XCTAssertEqual(details(sent).map(\.name), ["Organ", "Synth"])
        XCTAssertEqual(selection(sent), 1, "the chosen one stays chosen")
        XCTAssertEqual(pages.setInstruments([all[1], all[0]], selected: synth), [])
        let without = pages.setInstruments([all[1]], selected: synth)
        XCTAssertEqual(details(without).map(\.name), ["Organ"])
        XCTAssertEqual(pages.selectedID, organ, "the chosen one is gone")
        XCTAssertEqual(pages.setInstruments([], selected: nil).first, .message(.pluginCount(0)))
    }

    func testAPageAddedToAnotherInstrumentIsListed() {
        var pages = ready()
        let sent = pages.setLayout(organ, .macros(9), labels: [])
        XCTAssertEqual(details(sent).count, 3)
        XCTAssertEqual(selection(sent), 0)
    }

    private func learnOne(_ pages: inout InstrumentPages, on id: UUID) -> MacroPageDriver.Answer {
        XCTAssertEqual(pages.fromDevice(.message(.learnMode(true)), now: 1).learning, true)
        XCTAssertFalse(pages.offer(id, PluginControl(number: 70, name: "Cutoff"), value: 0.5).isEmpty)
        XCTAssertNotNil(pages.fromDevice(.message(.controlLearned(.knob, control: 5)), now: 1).learned)
        return pages.fromDevice(.message(.learnMode(false)), now: 1)
    }

    func testAHashUnderWhichAKnobWasLearnedIsNeverUsedAgain() {
        var pages = ready()
        let before = details(pages.enterPluginMode()).map(\.hash)
        XCTAssertEqual(pages.pageRound, 0)
        let first = details(learnOne(&pages, on: synth).messages).map(\.hash)
        XCTAssertFalse(before.contains(first[0]))
        XCTAssertEqual(Array(first.dropFirst()), Array(before.dropFirst()), "the others keep theirs")
        XCTAssertEqual(pages.pageRound, 1)
        _ = pages.fromDevice(pick(1), now: 1)
        let second = details(learnOne(&pages, on: organ).messages).map(\.hash)
        XCTAssertFalse((before + first).contains(second[1]))
        XCTAssertEqual(pages.pageRound, 2)
        // The next launch.
        var next = InstrumentPages()
        next.setPageRound(pages.pageRound)
        _ = next.setInstruments(all, selected: synth)
        _ = next.load(synth, layout: .macros(1))
        let hashes = details(next.enterPluginMode()).map(\.hash)
        XCTAssertTrue(Set(hashes).isDisjoint(with: before.prefix(2)))
        XCTAssertEqual(Set(hashes).count, 3)
    }

    func testLearnGoesOnWithAnInstrumentChosenMeanwhile() {
        for change in ["choose", "remove"] {
            var pages = ready()
            _ = pages.fromDevice(.message(.learnMode(true)), now: 1)
            XCTAssertEqual(change == "choose" ? pages.select(organ) : pages.setInstruments([all[1], all[2]], selected: organ), [], "nothing while it learns")
            XCTAssertTrue(pages.isLearning)
            XCTAssertEqual(pages.offer(synth, PluginControl(number: 1, name: "A"), value: 0), [])
            XCTAssertFalse(pages.offer(organ, PluginControl(number: 1, name: "A"), value: 0).isEmpty)
            let end = pages.fromDevice(.message(.learnMode(false)), now: 1)
            XCTAssertEqual(end.learning, false)
            XCTAssertEqual(details(end.messages).count, change == "choose" ? 3 : 2)
        }
    }

    func testNothingIsSentOutsidePluginMode() {
        var pages = ready()
        pages.leavePluginMode()
        XCTAssertEqual(pages.select(drums), [])
        XCTAssertEqual(pages.unload(drums), [])
        XCTAssertEqual(pages.fromDevice(pick(1), now: 1), MacroPageDriver.Answer())
        XCTAssertEqual(pages.setInstruments([], selected: nil), [])
        XCTAssertEqual(pages.enterPluginMode().first, .message(.pluginCount(0)))
    }
}
