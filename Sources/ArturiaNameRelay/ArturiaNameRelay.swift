import Foundation
#if canImport(RotoControl)
import RotoControl
#endif
#if canImport(ArturiaControl)
import ArturiaControl
#endif

// Names for a Roto-Control from an Arturia plugin's own KeyLab connection, while a DAW's
// extension has the Roto-Control (docs/PLUGIN-MODE-PLAN.md, section 10, item 10). The parts
// were each observed to work in docs/ARTURIA.md, tests 12 and 13, together in test 14, and with
// the fixes that followed in test 15. A prototype for sbdev. Not affiliated with or endorsed by
// Arturia, Melbourne Instruments, or Bitwig.

/// What the name relay wants sent, after one call.
public struct ArturiaNameRelayOutput: Equatable, Sendable {
    /// Complete Roto-Control messages for the device, to send after the host's own.
    public var toDevice: [[UInt8]] = []
    /// Control changes for the port the plugin's DAW listens to (the asking).
    public var toInstrument: [[UInt8]] = []
    /// Lines for a log.
    public var notes: [String] = []

    /// Makes an output.
    public init(toDevice: [[UInt8]] = [], toInstrument: [[UInt8]] = [], notes: [String] = []) {
        self.toDevice = toDevice
        self.toInstrument = toInstrument
        self.notes = notes
    }

    mutating func add(_ other: ArturiaNameRelayOutput) {
        toDevice += other.toDevice
        toInstrument += other.toInstrument
        notes += other.notes
    }
}

/// A preset whose file the caller is to read for names (`ArturiaNameRelay.presetToRead`): the
/// instrument, and the preset's name and type as the instrument sent them.
public struct ArturiaNameRelayPreset: Equatable, Sendable {
    public var instrument: String
    public var name: String
    public var kind: String

    /// Makes a preset's description.
    public init(instrument: String, name: String, kind: String) {
        self.instrument = instrument
        self.name = name
        self.kind = kind
    }
}

/// Follows two streams: what an Arturia plugin sends a KeyLab mk3 (the preset's name, each
/// knob's value, and a control's name after a control change), and what a DAW's Roto-Control
/// extension sends the device (its plugins, the one selected, and its eight macro
/// parameters). Where the selected plugin is the one on the KeyLab connection, it puts the
/// plugin's own names into the extension's messages and sends the preset's name as the
/// track's.
///
/// It is pure: no I/O and no clock. The caller passes the plugin's bytes on to a real keyboard
/// itself, sends what the relay returns, and calls `tick` a few times a second.
///
/// For other Arturia plugins it renames the host's parameters by their names, on any page:
/// "Macro 1" to "Macro 4" of five instruments whose factory presets all have the same labels or
/// none, with those labels, and, for Pigments on the KeyLab connection, its macros and its effect slots'
/// "Dry/Wet" and "Bypass" with the labels and effects in the loaded preset's file, which the
/// caller reads (`presetToRead`, `setPresetFile`). At another preset, the last one's names stay
/// until the new file is read (at most `staleNamesSeconds`). These names follow the preset as
/// saved: an effect swapped or a label changed in the plugin's window is not seen until another
/// preset loads.
///
/// Limits, all from what has been seen and not more:
/// - The plugin's own names only for Analog Lab V, and only on the extension's first page, whose
///   eight parameters were in
///   the keyboard's order in docs/ROTO-CONTROL.md, tests 18 and 19. A remote-controls page the
///   user has changed would get wrong names.
/// - It cannot tell two copies of the plugin apart: the names come from the copy on the KeyLab
///   connection, whichever copy the DAW has selected.
/// - Asking sends a knob's 7-bit value back through the DAW, which moves the parameter to that
///   step (docs/ARTURIA.md, section 4).
/// - The plugin's own mark for a changed preset is not used, since the asking sets it (seen
///   within 50 ms of the first question, three times; it has also been observed to come with
///   no question, about 0.1 s after a first preset clicked: docs/ARTURIA.md, test 15). The relay
///   keeps its own, for changes the user makes (Adam, 2026-11-15).
/// - A Multi's screen (`04 11`) is not read, so a Multi loaded leaves the preset before as the
///   loaded one. No Multi has been loaded through the relay.
/// - When the names stop (another plugin, another page, PLUGIN mode left), the MENU line keeps
///   the preset's name until the host sends its own.
/// - A preset loaded again with fewer than `burstItems` values is not seen as loaded again: a
///   change the user made stays marked.
public struct ArturiaNameRelay: Sendable {
    /// The KeyLab profile the plugin talks to; the mk3's.
    public let profile: ArturiaKeyLabProfile
    /// Whether to ask the plugin for names it has not sent, by sending a knob's value again.
    public var asksForNames = true
    /// Whether to send the preset's name as the current track's name.
    public var showsPreset = true
    /// Whether the caller has published a KeyLab port for the plugin. Without one, nothing is said
    /// of a plugin that has not connected to it.
    public var hasKeyLabPort = true
    /// Whether the device is in PLUGIN mode. Set by the caller; nothing is sent to the device,
    /// and nothing is asked, while it is false.
    public var isInPluginMode = false

