// sbdev presets: finds out how a host can step an instrument's presets (docs/INSTRUMENT-HOST.md, section
// 8). It loads the Audio Unit in a process of its own with no audio device, so nothing is heard, and
// doesn't touch the app's saved setup, the Roto-Control, or MIDI keyboards.

import Foundation
import ArturiaControl
import InstrumentHost

let presetProbeUsage = """
    Usage: sbdev presets NAME [options] [STEP …]

      Loads the instrument Audio Unit called NAME (part of a name is enough) without sound, says what
      it offers a host for changing presets, takes the steps in order, and says after each whether the
      preset changed.

      wait               nothing, to compare
      set:PARAMETER=V    sets a parameter, by its whole name, to V (0–1 of its range)
      pulse:PARAMETER    sets it to its highest value and, 0.1 s later, back to its lowest
      v2:PARAMETER=V     sets it the older way (AudioUnitSetParameter), which ignores its flags
      v2pulse:PARAMETER  the same, to its highest value and back
      pc:N               a program change on channel 1 (N from 0)
      note:N             a note for 0.5 s, saying how loud the sound was: shows that MIDI arrives
      cc:N=V             a control change on channel 1
      factory:N          the Audio Unit's factory preset number N in its list, from 0
      user:N             the same for its user presets

      --state FILE       first restores a state: a file of one, or a copy of the app's setup file
      --seconds S        how long to wait after each step (default 2.5)
      --window           show the plugin's window, and go on until Control-C, taking steps typed and
                         reporting each change
      --window-behind    the same window, behind the others, for the steps only
      --port NAME        with --window: publish a MIDI port NAME and play what comes in to the plugin
      --parameters       list every parameter
      --moves            with --window: say which parameters the plugin reports as moved, by each of
                         three ways a host can be told, a line for each burst
    """

#if os(macOS)
import AppKit
@preconcurrency import AVFoundation
import CoreAudioKit
import MIDITransport

@MainActor
private final class PresetProbe: NSObject, NSApplicationDelegate {
    var instrument: InstrumentID!
    var state: Data?
    var steps: [String] = []
    var seconds = 2.5
    var showsWindow = false, showsWindowBehind = false, listsParameters = false, reportsMoves = false
    var portName: String?
    private let engine = AVAudioEngine()
    private var unit: AVAudioUnit!
    private var plugin: AUAudioUnit { unit.auAudioUnit }
    private var timer: Timer?, watcher: Timer?
    private var window: NSWindow?
    private var sizes: NSKeyValueObservation?, frames: NSObjectProtocol?
    private var port: VirtualMIDIPort?
    private var notices = 0
    private var moves: MoveWatch?
    private var peak: Float = 0
    private var before: Look?
    private let began = Date()

    /// What tells one preset from another.
    private struct Look: Equatable {
        var host: String, state: String, macros: [String], values: [Float]
    }

