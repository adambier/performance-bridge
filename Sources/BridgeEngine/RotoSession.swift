import Foundation
#if canImport(RotoControl)
import RotoControl
#endif
#if canImport(RotoDriver)
import RotoDriver
#endif
#if canImport(RotoRelay)
import RotoRelay
#endif
#if canImport(SurfaceCore)
import SurfaceCore
#endif
#if canImport(InstrumentHost)
import InstrumentHost
#endif

/// Who has the Roto-Control's PLUGIN mode.
public enum RotoPluginModeOwner: String, Sendable {
    /// Another program, on the app's virtual port.
    case program
    /// The instruments the app hosts itself.
    case instruments
}

/// Something the user did with the knobs of one of the app's own instruments.
struct OfInstrument<Content: Equatable & Sendable>: Equatable, Sendable {
    /// The instrument.
    var id: UUID
    /// What it was.
    var content: Content
}

/// What a call to `RotoSession` produces, in the order to send it.
struct RotoSessionStep {
    /// Complete MIDI messages for the Roto-Control, in order.
    var toDevice: [UInt8] = []
    /// Complete MIDI messages for the host on the app's virtual port, in order.
    var toHost: [UInt8] = []
    /// Messages for TotalMix FX and updates for the other surfaces.
    var core = CoreOutput()
    /// Knobs of the app's own instruments that the user turned to move what they control, in order.
    var turns: [OfInstrument<KnobTurn>] = []
    /// Whether the device has entered its own learn mode on the instrument's page, or left it.
    var learning: Bool?
    /// The knob that took the control offered in learn mode.
    var learnedKnob: OfInstrument<LearnedKnob>?
    /// The instrument the user has now chosen on the device.
    var chosenInstrument: UUID?
    /// The new `InstrumentPages.pageRound`, to be kept.
    var pageRound: Int?
    /// Whether the program now has MIX mode, where the device's arrow buttons, or the program's silence, changed that.
    var hostHasMixMode: Bool?
    /// What changed or was passed on, for the log.
    var log: [String] = []
}

extension RotoSessionStep {
    /// Adds what a later call produced.
    mutating func append(_ next: RotoSessionStep) {
        toDevice += next.toDevice
        toHost += next.toHost
        core.append(next.core)
        turns += next.turns
        learning = next.learning ?? learning
        learnedKnob = next.learnedKnob ?? learnedKnob
        chosenInstrument = next.chosenInstrument ?? chosenInstrument
        pageRound = next.pageRound ?? pageRound
        hostHasMixMode = next.hostHasMixMode ?? hostHasMixMode
        log += next.log
    }
}

/// The Roto-Control's owners behind its one port, each with a part of the device (Adam, 2026-12-24):
///
/// - MIX mode: `RotoDriver`, on TotalMix FX, which also has the handshake; or the program on the app's virtual
///   port (a DAW's Roto-Control integration; run with Melbourne Instruments' Bitwig Studio extension). It changes
///   only when the user changes it (`setHostHasMixMode`), with the device's arrow buttons (`arrowsChooseMixer`), or when
///   that program is gone (`pingInterval`).
/// - PLUGIN mode: that program, or the instruments the app hosts itself (`setPluginModeOwner`).
/// - The transport switches: that program, in either mode, since nothing else here has a transport.
///
/// Without a relay everything goes to the driver, as before there was one. A session for the app's instrument always
/// has one.
///
/// Only one owner writes to the device at a time: the relay drops what the host sends while another
/// has the device, and the driver is told to hold its output while it doesn't have it.
///
/// Whether a host is there is known only from what it sends, since a virtual port can't tell who
/// listens to it. So each message a host should answer is passed on in every case; if none has
/// been heard, the driver answers too, as it does without a relay, and if one that was heard
/// doesn't answer within `hostTimeout`, the driver answers then. A host heard later takes over.
///
/// The list of the app's instruments (`InstrumentPages`) is told of each change of mode directly and always answers.
///
/// Pure: no input or output, and the time is passed in.
struct RotoSession {
    /// How long a host that has been heard may take to answer SET PLUGIN MODE, REQUEST TRANSPORT STATUS, or,
    /// after a press of both arrow buttons, the MIX mode it was given, before it is taken to be gone, in seconds. A starting value: Bitwig Studio has been
    /// observed to answer within 8 ms (docs/ROTO-CONTROL.md, test 15).
    static let hostTimeout: Double = 1
    /// How often a host that has MIX mode is sent PING DAW, in seconds, and how many in a row it may leave unanswered before it
    /// is taken to be gone and MIX mode goes back to TotalMix FX: 6 to 8 s after it was last heard. Nothing else shows that a
    /// host has quit, and the knobs' screens have been observed to go black then (docs/ROTO-CONTROL.md, test 27). By a reading
    /// of its code, the Bitwig Studio extension answers PING DAW in any state. Starting values: how long a busy Bitwig Studio
    /// can take to answer is not known.
    static let pingInterval: Double = 2, pingsMissed = 3