    /// How a host's plugin name has to begin for the names to be put in.
    public static let pluginNamePrefix = "Analog Lab"
    /// The instruments whose macros, "Macro 1" to "Macro 4" (or "Macro1" to "Macro4") to a host,
    /// are named alike in every preset, by the start of the host's name for the plugin. Their
    /// factory presets' labels are `standardMacroLabels` or empty (read 2026-11-30), and Memory V's
    /// window has been observed to show those four for a preset whose labels are empty.
    public static let fixedLabelInstruments = ["Jup-8000 V", "Memory V", "Pure LoFi", "SEM V3", "Synthx V"]
    /// The labels of `fixedLabelInstruments`' macros.
    public static let standardMacroLabels = ["Brightness", "Timbre", "Time", "Movement"]
    /// The instruments whose preset files are read for names: those whose files' meaning has
    /// been checked against the instrument (docs/ARTURIA.md, section 4).
    public static let presetFileInstruments: Set<String> = ["Pigments"]
    /// How long after the plugin's last value or preset message the asking starts. A load's
    /// values and its preset screen came within 35 ms of each other (docs/ARTURIA.md, test 15).
    public static let askDelaySeconds: TimeInterval = 0.3
    /// How long an answer is waited for before the next knob is asked: longer than the slowest
    /// answer seen, 437 ms (test 15), so that a late answer is not taken for the next knob's.
    public static let askTimeoutSeconds: TimeInterval = 0.6
    /// How long after an answer the next knob is asked. The answer's copies come within 70 ms, and
    /// a question sent about 70 ms after the last of them got no answer; one sent 90 ms or more
    /// after got one (docs/ARTURIA.md, test 15). 0.1 s left three of eight unanswered.
    public static let askGapSeconds: TimeInterval = 0.2
    /// How long after a control change from the keyboard the asking waits.
    public static let keyboardQuietSeconds: TimeInterval = 1

    // MARK: From the plugin

    /// Whether the plugin has connected on the KeyLab port.
    public private(set) var isConnected = false
    /// Whether the connected plugin is Analog Lab V, by the id in its messages.
    public private(set) var isAnalogLab = false
    /// The connected plugin's instrument, by the number in its preset screen
    /// (`ArturiaMk3Message.instrumentsByPicture`); `nil` for Analog Lab V, whose number is its
    /// preset's instrument's, and until a preset screen has come.
    public private(set) var instrument: String?
    /// Names for the host's parameters from the loaded preset's file, by the host's name for
    /// each as the device may get it: whole, cut to 12 characters, or fitted to them.
    private var fileNames: [String: String] = [:]
    /// The preset whose file the caller has read.
    private var readPreset: ArturiaNameRelayPreset?
    /// When another preset loaded while `fileNames` held the last one's names: they stay until
    /// the new file has been read, or for `staleNamesSeconds`, so that the device does not show
    /// the host's names in between.
    private var fileNamesStaleSince: TimeInterval?
    /// How long a loaded preset's names wait for its file before the host's names come back.
    public static let staleNamesSeconds: TimeInterval = 1
    /// The name of the preset the plugin has loaded. Not one only scrolled to: the plugin sends
    /// a preset screen for each preset the keyboard's encoder passes, and loads none of them
    /// until the encoder is pressed (seen 2026-11-15). A load is known by `03 0F` and the values
    /// after it, and named by the preset screen after them: a burst of `burstItems` values
    /// (seen 2026-11-29), or fewer values and another preset's screen within `markScreenSeconds`
    /// (Pigments, 2026-11-30). Neither `03 0F` nor the values alone is a load: the plugin sends
    /// `03 0F` with no values after the asking marks a preset as changed, and it once sent the
    /// values alone while the encoder scrolled.
    public private(set) var presetName: String?
    private var presetKind: String?
    /// A preset scrolled to and not loaded.
    private var browsed: (name: String, kind: String)?
    /// Whether the user has changed the loaded preset: a knob turned on the Roto-Control or the
    /// keyboard, or a value the plugin reports that the relay did not send.
    public private(set) var isChangedByUser = false
    /// Whether the loaded preset's screen has come since the plugin connected or loaded it.
    /// Until then its values are not trusted: it has been observed to report 0 for every knob
    /// before the real values, and the preset screen after both (docs/ARTURIA.md, test 13).
    private var hasPresetSinceConnect = false
    /// The items reported in the burst of values now arriving, and when it began.
    private var burst: (items: Set<Int>, since: TimeInterval)?
    /// When the plugin last reported a value of a preset it has just loaded, while the preset
    /// screen that names it has not come.
    private var loading: TimeInterval?
    /// When the burst of the last load began: the rest of that burst is not another load.
    private var loadedBurst: TimeInterval?
    /// When the plugin last sent `03 0F`, seen just before a load's values (and also after the
    /// asking marks a preset as changed).
    private var lastLoadMark: TimeInterval?
    /// The `03 0F` of the last load, which no other screen is taken for a load by.
    private var usedLoadMark: TimeInterval?
    /// The items reported since the last `03 0F`.
    private var markItems: Set<Int> = []
    private var values: [Int: Int] = [:]
    /// The items whose values have been reported since the plugin connected or the preset changed.
    private var fresh: Set<Int> = []
    private var names: [Int: String] = [:]
    private var lastReport: TimeInterval?
    private var assembler = ArturiaSysExAssembler()
    private var lastScreen: (screen: ArturiaMk3Message, time: TimeInterval)?

