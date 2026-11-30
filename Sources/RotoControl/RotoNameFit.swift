import Foundation

/// Shortens names to fit the Roto-Control's 12-character name fields by these steps, in order,
/// stopping at the first that makes a name fit (docs/NAME-FIT.md has the rules and the examples
/// they were chosen from):
///
/// 1. Words joined without a space ("AttackCurve") are treated as separate words but stay joined.
///    A slash is a word of its own. An underscore is read as a space (a name that fits keeps its
///    underscores).
/// 2. A pair of words is replaced by the one word that stands for both ("Coarse Tune" by "Coarse").
/// 3. Words are abbreviated, the last first. A word in capitals gets its short form in capitals.
/// 4. Spaces around a slash are closed up, then spaces before a capital or a digit, one at a
///    time from the end, never between two digits. In a preset's name a space before any word
///    is closed up too, and that word's first letter is made a capital.
/// 5. Lowercase vowels are dropped from the longest word, its last vowel first, never a word's
///    first letter.
/// 6. The longest word is shortened from its end, unless it ends in a digit.
/// 7. If the last word would still be lost, steps 5 and 6 are done again from where step 4 left
///    the name, this time letting every word but the last go down to 2 letters, short forms
///    included, but not a word in capitals ("FXA"). That is kept if it saves the last word. A last
///    word "Amount" or "Gain" is dropped instead, and the rest fitted as a name of its own.
/// 8. The end is cut off. If the cut leaves fewer than 3 letters of a word at the end, those
///    letters are dropped. So is a slash left at the end. Where only whole words are left, their
///    spaces are put back as far as they fit.
///
/// Otherwise a short form, from the list or already in the name (e.g., "Amp"), loses no letters
/// in steps 5 and 6, and no word is made shorter than 3 letters by them. "Mode" and "Out" are
/// never shortened, and the cut never falls between two digits, except in the first word.
///
/// The Bitwig extension's `NameFit` (Adam's fork, adambier/roto_control) follows the same
/// rules for one name at a time. Both are tested against `docs/name-fit-examples.tsv`.
public enum RotoNameFit {
    /// A word, in lowercase, and its short form. Most are the short forms Arturia's own parameter
    /// names use, written without a period as Arturia mostly writes them (counted over the
    /// parameter names of the instruments installed on Adam's Mac, 2026-11-14: e.g., "Vol" 16
    /// times and "Vol." never, "Freq" 1,378 times and "Freq." 4). Six more, which Arturia's names
    /// don't shorten, are from the extension's earlier list (Atk, Dec, Rel, Crv, Lnk) and from
    /// Adam (Mod for "Modern"), 2026-11-30.
    public static let abbreviations: [String: String] = [
        "volume": "Vol", "resonance": "Res", "frequency": "Freq", "amount": "Amt", "envelope": "Env",
        "oscillator": "Osc", "modulation": "Mod", "feedback": "FB", "distortion": "Dist", "velocity": "Velo",
        "keyboard": "Kbd", "waveform": "Wave", "compressor": "Comp", "threshold": "Thresh", "sensitivity": "Sens",
        "brightness": "Bright", "octave": "Oct", "sequencer": "Seq", "arpeggiator": "Arp", "amplitude": "Amp",
        "amplifier": "Amp", "harmonic": "Harm", "harmonics": "Harm", "trigger": "Trig", "polyphony": "Poly",
        "portamento": "Porta", "semitone": "Semi", "position": "Pos", "sustain": "Sus", "vibrato": "Vib",
        "unison": "Uni", "reverb": "Rev", "cutoff": "Cut", "parameter": "Param", "filter": "Filt",
        "input": "In", "output": "Out", "low": "Lo", "high": "Hi",
        "attack": "Atk", "decay": "Dec", "release": "Rel", "curve": "Crv", "link": "Lnk", "modern": "Mod",
    ]

    /// Two words, in lowercase, and the one word that stands for both (Adam, 2026-11-30: "Coarse"
    /// implies tune; "Program Change" can be shortened to "PC").
    public static let phraseAbbreviations: [(words: [String], short: String)] = [
        (["coarse", "tune"], "Coarse"), (["fine", "tune"], "Fine"),
        (["tune", "coarse"], "Coarse"), (["tune", "fine"], "Fine"),
        (["program", "change"], "PC"),
    ]

