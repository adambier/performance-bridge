#if os(macOS)
import AVFoundation
import XCTest
@testable import InstrumentHost

/// What the stand-in plugins below were told by the host as they rendered, and what they were sent.
private final class Heard: @unchecked Sendable {
    static let shared = Heard()
    private let lock = NSLock()
    private var tempos: [(tempo: Double, beat: Double, isMoving: Bool)] = []
    func note(_ tempo: Double, _ beat: Double, _ isMoving: Bool) { lock.lock(); tempos.append((tempo, beat, isMoving)); lock.unlock() }
    func take() -> [(tempo: Double, beat: Double, isMoving: Bool)] { lock.lock(); defer { tempos = []; lock.unlock() }; return tempos }
}

/// A mark that any thread can set.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isRaised: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func raise() { lock.lock(); value = true; lock.unlock() }
    func lower() { lock.lock(); value = false; lock.unlock() }
}

/// A stand-in plugin that runs in this program: as an instrument it gives samples of 1, as an effect it adds its amount to
/// what comes in and doubles that. Nothing of a maker's is loaded, and nothing is played.
private class StandIn: AUAudioUnit {
    static let maker: OSType = 0x54657374 // "Test"
    private var input: AUAudioUnitBusArray!, output: AUAudioUnitBusArray!
    private var amount: Float = 0
    /// What the host gave, kept where Apple's header says to: before rendering, when the resources are allocated.
    private final class Given: @unchecked Sendable {
        var context: AUHostMusicalContextBlock?, transport: AUHostTransportStateBlock?
    }
    private let given = Given()
    /// Those that were made, for a test to change as a user would.
    nonisolated(unsafe) static var made: [StandIn] = []
    /// Called on any thread when the text of its one parameter's value is asked for.
    nonisolated(unsafe) static var whileRead: (() -> Void)?
    private let tree = AUParameterTree.createTree(withChildren: [
        AUParameterTree.createParameter(withIdentifier: "macro", name: "Macro 1", address: 0, min: 0, max: 1, unit: .generic, unitName: nil,
                                        flags: [.flag_IsReadable, .flag_IsWritable], valueStrings: nil, dependentParameters: nil),
    ])
    override var parameterTree: AUParameterTree? {
        get { tree }
        set {}
    }
    private var isEffect: Bool { componentDescription.componentType == kAudioUnitType_Effect }

    override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        try super.init(componentDescription: componentDescription, options: options)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        output = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [try AUAudioUnitBus(format: format)])
        input = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: isEffect ? [try AUAudioUnitBus(format: format)] : [])
        maximumFramesToRender = 4096
        tree.implementorStringFromValueCallback = { _, value in
            StandIn.whileRead?()
            return "\(value?.pointee ?? 0)"
        }
        Self.made.append(self)
    }

    /// Called while an observer of the preset is being added or removed.
    nonisolated(unsafe) static var whileObserved: (() -> Void)?
    override func addObserver(_ observer: NSObject, forKeyPath path: String, options: NSKeyValueObservingOptions = [], context: UnsafeMutableRawPointer?) {
        if path == "currentPreset" { Self.whileObserved?() }
        super.addObserver(observer, forKeyPath: path, options: options, context: context)
    }
    override func removeObserver(_ observer: NSObject, forKeyPath path: String, context: UnsafeMutableRawPointer?) {
        if path == "currentPreset" { Self.whileObserved?() }
        super.removeObserver(observer, forKeyPath: path, context: context)
    }

    override var inputBusses: AUAudioUnitBusArray { input }
    override var outputBusses: AUAudioUnitBusArray { output }
    override var fullState: [String: Any]? {
        get { ["amount": Double(amount)] }
        set { amount = Float(newValue?["amount"] as? Double ?? 0) }
    }

    override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        (given.context, given.transport) = (musicalContextBlock, transportStateBlock)
    }

    override var internalRenderBlock: AUInternalRenderBlock {
        let given = given, isEffect = isEffect, amount = amount
        return { _, time, frames, _, buffers, _, pull in
            let list = UnsafeMutableAudioBufferListPointer(buffers)
            var tempo = 0.0, beat = -1.0, flags = AUHostTransportStateFlags()
            _ = given.context?(&tempo, nil, nil, &beat, nil, nil)
            _ = given.transport?(&flags, nil, nil, nil)
            Heard.shared.note(tempo, beat, flags.contains(.moving))
            if isEffect {
                var pulled = AudioUnitRenderActionFlags()
                guard let status = pull?(&pulled, time, frames, 0, buffers), status == noErr else { return kAudioUnitErr_NoConnection }
            }
            for buffer in list {
                guard let samples = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                for frame in 0..<Int(frames) { samples[frame] = isEffect ? (samples[frame] + amount) * 2 : 1 }
            }
            return noErr
        }
    }
}

