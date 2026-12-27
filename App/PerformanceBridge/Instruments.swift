// The instrument the app hosts itself: the link between InstrumentHost's player, its saved setup, and
// the engine, and its tab in Settings and items in the menu. Hidden unless turned on with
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

/// The one hosted instrument and its setup. It outlives the engine, which `BridgeModel` replaces when
/// connection settings are applied.
@MainActor
final class InstrumentController: ObservableObject {
    /// Whether the user has turned the feature on, as it was when the app opened.
    nonisolated static let isOn = UserDefaults.standard.bool(forKey: "showsInstruments")

    nonisolated private static let ownerKey = "pluginModeOwner"
    nonisolated private static let recentsKey = "recentInstruments"
    nonisolated private static let opensWindowKey = "opensInstrumentWindow"

    /// Who has PLUGIN mode, as saved: the app's instrument unless it was deactivated or none was chosen. (Until 2026-12-26
    /// a setting of its own, Host Instruments, so that one turned off then is a deactivated instrument now.)
    nonisolated static var savedOwner: RotoPluginModeOwner {
        UserDefaults.standard.string(forKey: ownerKey).flatMap(RotoPluginModeOwner.init(rawValue:)) ?? .instruments
    }

    @Published private(set) var status = InstrumentStatus()
    @Published private(set) var setup = InstrumentSetup()
    /// Who has PLUGIN mode: the app's instrument while it is active, and otherwise the program on the app's port (Adam,
    /// 2026-12-26). An instrument that stopped by itself or didn't load keeps it, so that a fault while playing doesn't
    /// hand the knobs to another program.
    @Published private(set) var owner = InstrumentController.savedOwner
    /// Whether the app last ended while the setup was loading, so that it waits for the user.
    @Published private(set) var isHeld = false
    /// What went wrong with the setup's file, if anything did.
    @Published private(set) var fileProblem: String?
    /// What went wrong with keeping the last instrument's sound, if anything did.
    @Published private(set) var soundProblem: String?
    /// The MIDI sources the engine uses for its hardware controller, which play nothing.
    @Published private(set) var controllerSourceIDs: Set<Int32> = []
    /// The instruments chosen last, newest first.
    @Published private(set) var recents: [InstrumentID] = []
    /// Whether choosing an instrument opens its window once it has loaded: on unless turned off.
    @Published private(set) var opensWindow = UserDefaults.standard.object(forKey: InstrumentController.opensWindowKey) as? Bool ?? true
    /// The instruments installed, or `nil` until they have been looked for.
    @Published private(set) var installed: [InstrumentID]?

    /// What the loaded instrument's knobs control, and the names they have.
    @Published private(set) var layout = KnobLayout()
    @Published private var labels: [String?] = []
    /// What the user has assigned, for each instrument.
    @Published private var savedAssignments: [InstrumentID: KnobAssignments] = [:]
    /// What went wrong with the assignments' file, if anything did.
    @Published private(set) var knobFileProblem: String?

