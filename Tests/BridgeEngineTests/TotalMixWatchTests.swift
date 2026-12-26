import XCTest
@testable import BridgeEngine

final class TotalMixWatchTests: XCTestCase {
    func testNothingHeardIsNotAnsweringAndIsNotAsked() {
        var watch = TotalMixWatch()
        XCTAssertFalse(watch.isAnswering(now: 100))
        XCTAssertFalse(watch.shouldAsk(now: 100, lastInput: -.infinity), "the engine already asks as it starts")
    }

    func testASilentMixerThatAnswersStaysConnected() {
        var watch = TotalMixWatch(), asked = 0
        watch.heard(now: 0)
        // Two minutes with "Send status" off and nothing changing, in the engine's small steps.
        for step in 1...6000 {
            let now = Double(step) * 0.02
            if watch.shouldAsk(now: now, lastInput: -.infinity) {
                asked += 1
                XCTAssertTrue(watch.isAnswering(now: now + 0.1))
                watch.heard(now: now + 0.1)
            }
            XCTAssertTrue(watch.isAnswering(now: now), "at \(now) s")
        }
        XCTAssertEqual(asked, 23, "about every 5 s")
    }

    func testOneThatDoesNotAnswerIsGoneUntilItIsHeardAgain() {
        var watch = TotalMixWatch()
        watch.heard(now: 0)
        XCTAssertFalse(watch.shouldAsk(now: 4.9, lastInput: -.infinity))
        XCTAssertTrue(watch.shouldAsk(now: 5, lastInput: -.infinity))
        XCTAssertFalse(watch.shouldAsk(now: 5.1, lastInput: -.infinity), "once for each silence")
        XCTAssertTrue(watch.isAnswering(now: 6.9))
        XCTAssertFalse(watch.isAnswering(now: 7))
        XCTAssertFalse(watch.isAnswering(now: 500))
        watch.heard(now: 501)
        XCTAssertTrue(watch.isAnswering(now: 501))
        XCTAssertTrue(watch.shouldAsk(now: 506, lastInput: -.infinity))
    }

    func testItWaitsForAPauseInTheMovesButNotForever() {
        var watch = TotalMixWatch()
        watch.heard(now: 0)
        XCTAssertFalse(watch.shouldAsk(now: 8, lastInput: 7.5))
        XCTAssertTrue(watch.isAnswering(now: 8))
        XCTAssertTrue(watch.shouldAsk(now: 8.5, lastInput: 7.5))
        watch.heard(now: 10)
        XCTAssertFalse(watch.shouldAsk(now: 24.9, lastInput: 24.9))
        XCTAssertTrue(watch.shouldAsk(now: 25, lastInput: 25))
    }
}
