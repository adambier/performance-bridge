// The instruments the app hosts itself: the link between InstrumentHost's players, their saved setup, and the engine.
// Their menus are in InstrumentMenus.swift and their tab in Settings in InstrumentSettings.swift. Hidden unless turned on with
// `defaults write org.biers.performancebridge showsInstruments -bool true` (docs/INSTRUMENT-HOST.md).

import AppKit
import Combine
import SwiftUI
#if canImport(BridgeEngine)
import BridgeEngine
#endif
#if canImport(InstrumentHost)
import InstrumentHost
#endif

/// One instrument of the setup and what it is doing, for the menus and Settings.
struct HostedInstrument: Identifiable {
    var setup: InstrumentSetup
    /// What it is called: its name, with a number for a second one of the same name.
    var name: String
    var status = InstrumentStatus()
    /// Whether it waits for the user, because the app last ended while instruments were loading.
    var isHeld = false

    var id: UUID { setup.id }

    /// Whether it is active, or about to be: loaded, loading, or not responding.
    var isRunning: Bool {
        switch status.phase {
        case .loading, .loaded, .notResponding: return true
        case .none, .ended, .failed: return false
        }
    }

    /// Whether it stopped by itself, doesn't respond, or didn't load, so that it is reloaded, not activated.
    var needsReload: Bool { status.phase.isFault }

    /// Whether it is active but not loaded, because the app last ended while instruments were loading: the user says when to try again.
    var isWaiting: Bool { isHeld && setup.isActive }

    /// Whether there is something to load: it isn't loaded or loading.
    var canLoad: Bool { status.phase != .loading && status.phase != .loaded }

    /// Whether to offer loading without the saved sound, which may be why the instrument stopped, doesn't respond, or is held.
    /// One that couldn't be loaded at all never got as far as its sound.
    var canLoadWithoutSound: Bool {
        guard canLoad, setup.state != nil else { return false }
        return isHeld || status.phase == .ended || status.phase == .notResponding
    }

    /// Whether an effect stopped by itself, doesn't respond, or didn't load.
    var hasEffectFault: Bool { status.phase == .loaded && status.effects.contains { $0.phase.isFault } }

    /// Whether the user has it active and something is wrong with it.
    var needsAttention: Bool { setup.isActive && (isHeld || needsReload || hasEffectFault) }

    /// What it is doing, in a word or two.
    var state: String {
        if isWaiting { return "Waiting" }
        switch status.phase {
        case .none: return "Inactive"
        case .loading: return "Activating"
        case .loaded: return status.audioProblem != nil ? "No Sound" : hasEffectFault ? "Effect Problem" : "Active"
        case .notResponding: return "Not Responding"
        case .ended: return "Quit Unexpectedly"
        case .failed: return "Couldn’t Load"
        }
    }
}

extension InstrumentStatus.Phase {
    /// Whether the plugin stopped by itself, doesn't respond, or didn't load.
    var isFault: Bool {
        switch self {
        case .ended, .failed, .notResponding: return true
        case .none, .loading, .loaded: return false
        }
    }
}

/// The hosted instruments and their setup. It outlives the engine, which `BridgeModel` replaces when
/// connection settings are applied.
@MainActor
final class InstrumentController: ObservableObject {
    /// Whether the user has turned the feature on, as it was when the app opened.
    nonisolated static let isOn = UserDefaults.standard.bool(forKey: "showsInstruments")

    nonisolated private static let ownerKey = "pluginModeOwner"
    nonisolated private static let recentsKey = "recentInstruments"
    nonisolated private static let opensWindowKey = "opensInstrumentWindow"

    /// Who has PLUGIN mode, as saved: the app's instruments unless none was active.
    nonisolated static var savedOwner: RotoPluginModeOwner {
        UserDefaults.standard.string(forKey: ownerKey).flatMap(RotoPluginModeOwner.init(rawValue:)) ?? .instruments
    }