    private let player = InstrumentPlayer()
    private let knobStore: KnobAssignmentStore
    /// Whether the file may be written: not over one that couldn't be read or moved aside.
    private var savesKnobs = true
    /// The changes to the knobs that can be undone, also those made with LEARN.
    let knobUndo = UndoManager()
    /// The knob that Undo or Redo changed last, so that Settings can show it.
    @Published var undoneKnob: Int?
    /// Whether LEARN is on at the Roto-Control, which gives the controls the user moves to its knobs.
    private var isLearning = false
    /// Whether the Roto-Control last said that LEARN is on, also while no instrument is loaded.
    private var deviceIsLearning = false
    private static let pageRoundKey = "instrumentPageRound"
    private let store: InstrumentSetupStore
    private let link = EngineLink()
    private var presetName: String?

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
        do {
            setup = try store.load() ?? InstrumentSetup()
        } catch {
            fileProblem = "The saved instrument setup couldn’t be read. It was kept as “\(store.unreadableFile.lastPathComponent)” in the app’s Application Support folder."
        }
        do {
            savedAssignments = try knobStore.load()
        } catch {
            let kept = (error as? KnobAssignmentStore.Unreadable)?.keptAs
            savesKnobs = kept != nil
            knobFileProblem = "The saved knob assignments couldn’t be read. " + (kept.map { "They were kept as “\($0)” in the app’s Application Support folder." }
                ?? "New ones won’t be saved until you move “\(knobStore.file.lastPathComponent)” out of the app’s Application Support folder and reopen the app.")
        }
        player.ownPortName = BridgeSettings.defaultRotoHostPortName
        player.onLog = { line in
            print(line)
            fflush(stdout)
        }
        player.onStatus = { [weak self] in self?.statusChanged($0) }
        player.onPreset = { [weak self] name, labels in
            self?.presetName = name
            self?.labels = labels
            self?.link.engine?.setInstrumentPreset(name: name, labels: labels)
        }
        player.onLayout = { [weak self] layout, labels in
            self?.layout = layout
            self?.labels = labels
            self?.link.engine?.setInstrumentLayout(layout, labels: labels)
        }
        player.onMoved = { [weak self] control in
            guard let self, self.isLearning else { return }
            // The Roto-Control says which knob takes it, or nothing if none is being learned.
            self.player.readValueAndName(of: control) { [weak self] value, name in
                guard let self, self.isLearning else { return }
                self.link.engine?.offerInstrumentControl(control, name: name, value: value)
            }
            self.player.waitForMove()
        }
        AppDelegate.showInstrument = { [weak self] in self?.showWindow() }
        player.onState = { [weak self] state in
            self?.setup.state = state
            self?.save()
        }
        player.onValues = { [link] values, texts, revision in
            link.engine?.setInstrumentValues(values, texts: texts, revision: revision)
        }
        if setup.instrument == nil { owner = .program }
        isHeld = store.endedWhileLoading && setup.instrument != nil
        recents = UserDefaults.standard.data(forKey: Self.recentsKey)
            .flatMap { try? PropertyListDecoder().decode([InstrumentID].self, from: $0) } ?? []
        remember(setup.instrument)
        Task { await findInstalled() }
    }

    /// Looks for the instruments installed: when the app opens, and when the Instruments tab does. Slow
    /// the first time, so not on the main thread.
    func findInstalled() async {
        let found = await Task.detached { InstrumentPlayer.installed() }.value
        if found != installed { installed = found }
    }

    private func remember(_ instrument: InstrumentID?) {
        guard let instrument else { return }
        recents = instrument.addedToRecents(recents)
        UserDefaults.standard.set(try? PropertyListEncoder().encode(recents), forKey: Self.recentsKey)
    }

    /// Whether the instrument is to be active: it is, or it stopped by itself or didn't load. Not one that waits for the user
    /// because the app quit while loading it.
    var isWanted: Bool { owner == .instruments && !isHeld }

    /// Whether something here needs the user: the instrument stopped or didn't load, or waits for them.
    var needsAttention: Bool {
        guard owner == .instruments else { return false }
        switch status.phase {
        case .ended, .failed, .notResponding: return true
        default: return isHeld
        }
    }

    /// The instrument's name, for text.
    var name: String { status.name ?? setup.instrument?.name ?? "Instrument" }

    /// Whether there is an instrument to load that isn't loaded or loading.
    var canLoad: Bool {
        setup.instrument != nil && status.phase != .loading && status.phase != .loaded
    }

    /// Whether an instrument is active, or about to be: loaded, loading, or not responding.
    var isActive: Bool {
        switch status.phase {
        case .loading, .loaded, .notResponding: return true
        case .none, .ended, .failed: return false
        }
    }

    /// Whether the instrument stopped by itself, doesn't respond, or didn't load, so that it is reloaded, not activated.
    var needsReload: Bool {
        switch status.phase {
        case .ended, .failed, .notResponding: return true
        case .none, .loading, .loaded: return false
        }
    }

    /// Whether to offer loading without the saved sound, which may be why the instrument stopped, doesn't
    /// respond, or is held. One that couldn't be loaded at all never got as far as its sound.
    var canLoadWithoutSound: Bool {
        guard canLoad, setup.state != nil else { return false }
        return isHeld || status.phase == .ended || status.phase == .notResponding
    }

    // MARK: The engine

    /// Links a new engine, before it starts, in place of the one before.
    func attach(_ engine: BridgeEngine) {
        engine.onInstrumentTurn = { [weak self] turn in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.player.setKnob(turn.knob, to: turn.value, revision: turn.revision) }
            }
        }
        engine.onInstrumentLearning = { [weak self] on in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.deviceTurnedLearning(on) } }
        }
        engine.onInstrumentKnobLearned = { [weak self] learned in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if self?.isLearning == true { self?.assign(learned.control, to: learned.knob) }
                }
            }
        }
        // The Roto-Control keeps what it has learned under a number, which must not be used again.
        engine.setInstrumentPageRound(UserDefaults.standard.integer(forKey: Self.pageRoundKey))
        engine.onInstrumentPageRound = { [key = Self.pageRoundKey] in UserDefaults.standard.set($0, forKey: key) }
        deviceTurnedLearning(false)
        // The saved one, which the engine starts with, can differ where no instrument is chosen.
        engine.setPluginModeOwner(owner)
        link.engine = engine
        showOnRotoControl()
    }

    /// Takes the engine's latest status.
    func engineChanged(_ status: BridgeStatus) {
        player.setKnobsShown(owner == .instruments && status.rotoInPluginMode)
        if !status.rotoInPluginMode { deviceTurnedLearning(false) }
        guard status.controllerSourceIDs != controllerSourceIDs else { return }
        controllerSourceIDs = status.controllerSourceIDs
        player.setControllerSources(controllerSourceIDs)
    }

    private func showOnRotoControl() {
        guard status.phase == .loaded else { link.engine?.setInstrument(name: nil, layout: KnobLayout()); return }
        link.engine?.setInstrument(name: name, layout: layout)
        link.engine?.setInstrumentPreset(name: presetName, labels: labels)
    }

    // MARK: Knobs

    /// LEARN was turned on or off at the Roto-Control, or can no longer be on.
    private func deviceTurnedLearning(_ on: Bool) {
        deviceIsLearning = on
        setLearning(on)
    }

    /// Watches for a control moved while LEARN is on and an instrument is loaded.
    private func setLearning(_ on: Bool) {
        guard on != isLearning, !on || status.phase == .loaded else { return }
        isLearning = on
        player.setWatchesMoves(on)
        // The Roto-Control knows the knob, so any control moved may be for it.
        if on { player.waitForMove() }
    }

    /// What the user has assigned for the chosen instrument.
    var assignments: KnobAssignments { setup.instrument.flatMap { savedAssignments[$0] } ?? KnobAssignments() }

    /// The loaded instrument's controls, for choosing one.
    var controls: [PluginControl] { player.controls }

    /// The name a knob has before it is shortened for the Roto-Control, or `nil` for "Macro 1" and so on.
    func label(_ knob: Int) -> String? { labels.indices.contains(knob) ? labels[knob] : nil }

    /// Whether anything is assigned over a macro.
    var canRestoreMacros: Bool { assignments.coversMacros(status.macroCount) }

    /// Whether a macro belongs on the knob, which comes back when the knob is cleared.
    func hasMacro(_ knob: Int) -> Bool { knob < status.macroCount }

    func assign(_ control: PluginControl, to knob: Int) { change(.assign(control, knob)) }
    func clear(_ knob: Int) { change(.clear(knob)) }
    /// Only while the instrument is loaded, so that a name still being typed can't go to the next one's knob.
    func rename(_ knob: Int, to name: String) {
        if status.phase == .loaded { change(.rename(knob, name)) }
    }
    func restoreMacros() { change(.restoreMacros) }

    private func change(_ change: KnobChange) {
        setKnobs(change.applied(to: assignments, macroCount: status.macroCount), title: change.title(macroCount: status.macroCount))
    }

    /// Takes changed assignments, which Undo can take back by the change's `title`.
    private func setKnobs(_ changed: KnobAssignments, title: String) {
        guard let instrument = setup.instrument else { return }
        let before = assignments
        if isLearning { player.waitForMove() }
        if changed != before {
            // While this is itself an undo, the same call registers the redo, and the other way round.
            if knobUndo.isUndoing || knobUndo.isRedoing { undoneKnob = changed.firstDifference(from: before) }
            knobUndo.registerUndo(withTarget: self) { controller in
                MainActor.assumeIsolated { controller.setKnobs(before, title: title) }
            }
            knobUndo.setActionName(title)
            savedAssignments[instrument] = changed
            // So that a log shows when an assignment changed, also from Settings.
            let list = changed.all.map { "\($0.knob + 1) \($0.control.name)" }.joined(separator: " | ")
            print("Instrument: knobs assigned: \(list.isEmpty ? "none" : list) (LEARN \(isLearning ? "on" : "off"))")
            fflush(stdout)
            saveKnobs()
        }
        player.setAssignments(changed)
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

    /// Loads the saved setup when the app opens, unless it ended while loading it last time.
    func openSaved() {
        if isHeld {
            print("Not loading \(name): the app last ended while it was loading")
            fflush(stdout)
        } else if owner == .instruments {
            loadChosen()
        }
    }

    /// Activates the chosen instrument, or loads one again that stopped, and takes PLUGIN mode for it.
    func load() {
        guard setup.instrument != nil else { return }
        setOwner(.instruments)
        loadChosen()
    }

    private func loadChosen() {
        isHeld = false
        guard setup.instrument != nil else { return }
        // Without the mark there is only no protection the next time.
        try? store.beginLoading()
        player.setAssignments(assignments)
        if needsReload { player.reload(setup) } else { player.load(setup) }
    }

    /// Lets the instrument go and keeps it chosen, so that activating it brings it back as it was, and gives PLUGIN mode to
    /// the program on the app's port. It stays that way when the app opens again (Adam, 2026-12-26). Also for one that
    /// stopped by itself or didn't load. None, among the instruments, is for having no instrument.
    func unload() {
        // Also one that waits for the user because the app quit while loading it.
        guard owner == .instruments else { return }
        setOwner(.program)
        close()
    }

    /// Loads the setup's instrument as it opens the first time, and sets its saved sound aside.
    func loadWithoutSound() {
        store.discardState(in: &setup)
        save()
        load()
    }

    private func statusChanged(_ new: InstrumentStatus) {
        let old = status
        status = new
        switch new.phase {
        case .loaded, .failed: store.endLoading()
        default: break
        }
        if new.phase != old.phase || new.macroCount != old.macroCount {
            if new.phase != .loaded, new.phase != .notResponding {
                (presetName, labels) = (nil, [])
                setLearning(false)
            }
            layout = player.layout
            showOnRotoControl()
            updateDock()
            // LEARN stays on at the Roto-Control while an instrument is loaded in place of another.
            if new.phase == .loaded { setLearning(deviceIsLearning) }
        }
    }

    /// Lets the instrument go, keeping its state.
    private func close() {
        player.settle()
        if status.phase == .loading { store.endLoading() }
        player.unload()
    }

    /// Saves and lets the instrument go, for quitting. A setup still loading keeps its mark.
    func quit() {
        player.settle()
        player.unload()
    }

    // MARK: Settings, each taking effect at once

    private func setOwner(_ new: RotoPluginModeOwner) {
        guard new != owner else { return }
        owner = new
        UserDefaults.standard.set(new.rawValue, forKey: Self.ownerKey)
        // The page stops learning when it loses PLUGIN mode, and says nothing of it.
        deviceTurnedLearning(false)
        link.engine?.setPluginModeOwner(new)
    }

    func choose(_ instrument: InstrumentID?) {
        guard instrument != setup.instrument else { return }
        close()
        isHeld = false
        let last = name
        do {
            try store.choose(instrument, in: &setup)
            soundProblem = nil
        } catch {
            soundProblem = "The last sound of \(last) couldn’t be saved: \(error.localizedDescription)"
        }
        remember(instrument)
        save()
        // They were another instrument's knobs.
        knobUndo.removeAllActions()
        if instrument == nil { setOwner(.program) } else { load() }
        // Only here, so that no window opens by itself when the app opens or an instrument is activated.
        if opensWindow { player.showWindow() }
    }

    /// Whether choosing an instrument opens its window, for a checkbox.
    var opensWindowOnChoice: Binding<Bool> {
        Binding(get: { self.opensWindow }, set: {
            self.opensWindow = $0
            UserDefaults.standard.set($0, forKey: Self.opensWindowKey)
        })
    }

    /// Changes the output, the buffer, or the keyboards.
    func change(_ edit: (inout InstrumentSetup) -> Void) {
        edit(&setup)
        save()
        player.update(setup)
    }

    func showWindow() { player.showWindow() }

    /// Puts the app in the Dock and in Command-Tab while an instrument is loaded, with its window open or not (Adam,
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

    func restartAudio() { player.restartAudio() }

    private func save() {
        do {
            try store.save(setup)
            fileProblem = nil
        } catch {
            fileProblem = "The instrument setup couldn’t be saved: \(error.localizedDescription)"
        }
    }
}