    private(set) var driver: RotoDriver
    /// The relay, or `nil` when the app has no virtual port for a host.
    private(set) var relay: RotoRelay?
    /// Who has PLUGIN mode.
    private(set) var pluginModeOwner = RotoPluginModeOwner.program
    /// The app's own instruments' pages, kept up to date whoever has PLUGIN mode.
    private(set) var pages = InstrumentPages()
    private var instrumentInput = RotoInputDecoder()
    /// Whether the device still has a preset's name from `page` for the MENU window's bottom line. It
    /// keeps the last one it was sent, so another owner's PLUGIN mode would show it too.
    private var presetNameIsOnDevice = false
    /// Whether the host has been heard, and has not since failed to answer.
    private(set) var hostAnswers = false
    /// Whether the device's track sets choose who has MIX mode: "MIX-TRACKS" is TotalMix FX and "MIX-RTN" the host.
    /// Pressing both arrow buttons changes the set, which the firmware does by itself and shows on its MENU screen
    /// (docs/ROTO-CONTROL.md, test 10). Only a press counts: the set the device starts with changes nothing.
    private(set) var arrowsChooseMixer = false
    /// When a host that had been heard, or a press of both arrow buttons, was given MIX mode, until the host is heard. Only then is
    /// a press reported, to be saved.
    private var mixModeGivenAt: Double?
    /// When the host was last sent PING DAW, and how many it has been sent since it was last heard.
    private var pingedAt: Double?, unansweredPings = 0
    /// Whether the host has answered PING DAW. One that never has is not judged by it.
    private var answersPings = false
    /// Whether SysEx passed between the device and the host is logged, for hardware tests.
    var logsRelay = false

    private let id: SurfaceID
    /// The messages the host has yet to answer, and when each was passed on, oldest first.
    private var unanswered: [(message: [UInt8], since: Double)] = []

    /// A session for the surface `id`, with a relay if `relays` or if the app's instrument has PLUGIN mode.
    init(id: SurfaceID, relays: Bool = false, hostHasMixMode: Bool = false, pluginModeOwner: RotoPluginModeOwner = .program) {
        self.id = id
        self.pluginModeOwner = pluginModeOwner
        driver = RotoDriver(id: id)
        guard relays || pluginModeOwner == .instruments else { return }
        var relay = RotoRelay()
        _ = relay.setHostHasMixMode(relays && hostHasMixMode)
        _ = relay.setHostHasPluginMode(pluginModeOwner == .program)
        self.relay = relay
        driver.hostHasMixMode = self.hostHasMixMode
    }

    /// Whether the host has MIX mode.
    var hostHasMixMode: Bool { relay?.hostHasMixMode ?? false }
    /// Whether the Roto-Control is in PLUGIN mode, as far as the relay knows; false without one.
    var isInPluginMode: Bool { relay?.knobMode == .plugin }

    // MARK: The device's connection

    /// Forgets the device, for ports that were closed: a new driver, and a relay that no longer
    /// assumes a mode. What the host sent is kept, since the host is still there.
    mutating func disconnect() {
        driver = RotoDriver(id: id)
        driver.hostHasMixMode = hostHasMixMode
        relay?.deviceRestarted()
        instrumentInput = RotoInputDecoder()
        pages.leavePluginMode()
        presetNameIsOnDevice = false
        unanswered = []
        // `mixModeGivenAt` stays: whether the host answers has nothing to do with the device's connection.
    }

