import Foundation

#if os(macOS)
import AppKit
import AVFoundation

/// One instrument Audio Unit, loaded in a process of its own, played from MIDI keyboards through
/// its effects (`EffectPlayer`) to an audio device, with its window, its state, and what its knobs control. The app has one
/// for each instrument; what they share is in `PluginLoader` and `TempoKeeper`.
///
/// Used on the main thread. CoreMIDI's thread passes notes straight to the instrument, Core Audio's
/// renders, and a queue of its own reads what is on the knobs (`HostedKnobs`).
@MainActor
public final class InstrumentPlayer {
    /// How long the instrument's notices of a new preset must have stopped before its state is read.
    static let quietSeconds = 0.1

    /// What it is doing.
    public private(set) var status = InstrumentStatus() { didSet { if status != oldValue { onStatus?(status) } } }
    /// Called when `status` changes.
    public var onStatus: ((InstrumentStatus) -> Void)?
    /// Called with the preset's name and the knobs' names (`KnobAssignments.labels`) when either changes.
    public var onPreset: ((_ name: String?, _ labels: [String?]) -> Void)?
    /// Called with the plugin's state once a change to it has settled.
    public var onState: ((Data) -> Void)?
    /// Called when what the knobs control changes while an instrument is loaded, with the knobs' names.
    public var onLayout: ((_ layout: KnobLayout, _ labels: [String?]) -> Void)?
    /// Called with the control the user moved in the window, or in an effect's, after `waitForMove()`.
    public var onMoved: ((PluginControl) -> Void)?
    /// Called with the knobs' values (0–1) and texts and the layout's revision, on a queue of the knobs' own.
    /// Set it before `load`.
    public var onValues: (@Sendable ([Double], [String], Int) -> Void)?
    /// Called with an effect's state once a change to it has settled.
    public var onEffectState: ((_ effect: UUID, _ state: Data) -> Void)?
    /// What the app calls this instrument, for its window's title and the log; its own name if `nil`.
    public var title: String?
    /// Called with a line for a log.
    public var onLog: ((String) -> Void)?
    /// The port the app publishes, which never plays the instrument.
    public var ownPortName: String?
    /// Whether to ask macOS for a separate process; false only for comparing (`sbdev instrument`).
    public var asksForSeparateProcess = true
    /// Whether a stuck instrument's process may be ended; false only for checking what happens where it
    /// isn't known (`sbdev instrument`).
    public var endsStuckProcesses = true
    /// The volume, 1 or, for a silent check, 0.
    public var volume: Float = 1

    private var setup = InstrumentSetup()
    private var controllerSources: Set<Int32> = []
    private let tempo: TempoKeeper?
    private var plugin: LoadedPlugin?
    private var unit: AVAudioUnit? { plugin?.unit }
    /// The effects, in the setup's order.
    private var effects: [EffectPlayer] = []
    /// Effects taken out of the setup that the audio still runs through.
    private var leaving: [EffectPlayer] = []
    /// The effects the audio runs through.
    private var chain: [UUID] = []
    /// When what the audio should run through last changed.
    private var chainChanged = 0.0
    /// The effects that must still answer before the audio may be stopped; `nil` while none are asked.
    private var audioWaits: Set<ObjectIdentifier>?
    /// The effects that were asked. The audio starts with no other.
    private var audioAsked: Set<ObjectIdentifier> = []
    private var audio: InstrumentAudio?
    private var keyboards: KeyboardInput?
    private var knobs: HostedKnobs?
    /// What the knobs control.
    public private(set) var layout = KnobLayout()
    /// The controls that can be assigned, in the plugin's order, named as the plugin opened.
    public private(set) var controls: [PluginControl] = []
    private var assignments = KnobAssignments()
    private var parameters: [UInt64: AUParameter] = [:]
    private var controlsByNumber: [UInt64: PluginControl] = [:]
    /// The macros on the knobs now and, for an instrument with parts (Analog Lab V), those to choose from.
    private var macroParameters: [AUParameter] = []
    private var partMacros: (first: [AUParameter], both: [AUParameter], second: [AUParameter])?
    private var detector = MoveDetector()
    private var watchesMoves = false
    private var isFast = false
    private let effectValues = EffectValues()
    private var window: PluginWindow?
    private var wantsWindow = false
    /// Where the top left corner of the window was if it was open when the last instrument was let go, for `reload(_:)`.
    private var lastCorner: NSPoint?
    /// Where the next window opens; in the middle of the screen if `nil`.
    private var opensAt: NSPoint?
    /// Counts loads, so that what arrives late for an earlier one is dropped.
    private var generation = 0
    private var listener: PluginListener?
    private var watch: ProcessWatch?
    private var activity: NSObjectProtocol?
    private var timer: Timer?
    private var schedule = SaveSchedule()
    private var savedState: Data?
    private var firstNotice: Double?
    private var notices = 0
    private var pluginNames = HostedKnobs.Names(macros: [], controls: [:])
    private var statePreset: InstrumentStatePreset?
    private var shownPreset: (name: String?, labels: [String?])?
    private var overloadsLogged: UInt64 = 0
    private var overloadsBefore: UInt64 = 0
    private var lastAudioTry = 0.0
    /// Where this instrument is asked for its state: a new queue for each, since one may be stuck.
    private var stateQueue = DispatchQueue(label: "Performance Bridge instrument state", qos: .userInitiated)
    /// When the question it hasn't answered yet was asked.
    private var askedAt: Double?
    private var waiting: Reading?
    /// Why the instrument may have ended, until its answer says.
    private var endCause: String?
    /// Whether its state holds a preset with a name and labels, as Arturia's instruments' does.
    private var stateHasPreset = false
    /// Whether a preset change may come without a notice, as Airteq's has been observed to, so that the state
    /// is looked at while the window is open.
    private var looksForPresets = false
    private var lastLook = 0.0
    private var abandonsUnit = false
    /// The audio of instruments that don't answer and were left as they are: stopping it could make the app wait.
    private static var abandonedAudio: [InstrumentAudio] = []
    /// Whether the instrument is a version 3 Audio Unit, as macOS lists it. The loaded copy's own flags don't
    /// say: Pigments, a version 2 one, has been observed to be marked as version 3 once in a separate process.
    private var isVersion3 = false
    /// Whether the saved state is being restored.
    private var isRestoring = false
    /// Whether the audio is to be started once the instrument has answered.
    private var wantsAudio = false
    /// The plugin's notices that a parameter has changed.
    private var changes = ChangeNotes()
    /// How often the state is looked at for a preset that came without a notice.
    private static let lookSeconds = 1.0
    /// How long an instrument may take to answer before the user is told.
    static let answerSeconds = 10.0
    /// The same, which a test can shorten.
    var answerSeconds = InstrumentPlayer.answerSeconds
    /// How long it may take while it is being closed.
    nonisolated static let closingSeconds = 3.0
    /// How long all of `count` plugins asked at once may take then: macOS may run several in one process, which answers them one after
    /// another.
    nonisolated static func closingSeconds(for count: Int) -> Double { min(max(closingSeconds, Double(count) * 0.5), 10) }
    /// How long the audio runs on without an effect that is ready while others are still being loaded.
    private static let chainSeconds = 5.0

