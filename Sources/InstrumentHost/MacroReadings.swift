import Foundation

// What the app takes a macro's value to be, when a plugin's report lags behind. No Apple code.

/// The macros' values, from what the plugin reports and what the app has set.
///
/// Lie, Chromaphone 3, and Ultra Analog VA-3 have been observed to take a value and go on reporting the
/// one before (docs/INSTRUMENT-HOST.md). A value the app has set is therefore kept until the plugin
/// reports something other than it did before, so that a knob isn't turned back.
struct MacroReadings {
    /// How near a report must be to the value set to be that value.
    private static let tolerance = 0.001
    private var reported: [Double?]
    private var set: [Double?]

    /// Makes readings for `count` macros, with nothing reported or set.
    init(count: Int) {
        reported = [Double?](repeating: nil, count: count)
        set = reported
    }

    /// Readings for another list of controls: each keeps what is known of the one at that place in this
    /// list, or starts anew where there is `nil`.
    func rearranged(_ places: [Int?]) -> MacroReadings {
        var next = MacroReadings(count: places.count)
        for (index, place) in places.enumerated() {
            guard let place, reported.indices.contains(place) else { continue }
            next.reported[index] = reported[place]
            next.set[index] = set[place]
        }
        return next
    }

    /// The app has set a macro.
    mutating func didSet(_ macro: Int, to value: Double) {
        guard set.indices.contains(macro) else { return }
        set[macro] = value
    }

    /// The value to show for a macro, given what the plugin reports now.
    mutating func value(_ macro: Int, reported now: Double) -> Double {
        guard reported.indices.contains(macro) else { return now }
        let before = reported[macro]
        reported[macro] = now
        guard let value = set[macro] else { return now }
        if abs(now - value) < Self.tolerance || (before != nil && before != now) {
            set[macro] = nil
            return now
        }
        return value
    }
}
