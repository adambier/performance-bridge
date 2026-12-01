import Foundation

// Readers for three kinds of file Arturia's instruments install or keep, so that a controller can
// show a control's name before the control is moved. Read-only, and pure: each takes a file's
// contents. docs/ARTURIA.md, section 4, has what was read and how far it has been checked
// (Pigments only, 2026-11-14); the formats are not published. Not affiliated with or endorsed by
// Arturia.

/// A search for a byte pattern, for the readers below.
enum ArturiaBytes {
    /// The index of the first occurrence of `pattern` in `bytes` at or after `start`, or `nil`.
    static func firstIndex(of pattern: [UInt8], in bytes: [UInt8], from start: Int = 0) -> Int? {
        guard !pattern.isEmpty, bytes.count >= pattern.count, start >= 0 else { return nil }
        let first = pattern[0]
        var index = start
        let last = bytes.count - pattern.count
        while index <= last {
            if bytes[index] == first {
                var matched = true
                var offset = 1
                while offset < pattern.count {
                    if bytes[index + offset] != pattern[offset] { matched = false; break }
                    offset += 1
                }
                if matched { return index }
            }
            index += 1
        }
        return nil
    }

    /// The ASCII token (up to the next space or the end) starting at `index`, and the index after
    /// the space that ends it.
    static func token(in bytes: [UInt8], at index: Int) -> (text: String, next: Int)? {
        guard index < bytes.count else { return nil }
        var end = index
        while end < bytes.count, bytes[end] != 0x20, bytes[end] != 0x0A { end += 1 }
        guard end > index else { return nil }
        return (String(decoding: bytes[index..<end], as: UTF8.self), min(end + 1, bytes.count))
    }
}

/// What a controller needs from one of an instrument's preset files: the preset's name, its type,
/// and the labels and values it gives the four macros.
///
/// The files are a text serialization in which a string is its length, a space, and its bytes,
/// and a parameter is its name as such a string followed by its value (read in Pigments' and nine
/// other instruments' factory presets; not published by Arturia). A macro's label is the string
/// named `Macro1_Name` (to 4), which some instruments pad with 0 bytes; CZ V's files name it
/// `Macro1Name` and DX7 V's `Macro 1 Name` (read 2026-11-30).
public struct ArturiaPresetFile: Equatable, Sendable {
    /// The preset's name.
    public var name: String
    /// The preset's subtype (e.g., "Evolving Keys"), or its type where it has no subtype, or "".
    /// An instrument has been observed to send this as the third field of its text.
    public var kind: String
    /// The four macros' labels; `nil` where the file has none.
    public var macroLabels: [String?]
    /// The four macros' values, 0–1, where the file has parameters named `Macro1` to `Macro4`
    /// (Pigments' files do).
    public var macroValues: [Double?]
    /// The parameter `MasterVolume`, 0–1, if the file has it.
    public var masterVolume: Double?
    /// The value of each effect slot's `FX<n>_ModuleType`, by slot (from 1), where the file has
    /// one: the slot's effect as a fraction of the number of effects the saving version knew, 0
    /// for an empty slot (`ArturiaEffects`).
    public var effectSlots: [Int: Double]
    /// The version of the instrument that saved the file (e.g., "7.0.1.6772"), if found: the
    /// string after a 9- or 10-digit number near the file's start (read in every factory preset
    /// of ten instruments, 2026-11-30).
    public var savedVersion: String?

    /// The most effect slots read: Pure SUB's files have 12 (read 2026-11-30).
    public static let maxEffectSlots = 12

    /// Makes a preset description.
    public init(name: String, kind: String, macroLabels: [String?], macroValues: [Double?] = [nil, nil, nil, nil],
                masterVolume: Double? = nil, effectSlots: [Int: Double] = [:], savedVersion: String? = nil) {
        self.name = name
        self.kind = kind
        self.macroLabels = macroLabels
        self.macroValues = macroValues
        self.masterVolume = masterVolume
        self.effectSlots = effectSlots
        self.savedVersion = savedVersion
    }

    /// Reads a preset file's bytes. `nil` if they don't begin as these files do.
    public init?(bytes: [UInt8]) {
        let header = Array("22 serialization::archive ".utf8)
        guard bytes.count > header.count, Array(bytes[0..<header.count]) == header else { return nil }
        // Five numbers, then the name as a string.
        var index = header.count
        for _ in 0..<5 {
            guard let token = ArturiaBytes.token(in: bytes, at: index) else { return nil }
            index = token.next
        }
        guard let name = Self.string(in: bytes, at: index) else { return nil }
        self.name = name
        kind = Self.string(named: "Subtype", in: bytes) ?? Self.string(named: "Type", in: bytes) ?? ""
        macroLabels = (1...4).map { number in
            ["Macro\(number)_Name", "Macro\(number)Name", "Macro \(number) Name"].lazy
                .compactMap { Self.string(named: $0, in: bytes) }.first
        }
        macroValues = (1...4).map { Self.number(named: "Macro\($0)", in: bytes) }
        masterVolume = Self.number(named: "MasterVolume", in: bytes)
        var slots: [Int: Double] = [:]
        for slot in 1...Self.maxEffectSlots {
            if let value = Self.number(named: "FX\(slot)_ModuleType", in: bytes) { slots[slot] = value }
        }
        effectSlots = slots
        savedVersion = Self.version(in: bytes)
    }

