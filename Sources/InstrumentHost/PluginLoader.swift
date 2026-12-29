#if os(macOS)
import AppKit
import AVFoundation
import CoreAudioKit

// What the players of instruments and of effects have in common: loading, the process, the state, and the window.

/// A plugin that has loaded.
struct LoadedPlugin {
    /// The Audio Unit.
    let unit: AVAudioUnit
    /// The number of its load, for `PluginLoader`.
    let load: Int
    /// The processes one of which may be its own.
    let processes: Set<pid_t>
}

/// Loads every plugin, one after another, so that a new process can be told to be a plugin's own, and keeps which plugin
/// runs in which process. The next load begins once macOS has answered the one before, or after `LoadCheck.seconds`.
@MainActor
final class PluginLoader {
    /// The one all players share.
    static let shared = PluginLoader()

    private struct Job {
        let load: Int
        let plugin: InstrumentID
        let code: AudioComponentDescription
        let isSeparate: Bool
        let isWanted: @MainActor () -> Bool
        let log: @MainActor (String) -> Void
        let then: @MainActor (Result<LoadedPlugin, PluginLoadError>) -> Void
    }

    private var waiting: [Job] = []
    private var current: Int?
    private var lastLoad = 0
    private var processes = InstrumentProcesses()
    /// When a stuck plugin's process was last ended.
    private var stuckEnded: Double?
    /// Plugins left as they are, for good: letting one that doesn't answer go could make the app wait, also once its process was
    /// ended, since what macOS keeps of it in the app may still wait.
    private var left: [AVAudioUnit] = []
    /// Plugins that didn't answer when they were let go and still have their process, by the number of their load.
    private(set) var stuck: [Int: AVAudioUnit] = [:]
    /// How long after ending a stuck process a load that fails is tried again.
    private static let retrySeconds = 5.0

    /// What macOS lists for a plugin, or `nil` if it isn't installed.
    static func component(for plugin: InstrumentID) -> AVAudioUnitComponent? {
        AVAudioUnitComponentManager.shared().components(matching: code(of: plugin)).first
    }

    private static func code(of plugin: InstrumentID) -> AudioComponentDescription {
        AudioComponentDescription(componentType: plugin.type, componentSubType: plugin.subtype, componentManufacturer: plugin.manufacturer,
                                  componentFlags: 0, componentFlagsMask: 0)
    }

    /// Loads a plugin when its turn comes, and hands it over or says why not. Nothing is handed over once `isWanted` is false.
    func load(_ plugin: InstrumentID, isSeparate: Bool = true, isWanted: @escaping @MainActor () -> Bool, log: @escaping @MainActor (String) -> Void,
              then: @escaping @MainActor (Result<LoadedPlugin, PluginLoadError>) -> Void) {
        lastLoad += 1
        waiting.append(Job(load: lastLoad, plugin: plugin, code: Self.code(of: plugin), isSeparate: isSeparate, isWanted: isWanted, log: log, then: then))
        next()
    }

    private func next() {
        while current == nil, !waiting.isEmpty {
            let job = waiting.removeFirst()
            guard job.isWanted() else { continue }
            current = job.load
            instantiate(job)
            DispatchQueue.main.asyncAfter(deadline: .now() + LoadCheck.seconds) { MainActor.assumeIsolated { self.checkLate(job) } }
        }
    }

    private func isOver(_ job: Job) {
        guard current == job.load else { return }
        current = nil
        next()
    }

    /// A load that macOS hasn't answered after a while holds up no other.
    private func checkLate(_ job: Job) {
        guard current == job.load else { return }
        if job.isWanted(), let reason = LoadCheck.problem(job.plugin.name, stuck: stuck.count + processes.unanswered(before: job.load)) {
            job.then(.failure(PluginLoadError(text: reason)))
        }
        isOver(job)
    }

    private func instantiate(_ job: Job) {
        processes.began(job.load, running: PluginProcess.running())
        let finished: @Sendable (AVAudioUnit?, (any Error)?) -> Void = { unit, error in
            // Kept alive until the main thread has it.
            let answer = LoadAnswer(unit: unit, problem: error.map(Self.reason))
            DispatchQueue.main.async { MainActor.assumeIsolated { self.answered(job, answer) } }
        }
        // In the app's own process (only for comparing) it is loaded where a host usually does.
        guard job.isSeparate else { return AVAudioUnit.instantiate(with: job.code, options: [], completionHandler: finished) }
        // Away from the main thread, on a queue of its own: macOS may use the process of a plugin that was left as it
        // is, and the call has been observed to wait until that process was ended.
        DispatchQueue(label: "Performance Bridge plugin load", qos: .userInitiated).async {
            AVAudioUnit.instantiate(with: job.code, options: .loadOutOfProcess, completionHandler: finished)
        }
    }

