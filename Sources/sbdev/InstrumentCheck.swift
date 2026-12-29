// sbdev instrument: loads an instrument through the InstrumentHost library, as the app does, and checks
// it with nobody at the controls and no sound (docs/INSTRUMENT-HOST.md). It does not touch the
// app's saved setup, the Roto-Control, or MIDI keyboards.

import Foundation
import InstrumentHost

let instrumentCheckUsage = """
    Usage: sbdev instrument NAME [options]

      Loads the instrument Audio Unit called NAME (part of a name is enough) with the volume at 0,
      plays a note, sets a macro, saves the state and restores it in a second copy, and quits.

      --device NAME   the audio output device (default: the Mac's default output)
      --buffer N      the buffer in samples (default 64)
      --in-process    load it in this program's own process, to compare
      --end-process   then end the instrument's process, and see that this program notices
      --stop-process  then stop the instrument's process without ending it, as one that hangs, and see
                      that this program goes on, says so, and can load it again
      --unknown-process  the same, as if this program didn't know which process is the instrument's: it is
                      left as it is, this program must go on, and once the process has ended it can be
                      loaded again
      --assign NAME   put the control called NAME on the first knob after the macros, and set and read it
      --window        show the plugin's window while it runs
      --list          list the instruments installed, and quit
    """

#if os(macOS)
import AppKit

@MainActor
private final class InstrumentCheck: NSObject, NSApplicationDelegate {
    let player = InstrumentPlayer()
    var setup = InstrumentSetup()
    var endsProcess = false, stopsProcess = false, showsWindow = false
    var assigns: String?
    private var assignedKnob: Int?, moved: [String] = []
    private var leftAudioStopped = false
    /// The processes that this program stopped with SIGSTOP and must end itself.
    private var stopped: [Int32] = []
    /// Why a load failed that may fail.
    private var allowedFailure: String?, allowsFailure = false
    private var beat: Timer?, lastBeat = 0.0, longestWait = 0.0
    private var peak: Float = 0
    private var lastValues: [Double] = []
    private var lastTexts: [String] = []
    private var problems: [String] = []

