import Foundation

// The setup: every instrument the app hosts, with the tempo and the buffer size, and its file. No Apple code.

/// Every instrument, in the order in which the Roto-Control lists them, and what they share.
public struct InstrumentRack: Codable, Equatable, Sendable {
    /// The most instruments: one page of the Roto-Control's plugin list.
    public static let maximumInstruments = 8

    /// The instruments.
    public private(set) var instruments: [InstrumentSetup] = []
    /// The chosen instrument, which has the Roto-Control's knobs and which Settings shows; `nil` only with none there.
    public private(set) var selectedID: UUID?
    /// The buffer size in samples. One for all, since it is the output device's.
    public var bufferSize = 64 { didSet { for index in instruments.indices { instruments[index].bufferSize = bufferSize } } }
    /// The tempo of all instruments and effects.
    public var tempo = TempoSettings()
    /// The settings of the instrument removed last, for the next one to be added to an empty list.
    private var last = InstrumentSetup()

    /// Makes an empty setup.
    public init() {}

    /// Takes the setup of a version with one instrument.
    init(migrating old: InstrumentSetup) {
        var old = old
        old.soundID = KeptSound.oldID
        bufferSize = old.bufferSize
        guard old.instrument != nil else {
            last = old
            return
        }
        instruments = [old]
        selectedID = old.id
    }

    /// Reads a setup. What an older version didn't write gets its default, except the instruments, without which the
    /// file isn't a setup.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        var seen = Set<UUID>()
        instruments = try values.decode([InstrumentSetup].self, forKey: .instruments).filter { $0.instrument != nil && seen.insert($0.id).inserted }
        selectedID = try values.decodeIfPresent(UUID.self, forKey: .selectedID)
        bufferSize = try values.decodeIfPresent(Int.self, forKey: .bufferSize) ?? bufferSize
        tempo = try values.decodeIfPresent(TempoSettings.self, forKey: .tempo) ?? tempo
        last = try values.decodeIfPresent(InstrumentSetup.self, forKey: .last) ?? last
        // `didSet` isn't called here.
        for index in instruments.indices { instruments[index].bufferSize = bufferSize }
        if self[selectedID] == nil { selectedID = instruments.first?.id }
    }

    /// An instrument by its place, or `nil` if there is none.
    public subscript(id: UUID?) -> InstrumentSetup? { instruments.first { $0.id == id } }

    /// The chosen instrument.
    public var selected: InstrumentSetup? { self[selectedID] }

    /// What each instrument is called: its name, with a number after it from the second of the same name on.
    public var names: [UUID: String] {
        var count: [String: Int] = [:], names: [UUID: String] = [:]
        for item in instruments {
            let name = item.instrument?.name ?? "Instrument"
            count[name, default: 0] += 1
            names[item.id] = count[name] == 1 ? name : "\(name) \(count[name] ?? 1)"
        }
        return names
    }

    /// Whether another can be added.
    public var hasRoom: Bool { instruments.count < Self.maximumInstruments }

    /// Chooses an instrument.
    public mutating func select(_ id: UUID) { if self[id] != nil { selectedID = id } }

    /// Changes one instrument's settings.
    public mutating func change(_ id: UUID, _ edit: (inout InstrumentSetup) throws -> Void) rethrows {
        guard let index = instruments.firstIndex(where: { $0.id == id }) else { return }
        defer { (instruments[index].id, instruments[index].bufferSize) = (id, bufferSize) }
        try edit(&instruments[index])
    }

    /// Adds an instrument at the end and chooses it: on the device and with the keyboards of the last one, and on the next
    /// pair of outputs that no other instrument plays to. `sound` is the one to open with, or `nil`. `channels` is how many outputs a device has, by its unique ID
    /// (`nil` for the Mac's default output). Where every pair is taken, it shares the last one's. Returns `nil` with no room.
    @discardableResult
    public mutating func add(_ instrument: InstrumentID, sound: KeptSound?, channels: (String?) -> Int?) -> UUID? {
        guard hasRoom else { return nil }
        let model = instruments.last ?? last
        var new = InstrumentSetup()
        (new.instrument, new.state, new.bufferSize) = (instrument, sound?.state, bufferSize)
        if let sound { new.soundID = sound.id }
        (new.outputUID, new.outputName, new.firstOutput) = (model.outputUID, model.outputName, model.firstOutput)
        new.excludedKeyboards = model.excludedKeyboards
        let taken = Set(instruments.filter { $0.outputUID == new.outputUID }.map(\.firstOutput))
        if taken.contains(new.firstOutput), let count = channels(new.outputUID) {
            let pairs = AudioOutputDevice.pairs(of: count)
            new.firstOutput = pairs.first { $0 > new.firstOutput && !taken.contains($0) } ?? pairs.first { !taken.contains($0) } ?? new.firstOutput
        }
        instruments.append(new)
        selectedID = new.id
        return new.id
    }

    /// The sounds of an instrument that are in use in this setup.
    public func soundIDs(of instrument: InstrumentID) -> Set<UUID> { Set(instruments.filter { $0.instrument == instrument }.map(\.soundID)) }

    /// Removes an instrument. If it was the chosen one, the next takes its place, or the one before at the end.
    public mutating func remove(_ id: UUID) {
        guard let index = instruments.firstIndex(where: { $0.id == id }) else { return }
        last = instruments.remove(at: index)
        (last.state, last.effects) = (nil, [])
        if selectedID == id { selectedID = instruments.isEmpty ? nil : instruments[min(index, instruments.count - 1)].id }
    }

    /// Moves instruments to another place in the order, as a list in the app does.
    public mutating func move(from places: IndexSet, to place: Int) {
        let moved = places.filter(instruments.indices.contains).map { instruments[$0] }
        let before = instruments[..<min(max(place, 0), instruments.count)].filter { item in !moved.contains { $0.id == item.id } }.count
        instruments.removeAll { item in moved.contains { $0.id == item.id } }
        instruments.insert(contentsOf: moved, at: before)
    }
}