// MARK: - Menu

/// The menu's status line for the instrument.
struct InstrumentStatusLine: View {
    @ObservedObject var instruments: InstrumentController

    var body: some View {
        if instruments.setup.instrument != nil {
            Text("\(instruments.name): \(state)")
        }
    }

    private var state: String {
        switch instruments.status.phase {
        case .none: return "Inactive"
        case .loading: return "Activating"
        case .loaded: return instruments.status.audioProblem == nil ? "Active" : "No Sound"
        case .notResponding: return "Not Responding"
        case .ended: return "Quit Unexpectedly"
        case .failed: return "Couldn’t Load"
        }
    }
}

/// The Window menu's item for the instrument's window, titled with its name and there whether the window is open or
/// not. Apple's HIG (The menu bar) has windows in the Window menu, not in View (Adam, 2026-12-26).
struct InstrumentWindowItem: View {
    @ObservedObject var instruments: InstrumentController

    var body: some View {
        if instruments.setup.instrument != nil {
            Button(instruments.name) { instruments.showWindow() }
                .disabled(instruments.status.phase != .loaded)
        }
    }
}

/// Choosing an instrument, and activating or deactivating the chosen one: in the menu-bar icon's menu and in the menu
/// bar's Instrument menu. Activate and Deactivate are Bitwig Studio's words for what stops running and keeps its place and
/// settings (Adam, 2026-12-26). They say "Instrument", since "Deactivate Pigments" could be read as giving up its license.
struct InstrumentActions: View {
    @ObservedObject var instruments: InstrumentController