    /// Starts the handshake for ports just opened: the bytes for the device.
    mutating func start(now: Double) -> [UInt8] {
        disconnect()
        return driver.start(now: now)
    }

    // MARK: Input

    /// Takes bytes from the Roto-Control.
    mutating func fromDevice(_ bytes: [UInt8], hub: inout SurfaceHub, now: Double) -> RotoSessionStep {
        var step = RotoSessionStep()
        guard relay != nil else {
            toDriver(bytes, hub: &hub, now: now, into: &step)
            return step
        }
        // One message at a time, since a message can change who the next one is for.
        for byte in bytes {
            if let output = relay?.fromDevice([byte]), !output.decisions.isEmpty {
                carryOut(output, hub: &hub, now: now, into: &step)
            }
        }
        return step
    }

    /// Takes bytes from the host on the virtual port.
    mutating func fromHost(_ bytes: [UInt8], hub: inout SurfaceHub, now: Double) -> RotoSessionStep {
        var step = RotoSessionStep()
        guard !bytes.isEmpty, let output = relay?.fromHost(bytes) else { return step }
        // Only the Roto-Control's own messages count: other programs may send, e.g., a clock to every port.
        if output.decisions.contains(where: { $0.source == .host && RotoSysEx.unframe($0.bytes) != nil }) {
            if !hostAnswers { step.log.append("A program is sending Roto-Control messages to the app's MIDI port") }
            hostAnswers = true
            unanswered = []
            unansweredPings = 0
            // DAW STARTED: a new program, or a new instance, which has answered nothing yet.
            if output.decisions.contains(where: { $0.source == .host && $0.bytes == RotoOutgoing.dawStarted.bytes }) { answersPings = false }
            if output.decisions.contains(where: { $0.source == .host && RotoSysEx.unframe($0.bytes).map { $0.group == 0x0A && $0.command == 0x03 } == true }) {
                answersPings = true
            }
            if mixModeGivenAt != nil { step.hostHasMixMode = true }
            mixModeGivenAt = nil
        }
        carryOut(output, hub: &hub, now: now, into: &step)
        return step
    }

    /// Gives MIX mode to the host, or takes it back; nothing without a relay.
    mutating func setHostHasMixMode(_ on: Bool, hub: inout SurfaceHub, now: Double) -> RotoSessionStep {
        var step = RotoSessionStep()
        // One that was heard can have quit since, unnoticed, so it has to answer here too.
        mixModeGivenAt = on && !hostHasMixMode && hostAnswers ? now : nil
        guard let output = relay?.setHostHasMixMode(on) else { return step }
        driver.hostHasMixMode = on
        if on { driver.handToHost() }
        carryOut(output, hub: &hub, now: now, into: &step)
        return step
    }

    /// Sets whether the arrow buttons choose who has MIX mode. A host that has it is told the mode again, since the track
    /// set it is told of can change.
    mutating func setArrowsChooseMixer(_ on: Bool, hub: inout SurfaceHub, now: Double) -> RotoSessionStep {
        var step = RotoSessionStep()
        guard on != arrowsChooseMixer else { return step }
        arrowsChooseMixer = on
        relay?.trackSetsAreLocal = on
        if driver.isConnected, let output = relay?.mixModeForHost { carryOut(output, hub: &hub, now: now, into: &step) }
        return step
    }

    /// The user pressed both arrow buttons, and the device now shows the track set `set`.
    private mutating func chooseMixer(by set: RotoTrackSet, _ bytes: [UInt8], hub: inout SurfaceHub, now: Double, into step: inout RotoSessionStep) {
        let toHost = set != .audio
        if toHost, hostHasMixMode, let output = relay?.mixModeForHost {
            // Chosen in the app or kept from the last launch, with the device on the other set until now. The host has to
            // answer here too, so that a press always brings TotalMix FX back where there is no host.
            carryOut(output, hub: &hub, now: now, into: &step)
            mixModeGivenAt = now
        } else if toHost != hostHasMixMode, !toHost || hostAnswers {
            step.append(setHostHasMixMode(toHost, hub: &hub, now: now))
            if toHost { mixModeGivenAt = now } else { step.hostHasMixMode = false }
            step.log.append("The arrow buttons gave MIX mode to " + (toHost ? "the program on the app's MIDI port" : "TotalMix FX"))
        } else {
            // TotalMix FX has it already, or keeps it because there is no host that could take it.
            if toHost { step.log.append("The arrow buttons left MIX mode with TotalMix FX: no program has been heard on the app's MIDI port") }
            toDriver(bytes, hub: &hub, now: now, into: &step)
        }
    }

