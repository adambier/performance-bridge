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

    static func preset(in state: [String: Any]) -> InstrumentStatePreset? {
        let file: ArturiaPresetFile?
        switch state["Controller State"] {
        case let data as Data: file = ArturiaPresetFile(bytes: Array(data))
        case let text as String: file = ArturiaPresetFile(bytes: Array(text.utf8))
        default: file = nil
        }
        guard let file else { return nil }
        return InstrumentStatePreset(name: file.name.isEmpty ? nil : file.name,
                                     // Some instruments have been observed to fill a label up with spaces.
                                     macroLabels: file.macroLabels.map {
                                         let label = $0?.trimmingCharacters(in: .whitespaces) ?? ""
                                         return label.isEmpty ? nil : label
                                     })
    }
}
