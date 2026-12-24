import Foundation

#if os(macOS)
import AppKit
import AVFoundation
import CoreAudioKit

/// One instrument Audio Unit, loaded in a process of its own, played from MIDI keyboards through an
/// audio device, with its window, its state, and its macros.
///
/// Used on the main thread. CoreMIDI's thread passes notes straight to the instrument, Core Audio's
/// renders, and a queue of its own reads the macros (`HostedMacros`).
@MainActor
public final class InstrumentPlayer: NSObject, NSWindowDelegate {
    /// How long the instrument's notices of a new preset must have stopped before its state is read.
    static let quietSeconds = 0.1

    /// What it is doing.
    public private(set) var status = InstrumentStatus() { didSet { if status != oldValue { onStatus?(status) } } }
    /// Called when `status` changes.
    public var onStatus: ((InstrumentStatus) -> Void)?
    /// Called with the preset's name and the macros' names when either changes.
    public var onPreset: ((_ name: String?, _ labels: [String?]) -> Void)?
    /// Called with the plugin's state once a change to it has settled.
    public var onState: ((Data) -> Void)?
    /// Called with the macros' values (0–1) and texts, on a queue of the macros' own. Set it before `load`.
    public var onValues: (@Sendable ([Double], [String]) -> Void)?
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
    private var macros: HostedMacros?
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
    private var pluginNames: [String] = []
    private var statePreset: InstrumentStatePreset?
    private var shownPreset: (name: String?, labels: [String?])?
    private var overloadsLogged: UInt64 = 0
    private var overloadsBefore: UInt64 = 0
    private var lastAudioTry = 0.0

    /// Makes a player with nothing loaded.
    public override init() { super.init() }