    private func answered(_ job: Job, _ answer: LoadAnswer) {
        guard job.isWanted(), let unit = answer.unit else {
            // Its process may stay, and macOS may use it for the next plugin.
            processes.dropped(job.load, running: PluginProcess.running())
            guard job.isWanted() else { return isOver(job) }
            // Right after a stuck process was ended, macOS has been observed to refuse the next
            // load (error -10875) and to accept one a few seconds later.
            if let stuckEnded, InstrumentPlayer.now() - stuckEnded < Self.retrySeconds {
                job.log("not loaded yet" + (answer.problem.map { ": \($0)" } ?? "") + "; trying again")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    MainActor.assumeIsolated {
                        if job.isWanted() { self.instantiate(job) } else { self.isOver(job) }
                    }
                }
                return
            }
            job.then(.failure(PluginLoadError(text: "\(job.plugin.name) couldn’t be loaded" + (answer.problem.map { ": \($0)" } ?? "."))))
            return isOver(job)
        }
        processes.loaded(job.load, running: PluginProcess.running())
        job.then(.success(LoadedPlugin(unit: unit, load: job.load, processes: processes.owned[job.load] ?? [])))
        isOver(job)
    }

    private struct LoadAnswer: @unchecked Sendable {
        var unit: AVAudioUnit?
        var problem: String?
    }

    /// Why macOS could not load a plugin. One that crashed while starting gives only an error
    /// of the connection to its process (4097 has been observed), whose own text says nothing useful.
    private nonisolated static func reason(_ error: Error) -> String {
        let code = (error as NSError).code
        return [NSXPCConnectionInterrupted, NSXPCConnectionInvalid].contains(code) ? "it quit unexpectedly while starting." : error.localizedDescription
    }

    /// A plugin was let go.
    func released(_ load: Int) { processes.released(load) }

    /// Ends the process of a plugin that has stopped answering, so that letting it go can't make the app wait for it too,
    /// and returns its ID, or `nil` where it isn't certain which it is or `mayEnd` is false. The plugin is kept as it is: for good, or
    /// until `answered(_:)` where its process stays.
    func endStuck(_ plugin: LoadedPlugin, mayEnd: Bool) -> pid_t? {
        guard mayEnd, let pid = processes.certain(plugin.load, running: PluginProcess.running()) else {
            stuck[plugin.load] = plugin.unit
            return nil
        }
        keep(plugin.unit)
        kill(pid, SIGKILL)
        stuckEnded = InstrumentPlayer.now()
        return pid
    }

    /// A plugin that was let go has answered after all (e.g., one that was still restoring its sound), so it isn't stuck and holds
    /// up no other's load.
    func answered(_ load: Int) { stuck[load] = nil }

    /// Keeps a plugin as it is, for good.
    func keep(_ unit: AVAudioUnit) { left.append(unit) }
}

/// Why a plugin could not be loaded.
struct PluginLoadError: Error {
    /// What went wrong, as a sentence for the user.
    var text: String
}

/// Says when a process that may be a plugin's ends, or when macOS says that an Audio Unit's has. Another program's Audio Units run
/// in processes of the same kind, so the plugin must then be asked: one whose process has ended has been observed to give no state.
@MainActor
final class ProcessWatch {
    private var sources: [DispatchSourceProcess] = []
    private var observer: NSObjectProtocol?

    init(_ processes: Set<pid_t>, isVersion3: Bool, onEnd: @escaping @MainActor (_ cause: String) -> Void) {
        sources = processes.map { pid in
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { onEnd("process \(pid) ended") } }
            source.resume()
            return source
        }
        // macOS's own notice, which has been observed to come about 10 s after the process ended.
        observer = NotificationCenter.default.addObserver(
            forName: NSNotification.Name(kAudioComponentInstanceInvalidationNotification as String), object: nil, queue: .main) { _ in
            // Where it is another plugin's for certain, this one isn't asked for its whole state.
            guard InstrumentProcesses.mayHaveEnded(processes, running: PluginProcess.running(), isVersion3: isVersion3) else { return }
            MainActor.assumeIsolated { onEnd("macOS says that an Audio Unit’s process ended") }
        }
    }

    func stop() {
        sources.forEach { $0.cancel() }
        sources = []
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}

/// What a plugin answered when it was asked for its state or its preset.
struct PluginAnswer: @unchecked Sendable {
    var state: [String: Any]?
    var presetName: String?
    var seconds: Double
}

/// A plugin's state and preset name, read and restored on a queue for that: a plugin that is busy or stuck may not answer.
struct PluginState: @unchecked Sendable {
    let unit: AVAudioUnit
    let isVersion3: Bool