/// A sound that was kept for an instrument that isn't in use.
public struct KeptSound: Equatable, Sendable {
    /// Which of the instrument's sounds it is (`InstrumentSetup.soundID`).
    public var id: UUID
    /// The plugin's state.
    public var state: Data
    /// The sound of a version that kept one for each instrument.
    static let oldID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
}

/// The setup's file, the mark beside it that says a setup is being loaded, and the states of the instruments
/// not in use.
///
/// Versions with one instrument kept it in a file of its own (`oldFile`). It is read where there is no `file` yet, and
/// never changed, so that such a version still opens as it was.
public struct InstrumentSetupStore: Sendable {
    /// The folder both are in.
    public let folder: URL

    /// A store in `folder`, which is made when something is first written.
    public init(folder: URL) {
        self.folder = folder
    }

    /// The setup's file.
    public var file: URL { folder.appendingPathComponent("Instruments.plist") }
    /// Where a file that could not be read is kept.
    public var unreadableFile: URL { folder.appendingPathComponent("Instruments (unreadable).plist") }
    /// The file of a version with one instrument.
    public var oldFile: URL { folder.appendingPathComponent("Instrument Setup.plist") }
    private var loadingMark: URL { folder.appendingPathComponent("Instrument Setup Loading") }

    /// The saved setup, or `nil` if there is none. A file that can't be read is moved to
    /// `unreadableFile`, so that the next save doesn't replace it, and the error is thrown.
    public func load() throws -> InstrumentRack? {
        guard FileManager.default.fileExists(atPath: file.path) else { return try loadOld() }
        do {
            return try PropertyListDecoder().decode(InstrumentRack.self, from: Data(contentsOf: file))
        } catch {
            try? FileManager.default.removeItem(at: unreadableFile)
            try? FileManager.default.moveItem(at: file, to: unreadableFile)
            throw error
        }
    }

    /// The one instrument of an earlier version, as a setup. The error is thrown if its file can't be read. It stays
    /// where it is, since this version saves to another.
    private func loadOld() throws -> InstrumentRack? {
        // Not where this version has had a file already: the old setup would come back in its place without a word.
        guard FileManager.default.fileExists(atPath: oldFile.path), !FileManager.default.fileExists(atPath: unreadableFile.path) else { return nil }
        return InstrumentRack(migrating: try PropertyListDecoder().decode(InstrumentSetup.self, from: Data(contentsOf: oldFile)))
    }

