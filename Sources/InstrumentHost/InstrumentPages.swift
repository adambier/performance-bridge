import Foundation
#if canImport(RotoControl)
import RotoControl
#endif

// The Roto-Control's plugin list, with every instrument the app hosts in it. No Apple code.

/// The hosted instruments as the Roto-Control's plugin list: each is a macro plugin with pages of its own
/// (`MacroPageDriver`), and the chosen one has the knobs. Holding SEL on the device shows their names, and a press chooses
/// one (docs/ROTO-CONTROL.md, section 4a).
///
/// An instrument that is still loading, or that stopped by itself, keeps its place in the list with blank knobs, so that
/// the knobs never go to another instrument unasked. With none loaded the list is empty.
///
/// Each instrument's page has a hash of its own, since the device stores what it has learned under the hash. The hashes are
/// numbered in one series, and one under which a knob was learned is never used again (`pageRound`).
///
/// Pure, like `MacroPageDriver`.
public struct InstrumentPages: Sendable {
    private struct Entry {
        let id: UUID
        var name: String
        var isLoaded = false
        var driver = MacroPageDriver()
    }

    private var entries: [Entry] = []
    /// What the device has with no instrument loaded: an empty list.
    private var none = MacroPageDriver()
    /// The chosen instrument, `nil` only with none in the list.
    public private(set) var selectedID: UUID?
    /// The instrument whose page the device has or would have in PLUGIN mode, or `nil` for the empty list.
    private var shownID: UUID?
    /// Whether the Roto-Control is in PLUGIN mode, as the owner last said.
    public private(set) var isInPluginMode = false
    /// The number to go on from in the next launch: past every one under which the device has learned a knob.
    public private(set) var pageRound = 0
    /// The lowest number no page has had in this launch.
    private var nextRound = 0

    /// Makes an empty list.
    public init() {}

    /// Whether the device is in its own learn mode.
    public var isLearning: Bool { shown.isLearning }

    /// The page the device has.
    var shown: MacroPageDriver { index(shownID).map { entries[$0].driver } ?? none }

    private func index(_ id: UUID?) -> Int? { id.flatMap { id in entries.firstIndex { $0.id == id } } }

    // MARK: From the app

    /// Takes the number kept from the last launch, before there are any instruments. One from a damaged file is cut to one that
    /// can still be counted on from.
    public mutating func setPageRound(_ round: Int) {
        guard entries.isEmpty else { return }
        pageRound = min(max(round, 0), 1_000_000_000)
        nextRound = pageRound
    }

    /// Takes the active instruments, in order, and which is chosen: where that is none of them, the one chosen before or the
    /// first. A new one is not loaded until `load`.
    public mutating func setInstruments(_ new: [(id: UUID, name: String)], selected: UUID?) -> [MacroPageMessage] {
        // Asked before the list changes: the page that learns may leave it.
        let wasLearning = isLearning
        entries = new.prefix(InstrumentRack.maximumInstruments).map { id, name in
            guard let old = index(id) else {
                var entry = Entry(id: id, name: name)
                entry.driver.setPageRound(nextRound)
                nextRound += 1
                _ = entry.driver.setInstrument(name: name, layout: KnobLayout())
                return entry
            }
            var entry = entries[old]
            if entry.name != name {
                entry.name = name
                if !entry.isLoaded { _ = entry.driver.setInstrument(name: name, layout: KnobLayout()) }
            }
            return entry
        }
        if index(selected) != nil { selectedID = selected }
        if index(selectedID) == nil { selectedID = entries.first?.id }
        return settled([], isLearning: wasLearning)
    }

    /// Chooses an instrument in the app: it gets the knobs.
    public mutating func select(_ id: UUID) -> [MacroPageMessage] {
        guard index(id) != nil else { return [] }
        selectedID = id
        return settled([])
    }

    /// Takes an instrument that has loaded (`MacroPageDriver.setInstrument`).
    public mutating func load(_ id: UUID, layout: KnobLayout) -> [MacroPageMessage] {
        guard let index = index(id) else { return [] }
        entries[index].isLoaded = true
        let name = entries[index].name
        return with(id) { $0.setInstrument(name: name, layout: layout) }
    }

    /// Takes an instrument that was closed or whose process ended: its knobs go blank.
    public mutating func unload(_ id: UUID) -> [MacroPageMessage] {
        guard let index = index(id), entries[index].isLoaded else { return [] }
        entries[index].isLoaded = false
        let name = entries[index].name
        return with(id) { $0.setInstrument(name: name, layout: KnobLayout()) }
    }

