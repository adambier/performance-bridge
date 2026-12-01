import Foundation

// The effects an Arturia instrument's preset files give by number, for naming a controller's
// knobs. Worked out from Pigments' 9,392 factory preset files and checked in Pigments' window
// for eight of the numbers (2026-11-30); the numbering is not published by Arturia. Not
// affiliated with or endorsed by Arturia.

/// Pigments' effects, by the numbers its preset files give them.
///
/// A slot's `FX<n>_ModuleType` is its effect's number divided by the number of effects the
/// saving version knew, and 0 for an empty slot. Each number has been found to mean the same
/// effect in files of every version, so only the divisor changes with the version.
public enum ArturiaEffects {
    /// Pigments' nine effect slots as its parameters name them, in the files' order: bus A,
    /// bus B, and the aux bus.
    public static let pigmentsSlots = ["A1", "A2", "A3", "B1", "B2", "B3", "AUX1", "AUX2", "AUX3"]

    /// Pigments' effects by number, with a name for each. Seen in Pigments' window: 1, 2, 6, 8,
    /// 12, 13, 15, and 19. The rest follow the order of Pigments' host parameters and the
    /// settings that change with each number in the files. 16's name is the one Memory V's
    /// window gives the effect its files store the same way (an inference from the files);
    /// Pigments' own name for it has not been seen. 3, 4, and 5 are left out: they appear almost only in files
    /// saved before version 3.2, and Pigments 7.0.1 has been observed to show a slot holding 5 as
    /// a distortion, so what Pigments calls them now is not known.
    public static let pigmentsNames: [Int: String] = [
        1: "Reverb", 2: "Param EQ", 6: "Chorus", 7: "Phaser", 8: "Delay", 9: "Filter", 10: "Stereo Pan",
        11: "Flanger", 12: "Bitcrusher", 13: "Compressor", 14: "Tape Echo", 15: "Pitch Shift Delay",
        16: "Multiband", 17: "Chorus JUN-6", 18: "Flanger BL-20", 19: "Distortion", 20: "Shimmer Reverb",
        21: "Super Unison", 22: "Vocoder", 23: "Corroder",
    ]

    /// The number of effects Pigments knew, from the first version that saved files with it
    /// (in the factory presets).
    private static let pigmentsCounts: [(from: [Int], count: Int)] = [
        ([0], 13), ([1, 90], 14), ([2, 90], 18), ([3, 2, 2], 19), ([3, 8], 21), ([5, 90], 22), ([6, 80], 23),
    ]

    /// The number of effects the Pigments version `version` knew, or `nil` if the version is not
    /// given or not read.
    public static func pigmentsEffectCount(version: String?) -> Int? {
        guard let version else { return nil }
        let parts = version.split(separator: ".").map { Int($0) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        let numbers = parts.map { $0! }
        func isAtLeast(_ from: [Int]) -> Bool {
            for index in 0..<max(numbers.count, from.count) {
                let mine = index < numbers.count ? numbers[index] : 0
                let theirs = index < from.count ? from[index] : 0
                if mine != theirs { return mine > theirs }
            }
            return true
        }
        return pigmentsCounts.last { isAtLeast($0.from) }?.count
    }

    /// Each slot's effect number in a Pigments preset file (0 for an empty slot), or `nil` if the
    /// saving version is not known or a slot's value is not a whole number of effects.
    public static func pigmentsEffects(in file: ArturiaPresetFile) -> [Int: Int]? {
        guard let count = pigmentsEffectCount(version: file.savedVersion) else { return nil }
        var numbers: [Int: Int] = [:]
        for (slot, value) in file.effectSlots where (1...pigmentsSlots.count).contains(slot) {
            let number = value * Double(count)
            guard abs(number - number.rounded()) < 0.001, (0...count).contains(Int(number.rounded())) else { return nil }
            numbers[slot] = Int(number.rounded())
        }
        return numbers
    }
}
