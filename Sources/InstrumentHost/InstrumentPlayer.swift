import Foundation

#if os(macOS)
import AppKit
import AVFoundation
import CoreAudioKit

/// One instrument Audio Unit, loaded in a process of its own, played from MIDI keyboards through an
/// audio device, with its window, its state, and what its knobs control.
///
/// Used on the main thread. CoreMIDI's thread passes notes straight to the instrument, Core Audio's
/// renders, and a queue of its own reads what is on the knobs (`HostedKnobs`).
@MainActor
public final class InstrumentPlayer: NSObject, NSWindowDelegate {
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
    /// Called with the control the user moved in the window, after `waitForMove()`.
    public var onMoved: ((PluginControl) -> Void)?
    /// Called with the knobs' values (0–1) and texts and the layout's revision, on a queue of the knobs' own.
    /// Set it before `load`.
    public var onValues: (@Sendable ([Double], [String], Int) -> Void)?
    /// Called with a line for a log.
    public var onLog: ((String) -> Void)?
    /// The port the app publishes, which never plays the instrument.
    public var ownPortName: String?
    /// Whether to ask macOS for a separate process; false only for comparing (`sbdev instrument`).
    public var asksForSeparateProcess = true
    /// The volume, 1 or, for a silent check, 0.
    public var volume: Float = 1

    private var setup = InstrumentSetup()
    private var controllerSources: Set<Int32> = []
    private var unit: AVAudioUnit?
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
    private var macroParameters: [AUParameter] = []
    private var detector = MoveDetector()
    private var automationObserver: AUParameterObserverToken?
    private var sizeObserver: NSKeyValueObservation?
    private var isFast = false
    private var window: NSWindow?
    private var wantsWindow = false
    /// Counts loads, so that what arrives late for an earlier one is dropped.
    private var generation = 0
    private var listener: Unmanaged<PresetListener>?
    private var parameterObserver: AUParameterObserverToken?
    private var endObserver: NSObjectProtocol?
    private var watched: [pid_t: DispatchSourceProcess] = [:]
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
    /// When a stuck instrument's process was last ended.
    private var stuckEnded: Double?
    /// Instruments that don't answer and whose process isn't known: letting one go could make the app wait.
    private static var abandoned: [AVAudioUnit] = []
    /// How often the state is looked at for a preset that came without a notice.
    private static let lookSeconds = 1.0
    /// How long an instrument may take to answer before the user is told.
    private static let answerSeconds = 10.0
    /// How long after ending a stuck process a load that fails is tried again.
    private static let retrySeconds = 5.0
    /// How long it may take while it is being closed.
    private static let closingSeconds = 3.0

    private var isLoaded: Bool { status.phase == .loaded || status.phase == .notResponding }

    /// Makes a player with nothing loaded.
    public override init() { super.init() }

    /// Seconds of the system's uptime.
    nonisolated static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    private func log(_ text: String) { onLog?(Self.clock.string(from: Date()) + "  Instrument: " + text) }