    /// The saving version: in the files read, the preset's description is followed by a 9- or
    /// 10-digit number (a time, by its size) and then the version as a string.
    private static func version(in bytes: [UInt8]) -> String? {
        let words = String(decoding: bytes.prefix(6000), as: UTF8.self).split(separator: " ", omittingEmptySubsequences: false)
        func isNumber(_ word: Substring) -> Bool { !word.isEmpty && word.allSatisfy { $0.isASCII && $0.isNumber } }
        guard words.count >= 3 else { return nil }
        for index in 0..<(words.count - 2) {
            let stamp = words[index], length = words[index + 1], version = words[index + 2]
            guard (9...10).contains(stamp.count), isNumber(stamp), isNumber(length), Int(length) == version.count else { continue }
            let parts = version.split(separator: ".", omittingEmptySubsequences: false)
            if (3...4).contains(parts.count), parts.allSatisfy(isNumber) { return String(version) }
        }
        return nil
    }

    /// The string at `index`: a length, a space, and that many bytes, cut at the first 0 byte.
    private static func string(in bytes: [UInt8], at index: Int) -> String? {
        guard let length = ArturiaBytes.token(in: bytes, at: index), let count = Int(length.text), count >= 0,
              count <= bytes.count - length.next else { return nil }
        let raw = bytes[length.next..<(length.next + count)]
        return String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// Where the value of the first parameter or property named `key` starts.
    private static func value(named key: String, in bytes: [UInt8]) -> Int? {
        let pattern = Array(" \(key.utf8.count) \(key) ".utf8)
        return ArturiaBytes.firstIndex(of: pattern, in: bytes).map { $0 + pattern.count }
    }

    private static func string(named key: String, in bytes: [UInt8]) -> String? {
        value(named: key, in: bytes).flatMap { string(in: bytes, at: $0) }
    }

    private static func number(named key: String, in bytes: [UInt8]) -> Double? {
        value(named: key, in: bytes).flatMap { ArturiaBytes.token(in: bytes, at: $0) }.flatMap { Double($0.text) }
    }
}

/// Choosing, among preset files, the one an instrument has loaded, from what the instrument sends
/// a controller: the preset's name (cut to 15 characters; seen), its type, and its values.
///
/// Of Pigments' 9,392 factory presets (read 2026-11-14), the name as sent is shared by presets
/// with different macro labels for 387; the name and type for 85; and the name, type, and values
/// for 2. Where the choice stays open between different labels, there is no answer.
public enum ArturiaPresetMatch {
    /// The longest preset name an instrument sends in its text (seen: 15 characters after the
    /// asterisk, of names up to 27 long).
    public static let sentNameLength = 15

    /// Whether a preset named `name` would be sent as `sent`. With `isWhole`, `sent` is the
    /// whole name (the mk3's format sends names uncut; seen to 27 characters).
    public static func name(_ name: String, matchesSent sent: String, isWhole: Bool = false) -> Bool {
        name == sent || (!isWhole && sent.count >= sentNameLength && name.hasPrefix(sent))
    }

    /// The four macro labels of the preset among `candidates` that the instrument has loaded, or
    /// `nil` if none matches `name` or the matches that remain differ in their labels.
    ///
    /// - Parameters:
    ///   - name: the preset's name as sent, without its asterisk.
    ///   - kind: the text's third field (the preset's subtype or type), or "".
    ///   - macroValues: the four macros' values as the instrument reported them (0–127), `nil`
    ///     where unknown.
    ///   - volume: the master volume as reported (0–127), or `nil`.
    ///   - nameIsWhole: whether `name` is the preset's whole name, not cut to 15 characters.
    public static func macroLabels(among candidates: [ArturiaPresetFile], name: String, kind: String,
                                   macroValues: [Int?] = [nil, nil, nil, nil], volume: Int? = nil,
                                   nameIsWhole: Bool = false) -> [String?]? {
        choice(among: candidates, name: name, kind: kind, macroValues: macroValues, volume: volume,
               nameIsWhole: nameIsWhole, by: \.macroLabels)
    }