    private func say(_ text: String) {
        print(String(format: "%8.3f  ", Date().timeIntervalSince(began)) + text)
        flushOutput()
    }
    private func after(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated(work) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let code = AudioComponentDescription(componentType: instrument.type, componentSubType: instrument.subtype,
                                             componentManufacturer: instrument.manufacturer, componentFlags: 0, componentFlagsMask: 0)
        AVAudioUnit.instantiate(with: code, options: .loadOutOfProcess) { unit, error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let unit else { fail("Not loaded: \(error.map(String.init(describing:)) ?? "no reason given")") }
                    self.loaded(unit)
                }
            }
        }
    }

    private func loaded(_ unit: AVAudioUnit) {
        self.unit = unit
        let version = AVAudioUnitComponentManager.shared().components(matching: unit.audioComponentDescription).first?.versionString ?? "?"
        say("loaded \(instrument.name) \(version), \(plugin.isLoadedInProcess ? "in this process" : "in a process of its own")")
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        do {
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
            engine.attach(unit)
            engine.connect(unit, to: engine.mainMixerNode, format: format)
            try engine.start()
        } catch { fail("No rendering: \(error)") }
        // Rendered at about the pace of real time, and thrown away.
        let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 512)!
        let timer = Timer(timeInterval: 0.01, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, (try? self.engine.renderOffline(480, to: buffer)) != nil, let samples = buffer.floatChannelData?[0] else { return }
                for frame in 0..<Int(buffer.frameLength) { self.peak = max(self.peak, abs(samples[frame])) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // Pigments and Serum 2 have been observed to send this at a preset change (docs/INSTRUMENT-HOST.md).
        // Observed as the app does, and not through `AudioUnitAddPropertyListener`, which has frozen it (section 3 there).
        presetObservation = plugin.observe(\.currentPreset) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.notices += 1 } }
        }
        // Found before a state is restored, as the app does: a preset may rename them.
        _ = macroIndices
        if let state {
            guard let dictionary = try? PropertyListSerialization.propertyList(from: state, format: nil) as? [String: Any] else {
                fail("The saved state could not be read.")
            }
            plugin.fullState = dictionary
            say("restored a saved state")
        }
        after(2) { [self] in
            describe()
            before = look()
            say("at first: \(text(before!))")
            if showsWindow || showsWindowBehind { openWindow() }
            after(showsWindowBehind ? 3 : 0) { [self] in next(0) }
        }
    }

    private func describe() {
        let factory = plugin.factoryPresets
        say("factory presets: \(factory.map { "\($0.count)" } ?? "none given")"
            + (factory?.first.map { ", the first \"\($0.name)\"" } ?? ""))
        say("user presets: supported \(plugin.supportsUserPresets), \(plugin.userPresets.count) there")
        let parameters = plugin.parameterTree?.allParameters ?? []
        say("\(parameters.count) parameters")
        let words = ["preset", "program", "patch", "bank", "browse"]
        for parameter in parameters where listsParameters || words.contains(where: { parameter.displayName.lowercased().contains($0) }) {
            say("  \"\(parameter.displayName)\" \(parameter.minValue)–\(parameter.maxValue), now \(parameter.value)"
                + (parameter.flags.contains(.flag_IsWritable) ? "" : ", not writable")
                + (parameter.valueStrings.map { ", \($0.count) value names" } ?? ""))
        }
    }

    private func look() -> Look {
        var preset = AUPreset(presetNumber: 0, presetName: nil), size = UInt32(MemoryLayout<AUPreset>.size)
        let given = AudioUnitGetProperty(unit.audioUnit, kAudioUnitProperty_PresentPreset, kAudioUnitScope_Global, 0, &preset, &size) == noErr
        let host = given ? preset.presetName?.takeRetainedValue() as String? : nil
        let state = plugin.fullState ?? [:]
        var file: ArturiaPresetFile?
        if let data = state["Controller State"] as? Data { file = ArturiaPresetFile(bytes: Array(data)) }
        if let text = state["Controller State"] as? String { file = ArturiaPresetFile(bytes: Array(text.utf8)) }
        let parameters = plugin.parameterTree?.allParameters ?? []
        let macros = macroIndices.compactMap { parameters.indices.contains($0) ? parameters[$0] : nil }
        let labels = file?.macroLabels.map { $0?.trimmingCharacters(in: .whitespaces) ?? "" } ?? []
        // The same places in the parameter list each time: enough to see that the sound was replaced.
        let sample = parameters.prefix(600).map { parameter -> Float in
            var value: Float = 0
            AudioUnitGetParameter(unit.audioUnit, AudioUnitParameterID(parameter.address), kAudioUnitScope_Global, 0, &value)
            return value
        }
        return Look(host: host ?? "", state: file?.name ?? "", macros: labels.isEmpty ? macros.map(\.displayName) : labels, values: sample)
    }

    private var presetObservation: NSKeyValueObservation?
    private lazy var macroIndices: [Int] = InstrumentMacros.indices(in: (plugin.parameterTree?.allParameters ?? []).map(\.displayName))

    private func text(_ look: Look) -> String {
        "host's name \"\(look.host)\", state's name \"\(look.state)\", macros \(look.macros.joined(separator: " | "))"
    }

    private func report(_ what: String) {
        let now = look()
        let old = before!
        before = now
        let moved = zip(now.values, old.values).filter { abs($0 - $1) > 0.0001 }.count
        let changed = now.host != old.host || now.state != old.state
        say("\(what): preset \(changed ? "CHANGED" : "same"), macro names \(now.macros == old.macros ? "same" : "CHANGED"), "
            + "\(moved) of \(now.values.count) parameters moved, \(notices) notices")
        if changed || now.macros != old.macros { say("    \(text(now))") }
        notices = 0
    }

    private func next(_ index: Int) {
        guard index < steps.count else {
            if showsWindow { return watch() }
            return NSApplication.shared.terminate(nil)
        }
        take(steps[index])
        after(seconds) { [self] in
            report(steps[index])
            next(index + 1)
        }
    }

    private func take(_ step: String) {
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init), argument = parts.count > 1 ? parts[1] : ""
        func pair() -> (String, Double) {
            guard let equals = argument.lastIndex(of: "="), let value = Double(argument[argument.index(after: equals)...]) else {
                fail("\"\(step)\" needs NAME=VALUE.")
            }
            return (String(argument[..<equals]), value)
        }
        switch parts[0] {
        case "wait": break
        case "set":
            let (name, value) = pair()
            set(name, value)
        case "pulse":
            set(argument, 1)
            after(0.1) { [self] in set(argument, 0) }
        case "v2":
            let (name, value) = pair()
            set(name, value, older: true)
        case "v2pulse":
            set(argument, 1, older: true)
            after(0.1) { [self] in set(argument, 0, older: true) }
        case "pc": play([0xC0, min(UInt8(argument) ?? 0, 127)])
        case "note":
            let note = UInt8(argument) ?? 60
            say("loudest sample before the note: \(peak)")
            peak = 0
            play([0x90, note, 100])
            after(0.5) { [self] in
                play([0x80, note, 0])
                say("loudest sample of the note: \(peak)")
            }
        case "cc":
            let (number, value) = pair()
            play([0xB0, min(UInt8(number) ?? 0, 127), UInt8(value.isNaN ? 0 : min(max(value, 0), 127))])
        case "factory", "user":
            let presets = parts[0] == "user" ? plugin.userPresets : plugin.factoryPresets ?? []
            guard let index = Int(argument), presets.indices.contains(index) else { return say("no \(parts[0]) preset \(argument)") }
            plugin.currentPreset = presets[index]
        default: fail("Unknown step \(step).\n\n\(presetProbeUsage)")
        }
    }

    private func set(_ name: String, _ value: Double, older: Bool = false) {
        guard let parameter = plugin.parameterTree?.allParameters.first(where: { $0.displayName == name }) else {
            return say("no parameter \"\(name)\"")
        }
        let raw = parameter.minValue + Float(value) * (parameter.maxValue - parameter.minValue)
        let id = AudioUnitParameterID(parameter.address)
        if older {
            let result = AudioUnitSetParameter(unit.audioUnit, id, kAudioUnitScope_Global, 0, raw, 0)
            if result != noErr { say("AudioUnitSetParameter: error \(result)") }
        } else {
            // Pigments has been observed to keep its old value when AUParameter.value alone is set.
            plugin.scheduleParameterBlock(AUEventSampleTimeImmediate, 0, parameter.address, raw)
        }
        after(0.05) { [self] in
            var now: Float = -1
            AudioUnitGetParameter(unit.audioUnit, id, kAudioUnitScope_Global, 0, &now)
            say("\"\(name)\" set to \(raw), reads \(now) \"\(parameter.string(fromValue: &now))\"")
        }
    }

    private func play(_ bytes: [UInt8]) {
        plugin.scheduleMIDIEventBlock?(AUEventSampleTimeImmediate, 0, bytes.count, bytes)
    }

    private func openWindow() {
        plugin.requestViewController { controller in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let controller else { return self.say("it has no window") }
                    let window = NSWindow(contentViewController: controller)
                    window.styleMask.insert(.resizable)
                    self.follow(controller, in: window)
                    window.title = "\(self.instrument.name) (sbdev presets)"
                    window.isReleasedWhenClosed = false
                    window.center()
                    self.window = window
                    self.say("its window is open")
                    if self.showsWindowBehind { return window.orderBack(nil) }
                    NSApplication.shared.setActivationPolicy(.regular)
                    NSApplication.shared.activate(ignoringOtherApps: true)
                    window.makeKeyAndOrderFront(nil)
                }
            }
        }
    }

    /// Lets the window grow with the plugin, e.g., when it opens a panel at its side.
    private func follow(_ controller: NSViewController, in window: NSWindow) {
        sizes = controller.observe(\.preferredContentSize, options: [.initial, .new]) { [weak self, weak window] controller, _ in
            MainActor.assumeIsolated {
                let size = controller.preferredContentSize
                self?.say("the plugin's window asks for \(Int(size.width)) x \(Int(size.height)); its view is \(Int(controller.view.frame.width)) x \(Int(controller.view.frame.height))")
                if size.width > 0, size.height > 0 { window?.setContentSize(size) }
            }
        }
        frames = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: controller.view, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let view = note.object as? NSView else { return }
                self?.say("the plugin's view is now \(Int(view.frame.width)) x \(Int(view.frame.height))")
            }
        }
    }

    /// Takes steps typed on standard input while the window is open.
    private func readSteps() {
        Thread.detachNewThread { [weak self] in
            while let line = readLine() {
                let step = line.trimmingCharacters(in: .whitespaces)
                guard !step.isEmpty else { continue }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.take(step)
                        self.after(self.seconds) { self.report(step) }
                    }
                }
            }
        }
    }

    /// Goes on until Control-C: plays what comes in on the port, and reports each notice of a new preset.
    private func watch() {
        if let portName {
            do {
                port = try VirtualMIDIPort(clientName: "sbdev presets", name: portName) { [weak self] bytes in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self else { return }
                            self.say("MIDI in: \(hex(bytes))")
                            self.play(bytes)
                        }
                    }
                }
                say("publishing \"\(portName)\"")
            } catch { fail("\(error)") }
        }
        if reportsMoves { moves = MoveWatch(unit: unit) { [weak self] in self?.say($0) } }
        readSteps()
        say("watching; type a step and press Return, or press Control-C to stop")
        var last = 0
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.notices > 0, self.notices == last { self.report("a notice") }
                last = self.notices
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watcher = timer
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        window?.orderOut(nil)
        window?.contentViewController = nil
        engine.stop()
        if let unit { engine.detach(unit) }
        unit = nil
        print("quitting")
    }
}