    var body: some View {
        // The makers are a second level of submenus, which Apple's HIG (Menus) advises against. Adam
        // chose it (2026-12-23): opening Settings to change instruments while playing is slower.
        Menu("Choose Instrument") {
            InstrumentChoices(instruments: instruments)
        }
        // One that stopped by itself or didn't load is brought back by Reload Instrument, and can be deactivated, which gives
        // PLUGIN mode to a DAW.
        Button(instruments.isWanted ? "Deactivate Instrument" : "Activate Instrument") {
            if instruments.isWanted { instruments.unload() } else { instruments.load() }
        }
        .disabled(instruments.setup.instrument == nil)
    }
}

/// Reload Instrument: for one that stopped by itself, doesn't respond, or didn't load (Adam, 2026-12-26).
struct InstrumentReloadItem: View {
    @ObservedObject var instruments: InstrumentController

    var body: some View {
        Button("Reload Instrument") { instruments.load() }
            .disabled(!instruments.canLoad || !instruments.needsReload)
    }
}

/// The menu's items for the instrument, after the status lines. They keep their places, and Deactivate is not next to
/// Show, so that a slip while playing doesn't silence the instrument.
struct InstrumentMenuItems: View {
    @ObservedObject var instruments: InstrumentController

    var body: some View {
        // An instrument that needs reloading can't be shown, so Reload takes that place, under the status line that says why.
        if instruments.needsReload {
            InstrumentReloadItem(instruments: instruments)
        } else {
            Button("Show \(instruments.name)") { instruments.showWindow() }
                .disabled(instruments.status.phase != .loaded)
        }
        InstrumentActions(instruments: instruments)
        Divider()
    }
}

