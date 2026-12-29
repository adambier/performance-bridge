import Foundation

// One instrument's part of the setup (`InstrumentRack` is the whole), and when to save it. No Apple code.

/// An Audio Unit, by the codes macOS knows it by: an instrument or an effect.
public struct InstrumentID: Codable, Hashable, Sendable {
    /// The Audio Unit's type, subtype, and maker, as numbers (four-character codes).
    public var type: UInt32, subtype: UInt32, manufacturer: UInt32
    /// The instrument's name (e.g., "Pigments"), for text that names it while it is not installed.
    public var name: String
    /// The maker's name.
    public var maker: String

    /// Makes an identifier.
    public init(type: UInt32, subtype: UInt32, manufacturer: UInt32, name: String, maker: String) {
        self.type = type
        self.subtype = subtype
        self.manufacturer = manufacturer
        self.name = name
        self.maker = maker
    }

    /// The codes alone say whether two are the same: an update may change a name.
    public static func == (a: InstrumentID, b: InstrumentID) -> Bool {
        a.type == b.type && a.subtype == b.subtype && a.manufacturer == b.manufacturer
    }

    /// Hashes the codes.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(type)
        hasher.combine(subtype)
        hasher.combine(manufacturer)
    }

    /// How many recently chosen instruments are kept.
    public static let recentCount = 5

    /// The recently chosen instruments once this one is chosen: the newest first, each once.
    public func addedToRecents(_ recents: [InstrumentID]) -> [InstrumentID] {
        Array(([self] + recents.filter { $0 != self }).prefix(Self.recentCount))
    }
}

/// A MIDI source, as the setup remembers it.
public struct KeyboardID: Codable, Hashable, Sendable {
    /// CoreMIDI's unique ID.
    public var uniqueID: Int32
    /// The name the system shows.
    public var name: String

    /// Makes an identifier.
    public init(uniqueID: Int32, name: String) {
        self.uniqueID = uniqueID
        self.name = name
    }
}

/// One effect of the chain after an instrument.
public struct EffectSetup: Codable, Equatable, Identifiable, Sendable {
    /// Which place in the setup this is, whatever effect is in it.
    public var id = UUID()
    /// The effect.
    public var effect: InstrumentID
    /// Whether the sound goes through it; otherwise it passes it on unchanged.
    public var isOn = true
    /// The plugin's state, as a property list, or `nil` for the state it opens with.
    public var state: Data?

    /// Makes one that is on.
    public init(effect: InstrumentID) { self.effect = effect }
}

/// An instrument, where it plays, what plays it, the plugin's state, and the effects after it.
public struct InstrumentSetup: Codable, Equatable, Identifiable, Sendable {
    /// The buffer sizes offered, in samples.
    public static let bufferSizes = [32, 64, 128, 256, 512, 1024]
    /// The most effects in a chain.
    public static let maximumEffects = 8

    /// Which place in the setup this is, whatever instrument is in it.
    public var id = UUID()
    /// Whether the user has it active, so that it is loaded with the app.
    public var isActive = true

    /// The instrument, or `nil` while none is chosen.
    public var instrument: InstrumentID?
    /// The output device's unique ID, or `nil` for the Mac's default output.
    public var outputUID: String?
    /// The output device's name, for text that names it while it is not connected.
    public var outputName: String?
    /// The first of the pair of the device's outputs to play to, from 1.
    public var firstOutput = 1
    /// The buffer size in samples: the same for every instrument (`InstrumentRack.bufferSize`).
    public var bufferSize = 64
    /// The MIDI sources the user has turned off. Every other one plays, also one connected later.
    public var excludedKeyboards: [KeyboardID] = []
    /// What it and its effects take from the MIDI clock, where the setup follows one (`TempoSettings.clockSource`).
    public var clockUse = ClockUse.tempoAndTransport
    /// The plugin's state, as a property list, or `nil` for the state it opens with.
    public var state: Data?
    /// Which of the kept sounds of this instrument the state is, so that two copies of one instrument keep theirs apart
    /// (`InstrumentSetupStore`).
    public var soundID = UUID()
    /// The effects the sound goes through, in order.
    public var effects: [EffectSetup] = [] { didSet { effectKnobs.keepEffects(Set(effects.map(\.id))) } }
    /// The effects' controls that the user has assigned to knobs: only those of effects that are here.
    public var effectKnobs = KnobAssignments() { didSet { effectKnobs.keepEffects(Set(effects.map(\.id))) } }