    /// Gives PLUGIN mode to the app's own instrument or to the program on the virtual port, at once,
    /// whatever the device is showing. The owner before is told nothing, as a program never is when the
    /// device leaves PLUGIN mode; what it sends from then on reaches the device no more. A session without
    /// a relay (the app never makes one with an instrument) gets one here and doesn't know the device's mode, so the
    /// instrument's page waits for the device to say it.
    mutating func setPluginModeOwner(_ owner: RotoPluginModeOwner, hub: inout SurfaceHub, now: Double) -> RotoSessionStep {
        var step = RotoSessionStep()
        guard owner != pluginModeOwner else { return step }
        pluginModeOwner = owner
        if relay == nil {
            relay = RotoRelay()
            relay?.trackSetsAreLocal = arrowsChooseMixer
        }
        if isInPluginMode { blankPresetName(into: &step) }
        pages.leavePluginMode()
        instrumentInput = RotoInputDecoder()
        // An answer for PLUGIN mode is no longer the program's to give; one for the transport switches is.
        unanswered.removeAll { $0.message != Self.requestTransportStatus }
        guard let output = relay?.setHostHasPluginMode(owner == .program) else { return step }
        carryOut(output, hub: &hub, now: now, into: &step)
        // As when the device says them, the program has to answer.
        if owner == .program, let relay, relay.knobMode == .plugin {
            passedToHost(Self.setPluginMode, hub: &hub, now: now, into: &step)
            if relay.transportSwitchesActive { passedToHost(Self.requestTransportStatus, hub: &hub, now: now, into: &step) }
        }
        return step
    }

    /// SET PLUGIN MODE (`0B 01`) with macro page 0, and REQUEST TRANSPORT STATUS (`0A 0A`), as the
    /// device sends them.
    private static let setPluginMode = RotoSysEx.frame(.plugin, 0x01, [0]), requestTransportStatus = RotoSysEx.frame(.general, 0x0A)

    // MARK: The app's own instruments

    /// Takes the active instruments, in order, and which has the knobs (`InstrumentPages.setInstruments`).
    mutating func setInstruments(_ new: [(id: UUID, name: String)], selected: UUID?) -> RotoSessionStep {
        fromInstruments(pages.setInstruments(new, selected: selected))
    }

    /// Gives the knobs to another instrument, chosen in the app.
    mutating func selectInstrument(_ id: UUID) -> RotoSessionStep { fromInstruments(pages.select(id)) }

    /// Takes the layout of an instrument that has loaded, or `nil` when it was closed or its process ended.
    mutating func setInstrumentLoaded(_ id: UUID, layout: KnobLayout?) -> RotoSessionStep {
        fromInstruments(layout.map { pages.load(id, layout: $0) } ?? pages.unload(id))
    }

    /// Takes a changed list of what an instrument's knobs control, with their names.
    mutating func setInstrumentLayout(_ id: UUID, _ layout: KnobLayout, labels: [String?]) -> RotoSessionStep {
        fromInstruments(pages.setLayout(id, layout, labels: labels))
    }

    /// Offers a control to the knob the device is learning (`MacroPageDriver.offer`).
    mutating func offerInstrumentControl(_ id: UUID, _ control: PluginControl, name: String = "", value: Double) -> RotoSessionStep {
        fromInstruments(pages.offer(id, control, name: name, value: value))
    }

    /// Takes the round kept from the last launch.
    mutating func setInstrumentPageRound(_ round: Int) { pages.setPageRound(round) }

    /// Takes the loaded preset's name and the knobs' names.
    mutating func setInstrumentPreset(_ id: UUID, name: String?, labels: [String?]) -> RotoSessionStep {
        fromInstruments(pages.setPreset(id, name: name, labels: labels))
    }

    /// Takes the knobs' values and texts (`MacroPageDriver.setValues`).
    mutating func setInstrumentValues(_ id: UUID, _ values: [Double], texts: [String], revision: Int = 0, now: Double) -> RotoSessionStep {
        fromInstruments(pages.setValues(id, values, texts: texts, revision: revision, now: now))
    }