/// What a menu of instruments holds: the ones chosen last, all of them in a submenu for each maker, and
/// then "None", with a check mark at the chosen one.
private struct InstrumentChoices: View {
    @ObservedObject var instruments: InstrumentController

    var body: some View {
        if !recents.isEmpty {
            Section("Recent") {
                ForEach(recents, id: \.self) { choice($0.name, $0) }
            }
        }
        Section("All Instruments") {
            ForEach(makers, id: \.self) { maker in
                Menu(maker) {
                    ForEach((instruments.installed ?? []).filter { $0.maker == maker }, id: \.self) { choice($0.name, $0) }
                }
            }
        }
        // Last, since the pointer enters at the top and None silences the instrument.
        Divider()
        choice("None", nil)
    }

    private func choice(_ title: String, _ instrument: InstrumentID?) -> some View {
        Toggle(title, isOn: Binding(get: { instruments.setup.instrument == instrument }, set: { _ in instruments.choose(instrument) }))
    }

    /// The recent ones that are still installed, and the chosen one in any case.
    private var recents: [InstrumentID] {
        instruments.recents.filter { $0 == instruments.setup.instrument || instruments.installed?.contains($0) != false }
    }

    private var makers: [String] {
        var seen = Set<String>()
        return (instruments.installed ?? []).map(\.maker).filter { seen.insert($0).inserted }
    }
}