    /// What the loaded preset's file says by `key` (e.g., its effects), chosen as `macroLabels`
    /// chooses the labels: `nil` if no file matches or the matches that remain differ by `key`.
    public static func choice<Key: Equatable>(among candidates: [ArturiaPresetFile], name: String, kind: String,
                                              macroValues: [Int?] = [nil, nil, nil, nil], volume: Int? = nil,
                                              nameIsWhole: Bool = false, by key: (ArturiaPresetFile) -> Key) -> Key? {
        var matches = candidates.filter { Self.name($0.name, matchesSent: name, isWhole: nameIsWhole) }
        guard !matches.isEmpty else { return nil }
        if let found = agreed(matches, by: key) { return found }
        if !kind.isEmpty {
            let ofKind = matches.filter { $0.kind == kind }
            if !ofKind.isEmpty { matches = ofKind }
            if let found = agreed(matches, by: key) { return found }
        }
        guard macroValues.contains(where: { $0 != nil }) || volume != nil else { return nil }
        // A reported value has been observed to differ by 1 from the file's value × 127, rounded.
        func near(_ stored: Double?, _ reported: Int?, _ tolerance: Double) -> Bool {
            guard let reported else { return true }
            guard let stored else { return false }
            return abs(stored * 127 - Double(reported)) <= tolerance
        }
        matches = matches.filter { preset in
            zip(preset.macroValues, macroValues).allSatisfy { near($0, $1, 1.5) } && near(preset.masterVolume, volume, 2.5)
        }
        return agreed(matches, by: key)
    }

    /// What all of `presets` share by `key`, or `nil` if there are none or they differ.
    private static func agreed<Key: Equatable>(_ presets: [ArturiaPresetFile], by key: (ArturiaPresetFile) -> Key) -> Key? {
        guard let first = presets.first.map(key), presets.allSatisfy({ key($0) == first }) else { return nil }
        return first
    }
}

/// An instrument's factory MIDI assignments and parameter names, for naming the controls of a
/// controller profile before they are moved.
public enum ArturiaParameterFiles {
    /// The control changes a MIDI configuration assigns, by control change number, each with its
    /// parameter number: read from the contents of an instrument's `plugin.prefmidi.xml`, for
    /// the configuration named `configuration` ("KeyLab" is the one the KeyLab profiles use).
    /// Assignments the user makes by MIDI learn are not in this file.
    public static func assignments(inMIDIConfigurations xml: String, configuration: String = "KeyLab") -> [Int: Int] {
        guard let start = xml.range(of: "<midiconfig name=\"\(configuration)\">") else { return [:] }
        let rest = xml[start.upperBound...]
        let body = rest.range(of: "</midiconfig>").map { rest[..<$0.lowerBound] } ?? rest
        var result: [Int: Int] = [:]
        for element in body.components(separatedBy: "<assignment ").dropFirst() {
            let tag = element.prefix { $0 != ">" }
            guard let controller = attribute("controller", in: tag).flatMap({ Int($0) }),
                  let parameter = attribute("paramid", in: tag).flatMap({ Int($0) }) else { continue }
            result[controller] = parameter
        }
        return result
    }

    /// The display names of an instrument's parameters, in order: read from the first `vst`
    /// section of the contents of its `Reference_ParamNames.xml`. That a parameter's number in
    /// the MIDI configurations is its position here, from 0, is an inference: it gives the names
    /// Pigments sent for five control changes (docs/ARTURIA.md, test 7), and has not been checked
    /// for another instrument.
    public static func displayNames(inParameterNames xml: String) -> [String] {
        guard let start = xml.range(of: "<vst>") else { return [] }
        let rest = xml[start.upperBound...]
        let body = rest.range(of: "</vst>").map { rest[..<$0.lowerBound] } ?? rest
        return body.components(separatedBy: "<param ").dropFirst().map { element in
            attribute("display_name", in: element.prefix { $0 != ">" }) ?? ""
        }
    }

    /// Each assigned control change's parameter name, from the two files' contents.
    public static func names(midiConfigurations: String, parameterNames: String, configuration: String = "KeyLab") -> [Int: String] {
        let names = displayNames(inParameterNames: parameterNames)
        var result: [Int: String] = [:]
        for (controller, parameter) in assignments(inMIDIConfigurations: midiConfigurations, configuration: configuration)
        where parameter >= 0 && parameter < names.count && !names[parameter].isEmpty {
            result[controller] = names[parameter]
        }
        return result
    }

    /// The value of `name="…"` in an XML tag's text.
    private static func attribute(_ name: String, in tag: Substring) -> String? {
        guard let start = tag.range(of: " \(name)=\"") ?? tag.range(of: "\(name)=\"") else { return nil }
        let rest = tag[start.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }
}
