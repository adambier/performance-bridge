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

    private var savedState: Data?
    private var isOn: Bool
    /// Whether the plugin doesn't pass the sound on unchanged when it is told to, so that the audio must go past it.
    private var ignoresBypass = false
    private var loaded: LoadedPlugin?
    private var isVersion3 = false
    private let isSeparate: Bool, mayEndProcess: Bool
    private var isRestored = false
    private var isClosed = false
    /// Whether it is left as it is, because it doesn't answer and its process isn't known.
    private var isKept = false
    /// Whether its process was ended because it didn't answer.
    private var isGone = false
    private var watch: ProcessWatch?
    private var window: PluginWindow?
    private var wantsWindow = false
    private var opensAt: NSPoint?
    /// Where the top left corner of its window was if that was open when the effect was let go.
    private(set) var lastCorner: NSPoint?
    private var schedule = SaveSchedule()
    private let changes = ChangeNotes()
    private var observer: AUParameterObserverToken?
    private let queue = DispatchQueue(label: "Performance Bridge effect state", qos: .userInitiated)
    /// When the first question that has no answer yet was asked, and how many have none.
    private var askedAt: Double?, unanswered = 0
    /// Why the effect may have ended, until its answer says.
    private var endCause: String?

    init(_ setup: EffectSetup, isSeparate: Bool = true, endsStuckProcesses: Bool = true) {
        self.isSeparate = isSeparate
        (id, plugin, savedState, isOn, mayEndProcess) = (setup.id, setup.effect, setup.state, setup.isOn, endsStuckProcesses)
        status = EffectStatus(id: setup.id)
    }

    /// The Audio Unit, once its state is restored.
    var unit: AVAudioUnit? { isReady ? loaded?.unit : nil }
    /// Whether it has loaded, with its state restored, and hasn't ended.
    var isReady: Bool { isRestored && !isGone && loaded != nil && (status.phase == .loaded || status.phase == .notResponding) }
    /// Whether it is being loaded.
    var isLoading: Bool { status.phase == .loading }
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
        watch = ProcessWatch(plugin.processes) { [weak self] in self?.checkEnded($0) }
        log("its process: " + (plugin.processes.isEmpty ? "not found" : plugin.processes.sorted().map(String.init).joined(separator: ", ")))
        let source = PluginState(unit: plugin.unit, isVersion3: isVersion3), state = savedState, isOn = isOn
        ask { state.map(source.restore) } then: { [weak self] restored in
            guard let self else { return }
            log("loaded" + (restored.map { $0 ? ", and its state restored" : "; its saved state could not be read" } ?? ""))
            let changes = changes
            observer = plugin.unit.auAudioUnit.parameterTree?.token(byAddingParameterObserver: { number, _ in changes.note(number, at: InstrumentPlayer.now()) })
            // It may have been turned on or off meanwhile, which `setOn` left to this.
            isRestored = true
            status.phase = .loaded
            if !isOn || !self.isOn { bypass(!self.isOn) }
            onChange?()
            if wantsWindow { showWindow() }
        }
    }

    /// Asks the plugin something away from the main thread, and hands the answer over on it, unless the effect has been let
    /// go meanwhile.
    private func ask<Answer: Sendable>(_ question: @escaping @Sendable () -> Answer, then: @escaping @MainActor @Sendable (Answer) -> Void) {
        unanswered += 1
        askedAt = askedAt ?? InstrumentPlayer.now()
        queue.async { [weak self] in
            let answer = question()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.isClosed else { return }
                    self.unanswered -= 1
                    self.askedAt = self.unanswered == 0 ? nil : InstrumentPlayer.now()
                    if self.status.phase == .notResponding, self.isRestored {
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
        let source = PluginState(unit: loaded.unit, isVersion3: isVersion3)
        ask { _ = source.answer(isNameOnly: true) } then: { then() }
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
        if let askedAt, status.phase == .loaded || (isLoading && loaded != nil), now - askedAt >= InstrumentPlayer.answerSeconds {
            log("NOT RESPONDING: no answer for \(Int(InstrumentPlayer.answerSeconds)) s")
            change(to: .notResponding)
        }
        if !changes.take().isEmpty { schedule.changed(now: now) }
        guard status.phase == .loaded, askedAt == nil, schedule.isDue(now: now, lastPlayed: lastPlayed) else { return }
        read()
    }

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

    /// Hands over the state now, as `InstrumentPlayer.settle()` does.
    func settle() {
        guard status.phase == .loaded, let loaded else { return }
        guard let answer = PluginState(unit: loaded.unit, isVersion3: isVersion3).answer(on: queue, within: InstrumentPlayer.closingSeconds) else {
            log("NOT RESPONDING: no state within \(Int(InstrumentPlayer.closingSeconds)) s while closing")
            return change(to: .notResponding)
        }
        take(answer)
    }

    /// It leaves the setup or makes room for another copy while the audio still runs through it. `onChange` is called if it
    /// ends or stops answering meanwhile.
    func retire(onChange: @escaping () -> Void) {
        closeWindow()
        onState = nil
        self.onChange = onChange
    }

    /// Whether it can be let go without the app waiting for it: it answers, or its process has now been ended. Otherwise it is
    /// kept as it is, for good.
    func canClose() -> Bool {
        guard !isKept else { return false }
        guard !isGone else { return true }
        guard let loaded, status.phase == .notResponding || !isRestored else { return true }
        if let pid = PluginLoader.shared.endStuck(loaded, mayEnd: mayEndProcess && !isVersion3) {
            log("ended its process, \(pid), which didn’t answer")
            isGone = true
            return true
        }
        log("its process isn’t known, so it is left as it is")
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
        watch?.stop()
        watch = nil
        if let observer, !isKept { loaded?.unit.auAudioUnit.parameterTree?.removeParameterObserver(observer) }
        observer = nil
        if let loaded { PluginLoader.shared.released(loaded.load) }
        loaded = nil
    }
}
#endif