    @Published private(set) var rack = InstrumentRack()
    @Published private var statuses: [UUID: InstrumentStatus] = [:]
    /// The active instruments that wait for the user, because the app last ended while instruments were loading.
    @Published private var held: Set<UUID> = []
    /// Who has PLUGIN mode: the app's instruments while any is active, and otherwise the program on the app's port (Adam,
    /// 2026-12-26). One that stopped by itself or didn't load counts as active, so that a fault while playing doesn't
    /// hand the knobs to another program.
    @Published private(set) var owner = InstrumentController.savedOwner
    /// What the clock that sets the tempo is doing.
    @Published private(set) var clock = ClockState.off
    /// What went wrong with the setup's file, if anything did.
    @Published private(set) var fileProblem: String?
    /// What went wrong with keeping the last instrument's sound, if anything did.
    @Published private(set) var soundProblem: String?
    /// The MIDI sources the engine uses for its hardware controller, which play nothing.
    @Published private(set) var controllerSourceIDs: Set<Int32> = []
    /// The instruments chosen last, newest first.
    @Published private(set) var recents: [InstrumentID] = []
    /// Whether choosing an instrument or an effect opens its window once it has loaded: on unless turned off.
    @Published private(set) var opensWindow = UserDefaults.standard.object(forKey: InstrumentController.opensWindowKey) as? Bool ?? true
    /// The instruments installed, or `nil` until they have been looked for.
    @Published private(set) var installed: [InstrumentID]?
    /// The effects installed, likewise.
    @Published private(set) var installedEffects: [InstrumentID]?

    /// The names on each loaded instrument's knobs.
    @Published private var labels: [UUID: [String?]] = [:]
    /// What each loaded instrument's knobs control.
    @Published private var layouts: [UUID: KnobLayout] = [:]
    /// What the user has assigned, for each instrument: the same for two copies of one.
    @Published private var savedAssignments: [InstrumentID: KnobAssignments] = [:]
    /// What went wrong with the assignments' file, if anything did.
    @Published private(set) var knobFileProblem: String?

    private var players: [UUID: InstrumentPlayer] = [:]
    private let tempo = TempoKeeper()
    private let knobStore: KnobAssignmentStore
    /// Whether the file may be written: not over one that couldn't be read or moved aside.
    private var savesKnobs = true
    /// The changes to the chosen instrument's knobs that can be undone, also those made with LEARN.
    let knobUndo = UndoManager()
    /// The knob that Undo or Redo changed last, so that Settings can show it.
    @Published var undoneKnob: Int?
    /// The instrument with the Roto-Control's knobs: the chosen one, or, while that is inactive, the one that had them before.
    private var knobsID: UUID?
    /// The instrument that watches for a control the user moves, while LEARN is on at the Roto-Control.
    private var learningID: UUID?
    /// Whether the Roto-Control last said that LEARN is on, also while no instrument is loaded.
    private var deviceIsLearning = false
    private var rotoInPluginMode = false
    private static let pageRoundKey = "instrumentPageRound"
    private let store: InstrumentSetupStore
    /// Whether the file says that instruments are being loaded.
    private var isMarked = false
    private var isQuitting = false
    private let link = EngineLink()
    private var presetNames: [UUID: String] = [:]

