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

/// Who has the Roto-Control's PLUGIN mode and its transport switches.
public enum RotoPluginModeOwner: String, Sendable {
    /// Another program, on the app's virtual port.
    case program
    /// The instrument the app hosts itself.
    case instruments
}

/// What a call to `RotoSession` produces, in the order to send it.
struct RotoSessionStep {
    /// Complete MIDI messages for the Roto-Control, in order.
    var toDevice: [UInt8] = []
    /// Complete MIDI messages for the host on the app's virtual port, in order.
    var toHost: [UInt8] = []
    /// Messages for TotalMix FX and updates for the other surfaces.
    var core = CoreOutput()
    /// Knobs of the app's own instrument that the user turned to move what they control, in order.
    var turns: [KnobTurn] = []
    /// The knob the user chose last, while assigning, for the next control.
    var chosenKnob: Int?
    /// Whether the device has entered its own learn mode on the instrument's page, or left it.
    var learning: Bool?
    /// The knob that took the control offered in learn mode.
    var learnedKnob: LearnedKnob?
    /// The page's new `MacroPageDriver.pageRound`, to be kept.
    var pageRound: Int?
    /// What changed or was passed on, for the log.
    var log: [String] = []
}

/// The Roto-Control's two owners behind its one port: `RotoDriver`, which has MIX mode on TotalMix
/// FX and the handshake, and a host on the app's virtual port (a DAW's Roto-Control integration; run
/// with Melbourne Instruments' Bitwig Studio extension), which has PLUGIN mode and the transport switches through `RotoRelay`. Without a
/// relay everything goes to the driver, as before there was one.
///
/// Only one owner writes to the device at a time: the relay drops what the host sends while the
/// driver has the device, and the driver is told to hold its output while the host has it.
///
/// Whether a host is there is known only from what it sends, since a virtual port can't tell who
/// listens to it. So each message a host should answer is passed on in every case; if none has
/// been heard, the driver answers too, as it does without a relay, and if one that was heard
/// doesn't answer within `hostTimeout`, the driver answers then. A host heard later takes over.
///
/// The instrument the app hosts itself can take that program's place (`setPluginModeOwner`). Its page
/// (`MacroPageDriver`) sits behind a relay of its own, so the same rules decide what reaches the
/// device, but it is told of each change of mode directly and always answers. What the program is
/// sent, while it has PLUGIN mode, is the same as before there was an instrument.
///
/// Pure: no input or output, and the time is passed in.
struct RotoSession {
    /// How long a host that has been heard may take to answer SET PLUGIN MODE or REQUEST TRANSPORT
    /// STATUS before it is taken to be gone, in seconds. A starting value: Bitwig Studio has been
    /// observed to answer within 8 ms (docs/ROTO-CONTROL.md, test 15).
    static let hostTimeout: Double = 1

    private(set) var driver: RotoDriver
    /// The relay, or `nil` when the app has no virtual port for a host.
    private(set) var relay: RotoRelay?
    /// Who has PLUGIN mode.
    private(set) var pluginModeOwner = RotoPluginModeOwner.program
    /// The app's own instrument's page, kept up to date whoever has PLUGIN mode.
    private(set) var page = MacroPageDriver()
    /// The relay between the device and `page`, used while it has PLUGIN mode.
    private var instrumentRelay = RotoRelay()
    private var instrumentInput = RotoInputDecoder()
    /// Whether the device still has a preset's name from `page` for the MENU window's bottom line. It
    /// keeps the last one it was sent, so another owner's PLUGIN mode would show it too.
    private var presetNameIsOnDevice = false
    /// Whether the program is to have MIX mode too while it has PLUGIN mode.
    private var programHasMixMode: Bool
    /// Whether the host has been heard, and has not since failed to answer.
    private(set) var hostAnswers = false
    /// Whether SysEx passed between the device and the host is logged, for hardware tests.
    var logsRelay = false

    private let id: SurfaceID
    /// The messages the host has yet to answer, and when each was passed on, oldest first.
    private var unanswered: [(message: [UInt8], since: Double)] = []

    /// A session for the surface `id`, with a relay if `relays`.
    init(id: SurfaceID, relays: Bool = false, hostHasMixMode: Bool = false, pluginModeOwner: RotoPluginModeOwner = .program) {
        self.id = id
        self.pluginModeOwner = pluginModeOwner
        programHasMixMode = relays && hostHasMixMode
        driver = RotoDriver(id: id)
        guard relays else { return }
        var relay = RotoRelay()
        if pluginModeOwner == .program { _ = relay.setHostHasMixMode(hostHasMixMode) }
        self.relay = relay
        driver.hostHasMixMode = self.hostHasMixMode
    }