// MARK: - Settings

/// The Instruments tab: the instrument, its output, its knobs, and its keyboards. Each setting takes
/// effect at once.
struct InstrumentsView: View {
    @ObservedObject var instruments: InstrumentController
    @State private var devices: [AudioOutputDevice] = []
    @State private var systemDefault: AudioOutputDevice?
    @State private var keyboards: [KeyboardID] = []

    /// Devices are looked for again while the tab shows.
    private let refresh = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            box { instrument }
            if instruments.status.phase == .loaded { box { InstrumentKnobsView(instruments: instruments) } }
            box { keyboardList }
        }
        .padding(20)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: look)
        .onReceive(refresh) { _ in look() }
        .task { await instruments.findInstalled() }
        // What shows depends on all of these; the window follows its height.
        .onChange(of: instruments.status) { _ in fit() }
        .onChange(of: instruments.owner) { _ in fit() }
        .onChange(of: instruments.isHeld) { _ in fit() }
        .onChange(of: instruments.fileProblem) { _ in fit() }
        .onChange(of: instruments.soundProblem) { _ in fit() }
        .onChange(of: instruments.knobFileProblem) { _ in fit() }
        .onChange(of: instruments.layout) { _ in fit() }
        .onChange(of: shownKeyboards) { _ in fit() }
    }

    private func fit() { DispatchQueue.main.async { Windows.fitToContent("settings") } }

    private func look() {
        let found = AudioOutputDevice.all(), standard = AudioOutputDevice.systemDefault()
        let sources = KeyboardID.offered(ownPortName: BridgeSettings.defaultRotoHostPortName)
        if found != devices { devices = found }
        if standard != systemDefault { systemDefault = standard }
        if sources != keyboards { keyboards = sources }
    }

    private func box<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) { content() }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: The instrument and its output

    @ViewBuilder
    private var instrument: some View {
        Text("Instrument")
            .font(.headline)
        grid {
            row("Instrument") {
                HStack {
                    instrumentMenu
                    if instruments.canLoad {
                        Button(instruments.needsReload ? "Reload" : "Activate") { instruments.load() }
                            .fixedSize()
                    } else {
                        Button("Show Window") { instruments.showWindow() }
                            .disabled(instruments.status.phase != .loaded)
                            .fixedSize()
                    }
                    if instruments.owner == .instruments {
                        // Apart from the others, so that a slip while playing doesn't silence the instrument.
                        Spacer(minLength: 24)
                        Button("Deactivate") { instruments.unload() }
                            .fixedSize()
                    }
                }
                // As wide as the box allows: left to itself, the grid gives this column half its width, which cuts the buttons off.
                .frame(width: 380, alignment: .leading)
            }
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                Toggle("Open the instrument’s window when you choose it", isOn: instruments.opensWindowOnChoice)
            }
            row("Output device") {
                Picker("Output device", selection: device) {
                    Text("System output" + (systemDefault.map { " (\($0.name))" } ?? "")).tag(String?.none)
                    if let uid = instruments.setup.outputUID, !devices.contains(where: { $0.uid == uid }) {
                        Text("\(instruments.setup.outputName ?? "Device") (not connected)").tag(String?.some(uid))
                    }
                    ForEach(devices, id: \.uid) { Text($0.name).tag(String?.some($0.uid)) }
                }
            }
            row("Output channels") {
                Picker("Output channels", selection: Binding(get: { instruments.setup.firstOutput }, set: { pair in instruments.change { $0.firstOutput = pair } })) {
                    ForEach(pairs, id: \.self) { Text("\($0)–\($0 + 1)").tag($0) }
                }
                .fixedSize()
            }
            row("Buffer size") {
                Picker("Buffer size", selection: Binding(get: { instruments.setup.bufferSize }, set: { size in instruments.change { $0.bufferSize = size } })) {
                    ForEach(bufferSizes, id: \.self) { Text("\($0) samples").tag($0) }
                }
                .fixedSize()
            }
            row("Audio") {
                Button("Restart Audio") { instruments.restartAudio() }
                    .disabled(instruments.status.phase != .loaded)
            }
        }
        if let state { note(state.text, isProblem: state.isProblem) }
        if instruments.owner == .program {
            note("While no instrument is active, Bitwig Studio can use the Roto-Control’s PLUGIN mode. In Bitwig Studio, choose “\(BridgeSettings.defaultRotoHostPortName)” as the MIDI input and output of its Roto-Control controller.")
        }
        if instruments.canLoadWithoutSound {
            // Reload where the button beside the instrument says Reload.
            let verb = instruments.needsReload ? "Reload" : "Activate"
            note("If \(instruments.name) doesn’t load with its saved sound, \(verb.lowercased()) it without that sound. The saved sound is then set aside.")
            Button("\(verb) Without Saved Sound") { instruments.loadWithoutSound() }
        }
        if let problem = instruments.fileProblem { note(problem, isProblem: true) }
        if let problem = instruments.soundProblem { note(problem, isProblem: true) }
        if let problem = instruments.knobFileProblem { note(problem, isProblem: true) }
    }

    private var instrumentMenu: some View {
        Menu(instruments.setup.instrument?.name ?? "None") { InstrumentChoices(instruments: instruments) }
            .accessibilityLabel("Instrument")
            .accessibilityValue(instruments.setup.instrument?.name ?? "None")
    }

    private var chosenDevice: AudioOutputDevice? {
        guard let uid = instruments.setup.outputUID else { return systemDefault }
        return devices.first { $0.uid == uid }
    }

    private var device: Binding<String?> {
        Binding(get: { instruments.setup.outputUID }, set: { uid in
            let device = uid == nil ? systemDefault : devices.first { $0.uid == uid }
            instruments.change {
                $0.outputUID = uid
                $0.outputName = uid == nil ? nil : device?.name
                if let device, !device.pairs.contains($0.firstOutput) { $0.firstOutput = 1 }
            }
        })
    }

    /// The device's pairs of outputs, and the chosen one even while the device is away.
    private var pairs: [Int] {
        Set((chosenDevice?.pairs ?? []) + [instruments.setup.firstOutput]).sorted()
    }

    private var bufferSizes: [Int] {
        let sizes = InstrumentSetup.bufferSizes.filter { chosenDevice?.bufferRange.contains($0) ?? true }
        return Set(sizes + [instruments.setup.bufferSize]).sorted()
    }

    /// What the instrument is doing, where it isn't simply playing.
    private var state: (text: String, isProblem: Bool)? {
        let name = instruments.name
        if instruments.isHeld, instruments.owner == .instruments {
            return ("Performance Bridge quit while \(name) was loading, so \(name) wasn’t activated this time. To try again, click Activate. To let Bitwig Studio use PLUGIN mode, click Deactivate.", true)
        }
        switch instruments.status.phase {
        case .none: return nil
        case .loading: return ("Activating \(name)…", false)
        case .loaded: return instruments.status.audioProblem.map { ($0, true) }
        case .notResponding: return ("\(name) isn’t responding. Wait, or click Reload to bring it back as it was last saved.", true)
        case .ended: return ("\(name) quit unexpectedly. To bring it back as it was last saved, click Reload.", true)
        case .failed(let reason): return (reason, true)
        }
    }

    // MARK: Keyboards

    /// The keyboards that can be chosen: not the hardware controller the app is using.
    private var shownKeyboards: [KeyboardID] { keyboards.filter { !instruments.controllerSourceIDs.contains($0.uniqueID) } }

    @ViewBuilder
    private var keyboardList: some View {
        Text("MIDI Inputs")
            .font(.headline)
        if shownKeyboards.isEmpty {
            note("No MIDI input is connected.")
        } else {
            // In two columns, so that the window stays on a small screen.
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)], alignment: .leading, spacing: 6) {
                ForEach(shownKeyboards, id: \.uniqueID) { keyboard in
                    Toggle(keyboard.name, isOn: Binding(
                        get: { !instruments.setup.excludes(keyboard) },
                        set: { plays in instruments.change { $0.setPlays(plays, keyboard) } }))
                }
            }
        }
    }

    // MARK: Pieces

    private func grid<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) { content() }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        GridRow {
            Text(title)
                .frame(width: 120, alignment: .trailing)
            content()
                .labelsHidden()
        }
    }

    private func note(_ text: String, isProblem: Bool = false) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(isProblem ? Color.red : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
