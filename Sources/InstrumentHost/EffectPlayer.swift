#if os(macOS)
import AVFoundation

/// One effect Audio Unit after an instrument, loaded in a process of its own, with its window and its state. Its
/// `InstrumentPlayer` puts it in the audio while `isInChain`, and calls `tick`.
///
/// Used on the main thread. Questions to the plugin go through a queue of its own, as an instrument's do.
@MainActor
final class EffectPlayer {
    /// Its place in the setup.
    let id: UUID
    /// The effect.
    let plugin: InstrumentID
    var name: String { plugin.name }
    /// What it is doing.
    private(set) var status: EffectStatus
    /// Called when `status` or `isInChain` changes.
    var onChange: (() -> Void)?
    /// Called with the plugin's state once a change to it has settled.
    var onState: ((Data) -> Void)?
    var onLog: ((String) -> Void)?
    /// Called with the control the user moved in the window, after `waitForMove()`.
    var onMoved: ((PluginControl) -> Void)?
    /// Called with the values and texts of its controls on the knobs, one for each knob, and the layout's revision, on a queue of its own.
    var onValues: (@Sendable ([Double], [String], Int) -> Void)?
    /// Called when `controlNames` changes.
    var onNames: (() -> Void)?
    /// How long it may take to answer before the user is told.
    var answerSeconds = InstrumentPlayer.answerSeconds

    private var savedState: Data?
    private var isOn: Bool
    /// Whether the plugin doesn't pass the sound on unchanged when it is told to, so that the audio must go past it.
    private var ignoresBypass = false
    private var loaded: LoadedPlugin?
    private var isVersion3 = false
    private let isSeparate: Bool, mayEndProcess: Bool
    private var isRestored = false
    private var isClosed = false
    /// Whether it is left as it is, because it didn't answer.
    private var isKept = false
    private var watch: ProcessWatch?
    private var window: PluginWindow?
    private var wantsWindow = false
    private var opensAt: NSPoint?
    /// Where the top left corner of its window was if that was open when the effect was let go.
    private(set) var lastCorner: NSPoint?
    private var schedule = SaveSchedule()
    private let changes = ChangeNotes()
    private var listener: PluginListener?
    private let queue = DispatchQueue(label: "Performance Bridge effect state", qos: .userInitiated)
    /// When the first question that has no answer yet was asked, and how many have none.
    private var askedAt: Double?, unanswered = 0
    /// Why the effect may have ended, until its answer says.
    private var endCause: String?
    private var knobs: HostedKnobs?
    private var isReadingKnobs = false
    /// Whether it counts as not responding because of its knobs alone.
    private var wereKnobsLate = false
    private var allControls: [PluginControl] = [], controlsByNumber: [UInt64: PluginControl] = [:], parameters: [UInt64: AUParameter] = [:]
    /// The names the plugin gives its controls on the knobs now.
    private(set) var controlNames: [UInt64: String] = [:]
    private var detector = MoveDetector(), watchesMoves = false

    init(_ setup: EffectSetup, isSeparate: Bool = true, endsStuckProcesses: Bool = true) {
        self.isSeparate = isSeparate
        (id, plugin, savedState, isOn, mayEndProcess) = (setup.id, setup.effect, setup.state, setup.isOn, endsStuckProcesses)
        status = EffectStatus(id: setup.id)
    }

    /// The Audio Unit, once its state is restored.
    var unit: AVAudioUnit? { isReady ? loaded?.unit : nil }
    /// Whether it has loaded, with its state restored, and hasn't ended.
    var isReady: Bool { isRestored && !isKept && loaded != nil && (status.phase == .loaded || status.phase == .notResponding) }
    /// Whether it is ready and answers, as far as is known.
    var answers: Bool { isReady && status.phase == .loaded }
    /// Whether it is being loaded.
    var isLoading: Bool { status.phase == .loading }
    /// The controls that a knob can have, in the plugin's order, named as it opened; none while it doesn't answer.
    var controls: [PluginControl] { answers ? allControls : [] }
    /// Whether the sound is to go through it.
    var isInChain: Bool { isReady && (isOn || !ignoresBypass) }

    private func log(_ text: String) { onLog?("effect \(name): \(text)") }

    private func change(to phase: InstrumentStatus.Phase) {
        guard status.phase != phase else { return }
        status.phase = phase
        onChange?()
    }

