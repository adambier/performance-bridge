import Foundation

/// Shortens names to fit the Roto-Control's 12-character name fields, by the first of these that
/// is enough: abbreviating words, the last first; closing up spaces before a capital or a digit
/// (in a preset's name, before any word, its first letter then made a capital);
/// dropping lowercase vowels from the longest word, its last first, never a word's first letter;
/// shortening the longest word from its end; and at last cutting the end off. An abbreviated word
/// is left as it is by the later steps.
///
/// The abbreviations are the short forms Arturia's own parameter names use, without a period, as
/// most of them are written there (counted over the parameter names of the instruments installed
/// on Adam's Mac, 2026-11-14: e.g., "Vol" 16 times and "Vol." never, "Freq" 1,378 times and
/// "Freq." 4). A word Arturia never shortens (e.g., "Level", "Attack", "Delay") has none.
public enum RotoNameFit {
    /// A word, in lowercase, and its short form.
    public static let abbreviations: [String: String] = [
        "volume": "Vol", "resonance": "Res", "frequency": "Freq", "amount": "Amt", "envelope": "Env",
        "oscillator": "Osc", "modulation": "Mod", "feedback": "FB", "distortion": "Dist", "velocity": "Velo",
        "keyboard": "Kbd", "waveform": "Wave", "compressor": "Comp", "threshold": "Thresh", "sensitivity": "Sens",
        "brightness": "Bright", "octave": "Oct", "sequencer": "Seq", "arpeggiator": "Arp", "amplitude": "Amp",
        "amplifier": "Amp", "harmonic": "Harm", "harmonics": "Harm", "trigger": "Trig", "polyphony": "Poly",
        "portamento": "Porta", "semitone": "Semi", "position": "Pos", "sustain": "Sus", "vibrato": "Vib",
        "unison": "Uni", "reverb": "Rev", "cutoff": "Cut", "parameter": "Param", "filter": "Filt",
        "input": "In", "output": "Out", "low": "Lo", "high": "Hi",
    ]

    /// Short forms for the words that say what kind of sound a preset is, for `fitPreset`: ones
    /// in common use among sound designers that stand for one word only and save two letters or
    /// more. They are not Arturia's, whose preset names and type lists spell these words out
    /// (36,454 preset names on Adam's Mac, 2026-11-15). Left out because they are used for two
    /// words: "GT" (gate, guitar) and "DR" (drums, drone).
    public static let presetAbbreviations: [String: String] = [
        "lead": "Ld", "bass": "Bs", "strings": "Str", "string": "Str", "piano": "Pno", "organ": "Org",
        "brass": "Brs", "guitar": "Gtr", "sequence": "Seq", "synth": "Syn", "synthesizer": "Syn",
        "pluck": "Plk", "percussion": "Perc", "atmosphere": "Atm", "texture": "Tex", "chord": "Chd",
        "chords": "Chd", "vocal": "Vox", "vocals": "Vox", "drums": "Drm", "drum": "Drm",
        "effects": "FX", "effect": "FX", "arpeggio": "Arp", "arpeggiated": "Arp", "and": "&",
    ]

    /// A preset's name, fitted to `length` characters. Like `fit`, with two differences: the
    /// words for kinds of sound have short forms too, and the word abbreviated first is the one
    /// that saves most, wherever it stands, since a preset's name has no fixed order (Adam,
    /// 2026-11-15). Cut at 12 characters, 1,072 of those 36,454 names looked like another of the
    /// same instrument's (1,781 like another of any instrument's); fitted this way, 14 (46).
    /// A space before a word in lowercase is closed up too, with the word's first letter made a
    /// capital ("CityOfDemons", not "City ofDemns"), so that the words stay apart (Adam,
    /// 2026-11-29). That changed 552 of the names and left 44 looking like another's.
    public static func fitPreset(_ name: String, to length: Int = RotoSysEx.nameFieldLength - 1) -> String {
        var found: [String: String] = [:]
        let table = abbreviations.merging(presetAbbreviations) { _, preset in preset }
        return fitOne(name, to: max(length, 0), shared: [:], found: &found, table: table, mostSavedFirst: true,
                      joinsAnyWord: true)
    }

    /// One name, fitted to `length` characters.
    public static func fit(_ name: String, to length: Int = RotoSysEx.nameFieldLength - 1) -> String {
        fit([name], to: [length])[0]
    }

    /// The names of one page, each fitted to its length. A name that fits is left whole, even
    /// where a word in it is shortened in another name (Adam, 2026-11-15). A word shortened in more
    /// than one name gets one short form in all of them: the shortest any of them needed.
    public static func fit(_ names: [String], to lengths: [Int]) -> [String] {
        var shared: [String: String] = [:]
        var fitted: [String] = []
        // A few passes settle the shared short forms.
        for _ in 0..<4 {
            var found: [String: String] = [:]
            fitted = zip(names, lengths).map { name, length in
                fitOne(name, to: max(length, 0), shared: shared, found: &found)
            }
            if found == shared { break }
            shared = found
        }
        return fitted
    }