@MainActor
final class HostedPluginTests: XCTestCase {
    private static let instrument = InstrumentID(type: kAudioUnitType_MusicDevice, subtype: 0x69_6E_73_74, manufacturer: StandIn.maker, name: "Stand-in", maker: "Tests")
    private static let effect = InstrumentID(type: kAudioUnitType_Effect, subtype: 0x65_66_66_78, manufacturer: StandIn.maker, name: "Stand-in Effect", maker: "Tests")

    private static let register: Void = {
        for plugin in [instrument, effect] { AUAudioUnit.registerSubclass(StandIn.self, as: code(plugin), name: "Tests: \(plugin.name)", version: 1) }
    }()

    private static func code(_ plugin: InstrumentID) -> AudioComponentDescription {
        AudioComponentDescription(componentType: plugin.type, componentSubType: plugin.subtype, componentManufacturer: plugin.manufacturer, componentFlags: 0, componentFlagsMask: 0)
    }

    override func setUp() async throws {
        _ = Self.register
        StandIn.made = []
    }

    /// The stand-in with an output that isn't there and no keyboard, so that nothing plays.
    private var silentSetup: InstrumentSetup {
        var setup = InstrumentSetup()
        (setup.instrument, setup.outputUID) = (Self.instrument, "none")
        for keyboard in KeyboardID.offered(ownPortName: nil) { setup.setPlays(false, keyboard) }
        return setup
    }

    private func amount(_ state: Data?) throws -> Double? {
        try state.flatMap { try PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }?["amount"] as? Double
    }

    private func load(_ plugin: InstrumentID, amount: Double = 0) async throws -> AVAudioUnit {
        let unit = try await AVAudioUnit.instantiate(with: Self.code(plugin), options: [])
        unit.auAudioUnit.fullState = ["amount": amount]
        return unit
    }