    // MARK: From the host and the device

    /// One of the host's eight macro parameters, as it last described it.
    private struct Slot: Sendable, Equatable {
        var index: [UInt8]
        var hash: [UInt8]
        var name: String
    }

    private var pluginNames: [Int: String] = [:]
    /// Whether the host has sent a plugin count and not yet the first plugin's details.
    private var isPluginListPending = false
    private var selectedPlugin: Int?
    private var macroPage = 0
    private var slots = [Slot?](repeating: nil, count: 8)
    /// The name the device last got for each slot.
    private var shown = [String?](repeating: nil, count: 8)
    private var lastTrackName: String?
    private var warnedOfSelection: Int?
    /// Since when the host has had the plugin selected with none connected.
    private var unconnectedSince: TimeInterval?
    /// How long that lasts before it is said: the plugin connects a second or two after the
    /// host selects it.
    public static let unconnectedWarningSeconds: TimeInterval = 4

    // MARK: Asking

    /// The control changes lately sent to the plugin, by the asking or by a relayed keyboard,
    /// newest last. The mk3's control screen does not say which control it is about, so it is
    /// taken for the newest of these with its value.
    private var recentChanges: [(controller: Int, value: Int, time: TimeInterval)] = []
    private var asked: Set<Int> = []
    /// Knobs asked about and not answered in time, to be asked once more after the others. The
    /// first answer after the plugin was added once took 437 ms (docs/ARTURIA.md, test 15).
    private var unanswered: Set<Int> = []
    /// Knobs asked about a second time, which are not asked a third.
    private var retried: Set<Int> = []
    private var asking: (item: Int, since: TimeInterval)?
    private var nextAsk: TimeInterval = 0
    private var lastKeyboardChange: TimeInterval?
    private var keyboardParser = RotoMIDIParser()

    /// Makes a relay for a plugin talking to `profile`.
    public init(profile: ArturiaKeyLabProfile = .keyLabMk3) {
        self.profile = profile
    }

    /// The name the plugin has sent for an item, for the preset shown.
    public func name(forItem item: Int) -> String? { names[item] }
    /// The value the plugin last reported for an item.
    public func value(forItem item: Int) -> Int? { values[item] }
    /// The host's name for the selected plugin, if it has selected one.
    public var selectedPluginName: String? { selectedPlugin.flatMap { pluginNames[$0] } }

    /// Whether the host's selected plugin is taken for the one on the KeyLab connection, on the
    /// page whose order is known.
    public var isActive: Bool {
        isInPluginMode && isConnected && isAnalogLab && macroPage == 0
            && (selectedPluginName?.hasPrefix(Self.pluginNamePrefix) ?? false)
    }

