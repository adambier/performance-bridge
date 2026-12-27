import XCTest
@testable import InstrumentHost

final class ControlSearchTests: XCTestCase {
    private let controls = ["Filter 1 Cutoff", "Filter 1 Resonance", "Filter 2 Cutoff", "Volume"].enumerated()
        .map { PluginControl(number: UInt64($0.offset), name: $0.element) }

    func testEveryWordTypedIsFoundInAnyOrderAndCase() {
        var list = ControlSearch(controls)
        XCTAssertEqual(list.found, controls)
        list.text = "cut fil"
        XCTAssertEqual(list.found, [controls[0], controls[2]])
        list.text = "  "
        XCTAssertEqual(list.found, controls)
        list.text = "pitch"
        XCTAssertEqual(list.found, [])
        list.text = ""
        XCTAssertEqual(list.found, controls)
    }

    func testReturnChoosesTheSelectedRowOrTheFirstOneFound() {
        var list = ControlSearch(controls)
        XCTAssertNil(list.chosen, "Return in an untouched list chooses nothing")
        list.text = "cutoff"
        XCTAssertEqual(list.chosen, controls[0])
        list.move(down: true)
        XCTAssertEqual(list.chosen, controls[0])
        list.move(down: true)
        XCTAssertEqual(list.chosen, controls[2])
        list.text = "pitch"
        XCTAssertNil(list.chosen)
    }

    func testTheArrowKeysStopAtTheEnds() {
        var list = ControlSearch(controls)
        list.move(down: true)
        list.move(down: false)
        XCTAssertEqual(list.selected, 0)
        for _ in 0..<9 { list.move(down: true) }
        XCTAssertEqual(list.selected, 3)
        list = ControlSearch(controls)
        list.move(down: false)
        XCTAssertEqual(list.selected, 3, "up from no selection starts at the end")
        list = ControlSearch([])
        list.move(down: true)
        XCTAssertNil(list.selected)
        XCTAssertNil(list.chosen)
    }

    func testASelectedRowFollowsTheSearchWhileItIsFound() {
        var list = ControlSearch(controls)
        for _ in 0..<3 { list.move(down: true) }
        list.text = "filter 2"
        XCTAssertEqual(list.selected, 0)
        XCTAssertEqual(list.chosen, controls[2])
        list.text = "volume"
        XCTAssertNil(list.selected)
        XCTAssertEqual(list.chosen, controls[3])
        list.text = ""
        XCTAssertNil(list.chosen)
    }
}