    /// One name, shortened only as much as it needs, using a page's shared short forms first.
    /// Each word it shortens goes into `found`, keeping the shorter of two forms.
    private static func fitOne(_ name: String, to length: Int, shared: [String: String],
                               found: inout [String: String], table: [String: String] = abbreviations,
                               mostSavedFirst: Bool = false, joinsAnyWord: Bool = false) -> String {
        let original = name.split(separator: " ").map(String.init)
        guard !original.isEmpty, joined(original).count > length else { return joined(original) }
        var words = original
        // An abbreviation from the list is final: it loses no letters afterward (Adam, 2026-11-15).
        var fixed = [Bool](repeating: false, count: words.count)
        // The last word first; or the word whose short form saves most, of equals the last.
        var order = Array(words.indices.reversed())
        if mostSavedFirst {
            func saved(_ index: Int) -> Int { table[words[index].lowercased()].map { words[index].count - $0.count } ?? 0 }
            order = order.enumerated().sorted { saved($0.element) != saved($1.element) ? saved($0.element) > saved($1.element) : $0.offset < $1.offset }
                .map(\.element)
        }
        for index in order {
            // Closing up the spaces may be enough without another short form.
            guard joined(words).count > length, !(mostSavedFirst && squeezed(words, to: length, joinsAnyWord: joinsAnyWord)) else { break }
            let key = words[index].lowercased()
            if let short = table[key] {
                words[index] = short
                fixed[index] = true
            } else if let short = shared[key] {
                words[index] = short
            }
        }
        let text = squeeze(&words, fixed: fixed, to: length, joinsAnyWord: joinsAnyWord)
        for (before, after) in zip(original, words) where before != after {
            let key = before.lowercased()
            if let known = found[key], known.count <= after.count { continue }
            found[key] = after
        }
        return text
    }

    private static func joined(_ words: [String]) -> String { words.joined(separator: " ") }

    /// Whether closing up the spaces before capitals and digits (or, with `joinsAnyWord`, before
    /// any word) would make the words fit.
    private static func squeezed(_ words: [String], to length: Int, joinsAnyWord: Bool = false) -> Bool {
        var count = words.first?.count ?? 0
        for index in words.indices.dropFirst() {
            let closes = (words[index].first.map { $0.isUppercase || $0.isNumber || (joinsAnyWord && $0.isLetter) } ?? false)
                && (words[index - 1].last.map { $0.isLetter || $0.isNumber } ?? false)
            count += words[index].count + (closes ? 0 : 1)
        }
        return count <= length
    }

    /// Closes up spaces, then drops vowels, then shortens the longest word from its end, leaving
    /// `fixed` words as they are, and cuts only if that is not enough. `words` keeps what was dropped.
    /// With `joinsAnyWord`, a word in lowercase is joined too, and its first letter made a capital.
    private static func squeeze(_ words: inout [String], fixed: [Bool], to length: Int, joinsAnyWord: Bool = false) -> String {
        guard !words.isEmpty else { return "" }
        // Whether a space stands before each word after the first.
        var spaces = [Bool](repeating: true, count: words.count)
        func text() -> String {
            var result = words[0]
            for index in 1..<words.count { result += (spaces[index] ? " " : "") + words[index] }
            return result
        }
        if text().count <= length { return text() }
        for index in stride(from: words.count - 1, to: 0, by: -1) {
            guard let first = words[index].first, first.isUppercase || first.isNumber || (joinsAnyWord && first.isLetter),
                  let last = words[index - 1].last, last.isLetter || last.isNumber else { continue }
            if first.isLowercase { words[index] = first.uppercased() + words[index].dropFirst() }
            spaces[index] = false
            if text().count <= length { return text() }
        }
        let vowels: Set<Character> = ["a", "e", "i", "o", "u"]
        while text().count > length {
            // The longest word that still has a vowel to give; of equals, the last.
            var best: (word: Int, at: String.Index)?
            for index in words.indices where !fixed[index] {
                let word = words[index]
                guard let at = word.indices.dropFirst().last(where: { vowels.contains(word[$0]) }) else { continue }
                if best == nil || word.count >= words[best!.word].count { best = (index, at) }
            }
            guard let drop = best else { break }
            words[drop.word].remove(at: drop.at)
        }
        while text().count > length {
            // The longest word that is not an abbreviation; of equals, the last.
            var longest: Int?
            for index in words.indices where !fixed[index] && words[index].count > 1 {
                if longest == nil || words[index].count >= words[longest!].count { longest = index }
            }
            guard let trim = longest else { break }
            words[trim].removeLast()
        }
        return String(text().prefix(length))
    }
}