    /// The whole state. A version 2 instrument is asked through the property that `fullState` is bridged to: macOS has been observed
    /// to pass that request on to the plugin on its main thread and `fullState` on another, where Ctrl-E 1.1.5 stopped answering
    /// (docs/INSTRUMENT-HOST.md, section 3). Neither is deprecated (macOS SDK 27.3).
    private var state: [String: Any]? {
        guard !isVersion3 else { return unit.auAudioUnit.fullState }
        var list: Unmanaged<CFPropertyList>?, size = UInt32(MemoryLayout<Unmanaged<CFPropertyList>?>.size)
        guard AudioUnitGetProperty(unit.audioUnit, kAudioUnitProperty_ClassInfo, kAudioUnitScope_Global, 0, &list, &size) == noErr else { return nil }
        return list?.takeRetainedValue() as? [String: Any]
    }

    func answer(isNameOnly: Bool) -> PluginAnswer {
        let began = InstrumentPlayer.now()
        let state = isNameOnly ? nil : self.state
        // A plugin that gave no state may be gone: it isn't asked again.
        let name = isNameOnly || state != nil ? presetName : nil
        return PluginAnswer(state: state, presetName: name, seconds: InstrumentPlayer.now() - began)
    }

    /// The name of the plugin's present preset, as it tells a host.
    private var presetName: String? {
        var preset = AUPreset(presetNumber: 0, presetName: nil), size = UInt32(MemoryLayout<AUPreset>.size)
        guard AudioUnitGetProperty(unit.audioUnit, kAudioUnitProperty_PresentPreset, kAudioUnitScope_Global, 0, &preset, &size) == noErr,
              let name = preset.presetName?.takeRetainedValue() as String?, !name.isEmpty else { return nil }
        return name
    }

    /// Restores a state, and says whether it could be read.
    func restore(_ state: Data) -> Bool {
        guard let dictionary = try? PropertyListSerialization.propertyList(from: state, format: nil) as? [String: Any] else { return false }
        unit.auAudioUnit.fullState = dictionary
        return true
    }

    /// Asks for the state, and returns what waits for the answer, but not longer than until a certain time: then `nil`.
    func ask(on queue: DispatchQueue) -> (DispatchTime) -> PluginAnswer? {
        final class Box: @unchecked Sendable { var answer: PluginAnswer? }
        // Written on the queue before the semaphore is signaled, and read after.
        let box = Box(), done = DispatchSemaphore(value: 0)
        queue.async {
            box.answer = answer(isNameOnly: false)
            done.signal()
        }
        return { done.wait(timeout: $0) == .success ? box.answer : nil }
    }
}

/// The parameters that have changed and when each last did, noted on any thread and taken on the main one.
final class ChangeNotes: @unchecked Sendable {
    private let lock = NSLock()
    private var times: [UInt64: Double] = [:]

    func note(_ number: UInt64, at time: Double) {
        lock.lock()
        times[number] = time
        lock.unlock()
    }

    /// What was noted since the last time, the earliest first.
    func take() -> [(number: UInt64, time: Double)] {
        lock.lock()
        let taken = times
        times.removeAll(keepingCapacity: true)
        lock.unlock()
        return taken.map { (number: $0.key, time: $0.value) }.sorted { $0.time < $1.time }
    }
}

/// Listens to a plugin for changes of its parameters and its preset, and for controls that are moved in its window.
///
/// Every listener is added and removed on a queue of its own, never on the main thread. On 2026-12-28 the app froze as
/// `AudioUnitAddPropertyListener` waited on the main thread while the plugin was reporting a change on another
/// (docs/INSTRUMENT-HOST.md, section 3). That function isn't used any more either: it observes `currentPreset` on the
/// `AUAudioUnit`, as is done here directly.
final class PluginListener: @unchecked Sendable {
    /// What the plugin says of controls moved in its window.
    typealias Moves = @MainActor @Sendable ([(number: UInt64, type: AUParameterAutomationEventType)]) -> Void

    private let unit: AVAudioUnit
    private let queue = DispatchQueue(label: "Performance Bridge plugin listener", qos: .userInitiated)
    // These are used on the queue only. A parameter observer is removed from the tree it was added to.
    private var preset: NSKeyValueObservation?
    private var values: (tree: AUParameterTree, token: AUParameterObserverToken)?
    private var moves: (tree: AUParameterTree, token: AUParameterObserverToken)?