    /// Words, in lowercase, that are never shortened (Adam, 2026-11-30): "Mode" would become
    /// "Mod", the short form of "Modern" and "Modulation"; "Out" would become "Ot", which "is not
    /// recognizable".
    public static let wholeWords: Set<String> = ["mode", "out"]

    /// Last words, in lowercase, that are dropped, rather than the words before them shortened
    /// further, when a name doesn't fit otherwise (Adam, 2026-11-30: "amount is generally fine to
    /// drop").
    public static let droppableLastWords: Set<String> = ["amount", "amt", "gain"]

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

    /// The fewest letters a word keeps when vowels or letters are dropped, or when a cut leaves
    /// part of it at the end (Adam, 2026-11-30).
    public static let shortestWord = 3

    /// The fewest letters a word before the last keeps in step 7, to save the last word (Adam,
    /// 2026-11-30: in "Layer B Filter Env Attack", "the Atk is the most important part").
    public static let shortestWordBeforeTheLast = 2

    /// A preset's name, fitted to `length` characters. Like `fit`, with two differences: the
    /// words for kinds of sound have short forms too, and the word abbreviated first is the one
    /// that saves most, wherever it stands, since a preset's name has no fixed order (Adam,
    /// 2026-11-15). Cut at 12 characters, 1,072 of those 36,454 names looked like another of the
    /// same instrument's (1,781 like another of any instrument's); fitted this way, 14 (46).
    /// A space before a word in lowercase is closed up too, with the word's first letter made a
    /// capital ("CityOfDemons", not "City ofDemns"), so that the words stay apart (Adam,
    /// 2026-11-29). That changed 552 of the names and left 44 looking like another's. (These
    /// counts are from before the rules of 2026-11-30.)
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
    /// than one name gets one short form in all of them, the shortest any of them needed in steps
    /// 5 and 6, except in a name that needs step 7's shorter forms.
    public static func fit(_ names: [String], to lengths: [Int]) -> [String] {
        var shared: [String: String] = [:]
        var fitted: [String] = []
        // When fitting shortens a word, the fitting starts again with that word in its short
        // form, and repeats until nothing changes (four times at most). That lets the spaces
        // around the word be closed up.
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

    /// One word of a name as it is being shortened.
    private struct Word {
        var text: String
        /// What the word was in the name.
        var original: String
        /// Whether a space stands before it.
        var spaced: Bool
        /// Whether a space stood before it in the name.
        var spacedInName: Bool
        /// A short form: it loses no letters when vowels are dropped or words are trimmed, except
        /// in step 7.
        var fixed = false
        /// Never shortened, not even in step 7 or by the cut.
        var whole = false
    }

    /// The words of a name, with joined words ("AttackCurve") and slashes taken apart and
    /// underscores read as spaces.
    private static func words(of name: String) -> [Word] {
        var words: [Word] = []
        for spaced in name.split(whereSeparator: { $0 == " " || $0 == "_" }) {
            var part = ""
            var first = true
            func add() {
                guard !part.isEmpty else { return }
                words.append(Word(text: part, original: part, spaced: first, spacedInName: first))
                part = ""
                first = false
            }
            for character in spaced {
                if character == "/" || part == "/" || (part.last?.isLowercase == true && character.isUppercase) { add() }
                part.append(character)
            }
            add()
        }
        return words
    }

    private static func text(_ words: [Word]) -> String {
        var result = ""
        for (index, word) in words.enumerated() {
            if index > 0 && word.spaced { result += " " }
            result += word.text
        }
        return result
    }

    /// Whether a word is written in capitals ("MODERN", not "Modern" or "A1").
    private static func isCapitals(_ word: String) -> Bool {
        word.filter(\.isLetter).count > 1 && !word.contains { $0.isLowercase }
    }

    /// The short form, in capitals if the word is in capitals.
    private static func shortForm(_ short: String, for word: String) -> String {
        isCapitals(word) ? short.uppercased() : short
    }

    /// One name, shortened only as much as it needs, using a page's shared short forms first.
    /// Each word it shortens goes into `found`, keeping the shorter of two forms.
    private static func fitOne(_ name: String, to length: Int, shared: [String: String],
                               found: inout [String: String], table: [String: String] = abbreviations,
                               mostSavedFirst: Bool = false, joinsAnyWord: Bool = false) -> String {
        // A name that fits is left as it is, but for spaces at its ends and runs of spaces.
        let plain = name.split(separator: " ").joined(separator: " ")
        guard plain.count > length else { return plain }
        var words = words(of: name)
        guard !words.isEmpty else { return "" }
        // A short form from the list is final: it loses no letters afterward (Adam, 2026-11-15).
        // So is a short form already in the name (Adam, 2026-11-30).
        let shortForms = Set(table.values.map { $0.lowercased() })
        for index in words.indices {
            let key = words[index].text.lowercased()
            words[index].fixed = shortForms.contains(key) || wholeWords.contains(key)
        }
        var index = 0
        while index + 1 < words.count {
            let pair = [words[index].text.lowercased(), words[index + 1].text.lowercased()]
            if let phrase = phraseAbbreviations.first(where: { $0.words == pair }) {
                words[index].text = shortForm(phrase.short, for: words[index].text)
                words[index].original += " " + words[index + 1].original
                words[index].fixed = true
                words.remove(at: index + 1)
            }
            index += 1
        }
        // The last word first; or the word whose short form saves most, of equals the last.
        var order = Array(words.indices.reversed())
        if mostSavedFirst {
            func saved(_ index: Int) -> Int { table[words[index].text.lowercased()].map { words[index].text.count - $0.count } ?? 0 }
            order = order.enumerated().sorted { saved($0.element) != saved($1.element) ? saved($0.element) > saved($1.element) : $0.offset < $1.offset }
                .map(\.element)
        }
        for index in order {
            // Closing up the spaces may be enough without another short form.
            guard text(words).count > length else { break }
            if mostSavedFirst {
                var trial = words
                if closeSpaces(&trial, to: length, joinsAnyWord: joinsAnyWord) { break }
            }
            let key = words[index].text.lowercased()
            if !words[index].fixed, let short = table[key] {
                words[index].text = shortForm(short, for: words[index].text)
                words[index].fixed = true
            } else if !words[index].fixed, let short = shared[key] {
                words[index].text = short
            }
        }
        for index in words.indices where wholeWords.contains(words[index].text.lowercased()) {
            words[index].whole = true
        }
        let result = squeeze(&words, to: length, joinsAnyWord: joinsAnyWord)
        for word in words where word.text != word.original {
            let key = word.original.lowercased()
            if let known = found[key], known.count <= word.text.count { continue }
            found[key] = word.text
        }
        return result
    }

    /// Closes up spaces around a slash, then before capitals and digits (or, with `joinsAnyWord`,
    /// before any word), one at a time from the end, until the words fit. Returns whether they fit.
    private static func closeSpaces(_ words: inout [Word], to length: Int, joinsAnyWord: Bool) -> Bool {
        if text(words).count <= length { return true }
        for index in words.indices.reversed() where words[index].text == "/" {
            words[index].spaced = false
            if index + 1 < words.count { words[index + 1].spaced = false }
            if text(words).count <= length { return true }
        }
        for index in stride(from: words.count - 1, to: 0, by: -1) where words[index].spaced {
            guard let first = words[index].text.first, let last = words[index - 1].text.last,
                  first.isUppercase || first.isNumber || (joinsAnyWord && first.isLetter),
                  last.isLetter || last.isNumber, !(first.isNumber && last.isNumber) else { continue }
            if first.isLowercase { words[index].text = first.uppercased() + words[index].text.dropFirst() }
            words[index].spaced = false
            if text(words).count <= length { return true }
        }
        return false
    }

    /// Steps 4 to 8: closes up spaces, drops vowels, shortens the longest word, and, if the last
    /// word would be lost, drops it if it is "Amount" or "Gain" or else tries again letting the
    /// words before it go shorter; cuts only if that is not enough.
    private static func squeeze(_ words: inout [Word], to length: Int, joinsAnyWord: Bool) -> String {
        let unclosed = words
        if closeSpaces(&words, to: length, joinsAnyWord: joinsAnyWord) { return text(words) }
        let start = words
        shorten(&words, to: length, savingTheLast: false)
        let first = cut(words, to: length, joinsAnyWord: joinsAnyWord)
        guard !first.keptAll, let last = start.last else { return first.text }
        // "Amount" or "Gain" at the end is dropped, and the rest fitted as a name of its own (Adam,
        // 2026-11-30: "amount is generally fine to drop").
        if droppableLastWords.contains(last.original.lowercased()) && unclosed.count > 1 {
            words = Array(unclosed.dropLast())
            return squeeze(&words, to: length, joinsAnyWord: joinsAnyWord)
        }
        var again = start
        shorten(&again, to: length, savingTheLast: true)
        // The words keep their forms from steps 5 and 6, so that a page doesn't share the shorter
        // forms of step 7 (review, 2026-11-30).
        return text(again).count <= length ? text(again) : first.text
    }

    /// Steps 5 and 6, or step 7 with `savingTheLast`: drops vowels, then shortens the longest word
    /// from its end, until the words fit or no word can lose more.
    private static func shorten(_ words: inout [Word], to length: Int, savingTheLast: Bool) {
        let last = words.count - 1
        // A word in capitals ("FXA", "LFO") keeps 3 letters in step 7 too, or "FXA" and "FXB" would
        // both be "FX" (Adam, 2026-11-30).
        func shortest(_ index: Int) -> Int {
            let capitals = !words[index].text.contains { $0.isLowercase }
            return savingTheLast && index != last && !capitals ? shortestWordBeforeTheLast : shortestWord
        }
        func mayShorten(_ index: Int) -> Bool {
            !words[index].whole && (!words[index].fixed || (savingTheLast && index != last))
                && words[index].text.count > shortest(index)
        }
        let vowels: Set<Character> = ["a", "e", "i", "o", "u"]
        while text(words).count > length {
            // The longest word that still has a vowel to give; of equals, the last.
            var best: (word: Int, at: String.Index)?
            for index in words.indices where mayShorten(index) {
                let word = words[index].text
                guard let at = word.indices.dropFirst().last(where: { vowels.contains(word[$0]) }) else { continue }
                if best == nil || word.count >= words[best!.word].text.count { best = (index, at) }
            }
            guard let drop = best else { break }
            words[drop.word].text.remove(at: drop.at)
        }
        while text(words).count > length {
            // The longest word that may be shortened and doesn't end in a digit; of equals, the
            // last. Shortening "FX10" would make it "FX1" (Adam, 2026-11-30).
            var longest: Int?
            for index in words.indices where mayShorten(index) && words[index].text.last?.isNumber != true {
                if longest == nil || words[index].text.count >= words[longest!].text.count { longest = index }
            }
            guard let trim = longest else { break }
            words[trim].text.removeLast()
        }
    }

    /// Step 8: the words cut at `length`, without a part of a word shorter than `shortestWord` at
    /// the end. Where only whole words are left, their spaces are put back as far as they fit.
    /// `keptAll` is whether every word was kept whole.
    private static func cut(_ words: [Word], to length: Int, joinsAnyWord: Bool) -> (text: String, keptAll: Bool) {
        if text(words).count <= length { return (text(words), true) }
        var result = ""
        var kept = 0
        for (index, word) in words.enumerated() {
            let space = index > 0 && word.spaced ? " " : ""
            if result.count + space.count + word.text.count <= length {
                result += space + word.text
                kept += 1
                continue
            }
            let room = length - result.count - space.count
            let part = word.text.prefix(max(room, 0))
            // Never a part of "Mode" or "Out", and never a cut between two digits ("FX10" to "FX1"),
            // unless it is the first word: then there would be nothing.
            let inNumber = part.last?.isNumber == true && word.text.dropFirst(part.count).first?.isNumber == true
            if room > 0 && room >= min(shortestWord, word.text.count) && ((!word.whole && !inNumber) || kept == 0) {
                return (result + space + part, false)
            }
            break
        }
        // A slash left at the end without the word after it is dropped too.
        while kept > 0 && words[kept - 1].text == "/" { kept -= 1 }
        guard kept > 0 else { return ("", false) }
        var whole = Array(words.prefix(kept))
        // As they stand, the kept words fit: that is the result if their spaces can't be put back.
        let asTheyStand = text(whole)
        for index in whole.indices { whole[index].spaced = whole[index].spacedInName }
        return (closeSpaces(&whole, to: length, joinsAnyWord: joinsAnyWord) ? text(whole) : asTheyStand, false)
    }
}
