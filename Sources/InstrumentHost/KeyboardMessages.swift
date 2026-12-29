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
            let word = words[index]
            index += length(of: word)
            guard word >> 28 == 2 else { continue }
            let bytes = (UInt8(truncatingIfNeeded: word >> 16), UInt8(truncatingIfNeeded: word >> 8), UInt8(truncatingIfNeeded: word))
            let kind = bytes.0 >> 4
            guard (0x8...0xE).contains(kind) else { continue }
            body(bytes, kind == 0xC || kind == 0xD ? 2 : 3)
        }
    }

    /// How many words the message that begins with this one has, by its type.
    @inline(__always)
    static func length(of word: UInt32) -> Int {
        switch word >> 28 {
        case 0...2, 6, 7: return 1
        case 3, 4, 8...10: return 2
        case 11, 12: return 3
        default: return 4
        }
    }
}

/// The notes an instrument has been sent, so that every one of them can be let go: 16 channels of 128. It takes no
/// memory of its own, since it is written on CoreMIDI's thread.
struct SentNotes {
    private var low = NoteBits(), high = NoteBits()
    /// The channels that anything was sent on, a bit for each, and the first in any case.
    private var channels: UInt16 = 1

    private struct NoteBits {
        var channels: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
                       UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

        subscript(channel: Int) -> UInt64 {
            get { withUnsafeBytes(of: channels) { $0.bindMemory(to: UInt64.self)[channel] } }
            set { withUnsafeMutableBytes(of: &channels) { $0.bindMemory(to: UInt64.self)[channel] = newValue } }
        }
    }

    /// Notes what a channel message starts.
    mutating func sent(_ bytes: (UInt8, UInt8, UInt8)) {
        let channel = Int(bytes.0 & 0x0F)
        channels |= 1 << UInt16(channel)
        guard bytes.0 >> 4 == 9, bytes.2 > 0 else { return }
        let bit = UInt64(1) << UInt64(bytes.1 & 63)
        if bytes.1 & 0x7F < 64 { low[channel] |= bit } else { high[channel] |= bit }
    }

    /// Calls `body` with each message that silences the instrument, and forgets the notes: on every channel used the pedals up;
    /// a note off for each note sent since the last time, for a plugin that takes no other message for it; and All Notes Off
    /// and All Sound Off.
    mutating func silence(_ body: (_ bytes: (UInt8, UInt8, UInt8)) -> Void) {
        for channel in 0..<16 where channels & 1 << UInt16(channel) != 0 {
            let number = UInt8(channel)
            body((0xB0 | number, 64, 0))
            body((0xB0 | number, 66, 0))
            for note in UInt8(0)..<128 where (note < 64 ? low : high)[channel] & UInt64(1) << UInt64(note & 63) != 0 { body((0x80 | number, note, 0)) }
            body((0xB0 | number, 123, 0))
            body((0xB0 | number, 120, 0))
        }
        self = SentNotes()
    }
}