    /// The pages' messages for the device, none unless they have PLUGIN mode.
    private mutating func fromInstruments(_ messages: [MacroPageMessage]) -> RotoSessionStep {
        var step = RotoSessionStep()
        for message in messages { sendFromInstrument(message, into: &step) }
        return step
    }

    /// Blanks the instrument's preset name on the device, if it is still there.
    private mutating func blankPresetName(into step: inout RotoSessionStep) {
        guard presetNameIsOnDevice else { return }
        presetNameIsOnDevice = false
        step.toDevice += RotoOutgoing.currentTrackName("").bytes
    }

    private mutating func sendFromInstrument(_ message: MacroPageMessage, into step: inout RotoSessionStep) {
        guard pluginModeOwner == .instruments, isInPluginMode else { return }
        if logsRelay, case .message = message {
            step.log.append(RotoRelayDecision(source: .local, route: .toDevice, bytes: message.bytes, rule: "the app's instrument").description)
        }
        step.toDevice += message.bytes
        if case .message(.currentTrackName(let name)) = message { presetNameIsOnDevice = !name.isEmpty }
    }

    /// A message the relay has routed to the app's instrument.
    private mutating func toInstrument(_ bytes: [UInt8], hub: inout SurfaceHub, now: Double, into step: inout RotoSessionStep) {
        let round = pages.pageRound
        defer { if pages.pageRound != round { step.pageRound = pages.pageRound } }
        for input in instrumentInput.feed(bytes) {
            if case .message(.pluginMode) = input {
                driver.handToHost()
                if pages.isLearning { step.learning = false }
                for message in pages.enterPluginMode() { sendFromInstrument(message, into: &step) }
                continue
            }
            let answer = pages.fromDevice(input, now: now)
            for message in answer.messages { sendFromInstrument(message, into: &step) }
            if let id = pages.selectedID {
                if let turn = answer.turn { step.turns.append(OfInstrument(id: id, content: turn)) }
                if let learned = answer.learned { step.learnedKnob = OfInstrument(id: id, content: learned) }
            }
            if let learning = answer.learning { step.learning = learning }
            if let chosen = answer.chosen { step.chosenInstrument = chosen }
            // The rest of PLUGIN mode's messages get the driver's own answers, as with no program on the port.
            if case .message = input { toDriver(bytes, hub: &hub, now: now, into: &step) }
        }
    }

    /// What is due as time passes: the driver's, and its answer in place of a host that is gone.
    mutating func tick(hub: inout SurfaceHub, now: Double) -> RotoSessionStep {
        var step = RotoSessionStep()
        step.toDevice += driver.tick(now: now, hub: hub)
        if let first = unanswered.first, now - first.since >= Self.hostTimeout {
            let messages = unanswered.map(\.message)
            unanswered = []
            hostAnswers = false
            relay?.forgetHost()
            step.log.append("No answer on the app's MIDI port; the app answers the Roto-Control itself")
            for message in messages { toDriver(message, hub: &hub, now: now, into: &step) }
        }
        // The arrow buttons can be pressed by accident, so they leave no mixer without anyone behind it. Nor does a host that quits.
        let neverTookIt = mixModeGivenAt.map { now - $0 >= Self.hostTimeout } ?? false
        if pingHost(now: now, into: &step) || neverTookIt {
            hostAnswers = false
            answersPings = false
            relay?.forgetHost()
            let waiting = unanswered.map(\.message)
            unanswered = []
            step.append(setHostHasMixMode(false, hub: &hub, now: now))
            step.hostHasMixMode = false
            for message in waiting where message != Self.requestTransportStatus { toDriver(message, hub: &hub, now: now, into: &step) }
            // The transport switches are waiting for a status, or show the lights of a host that is gone.
            if relay?.transportSwitchesActive == true { toDriver(Self.requestTransportStatus, hub: &hub, now: now, into: &step) }
            step.log.append("No answer on the app's MIDI port; MIX mode is back with TotalMix FX")
        }
        return step
    }