    /// The engine now in use, for the macros' queue as well as the main thread.
    private final class EngineLink: @unchecked Sendable {
        private let lock = NSLock()
        private var held: BridgeEngine?
        var engine: BridgeEngine? {
            get { lock.lock(); defer { lock.unlock() }; return held }
            set { lock.lock(); held = newValue; lock.unlock() }
        }
    }

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = support.appendingPathComponent("Performance Bridge", isDirectory: true)
        store = InstrumentSetupStore(folder: folder)
        knobStore = KnobAssignmentStore(folder: folder)
        let isFirst = !FileManager.default.fileExists(atPath: store.file.path)
        do {
            rack = try store.load() ?? InstrumentRack()
            // A version with one instrument kept only here that it was deactivated.
            if isFirst, Self.savedOwner == .program { rack.instruments.forEach { rack.change($0.id) { $0.isActive = false } } }
        } catch {
            fileProblem = isFirst ? "The setup of an earlier version, “\(store.oldFile.lastPathComponent)” in the app’s Application Support folder, couldn’t be read."
                : "The saved instrument setup couldn’t be read. It was kept as “\(store.unreadableFile.lastPathComponent)” in the app’s Application Support folder."
        }
        do {
            savedAssignments = try knobStore.load()
        } catch {
            let kept = (error as? KnobAssignmentStore.Unreadable)?.keptAs
            savesKnobs = kept != nil
            knobFileProblem = "The saved knob assignments couldn’t be read. " + (kept.map { "They were kept as “\($0)” in the app’s Application Support folder." }
                ?? "New ones won’t be saved until you move “\(knobStore.file.lastPathComponent)” out of the app’s Application Support folder and reopen the app.")
        }
        owner = rack.instruments.contains(where: \.isActive) ? .instruments : .program
        if store.endedWhileLoading { held = Set(rack.instruments.filter(\.isActive).map(\.id)) }
        tempo.onLog = { Self.log($0) }
        tempo.onState = { [weak self] in self?.clock = $0 }
        AppDelegate.showInstrument = { [weak self] in self?.showChosenWindow() }
        recents = UserDefaults.standard.data(forKey: Self.recentsKey)
            .flatMap { try? PropertyListDecoder().decode([InstrumentID].self, from: $0) } ?? []
        remember(rack.selected?.instrument)
        Task { await findInstalled() }
    }

    nonisolated private static func log(_ line: String) {
        print(line)
        fflush(stdout)
    }

    /// Looks for the instruments and effects installed: when the app opens, and when the Instruments tab does. Slow
    /// the first time, so not on the main thread.
    func findInstalled() async {
        let found = await Task.detached { (InstrumentPlayer.installed(), InstrumentPlayer.installedEffects()) }.value
        if found.0 != installed { installed = found.0 }
        if found.1 != installedEffects { installedEffects = found.1 }
    }

    private func remember(_ instrument: InstrumentID?) {
        guard let instrument else { return }
        recents = instrument.addedToRecents(recents)
        UserDefaults.standard.set(try? PropertyListEncoder().encode(recents), forKey: Self.recentsKey)
    }

    // MARK: What the menus and Settings show

    /// Every instrument, in order.
    var items: [HostedInstrument] {
        let names = rack.names
        return rack.instruments.map {
            HostedInstrument(setup: $0, name: names[$0.id] ?? "Instrument", status: statuses[$0.id] ?? InstrumentStatus(), isHeld: held.contains($0.id))
        }
    }

    /// The chosen instrument.
    var selected: HostedInstrument? { items.first { $0.id == rack.selectedID } }

    /// Whether any instrument is active, or about to be: loaded, loading, or not responding.
    var isActive: Bool { items.contains(where: \.isRunning) }

    /// Whether something here needs the user: an active instrument or one of its effects stopped or didn't load, or waits for them.
    var needsAttention: Bool { items.contains(where: \.needsAttention) }

    /// Whether instruments wait for the user.
    var isHeld: Bool { !held.isEmpty }

    /// What quitting would stop, as a sentence, or `nil` with no instrument active.
    var quitWarning: String? {
        let running = items.filter(\.isRunning)
        guard !running.isEmpty else { return nil }
        let loading = running.filter { $0.status.phase == .loading }
        if loading.count == running.count { return "\(Self.list(loading)) \(loading.count == 1 ? "hasn’t" : "haven’t") finished loading." }
        return "\(Self.list(running)) will stop playing."
    }

    private static func list(_ items: [HostedInstrument]) -> String { ListFormatter.localizedString(byJoining: items.map(\.name)) }

    // MARK: The engine

    /// Links a new engine, before it starts, in place of the one before.
    func attach(_ engine: BridgeEngine) {
        engine.onInstrumentTurn = { [weak self] id, turn in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.players[id]?.setKnob(turn.knob, to: turn.value, revision: turn.revision) }
            }
        }
        engine.onInstrumentChosen = { [weak self] id in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.select(id, isFromDevice: true) } }
        }
        engine.onInstrumentLearning = { [weak self] on in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.deviceTurnedLearning(on) } }
        }
        engine.onInstrumentKnobLearned = { [weak self] id, learned in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if self?.learningID == id { self?.change(id, .assign(learned.control, learned.knob)) }
                }
            }
        }
        // The Roto-Control keeps what it has learned under a number, which must not be used again.
        engine.setInstrumentPageRound(UserDefaults.standard.integer(forKey: Self.pageRoundKey))
        engine.onInstrumentPageRound = { [key = Self.pageRoundKey] in UserDefaults.standard.set($0, forKey: key) }
        deviceTurnedLearning(false)
        // The saved one, which the engine starts with, can differ where no instrument is active.
        engine.setPluginModeOwner(owner)
        link.engine = engine
        showList()
        rack.instruments.filter(\.isActive).forEach { showOnRotoControl($0.id) }
    }

    /// Takes the engine's latest status.
    func engineChanged(_ status: BridgeStatus) {
        rotoInPluginMode = status.rotoInPluginMode
        showKnobs()
        if !status.rotoInPluginMode { deviceTurnedLearning(false) }
        guard status.controllerSourceIDs != controllerSourceIDs else { return }
        controllerSourceIDs = status.controllerSourceIDs
        players.values.forEach { $0.setControllerSources(controllerSourceIDs) }
    }

    /// Gives the Roto-Control its list: the active instruments.
    private func showList() {
        let names = rack.names, active = rack.instruments.filter(\.isActive)
        link.engine?.setInstruments(active.map { (id: $0.id, name: names[$0.id] ?? "Instrument") }, selected: rack.selectedID)
        showKnobs()
    }

    /// Reads the knobs of the instrument that has the Roto-Control's, and of no other.
    private func showKnobs() {
        // As InstrumentPages chooses it.
        let active = rack.instruments.filter(\.isActive).map(\.id)
        if let chosen = rack.selectedID, active.contains(chosen) { knobsID = chosen }
        if !active.contains(where: { $0 == knobsID }) { knobsID = active.first }
        for (id, player) in players { player.setKnobsShown(id == knobsID && rotoInPluginMode) }
        updateLearning()
    }

    /// Shows an instrument's knobs on the Roto-Control once it has loaded, and blank ones otherwise.
    private func showOnRotoControl(_ id: UUID) {
        guard statuses[id]?.phase == .loaded else { link.engine?.setInstrumentLoaded(id, layout: nil); return }
        link.engine?.setInstrumentLoaded(id, layout: layouts[id] ?? KnobLayout())
        link.engine?.setInstrumentPreset(id, name: presetNames[id], labels: labels[id] ?? [])
    }

    // MARK: Knobs

    /// LEARN was turned on or off at the Roto-Control, or can no longer be on.
    private func deviceTurnedLearning(_ on: Bool) {
        deviceIsLearning = on
        updateLearning()
    }

    /// Watches for a control moved in the instrument that has the knobs, while LEARN is on and that instrument is loaded.
    private func updateLearning() {
        let new = deviceIsLearning && knobsID.flatMap({ statuses[$0]?.phase }) == .loaded ? knobsID : nil
        guard new != learningID else { return }
        learningID.flatMap { players[$0] }?.setWatchesMoves(false)
        learningID = new
        guard let player = new.flatMap({ players[$0] }) else { return }
        player.setWatchesMoves(true)
        // The Roto-Control knows the knob, so any control moved may be for it.
        player.waitForMove()
    }

    private func moved(_ control: PluginControl, in id: UUID) {
        guard learningID == id, let player = players[id] else { return }
        // The Roto-Control says which knob takes it, or nothing if none is being learned.
        player.readValueAndName(of: control) { [weak self] value, name in
            guard let self, self.learningID == id else { return }
            self.link.engine?.offerInstrumentControl(id, control, name: name, value: value)
        }
        player.waitForMove()
    }

    /// What the chosen instrument's knobs control.
    var layout: KnobLayout { rack.selectedID.flatMap { layouts[$0] } ?? KnobLayout() }

    /// What the user has assigned for the chosen instrument.
    var assignments: KnobAssignments { assigned(to: rack.selected).all }
    /// Its own controls and, over them, those of its effects.
    private func assigned(to setup: InstrumentSetup?) -> AssignedKnobs {
        AssignedKnobs(own: setup?.instrument.flatMap { savedAssignments[$0] } ?? KnobAssignments(), effects: setup?.effectKnobs ?? KnobAssignments())
    }

    /// The effect of the chosen instrument whose control this is, or `nil` for the instrument's own.
    func effect(of control: PluginControl) -> EffectSetup? { control.effect.flatMap { id in rack.selected?.effects.first { $0.id == id } } }

    /// Whether an assigned control is missing only because its effect isn't loaded now.
    func waitsForEffect(_ control: PluginControl) -> Bool {
        guard let id = control.effect else { return false }
        return rack.selectedID.flatMap { statuses[$0] }?.effects.first { $0.id == id }?.phase != .loaded
    }

    /// The chosen instrument's controls, for choosing one.
    var controls: [PluginControl] { rack.selectedID.flatMap { players[$0]?.controls } ?? [] }

    /// The name a knob has before it is shortened for the Roto-Control, or `nil` for "Macro 1" and so on.
    func label(_ knob: Int) -> String? {
        guard let labels = rack.selectedID.flatMap({ labels[$0] }), labels.indices.contains(knob) else { return nil }
        return labels[knob]
    }

    private func macroCount(_ id: UUID?) -> Int { id.flatMap { statuses[$0]?.macroCount } ?? 0 }

    /// What a macro of the chosen instrument is called where the kind of control counts: "Macro 1" or, for Analog Lab V's others, "Knob 5" or
    /// "Slider 1".
    func title(ofMacro macro: Int) -> String {
        InstrumentMacros.title(macro, hasWindowKnobs: rack.selectedID.flatMap { statuses[$0]?.hasWindowKnobs } ?? false)
    }

    /// Whether anything is assigned over a macro.
    var canRestoreMacros: Bool { assignments.coversMacros(macroCount(rack.selectedID)) }

    /// Whether a macro belongs on the knob, which comes back when the knob is cleared.
    func hasMacro(_ knob: Int) -> Bool { knob < macroCount(rack.selectedID) }

    func assign(_ control: PluginControl, to knob: Int) { change(rack.selectedID, .assign(control, knob)) }
    func clear(_ knob: Int) { change(rack.selectedID, .clear(knob)) }
    /// Only while the instrument is loaded, so that a name still being typed can't go to the next one's knob. `id` is the one it
    /// was typed for.
    func rename(_ knob: Int, to name: String, of id: UUID?) {
        if let id, statuses[id]?.phase == .loaded { change(id, .rename(knob, name)) }
    }
    func restoreMacros() { change(rack.selectedID, .restoreMacros) }

    private func change(_ id: UUID?, _ change: KnobChange) {
        guard let id, let setup = rack[id] else { return }
        let count = macroCount(id)
        setKnobs(of: id, change.applied(to: assigned(to: setup), macroCount: count), title: change.title(macroCount: count, hasWindowKnobs: statuses[id]?.hasWindowKnobs ?? false))
    }

    /// Takes changed assignments, which Undo can take back by the change's `title`.
    private func setKnobs(of id: UUID, _ changed: AssignedKnobs, title: String) {
        guard let setup = rack[id], let instrument = setup.instrument else { return }
        let before = assigned(to: setup)
        learningID.flatMap { players[$0] }?.waitForMove()
        if changed != before {
            // Undo is for the knobs that Settings shows.
            if id == rack.selectedID {
                // While this is itself an undo, the same call registers the redo, and the other way round.
                if knobUndo.isUndoing || knobUndo.isRedoing { undoneKnob = changed.all.firstDifference(from: before.all) }
                knobUndo.registerUndo(withTarget: self) { controller in
                    MainActor.assumeIsolated { controller.setKnobs(of: id, before, title: title) }
                }
                knobUndo.setActionName(title)
            }
            // So that a log shows when an assignment changed, also from Settings.
            let list = changed.all.all.map { "\($0.knob + 1) \($0.control.name)" }.joined(separator: " | ")
            Self.log("Instrument (\(instrument.name)): knobs assigned: \(list.isEmpty ? "none" : list) (LEARN \(learningID == nil ? "off" : "on"))")
            if changed.own != before.own {
                savedAssignments[instrument] = changed.own
                saveKnobs()
            }
            if changed.effects != before.effects {
                rack.change(id) { $0.effectKnobs = changed.effects }
                save()
            }
        }
        for item in rack.instruments where item.instrument == instrument { players[item.id]?.setAssignments(assigned(to: item).all) }
    }

    private func saveKnobs() {
        guard savesKnobs else { return }
        do {
            try knobStore.save(savedAssignments)
            knobFileProblem = nil
        } catch {
            knobFileProblem = "The knob assignments couldn’t be saved: \(error.localizedDescription)"
        }
    }

    // MARK: Loading

    /// Loads the active instruments when the app opens, unless it ended while loading them last time.
    func openSaved() {
        tempo.set(rack.tempo)
        guard held.isEmpty else { return Self.log("Not loading the instruments: the app last ended while they were loading") }
        rack.instruments.filter(\.isActive).forEach { start($0.id) }
    }

    /// Activates an instrument, or loads one again that stopped.
    func load(_ id: UUID) { load(id, settles: true) }

    private func load(_ id: UUID, settles: Bool) {
        guard rack[id] != nil else { return }
        rack.change(id) { $0.isActive = true }
        listChanged()
        start(id, settles: settles)
    }

    /// Loads an instrument. If it is there and doesn't respond, what it and its effects still answer is saved first, unless `settles`
    /// is false.
    private func start(_ id: UUID, settles: Bool = true) {
        held.remove(id)
        // `loadWithoutSound` settles it first, after which it may count as loaded again.
        let isAgain = statuses[id].map { $0.phase.isFault || $0.phase == .loaded } ?? false
        if isAgain, settles { players[id]?.settle() }
        guard let setup = rack[id] else { return }
        let player = player(for: id)
        player.title = rack.names[id]
        player.setAssignments(assigned(to: setup).all)
        // Before anything loads.
        mark(true)
        if isAgain { player.reload(setup) } else { player.load(setup) }
    }

    /// Lets an instrument go and keeps it in the list, so that activating it brings it back as it was. It stays that way when the
    /// app opens again (Adam, 2026-12-26). Also for one that stopped by itself, didn't load, or waits for the user.
    func unload(_ id: UUID) {
        guard rack[id]?.isActive == true else { return }
        rack.change(id) { $0.isActive = false }
        held.remove(id)
        listChanged()
        close(id)
    }

    /// Whether any instrument is active, or was and stopped by itself, and none waits for the user.
    var isWanted: Bool { owner == .instruments && held.isEmpty }

    /// Deactivates every instrument, or activates them all if none is active: those that wait for the user, if any do.
    func toggleAll() {
        let isWanted = isWanted, held = held
        for id in rack.instruments.map(\.id) where held.isEmpty || held.contains(id) { isWanted ? unload(id) : load(id) }
    }

    /// Loads an instrument as it opens the first time, and sets its saved sound aside.
    func loadWithoutSound(_ id: UUID) {
        let name = rack.names[id] ?? ""
        // What its effects have changed is kept.
        players[id]?.settle()
        guard keepSound("The saved sound of \(name) couldn’t be set aside, so \(name) wasn’t loaded without it.", {
            try rack.change(id) { try store.discardState(in: &$0) }
        }) else { return }
        load(id, settles: false)
    }

    private func player(for id: UUID) -> InstrumentPlayer {
        if let player = players[id] { return player }
        let player = InstrumentPlayer(tempo: tempo)
        players[id] = player
        player.ownPortName = BridgeSettings.defaultRotoHostPortName
        player.setControllerSources(controllerSourceIDs)
        player.onLog = { Self.log($0) }
        player.onStatus = { [weak self] in self?.statusChanged(id, $0) }
        player.onPreset = { [weak self] name, labels in
            self?.presetNames[id] = name
            self?.labels[id] = labels
            self?.link.engine?.setInstrumentPreset(id, name: name, labels: labels)
        }
        player.onLayout = { [weak self] layout, labels in
            self?.layouts[id] = layout
            self?.labels[id] = labels
            self?.link.engine?.setInstrumentLayout(id, layout, labels: labels)
        }
        player.onMoved = { [weak self] in self?.moved($0, in: id) }
        player.onState = { [weak self] state in
            self?.rack.change(id) { $0.state = state }
            self?.save()
        }
        player.onEffectState = { [weak self] effect, state in
            self?.rack.change(id) { setup in
                if let place = setup.effects.firstIndex(where: { $0.id == effect }) { setup.effects[place].state = state }
            }
            self?.save()
        }
        player.onValues = { [link] values, texts, revision in
            link.engine?.setInstrumentValues(id, values, texts: texts, revision: revision)
        }
        showKnobs()
        return player
    }

    private func statusChanged(_ id: UUID, _ new: InstrumentStatus) {
        let old = statuses[id] ?? InstrumentStatus()
        statuses[id] = new
        // Quitting while something loads leaves the mark.
        if !isQuitting { mark(!statuses.values.allSatisfy(\.isSettled)) }
        guard new.phase != old.phase || new.macroCount != old.macroCount else { return }
        if new.phase != .loaded, new.phase != .notResponding { (presetNames[id], labels[id]) = (nil, nil) }
        layouts[id] = players[id]?.layout
        showOnRotoControl(id)
        // LEARN stays on at the Roto-Control while an instrument is loaded in place of another.
        updateLearning()
        updateDock()
    }

    /// Keeps on disk whether anything is being loaded.
    private func mark(_ isLoading: Bool) {
        guard isLoading != isMarked else { return }
        isMarked = isLoading
        // Without the mark there is only no protection the next time.
        if isLoading { try? store.beginLoading() } else { store.endLoading() }
    }

    /// Lets an instrument go, keeping its state.
    private func close(_ id: UUID) {
        players[id]?.settle()
        players[id]?.unload()
    }

    /// Saves and lets every instrument go, for quitting. Where any is still loading, the mark stays.
    func quit() {
        isQuitting = true
        InstrumentPlayer.settle(Array(players.values))
        players.values.forEach { $0.unload() }
    }

    // MARK: The list

    /// Chooses the instrument that Settings shows and that has the Roto-Control's knobs.
    func select(_ id: UUID, isFromDevice: Bool = false) {
        guard id != rack.selectedID, rack[id] != nil else { return }
        rack.select(id)
        save()
        // They were another instrument's knobs, or those of another copy with its own effects.
        knobUndo.removeAllActions()
        // The device has shown a choice of its own already, and may have made another since.
        if !isFromDevice { link.engine?.selectInstrument(id) }
        showKnobs()
    }

    /// Adds an instrument and activates it.
    func add(_ instrument: InstrumentID) {
        let devices = AudioOutputDevice.all(), standard = AudioOutputDevice.systemDefault()
        guard let id = rack.add(instrument, sound: store.keptSound(of: instrument, inUse: rack.soundIDs(of: instrument)), channels: { uid in
            uid == nil ? standard?.channels : devices.first { $0.uid == uid }?.channels
        }) else { return }
        knobUndo.removeAllActions()
        remember(instrument)
        load(id)
        // Only here and in `replace`, so that no window opens by itself when the app opens or an instrument is activated.
        if opensWindow { players[id]?.showWindow() }
    }

    /// Puts another instrument in the chosen one's place, with the same output, MIDI inputs, and effects.
    func replaceChosen(with instrument: InstrumentID) {
        guard let id = rack.selectedID, rack.selected?.instrument != instrument else { return }
        let last = selected?.name ?? "", isActive = rack.selected?.isActive == true, inUse = rack.soundIDs(of: instrument)
        close(id)
        guard keepSound("The last sound of \(last) couldn’t be saved, so \(last) wasn’t replaced.", {
            try rack.change(id) { try store.choose(instrument, in: &$0, inUse: inUse) }
        }) else {
            if isActive { load(id) }
            return
        }
        knobUndo.removeAllActions()
        remember(instrument)
        load(id)
        if opensWindow { players[id]?.showWindow() }
    }

    /// Removes an instrument and its effects. Its sound is kept for the next time it is added.
    func remove(_ id: UUID) {
        guard let name = rack.names[id] else { return }
        close(id)
        if let setup = rack[id] {
            guard keepSound("The last sound of \(name) couldn’t be saved, so \(name) wasn’t removed.", { try store.keepState(of: setup) }) else {
                if setup.isActive { load(id) }
                return
            }
        }
        rack.remove(id)
        held.remove(id)
        players[id] = nil
        (statuses[id], layouts[id], labels[id], presetNames[id]) = (nil, nil, nil, nil)
        knobUndo.removeAllActions()
        listChanged()
    }

    /// Keeps a sound on disk, and returns whether that worked. If not, the user is told `problem` and why.
    private func keepSound(_ problem: String, _ keep: () throws -> Void) -> Bool {
        do {
            try keep()
            soundProblem = nil
            return true
        } catch {
            soundProblem = "\(problem) \(error.localizedDescription)"
            return false
        }
    }

    /// Changes the order, which the Roto-Control's list follows.
    func move(from places: IndexSet, to place: Int) {
        rack.move(from: places, to: place)
        listChanged()
    }

    /// The instruments, their order, or which are active changed.
    private func listChanged() {
        save()
        let new: RotoPluginModeOwner = rack.instruments.contains(where: \.isActive) ? .instruments : .program
        UserDefaults.standard.set(new.rawValue, forKey: Self.ownerKey)
        if new != owner {
            owner = new
            // The page stops learning when it loses PLUGIN mode, and says nothing of it.
            deviceTurnedLearning(false)
            link.engine?.setPluginModeOwner(new)
        }
        showList()
    }

    // MARK: Settings, each taking effect at once

    /// Whether choosing an instrument or an effect opens its window, for a checkbox.
    var opensWindowOnChoice: Binding<Bool> {
        Binding(get: { self.opensWindow }, set: {
            self.opensWindow = $0
            UserDefaults.standard.set($0, forKey: Self.opensWindowKey)
        })
    }

    /// Changes an instrument's output, keyboards, or effects.
    func change(_ id: UUID, _ edit: (inout InstrumentSetup) -> Void) {
        let before = rack[id]?.effectKnobs
        rack.change(id, edit)
        save()
        guard let setup = rack[id] else { return }
        // Those of an effect that was removed went with it.
        if setup.effectKnobs != before { players[id]?.setAssignments(assigned(to: setup).all) }
        players[id]?.update(setup)
    }

    /// Changes the buffer size of all instruments.
    func setBufferSize(_ size: Int) {
        rack.bufferSize = size
        save()
        for setup in rack.instruments { players[setup.id]?.update(setup) }
    }

    /// Changes the tempo of all instruments and effects, or where it comes from.
    func changeTempo(_ edit: (inout TempoSettings) -> Void) {
        edit(&rack.tempo)
        save()
        tempo.set(rack.tempo)
    }

    /// Ends every note on every instrument, for one that hangs.
    func stopNotes() { players.values.forEach { $0.stopNotes() } }

    func showWindow(_ id: UUID) { players[id]?.showWindow() }
    /// Shows the window of the chosen instrument, or else of the first that has loaded.
    private func showChosenWindow() {
        let loaded = items.filter { $0.status.phase == .loaded }
        if let id = (loaded.first { $0.id == rack.selectedID } ?? loaded.first)?.id { showWindow(id) }
    }

    func restartAudio(_ id: UUID) { players[id]?.restartAudio() }

    // MARK: Effects

    /// Adds an effect at the end of an instrument's.
    func addEffect(_ effect: InstrumentID, to id: UUID) {
        guard let setup = rack[id], setup.effects.count < InstrumentSetup.maximumEffects else { return }
        let new = EffectSetup(effect: effect)
        change(id) { $0.effects.append(new) }
        if opensWindow { showEffectWindow(new.id, of: id) }
    }

    func showEffectWindow(_ effect: UUID, of id: UUID) { players[id]?.showEffectWindow(effect) }
    func reloadEffect(_ effect: UUID, of id: UUID) { players[id]?.reloadEffect(effect) }

    // MARK: The Dock and the file

    /// Puts the app in the Dock and in Command-Tab while any instrument is loaded, with its window open or not (Adam,
    /// 2026-12-26). It plays on with the window closed, and an icon that left then would suggest that the app had
    /// quit. Apple's HIG (The menu bar) advises against relying on the menu-bar icon, which macOS may hide. The
    /// icon is the app's own. With no instrument it is a menu-bar app only. macOS has no Command-Tab without the Dock.
    private func updateDock() {
        // Later, since one instrument's going and the next one's loading come one after the other.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isActive != (NSApp.activationPolicy() == .regular) else { return }
            if self.isActive {
                NSApp.setActivationPolicy(.regular)
                return
            }
            let front = NSApp.isActive ? NSApp.orderedWindows.first { $0.isVisible && $0.canBecomeMain } : nil
            NSApp.setActivationPolicy(.accessory)
            // Leaving the Dock can put the app's other windows (e.g., Settings) behind another app's.
            if let front {
                NSApp.activate(ignoringOtherApps: true)
                front.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func save() {
        do {
            try store.save(rack)
            fileProblem = nil
        } catch {
            fileProblem = "The instrument setup couldn’t be saved: \(error.localizedDescription)"
        }
    }
}