    /// The instrument Audio Units installed on this Mac, by maker and name. Slow the first time, and
    /// callable from any thread.
    public nonisolated static func installed() -> [InstrumentID] {
        let any = AudioComponentDescription(componentType: kAudioUnitType_MusicDevice, componentSubType: 0, componentManufacturer: 0,
                                            componentFlags: 0, componentFlagsMask: 0)
        return AVAudioUnitComponentManager.shared().components(matching: any).map { component in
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
        guard let instrument = setup.instrument else { return }
        self.setup = setup
        savedState = setup.state
        var next = InstrumentStatus()
        next.phase = .loading
        next.name = instrument.name
        status = next
        let code = AudioComponentDescription(componentType: instrument.type, componentSubType: instrument.subtype,
                                             componentManufacturer: instrument.manufacturer, componentFlags: 0, componentFlagsMask: 0)
        guard let component = AVAudioUnitComponentManager.shared().components(matching: code).first else {
            return fail("\(instrument.name) isn’t installed on this Mac.")
        }
        log("loading \(component.manufacturerName) \(component.name) \(component.versionString)")
        // A menu-bar app is otherwise slowed down by macOS while it is in the background.
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Playing an instrument")
        instantiate(instrument, code)
    }

    private func instantiate(_ instrument: InstrumentID, _ code: AudioComponentDescription) {
        let load = generation, before = PluginProcess.running()
        AVAudioUnit.instantiate(with: code, options: asksForSeparateProcess ? .loadOutOfProcess : []) { [weak self] unit, error in
            // Kept alive until the main thread has it.
            let result = LoadResult(unit: unit, problem: error.map(Self.reason))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, load == self.generation else { return }
                    guard let unit = result.unit else {
                        // Right after a stuck process was ended, macOS has been observed to refuse the next
                        // load (error -10875) and to accept one a few seconds later.
                        if let stuckEnded = self.stuckEnded, Self.now() - stuckEnded < Self.retrySeconds {
                            self.log("not loaded yet" + (result.problem.map { ": \($0)" } ?? "") + "; trying again")
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                MainActor.assumeIsolated {
                                    guard load == self.generation else { return }
                                    self.instantiate(instrument, code)
                                }
                            }
                            return
                        }
                        return self.fail("\(instrument.name) couldn’t be loaded" + (result.problem.map { ": \($0)" } ?? "."))
                    }
                    self.loaded(unit, processesBefore: before)
                }
            }
        }
    }

    /// Why macOS could not load an instrument. A plugin that crashed while starting gives only an error
    /// of the connection to its process (4097 has been observed), whose own text says nothing useful.
    private nonisolated static func reason(_ error: Error) -> String {
        let code = (error as NSError).code
        return [NSXPCConnectionInterrupted, NSXPCConnectionInvalid].contains(code) ? "it quit unexpectedly while starting." : error.localizedDescription
    }

    private struct LoadResult: @unchecked Sendable {
        var unit: AVAudioUnit?
        var problem: String?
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

    private func loaded(_ unit: AVAudioUnit, processesBefore: Set<pid_t>) {
        self.unit = unit
        let plugin = unit.auAudioUnit
        watchProcess(processesBefore)
        // Looked for before the state is restored: a restored preset has been observed to give the
        // macros names of its own (docs/INSTRUMENT-HOST.md).
        let parameters = plugin.parameterTree?.allParameters ?? []
        let found = InstrumentMacros.indices(in: parameters.map(\.displayName)).map { parameters[$0] }
        // The controls are named then too, so that the names kept with assignments are never a preset's.
        // One that a host can't write, e.g., Pigments' "Next Preset", isn't offered.
        controls = parameters.filter { $0.flags.contains(.flag_IsWritable) }.map { PluginControl(number: $0.address, name: $0.displayName) }
        controlsByNumber = Dictionary(controls.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
        self.parameters = Dictionary(parameters.map { ($0.address, $0) }, uniquingKeysWith: { first, _ in first })
        macroParameters = found
        if let state = setup.state {
            if let dictionary = try? PropertyListSerialization.propertyList(from: state, format: nil) as? [String: Any] {
                plugin.fullState = dictionary
                log("restored its state (\(state.count) bytes)")
            } else {
                log("its saved state could not be read")
            }
        }
        watchChanges(unit)
        let knobs = HostedKnobs(unit: unit.audioUnit, macros: found,
                                isVersion3: plugin.componentDescription.componentFlags & AudioComponentFlags.isV3AudioUnit.rawValue != 0,
                                schedule: plugin.scheduleParameterBlock)
        knobs.setFast(isFast)
        self.knobs = knobs
        layOut(macroCount: found.count)
        var next = status
        next.phase = .loaded
        next.macroCount = found.count
        next.isSeparate = !plugin.isLoadedInProcess
        startAudio()
        next.audioProblem = status.audioProblem
        startKeyboards(plugin)
        log("loaded in \(next.isSeparate ? "a process of its own" : "the app’s own process"); \(parameters.count) parameters, \(found.count) macros")
        status = next
        let load = generation, onValues = onValues
        knobs.start(onValues: { values, texts, revision in onValues?(values, texts, revision) }, onNames: { [weak self] names in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, load == self.generation else { return }
                    self.pluginNames = names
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
        if status.phase == .notResponding { endStuckProcess() }
        generation += 1
        timer?.invalidate()
        timer = nil
        if let keyboards {
            keyboards.report.forEach { log("MIDI from " + $0) }
            keyboards.close()
        }
        keyboards = nil
        if abandonsUnit { knobs?.abandon() } else { knobs?.close() }
        knobs = nil
        stopWatchingMoves()
        detector = MoveDetector()
        layout = KnobLayout(revision: layout.revision + 1)
        (controls, controlsByNumber, parameters, macroParameters) = ([], [:], [:], [])
        stopAudio()
        (overloadsLogged, overloadsBefore) = (0, 0)
        if let unit, let listener, !abandonsUnit {
            AudioUnitRemovePropertyListenerWithUserData(unit.audioUnit, kAudioUnitProperty_PresentPreset, presetChanged, listener.toOpaque())
        }
        if let listener {
            // A notice may still be on its way out.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { listener.release() }
        }
        listener = nil
        if let parameterObserver, !abandonsUnit { unit?.auAudioUnit.parameterTree?.removeParameterObserver(parameterObserver) }
        parameterObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        watched.values.forEach { $0.cancel() }
        // The process IDs are kept, since macOS may use the same process for the next instrument.
        sizeObserver = nil
        window?.delegate = nil
        window?.orderOut(nil)
        window?.contentViewController = nil
        window = nil
        wantsWindow = false
        unit = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        schedule = SaveSchedule()
        firstNotice = nil
        pluginNames = HostedKnobs.Names(macros: [], controls: [:])
        statePreset = nil
        shownPreset = nil
        stateQueue = DispatchQueue(label: "Performance Bridge instrument state", qos: .userInitiated)
        (askedAt, waiting, endCause, stateHasPreset, looksForPresets, abandonsUnit) = (nil, nil, nil, false, false, false)
        status = InstrumentStatus()
    }

    // MARK: The instrument's process

    private func watchProcess(_ before: Set<pid_t>) {
        let now = PluginProcess.running()
        let new = now.subtracting(before)
        // macOS has been observed to use the same process for the next instrument. With a new one as well,
        // either may be the instrument's, and `endStuckProcess()` then ends neither.
        let ours = new.union(Set(watched.keys).intersection(now))
        watched = [:]
        let load = generation
        for pid in ours {
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, load == self.generation else { return }
                    self.checkEnded("process \(pid) ended")
                }
            }
            source.resume()
            watched[pid] = source
        }
        // macOS's own notice, which has been observed to come about 10 s after the process ended.
        endObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name(kAudioComponentInstanceInvalidationNotification as String), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, load == self.generation else { return }
                self.checkEnded("macOS says that an Audio Unit’s process ended")
            }
        }
        log("its process: " + (ours.isEmpty ? "not found, so only macOS’s notice says if it ends" : ours.sorted().map(String.init).joined(separator: ", ")))
    }

    /// Another program's Audio Units run in processes of the same kind, so the instrument is asked: one
    /// whose process has ended has been observed to give no state.
    private func checkEnded(_ cause: String) {
        guard isLoaded else { return }
        endCause = cause
        read(Reading(cause: cause))
    }

    private func ended(_ cause: String) {
        let name = status.name
        log("STOPPED: \(cause)")
        unload()
        var next = InstrumentStatus()
        next.name = name
        next.phase = .ended
        status = next
    }

    /// Ends the process of an instrument that has stopped answering, so that letting it go can't make the
    /// app wait for it too. If its process isn't known for certain, the instrument is only left alone.
    private func endStuckProcess() {
        let running = PluginProcess.running().intersection(watched.keys)
        if running.count == 1, let pid = running.first {
            log("ending its process, \(pid), which doesn’t answer")
            kill(pid, SIGKILL)
            stuckEnded = Self.now()
        } else if let unit {
            log("its process isn’t known, so it is left as it is")
            Self.abandoned.append(unit)
            abandonsUnit = true
        }
    }

    // MARK: Audio and keyboards

    /// Takes up changed settings for the output, the buffer, and the keyboards. The instrument stays.
    public func update(_ setup: InstrumentSetup) {
        let old = self.setup
        self.setup.outputUID = setup.outputUID
        self.setup.outputName = setup.outputName
        self.setup.firstOutput = setup.firstOutput
        self.setup.bufferSize = setup.bufferSize
        self.setup.excludedKeyboards = setup.excludedKeyboards
        guard status.phase == .loaded else { return }
        if old.outputUID != setup.outputUID || old.firstOutput != setup.firstOutput || old.bufferSize != setup.bufferSize { startAudio() }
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

    private func startKeyboards(_ plugin: AUAudioUnit) {
        guard let send = plugin.scheduleMIDIEventBlock else { return log("it takes no MIDI") }
        keyboards = KeyboardInput(plays: plays, send: { bytes, count in send(AUEventSampleTimeImmediate, 0, count, bytes) },
                                  log: { [weak self] line in MainActor.assumeIsolated { self?.log(line) } })
    }

    /// Stops the audio and starts it again on the same output. The instrument stays as it is.
    public func restartAudio() {
        guard status.phase == .loaded else { return }
        log("restarting the audio")
        startAudio()
    }

    private func startAudio() {
        guard let unit else { return }
        lastAudioTry = Self.now()
        stopAudio()
        do {
            let audio = try InstrumentAudio(instrument: unit, uid: setup.outputUID, missingName: setup.outputName,
                                            firstOutput: setup.firstOutput, bufferSize: setup.bufferSize, volume: volume) { [weak self] in
                // The engine has stopped itself. A little later, so that several changes count as one.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { MainActor.assumeIsolated { self?.checkAudio() } }
            }
            self.audio = audio
            status.audioProblem = nil
            log("audio started: \"\(audio.device.name)\", outputs \(setup.firstOutput)-\(setup.firstOutput + 1) of \(audio.device.channels), "
                + "\(Int(audio.sampleRate)) Hz, buffer \(setup.bufferSize)")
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
        guard status.phase == .loaded, audio?.isSound != true else { return }
        startAudio()
    }

    private func tick() {
        let now = Self.now()
        if let audio, audio.now.overloads > overloadsLogged {
            log("AUDIO OVERLOAD: \(audio.now.overloads - overloadsLogged) new, \(overloadsBefore + audio.now.overloads) in all")
            overloadsLogged = audio.now.overloads
        }
        // An output that was missing, or that has gone, is looked for every 2 s.
        if now - lastAudioTry >= 2 {
            lastAudioTry = now
            checkAudio()
        }
        if let askedAt, status.phase == .loaded, now - askedAt >= Self.answerSeconds {
            log("NOT RESPONDING: no answer for \(Int(Self.answerSeconds)) s")
            status.phase = .notResponding
        }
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

    // MARK: Knobs

    /// Sets what a knob (from 0) controls to a value from 0 to 1. A turn made with another `revision` of the
    /// layout is dropped, so that it can't move the control that came after.
    public func setKnob(_ knob: Int, to value: Double, revision: Int? = nil) {
        guard let number = knobs?.set(knob, to: value, revision: revision) else { return }
        detector.didSet(number, now: Self.now())
        schedule.changed(now: Self.now())
    }

    /// Whether the knobs are on the Roto-Control now, so that their values must be read often.
    public func setKnobsShown(_ shown: Bool) {
        isFast = shown
        knobs?.setFast(shown)
    }

    /// Takes the controls the user has assigned, for the instrument loaded now or the next one.
    public func setAssignments(_ new: KnobAssignments) {
        assignments = new
        guard knobs != nil else { return }
        layOut(macroCount: status.macroCount)
        let labels = labels
        shownPreset?.labels = labels
        onLayout?(layout, labels)
    }

    private func layOut(macroCount: Int) {
        let new = assignments.layout(macroCount: macroCount, controls: controls, revision: layout.revision)
        guard new != layout || new.contents.isEmpty else { return }
        layout = KnobLayout(new.contents, revision: layout.revision + 1)
        knobs?.setParameters(layout.contents.map { content in
            switch content {
            case .macro(let macro): return macroParameters[macro]
            case .control(let control): return parameters[control.number]
            case .empty, .missing: return nil
            }
        }, revision: layout.revision)
        let missing = layout.contents.filter { if case .missing = $0 { return true } else { return false } }.count
        if missing > 0 { log("\(missing) assigned control\(missing == 1 ? "" : "s") not found by number and name") }
    }

    /// The knobs' names, as things stand.
    private var labels: [String?] {
        let names = pluginNames.macros.isEmpty ? [String](repeating: "", count: status.macroCount) : pluginNames.macros
        return assignments.labels(layout, macros: InstrumentMacros.names(plugin: names, labels: statePreset?.macroLabels ?? []),
                                  controls: pluginNames.controls)
    }

    /// Watches which control the user takes hold of in the window, while knobs are being assigned.
    public func setWatchesMoves(_ on: Bool) {
        stopWatchingMoves()
        guard on, let tree = unit?.auAudioUnit.parameterTree else { return }
        let load = generation
        automationObserver = tree.token(byAddingParameterAutomationObserver: { [weak self] count, events in
            let copy = (0..<count).map { (events[$0].address, events[$0].eventType) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, load == self.generation else { return }
                    for (number, type) in copy where self.controlsByNumber[number] != nil {
                        switch type {
                        case .touch: self.detector.touch(number)
                        case .release: self.detector.release(number)
                        default: self.detector.value(number, now: Self.now())
                        }
                    }
                }
            }
        })
    }

    private func stopWatchingMoves() {
        detector.stop()
        if let automationObserver, !abandonsUnit { unit?.auAudioUnit.parameterTree?.removeParameterObserver(automationObserver) }
        automationObserver = nil
    }

    /// Waits for the user to move one control in the window, and then calls `onMoved` once.
    public func waitForMove() { detector.start(now: Self.now()) }

    /// Waits no longer.
    public func stopWaitingForMove() { detector.stop() }

    // MARK: The state and the preset

    private func watchChanges(_ unit: AVAudioUnit) {
        let load = generation
        let box = Unmanaged.passRetained(PresetListener { [weak self] time in
            guard let self, load == self.generation else { return }
            self.presetNotice(at: time)
        })
        listener = box
        // Pigments and Serum 2 have been observed to send this notice at each preset change made in
        // their windows (docs/INSTRUMENT-HOST.md).
        AudioUnitAddPropertyListener(unit.audioUnit, kAudioUnitProperty_PresentPreset, presetChanged, box.toOpaque())
        parameterObserver = unit.auAudioUnit.parameterTree?.token(byAddingParameterObserver: { [weak self] number, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, load == self.generation else { return }
                    self.schedule.changed(now: Self.now())
                    if self.controlsByNumber[number] != nil { self.detector.value(number, now: Self.now()) }
                }
            }
        })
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
    }

    private struct Answer: @unchecked Sendable {
        var state: [String: Any]?
        var presetName: String?
        var seconds: Double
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
            waiting = next
            return
        }
        askedAt = Self.now()
        if reading.saves { schedule.saved() }
        let load = generation, source = StateSource(unit: unit)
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

    private func answered(_ reading: Reading, _ answer: Answer) {
        askedAt = nil
        if status.phase == .notResponding {
            log("it answers again")
            status.phase = .loaded
        }
        if let endCause, !reading.isNameOnly {
            guard answer.state != nil else { return ended(endCause) }
            log("\(endCause); the instrument still answers")
            self.endCause = nil
        }
        take(reading, answer)
        if let next = waiting {
            waiting = nil
            read(next)
        }
    }

    /// Takes the preset's name and labels for the knobs and, if the reading `saves`, the state itself.
    private func take(_ reading: Reading, _ answer: Answer) {
        let took = String(format: "%.1f ms", answer.seconds * 1000)
        if reading.isNameOnly {
            statePreset = InstrumentStatePreset(name: answer.presetName, macroLabels: [])
            return showPreset(cause: reading.cause, notice: reading.notice)
        }
        guard let state = answer.state else { return log("state (\(reading.cause)): none given") }
        let found = PresetReaders.read(state), preset = found?.preset
        stateHasPreset = preset != nil
        looksForPresets = found?.missesNotices ?? false
        if reading.isLook {
            guard let preset, preset != statePreset else { return }
            schedule.changed(now: Self.now())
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

    /// Hands over the state now, e.g., before quitting. Waits for the instrument, but not for one that
    /// doesn't answer: that one is ended, and what was last saved stays.
    public func settle() {
        guard status.phase == .loaded, let unit else { return }
        let source = StateSource(unit: unit)
        guard status.isSeparate else { return take(Reading(cause: "closing", saves: true), source.answer(isNameOnly: false)) }
        let box = AnswerBox(), done = DispatchSemaphore(value: 0)
        stateQueue.async {
            box.answer = source.answer(isNameOnly: false)
            done.signal()
        }
        guard done.wait(timeout: .now() + Self.closingSeconds) == .success, let answer = box.answer else {
            log("NOT RESPONDING: no state within \(Int(Self.closingSeconds)) s while closing")
            status.phase = .notResponding
            return
        }
        take(Reading(cause: "closing", saves: true), answer)
    }

    /// Reads an instrument's state and preset name, on the queue for that.
    private struct StateSource: @unchecked Sendable {
        let unit: AVAudioUnit

        func answer(isNameOnly: Bool) -> Answer {
            let began = InstrumentPlayer.now()
            let state = isNameOnly ? nil : unit.auAudioUnit.fullState
            // An instrument that gave no state may be gone: it isn't asked again.
            let name = isNameOnly || state != nil ? InstrumentPlayer.presentPreset(unit.audioUnit) : nil
            return Answer(state: state, presetName: name, seconds: InstrumentPlayer.now() - began)
        }
    }

    /// Written on the state's queue before the semaphore is signaled, and read after.
    private final class AnswerBox: @unchecked Sendable { var answer: Answer? }

    /// The name of the plugin's present preset, as it tells a host.
    private nonisolated static func presentPreset(_ unit: AudioUnit) -> String? {
        var preset = AUPreset(presetNumber: 0, presetName: nil), size = UInt32(MemoryLayout<AUPreset>.size)
        guard AudioUnitGetProperty(unit, kAudioUnitProperty_PresentPreset, kAudioUnitScope_Global, 0, &preset, &size) == noErr,
              let name = preset.presetName?.takeRetainedValue() as String?, !name.isEmpty else { return nil }
        return name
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
        if let window { return bringForward(window) }
        let load = generation, name = status.name ?? "Instrument"
        wantsWindow = false
        unit.auAudioUnit.requestViewController { [weak self] controller in
            let result = ViewResult(controller: controller)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, load == self.generation else { return }
                    if let window = self.window { return self.bringForward(window) }
                    let content = result.controller ?? {
                        // A plugin with no window of its own gets macOS's plain one.
                        let plain = AUGenericViewController()
                        plain.auAudioUnit = unit.auAudioUnit
                        return plain
                    }()
                    let window = NSWindow(contentViewController: content)
                    window.title = name
                    window.isReleasedWhenClosed = false
                    window.delegate = self
                    self.follow(content, in: window)
                    window.center()
                    self.window = window
                    self.bringForward(window)
                }
            }
        }
    }

    /// Keeps the window at the size the plugin asks for, larger or smaller: Pigments has been observed to
    /// ask for a wider one when it opens its settings (docs/INSTRUMENT-HOST.md).
    private func follow(_ content: NSViewController, in window: NSWindow) {
        sizeObserver = content.observe(\.preferredContentSize, options: [.initial, .new]) { [weak window] content, _ in
            MainActor.assumeIsolated {
                let size = content.preferredContentSize
                guard let window, size.width > 0, size.height > 0, window.contentLayoutRect.size != size else { return }
                var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
                // The top left corner stays, unless the window would then reach past the screen's edge.
                frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
                if let screen = window.screen?.visibleFrame {
                    frame.origin.x = max(screen.minX, min(frame.minX, screen.maxX - frame.width))
                    frame.origin.y = min(screen.maxY - frame.height, max(frame.minY, screen.minY))
                }
                window.setFrame(frame, display: true)
            }
        }
    }

    private struct ViewResult: @unchecked Sendable { var controller: NSViewController? }

    private func bringForward(_ window: NSWindow) {
        NSApplication.shared.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    /// A change made in the window that the plugin doesn't report is saved after the window closes or
    /// another one takes the keyboard.
    public func windowDidResignKey(_ notification: Notification) { schedule.changed(now: Self.now()) }
    /// See `windowDidResignKey(_:)`.
    public func windowWillClose(_ notification: Notification) { schedule.changed(now: Self.now()) }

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
    public var processIDs: [Int32] { watched.keys.sorted() }
}

/// What the C callback for the preset notice holds on to.
private final class PresetListener: @unchecked Sendable {
    private let notice: @MainActor (Double) -> Void

    init(_ notice: @escaping @MainActor (Double) -> Void) { self.notice = notice }

    func received(at time: Double) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.notice(time) } }
    }
}

private let presetChanged: AudioUnitPropertyListenerProc = { context, _, _, _, _ in
    let time = Double(DispatchTime.now().uptimeNanoseconds) / 1e9
    Unmanaged<PresetListener>.fromOpaque(context).takeUnretainedValue().received(at: time)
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

    /// Sets `status` to say that instruments load only on macOS.
    public func load(_ setup: InstrumentSetup) {
        status.name = setup.instrument?.name
        status.phase = .failed("Instruments can only be loaded on macOS.")
    }

    /// Forgets the instrument.
    public func unload() { status = InstrumentStatus() }
}
#endif