    /// Loads it. `corner` is where its window was, if it is to open again.
    func load(corner: NSPoint? = nil) {
        (opensAt, wantsWindow) = (corner, corner != nil)
        guard let component = PluginLoader.component(for: plugin) else { return change(to: .failed("\(name) isn’t installed on this Mac.")) }
        isVersion3 = component.audioComponentDescription.componentFlags & AudioComponentFlags.isV3AudioUnit.rawValue != 0
        log("loading \(component.manufacturerName) \(component.name) \(component.versionString)")
        PluginLoader.shared.load(plugin, isSeparate: isSeparate, isWanted: { [weak self] in self?.isClosed == false }, log: { [weak self] in self?.log($0) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let plugin): restore(plugin)
            case .failure(let problem):
                log(problem.text)
                change(to: .failed(problem.text))
            }
        }
    }

    private func restore(_ plugin: LoadedPlugin) {
        loaded = plugin
        watch = ProcessWatch(plugin.processes, isVersion3: isVersion3) { [weak self] in self?.checkEnded($0) }
        log("its process: " + (plugin.processes.isEmpty ? "not found" : plugin.processes.sorted().map(String.init).joined(separator: ", ")))
        let source = PluginState(unit: plugin.unit, isVersion3: isVersion3), state = savedState, isOn = isOn
        let changes = changes, id = id
        ask {
            // Before the state is restored, so that the names are never a preset's.
            let tree = plugin.unit.auAudioUnit.parameterTree?.allParameters ?? []
            let controls = tree.filter { $0.flags.contains(.flag_IsWritable) }.map { PluginControl(number: $0.address, name: $0.displayName, effect: id) }
            let restored = state.map(source.restore)
            // It joins the audio once it has answered, so it is asked also where it has no state yet.
            _ = source.answer(isNameOnly: true)
            let listener = PluginListener(plugin.unit, changes: changes)
            listener.waitUntilAdded()
            return Ready(restored: restored, listener: listener, parameters: tree, controls: controls, schedule: plugin.unit.auAudioUnit.scheduleParameterBlock)
        } ifClosed: {
            $0.listener.stop()
        } then: { [weak self] ready in
            guard let self else { return }
            let restored = ready.restored
            listener = ready.listener
            allControls = ready.controls
            controlsByNumber = Dictionary(allControls.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
            parameters = Dictionary(ready.parameters.map { ($0.address, $0) }, uniquingKeysWith: { first, _ in first })
            knobs = HostedKnobs(unit: plugin.unit, macros: [], isVersion3: isVersion3, schedule: ready.schedule)
            // What it reports as it settles wasn't moved by hand.
            detector.presetChanged(now: InstrumentPlayer.now())
            if watchesMoves { setWatchesMoves(true) }
            log("loaded" + (restored.map { $0 ? ", and its state restored" : "; its saved state could not be read" } ?? ""))
            // It may have been turned on or off meanwhile, which `setOn` left to this.
            isRestored = true
            status.phase = .loaded
            if !isOn || !self.isOn { bypass(!self.isOn) }
            onChange?()
            if wantsWindow { showWindow() }
        }
    }

    private struct Ready: @unchecked Sendable {
        let restored: Bool?, listener: PluginListener, parameters: [AUParameter], controls: [PluginControl], schedule: AUScheduleParameterBlock
    }

    /// Asks the plugin something away from the main thread, and hands the answer over on it, unless the effect has been let
    /// go meanwhile.
    private func ask<Answer: Sendable>(_ question: @escaping @Sendable () -> Answer, ifClosed: (@Sendable (Answer) -> Void)? = nil, then: @escaping @MainActor @Sendable (Answer) -> Void) {
        unanswered += 1
        askedAt = askedAt ?? InstrumentPlayer.now()
        let load = loaded?.load
        queue.async { [weak self] in
            let answer = question()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.isClosed else {
                        ifClosed?(answer)
                        if let load { PluginLoader.shared.answered(load) }
                        return
                    }
                    self.unanswered -= 1
                    self.askedAt = self.unanswered == 0 ? nil : InstrumentPlayer.now()
                    if self.status.phase == .notResponding, self.isRestored, !self.areKnobsLate {
                        self.log("it answers again")
                        self.change(to: .loaded)
                    }
                    then(answer)
                }
            }
        }
    }

    /// Finds out that the plugin answers, and then calls `then`. Never if it doesn't.
    func check(then: @escaping @MainActor @Sendable () -> Void) {
        guard let loaded else { return then() }
        let source = PluginState(unit: loaded.unit, isVersion3: isVersion3), areKnobsFree = knobs?.ask()
        ask {
            _ = source.answer(isNameOnly: true)
            _ = areKnobsFree?(.distantFuture)
        } then: { then() }
    }

    /// Lets the sound go through the effect, or past it.
    func setOn(_ new: Bool) {
        guard new != isOn else { return }
        isOn = new
        if isReady { bypass(!new) }
    }

    private func bypass(_ on: Bool) {
        guard let unit = loaded?.unit else { return }
        log(on ? "turned off" : "turned on")
        let box = UnitBox(unit: unit)
        ask {
            box.unit.auAudioUnit.shouldBypassEffect = on
            return box.unit.auAudioUnit.shouldBypassEffect == on
        } then: { [weak self] isTaken in
            guard let self, ignoresBypass == isTaken else { return }
            ignoresBypass = !isTaken
            if !isTaken { log("it can’t be bypassed, so the audio goes past it") }
            onChange?()
        }
    }

    private struct UnitBox: @unchecked Sendable { let unit: AVAudioUnit }

    /// The audio couldn't take it in.
    func refuse(_ reason: String) {
        log(reason)
        letGo()
        change(to: .failed("\(name) can’t be used here. \(reason)"))
    }

    /// Called every 50 ms by the instrument's player.
    func tick(now: Double, lastPlayed: Double?) {
        if let askedAt, status.phase == .loaded || (isLoading && loaded != nil), now - askedAt >= answerSeconds {
            log("NOT RESPONDING: no answer for \(Int(answerSeconds)) s")
            change(to: .notResponding)
        } else if status.phase == .loaded, areKnobsLate {
            log("NOT RESPONDING: no answer for \(Int(answerSeconds)) s about its parameters")
            wereKnobsLate = true
            change(to: .notResponding)
        } else if wereKnobsLate, askedAt == nil, !areKnobsLate {
            wereKnobsLate = false
            if status.phase == .notResponding {
                log("it answers again")
                change(to: .loaded)
            }
        }
        takeChanges()
        if let number = detector.result(now: now), let control = controlsByNumber[number] {
            log("MOVED: \(number) \"\(control.name)\"")
            onMoved?(control)
        }
        guard status.phase == .loaded, askedAt == nil, schedule.isDue(now: now, lastPlayed: lastPlayed) else { return }
        read()
    }

    private func takeChanges() {
        let changed = changes.take()
        guard !changed.isEmpty else { return }
        schedule.changed(now: InstrumentPlayer.now())
        for (number, time) in changed where controlsByNumber[number] != nil { detector.value(number, now: time) }
    }

    // MARK: Knobs

    private var areKnobsLate: Bool { (knobs?.silence(now: InstrumentPlayer.now()) ?? 0) >= answerSeconds }

    /// Takes what the knobs control, of which only this effect's own controls are read. Nothing is read until there is one.
    func setLayout(_ layout: KnobLayout) {
        guard let knobs else { return }
        let own = layout.contents.map { content -> AUParameter? in
            guard case .control(let control) = content, control.effect == id else { return nil }
            return parameters[control.number]
        }
        knobs.setParameters(own, revision: layout.revision)
        guard !isReadingKnobs, own.contains(where: { $0 != nil }) else { return }
        isReadingKnobs = true
        let onValues = onValues
        knobs.start(onValues: { onValues?($0, $1, $2) }, onNames: { [weak self] names in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.isClosed else { return }
                    self.controlNames = names.controls
                    self.onNames?()
                }
            }
        })
    }

    /// Whether the knobs are on the Roto-Control now.
    func setFast(_ on: Bool) { knobs?.setFast(on) }

    /// Sets what a knob controls, as `HostedKnobs.set(_:to:revision:)` does, and says whether it is a control of this effect.
    func setKnob(_ knob: Int, to value: Double, revision: Int?) -> Bool {
        guard let number = knobs?.set(knob, to: value, revision: revision) else { return false }
        let now = InstrumentPlayer.now()
        detector.didSet(number, now: now)
        schedule.changed(now: now)
        return true
    }

    /// Reads a control's value and name, as `InstrumentPlayer.readValueAndName(of:then:)` does.
    func readValueAndName(of control: PluginControl, then: @escaping @MainActor @Sendable (Double, String) -> Void) {
        guard let parameter = parameters[control.number], let knobs else { return }
        knobs.readFractionAndName(of: parameter) { [weak self] value, name in
            DispatchQueue.main.async { MainActor.assumeIsolated { if self?.isClosed == false { then(value, name) } } }
        }
    }

    /// Watches which control the user takes hold of in the window, also once it has loaded.
    func setWatchesMoves(_ on: Bool) {
        watchesMoves = on
        guard on else {
            detector.stop()
            listener?.setMoves(nil)
            return
        }
        listener?.setMoves { [weak self] moves in
            guard let self, !isClosed else { return }
            detector.take(moves, of: controlsByNumber, now: InstrumentPlayer.now())
        }
    }

    /// Waits for the user to move one control in the window, and then calls `onMoved` once.
    func waitForMove() {
        takeChanges()
        detector.start(now: InstrumentPlayer.now())
    }

    // MARK: The state and the window

    private func read() {
        guard let loaded else { return }
        schedule.saved()
        let source = PluginState(unit: loaded.unit, isVersion3: isVersion3)
        ask { source.answer(isNameOnly: false) } then: { [weak self] in self?.take($0) }
    }

    private func take(_ answer: PluginAnswer) {
        if let endCause {
            guard answer.state != nil else { return ended(endCause) }
            self.endCause = nil
        }
        guard let state = answer.state, let data = try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0),
              data != savedState else { return }
        savedState = data
        log("state saved, \(data.count) bytes")
        onState?(data)
    }

    /// Asks the effect whether the process that ended was its own (`ProcessWatch`).
    private func checkEnded(_ cause: String) {
        endCause = cause
        if isReady || isLoading { read() }
    }

    private func ended(_ cause: String) {
        log("STOPPED: \(cause)")
        letGo()
        change(to: .ended)
    }

    /// Shows its window in front, as soon as it has loaded.
    func showWindow() {
        guard status.phase == .loaded, let loaded else {
            wantsWindow = isLoading
            return
        }
        wantsWindow = false
        let window = window ?? PluginWindow(unit: loaded.unit, title: name, corner: opensAt) { [weak self] in self?.schedule.changed(now: InstrumentPlayer.now()) }
        self.window = window
        window.show()
    }

    /// Asks for the state, as `InstrumentPlayer.settle(_:)` does, and returns what waits for it and hands it over.
    func askToSettle() -> ((DispatchTime) -> Void)? {
        guard status.phase == .loaded, let loaded else { return nil }
        let wait = PluginState(unit: loaded.unit, isVersion3: isVersion3).ask(on: queue), areKnobsFree = knobs?.ask()
        return { [self] limit in
            guard let answer = wait(limit) else {
                log("NOT RESPONDING: no state in time while closing")
                return change(to: .notResponding)
            }
            take(answer)
            // As with an instrument: stopping the audio could wait for it.
            guard areKnobsFree?(limit) == false, status.phase == .loaded else { return }
            log("NOT RESPONDING: no answer about its parameters while closing")
            change(to: .notResponding)
        }
    }

    /// It leaves the setup or makes room for another copy while the audio still runs through it. `onChange` is called if it
    /// ends or stops answering meanwhile.
    func retire(onChange: @escaping () -> Void) {
        closeWindow()
        (onState, onMoved, onNames) = (nil, nil, nil)
        setWatchesMoves(false)
        knobs?.close()
        knobs = nil
        self.onChange = onChange
    }

    /// Whether it can be let go without the app waiting for it, since it answers. Otherwise its process is ended, if that is known,
    /// and either way it is kept as it is, for good, with the audio that runs through it: a call to it could still wait.
    func canClose() -> Bool {
        guard !isKept else { return false }
        guard let loaded, status.phase == .notResponding || !isRestored else { return true }
        if let pid = PluginLoader.shared.endStuck(loaded, mayEnd: mayEndProcess && !isVersion3) {
            log("ended its process, \(pid), which didn’t answer")
        } else {
            log("its process isn’t known, so it is left as it is")
        }
        isKept = true
        return false
    }

    /// Lets it go. The audio must no longer run through it.
    func close() {
        guard !isClosed else { return }
        onChange = nil
        _ = canClose()
        letGo()
    }

    private func closeWindow() {
        lastCorner = window?.close() ?? lastCorner
        window = nil
    }

    private func letGo() {
        isClosed = true
        closeWindow()
        knobs?.close()
        knobs = nil
        watch?.stop()
        watch = nil
        listener?.stop()
        listener = nil
        if let loaded { PluginLoader.shared.released(loaded.load) }
        loaded = nil
    }
}
#endif