    /// Makes an empty setup.
    public init() {}

    /// Reads a setup. What an older version didn't write gets its default, except the first output, which
    /// every version writes: without it the file isn't a setup, and is kept aside.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? id
        isActive = try values.decodeIfPresent(Bool.self, forKey: .isActive) ?? isActive
        effects = try values.decodeIfPresent([EffectSetup].self, forKey: .effects) ?? []
        // Knobs that can't be read are no reason to lose the setup.
        effectKnobs = (try? values.decodeIfPresent(KnobAssignments.self, forKey: .effectKnobs)) ?? effectKnobs
        effectKnobs.keepEffects(Set(effects.map(\.id)))
        instrument = try values.decodeIfPresent(InstrumentID.self, forKey: .instrument)
        outputUID = try values.decodeIfPresent(String.self, forKey: .outputUID)
        outputName = try values.decodeIfPresent(String.self, forKey: .outputName)
        // Within what any device could have, since one is added to it.
        firstOutput = min(max(try values.decode(Int.self, forKey: .firstOutput), 1), 4096)
        bufferSize = try values.decodeIfPresent(Int.self, forKey: .bufferSize) ?? bufferSize
        excludedKeyboards = try values.decodeIfPresent([KeyboardID].self, forKey: .excludedKeyboards) ?? []
        // A choice of a later version that this one doesn't know is no reason to lose the setup.
        clockUse = (try? values.decodeIfPresent(ClockUse.self, forKey: .clockUse)) ?? clockUse
        state = try values.decodeIfPresent(Data.self, forKey: .state)
        soundID = try values.decodeIfPresent(UUID.self, forKey: .soundID) ?? soundID
    }

    /// Whether the user has turned off a MIDI source: by its unique ID, or by its name, since a
    /// device may get a new ID on another port.
    public func excludes(_ keyboard: KeyboardID) -> Bool {
        excludedKeyboards.contains { $0.uniqueID == keyboard.uniqueID || $0.name == keyboard.name }
    }

    /// Lets a MIDI source play the instrument, or not.
    public mutating func setPlays(_ plays: Bool, _ keyboard: KeyboardID) {
        excludedKeyboards.removeAll { $0.uniqueID == keyboard.uniqueID || $0.name == keyboard.name }
        if !plays { excludedKeyboards.append(keyboard) }
    }

    /// Chooses an instrument. Another one starts without the state of the one before.
    public mutating func choose(_ instrument: InstrumentID?) {
        if instrument != self.instrument { (state, soundID) = (nil, UUID()) }
        self.instrument = instrument
    }
}

/// When to save after a change: once nothing has changed, and no note has been played, for a while.
/// Pure; times are in seconds.
public struct SaveSchedule: Equatable, Sendable {
    /// How long there must have been no change and no note.
    public static let quietSeconds: Double = 2
    /// The longest an unsaved change waits, for an instrument that never stops reporting changes.
    public static let longestSeconds: Double = 60

    private var firstChange: Double?
    private var lastChange = 0.0

    /// A schedule with nothing to save.
    public init() {}

    /// Whether a change is waiting to be saved.
    public var isWaiting: Bool { firstChange != nil }

    /// Something changed.
    public mutating func changed(now: Double) {
        if firstChange == nil { firstChange = now }
        lastChange = now
    }

    /// Whether it is time to save; `lastPlayed` is when a note last came in, if one has.
    public func isDue(now: Double, lastPlayed: Double?) -> Bool {
        guard let firstChange else { return false }
        if now - firstChange >= Self.longestSeconds { return true }
        return now - max(lastChange, lastPlayed ?? lastChange) >= Self.quietSeconds
    }

    /// The change was saved.
    public mutating func saved() { firstChange = nil }
}
