import Foundation

// Reading the preset's name and the macros' names from the state Airteq gives its host. No Apple code.

/// What this project reads of Airteq's state. Airteq gives a host only "Macro 1" and "Macro 2" as names,
/// and has been observed to keep the preset's own in its state (docs/INSTRUMENT-HOST.md).
///
/// The layout is an inference from the states of five presets. Anything that doesn't fit it exactly
/// is left alone, so that a changed format gives no names rather than wrong ones.
enum AirteqPresetReader: PresetReader {
    /// In one run it sent no notice for any preset change (docs/INSTRUMENT-HOST.md).
    static let missesNotices = true

    /// No name this long has been seen. A greater length means that the bytes are something else.
    private static let longestName = 64

    /// The loaded preset's name and its macros' names, or `nil` where the bytes aren't such a state.
    static func preset(in state: [String: Any]) -> InstrumentStatePreset? {
        guard let state = state["jucePluginState"] as? Data else { return nil }
        // The loaded preset comes first. The records after it are not looked at.
        guard let start = state.prefix(256).range(of: Data("XFTP".utf8))?.upperBound,
              state.distance(from: start, to: state.endIndex) >= 4 else { return nil }
        let rest = state[start...]
        let length = number(in: Array(rest.prefix(4)), at: 0) ?? 0
        guard length > 0, length <= rest.count - 4 else { return nil }
        let record = Array(rest.dropFirst(4).prefix(length))
        guard let maker = text(in: record, at: 0).flatMap({ text(in: record, at: $0.end) }), maker.text.hasPrefix("Airteq "),
              let title = first("tdtM", in: record, from: maker.end),
              let name = text(in: record, at: title + 4), !name.text.isEmpty else { return nil }
        return InstrumentStatePreset(name: name.text, macroLabels: macroNames(in: record, from: name.end))
    }

    /// The macros' names: the one place after the preset's settings begin with the numbers 1 and 2, two
    /// texts of which one or both are filled in, and the number 2. None if there is no such place or
    /// more than one.
    private static func macroNames(in record: [UInt8], from start: Int) -> [String?] {
        guard let settings = first("PrsU", in: record, from: start) else { return [] }
        var found: [[String?]] = []
        for index in settings..<record.count where record[index] == 1 {
            guard number(in: record, at: index) == 1, number(in: record, at: index + 4) == 2,
                  let one = text(in: record, at: index + 8), let two = text(in: record, at: one.end),
                  number(in: record, at: two.end) == 2, !(one.text.isEmpty && two.text.isEmpty) else { continue }
            found.append([one.text, two.text].map { $0.isEmpty ? nil : $0 })
        }
        return found.count == 1 ? found[0] : []
    }

    /// Where the bytes after a mark of four letters begin.
    private static func first(_ mark: String, in bytes: [UInt8], from start: Int) -> Int? {
        let mark = Array(mark.utf8)
        guard bytes.count - mark.count >= start else { return nil }
        return (start...bytes.count - mark.count).first { bytes[$0] == mark[0] && bytes[$0..<$0 + mark.count].elementsEqual(mark) }
            .map { $0 + mark.count }
    }

    /// A 32-bit number, lowest byte first.
    private static func number(in bytes: [UInt8], at index: Int) -> Int? {
        guard index >= 0, index <= bytes.count - 4 else { return nil }
        return (0..<4).reduce(0) { $0 | Int(bytes[index + $1]) << (8 * $1) }
    }

    /// A text with its length in front, and where it ends.
    private static func text(in bytes: [UInt8], at index: Int) -> (text: String, end: Int)? {
        guard let length = number(in: bytes, at: index), length <= longestName, index + 4 + length <= bytes.count else { return nil }
        let end = index + 4 + length
        let characters = bytes[index + 4..<end]
        guard !characters.contains(where: { $0 < 0x20 || $0 == 0x7F }), let text = String(validatingUTF8: characters.map { CChar(bitPattern: $0) } + [0]) else { return nil }
        return (text, end)
    }
}