    /// Renders offline, with no output device.
    func testTheEffectsAreInOrderAndEveryPluginIsToldTheTempo() async throws {
        let instrument = try await load(Self.instrument), first = try await load(Self.effect, amount: 1), second = try await load(Self.effect, amount: 10)
        let engine = AVAudioEngine(), format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        let tempo = SharedTempo(), feed = TempoFeed(source: tempo, rate: 48000)
        let refused = InstrumentAudio.connect(instrument, through: [(UUID(), first), (UUID(), second)], in: engine, format: format, feed: feed)
        XCTAssertEqual(refused, [:])
        try engine.start()
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 512))
        _ = Heard.shared.take()
        tempo.set(TempoLine(tempo: 90, beat: 8, time: 100, beatsPerSecond: 1.5, isMoving: true))
        for cycle in 0..<3 {
            feed.begin(at: 100 + Double(cycle) * 512 / 48000, sample: Double(cycle) * 512, frames: 512)
            XCTAssertEqual(try engine.renderOffline(512, to: buffer), .success)
        }
        // (1 + 1) × 2 = 4, and (4 + 10) × 2 = 28.
        XCTAssertEqual(try XCTUnwrap(buffer.floatChannelData)[0][511], 28, accuracy: 0.001)
        let heard = Heard.shared.take()
        XCTAssertEqual(heard.count, 9, "three plugins, three buffers")
        XCTAssertTrue(heard.allSatisfy { $0.tempo == 90 && $0.isMoving }, "\(heard)")
        XCTAssertEqual(try XCTUnwrap(heard.first).beat, 8, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(heard.last).beat, 8 + 2 * 512.0 / 48000 * 1.5, accuracy: 0.0001)
        // The clock's tempo alone, and then nothing of it, without a new start.
        tempo.setByHand(70)
        for (use, bpm) in [(ClockUse.tempo, 90.0), (.none, 70)] {
            feed.setUse(use)
            feed.begin(at: 101, sample: 1536, frames: 512)
            XCTAssertEqual(try engine.renderOffline(512, to: buffer), .success)
            let heard = Heard.shared.take()
            XCTAssertEqual(heard.count, 3)
            XCTAssertTrue(heard.allSatisfy { $0.tempo == bpm && !$0.isMoving && $0.beat == 0 }, "\(heard)")
        }
        engine.stop()
    }

    private func wait(_ seconds: Double = 5, until condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !condition(), Date() < end { try await Task.sleep(nanoseconds: 10_000_000) }
    }

    /// The player with a device that isn't there, so that nothing plays, and with no keyboard.
    func testAnInstrumentAndItsEffectsLoadChangeAndGo() async throws {
        let player = InstrumentPlayer(tempo: TempoKeeper())
        player.asksForSeparateProcess = false
        var states: [UUID: Data] = [:], statuses: [InstrumentStatus] = []
        player.onEffectState = { states[$0] = $1 }
        player.onStatus = { statuses.append($0) }
        var setup = InstrumentSetup()
        (setup.instrument, setup.outputUID, setup.outputName) = (Self.instrument, "none", "No Device")
        for keyboard in KeyboardID.offered(ownPortName: nil) { setup.setPlays(false, keyboard) }
        var effect = EffectSetup(effect: Self.effect)
        effect.state = try PropertyListSerialization.data(fromPropertyList: ["amount": 3.0], format: .binary, options: 0)
        var missing = Self.effect
        (missing.subtype, missing.name) = (1, "Missing")
        setup.effects = [effect, EffectSetup(effect: missing)]
        player.load(setup)
        XCTAssertFalse(player.status.isSettled)
        try await wait { player.status.phase != .loading && player.status.isSettled }
        XCTAssertEqual(player.status.phase, .loaded)
        XCTAssertEqual(player.status.audioProblem, "“No Device” isn’t connected.")
        XCTAssertEqual(player.status.effects.map(\.phase), [.loaded, .failed("Missing isn’t installed on this Mac.")])
        player.stopNotes()

        // Its state comes back as it was restored.
        player.settle()
        let state = try XCTUnwrap(states[effect.id] ?? effect.state)
        XCTAssertEqual((try PropertyListSerialization.propertyList(from: state, format: nil) as? [String: Any])?["amount"] as? Double, 3)

        // One is taken out, one put in front, and the first is turned off.
        let added = EffectSetup(effect: Self.effect)
        effect.isOn = false
        setup.effects = [added, effect]
        player.update(setup)
        XCTAssertEqual(player.status.effects.map(\.id), [added.id, effect.id])
        try await wait { player.status.isSettled }
        XCTAssertEqual(player.status.effects.map(\.phase), [.loaded, .loaded])
        player.reloadEffect(added.id)
        XCTAssertEqual(player.status.effects.first?.phase, .loading)
        try await wait { player.status.isSettled }
        XCTAssertEqual(player.status.effects.first?.phase, .loaded)

        player.unload()
        XCTAssertEqual(player.status, InstrumentStatus())
        XCTAssertEqual(statuses.last, InstrumentStatus())
    }

    /// The app froze once as it added its listener on the main thread (docs/INSTRUMENT-HOST.md, section 3).
    func testAPluginThatHoldsUpItsListenersDoesNotHoldUpTheApp() async throws {
        let isLetGo = DispatchSemaphore(value: 0), wasOnMain = Flag()
        StandIn.whileObserved = {
            if Thread.isMainThread { wasOnMain.raise() } else { isLetGo.wait() }
        }
        defer { StandIn.whileObserved = nil }
        let player = InstrumentPlayer()
        player.asksForSeparateProcess = false
        player.answerSeconds = 0.3
        player.load(silentSetup)
        try await wait { player.status.phase != .loading }
        XCTAssertEqual(player.status.phase, .notResponding, "the user is told while the listener is held up")
        player.setWatchesMoves(true)
        player.unload()
        XCTAssertEqual(player.status.phase, .none, "and it can be let go")
        // Adding, and then removing.
        for _ in 0..<4 { isLetGo.signal() }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(wasOnMain.isRaised, "no listener is added or removed on the main thread")
    }

    func testAPluginThatIsSlowToGetReadyStillLoads() async throws {
        let isLetGo = DispatchSemaphore(value: 0)
        StandIn.whileObserved = { if !Thread.isMainThread { isLetGo.wait() } }
        defer { StandIn.whileObserved = nil }
        let player = InstrumentPlayer()
        player.asksForSeparateProcess = false
        player.answerSeconds = 0.3
        player.load(silentSetup)
        try await wait { player.status.phase == .notResponding }
        StandIn.whileObserved = nil
        isLetGo.signal()
        try await wait { player.status.phase == .loaded }
        XCTAssertEqual(player.status.phase, .loaded)
        player.unload()
    }

    /// One that is let go while it gets ready counts as stuck, which can make a later load be given up, but only until it answers.
    func testAPluginLetGoWhileItGetsReadyIsNotStuckForGood() async throws {
        let isLetGo = DispatchSemaphore(value: 0), isHeld = Flag(), before = PluginLoader.shared.stuck.count
        StandIn.whileObserved = {
            guard !Thread.isMainThread else { return }
            isHeld.raise()
            isLetGo.wait()
        }
        defer { StandIn.whileObserved = nil }
        let player = InstrumentPlayer()
        player.asksForSeparateProcess = false
        player.load(silentSetup)
        try await wait { isHeld.isRaised }
        player.unload()
        XCTAssertEqual(PluginLoader.shared.stuck.count, before + 1)
        StandIn.whileObserved = nil
        for _ in 0..<4 { isLetGo.signal() }
        try await wait { PluginLoader.shared.stuck.count == before }
        XCTAssertEqual(PluginLoader.shared.stuck.count, before)
    }

    func testAPluginThatHoldsUpItsKnobsDoesNotHoldUpTheApp() async throws {
        let isLetGo = DispatchSemaphore(value: 0), isHeld = Flag(), wasOnMain = Flag()
        let player = InstrumentPlayer()
        player.asksForSeparateProcess = false
        player.answerSeconds = 0.3
        player.load(silentSetup)
        try await wait { player.status.phase == .loaded }
        XCTAssertEqual(player.status.phase, .loaded)
        XCTAssertEqual(player.status.macroCount, 1)
        StandIn.whileRead = {
            guard !Thread.isMainThread else { return wasOnMain.raise() }
            isHeld.raise()
            isLetGo.wait()
        }
        defer { StandIn.whileRead = nil }
        try await wait { player.status.phase == .notResponding }
        XCTAssertTrue(isHeld.isRaised)
        XCTAssertEqual(player.status.phase, .notResponding, "the user is told")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(player.status.phase, .notResponding, "and it stays so while the instrument doesn’t answer")
        // Answers again.
        StandIn.whileRead = nil
        isLetGo.signal()
        try await wait { player.status.phase == .loaded }
        XCTAssertEqual(player.status.phase, .loaded)
        // Held up once more, and let go meanwhile.
        isHeld.lower()
        StandIn.whileRead = {
            isHeld.raise()
            isLetGo.wait()
        }
        try await wait { isHeld.isRaised }
        let before = Date()
        player.unload()
        XCTAssertLessThan(Date().timeIntervalSince(before), 0.2, "letting it go doesn’t wait for the knobs")
        XCTAssertEqual(player.status.phase, .none)
        StandIn.whileRead = nil
        isLetGo.signal()
        XCTAssertFalse(wasOnMain.isRaised, "nothing is asked for on the main thread")
    }

    /// The instrument still gives its state, and must then be let go as one that is stuck.
    func testAnInstrumentWithStuckKnobsIsSavedAndNotTrusted() async throws {
        for isTold in [false, true] {
            let isLetGo = DispatchSemaphore(value: 0), isHeld = Flag()
            defer { StandIn.whileRead = nil }
            StandIn.made = []
            let player = InstrumentPlayer()
            player.asksForSeparateProcess = false
            if isTold { player.answerSeconds = 0.3 }
            var state: Data?
            player.onState = { state = $0 }
            player.load(silentSetup)
            try await wait { player.status.phase == .loaded }
            StandIn.whileRead = {
                isHeld.raise()
                isLetGo.wait()
            }
            try await wait { isHeld.isRaised && (!isTold || player.status.phase == .notResponding) }
            XCTAssertEqual(player.status.phase, isTold ? .notResponding : .loaded)
            try XCTUnwrap(StandIn.made.first).fullState = ["amount": 5.0]
            player.settle()
            XCTAssertEqual(try amount(state), 5)
            XCTAssertEqual(player.status.phase, .notResponding)
            player.unload()
            StandIn.whileRead = nil
            isLetGo.signal()
        }
    }

    /// What the knobs' own queues report, for the main thread to look at.
    private final class Values: @unchecked Sendable {
        private let lock = NSLock()
        private var last: (values: [Double], texts: [String], revision: Int) = ([], [], -1)
        func take(_ values: [Double], _ texts: [String], _ revision: Int) { lock.lock(); last = (values, texts, revision); lock.unlock() }
        var now: (values: [Double], texts: [String], revision: Int) { lock.lock(); defer { lock.unlock() }; return last }
    }

    /// The instrument's one parameter and the effect's have the same number and name.
    func testAKnobReachesAnEffect() async throws {
        let player = InstrumentPlayer(), values = Values()
        player.asksForSeparateProcess = false
        player.answerSeconds = 0.5
        player.onValues = { values.take($0, $1, $2) }
        var moved: [PluginControl] = [], layouts: [KnobLayout] = []
        player.onMoved = { moved.append($0) }
        player.onLayout = { layout, _ in layouts.append(layout) }
        var setup = silentSetup
        let effect = EffectSetup(effect: Self.effect), control = PluginControl(number: 0, name: "Macro 1", effect: effect.id)
        setup.effects = [effect]
        var assigned = KnobAssignments()
        assigned.assign(control, to: 2)
        player.setAssignments(assigned)
        player.setKnobsShown(true)
        player.load(setup)
        try await wait { player.status.phase == .loaded && player.status.isSettled }
        XCTAssertEqual(player.layout.contents, [.macro(0), .empty, .control(control)])
        XCTAssertEqual(player.controls.map(\.effect), [nil], "the instrument’s own list has no control of an effect")

        // Read from the one it belongs to.
        let instrumentsOwn = try XCTUnwrap(StandIn.made.first { $0.componentDescription.componentType == kAudioUnitType_MusicDevice }?.parameterTree?.parameter(withAddress: 0))
        let effects = try XCTUnwrap(StandIn.made.first { $0.componentDescription.componentType == kAudioUnitType_Effect }?.parameterTree?.parameter(withAddress: 0))
        (instrumentsOwn.value, effects.value) = (0.25, 0.75)
        try await wait { values.now.values == [0.25, 0, 0.75] }
        XCTAssertEqual(values.now.values, [0.25, 0, 0.75])
        XCTAssertEqual(values.now.texts, ["0.25", "", "0.75"])

        // A knob set goes there too, and not with an earlier layout’s revision.
        player.setKnob(2, to: 0.5, revision: player.layout.revision - 1)
        player.setKnob(2, to: 0.5, revision: player.layout.revision)
        try await wait { values.now.values == [0.25, 0, 0.5] }
        XCTAssertEqual(values.now.values, [0.25, 0, 0.5])

        // LEARN: one moved in the effect’s window.
        try await Task.sleep(nanoseconds: 1_200_000_000)
        player.setWatchesMoves(true)
        player.waitForMove()
        try await Task.sleep(nanoseconds: 100_000_000)
        effects.setValue(0.6, originator: nil, atHostTime: 0, eventType: .touch)
        effects.setValue(0.7, originator: nil)
        try await wait { !moved.isEmpty }
        XCTAssertEqual(moved, [control])
        var read: Double?
        player.readValueAndName(of: control) { value, _ in read = value }
        try await wait { read != nil }
        XCTAssertEqual(try XCTUnwrap(read), 0.7, accuracy: 0.001)

        // It stays while the effect is off, does nothing while the effect loads again, and comes back.
        setup.effects[0].isOn = false
        player.update(setup)
        XCTAssertEqual(player.layout[2], .control(control))
        layouts = []
        player.reloadEffect(effect.id)
        XCTAssertEqual(player.layout[2], .missing(control))
        try await wait { player.status.isSettled }
        XCTAssertEqual(layouts.map { $0[2] }, [.missing(control), .control(control)])
        player.unload()
    }

    func testAnEffectWithStuckKnobsDoesNotHoldUpTheInstrument() async throws {
        let isLetGo = DispatchSemaphore(value: 0), player = InstrumentPlayer()
        player.asksForSeparateProcess = false
        player.answerSeconds = 0.5
        var setup = silentSetup
        let effect = EffectSetup(effect: Self.effect), control = PluginControl(number: 0, name: "Macro 1", effect: effect.id)
        setup.effects = [effect]
        // Only the effect has something on a knob that is asked for its text.
        var assigned = KnobAssignments()
        assigned.assign(control, to: 0)
        player.setAssignments(assigned)
        player.load(setup)
        try await wait { player.status.phase == .loaded && player.status.isSettled }
        XCTAssertEqual(player.layout[0], .control(control))
        StandIn.whileRead = { isLetGo.wait() }
        defer { StandIn.whileRead = nil }
        try await wait { player.status.effects.first?.phase == .notResponding }
        XCTAssertEqual(player.status.effects.map(\.phase), [.notResponding])
        XCTAssertEqual(player.status.phase, .loaded)
        XCTAssertEqual(player.layout[0], .missing(control))
        StandIn.whileRead = nil
        for _ in 0..<4 { isLetGo.signal() }
        try await wait { player.status.effects.first?.phase == .loaded }
        XCTAssertEqual(player.status.effects.map(\.phase), [.loaded])
        XCTAssertEqual(player.layout[0], .control(control))
        player.unload()
    }

    func testManyPluginsGetMoreTimeToClose() {
        XCTAssertEqual([0, 1, 6, 9, 72].map(InstrumentPlayer.closingSeconds(for:)), [3, 3, 3, 4.5, 10])
    }

    func testAPluginThatHoldsUpANoteDoesNotHoldUpTheApp() async throws {
        let isLetGo = DispatchSemaphore(value: 0), isHeld = Flag()
        let keyboards = KeyboardInput(plays: { _ in false }, send: { _, _ in
            isHeld.raise()
            isLetGo.wait()
        }, log: { _ in })
        let before = Date()
        keyboards.stopNotes()
        XCTAssertLessThan(Date().timeIntervalSince(before), 0.2)
        try await wait { isHeld.isRaised }
        XCTAssertFalse(keyboards.close(within: 0.1), "the message is still on its way")
        XCTAssertLessThan(Date().timeIntervalSince(before), 1)
        for _ in 0..<10 { isLetGo.signal() }
        let others = KeyboardInput(plays: { _ in false }, send: { _, _ in }, log: { _ in })
        others.stopNotes()
        XCTAssertTrue(others.close())
    }

    /// As when an effect that is taken out of the audio doesn't answer.
    func testLoadingAllAgainLosesNoUnsavedChange() async throws {
        var setup = silentSetup
        setup.effects = [EffectSetup(effect: Self.effect)]
        let player = InstrumentPlayer()
        player.asksForSeparateProcess = false
        var state: Data?, effectState: Data?
        player.onState = { state = $0 }
        player.onEffectState = { _, new in effectState = new }
        player.load(setup)
        try await wait { player.status.phase == .loaded && player.status.isSettled }
        XCTAssertEqual(StandIn.made.count, 2)
        for plugin in StandIn.made { plugin.fullState = ["amount": plugin.componentDescription.componentType == kAudioUnitType_Effect ? 7.0 : 5.0] }
        StandIn.made = []
        player.reloadAsItIs()
        XCTAssertEqual(try amount(state), 5, "handed over to be saved")
        XCTAssertEqual(try amount(effectState), 7)
        XCTAssertEqual(player.status.phase, .loading)
        try await wait { player.status.phase == .loaded && player.status.isSettled }
        XCTAssertEqual(StandIn.made.map { $0.fullState?["amount"] as? Double }.compactMap { $0 }.sorted(), [5, 7], "and restored")
        player.unload()
    }

    func testAPresetChangeIsNoticed() async throws {
        let unit = try await load(Self.instrument), noticed = Flag()
        let report = {
            unit.auAudioUnit.willChangeValue(forKey: "currentPreset")
            unit.auAudioUnit.didChangeValue(forKey: "currentPreset")
        }
        let listener = PluginListener(unit, changes: ChangeNotes()) { noticed.raise() }
        // Reported until the listener has been added, on its own queue.
        try await wait {
            report()
            return noticed.isRaised
        }
        XCTAssertTrue(noticed.isRaised)
        listener.stop()
        try await Task.sleep(nanoseconds: 100_000_000)
        noticed.lower()
        report()
        XCTAssertFalse(noticed.isRaised, "nothing is noticed once it has stopped")
    }

    func testSeveralPlayersLoadOneAfterAnother() async throws {
        let setup = silentSetup
        let players = (0..<3).map { _ in InstrumentPlayer() }
        players.forEach { $0.asksForSeparateProcess = false; $0.load(setup) }
        players[1].unload()
        try await wait { players[0].status.phase == .loaded && players[2].status.phase == .loaded }
        XCTAssertEqual(players.map(\.status.phase), [.loaded, .none, .loaded])
        players.forEach { $0.unload() }
    }
}
#endif
