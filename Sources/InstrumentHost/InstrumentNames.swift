import Foundation
#if canImport(ArturiaControl)
import ArturiaControl
#endif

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

    /// Reads the state an instrument gives its host. `nil` unless it holds a preset in the text form
    /// that Arturia's instruments have been observed to give under the key "Controller State", or in
    /// Airteq's (docs/INSTRUMENT-HOST.md).
    public init?(state: [String: Any]) {
        if let data = state["jucePluginState"] as? Data, let preset = AirteqState.preset(in: data) {
            self = preset
            return
        }
        let preset: ArturiaPresetFile?
        switch state["Controller State"] {
        case let data as Data: preset = ArturiaPresetFile(bytes: Array(data))
        case let text as String: preset = ArturiaPresetFile(bytes: Array(text.utf8))
        default: preset = nil
        }
        guard let preset else { return nil }
        self.init(name: preset.name.isEmpty ? nil : preset.name,
                  // Some instruments have been observed to fill a label up with spaces.
                  macroLabels: preset.macroLabels.map {
                      let label = $0?.trimmingCharacters(in: .whitespaces) ?? ""
                      return label.isEmpty ? nil : label
                  })
    }
}

/// The macros among an instrument's parameters.
public enum InstrumentMacros {
    /// The names that Arturia's instruments without a "Macro 1" have been observed to give their four
    /// macros, one after another (docs/INSTRUMENT-HOST.md).
    static let namedSets = [
        ["Brightness", "Timbre", "Time", "Movement"],
        ["Brightness", "Timbre", "Dynamics", "St. Width"],
        ["Brightness", "Slapback", "Time", "Movement"],
        ["Brightness", "Drive", "Time", "Vibrato"],
        ["Morph", "Color", "Time", "Motion"],
    ]

    /// What two of Applied Acoustics Systems' instruments have been observed to put in front of their
    /// macros' names: "Macros: Timbre" (docs/INSTRUMENT-HOST.md).
    private static let groupPrefix = "Macros: "

    /// Where the macros are in a list of parameter names: the first "Macro 1" or "Macro1", then the
    /// first "Macro 2" or "Macro2", and so on, up to `maximum`, ending at the first number missing.
    /// Where there is no "Macro 1", the first parameters in a row whose names start with "Macros: ", or
    /// else the first four in a row that have the names of one of `namedSets`.
    public static func indices(in names: [String], maximum: Int = MacroPageDriver.maximumMacros) -> [Int] {
        var found: [Int] = []
        for number in 1...max(maximum, 1) {
            guard let index = names.firstIndex(where: { isMacro($0, number: number) }) else { break }
            found.append(index)
        }
        if found.isEmpty { found = group(in: names) }
        if found.isEmpty { found = namedSet(in: names) }
        return Array(found.prefix(maximum))
    }

    private static func group(in names: [String]) -> [Int] {
        guard let start = names.firstIndex(where: { $0.hasPrefix(groupPrefix) }) else { return [] }
        return Array(names.indices[start...].prefix { names[$0].hasPrefix(groupPrefix) })
    }

    private static func namedSet(in names: [String]) -> [Int] {
        for start in names.indices.dropLast(3) where namedSets.contains(Array(names[start..<(start + 4)])) {
            return Array(start..<(start + 4))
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
    /// and otherwise the name the plugin gives a host, both without the macros' numbers or "Macros: ".
    public static func names(plugin: [String], labels: [String?]) -> [String?] {
        let plugin = withoutNumbers(plugin.map { $0.hasPrefix(groupPrefix) ? String($0.dropFirst(groupPrefix.count)) : $0 })
        let labels = withoutNumbers(labels.map { $0 ?? "" })
        return plugin.indices.map { index in
            if index < labels.count, !labels[index].isEmpty { return labels[index] }
            // "Macro1" is no more than the default name, which the page driver writes "Macro 1".
            return isMacro(plugin[index], number: index + 1) || plugin[index].isEmpty ? nil : plugin[index]
        }
    }
}