    /// The item of the plugin behind a slot of the host's first page: the keyboard's order.
    private func item(forSlot slot: Int) -> Int? { (0..<8).contains(slot) ? slot : nil }

    /// The names to show for the eight slots: the plugin's where it has sent one, or a name for
    /// the host's (`hostRenames`), fitted to the device's 12 characters as a set; otherwise the
    /// host's, untouched.
    private var wantedNames: [String?] {
        let renames = isActive ? [:] : hostRenames
        let own: [String?] = (0..<8).map { slot in
            guard let known = slots[slot], !known.name.isEmpty else { return nil }
            if isActive { return item(forSlot: slot).flatMap { names[$0] } }
            return renames[known.name]
        }
        let limit = RotoSysEx.nameFieldLength - 1
        let fitted = RotoNameFit.fit(own.map { $0 ?? "" }, to: [Int](repeating: limit, count: 8))
        return (0..<8).map { slot in
            guard let known = slots[slot], !known.name.isEmpty else { return nil }
            return own[slot] == nil ? known.name : fitted[slot]
        }
    }

    /// Renames, for the device, each slot whose name is not the one wanted, and sends the
    /// preset's name when it is due.
    private mutating func refresh() -> ArturiaNameRelayOutput {
        var output = ArturiaNameRelayOutput()
        // While the names are off, the device's MENU line is the host's: the preset's name is sent
        // again when they come back on.
        if !isActive { lastTrackName = nil }
        guard isInPluginMode else { return output }
        let wanted = wantedNames
        for slot in 0..<8 {
            guard let known = slots[slot], let name = wanted[slot], shown[slot] != nil, shown[slot] != name else { continue }
            shown[slot] = name
            output.toDevice.append(RotoSysEx.frame(.plugin, 0x0F, known.index + known.hash + RotoSysEx.encodeName(name)))
            output.notes.append("knob \(slot + 1): \"\(known.name)\" shown as \"\(name)\"")
        }
        if isActive, showsPreset, let shownPreset, shownPreset != lastTrackName {
            lastTrackName = shownPreset
            output.toDevice.append(RotoOutgoing.currentTrackName(shownPreset).bytes)
            output.notes.append("preset \"\(presetName ?? "")\" sent as the track's name, \"\(shownPreset)\"")
        }
        return output
    }

    /// Names for the host's parameter names, for the plugin the host has selected: the standard
    /// labels for an instrument in `fixedLabelInstruments`, or those read from the loaded
    /// preset's file when the host's plugin is the one on the KeyLab connection.
    private var hostRenames: [String: String] {
        guard isInPluginMode, let plugin = selectedPluginName else { return [:] }
        if Self.fixedLabelInstruments.contains(where: { plugin.hasPrefix($0) }) {
            var labels: [String: String] = [:]
            for (index, label) in Self.standardMacroLabels.enumerated() {
                labels["Macro \(index + 1)"] = label
                labels["Macro\(index + 1)"] = label
            }
            return labels
        }
        if isConnected, !isAnalogLab, let instrument, plugin.hasPrefix(instrument) { return fileNames }
        return [:]
    }

    /// The loaded preset, for the caller to read its file and pass what it says to
    /// `setPresetFile`: once a preset's screen has come, for an instrument in
    /// `presetFileInstruments`, and only until its file has been read.
    public var presetToRead: ArturiaNameRelayPreset? {
        guard isConnected, !isAnalogLab, let instrument, Self.presetFileInstruments.contains(instrument),
              let name = presetName, hasPresetSinceConnect, loading == nil else { return nil }
        let preset = ArturiaNameRelayPreset(instrument: instrument, name: name, kind: presetKind ?? "")
        return preset == readPreset ? nil : preset
    }

    /// The macros' values (0–127) and the volume's as the plugin last reported them, for choosing
    /// among preset files of one name (`ArturiaPresetMatch`).
    public var presetValues: (macros: [Int?], volume: Int?) {
        func value(_ controller: Int) -> Int? { profile.item(forController: controller).flatMap { values[$0] } }
        return ([74, 71, 76, 77].map(value), value(17))
    }