    /// Sends PING DAW to a host that has just got MIX mode, and then every `pingInterval`, and returns whether that host is gone. Pings are counted, not
    /// the time, so that the Mac's sleep doesn't count against the host.
    private mutating func pingHost(now: Double, into step: inout RotoSessionStep) -> Bool {
        // One that has just left another message unanswered is still asked, so that MIX mode doesn't stay with it.
        guard hostHasMixMode, hostAnswers || answersPings else {
            pingedAt = nil
            unansweredPings = 0
            return false
        }
        if let last = pingedAt, now - last < Self.pingInterval { return false }
        if answersPings, unansweredPings >= Self.pingsMissed { return true }
        pingedAt = now
        unansweredPings += 1
        step.toHost += Self.pingDAW
        return false
    }

    /// PING DAW (`0A 02`), as the device sends it.
    private static let pingDAW = RotoSysEx.frame(.general, 0x02)

    /// Turns the hub's updates into bytes for the device; none while the host has it.
    mutating func render(_ updates: [SurfaceUpdate], hub: SurfaceHub, now: Double) -> [UInt8] {
        driver.render(updates, hub: hub, now: now)
    }

    // MARK: Routing

    private mutating func carryOut(_ output: RotoRelayOutput, hub: inout SurfaceHub, now: Double, into step: inout RotoSessionStep) {
        // The page is told at once, before the driver draws MIX mode or the program does.
        defer { if pages.isInPluginMode, !isInPluginMode { pages.leavePluginMode() } }
        for decision in output.decisions {
            if logsRelay, decision.bytes.first == 0xF0 { step.log.append(decision.description) }
            if pages.isInPluginMode, !isInPluginMode { pages.leavePluginMode() }
            switch decision.route {
            case .forLocalPlugin:
                toInstrument(decision.bytes, hub: &hub, now: now, into: &step)
            case .toHost:
                step.toHost += decision.bytes
                if decision.source == .device { passedToHost(decision.bytes, hub: &hub, now: now, into: &step) }
            case .toDevice:
                step.toDevice += decision.bytes
            case .forLocal:
                if arrowsChooseMixer, !isInPluginMode, driver.isConnected, case .trackSet(let set)? = RotoIncoming(sysEx: decision.bytes) {
                    chooseMixer(by: set, decision.bytes, hub: &hub, now: now, into: &step)
                } else {
                    toDriver(decision.bytes, hub: &hub, now: now, into: &step)
                }
            case .dropped:
                break
            }
        }
    }

    /// What the driver has to do about a message the device sent the host.
    private mutating func passedToHost(_ bytes: [UInt8], hub: inout SurfaceHub, now: Double, into step: inout RotoSessionStep) {
        guard let message = RotoIncoming(sysEx: bytes) else { return }
        switch message {
        case .pluginMode:
            driver.handToHost()
            blankPresetName(into: &step)
        case .requestTransportStatus:
            break
        case .allTracksMode, .singleTrackMode:
            unanswered = []
            return
        default:
            // With no host, the driver follows the rest of PLUGIN mode's messages as it does without a relay.
            if !hostAnswers, isInPluginMode { toDriver(bytes, hub: &hub, now: now, into: &step) }
            return
        }
        if hostAnswers {
            if !unanswered.contains(where: { $0.message == bytes }) { unanswered.append((bytes, now)) }
        } else {
            toDriver(bytes, hub: &hub, now: now, into: &step)
        }
    }

    private mutating func toDriver(_ bytes: [UInt8], hub: inout SurfaceHub, now: Double, into step: inout RotoSessionStep) {
        let wasConnected = driver.isConnected
        let result = driver.receive(bytes, hub: &hub, now: now)
        step.toDevice += result.midi
        step.core.append(result.core)
        // The handshake has just ended and the host has MIX mode: it is told the mode, to draw its page.
        if !wasConnected, driver.isConnected, let output = relay?.mixModeForHost {
            step.toHost += output.toHost.flatMap { $0 }
            step.toDevice += output.toDevice.flatMap { $0 }
        }
        // Back in MIX mode, an answer for PLUGIN mode or the transport switches is no longer due.
        if let message = RotoIncoming(sysEx: bytes) {
            switch message {
            case .allTracksMode, .singleTrackMode, .pingDAW: unanswered = []
            default: break
            }
        }
    }
}