/// Compares three ways a host is told that a plugin's control was moved: the parameter tree's value
/// observer, its automation observer (touch, value, release), and the older Audio Unit events (gesture
/// begins and ends, value changes).
@MainActor
private final class MoveWatch {
    private struct Move {
        var counts: [String: Int] = [:], first = 0.0, last = 0.0, value: Float = 0
    }
    private let names: [AUParameterAddress: String], say: (String) -> Void
    private var moves: [AUParameterAddress: Move] = [:]
    private var tokens: [AUParameterObserverToken] = []
    private var listener: AUEventListenerRef?
    private var timer: Timer?

    init(unit: AVAudioUnit, say: @escaping (String) -> Void) {
        self.say = say
        let tree = unit.auAudioUnit.parameterTree, parameters = tree?.allParameters ?? []
        names = Dictionary(parameters.map { ($0.address, $0.displayName) }, uniquingKeysWith: { first, _ in first })
        if let tree {
            tokens.append(tree.token(byAddingParameterObserver: { [weak self] address, value in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.note(address, "observer", value) } }
            }))
            tokens.append(tree.token(byAddingParameterAutomationObserver: { [weak self] count, events in
                let copy = (0..<count).map { (events[$0].address, events[$0].eventType, events[$0].value) }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        for (address, type, value) in copy {
                            self?.note(address, type == .touch ? "automation touch" : type == .release ? "automation release" : "automation value", value)
                        }
                    }
                }
            }))
        }
        let created = AUEventListenerCreateWithDispatchQueue(&listener, 0.01, 0.01, .main) { [weak self] _, event, _, value in
            let type = event.pointee.mEventType, address = AUParameterAddress(event.pointee.mArgument.mParameter.mParameterID)
            MainActor.assumeIsolated {
                self?.note(address, type == .beginParameterChangeGesture ? "event begin"
                    : type == .endParameterChangeGesture ? "event end" : "event value", value)
            }
        }
        guard created == noErr, let listener else {
            say("no Audio Unit events: error \(created)")
            return
        }
        var failed = 0
        for parameter in parameters {
            let id = AudioUnitParameter(mAudioUnit: unit.audioUnit, mParameterID: AudioUnitParameterID(parameter.address),
                                        mScope: kAudioUnitScope_Global, mElement: 0)
            for type in [AudioUnitEventType.beginParameterChangeGesture, .endParameterChangeGesture, .parameterValueChange] {
                var event = AudioUnitEvent(mEventType: type, mArgument: .init(mParameter: id))
                if AUEventListenerAddEventType(listener, nil, &event) != noErr { failed += 1 }
            }
        }
        say("watching the moves of \(parameters.count) parameters" + (failed > 0 ? "; \(failed) event types refused" : ""))
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.report() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func note(_ address: AUParameterAddress, _ way: String, _ value: Float) {
        let now = ProcessInfo.processInfo.systemUptime
        var move = moves[address] ?? Move(first: now)
        move.counts[way, default: 0] += 1
        move.last = now
        move.value = value
        moves[address] = move
    }

    /// Prints what moved once nothing has for 0.5 s.
    private func report() {
        guard let last = moves.values.map(\.last).max(), ProcessInfo.processInfo.systemUptime - last > 0.5 else { return }
        say("MOVED: \(moves.count) parameter\(moves.count == 1 ? "" : "s")")
        for (address, move) in moves.sorted(by: { $0.value.first < $1.value.first }).prefix(6) {
            say("    \(address) \"\(names[address] ?? "?")\" now \(move.value): "
                + move.counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        }
        moves = [:]
    }
}

