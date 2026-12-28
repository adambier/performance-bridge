import Foundation

// Finding an instrument's macros among its parameters, and naming them. No Apple code.

/// What an instrument's saved state says of the loaded preset.
public struct InstrumentStatePreset: Equatable, Sendable {
    /// The preset's name, or `nil` where the state has none.
    public var name: String?
    /// The labels the preset gives the macros; `nil` where it gives none.
    public var macroLabels: [String?]

    /// Makes a description.
    public init(name: String?, macroLabels: [String?]) {
        self.name = name
        self.macroLabels = macroLabels
    }
}

/// The macros among an instrument's parameters.
public enum InstrumentMacros {
    /// The names that Arturia's instruments without a "Macro 1" have been observed to give their macros,
    /// one after another: four, or the three that Clavinet V gives (docs/INSTRUMENT-HOST.md).
    static let namedSets = [
        ["Brightness", "Timbre", "Time", "Movement"],
        ["Brightness", "Timbre", "Dynamics", "St. Width"],
        ["Brightness", "Slapback", "Time", "Movement"],
        ["Brightness", "Drive", "Time", "Vibrato"],
        ["Morph", "Color", "Time", "Motion"],
        ["Tone", "Timbre", "Time"],
        ["Timbre", "Drive/Reed", "Tremolo", "Vibrato"],
    ]

    /// The names that MiniFreak V has been observed to give a host for the four macros Arturia's instruments
    /// share, in a row. Its list also has its own two macros, "Macro 1" and "Macro 2", earlier and alone
    /// (docs/INSTRUMENT-HOST.md).
    static let namedSetWithNumbers = ["Brightness", "Timbre", "Macro 1", "Macro 2"]

    /// Where the macros are in an instrument that plays one or two parts, each with macros of its own, and has
    /// four more for a preset that uses both.
    struct Parts: Equatable {
        /// Part 1's macros: the preset's own, where it has one part.
        var first: [Int]
        /// The macros of a preset with two parts, which Analog Lab V calls a Multi.
        var both: [Int]
        /// Everything part 2 has. Its values tell whether it is in use (`usesPart2(_:)`).
        var second: Range<Int>
    }

    /// How many parameters Analog Lab V has been observed to give a host for each part.
    private static let partSize = 20

    /// Analog Lab V's macros, or `nil` for any other instrument. Its list has been observed to hold twenty
    /// parameters of part 1 ("P1 Volume", "P1 Brightness", …), twenty of part 2 ("P2 …"), and then the four of a
    /// preset with two parts; part 1's macros are its second, fourth, sixth, and eighth. They are found by the
    /// "P1 " and "P2 ", since the rest of each name follows the preset (docs/INSTRUMENT-HOST.md).
    static func parts(in names: [String]) -> Parts? {
        guard names.count >= 2 * partSize + 4 else { return nil }
        for start in 0...(names.count - 2 * partSize - 4) {
            let second = (start + partSize)..<(start + 2 * partSize)
            guard names[start..<second.lowerBound].allSatisfy({ $0.hasPrefix(partPrefix) }),
                  names[second].allSatisfy({ $0.hasPrefix("P2 ") }) else { continue }
            let both = second.upperBound..<(second.upperBound + 4)
            // As a VST3 it has more of part 1 after the twenty, and more of part 2 (docs/arturia-parameters). In that
            // order these wouldn't be the ones meant.
            guard !names[both].contains(where: { $0.hasPrefix("P2 ") }) else { return nil }
            return Parts(first: [1, 3, 5, 7].map { start + $0 }, both: Array(both), second: second)
        }
        return nil
    }

    /// Whether a preset uses part 2, from the values of all that part 2 has. They have been observed to be all 0 in
    /// a preset with one part, also after one with two, when part 2's names and the four shared macros' names
    /// stay as they were (docs/INSTRUMENT-HOST.md).
    static func usesPart2(_ values: [Float]) -> Bool { values.contains { $0 != 0 } }

    /// Which of part 2's parameters, by number, tell whether it is in use: not those the app has set, and not those on
    /// a knob, which may have been set before the instrument was last closed and be in its saved state.
    static func telling(_ second: [UInt64], set: Set<UInt64>, onKnobs: [UInt64]) -> Set<UInt64> {
        Set(second).subtracting(set).subtracting(onKnobs)
    }

    /// What Analog Lab V puts in front of the names of part 1's parameters.
    private static let partPrefix = "P1 "

    /// What two of Applied Acoustics Systems' instruments have been observed to put in front of their
    /// macros' names: "Macros: Timbre" (docs/INSTRUMENT-HOST.md).
    private static let groupPrefix = "Macros: "