    /// Seconds of the system's uptime.
    static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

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
        let load = generation, before = PluginProcess.running()
        AVAudioUnit.instantiate(with: code, options: asksForSeparateProcess ? .loadOutOfProcess : []) { [weak self] unit, error in
            // Kept alive until the main thread has it.
            let result = LoadResult(unit: unit, problem: error.map(Self.reason))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, load == self.generation else { return }
                    guard let unit = result.unit else {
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
        if let state = setup.state {
            if let dictionary = try? PropertyListSerialization.propertyList(from: state, format: nil) as? [String: Any] {
                plugin.fullState = dictionary
                log("restored its state (\(state.count) bytes)")
            } else {
                log("its saved state could not be read")
            }
        }
        watchChanges(unit)
        let macros = HostedMacros(unit: unit.audioUnit, parameters: found, schedule: plugin.scheduleParameterBlock)
        macros.setFast(isFast)
        self.macros = macros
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
        macros.start(onValues: { values, texts in onValues?(values, texts) }, onNames: { [weak self] names in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, load == self.generation else { return }
                    self.pluginNames = names
                    self.showPreset(cause: "the plugin’s names")
                }
            }
        })
        readState(cause: "loaded")
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        // Common modes, so that it runs while a control in the window is held too.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        if wantsWindow { showWindow() }
    }

    /// Stops the sound and lets the instrument go. Unsaved changes are lost: call `settle()` first.
    public func unload() {
        generation += 1
        timer?.invalidate()
        timer = nil
        if let keyboards {
            keyboards.report.forEach { log("MIDI from " + $0) }
            keyboards.close()
        }
        keyboards = nil
        macros?.close()
        macros = nil
        stopAudio()
        (overloadsLogged, overloadsBefore) = (0, 0)
        if let unit, let listener {
            AudioUnitRemovePropertyListenerWithUserData(unit.audioUnit, kAudioUnitProperty_PresentPreset, presetChanged, listener.toOpaque())
        }
        if let listener {
            // A notice may still be on its way out.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { listener.release() }
        }
        listener = nil
        if let parameterObserver { unit?.auAudioUnit.parameterTree?.removeParameterObserver(parameterObserver) }
        parameterObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        watched.values.forEach { $0.cancel() }
        // The process IDs are kept, since macOS may use the same process for the next instrument.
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
        pluginNames = []
        statePreset = nil
        shownPreset = nil
        status = InstrumentStatus()
    }

    // MARK: The instrument's process

    private func watchProcess(_ before: Set<pid_t>) {
        let now = PluginProcess.running()
        let new = now.subtracting(before)
        let ours = new.isEmpty ? Set(watched.keys).intersection(now) : new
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
        guard status.phase == .loaded, let unit else { return }
        guard unit.auAudioUnit.fullState == nil else { return log("\(cause); the instrument still answers") }
        let name = status.name
        log("STOPPED: \(cause)")
        unload()
        var next = InstrumentStatus()
        next.name = name
        next.phase = .ended
        status = next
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
        if schedule.isDue(now: now, lastPlayed: keyboards?.lastNote) { readState(cause: "settled", saves: true) }
    }

    // MARK: Macros

    /// Sets a macro (from 0) to a value from 0 to 1.
    public func setMacro(_ macro: Int, to value: Double) {
        macros?.set(macro, to: value)
        schedule.changed(now: Self.now())
    }

    /// Whether the macros are on the Roto-Control's knobs now, so that they must be read often.
    public func setMacrosShown(_ shown: Bool) {
        isFast = shown
        macros?.setFast(shown)
    }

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
        parameterObserver = unit.auAudioUnit.parameterTree?.token(byAddingParameterObserver: { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, load == self.generation else { return }
                    self.schedule.changed(now: Self.now())
                }
            }
        })
    }

    /// The instrument says that its preset has changed: reads it once the notices stop, and again 1 s
    /// later in case the state had not followed yet.
    private func presetNotice(at time: Double) {
        notices += 1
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
                self.readState(cause: "preset change", notice: first)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            MainActor.assumeIsolated {
                guard load == self.generation, notice == self.notices else { return }
                self.readState(cause: "1 s after a preset change")
            }
        }
    }

    /// Reads the state: the preset's name and labels for the knobs and, if it `saves`, the state itself
    /// to be saved. A preset change is saved once it has settled, not when it is first read.
    private func readState(cause: String, saves: Bool = false, notice: Double? = nil) {
        guard let unit, status.phase == .loaded else { return }
        let began = Self.now()
        let state = unit.auAudioUnit.fullState
        let took = String(format: "%.1f ms", (Self.now() - began) * 1000)
        guard let state else {
            schedule.saved()
            return log("state (\(cause)): none given")
        }
        statePreset = InstrumentStatePreset(state: state)
            ?? InstrumentStatePreset(name: Self.presentPreset(unit.audioUnit), macroLabels: [])
        showPreset(cause: cause, notice: notice)
        guard saves else { return log("state read in \(took) (\(cause))") }
        schedule.saved()
        guard let data = try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0) else {
            return log("state read in \(took) (\(cause)), but it can’t be saved")
        }
        log("state read in \(took) (\(cause)), \(data.count) bytes" + (data == savedState ? ", unchanged" : ""))
        guard data != savedState else { return }
        savedState = data
        setup.state = data
        onState?(data)
    }

    /// Hands over the state now if a change is waiting, e.g., before quitting.
    public func settle() {
        guard status.phase == .loaded else { return }
        readState(cause: "closing", saves: true)
    }

    /// The name of the plugin's present preset, as it tells a host.
    private static func presentPreset(_ unit: AudioUnit) -> String? {
        var preset = AUPreset(presetNumber: 0, presetName: nil), size = UInt32(MemoryLayout<AUPreset>.size)
        guard AudioUnitGetProperty(unit, kAudioUnitProperty_PresentPreset, kAudioUnitScope_Global, 0, &preset, &size) == noErr,
              let name = preset.presetName?.takeRetainedValue() as String?, !name.isEmpty else { return nil }
        return name
    }

    private func showPreset(cause: String, notice: Double? = nil) {
        let names = pluginNames.isEmpty ? [String](repeating: "", count: status.macroCount) : pluginNames
        let labels = InstrumentMacros.names(plugin: names, labels: statePreset?.macroLabels ?? [])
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
                    window.center()
                    self.window = window
                    self.bringForward(window)
                }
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
