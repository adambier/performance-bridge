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

/// What a call to `RotoSession` produces, in the order to send it.
struct RotoSessionStep {
    /// Complete MIDI messages for the Roto-Control, in order.
    var toDevice: [UInt8] = []
    /// Complete MIDI messages for the host on the app's virtual port, in order.
    var toHost: [UInt8] = []
    /// Messages for TotalMix FX and updates for the other surfaces.
    var core = CoreOutput()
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
/// Pure: no input or output, and the time is passed in.
struct RotoSession {
    /// How long a host that has been heard may take to answer SET PLUGIN MODE or REQUEST TRANSPORT
    /// STATUS before it is taken to be gone, in seconds. A starting value: Bitwig Studio has been
    /// observed to answer within 8 ms (docs/ROTO-CONTROL.md, test 15).
    static let hostTimeout: Double = 1

    private(set) var driver: RotoDriver
    /// The relay, or `nil` when the app has no virtual port for a host.
    private(set) var relay: RotoRelay?
    /// Whether the host has been heard, and has not since failed to answer.
    private(set) var hostAnswers = false
    /// Whether SysEx passed between the device and the host is logged, for hardware tests.
    var logsRelay = false

    private let id: SurfaceID
    /// The messages the host has yet to answer, and when each was passed on, oldest first.
    private var unanswered: [(message: [UInt8], since: Double)] = []

    /// A session for the surface `id`, with a relay if `relays`.
    init(id: SurfaceID, relays: Bool = false, hostHasMixMode: Bool = false) {
        self.id = id
        driver = RotoDriver(id: id)
        guard relays else { return }
        var relay = RotoRelay()
        _ = relay.setHostHasMixMode(hostHasMixMode)
        self.relay = relay
        driver.hostHasMixMode = hostHasMixMode
    }

    /// Whether the host has MIX mode as well as PLUGIN mode.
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
        guard let output = relay?.fromDevice(bytes) else {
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

    /// Gives MIX mode to the host, or takes it back; nothing without a relay.
    mutating func setHostHasMixMode(_ on: Bool, hub: inout SurfaceHub, now: Double) -> RotoSessionStep {
        var step = RotoSessionStep()
        guard let output = relay?.setHostHasMixMode(on) else { return step }
        driver.hostHasMixMode = on
        if on { driver.handToHost() }
        carryOut(output, hub: &hub, now: now, into: &step)
        return step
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

    private mutating func carryOut(_ output: RotoRelayOutput, hub: inout SurfaceHub, now: Double, into step: inout RotoSessionStep) {
        for decision in output.decisions {
            if logsRelay, decision.bytes.first == 0xF0 { step.log.append(decision.description) }
            switch decision.route {
            case .toHost:
                step.toHost += decision.bytes
                if decision.source == .device { passedToHost(decision.bytes, hub: &hub, now: now, into: &step) }
            case .toDevice:
                step.toDevice += decision.bytes
            case .forLocal:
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