    private var isLoaded: Bool { status.phase == .loaded || status.phase == .notResponding }

    /// Makes a player with nothing loaded, whose plugins are told the tempo that `tempo` keeps, or none.
    public init(tempo: TempoKeeper? = nil) { self.tempo = tempo }

    /// Seconds of the system's uptime.
    nonisolated static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    /// A line for the log, with the instrument's name, since there may be several.
    private func log(_ text: String) {
        onLog?(Self.clock.string(from: Date()) + "  Instrument" + ((title ?? setup.instrument?.name).map { " (\($0))" } ?? "") + ": " + text)
    }

    /// The instrument Audio Units installed on this Mac, by maker and name. Slow the first time, and
    /// callable from any thread.
    public nonisolated static func installed() -> [InstrumentID] { installed([kAudioUnitType_MusicDevice]) }

    /// The effect Audio Units installed on this Mac, likewise: also those that can be played or controlled by MIDI, which gets
    /// none here.
    public nonisolated static func installedEffects() -> [InstrumentID] { installed([kAudioUnitType_Effect, kAudioUnitType_MusicEffect]) }

    private nonisolated static func installed(_ types: [OSType]) -> [InstrumentID] {
        types.flatMap { type in
            AVAudioUnitComponentManager.shared().components(matching: AudioComponentDescription(
                componentType: type, componentSubType: 0, componentManufacturer: 0, componentFlags: 0, componentFlagsMask: 0))
        }.map { component in
            let code = component.audioComponentDescription
            return InstrumentID(type: code.componentType, subtype: code.componentSubType, manufacturer: code.componentManufacturer,
                                name: component.name, maker: component.manufacturerName)
        }.sorted { ($0.maker.lowercased(), $0.name.lowercased()) < ($1.maker.lowercased(), $1.name.lowercased()) }
    }

    // MARK: Loading