    /// Whether the host has MIX mode as well as PLUGIN mode.
    var hostHasMixMode: Bool { relay?.hostHasMixMode ?? false }
    /// Whether the Roto-Control is in PLUGIN mode, as far as the relay in use knows; false without one.
    var isInPluginMode: Bool { activeRelay?.knobMode == .plugin }
    /// The relay the device's messages go through now.
    private var activeRelay: RotoRelay? { pluginModeOwner == .instruments ? instrumentRelay : relay }

    // MARK: The device's connection

    /// Forgets the device, for ports that were closed: a new driver, and a relay that no longer
    /// assumes a mode. What the host sent is kept, since the host is still there.
    mutating func disconnect() {
        driver = RotoDriver(id: id)
        driver.hostHasMixMode = hostHasMixMode
        relay?.deviceRestarted()
        instrumentRelay.deviceRestarted()
        instrumentInput = RotoInputDecoder()
        page.leavePluginMode()
        presetNameIsOnDevice = false
        unanswered = []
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
        guard let output = relayFromDevice(bytes) else {
            toDriver(bytes, hub: &hub, now: now, into: &step)
            return step
        }
        carryOut(output, hub: &hub, now: now, into: &step)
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
        }
        carryOut(output, hub: &hub, now: now, into: &step)
        return step
    }

    /// Gives MIX mode to the host, or takes it back; nothing without a relay. While the app's
    /// instrument has PLUGIN mode it is only noted, for when the program has it again.
    mutating func setHostHasMixMode(_ on: Bool, hub: inout SurfaceHub, now: Double) -> RotoSessionStep {
        var step = RotoSessionStep()
        guard relay != nil else { return step }
        programHasMixMode = on
        guard pluginModeOwner == .program, let output = relay?.setHostHasMixMode(on) else { return step }
        driver.hostHasMixMode = on
        if on { driver.handToHost() }
        carryOut(output, hub: &hub, now: now, into: &step)
        return step
    }

    /// Gives PLUGIN mode to the app's own instrument or to the program on the virtual port, at once,
    /// whatever the device is showing. The owner before is told nothing, as a program never is when the
    /// device leaves PLUGIN mode; what it sends from then on reaches the device no more. A session without
    /// a relay (the app never makes one with an instrument) doesn't know the device's mode here, so the
    /// instrument's page waits for the device to say it.
    mutating func setPluginModeOwner(_ owner: RotoPluginModeOwner, hub: inout SurfaceHub, now: Double) -> RotoSessionStep {
        var step = RotoSessionStep()
        guard owner != pluginModeOwner else { return step }
        let mode = activeRelay
        let hadMixMode = hostHasMixMode
        if mode?.knobMode == .plugin { blankPresetName(into: &step) }
        // The one that loses the device goes on as if the device were in MIX mode, where a relay
        // drops what its host sends but still remembers a program's track page.
        page.leavePluginMode()
        _ = relay?.setHostHasMixMode(false)
        relay?.deviceRestarted()
        instrumentRelay.deviceRestarted()
        instrumentInput = RotoInputDecoder()
        unanswered = []
        pluginModeOwner = owner
        guard let mode else {
            driver.hostHasMixMode = false
            return step
        }
        // The new owner's relay hears what the device last said of its mode, as if said again.
        _ = relayFromDevice(mode.lastMixMode)
        if owner == .program, programHasMixMode, let output = relay?.setHostHasMixMode(true), mode.knobMode == .mix {
            driver.handToHost()
            carryOut(output, hub: &hub, now: now, into: &step)
        }
        driver.hostHasMixMode = hostHasMixMode
        if mode.knobMode == .plugin {
            repeatFromDevice(Self.setPluginMode, hub: &hub, now: now, into: &step)
        } else if hadMixMode {
            repeatFromDevice(mode.lastMixMode, hub: &hub, now: now, into: &step)
        }
        if mode.transportSwitchesActive { repeatFromDevice(Self.requestTransportStatus, hub: &hub, now: now, into: &step) }
        return step
    }

    /// SET PLUGIN MODE (`0B 01`) with macro page 0, and REQUEST TRANSPORT STATUS (`0A 0A`), as the
    /// device sends them.
    private static let setPluginMode = RotoSysEx.frame(.plugin, 0x01, [0]), requestTransportStatus = RotoSysEx.frame(.general, 0x0A)

    private mutating func repeatFromDevice(_ bytes: [UInt8], hub: inout SurfaceHub, now: Double, into step: inout RotoSessionStep) {
        if let output = relayFromDevice(bytes) { carryOut(output, hub: &hub, now: now, into: &step) }
    }

    // MARK: The app's own instrument

    /// Takes an instrument that has loaded, or `nil` when it was closed or its process ended.
    mutating func setInstrument(name: String?, layout: KnobLayout) -> RotoSessionStep {
        fromInstrument(name.map { page.setInstrument(name: $0, layout: layout) } ?? page.clearInstrument())
    }

    /// Takes a changed list of what the instrument's knobs control, with their names.
    mutating func setInstrumentLayout(_ layout: KnobLayout, labels: [String?]) -> RotoSessionStep {
        fromInstrument(page.setLayout(layout, labels: labels))
    }

    /// Starts or ends assigning controls to the knobs.
    mutating func setInstrumentAssigning(_ on: Bool) -> RotoSessionStep { fromInstrument(page.setAssigning(on)) }

    /// Offers a control to the knob the device is learning (`MacroPageDriver.offer`).
    mutating func offerInstrumentControl(_ control: PluginControl, value: Double) -> RotoSessionStep {
        fromInstrument(page.offer(control, value: value))
    }

    /// Takes the page's round kept from the last launch.
    mutating func setInstrumentPageRound(_ round: Int) { page.setPageRound(round) }

    /// Takes the loaded preset's name and the knobs' names.
    mutating func setInstrumentPreset(name: String?, labels: [String?]) -> RotoSessionStep {
        fromInstrument(page.setPreset(name: name, labels: labels))
    }

    /// Takes the knobs' values and texts (`MacroPageDriver.setValues`).
    mutating func setInstrumentValues(_ values: [Double], texts: [String], revision: Int = 0, now: Double) -> RotoSessionStep {
        fromInstrument(page.setValues(values, texts: texts, revision: revision, now: now))
    }

    /// The page's messages for the device, by the rules a program's messages follow.
    private mutating func fromInstrument(_ messages: [MacroPageMessage]) -> RotoSessionStep {
        var step = RotoSessionStep()
        guard pluginModeOwner == .instruments else { return step }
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
        for decision in instrumentRelay.fromHost(message.bytes).decisions {
            if logsRelay, decision.bytes.first == 0xF0 { step.log.append(decision.description) }
            guard decision.route == .toDevice else { continue }
            step.toDevice += decision.bytes
            if case .message(.currentTrackName(let name)) = message { presetNameIsOnDevice = !name.isEmpty }
        }
    }

    /// A message the relay has routed to the app's instrument.
    private mutating func toInstrument(_ bytes: [UInt8], hub: inout SurfaceHub, now: Double, into step: inout RotoSessionStep) {
        let round = page.pageRound
        defer { if page.pageRound != round { step.pageRound = page.pageRound } }
        for input in instrumentInput.feed(bytes) {
            if case .message(.pluginMode) = input {
                driver.handToHost()
                if page.isLearning { step.learning = false }
                for message in page.enterPluginMode() { sendFromInstrument(message, into: &step) }
                continue
            }
            let answer = page.fromDevice(input, now: now)
            for message in answer.messages { sendFromInstrument(message, into: &step) }
            if let turn = answer.turn { step.turns.append(turn) }
            if let knob = answer.chosen { step.chosenKnob = knob }
            if let learning = answer.learning { step.learning = learning }
            if let learned = answer.learned { step.learnedKnob = learned }
            // The rest of PLUGIN mode's messages, and the transport switches, get the driver's own
            // answers, as with no program on the port.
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
        return step
    }

    /// Turns the hub's updates into bytes for the device; none while the host has it.
    mutating func render(_ updates: [SurfaceUpdate], hub: SurfaceHub, now: Double) -> [UInt8] {
        driver.render(updates, hub: hub, now: now)
    }

    // MARK: Routing

    /// The device's bytes through the relay in use; `nil` without one.
    private mutating func relayFromDevice(_ bytes: [UInt8]) -> RotoRelayOutput? {
        pluginModeOwner == .instruments ? instrumentRelay.fromDevice(bytes) : relay?.fromDevice(bytes)
    }

    private mutating func carryOut(_ output: RotoRelayOutput, hub: inout SurfaceHub, now: Double, into step: inout RotoSessionStep) {
        for decision in output.decisions {
            if logsRelay, decision.bytes.first == 0xF0 { step.log.append(decision.description) }
            switch decision.route {
            case .toHost where decision.source == .device && pluginModeOwner == .instruments:
                toInstrument(decision.bytes, hub: &hub, now: now, into: &step)
            case .toHost:
                step.toHost += decision.bytes
                if decision.source == .device { passedToHost(decision.bytes, hub: &hub, now: now, into: &step) }
            case .toDevice:
                step.toDevice += decision.bytes
            case .forLocal:
                // The page is told at once, before the driver draws MIX mode.
                if pluginModeOwner == .instruments, page.isInPluginMode, instrumentRelay.knobMode == .mix { page.leavePluginMode() }
                toDriver(decision.bytes, hub: &hub, now: now, into: &step)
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
        if !wasConnected, driver.isConnected, let relay, relay.hostHasMixMode { step.toHost += relay.lastMixMode }
        // Back in MIX mode, an answer for PLUGIN mode or the transport switches is no longer due.
        if let message = RotoIncoming(sysEx: bytes) {
            switch message {
            case .allTracksMode, .singleTrackMode, .pingDAW: unanswered = []
            default: break
            }
        }
    }
}