    /// What the loaded preset's file says: its four macro labels, and each effect slot's number
    /// (`ArturiaEffects`), `nil` where no file was chosen. For Pigments, a label renames
    /// "Macro 1" to "Macro 4", and an effect renames its slot's "FX A1 Dry/Wet" and "FX A1 Bypass"
    /// ("A1 Delay" and "A1 Delay Bypass"; "Mix" is left out, since a knob that sets the amount of
    /// wet already implies the mix: Adam, 2026-11-30); an empty label or slot, or an effect with no known name, leaves the
    /// host's name.
    public mutating func setPresetFile(_ preset: ArturiaNameRelayPreset, macroLabels: [String?]?, effects: [Int: Int]?) -> ArturiaNameRelayOutput {
        readPreset = preset
        fileNamesStaleSince = nil
        var found: [String: String] = [:]
        if preset.instrument == "Pigments" {
            for (index, label) in (macroLabels ?? []).prefix(4).enumerated() {
                guard let label, !label.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                found["Macro \(index + 1)"] = label
            }
            for (slot, number) in effects ?? [:] where (1...ArturiaEffects.pigmentsSlots.count).contains(slot) {
                guard let effect = ArturiaEffects.pigmentsNames[number] else { continue }
                let tag = ArturiaEffects.pigmentsSlots[slot - 1]
                found["FX \(tag) Dry/Wet"] = "\(tag) \(effect)"
                found["FX \(tag) Bypass"] = "\(tag) \(effect) Bypass"
            }
        }
        fileNames = Self.receivedForms(of: found)
        return refresh()
    }

    /// A table of names by the host's names, with each host name also as the device may get it
    /// when it is longer than 12 characters: cut, as Melbourne Instruments' extension has been
    /// observed to cut names, or fitted, as Adam's changes to it fit them (`RotoNameFit`'s rules).
    static func receivedForms(of table: [String: String]) -> [String: String] {
        let limit = RotoSysEx.nameFieldLength - 1
        var forms = table
        for (name, wanted) in table where name.count > limit {
            for form in [String(name.prefix(limit)), RotoNameFit.fit(name, to: limit)] where forms[form] == nil {
                forms[form] = wanted
            }
        }
        return forms
    }

    /// The loaded preset's name as the device shows it: fitted to its 12 characters, with an
    /// asterisk after it once the user has changed the preset.
    public var shownPreset: String? {
        guard let name = presetName else { return nil }
        let limit = RotoSysEx.nameFieldLength - 1
        return isChangedByUser ? RotoNameFit.fitPreset(name, to: limit - 1) + "*" : RotoNameFit.fitPreset(name, to: limit)
    }

    /// Takes one complete message the host is sending the device and returns it as it should be
    /// sent, with whatever is to follow it.
    public mutating func fromHost(_ message: [UInt8], now: TimeInterval) -> (message: [UInt8], output: ArturiaNameRelayOutput) {
        guard let (group, command, data) = RotoSysEx.unframe(message) else {
            return (message, ArturiaNameRelayOutput())
        }
        // The host's own track name (SET CURRENT TRACK NAME, or a track selected) takes the MENU
        // line: the preset's name is sent again after it.
        if (group == 0x0A && command == 0x16) || (group == 0x0C && command == 0x04) {
            lastTrackName = nil
            return (message, refresh())
        }
        guard group == 0x0B else { return (message, ArturiaNameRelayOutput()) }
        switch command {
        case 0x02:
            if data.first == 0 {
                pluginNames = [:]
                select(plugin: nil, page: 0)
                break
            }
            // The plugins' names follow (0x05): the old ones stay until then, so that the device
            // does not show the host's names in between (seen for about 20 ms when a page was
            // added, 2026-11-30).
            isPluginListPending = true
            return (message, ArturiaNameRelayOutput())
        case 0x05 where data.count >= 10 + RotoSysEx.nameFieldLength:
            if isPluginListPending {
                pluginNames = [:]
                isPluginListPending = false
            }
            pluginNames[Int(data[0])] = RotoSysEx.decodeName(data[10..<(10 + RotoSysEx.nameFieldLength)])
        case 0x08 where data.count >= 2:
            select(plugin: Int(data[0]), page: Int(data[1]))
        case 0x0A where data.count >= 13 + RotoSysEx.nameFieldLength:
            // LEARN PARAM: index (2), hash (6), macro, center detent, steps, position (2), name.
            let index = RotoSysEx.decode14(data[0], data[1])
            guard data[8] != 0, (1...8).contains(index) else { break }
            return rename(message, data: data, slot: index - 1, nameAt: 13, mayAdd: true)
        case 0x0F where data.count >= 8 + RotoSysEx.nameFieldLength:
            // SET MAPPED CONTROL NAME: index (2), hash (6), name.
            let index = RotoSysEx.decode14(data[0], data[1])
            guard (1...8).contains(index) else { break }
            return rename(message, data: data, slot: index - 1, nameAt: 8, mayAdd: false)
        default:
            break
        }
        return (message, refresh())
    }