func presetProbe(_ arguments: ArraySlice<String>) -> Never {
    var rest = arguments, words: [String] = []
    func value(_ option: String) -> String {
        guard let text = rest.popFirst() else { fail("\(option) needs a value.\n\n\(presetProbeUsage)") }
        return text
    }
    MainActor.assumeIsolated {
        let probe = PresetProbe()
        while let argument = rest.popFirst() {
            switch argument {
            case "--state":
                // A copy of the app's setup file (then the chosen instrument's state), or a state by itself.
                guard let data = FileManager.default.contents(atPath: value(argument)) else { fail("The state could not be read.") }
                let decoder = PropertyListDecoder()
                probe.state = (try? decoder.decode(InstrumentRack.self, from: data))?.selected?.state
                    ?? (try? decoder.decode(InstrumentSetup.self, from: data))?.state ?? data
            case "--seconds": probe.seconds = Double(value(argument)) ?? 2.5
            case "--window": probe.showsWindow = true
            case "--window-behind": probe.showsWindowBehind = true
            case "--port": probe.portName = value(argument)
            case "--moves": probe.reportsMoves = true
            case "--parameters": probe.listsParameters = true
            case "-h", "--help": print(presetProbeUsage); exit(0)
            default:
                guard !argument.hasPrefix("-") else { fail("Unknown option \(argument).\n\n\(presetProbeUsage)") }
                if words.isEmpty { words.append(argument) } else { probe.steps.append(argument) }
            }
        }
        guard let name = words.first else { fail(presetProbeUsage) }
        let matches = InstrumentPlayer.installed().filter { $0.name.localizedCaseInsensitiveContains(name) }
        guard let instrument = matches.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) ?? matches.first else {
            fail("No instrument's name contains \"\(name)\".")
        }
        probe.instrument = instrument
        let application = NSApplication.shared
        // Pigments has been observed to crash while loading when a bare executable is in front.
        application.setActivationPolicy(.accessory)
        application.delegate = probe
        application.run()
    }
    exit(0)
}
#else
func presetProbe(_ arguments: ArraySlice<String>) -> Never {
    if arguments.contains("-h") || arguments.contains("--help") { print(presetProbeUsage); exit(0) }
    fail("sbdev presets needs macOS.")
}
#endif
