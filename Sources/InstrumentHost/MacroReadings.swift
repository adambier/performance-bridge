import Foundation

// What the app takes a macro's value to be, when a plugin's report lags behind. No Apple code.

/// The macros' values, from what the plugin reports and what the app has set.
///
/// Lie, Chromaphone 3, and Ultra Analog VA-3 have been observed to take a value and go on reporting the
/// one before (docs/INSTRUMENT-HOST.md). A value the app has set is therefore kept until the plugin
/// reports something other than it did before, so that a knob isn't turned back.
///
/// Memory V and five more of Arturia's instruments have been observed to lose a value that reaches them right
/// after a MIDI message. From here that looks the same as a late report, so the value is also sent again a few times.
struct MacroReadings {
    /// How near a report must be to the value set to be that value.
    private static let tolerance = 0.001
    private var reported: [Double?]
    private var set: [Double?]
    /// How many times a value is sent again while the plugin's report stays as it was, and how many are left for each.
    private static let resends = 5
    private var resendsLeft: [Int]
    /// The values set before the last one that the plugin may still report on its way to it, at most `maximumPassed` for each.
    private static let maximumPassed = 32
    private var passed: [[Double]]

    /// Makes readings for `count` macros, with nothing reported or set.
    init(count: Int) {
        reported = [Double?](repeating: nil, count: count)
        set = reported
        resendsLeft = [Int](repeating: 0, count: count)
        passed = [[Double]](repeating: [], count: count)
    }

    /// Readings for another list of controls: each keeps what is known of the one at that place in this
    /// list, or starts anew where there is `nil`.
    func rearranged(_ places: [Int?]) -> MacroReadings {
        var next = MacroReadings(count: places.count)
        for (index, place) in places.enumerated() {
            guard let place, reported.indices.contains(place) else { continue }
            next.reported[index] = reported[place]
            next.set[index] = set[place]
            next.resendsLeft[index] = resendsLeft[place]
            next.passed[index] = passed[place]
        }
        return next
    }

    /// The app has set a macro.
    mutating func didSet(_ macro: Int, to value: Double) {
        guard set.indices.contains(macro) else { return }
        passed[macro] = set[macro].map { (passed[macro] + [$0]).suffix(Self.maximumPassed) } ?? []
        set[macro] = value
        resendsLeft[macro] = Self.resends
    }

    /// The value to send to the plugin again, or `nil` where it has reported a change since the value was set or
    /// has been sent it often enough. Ask once after each `value(_:reported:)`.
    mutating func valueToResend(_ macro: Int) -> Double? {
        guard set.indices.contains(macro), let value = set[macro], resendsLeft[macro] > 0 else { return nil }
        resendsLeft[macro] -= 1
        return value
    }

    /// The value to show for a macro, given what the plugin reports now.
    mutating func value(_ macro: Int, reported now: Double) -> Double {
        guard reported.indices.contains(macro) else { return now }
        let before = reported[macro]
        reported[macro] = now
        guard let value = set[macro] else { return now }
        // A value from earlier in the same turn is the plugin catching up, not a change of its own.
        let isCatchingUp = passed[macro].contains { abs(now - $0) < Self.tolerance }
        if abs(now - value) < Self.tolerance || (before != nil && before != now && !isCatchingUp) {
            set[macro] = nil
            return now
        }
        return value
    }
}