    /// Starts listening. Changed parameters are noted in `changes`, and `onPreset`, if there is one, is called on any thread
    /// when the plugin says that its preset changed.
    init(_ unit: AVAudioUnit, changes: ChangeNotes, onPreset: (@Sendable () -> Void)? = nil) {
        self.unit = unit
        queue.async { [self] in
            let plugin = unit.auAudioUnit
            if let onPreset { preset = plugin.observe(\.currentPreset) { _, _ in onPreset() } }
            values = plugin.parameterTree.map { tree in
                (tree, tree.token(byAddingParameterObserver: { number, _ in changes.note(number, at: InstrumentPlayer.now()) }))
            }
        }
    }

    /// Returns once it listens. Not for the main thread: with a plugin that is stuck that may be never.
    func waitUntilAdded() { queue.sync {} }

    /// Reports the controls moved in the plugin's window to `report`, or to nobody.
    func setMoves(_ report: Moves?) {
        queue.async { [self] in
            if let moves { moves.tree.removeParameterObserver(moves.token) }
            moves = nil
            guard let report, let tree = unit.auAudioUnit.parameterTree else { return }
            moves = (tree, tree.token(byAddingParameterAutomationObserver: { count, events in
                let copy = (0..<count).map { (number: events[$0].address, type: events[$0].eventType) }
                DispatchQueue.main.async { MainActor.assumeIsolated { report(copy) } }
            }))
        }
    }

    /// Stops listening. With a plugin that is stuck this may never finish, which then holds up only this queue.
    func stop() {
        setMoves(nil)
        queue.async { [self] in
            preset?.invalidate()
            preset = nil
            if let values { values.tree.removeParameterObserver(values.token) }
            values = nil
            // The plugin itself is let go on the main thread, as it was made there.
            DispatchQueue.main.async { withExtendedLifetime(self) {} }
        }
    }
}

extension MoveDetector {
    /// Takes what a plugin says of the controls moved in its window.
    mutating func take(_ moves: [(number: UInt64, type: AUParameterAutomationEventType)], of controls: [UInt64: PluginControl], now: Double) {
        for (number, type) in moves where controls[number] != nil {
            switch type {
            case .touch: touch(number)
            case .release: release(number)
            default: value(number, now: now)
            }
        }
    }
}

/// A loaded plugin's own window, made when it is first shown.
@MainActor
final class PluginWindow: NSObject, NSWindowDelegate {
    private let unit: AVAudioUnit
    private let title: String
    /// Where its top left corner goes when it opens; in the middle of the screen if `nil`.
    private let corner: NSPoint?
    /// Called when the window closes or another one takes the keyboard: a change made in it that the plugin doesn't report is
    /// saved then.
    private let onLeave: @MainActor () -> Void
    private var window: NSWindow?
    private var sizeObserver: NSKeyValueObservation?
    private var isClosed = false

    init(unit: AVAudioUnit, title: String, corner: NSPoint?, onLeave: @escaping @MainActor () -> Void) {
        (self.unit, self.title, self.corner, self.onLeave) = (unit, title, corner, onLeave)
    }

    /// Whether it is on the screen, not minimized.
    var isVisible: Bool { window?.isVisible == true }

    /// Shows it in front and gives it the keyboard.
    func show() {
        if let window { return bringForward(window) }
        unit.auAudioUnit.requestViewController { [weak self] controller in
            let result = ViewResult(controller: controller)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.open(result.controller) } }
        }
    }

    private struct ViewResult: @unchecked Sendable { var controller: NSViewController? }

    private func open(_ controller: NSViewController?) {
        guard !isClosed else { return }
        if let window { return bringForward(window) }
        let content = controller ?? {
            // A plugin with no window of its own gets macOS's plain one.
            let plain = AUGenericViewController()
            plain.auAudioUnit = unit.auAudioUnit
            return plain
        }()
        let window = NSWindow(contentViewController: content)
        window.title = title
        window.isReleasedWhenClosed = false
        // The app's Window menu has an item of its own for it, also while it is closed.
        window.isExcludedFromWindowsMenu = true
        window.delegate = self
        follow(content, in: window)
        if let corner { window.setFrameTopLeftPoint(corner) } else { window.center() }
        self.window = window
        bringForward(window)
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

    private func bringForward(_ window: NSWindow) {
        NSApplication.shared.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    /// Closes it for good, and returns its top left corner if it was open.
    @discardableResult
    func close() -> NSPoint? {
        isClosed = true
        sizeObserver = nil
        let last = window.flatMap { $0.isVisible || $0.isMiniaturized ? NSPoint(x: $0.frame.minX, y: $0.frame.maxY) : nil }
        window?.delegate = nil
        window?.orderOut(nil)
        window?.contentViewController = nil
        window = nil
        return last
    }

    func windowDidResignKey(_ notification: Notification) { onLeave() }
    func windowWillClose(_ notification: Notification) { onLeave() }
}
#endif
