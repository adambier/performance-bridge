import Foundation

// The one setup the app keeps for its instrument, its file, and when to save it. No Apple code.

/// An instrument Audio Unit, by the codes macOS knows it by.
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

/// The instrument, where it plays, what plays it, and the plugin's state.
public struct InstrumentSetup: Codable, Equatable, Sendable {
    /// The buffer sizes offered, in samples.
    public static let bufferSizes = [32, 64, 128, 256, 512, 1024]

    /// The instrument, or `nil` while none is chosen.
    public var instrument: InstrumentID?
    /// The output device's unique ID, or `nil` for the Mac's default output.
    public var outputUID: String?
    /// The output device's name, for text that names it while it is not connected.
    public var outputName: String?
    /// The first of the pair of the device's outputs to play to, from 1.
    public var firstOutput = 1
    /// The buffer size in samples.
    public var bufferSize = 64
    /// The MIDI sources the user has turned off. Every other one plays, also one connected later.
    public var excludedKeyboards: [KeyboardID] = []
    /// The plugin's state, as a property list, or `nil` for the state it opens with.
    public var state: Data?

    /// Makes an empty setup.
    public init() {}

    /// Reads a setup. What an older version didn't write gets its default, except the first output, which
    /// every version writes: without it the file isn't a setup, and is kept aside.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        instrument = try values.decodeIfPresent(InstrumentID.self, forKey: .instrument)
        outputUID = try values.decodeIfPresent(String.self, forKey: .outputUID)
        outputName = try values.decodeIfPresent(String.self, forKey: .outputName)
        // Within what any device could have, since one is added to it.
        firstOutput = min(max(try values.decode(Int.self, forKey: .firstOutput), 1), 4096)
        bufferSize = try values.decodeIfPresent(Int.self, forKey: .bufferSize) ?? bufferSize
        excludedKeyboards = try values.decodeIfPresent([KeyboardID].self, forKey: .excludedKeyboards) ?? []
        state = try values.decodeIfPresent(Data.self, forKey: .state)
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
        if instrument != self.instrument { state = nil }
        self.instrument = instrument
    }
}

/// The setup's file, the mark beside it that says a setup is being loaded, and the states of the instruments
/// not in use.
public struct InstrumentSetupStore: Sendable {
    /// The folder both are in.
    public let folder: URL

    /// A store in `folder`, which is made when something is first written.
    public init(folder: URL) {
        self.folder = folder
    }

    /// The setup's file.
    public var file: URL { folder.appendingPathComponent("Instrument Setup.plist") }
    /// Where a file that could not be read is kept.
    public var unreadableFile: URL { folder.appendingPathComponent("Instrument Setup (unreadable).plist") }
    private var loadingMark: URL { folder.appendingPathComponent("Instrument Setup Loading") }

    /// The saved setup, or `nil` if there is none. A file that can't be read is moved to
    /// `unreadableFile`, so that the next save doesn't replace it, and the error is thrown.
    public func load() throws -> InstrumentSetup? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        do {
            return try PropertyListDecoder().decode(InstrumentSetup.self, from: Data(contentsOf: file))
        } catch {
            try? FileManager.default.removeItem(at: unreadableFile)
            try? FileManager.default.moveItem(at: file, to: unreadableFile)
            throw error
        }
    }

    /// Saves the setup, replacing the one before in one step.
    public func save(_ setup: InstrumentSetup) throws {
        try makeFolder()
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(setup).write(to: file, options: .atomic)
    }

    /// Whether the app ended while a setup was loading.
    public var endedWhileLoading: Bool { FileManager.default.fileExists(atPath: loadingMark.path) }

    /// Marks a setup as being loaded.
    public func beginLoading() throws {
        try makeFolder()
        try Data().write(to: loadingMark)
    }

    /// Takes the mark away: the setup has loaded, or has failed to with the app still running.
    public func endLoading() {
        try? FileManager.default.removeItem(at: loadingMark)
    }

    // MARK: Each instrument's last state

    /// The folder with each instrument's last state, one file for each.
    public var statesFolder: URL { folder.appendingPathComponent("Instrument States", isDirectory: true) }

    /// The file for an instrument's last state, named by its codes, since an update may change its name.
    public func stateFile(of instrument: InstrumentID) -> URL {
        let name = [instrument.type, instrument.subtype, instrument.manufacturer].map { String($0, radix: 16) }.joined(separator: "-")
        return statesFolder.appendingPathComponent(name + ".plist")
    }

    /// Chooses an instrument, which gets the state it had when another was last chosen. The state of the one
    /// before is then written to its file. If that fails, the instrument stays chosen, the setup no longer holds the
    /// state of the one before, and the error is thrown.
    public func choose(_ instrument: InstrumentID?, in setup: inout InstrumentSetup) throws {
        guard instrument != setup.instrument else { return setup.choose(instrument) }
        let before = setup
        setup.choose(instrument)
        setup.state = instrument.flatMap { try? Data(contentsOf: stateFile(of: $0)) }
        guard let old = before.instrument, let state = before.state else { return }
        try FileManager.default.createDirectory(at: statesFolder, withIntermediateDirectories: true)
        try state.write(to: stateFile(of: old), options: .atomic)
    }

    /// Where `discardState` puts an instrument's state, in place of one put there before.
    public func discardedStateFile(of instrument: InstrumentID) -> URL {
        stateFile(of: instrument).deletingPathExtension().appendingPathExtension("discarded.plist")
    }

    /// Takes the state from the setup's instrument, which then opens as it does the first time. The state is kept in
    /// `discardedStateFile(of:)`, so that a click by mistake loses nothing. The app doesn't read it back.
    public func discardState(in setup: inout InstrumentSetup) {
        if let instrument = setup.instrument {
            if let state = setup.state {
                try? FileManager.default.createDirectory(at: statesFolder, withIntermediateDirectories: true)
                try? state.write(to: discardedStateFile(of: instrument), options: .atomic)
            }
            try? FileManager.default.removeItem(at: stateFile(of: instrument))
        }
        setup.state = nil
    }

    private func makeFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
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