    private mutating func select(plugin: Int?, page: Int) {
        guard plugin != selectedPlugin || page != macroPage else { return }
        if plugin != selectedPlugin { warnedOfSelection = nil }
        selectedPlugin = plugin
        macroPage = page
        // The host describes its parameters again for the new plugin or page.
        slots = [Slot?](repeating: nil, count: 8)
        shown = [String?](repeating: nil, count: 8)
    }

    /// Notes a host's name for a slot and puts the wanted name in its place.
    private mutating func rename(_ message: [UInt8], data: [UInt8], slot: Int, nameAt: Int, mayAdd: Bool)
        -> (message: [UInt8], output: ArturiaNameRelayOutput) {
        let hash = Array(data[2..<8])
        let name = RotoSysEx.decodeName(data[nameAt..<(nameAt + RotoSysEx.nameFieldLength)])
        if let known = slots[slot], known.hash == hash {
            // The host sends LEARN PARAM once without a name before the one with it.
            if !name.isEmpty { slots[slot]?.name = name }
        } else if mayAdd {
            slots[slot] = Slot(index: Array(data[0..<2]), hash: hash, name: name)
            shown[slot] = nil
        } else {
            return (message, ArturiaNameRelayOutput())
        }
        guard !name.isEmpty, let wanted = wantedNames[slot] else { return (message, ArturiaNameRelayOutput()) }
        var output = ArturiaNameRelayOutput()
        var changed = data
        if wanted != name {
            changed.replaceSubrange(nameAt..<(nameAt + RotoSysEx.nameFieldLength), with: RotoSysEx.encodeName(wanted))
            if shown[slot] != wanted { output.notes.append("knob \(slot + 1): \"\(name)\" shown as \"\(wanted)\"") }
        }
        shown[slot] = wanted
        // A new name can change how the page's other names are fitted.
        output.add(refresh())
        guard wanted != name, let (_, command, _) = RotoSysEx.unframe(message) else { return (message, output) }
        return (RotoSysEx.frame(.plugin, command, changed), output)
    }

    /// Takes one complete message the device is sending the host.
    public mutating func fromDevice(_ message: [UInt8], now: TimeInterval) -> ArturiaNameRelayOutput {
        if let (group, command, data) = RotoSysEx.unframe(message) {
            if group == 0x0B, command == 0x10, let page = data.first {
                select(plugin: selectedPlugin, page: Int(page))
                return refresh()
            }
            return ArturiaNameRelayOutput()
        }
        // A knob the user has turned is not asked about: the plugin has not been observed to report
        // a change the host makes, so the value held for it may be old.
        if message.count == 3, message[0] == 0xB0 | RotoCC.channel, isActive {
            let controller = Int(message[1])
            let knob = (12...19).contains(controller) ? controller - 12 : (44...51).contains(controller) ? controller - 44 : nil
            if let knob, let item = item(forSlot: knob) {
                asked.insert(item)
                unanswered.remove(item)
                isChangedByUser = true
                return refresh()
            }
        }
        return ArturiaNameRelayOutput()
    }