    private func say(_ text: String) { print(text); flushOutput() }
    private func after(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated(work) }
    }
    private func expect(_ condition: Bool, _ what: String) {
        say("check: \(condition ? "yes" : "NO") – \(what)")
        if !condition { problems.append(what) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        player.volume = 0
        player.onLog = { [unowned self] line in
            say(line)
            if line.hasSuffix("the audio left behind has stopped") { leftAudioStopped = true }
        }
        player.onValues = { [weak self] values, texts, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.lastValues = values; self?.lastTexts = texts } }
        }
        player.onState = { [unowned self] in setup.state = $0 }
        player.onStatus = { [unowned self] status in
            switch status.phase {
            case .failed(let reason) where allowsFailure: allowedFailure = reason
            case .failed(let reason):
                stopped.forEach { kill($0, SIGKILL) }
                fail(reason)
            case .loaded where !isRunning: isRunning = true; run()
            default: break
            }
        }
        // Every MIDI source is left out: only the check plays.
        for keyboard in KeyboardID.offered(ownPortName: nil) { setup.setPlays(false, keyboard) }
        player.load(setup)
    }
    private var isRunning = false

    /// Assigns the control asked for, with the watch for moved controls on: what this program sets itself
    /// must not count as one.
    private func assign() {
        guard let assigns else { return }
        guard let control = player.controls.first(where: { $0.name.caseInsensitiveCompare(assigns) == .orderedSame }) else {
            return expect(false, "a control called \"\(assigns)\"")
        }
        let knob = player.status.macroCount
        var assignments = KnobAssignments()
        assignments.assign(control, to: knob)
        player.onMoved = { [unowned self] in moved.append($0.name) }
        player.setAssignments(assignments)
        player.setWatchesMoves(true)
        player.waitForMove()
        expect(player.layout[knob] == .control(control), "\"\(control.name)\" is on knob \(knob + 1)")
        assignedKnob = knob
        after(2) { [self] in player.setKnob(knob, to: 0.375) }
        after(3.5) { [self] in
            let value = lastValues.indices.contains(knob) ? lastValues[knob] : -1
            expect(abs(value - 0.375) < 0.01, "knob \(knob + 1) set to 0.375 reads \(value), \"\(lastTexts.indices.contains(knob) ? lastTexts[knob] : "")\"")
            expect(moved.isEmpty, "nothing counts as moved by hand (\(moved.joined(separator: ", ")))")
        }
    }

    private func run() {
        assign()
        after(1) { [self] in
            expect(player.status.audioProblem == nil, "audio runs")
            if showsWindow { player.showWindow() }
            player.measurePeak { peak in DispatchQueue.main.async { MainActor.assumeIsolated { self.peak = max(self.peak, peak) } } }
            player.play([0x90, 60, 100])
        }
        after(3) { [self] in
            player.play([0x80, 60, 0])
            expect(peak > 0.0001, "a note sounds (loudest sample \(peak))")
            guard player.status.macroCount > 0 else { return }
            player.setKnobsShown(true)
            player.setKnob(0, to: 0.625)
        }
        after(4) { [self] in
            if player.status.macroCount > 0 {
                expect(abs((lastValues.first ?? -1) - 0.625) < 0.01, "macro 1 set to 0.625 reads \(lastValues.first ?? -1), \"\(lastTexts.first ?? "")\"")
            }
            player.restartAudio()
            expect(player.status.audioProblem == nil, "the audio restarts")
            setup.bufferSize = 128
            player.update(setup)
        }
        after(5) { [self] in
            expect(player.status.audioProblem == nil, "audio runs with another buffer: \(player.audioReport)")
            player.settle()
            expect(setup.state != nil, "a state to save (\(setup.state?.count ?? 0) bytes)")
            let store = InstrumentSetupStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent("sbdev-instrument-\(getpid())"))
            defer { try? FileManager.default.removeItem(at: store.folder) }
            // The file of a version with one instrument, which this one reads.
            try? FileManager.default.createDirectory(at: store.folder, withIntermediateDirectories: true)
            try? PropertyListEncoder().encode(setup).write(to: store.oldFile)
            guard let old = try? store.load(), (try? store.save(old)) != nil, let saved = (try? store.load())?.selected else { return expect(false, "the setup's file reads back") }
            // Such a file has no number for the sound, so it gets that of the older versions.
            setup.soundID = saved.soundID
            expect(saved == setup, "the setup's file reads back")
            lastValues = []
            player.load(saved)
        }
        after(10) { [self] in
            expect(player.status.phase == .loaded, "the second copy loaded")
            if player.status.macroCount > 0 {
                expect(abs((lastValues.first ?? -1) - 0.625) < 0.01, "its macro 1 reads \(lastValues.first ?? -1)")
            }
            if let knob = assignedKnob {
                let value = lastValues.indices.contains(knob) ? lastValues[knob] : -1
                expect(player.layout[knob].isUsed && abs(value - 0.375) < 0.01, "its knob \(knob + 1) reads \(value)")
            }
            if stopsProcess { return stopProcess() }
            guard endsProcess else { return finish() }
            let pids = player.processIDs
            expect(!pids.isEmpty, "its process was found")
            // Only the processes this program's own instrument runs in.
            pids.forEach { kill($0, SIGKILL) }
            after(3) { [self] in
                expect(player.status.phase == .ended, "its end was noticed")
                player.load(setup)
                after(5) { [self] in
                    expect(player.status.phase == .loaded, "it loaded again")
                    finish()
                }
            }
        }
    }

    private func uptime() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    private func hang() {
        let pids = player.processIDs
        expect(pids.count == 1, "its process was found")
        // Only the process this program's own instrument runs in. It is ended when it is let go.
        guard pids.count == 1 else { return }
        kill(pids[0], SIGSTOP)
        stopped = pids
        player.setKnob(0, to: 0.25)
    }

    private func stopProcess() {
        lastBeat = uptime()
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = self.uptime()
                self.longestWait = max(self.longestWait, now - self.lastBeat)
                self.lastBeat = now
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        beat = timer
        hang()
        // The audio engine waits for the instrument, so a restart must not begin while it hangs.
        after(1) { [self] in player.restartAudio() }
        after(16) { [self] in
            expect(longestWait < 0.5, String(format: "this program went on (longest wait %.3f s)", longestWait))
            expect(player.status.phase == .notResponding, "it is said not to respond")
            guard player.endsStuckProcesses else { return leaveProcess() }
            player.load(setup)
            after(6) { [self] in
                expect(player.status.phase == .loaded, "it loaded again")
                hang()
                let began = uptime()
                player.settle()
                player.unload()
                expect(uptime() - began < 5, String(format: "closing it while it hangs took %.1f s", uptime() - began))
                finish()
            }
        }
    }

    /// Lets the stuck instrument go without ending its process, and loads another copy. macOS may put that one in the
    /// stopped process, so it may fail, but this program must go on. (Setting
    /// up a copy that loads takes a part of a second on the main thread, so up to 2 s count as going on.)
    private func leaveProcess() {
        (allowsFailure, longestWait) = (true, 0)
        player.load(setup)
        after(23) { [self] in
            expect(longestWait < 2, String(format: "this program went on while another copy loaded (longest wait %.3f s)", longestWait))
            let phase = player.status.phase
            expect(phase == .loaded || allowedFailure?.contains("didn’t load") == true,
                   phase == .loaded ? "another copy loaded" : "it says why no other copy loaded (\(allowedFailure ?? "still \(phase)"))")
            say("the audio left behind has \(leftAudioStopped ? "" : "not ")stopped while the process is stopped")
            // This program stopped it, so it would stay.
            stopped.forEach { kill($0, SIGKILL) }
            stopped = []
            // macOS has been observed to refuse a load right after a process was ended.
            after(8) { [self] in
                expect(leftAudioStopped, "the audio left behind has stopped")
                allowedFailure = nil
                player.load(setup)
                after(6) { [self] in
                    expect(player.status.phase == .loaded, "it loads once that process has ended" + (allowedFailure.map { " (\($0))" } ?? ""))
                    expect(longestWait < 2, String(format: "this program went on (longest wait %.3f s)", longestWait))
                    finish()
                }
            }
        }
    }

    private func finish() {
        say(problems.isEmpty ? "check: all passed" : "check: \(problems.count) FAILED")
        NSApplication.shared.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        player.unload()
        say("quitting")
        if !problems.isEmpty { exit(1) }
    }
}

