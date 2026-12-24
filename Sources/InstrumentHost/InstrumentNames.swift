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
    /// that Arturia's instruments have been observed to give under the key "Controller State"
    /// (docs/INSTRUMENT-HOST.md).
    public init?(state: [String: Any]) {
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
    ]

    /// Where the macros are in a list of parameter names: the first "Macro 1" or "Macro1", then the
    /// first "Macro 2" or "Macro2", and so on, up to `maximum`, ending at the first number missing.
    /// Where there is no "Macro 1", the first four parameters in a row that have the names of one of
    /// `namedSets`.
    public static func indices(in names: [String], maximum: Int = MacroPageDriver.maximumMacros) -> [Int] {
        var found: [Int] = []
        for number in 1...max(maximum, 1) {
            guard let index = names.firstIndex(where: { isMacro($0, number: number) }) else { break }
            found.append(index)
        }
        return found.isEmpty ? Array(namedSet(in: names).prefix(maximum)) : found
    }

    private static func namedSet(in names: [String]) -> [Int] {
        for start in names.indices where names[start] == "Brightness" && start + 4 <= names.count {
            if namedSets.contains(Array(names[start..<(start + 4)])) { return Array(start..<(start + 4)) }
        }
        return []
    }

    static func isMacro(_ name: String, number: Int) -> Bool {
        let name = name.lowercased()
        return name == "macro \(number)" || name == "macro\(number)"
    }

    /// The macros' names for the knobs: the preset's own label where the instrument's state has one,
    /// and otherwise the name the plugin gives a host.
    public static func names(plugin: [String], labels: [String?]) -> [String?] {
        plugin.indices.map { index in
            if index < labels.count, let label = labels[index], !label.isEmpty { return label }
            // "Macro1" is no more than the default name, which the page driver writes "Macro 1".
            return isMacro(plugin[index], number: index + 1) || plugin[index].isEmpty ? nil : plugin[index]
        }
    }
}