    /// Loads the setup's instrument, in place of any loaded before, restores its state, and starts the
    /// audio and the keyboards. `status` says how it went.
    public func load(_ setup: InstrumentSetup) {
        unload()
        // The window's place is only for the instrument it showed.
        if setup.instrument != self.setup.instrument { lastCorner = nil }
        guard let instrument = setup.instrument else { return }
        self.setup = setup
        savedState = setup.state
        var next = InstrumentStatus()
        next.phase = .loading
        next.name = instrument.name
        status = next
        guard let component = PluginLoader.component(for: instrument) else {
            return fail("\(instrument.name) isn’t installed on this Mac.")
        }
        isVersion3 = component.audioComponentDescription.componentFlags & AudioComponentFlags.isV3AudioUnit.rawValue != 0
        log("loading \(component.manufacturerName) \(component.name) \(component.versionString)")
        // A menu-bar app is otherwise slowed down by macOS while it is in the background.
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Playing an instrument")
        let load = generation
        PluginLoader.shared.load(instrument, isSeparate: asksForSeparateProcess, isWanted: { [weak self] in load == self?.generation },
                                 log: { [weak self] in self?.log($0) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let plugin): loaded(plugin)
            case .failure(let problem): fail(problem.text)
            }
        }
        // Behind the instrument in the loader's line.
        effects = setup.effects.map(makeEffect)
        effects.forEach { $0.load() }
        status.effects = effects.map(\.status)
    }

    /// Loads the setup's instrument again after it stopped by itself, stopped answering, or didn't load, and opens its
    /// window where it was if it was open then.
    public func reload(_ setup: InstrumentSetup) {
        load(setup)
        guard status.phase == .loading, let lastCorner else { return }
        (wantsWindow, opensAt) = (true, lastCorner)
    }

    private func fail(_ reason: String) {
        log(reason)
        let name = status.name
        unload()
        var next = InstrumentStatus()
        next.name = name
        next.phase = .failed(reason)
        status = next
    }

    private func loaded(_ loaded: LoadedPlugin) {
        plugin = loaded
        let unit = loaded.unit, plugin = unit.auAudioUnit
        watchProcess(loaded)
        // Looked for before the state is restored: a restored preset has been observed to give the
        // macros names of its own (docs/INSTRUMENT-HOST.md).
        let parameters = plugin.parameterTree?.allParameters ?? []
        let names = parameters.map(\.displayName)
        let found = InstrumentMacros.indices(in: names).map { parameters[$0] }
        partMacros = InstrumentMacros.parts(in: names).map { parts in
            (found, parts.both.map { parameters[$0] }, Array(parameters[parts.second]))
        }
        // The controls are named then too, so that the names kept with assignments are never a preset's.
        // One that a host can't write, e.g., Pigments' "Next Preset", isn't offered.
        controls = parameters.filter { $0.flags.contains(.flag_IsWritable) }.map { PluginControl(number: $0.address, name: $0.displayName) }
        controlsByNumber = Dictionary(controls.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
        self.parameters = Dictionary(parameters.map { ($0.address, $0) }, uniquingKeysWith: { first, _ in first })
        macroParameters = found
        let count = parameters.count
        // Away from the main thread, as when it is asked for its state: a plugin that is busy or stuck may
        // not answer. In the app's own process (only for comparing) it is restored where a host usually does.
        let load = generation, number = loaded.load, box = RestoreBox(state: PluginState(unit: unit, isVersion3: isVersion3), parameters: found)
        let state = setup.state, changes = changes, onPreset = presetNoted()
        isRestoring = true
        let restoredHere = plugin.isLoadedInProcess ? state.map(box.state.restore) : nil
        stateQueue.async { [weak self] in
            let restored = restoredHere ?? state.map(box.state.restore)
            // Only now, so that restoring the state isn't taken for a change.
            let ready = ReadyPlugin(box.state, PluginListener(box.state.unit, changes: changes, onPreset: onPreset))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, load == self.generation else {
                        ready.listener.stop()
                        return PluginLoader.shared.answered(number)
                    }
                    self.isRestoring = false
                    if let state, let restored { self.log(restored ? "restored its state (\(state.count) bytes)" : "its saved state could not be read") }
                    if self.status.phase == .notResponding {
                        self.log("it answers again")
                        self.status.phase = .loading
                    }
                    self.start(ready, box.parameters, parameterCount: count)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + answerSeconds) {
            MainActor.assumeIsolated {
                guard load == self.generation, self.isRestoring else { return }
                self.log("NOT RESPONDING: it isn’t ready after \(Int(self.answerSeconds)) s")
                self.status.phase = .notResponding
            }
        }
    }

    /// What restoring the state takes along away from the main thread.
    private struct RestoreBox: @unchecked Sendable {
        let state: PluginState
        let parameters: [AUParameter]
    }

    /// What a plugin is asked for away from the main thread before it is used: when its state has just been restored it reports
    /// the most changes, which is when the app has frozen as it added a listener (docs/INSTRUMENT-HOST.md, section 3).
    private struct ReadyPlugin: @unchecked Sendable {
        let unit: AVAudioUnit
        let listener: PluginListener
        let setParameter: AUScheduleParameterBlock
        /// Asked for before the audio starts, as Apple's header for it says to.
        let sendMIDI: AUScheduleMIDIEventBlock?

        init(_ source: PluginState, _ listener: PluginListener) {
            (unit, self.listener) = (source.unit, listener)
            listener.waitUntilAdded()
            (setParameter, sendMIDI) = (unit.auAudioUnit.scheduleParameterBlock, unit.auAudioUnit.scheduleMIDIEventBlock)
            _ = source.answer(isNameOnly: true)
        }
    }

    /// Starts the audio, the keyboards, and the macros of an instrument whose state has been restored.
    private func start(_ ready: ReadyPlugin, _ found: [AUParameter], parameterCount: Int) {
        listener = ready.listener
        // A load counts as a preset change: what the plugin reports as it settles wasn't moved by hand.
        detector.presetChanged(now: Self.now())
        let knobs = HostedKnobs(unit: ready.unit, macros: found, parts: partMacros.map { ($0.both, $0.second) },
                                isVersion3: isVersion3,
                                schedule: ready.setParameter)
        knobs.setFast(isFast)
        self.knobs = knobs
        layOut(macroCount: found.count)
        var next = status
        next.phase = .loaded
        next.macroCount = found.count
        next.hasWindowKnobs = partMacros != nil && found.count > 4
        next.isSeparate = !ready.unit.auAudioUnit.isLoadedInProcess
        // At once if no effect has loaded yet, and otherwise as soon as those that have answer.
        wantsAudio = true
        askEffects()
        (next.audioProblem, next.effects) = (status.audioProblem, status.effects)
        startKeyboards(ready.sendMIDI)
        log("loaded in \(next.isSeparate ? "a process of its own" : "the app’s own process"); \(parameterCount) parameters, \(found.count) macros")
        status = next
        let load = generation, onValues = onValues, effectValues = effectValues
        knobs.start(onValues: { values, texts, revision in
            guard let all = effectValues.merged(values, texts, revision: revision, now: Self.now()) else { return }
            onValues?(all.values, all.texts, revision)
        }, onNames: { [weak self] names in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, load == self.generation else { return }
                    self.take(names)
                    self.showPreset(cause: "the plugin’s names")
                }
            }
        })
        read(Reading(cause: "loaded"))
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        // Common modes, so that it runs while a control in the window is held too.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        if wantsWindow { showWindow() }
    }

    /// Stops the sound and lets the instrument go. Unsaved changes are lost: call `settle()` first.
    public func unload() {
        if status.phase == .notResponding || isRestoring { endStuckProcess() }
        // An effect in the audio that doesn't answer keeps the audio, and with it the instrument.
        let stuck = audio == nil ? [] : running.filter { !$0.canClose() }
        if !stuck.isEmpty, let unit, !abandonsUnit {
            log("left as it is, since an effect doesn’t answer")
            PluginLoader.shared.keep(unit)
            abandonsUnit = true
        }
        generation += 1
        timer?.invalidate()
        timer = nil
        if let keyboards {
            keyboards.report.forEach { log("MIDI from " + $0) }
            if !keyboards.close(), !abandonsUnit {
                log("NOT RESPONDING: it hasn’t taken a MIDI message")
                endStuckProcess()
            }
        }
        keyboards = nil
        knobs?.close()
        knobs = nil
        stopWatchingMoves()
        detector = MoveDetector()
        layout = KnobLayout(revision: layout.revision + 1)
        (controls, controlsByNumber, parameters, macroParameters, partMacros) = ([], [:], [:], [], nil)
        if abandonsUnit, let audio {
            log("audio left behind: " + audio.report)
            audio.abandon { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.log("the audio left behind has stopped") } }
            }
            Self.abandonedAudio.append(audio)
            self.audio = nil
        } else {
            stopAudio()
        }
        (overloadsLogged, overloadsBefore) = (0, 0)
        listener?.stop()
        listener = nil
        watch?.stop()
        watch = nil
        (effects + leaving).forEach { $0.close() }
        (effects, leaving, chain, audioWaits) = ([], [], [], nil)
        // Kept through a load that fails, or that stops answering before its window is made, so that the next try opens the window too.
        let corner = window?.close()
        if isLoaded, opensAt == nil { lastCorner = corner }
        (opensAt, window, wantsWindow) = (nil, nil, false)
        if let plugin { PluginLoader.shared.released(plugin.load) }
        plugin = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        schedule = SaveSchedule()
        firstNotice = nil
        pluginNames = HostedKnobs.Names(macros: [], controls: [:])
        statePreset = nil
        shownPreset = nil
        stateQueue = DispatchQueue(label: "Performance Bridge instrument state", qos: .userInitiated)
        (askedAt, waiting, endCause, stateHasPreset, looksForPresets, abandonsUnit) = (nil, nil, nil, false, false, false)
        (isRestoring, wantsAudio, changes) = (false, false, ChangeNotes())
        status = InstrumentStatus()
    }

    // MARK: The instrument's process

    private func watchProcess(_ plugin: LoadedPlugin) {
        watch = ProcessWatch(plugin.processes, isVersion3: isVersion3) { [weak self] in self?.checkEnded($0) }
        log("its process: " + (plugin.processes.isEmpty ? "not found, so only macOS’s notice says if it ends" : plugin.processes.sorted().map(String.init).joined(separator: ", ")))
    }

    /// Asks the instrument whether the process that ended was its own (`ProcessWatch`).
    private func checkEnded(_ cause: String) {
        endCause = cause
        // While it is still loading, the first question after that finds out.
        guard isLoaded, !isRestoring else { return }
        read(Reading(cause: cause))
    }

    private func ended(_ cause: String) {
        let name = status.name
        log("STOPPED: \(cause)")
        // The effects are still there, and are let go with it.
        Self.wait(for: effects.compactMap { $0.askToSettle() })
        unload()
        var next = InstrumentStatus()
        next.name = name
        next.phase = .ended
        status = next
    }

    /// Ends the process of an instrument that has stopped answering, if that is known for certain. Either way what the app
    /// holds of it is left as it is: with its process gone, a call to it could still wait for one that is stuck in the app itself.
    private func endStuckProcess() {
        guard let plugin else { return }
        // Only version 2 instruments have been seen in a process of the kind looked for, so none is ended for a version 3 one.
        if let pid = PluginLoader.shared.endStuck(plugin, mayEnd: endsStuckProcesses && !isVersion3) {
            log("ended its process, \(pid), which didn’t answer")
        } else {
            log("its process isn’t known, so it is left as it is")
        }
        abandonsUnit = true
    }

    // MARK: Audio and keyboards

    /// Takes up changed settings for the output, the buffer, the keyboards, and the effects. The instrument stays.
    public func update(_ setup: InstrumentSetup) {
        let old = self.setup
        self.setup.outputUID = setup.outputUID
        self.setup.outputName = setup.outputName
        self.setup.firstOutput = setup.firstOutput
        self.setup.bufferSize = setup.bufferSize
        self.setup.excludedKeyboards = setup.excludedKeyboards
        self.setup.clockUse = setup.clockUse
        if old.clockUse != setup.clockUse { audio?.setClockUse(setup.clockUse) }
        self.setup.effects = setup.effects
        guard status.phase == .loading || isLoaded else { return }
        takeEffects()
        guard isLoaded else { return }
        if old.outputUID != setup.outputUID || old.firstOutput != setup.firstOutput || old.bufferSize != setup.bufferSize { startAudioOnceAnswered("new output settings") }
        if old.excludedKeyboards != setup.excludedKeyboards { keyboards?.setPlays(plays) }
    }

    /// Takes the unique IDs of the MIDI sources in use for the app's hardware controller, which don't
    /// play the instrument.
    public func setControllerSources(_ ids: Set<Int32>) {
        guard ids != controllerSources else { return }
        controllerSources = ids
        keyboards?.setPlays(plays)
    }

    private var plays: (KeyboardID) -> Bool {
        let setup = setup, own = ownPortName, taken = controllerSources
        return { KeyboardMessages.isOffered($0.name, ownPortName: own) && !taken.contains($0.uniqueID) && !setup.excludes($0) }
    }

    private func startKeyboards(_ send: AUScheduleMIDIEventBlock?) {
        guard let send else { return log("it takes no MIDI") }
        keyboards = KeyboardInput(plays: plays, send: { bytes, count in send(AUEventSampleTimeImmediate, 0, count, bytes) },
                                  log: { [weak self] line in MainActor.assumeIsolated { self?.log(line) } })
    }

    /// Stops the audio and starts it again on the same output. The instrument stays as it is.
    public func restartAudio() {
        guard status.phase == .loaded else { return }
        log("restarting the audio")
        startAudioOnceAnswered("restarting the audio")
    }

    /// Starts the audio again once the instrument has answered a question: the audio engine waits for the
    /// instrument when it stops and starts, and one that is stuck would make the app wait too. One that
    /// doesn't answer is said not to respond.
    private func startAudioOnceAnswered(_ cause: String) {
        wantsAudio = true
        read(Reading(cause: cause, isNameOnly: true, isCheck: true))
    }

    /// The effects the audio runs through. One that was reloaded is among them until the audio starts again, not its new copy.
    private var running: [EffectPlayer] {
        leaving + effects.filter { effect in chain.contains(effect.id) && !leaving.contains { $0.id == effect.id } }
    }

    /// The effects the audio should run through now. One that has stopped answering doesn't join it, but stays if it is there.
    private var wanted: [EffectPlayer] {
        effects.filter { effect in effect.isInChain && (effect.answers || running.contains { $0 === effect }) }
    }

    /// The instrument has answered. The effects that the audio runs through, and those that are to join it, must too, for the same reason.
    private func askEffects() {
        guard audioWaits == nil else { return }
        let running = running.filter(\.isReady), asked = running + wanted.filter { new in !running.contains { $0 === new } }
        audioWaits = Set(asked.map(ObjectIdentifier.init))
        audioAsked = audioWaits ?? []
        for effect in asked { effect.check { [weak self] in self?.effectAnswered(effect) } }
        effectAnswered(nil)
    }

    /// An effect has answered, or has gone and won't.
    private func effectAnswered(_ effect: EffectPlayer?) {
        guard var waits = audioWaits else { return }
        if let effect { waits.remove(ObjectIdentifier(effect)) }
        audioWaits = waits.isEmpty ? nil : waits
        // An instrument that has stopped answering meanwhile is asked again once it answers.
        guard waits.isEmpty, wantsAudio, status.phase != .notResponding else { return }
        wantsAudio = false
        startAudio()
        // One may have become ready since the others were asked.
        takeChain()
    }

    private func startAudio() {
        guard let unit else { return }
        lastAudioTry = Self.now()
        stopAudio()
        // Nothing runs through these any more.
        leaving.forEach { $0.close() }
        leaving = []
        let inChain = wanted.filter { audioAsked.contains(ObjectIdentifier($0)) }
        // Also where the audio can't start, since it is then tried again every 2 s anyway.
        chain = inChain.map(\.id)
        do {
            let audio = try InstrumentAudio(instrument: unit, effects: inChain.compactMap { effect in effect.unit.map { (effect.id, $0) } }, tempo: tempo?.shared, clockUse: setup.clockUse,
                                            uid: setup.outputUID, missingName: setup.outputName,
                                            firstOutput: setup.firstOutput, bufferSize: setup.bufferSize, volume: volume) { [weak self] in
                // The engine has stopped itself. A little later, so that several changes count as one.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { MainActor.assumeIsolated { self?.checkAudio() } }
            }
            self.audio = audio
            status.audioProblem = nil
            // The end of a note may have been lost while there was no audio, also where the output was gone for a while.
            keyboards?.stopNotes()
            log("audio started: \"\(audio.device.name)\", outputs \(setup.firstOutput)-\(setup.firstOutput + 1) of \(audio.device.channels), "
                + "\(Int(audio.sampleRate)) Hz, buffer \(setup.bufferSize)" + (audio.hasBufferSize ? "" : " (not accepted by the device)")
                + (inChain.isEmpty ? "" : ", through " + inChain.filter { audio.refused[$0.id] == nil }.map(\.name).joined(separator: ", ")))
            chain.removeAll { audio.refused[$0] != nil }
            for effect in inChain {
                if let reason = audio.refused[effect.id] { effect.refuse(reason) }
            }
        } catch {
            let text = (error as? InstrumentAudioError)?.text ?? error.localizedDescription
            if status.audioProblem != text { log("no audio: \(text)") }
            status.audioProblem = text
        }
    }

    private func stopAudio() {
        guard let audio else { return }
        overloadsBefore += audio.now.overloads
        overloadsLogged = 0
        log("audio stopped: " + audio.report)
        audio.stop()
        self.audio = nil
    }

    private func checkAudio() {
        guard status.phase == .loaded, !wantsAudio else { return }
        guard let audio else { return startAudioOnceAnswered("no audio yet") }
        takeChain()
        guard !wantsAudio else { return }
        guard let reason = audio.reasonToRestart else { return }
        log(reason)
        startAudioOnceAnswered(reason)
    }

    private func tick() {
        let now = Self.now()
        if let audio, audio.now.overloads > overloadsLogged {
            log("AUDIO OVERLOAD: \(audio.now.overloads - overloadsLogged) new, \(overloadsBefore + audio.now.overloads) in all")
            overloadsLogged = audio.now.overloads
        }
        // An output that was missing or has gone is looked for every 2 s, and so is another default output.
        if now - lastAudioTry >= 2 {
            lastAudioTry = now
            checkAudio()
        }
        (effects + leaving).forEach { $0.tick(now: now, lastPlayed: keyboards?.lastNote) }
        let isLate = askedAt.map { now - $0 >= answerSeconds } ?? false
        if status.phase == .loaded, isLate || areKnobsLate {
            log("NOT RESPONDING: no answer for \(Int(answerSeconds)) s" + (isLate ? "" : " about its parameters"))
            status.phase = .notResponding
        } else if status.phase == .notResponding, askedAt == nil, !areKnobsLate {
            answersAgain()
            if wantsAudio { startAudioOnceAnswered("it answers again") }
        }
        takeChanges()
        if schedule.isDue(now: now, lastPlayed: keyboards?.lastNote) { read(Reading(cause: "settled", saves: true)) }
        if looksForPresets, askedAt == nil, now - lastLook >= Self.lookSeconds, window?.isVisible == true {
            lastLook = now
            read(Reading(cause: "a preset without a notice", isLook: true))
        }
        if let number = detector.result(now: now), let control = controlsByNumber[number] {
            log("MOVED: \(number) \"\(control.name)\"")
            onMoved?(control)
        }
    }

    /// Whether the plugin hasn't answered about its parameters for too long.
    private var areKnobsLate: Bool { (knobs?.silence(now: Self.now()) ?? 0) >= answerSeconds }

    private func answersAgain() {
        log("it answers again")
        status.phase = .loaded
    }

    /// Takes up what the plugin has said changed since the last time: the state is to be saved, and one of the
    /// controls may be the one the user moved.
    private func takeChanges() {
        let changed = changes.take()
        guard !changed.isEmpty else { return }
        schedule.changed(now: Self.now())
        for (number, time) in changed where controlsByNumber[number] != nil { detector.value(number, now: time) }
    }

    // MARK: Effects

    private func makeEffect(_ setup: EffectSetup) -> EffectPlayer {
        let effect = EffectPlayer(setup, isSeparate: asksForSeparateProcess, endsStuckProcesses: endsStuckProcesses)
        let id = effect.id
        effect.onLog = { [weak self] in self?.log($0) }
        effect.onState = { [weak self] state in
            guard let self else { return }
            if let place = self.setup.effects.firstIndex(where: { $0.id == id }) { self.setup.effects[place].state = state }
            onEffectState?(id, state)
        }
        effect.onChange = { [weak self, weak effect] in self?.effectChanged(effect) }
        effect.onMoved = { [weak self] in self?.onMoved?($0) }
        effect.onNames = { [weak self] in self?.showPreset(cause: "an effect’s names") }
        effect.onValues = { [effectValues] values, texts, revision in effectValues.take(values, texts, from: id, revision: revision) }
        effect.answerSeconds = answerSeconds
        if watchesMoves {
            effect.setWatchesMoves(true)
            effect.waitForMove()
        }
        return effect
    }

    /// Brings the effects in line with the setup.
    private func takeEffects() {
        let before = effects
        effects = setup.effects.map { new in
            guard let old = before.first(where: { $0.id == new.id && $0.plugin == new.effect }) else {
                let effect = makeEffect(new)
                effect.load()
                return effect
            }
            old.setOn(new.isOn)
            return old
        }
        for old in before where !effects.contains(where: { $0 === old }) {
            drop(old)
        }
        effectChanged(nil)
        leaving.forEach(leavingChanged)
    }

    /// Lets an effect go: at once, or, while the audio runs through it, once that has started again without it.
    private func drop(_ old: EffectPlayer) {
        // The one in the audio is the older copy, if there are two.
        guard audio != nil, chain.contains(old.id), !leaving.contains(where: { $0.id == old.id }) else {
            old.close()
            // It may have been asked before joining the audio.
            return effectAnswered(old)
        }
        old.retire { [weak self, weak old] in if let old { self?.leavingChanged(old) } }
        leaving.append(old)
    }

    /// One that the audio still runs through stopped by itself, or doesn't answer.
    private func leavingChanged(_ old: EffectPlayer) {
        guard leaving.contains(where: { $0 === old }) else { return }
        if old.isReady {
            guard old.status.phase == .notResponding else { return }
            // The audio that waits for it holds the instrument too, so all is loaded again.
            _ = old.canClose()
            return reloadAsItIs()
        }
        effectAnswered(old)
    }

    /// Loads all again without losing a change that hasn't been saved.
    func reloadAsItIs() {
        settle()
        reload(setup)
    }

    private func effectChanged(_ effect: EffectPlayer?) {
        status.effects = effects.map(\.status)
        chainChanged = Self.now()
        effects.forEach { $0.setFast(isFast) }
        // Its controls come and go with it.
        if knobs != nil, layOut(macroCount: status.macroCount) { showLayout() }
        // One that has gone gives no answer, and one that has stopped answering doesn't join the audio.
        if let effect, !effect.isReady || !effect.answers && !running.contains(where: { $0 === effect }) { effectAnswered(effect) }
        takeChain()
    }

    /// Starts the audio again where it doesn't run through the effects it should. Not after each one of several that are
    /// being loaded, since that stops the sound for a moment.
    private func takeChain() {
        guard status.phase == .loaded, audio != nil, !wantsAudio, !leaving.isEmpty || chain != wanted.map(\.id) else { return }
        guard !effects.contains(where: \.isLoading) || Self.now() - chainChanged >= Self.chainSeconds else { return }
        startAudioOnceAnswered("the effects changed")
    }

    /// Shows an effect's window in front, as soon as the effect has loaded.
    public func showEffectWindow(_ id: UUID) { effects.first { $0.id == id }?.showWindow() }

    /// Loads an effect again that stopped by itself, stopped answering, or didn't load.
    public func reloadEffect(_ id: UUID) {
        guard let place = effects.firstIndex(where: { $0.id == id }), let new = setup.effects.first(where: { $0.id == id }) else { return }
        let old = effects[place], effect = makeEffect(new)
        effects.remove(at: place)
        drop(old)
        effects.insert(effect, at: place)
        effect.load(corner: old.lastCorner)
        effectChanged(nil)
        leaving.forEach(leavingChanged)
    }

    // MARK: Knobs

    /// Sets what a knob (from 0) controls to a value from 0 to 1. A turn made with another `revision` of the
    /// layout is dropped, so that it can't move the control that came after.
    public func setKnob(_ knob: Int, to value: Double, revision: Int? = nil) {
        guard let number = knobs?.set(knob, to: value, revision: revision) else {
            _ = effects.contains { $0.setKnob(knob, to: value, revision: revision) }
            return
        }
        detector.didSet(number, now: Self.now())
        schedule.changed(now: Self.now())
    }

    /// Reads a control's value, from 0 to 1, away from the main thread, and hands it over on it, unless the
    /// instrument has been let go meanwhile.
    public func readValueAndName(of control: PluginControl, then: @escaping @MainActor @Sendable (Double, String) -> Void) {
        if let id = control.effect { effects.first { $0.id == id }?.readValueAndName(of: control, then: then); return }
        guard let parameter = parameters[control.number], let knobs else { return }
        let load = generation
        knobs.readFractionAndName(of: parameter) { [weak self] value, name in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { if let self, load == self.generation { then(value, name) } }
            }
        }
    }

    /// Whether the knobs are on the Roto-Control now, so that their values must be read often.
    public func setKnobsShown(_ shown: Bool) {
        isFast = shown
        knobs?.setFast(shown)
        effects.forEach { $0.setFast(shown) }
    }

    /// Takes the controls the user has assigned, for the instrument loaded now or the next one.
    public func setAssignments(_ new: KnobAssignments) {
        assignments = new
        guard knobs != nil else { return }
        layOut(macroCount: status.macroCount)
        showLayout()
    }

    private func showLayout() {
        let labels = labels
        shownPreset?.labels = labels
        onLayout?(layout, labels)
    }

    /// Takes the names the plugin gives now, and puts the other macros on the knobs where the preset has begun or
    /// ceased to use part 2.
    private func take(_ names: HostedKnobs.Names) {
        let before = pluginNames.areOfBothParts
        pluginNames = names
        guard let partMacros, names.areOfBothParts != before else { return }
        macroParameters = names.areOfBothParts ? partMacros.both : partMacros.first
        log("the preset has \(names.areOfBothParts ? "two parts" : "one part")")
        layOut(macroCount: status.macroCount)
        showLayout()
    }

    /// Works out what the knobs control, and returns whether that changed.
    @discardableResult
    private func layOut(macroCount: Int) -> Bool {
        let new = assignments.layout(macroCount: macroCount, controls: controls + effects.flatMap(\.controls), macroSet: pluginNames.areOfBothParts ? 1 : 0,
                                     revision: layout.revision)
        let hasChanged = new != layout
        guard hasChanged || new.contents.isEmpty else { return false }
        layout = new
        layout.revision += 1
        effectValues.setLayout(layout, now: Self.now())
        knobs?.setParameters(layout.contents.map { content in
            switch content {
            case .macro(let macro): return macroParameters[macro]
            case .control(let control): return control.effect == nil ? parameters[control.number] : nil
            case .empty, .missing: return nil
            }
        }, revision: layout.revision)
        effects.forEach { $0.setLayout(layout) }
        // Not those of an effect that isn't there now.
        let missing = layout.contents.filter { content in
            guard case .missing(let control) = content else { return false }
            return control.effect == nil || effects.contains { $0.id == control.effect && $0.answers }
        }.count
        if missing > 0 { log("\(missing) assigned control\(missing == 1 ? "" : "s") not found by number and name") }
        return hasChanged
    }

    /// The knobs' names, as things stand.
    private var labels: [String?] {
        let names = pluginNames.macros.isEmpty ? [String](repeating: "", count: status.macroCount) : pluginNames.macros
        let labels = statePreset?.macroLabels ?? []
        return assignments.labels(layout, macros: partMacros == nil ? InstrumentMacros.names(plugin: names, labels: labels)
                                      : InstrumentMacros.names(ofParts: names, areBoth: pluginNames.areOfBothParts, labels: labels),
                                  controls: pluginNames.controls, effects: Dictionary(effects.map { ($0.id, $0.controlNames) }, uniquingKeysWith: { first, _ in first }))
    }

    /// Watches which control the user takes hold of in the window, or in an effect's, while the Roto-Control is learning.
    public func setWatchesMoves(_ on: Bool) {
        stopWatchingMoves()
        watchesMoves = on
        effects.forEach { $0.setWatchesMoves(on) }
        guard on else { return }
        let load = generation
        listener?.setMoves { [weak self] moves in
            guard let self, load == generation else { return }
            detector.take(moves, of: controlsByNumber, now: Self.now())
        }
    }

    private func stopWatchingMoves() {
        watchesMoves = false
        detector.stop()
        listener?.setMoves(nil)
    }

    /// Waits for the user to move one control in the window or an effect's, and then calls `onMoved`.
    public func waitForMove() {
        // What moved before now isn't the control waited for.
        takeChanges()
        detector.start(now: Self.now())
        effects.forEach { $0.waitForMove() }
    }

    // MARK: The state and the preset

    /// What the plugin's notice of a new preset calls, on any thread. Pigments and Serum 2 have been observed to send it at each
    /// change made in their windows (docs/INSTRUMENT-HOST.md).
    private func presetNoted() -> @Sendable () -> Void {
        let load = generation
        return { [weak self] in
            let time = Self.now()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, load == self.generation, self.isLoaded else { return }
                    self.presetNotice(at: time)
                }
            }
        }
    }

    /// The instrument says that its preset has changed: reads it once the notices stop, and again 1 s
    /// later in case the state had not followed yet. The state is asked for this early only where it
    /// holds the preset's name and labels; the plugin may still be loading.
    private func presetNotice(at time: Double) {
        notices += 1
        detector.presetChanged(now: Self.now())
        let notice = notices, load = generation
        if firstNotice == nil {
            firstNotice = time
            log("PRESET CHANGE notice")
        }
        schedule.changed(now: Self.now())
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.quietSeconds) {
            MainActor.assumeIsolated {
                guard load == self.generation, notice == self.notices else { return }
                let first = self.firstNotice
                self.firstNotice = nil
                self.read(Reading(cause: "preset change", notice: first, isNameOnly: !self.stateHasPreset))
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            MainActor.assumeIsolated {
                guard load == self.generation, notice == self.notices else { return }
                self.read(Reading(cause: "1 s after a preset change", isNameOnly: !self.stateHasPreset))
            }
        }
    }

    /// One question to the instrument about its preset or state.
    private struct Reading {
        var cause: String
        /// Whether the state is also to be saved. A preset change is saved once it has settled, not when
        /// it is first read.
        var saves = false
        var notice: Double?
        /// Whether the preset's name is enough, without the state.
        var isNameOnly = false
        /// Whether this only looks for a new preset, and so says nothing where there is none.
        var isLook = false
        /// Whether this only finds out that the instrument answers.
        var isCheck = false
    }

    /// Asks the instrument, away from the main thread: a plugin that is busy or stuck may not answer, and
    /// the app must go on. Ctrl-E 1.1.5 has been observed never to answer when asked for its state 0.1 s
    /// after a preset change (docs/INSTRUMENT-HOST.md). A question that comes meanwhile waits.
    private func read(_ reading: Reading) {
        guard let unit, isLoaded else { return }
        guard askedAt == nil else {
            var next = reading
            next.saves = reading.saves || waiting?.saves ?? false
            next.isNameOnly = reading.isNameOnly && waiting?.isNameOnly ?? true
            next.isLook = false
            next.isCheck = reading.isCheck && waiting?.isCheck ?? true
            waiting = next
            return
        }
        askedAt = Self.now()
        if reading.saves { schedule.saved() }
        let load = generation, source = PluginState(unit: unit, isVersion3: isVersion3)
        // In the app's own process (only for comparing) it is asked where a host usually does.
        (status.isSeparate ? stateQueue : .main).async { [weak self] in
            let answer = source.answer(isNameOnly: reading.isNameOnly)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, load == self.generation else { return }
                    self.answered(reading, answer)
                }
            }
        }
    }

    private func answered(_ reading: Reading, _ answer: PluginAnswer) {
        askedAt = nil
        if status.phase == .notResponding, !areKnobsLate { answersAgain() }
        if let endCause, !reading.isNameOnly {
            guard answer.state != nil else { return ended(endCause) }
            log("\(endCause); the instrument still answers")
            self.endCause = nil
        }
        if !reading.isCheck { take(reading, answer) }
        if wantsAudio { askEffects() }
        if let next = waiting {
            waiting = nil
            read(next)
        }
    }

    /// Takes the preset's name and labels for the knobs and, if the reading `saves`, the state itself.
    private func take(_ reading: Reading, _ answer: PluginAnswer) {
        let took = String(format: "%.1f ms", answer.seconds * 1000)
        if reading.isNameOnly {
            statePreset = InstrumentStatePreset(name: answer.presetName, macroLabels: [])
            return showPreset(cause: reading.cause, notice: reading.notice)
        }
        guard let state = answer.state else { return log("state (\(reading.cause)): none given") }
        let found = PresetReaders.read(state), preset = found?.preset
        stateHasPreset = preset != nil
        // One state that isn't recognized doesn't end the looking.
        looksForPresets = looksForPresets || found?.missesNotices ?? false
        if reading.isLook {
            guard let preset, preset != statePreset else { return }
            schedule.changed(now: Self.now())
            // This preset came without a notice, so what moved with it wasn't moved by hand.
            detector.presetChanged(now: Self.now())
        }
        statePreset = preset ?? InstrumentStatePreset(name: answer.presetName, macroLabels: [])
        showPreset(cause: reading.cause, notice: reading.notice)
        guard reading.saves else { return log("state read in \(took) (\(reading.cause))") }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0) else {
            return log("state read in \(took) (\(reading.cause)), but it can’t be saved")
        }
        log("state read in \(took) (\(reading.cause)), \(data.count) bytes" + (data == savedState ? ", unchanged" : ""))
        guard data != savedState else { return }
        savedState = data
        setup.state = data
        onState?(data)
    }

    /// Hands over the state now, e.g., before the instrument is let go, as `settle(_:)` does for several.
    public func settle() { Self.settle([self]) }

    /// Hands over the states of instruments and their effects now, e.g., before quitting. All are asked at once and waited for
    /// together, but not for longer than `closingSeconds(for:)`: one that hasn't answered then is ended, and what was last saved stays.
    public static func settle(_ players: [InstrumentPlayer]) { wait(for: players.flatMap { $0.askToSettle() }) }

    private static func wait(for answers: [(DispatchTime) -> Void]) {
        let limit = DispatchTime.now() + closingSeconds(for: answers.count)
        answers.forEach { $0(limit) }
    }

    private func askToSettle() -> [(DispatchTime) -> Void] {
        var waits = effects.compactMap { $0.askToSettle() }
        // One that only its knobs wait for still gives its state.
        guard status.phase == .loaded || (status.phase == .notResponding && askedAt == nil && !isRestoring), let unit else { return waits }
        let source = PluginState(unit: unit, isVersion3: isVersion3), isSeparate = status.isSeparate, areKnobsFree = knobs?.ask()
        let wait = isSeparate ? source.ask(on: stateQueue) : { _ in source.answer(isNameOnly: false) }
        waits.append { [self] limit in
            guard let answer = wait(limit) else {
                log("NOT RESPONDING: no state in time while closing")
                status.phase = .notResponding
                return
            }
            take(Reading(cause: "closing", saves: true), answer)
            // Letting it go stops the audio engine, which could wait for a plugin that is stuck in a question about its parameters.
            if areKnobsFree?(limit) == false {
                if status.phase == .loaded { log("NOT RESPONDING: no answer about its parameters while closing") }
                status.phase = .notResponding
            } else if status.phase == .notResponding {
                answersAgain()
            }
        }
        return waits
    }

    private func showPreset(cause: String, notice: Double? = nil) {
        let labels = labels
        let name = statePreset?.name
        if let shownPreset, shownPreset.name == name, shownPreset.labels == labels { return }
        shownPreset = (name, labels)
        status.presetName = name
        onPreset?(name, labels)
        let after = notice.map { String(format: ", %.3f s after the notice", Self.now() - $0) } ?? ""
        log("preset \"\(name ?? "(no name)")\", knobs \(labels.map { $0 ?? "–" }.joined(separator: " | ")) (\(cause)\(after))")
    }

    // MARK: The window

    /// Shows the plugin's window in front and gives it the keyboard.
    public func showWindow() {
        guard status.phase == .loaded, let unit else {
            wantsWindow = status.phase == .loading
            return
        }
        wantsWindow = false
        let window = window ?? PluginWindow(unit: unit, title: title ?? status.name ?? "Instrument", corner: opensAt) { [weak self] in
            self?.schedule.changed(now: Self.now())
        }
        opensAt = nil
        self.window = window
        window.show()
    }

    // MARK: Stuck notes

    /// Silences the instrument: ends every note it was sent, and the pedals.
    public func stopNotes() {
        guard isLoaded, let keyboards else { return }
        keyboards.stopNotes()
        log("all notes stopped")
    }

    // MARK: Checks without anyone at the controls (`sbdev instrument`)

    /// Passes a channel message to the instrument, as a keyboard's would be.
    public func play(_ bytes: [UInt8]) {
        bytes.withUnsafeBufferPointer { buffer in
            guard let start = buffer.baseAddress else { return }
            unit?.auAudioUnit.scheduleMIDIEventBlock?(AUEventSampleTimeImmediate, 0, bytes.count, start)
        }
    }

    /// Reports the loudest sample of each buffer that leaves the instrument.
    public func measurePeak(_ report: @escaping @Sendable (Float) -> Void) { audio?.measurePeak(report) }

    /// The counts of the audio's run so far.
    public var audioReport: String { audio?.report ?? "no audio" }

    /// The processes the instrument runs in, as far as they were found.
    public var processIDs: [Int32] { (plugin?.processes ?? []).intersection(PluginProcess.running()).sorted() }
}

#else

/// One hosted instrument. Only implemented on macOS; elsewhere nothing loads.
public final class InstrumentPlayer {
    /// What it is doing: nothing, or that it can't load on this platform.
    public private(set) var status = InstrumentStatus()

    /// Makes a player.
    public init() {}

    /// No instruments on this platform.
    public static func installed() -> [InstrumentID] { [] }
    /// No effects on this platform.
    public static func installedEffects() -> [InstrumentID] { [] }

    /// Sets `status` to say that instruments load only on macOS.
    public func load(_ setup: InstrumentSetup) {
        status.name = setup.instrument?.name
        status.phase = .failed("Instruments can only be loaded on macOS.")
    }

    /// Forgets the instrument.
    public func unload() { status = InstrumentStatus() }
    /// Does the same as `load(_:)`.
    public func reload(_ setup: InstrumentSetup) { load(setup) }
}
#endif
