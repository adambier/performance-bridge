import Foundation

// Finding the control the user moves in a plugin's window, among all that the plugin reports. No Apple code.

/// Says which one control was moved, once a knob has been chosen for it.
///
/// Pigments has been observed to report a touch, values, and a release for a control moved in its window, and
/// nothing at a preset change. Model D has been observed to report all three for 68 of its 70 controls
/// at a preset change (docs/INSTRUMENT-HOST.md, section 9). So a touch alone proves nothing: what counts
/// is that one control moves and not many. Pure; times are in seconds.
struct MoveDetector: Sendable {
    /// How long after the first value the others are waited for, before one control is taken.
    static let gatherSeconds = 0.25
    /// How long nothing is taken after many controls moved, or after a preset change.
    static let restSeconds = 1.0
    /// How long a control the app has set is ignored: the plugin reports it back.
    static let ownSeconds = 1.0
    /// How short a time before the wait began a control must have moved to count as moving by itself.
    static let restlessSeconds = 0.5
    /// The most controls that may move along with the one touched (e.g., one linked to it).
    static let mostTogether = 4

    /// Whether a control is waited for.
    private(set) var isWaiting = false
    private var held: Set<UInt64> = []
    private var touched: Set<UInt64> = []
    private var moved: Set<UInt64> = []
    private var began: Double?
    private var restsUntil = -Double.infinity
    private var ownSets: [UInt64: Double] = [:]
    private var lastValue: [UInt64: Double] = [:]
    private var restless: Set<UInt64> = []

    /// Waits for a control, from now on. One that was moving until now doesn't count while it goes
    /// on, unless the user takes hold of it.
    mutating func start(now: Double) {
        forget()
        restless = Set(lastValue.filter { now - $0.value < Self.restlessSeconds }.keys)
        isWaiting = true
    }

    /// Waits for nothing.
    mutating func stop() {
        forget()
        isWaiting = false
    }

    private mutating func forget() {
        (touched, moved, began) = ([], [], nil)
    }

    /// The user took hold of a control, as the plugin says.
    mutating func touch(_ control: UInt64) {
        held.insert(control)
        touched.insert(control)
    }

    /// The user let go of a control.
    mutating func release(_ control: UInt64) { held.remove(control) }

    /// A control has a new value.
    mutating func value(_ control: UInt64, now: Double) {
        let before = lastValue[control]
        lastValue[control] = now
        guard isWaiting, now >= restsUntil else { return }
        if restless.contains(control), !touched.contains(control), !held.contains(control) {
            // Still moving as it was when the wait began. Once it has been still for a while, it counts again.
            if let before, now - before < Self.restlessSeconds { return }
            restless.remove(control)
        }
        if let own = ownSets[control], now - own < Self.ownSeconds { return }
        moved.insert(control)
        if began == nil { began = now }
    }

    /// The app set a control itself.
    mutating func didSet(_ control: UInt64, now: Double) { ownSets[control] = now }

    /// The plugin said that its preset changed: what moved with it doesn't count.
    mutating func presetChanged(now: Double) {
        forget()
        restsUntil = now + Self.restSeconds
    }

    /// The control moved, once it is clear that it was only that one. It is then no longer waited for.
    mutating func result(now: Double) -> UInt64? {
        guard isWaiting, let began, now - began >= Self.gatherSeconds else { return nil }
        let byHand = moved.intersection(held.union(touched))
        let found = moved.count == 1 ? moved.first : byHand.count == 1 && moved.count <= Self.mostTogether ? byHand.first : nil
        if found != nil { stop() } else { presetChanged(now: now) }
        return found
    }
}