    /// Where the macros are in a list of parameter names: the first "Macro 1" or "Macro1", then the
    /// first "Macro 2" or "Macro2", and so on, up to `maximum`, ending at the first number missing.
    /// Where there is no "Macro 1", the first parameters in a row whose names start with "Macros: ", or
    /// else the first in a row that have the names of one of `namedSets`. Analog Lab V's part 1 (`parts(in:)`)
    /// and `namedSetWithNumbers` come before all of these.
    public static func indices(in names: [String], maximum: Int = MacroPageDriver.maximumMacros) -> [Int] {
        if let parts = parts(in: names) { return Array(parts.first.prefix(maximum)) }
        var found = row(of: [namedSetWithNumbers], in: names)
        if !found.isEmpty { return Array(found.prefix(maximum)) }
        for number in 1...max(maximum, 1) {
            guard let index = names.firstIndex(where: { isMacro($0, number: number) }) else { break }
            found.append(index)
        }
        if found.isEmpty { found = group(in: names) }
        if found.isEmpty { found = row(of: namedSets, in: names) }
        return Array(found.prefix(maximum))
    }

    private static func group(in names: [String]) -> [Int] {
        guard let start = names.firstIndex(where: { $0.hasPrefix(groupPrefix) }) else { return [] }
        return Array(names.indices[start...].prefix { names[$0].hasPrefix(groupPrefix) })
    }

    /// The first parameters in a row that have the names of one of `sets`.
    private static func row(of sets: [[String]], in names: [String]) -> [Int] {
        for start in names.indices {
            if let set = sets.first(where: { names[start...].starts(with: $0) }) { return Array(start..<(start + set.count)) }
        }
        return []
    }

    static func isMacro(_ name: String, number: Int) -> Bool {
        let name = name.lowercased()
        // "M1: Cutoff" is how Surge XT names its macros for a host.
        return isDefaultName(name, number: number) || name.hasPrefix("m\(number): ")
    }

    /// Whether this is no more than a macro's number: "Macro 1", "Macro1", Lie's "MACRO PLUGIN 1", or
    /// the name of a macro with nothing on it.
    private static func isDefaultName(_ name: String, number: Int) -> Bool {
        let name = name.lowercased().trimmingCharacters(in: .whitespaces)
        return ["macro \(number)", "macro\(number)", "macro plugin \(number)"].contains(name) || isEmptySlot(name, number: number)
    }

    /// Whether this is the name of a macro with nothing on it: "01 empty", as Ctrl-E gives a host.
    private static func isEmptySlot(_ name: String, number: Int) -> Bool {
        let name = name.lowercased().trimmingCharacters(in: .whitespaces)
        return name == "\(number) empty" || name == "0\(number) empty"
    }

    /// The names without the macros' own numbers, where the plugin puts them in front (e.g., "1: Cutoff",
    /// "2 - Drive", or "M3: Air"). Only a macro's own number is taken off, and only if every macro that
    /// has a name has one: "2-Step" alone keeps its number. A name with nothing left is empty.
    static func withoutNumbers(_ names: [String]) -> [String] {
        func isDefault(_ index: Int) -> Bool {
            names[index].allSatisfy(\.isWhitespace) || isDefaultName(names[index], number: index + 1)
        }
        let named = names.indices.filter { !isDefault($0) }
        // Among several numbered names a bare dash is enough; for a single one it takes a clearer mark.
        let mark = named.count > 1 ? #"(\s*[:)\]|]|\s*[-–—]|\s*\.(?!\d))\s*"# : #"(\s*[:)\]|]\s*|\.\s+|\s+[-–—]\s+)"#
        var result = names
        for index in named {
            let pattern = #"(?i)^\s*[(\[#]?\s*(macro\s*|m)?0*\#(index + 1)"# + mark
            guard let number = names[index].range(of: pattern, options: .regularExpression) else { return names }
            let rest = names[index][number.upperBound...].trimmingCharacters(in: .whitespaces)
            result[index] = rest == "-" ? "" : rest
        }
        return result
    }

    /// The macros' names for the knobs: the preset's own label where the instrument's state has one,
    /// and otherwise the name the plugin gives a host, both without the macros' numbers, "Macros: ", or, where
    /// all have it, "P1 ". "P1 Param3" is Analog Lab V's name for one that the preset doesn't name.
    public static func names(plugin: [String], labels: [String?]) -> [String?] {
        var plugin = plugin
        if !plugin.isEmpty, plugin.allSatisfy({ $0.hasPrefix(partPrefix) }) {
            plugin = plugin.map { $0.dropFirst(partPrefix.count) }
                .map { $0.range(of: #"^Param\d+$"#, options: .regularExpression) == nil ? String($0) : "" }
        }
        plugin = withoutNumbers(plugin.map { $0.hasPrefix(groupPrefix) ? String($0.dropFirst(groupPrefix.count)) : $0 })
        let labels = withoutNumbers(labels.map { $0 ?? "" })
        return plugin.indices.map { index in
            if index < labels.count, !labels[index].isEmpty { return labels[index] }
            // "Macro1" is no more than the default name, which the page driver writes "Macro 1".
            return isMacro(plugin[index], number: index + 1) || plugin[index].isEmpty ? nil : plugin[index]
        }
    }
}