    /// Saves the setup, replacing the one before in one step.
    public func save(_ rack: InstrumentRack) throws {
        try makeFolder()
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(rack).write(to: file, options: .atomic)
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

    // MARK: Each instrument's last sounds

    /// The folder with the sounds of the instruments not in use, one file for each.
    public var statesFolder: URL { folder.appendingPathComponent("Instrument States", isDirectory: true) }

    /// The start of the names of an instrument's files: its codes, since an update may change its name.
    private func codes(of instrument: InstrumentID) -> String {
        [instrument.type, instrument.subtype, instrument.manufacturer].map { String($0, radix: 16) }.joined(separator: "-")
    }

    /// The file for one of an instrument's sounds. The one of a version that kept one for each instrument has no number.
    public func stateFile(of instrument: InstrumentID, sound: UUID) -> URL {
        statesFolder.appendingPathComponent(codes(of: instrument) + (sound == KeptSound.oldID ? "" : "-" + sound.uuidString) + ".plist")
    }

    /// Puts another instrument in the place of the setup's, with the sound kept last that isn't in `use`
    /// (`InstrumentRack.soundIDs(of:)`). The sound of the one before is kept first. If that fails, nothing changes, and the error is
    /// thrown.
    public func choose(_ instrument: InstrumentID?, in setup: inout InstrumentSetup, inUse: Set<UUID> = []) throws {
        guard instrument != setup.instrument else { return setup.choose(instrument) }
        try keepState(of: setup)
        setup.choose(instrument)
        if let sound = instrument.flatMap({ keptSound(of: $0, inUse: inUse) }) { (setup.state, setup.soundID) = (sound.state, sound.id) }
    }

    /// Writes an instrument's sound to its file, for the next time the instrument is chosen: before another takes its place, or
    /// before it is removed.
    public func keepState(of setup: InstrumentSetup) throws {
        guard let instrument = setup.instrument, let state = setup.state else { return }
        try FileManager.default.createDirectory(at: statesFolder, withIntermediateDirectories: true)
        try state.write(to: stateFile(of: instrument, sound: setup.soundID), options: .atomic)
    }

    /// The sound kept last for an instrument, among those not in use, if any.
    public func keptSound(of instrument: InstrumentID, inUse: Set<UUID> = []) -> KeptSound? {
        let codes = codes(of: instrument)
        let files = (try? FileManager.default.contentsOfDirectory(at: statesFolder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let sounds = files.compactMap { file -> (id: UUID, file: URL, date: Date)? in
            guard file.pathExtension == "plist" else { return nil }
            let name = file.deletingPathExtension().lastPathComponent
            guard let id = name == codes ? KeptSound.oldID : name.hasPrefix(codes + "-") ? UUID(uuidString: String(name.dropFirst(codes.count + 1))) : nil,
                  !inUse.contains(id) else { return nil }
            return (id, file, (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast)
        }
        for sound in sounds.sorted(by: { $0.date > $1.date }) {
            if let state = try? Data(contentsOf: sound.file) { return KeptSound(id: sound.id, state: state) }
        }
        return nil
    }

    /// Where `discardState` puts one of an instrument's sounds.
    public func discardedStateFile(of instrument: InstrumentID, sound: UUID) -> URL {
        stateFile(of: instrument, sound: sound).deletingPathExtension().appendingPathExtension("discarded.plist")
    }

    /// Takes the sound from the setup's instrument, which then opens as it does the first time. The sound is kept in
    /// `discardedStateFile(of:sound:)`, so that a click by mistake loses nothing. The app doesn't read it back. If it can't be kept,
    /// nothing changes, and the error is thrown.
    public func discardState(in setup: inout InstrumentSetup) throws {
        if let instrument = setup.instrument {
            if let state = setup.state {
                try FileManager.default.createDirectory(at: statesFolder, withIntermediateDirectories: true)
                let file = discardedStateFile(of: instrument, sound: setup.soundID)
                // Never in place of another.
                let isThere = FileManager.default.fileExists(atPath: file.path)
                try state.write(to: isThere ? discardedStateFile(of: instrument, sound: UUID()) : file, options: .atomic)
            }
            try? FileManager.default.removeItem(at: stateFile(of: instrument, sound: setup.soundID))
        }
        (setup.state, setup.soundID) = (nil, UUID())
    }

    private func makeFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
}
