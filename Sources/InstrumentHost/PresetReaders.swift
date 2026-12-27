import Foundation
#if canImport(ArturiaControl)
import ArturiaControl
#endif

// Reading a preset's own macro names from an instrument's state, for instruments that don't give them to
// a host. No Apple code.

/// Reads the loaded preset from the state of one maker's instruments. Most instruments need none: the
/// app uses the names the plugin gives a host.
///
/// To add one, write a type that conforms to this, add it to `PresetReaders.all`, test it with made-up
/// states, and say in docs/INSTRUMENT-HOST.md what was observed.
protocol PresetReader {
    /// Whether these instruments have been observed to change presets without a notice, so that the state
    /// is looked at once a second while the window is open. Only for a state that is quick to read.
    static var missesNotices: Bool { get }

    /// The loaded preset, or `nil` where the state isn't one this reader knows. It must recognize the
    /// state by its contents and give no name it is unsure of: no names are better than wrong ones.
    static func preset(in state: [String: Any]) -> InstrumentStatePreset?
}

/// Every reader there is.
enum PresetReaders {
    static let all: [PresetReader.Type] = [ArturiaPresetReader.self, AirteqPresetReader.self]

    /// The loaded preset, from the first reader that knows the state, and whether that reader's
    /// instruments miss notices.
    static func read(_ state: [String: Any]) -> (preset: InstrumentStatePreset, missesNotices: Bool)? {
        for reader in all {
            if let preset = reader.preset(in: state) { return (preset, reader.missesNotices) }
        }
        return nil
    }
}

/// Arturia's instruments, which have been observed to give a preset in a text form under the key
/// "Controller State" (docs/INSTRUMENT-HOST.md).
enum ArturiaPresetReader: PresetReader {
    static let missesNotices = false

    /// The Audio Unit subtypes of the instruments whose interface files name the four macros
    /// `defaultLabels` where a preset leaves its labels empty: Jup-8000 V, Memory V, Pure LoFi, Pure SUB,
    /// SEM V3, and Synthx V. DX7 V, CZ V, Pigments, and MiniFreak V name them "Macro 1" to "Macro 4" there
    /// (docs/INSTRUMENT-HOST.md).
    static let subtypesWithDefaultLabels = ["JUP8", "MemV", "PrLF", "PSUB", "SEM3", "STHX"]
    /// The names those instruments give macros without a label.
    static let defaultLabels = ["Brightness", "Timbre", "Time", "Movement"]

    /// Whether the state is from one of `subtypesWithDefaultLabels`.
    private static func hasDefaultLabels(_ state: [String: Any]) -> Bool {
        guard let subtype = state["subtype"] as? Int else { return false }
        return subtypesWithDefaultLabels.contains { $0.utf8.reduce(0) { $0 << 8 | Int($1) } == subtype }
    }

    static func preset(in state: [String: Any]) -> InstrumentStatePreset? {
        let file: ArturiaPresetFile?
        switch state["Controller State"] {
        case let data as Data: file = ArturiaPresetFile(bytes: Array(data))
        case let text as String: file = ArturiaPresetFile(bytes: Array(text.utf8))
        default: file = nil
        }
        guard let file else { return nil }
        let defaults = hasDefaultLabels(state) ? defaultLabels : []
        let labels = file.macroLabels.enumerated().map { index, label -> String? in
            // A label that isn't in the state at all is unknown, and gets no default.
            guard let label else { return nil }
            // Some instruments have been observed to fill a label up with spaces.
            let trimmed = label.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { return trimmed }
            return index < defaults.count ? defaults[index] : nil
        }
        return InstrumentStatePreset(name: file.name.isEmpty ? nil : file.name, macroLabels: labels)
    }
}