    /// See `MacroPageDriver.setLayout`.
    public mutating func setLayout(_ id: UUID, _ layout: KnobLayout, labels: [String?]) -> [MacroPageMessage] {
        with(id) { $0.setLayout(layout, labels: labels) }
    }

    /// See `MacroPageDriver.setPreset`.
    public mutating func setPreset(_ id: UUID, name: String?, labels: [String?]) -> [MacroPageMessage] {
        with(id) { $0.setPreset(name: name, labels: labels) }
    }

    /// See `MacroPageDriver.setValues`.
    public mutating func setValues(_ id: UUID, _ values: [Double], texts: [String], revision: Int = 0, now: TimeInterval) -> [MacroPageMessage] {
        with(id) { $0.setValues(values, texts: texts, revision: revision, now: now) }
    }

    /// See `MacroPageDriver.offer`. Nothing for an instrument that isn't the chosen one.
    public mutating func offer(_ id: UUID, _ control: PluginControl, name: String = "", value: Double) -> [MacroPageMessage] {
        guard id == shownID else { return [] }
        return with(id) { $0.offer(control, name: name, value: value) }
    }

    // MARK: From the Roto-Control

    /// The device entered PLUGIN mode, or said again that it is in it: lists the instruments.
    public mutating func enterPluginMode() -> [MacroPageMessage] {
        isInPluginMode = true
        return with(shownID) { $0.enterPluginMode() }
    }

    /// The device left PLUGIN mode, or the page lost it to another owner.
    public mutating func leavePluginMode() {
        isInPluginMode = false
        _ = with(shownID) { page -> [MacroPageMessage] in
            page.leavePluginMode()
            return []
        }
    }

    /// Takes one message or control of PLUGIN mode from the Roto-Control.
    public mutating func fromDevice(_ input: RotoInput, now: TimeInterval) -> MacroPageDriver.Answer {
        guard isInPluginMode else { return MacroPageDriver.Answer() }
        if case .message(.selectPlugin(let place)) = input {
            guard shownID != nil, entries.indices.contains(place) else { return MacroPageDriver.Answer() }
            selectedID = entries[place].id
            return MacroPageDriver.Answer(messages: settled([], chosenOnDevice: true), chosen: selectedID)
        }
        var answer = MacroPageDriver.Answer()
        answer.messages = with(shownID) { page in
            answer = page.fromDevice(input, now: now)
            return answer.messages
        }
        return answer
    }

    // MARK: The list

    /// Calls one page, and brings the rest up to date with what came of it.
    private mutating func with(_ id: UUID?, _ call: (inout MacroPageDriver) -> [MacroPageMessage]) -> [MacroPageMessage] {
        guard let index = index(id) else { return id == nil ? settled(call(&none)) : [] }
        let before = entries[index].driver.round
        entries[index].driver.nextRound = nextRound
        let messages = call(&entries[index].driver)
        let driver = entries[index].driver
        if driver.round != before { (nextRound, pageRound) = (max(nextRound, driver.round + 1), max(pageRound, before + 1)) }
        if driver.isSpoiled { pageRound = max(pageRound, driver.round + 1) }
        return settled(messages)
    }

    /// Gives the device to the page that should have it, and tells that page what the others are. `messages` are those already
    /// due; a new list replaces them.
    private mutating func settled(_ messages: [MacroPageMessage], isLearning wasLearning: Bool? = nil, chosenOnDevice: Bool = false) -> [MacroPageMessage] {
        let next = entries.contains(where: \.isLoaded) ? selectedID : nil
        let details = entries.enumerated().map { $1.driver.details(index: $0) }
        let place = index(next)
        var hasNewList = false
        if let place {
            let before = Array(details[..<place]), after = Array(details[(place + 1)...])
            hasNewList = entries[place].driver.before != before || entries[place].driver.after != after
            (entries[place].driver.before, entries[place].driver.after) = (before, after)
        }
        if next != shownID {
            let isLearning = wasLearning ?? isLearning
            if let old = index(shownID) { entries[old].driver.leavePluginMode() } else { none.leavePluginMode() }
            shownID = next
            guard isInPluginMode else { return [] }
            if isLearning {
                if let place { entries[place].driver.enterLearning() } else { none.enterLearning() }
                return []
            }
            guard place != nil else { return none.enterPluginMode() }
            return with(next) { chosenOnDevice ? $0.enterChosenOnDevice() : $0.enterPluginMode() }
        }
        guard let place, isInPluginMode else { return messages }
        if chosenOnDevice { return entries[place].driver.isLearning ? [] : with(next) { $0.enterChosenOnDevice() } }
        // `relist` in turn changes no other page, so this ends here.
        return hasNewList ? with(next) { $0.relist() } : messages
    }
}