    /// Takes the plugin's bytes from the KeyLab port.
    public mutating func fromInstrument<S: Sequence>(_ bytes: S, now: TimeInterval) -> ArturiaNameRelayOutput where S.Element == UInt8 {
        var output = ArturiaNameRelayOutput()
        for message in assembler.feed(bytes) {
            switch ArturiaMk3Message.parse(message) {
            case .connect(let on, let id)?:
                forgetPlugin()
                isConnected = on
                isAnalogLab = on && id == ArturiaMk3Message.analogLabID
                if on { lastReport = now }
            case .property(let item, 1, let reported, _)?:
                let value = min(max(reported, 0), 127)
                if let started = burst, now - started.since < Self.burstSeconds {
                    burst?.items.insert(item)
                } else {
                    burst = ([item], now)
                }
                if let (items, since) = burst, items.count >= Self.burstItems, since != loadedBurst,
                   loading != nil || !hasPresetSinceConnect
                    || (lastLoadMark.map { now - $0 < Self.loadMarkSeconds } ?? false) {
                    // Most of the knobs at once, after `03 0F` (or on connecting): the plugin has
                    // loaded a preset, or the same one again. The preset screen that follows
                    // names it.
                    if loading == nil {
                        hasPresetSinceConnect = false
                        fresh = items
                    }
                    loading = now
                } else if hasPresetSinceConnect, burst?.items == [item], let held = values[item], held != value,
                          lastLoadMark.map({ now - $0 >= Self.burstSeconds }) ?? true {
                    // One knob's value, not the one held: the user's change (the asking sends
                    // the value held). Not the first value of a load, which follows `03 0F`.
                    isChangedByUser = true
                }
                values[item] = value
                fresh.insert(item)
                markItems.insert(item)
                lastReport = now
            case .other(let bytes)? where bytes.count == 15 && Array(bytes[8..<10]) == [0x03, 0x0F]:
                lastLoadMark = now
                markItems = []
            case .preset(let name, _, let kind, let picture, _)?:
                if !isAnalogLab, let picture, let known = ArturiaMk3Message.instrumentsByPicture[picture] { instrument = known }
                if loading != nil {
                    loaded(name: name, kind: kind, now: now)
                } else if hasPresetSinceConnect, name != presetName || kind != presetKind,
                          let mark = lastLoadMark, mark != usedLoadMark, now - mark < Self.markScreenSeconds,
                          !markItems.isEmpty {
                    // Another preset's screen just after `03 0F` and some values: a load, though
                    // fewer than `burstItems` came (Pigments has been observed to send 3).
                    fresh = markItems
                    loaded(name: name, kind: kind, now: now)
                } else if !hasPresetSinceConnect, browsed == nil, presetName == nil || (presetName == name && presetKind == kind) {
                    presetName = name
                    presetKind = kind
                    hasPresetSinceConnect = true
                } else if name == presetName, kind == presetKind {
                    browsed = nil
                    hasPresetSinceConnect = true
                } else {
                    browsed = (name, kind)
                }
                lastReport = now
            case .controlScreen(let valueText, let name, let value, _)?:
                let screen = ArturiaMk3Message.controlScreen(valueText: valueText, name: name, value: value, id: 0)
                if let last = lastScreen, last.screen == screen, now - last.time < 0.25 { continue }
                lastScreen = (screen, now)
                let since = now - 1
                guard let change = recentChanges.last(where: { $0.time >= since && (value == nil || $0.value == value) }),
                      let item = profile.item(forController: change.controller) else { continue }
                if !name.isEmpty { names[item] = name }
                if asking?.item == item {
                    asking = nil
                    nextAsk = max(nextAsk, now + Self.askGapSeconds)
                }
            default:
                break
            }
            output.add(refresh())
        }
        return output
    }

    /// How many knobs' values, within how long, are taken for a preset being loaded.
    public static let burstItems = 5
    /// The window in which `burstItems` knobs' values count as a burst.
    public static let burstSeconds: TimeInterval = 0.25

    /// How long after `03 0F` a burst of values is taken for a load: in every load seen, the
    /// burst began within 37 ms (docs/ARTURIA.md, test 15).
    public static let loadMarkSeconds: TimeInterval = 0.5

    /// How long after `03 0F` another preset's screen is taken for a load when fewer than
    /// `burstItems` values (but at least one) came between them. In the logs of docs/ARTURIA.md,
    /// tests 15 and 16, every load's screen came 13 to 64 ms after the load's `03 0F`, and no
    /// screen scrolled to came within 2 s of a `03 0F`.
    public static let markScreenSeconds: TimeInterval = 0.25

    /// How long after the last value of a load its preset screen is waited for.
    public static let loadScreenSeconds: TimeInterval = 1

    /// The plugin has loaded a preset, named by the screen after its values. When it loads one
    /// by a click in its window, the screen it showed before comes first, with the message
    /// `03 0F`, and the loaded preset's screen after the values (seen 2026-11-29); when the
    /// keyboard's encoder is pressed, the screen before and after is the same.
    private mutating func loaded(name: String, kind: String, now: TimeInterval) {
        let isAnother = name != presetName || kind != presetKind
        loading = nil
        loadedBurst = burst?.since
        usedLoadMark = lastLoadMark
        browsed = nil
        presetName = name
        presetKind = kind
        hasPresetSinceConnect = true
        isChangedByUser = false
        if isAnother {
            if !fileNames.isEmpty { fileNamesStaleSince = now }
            names = [:]
            asked = []
            unanswered = []
            retried = []
            asking = nil
        }
    }