func instrumentCheck(_ arguments: ArraySlice<String>) -> Never {
    var rest = arguments, words: [String] = [], deviceName: String?
    let check = MainActor.assumeIsolated { InstrumentCheck() }
    func value(_ option: String) -> String {
        guard let text = rest.popFirst() else { fail("\(option) needs a value.\n\n\(instrumentCheckUsage)") }
        return text
    }
    MainActor.assumeIsolated {
        while let argument = rest.popFirst() {
            switch argument {
            case "--device": deviceName = value(argument)
            case "--buffer": check.setup.bufferSize = Int(value(argument)) ?? 64
            case "--in-process": check.player.asksForSeparateProcess = false
            case "--end-process": check.endsProcess = true
            case "--stop-process": check.stopsProcess = true
            case "--unknown-process":
                check.stopsProcess = true
                check.player.endsStuckProcesses = false
            case "--assign": check.assigns = value(argument)
            case "--window": check.showsWindow = true
            case "--list":
                InstrumentPlayer.installed().forEach { print("\($0.maker): \($0.name)") }
                exit(0)
            case "-h", "--help": print(instrumentCheckUsage); exit(0)
            default:
                guard !argument.hasPrefix("-") else { fail("Unknown option \(argument).\n\n\(instrumentCheckUsage)") }
                words.append(argument)
            }
        }
        guard !words.isEmpty else { fail(instrumentCheckUsage) }
        let name = words.joined(separator: " "), installed = InstrumentPlayer.installed()
        let matches = installed.filter { $0.name.localizedCaseInsensitiveContains(name) }
        guard let instrument = matches.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) ?? matches.first else {
            fail("No instrument's name contains \"\(name)\".")
        }
        check.setup.choose(instrument)
        if let deviceName {
            guard let device = AudioOutputDevice.all().first(where: { $0.name.localizedCaseInsensitiveContains(deviceName) }) else {
                fail("No output device's name contains \"\(deviceName)\".")
            }
            check.setup.outputUID = device.uid
            check.setup.outputName = device.name
        }
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        application.delegate = check
        application.run()
    }
    exit(0)
}
#else
func instrumentCheck(_ arguments: ArraySlice<String>) -> Never {
    if arguments.contains("-h") || arguments.contains("--help") { print(instrumentCheckUsage); exit(0) }
    fail("sbdev instrument needs macOS.")
}
#endif
