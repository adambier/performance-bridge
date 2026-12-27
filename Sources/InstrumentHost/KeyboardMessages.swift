import Foundation

// What reaches the instrument from MIDI keyboards. No Apple code.

/// Which MIDI sources may play the instrument, and what of their MIDI does.
public enum KeyboardMessages {
    /// Whether a source is one the user can choose. The Roto-Control's ports never are, nor the port
    /// the app itself publishes (`ownPortName`).
    public static func isOffered(_ name: String, ownPortName: String?) -> Bool {
        if name.range(of: "Roto-Control", options: .caseInsensitive) != nil { return false }
        return ownPortName.map { name.caseInsensitiveCompare($0) != .orderedSame } ?? true
    }

    /// Calls `body` with each channel message in a run of CoreMIDI's words (Universal MIDI Packets
    /// that carry MIDI 1.0): its bytes and how many of them count. Clock and SysEx are left out.
    /// Takes no memory, since it runs on CoreMIDI's thread.
    @inline(__always)
    public static func forEach(in words: UnsafeBufferPointer<UInt32>, _ body: (_ bytes: (UInt8, UInt8, UInt8), _ count: Int) -> Void) {
        var index = 0
        while index < words.count {
            let word = words[index], type = word >> 28
            // How many words a message has, by its type.
            switch type {
            case 0...2, 6, 7: index += 1
            case 3, 4, 8...10: index += 2
            case 11, 12: index += 3
            default: index += 4
            }
            guard type == 2 else { continue }
            let bytes = (UInt8(truncatingIfNeeded: word >> 16), UInt8(truncatingIfNeeded: word >> 8), UInt8(truncatingIfNeeded: word))
            let kind = bytes.0 >> 4
            guard (0x8...0xE).contains(kind) else { continue }
            body(bytes, kind == 0xC || kind == 0xD ? 2 : 3)
        }
    }
}