    private mutating func forgetPlugin() {
        isConnected = false
        isAnalogLab = false
        instrument = nil
        fileNames = [:]
        readPreset = nil
        fileNamesStaleSince = nil
        presetName = nil
        presetKind = nil
        browsed = nil
        isChangedByUser = false
        burst = nil
        loading = nil
        loadedBurst = nil
        lastLoadMark = nil
        usedLoadMark = nil
        markItems = []
        hasPresetSinceConnect = false
        values = [:]
        fresh = []
        names = [:]
        asked = []
        unanswered = []
        retried = []
        asking = nil
        lastScreen = nil
    }

    /// Takes the bytes a real keyboard sends, which the caller passes on to the plugin's port:
    /// its control changes are noted, since the plugin answers them with a control's name.
    public mutating func fromKeyboard<S: Sequence>(_ bytes: S, now: TimeInterval) where S.Element == UInt8 {
        for message in keyboardParser.feed(bytes) {
            guard case .controlChange(_, let controller, let value) = message,
                  profile.item(forController: Int(controller)) != nil else { continue }
            noteChange(controller: Int(controller), value: Int(value), now: now)
            lastKeyboardChange = now
            if hasPresetSinceConnect { isChangedByUser = true }
        }
    }

    private mutating func noteChange(controller: Int, value: Int, now: TimeInterval) {
        recentChanges.append((controller, value, now))
        if recentChanges.count > 16 { recentChanges.removeFirst(recentChanges.count - 16) }
    }

    /// Asks the plugin for the next name it has not sent, if one is due: one knob at a time,
    /// only a knob the host has described, only with a value the plugin has reported since it
    /// connected or changed its preset, and only once the preset's screen has come.
    public mutating func tick(now: TimeInterval) -> ArturiaNameRelayOutput {
        if let since = fileNamesStaleSince, now - since >= Self.staleNamesSeconds {
            // The new preset's file was not read in time: the host's names come back.
            fileNames = [:]
            fileNamesStaleSince = nil
        }
        var output = refresh()
        // Says so when the host's plugin has stayed unconnected.
        if hasKeyLabPort, isInPluginMode, !isConnected, let selected = selectedPlugin, let name = pluginNames[selected],
           name.hasPrefix(Self.pluginNamePrefix) {
            let since = unconnectedSince ?? now
            unconnectedSince = since
            if now - since >= Self.unconnectedWarningSeconds, warnedOfSelection != selected {
                warnedOfSelection = selected
                output.notes.append("\"\(name)\" is selected in the host, but no plugin has connected to the KeyLab port: "
                                    + "if it is loaded, it is on the keyboard itself; delete it and add it again")
            }
        } else {
            unconnectedSince = nil
        }
        // Values of a load with no preset screen after them: the preset is not taken to have
        // changed, since only the screen says which preset was loaded.
        if let since = loading, now - since >= Self.loadScreenSeconds {
            loading = nil
            loadedBurst = burst?.since
            hasPresetSinceConnect = presetName != nil
        }
        if let waiting = asking {
            guard now - waiting.since >= Self.askTimeoutSeconds else { return output }
            asking = nil
            if names[waiting.item] == nil, !retried.contains(waiting.item) { unanswered.insert(waiting.item) }
        }
        guard asksForNames, isActive, hasPresetSinceConnect, browsed == nil, loading == nil, now >= nextAsk,
              let report = lastReport, now - report >= Self.askDelaySeconds else { return output }
        if let turned = lastKeyboardChange, now - turned < Self.keyboardQuietSeconds { return output }
        // Each knob once, in order; then, once more, any left unanswered.
        for again in [false, true] {
            for slot in 0..<8 {
                guard let known = slots[slot], !known.name.isEmpty, let item = item(forSlot: slot),
                      names[item] == nil, again ? unanswered.contains(item) : !asked.contains(item),
                      fresh.contains(item), let value = values[item],
                      let controller = profile.controller(forItem: item),
                      let change = profile.controlChange(item: item, value: value) else { continue }
                asked.insert(item)
                if again {
                    unanswered.remove(item)
                    retried.insert(item)
                }
                asking = (item, now)
                noteChange(controller: controller, value: value, now: now)
                let note = "asking \(again ? "again " : "")for knob \(slot + 1)'s name with its value, \(value)"
                output.add(ArturiaNameRelayOutput(toInstrument: [change], notes: [note]))
                return output
            }
        }
        return output
    }
}
