import Foundation
#if canImport(RotoControl)
import RotoControl
#endif

// A relay between a Roto-Control and Melbourne Instruments' Bitwig Studio extension, used by the app
// (`RotoSession`) and by `sbdev relay`. The routing rules come from a reading of the extension's code
// and of the SysEx doc (docs/PLUGIN-MODE-PLAN.md, sections 2–4); the relay has run with the device and
// Bitwig Studio since (docs/ROTO-CONTROL.md, tests 15–21). Each rule is one function or one constant
// below, named for what it decides.

/// What the Roto-Control's knobs are on, as the relay follows it from what the device sends.
public enum RotoRelayKnobMode: Equatable, Sendable {
    /// MIX mode: the local owner has the device and the host's messages are dropped, unless the host
    /// has MIX mode too.
    case mix
    /// PLUGIN mode: the host has the device, unless another owner has PLUGIN mode.
    case plugin
}

/// One routing decision of the relay, for a log.
public struct RotoRelayDecision: Equatable, Sendable, CustomStringConvertible {
    /// Where a message came from.
    public enum Source: String, Equatable, Sendable {
        /// The Roto-Control.
        case device
        /// The host (the Bitwig Studio extension).
        case host
        /// The relay itself: a replayed message, or an answer it gives in the device's place.
        case relay
        /// The local owner of a mode, for its own log: the relay itself never decides about its messages.
        case local
    }

    /// Where a message went.
    public enum Route: String, Equatable, Sendable {
        /// Sent on to the host.
        case toHost = "host"
        /// Sent on to the device.
        case toDevice = "device"
        /// Left for the local owner of MIX mode.
        case forLocal = "local"
        /// Left for the local owner of PLUGIN mode, where the host doesn't have it.
        case forLocalPlugin = "local plugin"
        /// Sent nowhere.
        case dropped
    }

    /// Where the message came from.
    public var source: Source
    /// Where it went.
    public var route: Route
    /// The complete message.
    public var bytes: [UInt8]
    /// The rule that decided, in a few words.
    public var rule: String

    /// Makes a decision.
    public init(source: Source, route: Route, bytes: [UInt8], rule: String) {
        self.source = source
        self.route = route
        self.bytes = bytes
        self.rule = rule
    }

    /// The direction as a log prints it: "device → host", "host → device", "device → local",
    /// "device → local plugin", "relay → device", "relay → host", "dropped host", or "dropped device".
    public var direction: String {
        route == .dropped ? "dropped \(source.rawValue)" : "\(source.rawValue) → \(route.rawValue)"
    }

    /// The direction, the bytes in hex, and the rule.
    public var description: String {
        let hex = bytes.map { byte in
            let digits = String(byte, radix: 16, uppercase: true)
            return digits.count < 2 ? "0" + digits : digits
        }.joined(separator: " ")
        return "\(direction)  \(hex)   [\(rule)]"
    }
}

/// What the relay does with the bytes of one call: the routing decisions, in order.
public struct RotoRelayOutput: Equatable, Sendable {
    /// Every decision the call made, in the order the messages are to be sent.
    public var decisions: [RotoRelayDecision]

    /// Makes an output.
    public init(decisions: [RotoRelayDecision] = []) {
        self.decisions = decisions
    }

    /// The complete messages to send to the host, in order.
    public var toHost: [[UInt8]] { decisions.filter { $0.route == .toHost }.map(\.bytes) }
    /// The complete messages to send to the device, in order.
    public var toDevice: [[UInt8]] { decisions.filter { $0.route == .toDevice }.map(\.bytes) }
    /// The complete messages from the device left for the local owner, in order.
    public var forLocal: [[UInt8]] { decisions.filter { $0.route == .forLocal }.map(\.bytes) }
    /// The complete messages from the device left for the local owner of PLUGIN mode, in order.
    public var forLocalPlugin: [[UInt8]] { decisions.filter { $0.route == .forLocalPlugin }.map(\.bytes) }
    /// The complete messages sent nowhere, in order.
    public var dropped: [[UInt8]] { decisions.filter { $0.route == .dropped }.map(\.bytes) }
}

/// Routes MIDI between a Roto-Control (the device) and a host that believes it has the device to
/// itself, by the mode the device says it is in. The local owner, which ran the handshake as type
/// `02` and draws MIX mode, gets what is left.
///
/// The relay is pure: no I/O and no clock. Feed it each side's bytes as they arrive, in chunks of
/// any size (a SysEx message may span calls, and control changes may use running status), and
/// send what it returns. Every message it returns is complete.
///
/// The device's mode is unknown until the device sends one of the messages that tell it, so the
/// relay starts in MIX mode (or `initialMode`), where the host's messages are dropped.
///
/// MIX mode, PLUGIN mode, and the transport switches each have an owner of their own. The host always has the
/// transport switches. It has PLUGIN mode unless `setHostHasPluginMode(false)`, and MIX mode only after
/// `setHostHasMixMode(true)`.
///
/// The local owner of MIX mode never sees SET PLUGIN MODE (`0B 01`), which goes to PLUGIN mode's owner. So it has
/// to be told to hold its output while the host has the device (`RotoDriver.handToHost()` in the app)
/// and draw its page again on SET MIX ALL TRACKS MODE (`0C 01`).
public struct RotoRelay: Sendable {
    /// What the knobs are on. While the transport switches are active this is the mode the knobs
    /// were in when they became active.
    public private(set) var knobMode: RotoRelayKnobMode
    /// Whether the transport switches are active: from REQUEST TRANSPORT STATUS until the next
    /// SET PLUGIN MODE, SET MIX ALL TRACKS MODE, or SET MIX TRACK MODE.
    ///
    /// Only those three (`0B 01`, `0C 01`, `0C 02`) end it. If the device leaves its transport
    /// mode another way, the host's control changes 28–35 would keep passing to the device in MIX
    /// mode. In test R4 the device left it by SET MIX ALL TRACKS MODE (docs/ROTO-CONTROL.md,
    /// test 15), so another way is still to be watched.
    public private(set) var transportSwitchesActive = false
    /// The device's ROTO FW VERSION message (`0A 0E`), complete, if one is known. The relay keeps
    /// the last one the device sends; set it to give the relay one from elsewhere. It answers a
    /// host's REQUEST ROTO FW VERSION, which the Bitwig extension, as written, never gets to send
    /// through the relay (see `isSwallowedFromHost`).
    public var firmwareVersionReply: [UInt8]?

    /// Whether the host has MIX mode too, so that the device works as it would connected to the host
    /// alone, apart from the handshake, which stays with the local owner. Off by default. Change it
    /// with `setHostHasMixMode(_:)`, which returns the messages the change calls for.
    public private(set) var hostHasMixMode = false
    /// Whether the host has PLUGIN mode; on by default. Change it with `setHostHasPluginMode(_:)`.
    public private(set) var hostHasPluginMode = true
    /// Whether the host has the device's knobs, switches, and screens now: it has the mode the device is in.
    public var hostHasDevice: Bool { knobMode == .plugin ? hostHasPluginMode : hostHasMixMode }
    /// Whether the local owner uses the device's track sets (both arrow buttons) to choose who has MIX mode. SET ALL
    /// TRACKS MODE then never goes to the host, and the host is always told of the audio tracks, since the second set
    /// would have it show its return and master tracks. Off by default.
    public var trackSetsAreLocal = false
    /// The device's last SET MIX ALL TRACKS MODE or SET MIX TRACK MODE, complete, or SET MIX ALL
    /// TRACKS MODE with every byte 0 (audio tracks, level, mute, send 0) if it has sent neither. Its track set
    /// follows SET ALL TRACKS MODE.
    public private(set) var lastMixMode: [UInt8] = [0xF0, 0x00, 0x22, 0x03, 0x02, 0x0C, 0x01, 0x00, 0x00, 0x00, 0x00, 0xF7]
    /// The last SET MIX ALL TRACKS MODE, kept while the device shows a single track.
    private var lastAllTracksMode: [UInt8] = [0xF0, 0x00, 0x22, 0x03, 0x02, 0x0C, 0x01, 0x00, 0x00, 0x00, 0x00, 0xF7]

    private var deviceParser = RotoMIDIParser()
    private var hostParser = RotoMIDIParser()
    private var remembered = Remembered()

    /// Makes a relay that takes the device to be in `initialMode`.
    public init(initialMode: RotoRelayKnobMode = .mix) {
        knobMode = initialMode
    }

    /// Gives MIX mode to the host, or takes it back. In MIX mode the new owner has to be told the
    /// mode to draw its page, so the output holds the device's last mode message, for the host
    /// (`mixModeForHost`) or left for the local owner; in PLUGIN mode, or with no change, it is empty.
    public mutating func setHostHasMixMode(_ on: Bool) -> RotoRelayOutput {
        guard on != hostHasMixMode else { return RotoRelayOutput() }
        hostHasMixMode = on
        guard knobMode == .mix else { return RotoRelayOutput() }
        guard !on else { return mixModeForHost }
        return RotoRelayOutput(decisions: [RotoRelayDecision(source: .relay, route: .forLocal, bytes: lastMixMode,
                                                             rule: "the device's mode, for MIX mode's new owner")])
    }

    /// What a host that has MIX mode has to be sent, and the device on its behalf, for the host to draw its page
    /// from the start: the device's last MIX mode message, and REQUEST TRANSPORT STATUS if the transport switches
    /// are active, since the first ends them for the extension; and, for the device, the host's number of sends,
    /// which another owner's has replaced and the extension sends only when it changes (a reading of its code).
    /// Empty for a host without MIX mode or in PLUGIN mode.
    public var mixModeForHost: RotoRelayOutput {
        guard hostHasMixMode, knobMode == .mix else { return RotoRelayOutput() }
        var output = RotoRelayOutput(decisions: sentToHostOnDAWStarted.map {
            RotoRelayDecision(source: .relay, route: .toHost, bytes: $0, rule: "the device's mode, for MIX mode's owner")
        })
        output.decisions += sendCountForDevice
        return output
    }

    private var sendCountForDevice: [RotoRelayDecision] {
        remembered.sendCount.map {
            [RotoRelayDecision(source: .relay, route: .toDevice, bytes: $0, rule: "the host's number of sends, replayed for MIX mode")]
        } ?? []
    }

    /// Gives PLUGIN mode to the host, or to another local owner. In PLUGIN mode the output holds SET PLUGIN MODE for the
    /// new owner, and for the host also what it is sent when the device enters PLUGIN mode; in MIX mode, or with
    /// no change, it is empty. The owner before is told nothing, as a host never is when the device leaves
    /// PLUGIN mode.
    public mutating func setHostHasPluginMode(_ on: Bool) -> RotoRelayOutput {
        guard on != hostHasPluginMode else { return RotoRelayOutput() }
        hostHasPluginMode = on
        guard knobMode == .plugin else { return RotoRelayOutput() }
        let rule = "SET PLUGIN MODE, for PLUGIN mode's new owner"
        guard on else {
            return RotoRelayOutput(decisions: [RotoRelayDecision(source: .relay, route: .forLocalPlugin, bytes: Self.setPluginModeForHost, rule: rule)])
        }
        var output = RotoRelayOutput(decisions: sentToHostOnDAWStarted.map { RotoRelayDecision(source: .relay, route: .toHost, bytes: $0, rule: rule) })
        appendReplay(to: &output)
        return output
    }

    /// The host's track page and sends for the device, over what the local owner of MIX mode drew.
    private func appendReplay(to output: inout RotoRelayOutput) {
        guard !hostHasMixMode else { return }
        output.decisions += replayOnEnteringPluginMode.map {
            RotoRelayDecision(source: .relay, route: .toDevice, bytes: $0, rule: "replayed on entering PLUGIN mode")
        }
    }

    /// Takes the device to have started again: its mode is unknown until it says, so MIX mode is
    /// assumed, as at the start, and a message it had half sent is dropped. What the host sent is kept.
    public mutating func deviceRestarted() {
        knobMode = .mix
        transportSwitchesActive = false
        deviceParser = RotoMIDIParser()
    }

    /// Forgets the host's track page and sends, for a host that is gone.
    public mutating func forgetHost() {
        remembered = Remembered()
        hostParser = RotoMIDIParser()
    }

    // MARK: The host's last track page and sends

    /// What the host last sent of its track page and sends, each a complete message.
    private struct Remembered: Sendable {
        var trackCount: [UInt8]?
        var firstTrack: [UInt8]?
        var trackDetails: [[UInt8]] = []
        var trackDetailsEnd: [UInt8]?
        /// Whether TRACK DETAILS END has closed the list, so that the next TRACK DETAILS starts a
        /// new one.
        var trackDetailsClosed = false
        var sendCount: [UInt8]?
        var sendNames: [UInt8]?
        var selectTrack: [UInt8]?
    }

    /// The most TRACK DETAILS messages kept, against a host that never ends its list. A page has
    /// eight.
    static let maximumRememberedTrackDetails = 64

    /// Keeps a host message if it is one of those replayed on coming back to PLUGIN mode: NUM
    /// TRACKS, FIRST TRACK, each TRACK DETAILS up to the next TRACK DETAILS END, NUM SEND TRACKS,
    /// SEND TRACK NAMES, and DAW SELECT TRACK. Called in every mode.
    ///
    /// NUM TRACKS and FIRST TRACK each start a new list of TRACK DETAILS. Per the extension's
    /// code, they come before the details, and for a project with no tracks they are followed by
    /// TRACK DETAILS END alone, after which an older list must not be replayed.
    private mutating func remember(_ bytes: [UInt8], group: UInt8, command: UInt8) {
        switch (group, command) {
        case (0x0A, 0x04):
            remembered.trackCount = bytes
            remembered.trackDetails = []
            remembered.trackDetailsClosed = false
        case (0x0A, 0x05):
            remembered.firstTrack = bytes
            remembered.trackDetails = []
            remembered.trackDetailsClosed = false
        case (0x0A, 0x07):
            if remembered.trackDetailsClosed {
                remembered.trackDetails = []
                remembered.trackDetailsClosed = false
            }
            if remembered.trackDetails.count < Self.maximumRememberedTrackDetails {
                remembered.trackDetails.append(bytes)
            }
        case (0x0A, 0x08):
            remembered.trackDetailsEnd = bytes
            remembered.trackDetailsClosed = true
        case (0x0C, 0x03): remembered.sendCount = bytes
        case (0x0C, 0x08): remembered.sendNames = bytes
        case (0x0C, 0x04): remembered.selectTrack = bytes
        default: break
        }
    }

    /// The remembered messages, in the order they are replayed to the device on a change into
    /// PLUGIN mode: NUM TRACKS, FIRST TRACK, the TRACK DETAILS, TRACK DETAILS END, NUM SEND
    /// TRACKS, SEND TRACK NAMES, and DAW SELECT TRACK, each only if the host has sent one. A list
    /// of TRACK DETAILS the host has not yet ended is ended here (this project's choice).
    ///
    /// The reason for the replay is an inference from the extension's code: on SET PLUGIN MODE
    /// it sends its plugins again, but not these, which the local owner's MIX page has overwritten.
    public var replayOnEnteringPluginMode: [[UInt8]] {
        var messages: [[UInt8]] = []
        if let count = remembered.trackCount { messages.append(count) }
        if let first = remembered.firstTrack { messages.append(first) }
        messages += remembered.trackDetails
        if let end = remembered.trackDetailsEnd {
            messages.append(end)
        } else if !remembered.trackDetails.isEmpty {
            messages.append(RotoOutgoing.trackDetailsEnd.bytes)
        }
        if let count = remembered.sendCount { messages.append(count) }
        if let names = remembered.sendNames { messages.append(names) }
        if let track = remembered.selectTrack { messages.append(track) }
        return messages
    }

    // MARK: Control changes

    /// Whether a control change on channel 16 is one the device sends its host in PLUGIN mode:
    /// knobs (12–19 and 44–51), switches (20–27), touches (52–59), and transport (28–37).
    static func isPluginModeDeviceCC(channel: UInt8, controller: UInt8) -> Bool {
        guard channel == RotoCC.channel else { return false }
        return (12...19).contains(controller) || (44...51).contains(controller)
            || (20...27).contains(controller) || (52...59).contains(controller)
            || isDeviceTransportCC(channel: channel, controller: controller)
    }

    /// Whether a control change is one of the device's transport controls: channel 16, 28–37.
    static func isDeviceTransportCC(channel: UInt8, controller: UInt8) -> Bool {
        channel == RotoCC.channel && (28...37).contains(controller)
    }

    /// Whether a control change is one of the host's transport lights: channel 16, 28–35.
    static func isHostTransportCC(channel: UInt8, controller: UInt8) -> Bool {
        channel == RotoCC.channel && (28...35).contains(controller)
    }

    // MARK: From the device

    /// Whether a SysEx message from the device changes the mode, and to what. SET PLUGIN MODE
    /// (`0B 01`) means PLUGIN mode; SET MIX ALL TRACKS MODE (`0C 01`) and SET MIX TRACK MODE
    /// (`0C 02`) mean MIX mode. Each also ends the transport switches' layer.
    static func knobMode(setBy group: UInt8, _ command: UInt8) -> RotoRelayKnobMode? {
        switch (group, command) {
        case (0x0B, 0x01): return .plugin
        case (0x0C, 0x01), (0x0C, 0x02): return .mix
        default: return nil
        }
    }

    /// Whether a SysEx message from the device is never passed to a host that has only PLUGIN mode: SET MIX
    /// ALL TRACKS MODE, SET MIX TRACK MODE, and SET ALL TRACKS MODE, which the local owner
    /// answers; and ROTO-DAW CONNECTED, PING DAW, ROTO FW VERSION, and ROTO SYSEX API VERSION,
    /// which belong to the local owner's handshake.
    static func isLocalWithoutMixMode(_ group: UInt8, _ command: UInt8) -> Bool {
        switch (group, command) {
        case (0x0C, 0x01), (0x0C, 0x02), (0x0C, 0x05): return true
        default: return isHandshake(group, command)
        }
    }

    /// Whether a SysEx message from the device belongs to the local owner's handshake: ROTO-DAW
    /// CONNECTED, PING DAW, ROTO FW VERSION, or ROTO SYSEX API VERSION.
    static func isHandshake(_ group: UInt8, _ command: UInt8) -> Bool {
        group == 0x0A && [0x0C, 0x02, 0x0E, 0x10].contains(command)
    }

    /// Whether a SysEx message from the device goes to the host in PLUGIN mode: every PLUGIN
    /// (`0B`) message, SET FIRST TRACK (`0A 06`), ROTO SELECT TRACK (`0A 09`), REQUEST TRANSPORT
    /// STATUS (`0A 0A`), TOGGLE TRACK GROUPING (`0C 06`), and REQUEST SEND TRACK NAMES (`0C 07`).
    static func passesToHostInPluginMode(_ group: UInt8, _ command: UInt8) -> Bool {
        if group == 0x0B { return true }
        switch (group, command) {
        case (0x0A, 0x06), (0x0A, 0x09), (0x0A, 0x0A), (0x0C, 0x06), (0x0C, 0x07): return true
        default: return false
        }
    }

    /// Whether a SysEx message from the device goes to a host without the mode the device is in: only
    /// REQUEST TRANSPORT STATUS (`0A 0A`).
    static func passesToHostInAnyMode(_ group: UInt8, _ command: UInt8) -> Bool {
        group == 0x0A && command == 0x0A
    }

    /// Takes bytes from the device and returns what to do with the messages they complete.
    public mutating func fromDevice<S: Sequence>(_ bytes: S) -> RotoRelayOutput where S.Element == UInt8 {
        var output = RotoRelayOutput()
        for message in deviceParser.feed(bytes) {
            switch message {
            case .sysEx(let sysEx):
                routeDeviceSysEx(sysEx, into: &output)
            case .controlChange(let channel, let controller, let value):
                let cc: [UInt8] = [0xB0 | (channel & 0x0F), controller, value]
                output.decisions.append(routeDeviceCC(cc, channel: channel, controller: controller))
            case .other(let other):
                output.decisions.append(RotoRelayDecision(source: .device, route: .forLocal, bytes: other,
                                                          rule: "not a control change or SysEx"))
            }
        }
        return output
    }

    private mutating func routeDeviceSysEx(_ bytes: [UInt8], into output: inout RotoRelayOutput) {
        func decide(_ route: RotoRelayDecision.Route, _ rule: String) {
            output.decisions.append(RotoRelayDecision(source: .device, route: route, bytes: bytes, rule: rule))
        }
        guard let (group, command, _) = RotoSysEx.unframe(bytes) else {
            decide(.forLocal, "not a Roto-Control message")
            return
        }
        if group == 0x0A, command == 0x0E { firmwareVersionReply = bytes }
        // PING DAW starts a handshake: the local owner draws MIX mode once it is done, and the
        // device then says its mode if that is PLUGIN mode (docs/ROTO-CONTROL.md, test 1's SET
        // PLUGIN MODE right after CONNECTED). Until then the host is kept away.
        if group == 0x0A, command == 0x02 {
            knobMode = .mix
            transportSwitchesActive = false
        }
        if group == 0x0A, command == 0x0A { transportSwitchesActive = true }
        // Kept with the last mode, so that an owner told that mode later is told the set the device shows.
        if group == 0x0C, command == 0x05, bytes.count > 7 {
            lastAllTracksMode[7] = bytes[7]
            if Self.isAllTracksMode(lastMixMode) { lastMixMode[7] = bytes[7] }
        }

        if let mode = Self.knobMode(setBy: group, command) {
            let entering = mode == .plugin && knobMode != .plugin
            let leavingAnothers = mode == .mix && knobMode == .plugin && !hostHasPluginMode
            knobMode = mode
            transportSwitchesActive = false
            if mode == .plugin {
                let rule = entering ? "SET PLUGIN MODE: now in PLUGIN mode" : "SET PLUGIN MODE: still in PLUGIN mode"
                decide(hostHasPluginMode ? .toHost : .forLocalPlugin, rule)
                if entering, hostHasPluginMode { appendReplay(to: &output) }
            } else {
                lastMixMode = bytes
                if Self.isAllTracksMode(bytes) { lastAllTracksMode = bytes }
                if hostHasMixMode {
                    // A host that started while another owner had PLUGIN mode was told nothing, and SET MIX TRACK MODE alone
                    // doesn't bring it up.
                    if leavingAnothers, !Self.isAllTracksMode(bytes) {
                        output.decisions.append(RotoRelayDecision(source: .relay, route: .toHost, bytes: forHost(lastAllTracksMode),
                                                                  rule: "the device's last SET MIX ALL TRACKS MODE, which brings up a new host"))
                    }
                    output.decisions.append(RotoRelayDecision(source: .device, route: .toHost, bytes: lastMixModeForHost,
                                                              rule: "now in MIX mode, which the host has"))
                    output.decisions += sendCountForDevice
                } else {
                    decide(.forLocal, "now in MIX mode; never passed to the host")
                }
            }
            return
        }
        if trackSetsAreLocal, group == 0x0C, command == 0x05 {
            decide(.forLocal, "both arrow buttons, which the local owner uses")
            return
        }
        if hostHasMixMode, knobMode == .mix, !Self.isHandshake(group, command) {
            decide(.toHost, "MIX mode, which the host has")
            return
        }
        if Self.isLocalWithoutMixMode(group, command) {
            decide(.forLocal, "never passed to the host")
            return
        }
        switch knobMode {
        case .plugin:
            if Self.passesToHostInAnyMode(group, command) {
                decide(.toHost, "REQUEST TRANSPORT STATUS: transport switches active")
            } else if Self.passesToHostInPluginMode(group, command) {
                decide(hostHasPluginMode ? .toHost : .forLocalPlugin, "PLUGIN mode")
            } else {
                decide(.forLocal, "PLUGIN mode, not a message for the host")
            }
        case .mix:
            if Self.passesToHostInAnyMode(group, command) {
                decide(.toHost, "REQUEST TRANSPORT STATUS: transport switches active")
            } else {
                decide(.forLocal, "MIX mode")
            }
        }
    }

    private func routeDeviceCC(_ bytes: [UInt8], channel: UInt8, controller: UInt8) -> RotoRelayDecision {
        switch knobMode {
        case .plugin:
            if !hostHasPluginMode, transportSwitchesActive, Self.isDeviceTransportCC(channel: channel, controller: controller) {
                return RotoRelayDecision(source: .device, route: .toHost, bytes: bytes, rule: "PLUGIN mode, transport switches active")
            }
            if Self.isPluginModeDeviceCC(channel: channel, controller: controller) {
                return RotoRelayDecision(source: .device, route: hostHasPluginMode ? .toHost : .forLocalPlugin, bytes: bytes, rule: "PLUGIN mode")
            }
            return RotoRelayDecision(source: .device, route: .forLocal, bytes: bytes, rule: "PLUGIN mode, not a control for the host")
        case .mix:
            if hostHasMixMode {
                return RotoRelayDecision(source: .device, route: .toHost, bytes: bytes, rule: "MIX mode, which the host has")
            }
            if transportSwitchesActive, Self.isDeviceTransportCC(channel: channel, controller: controller) {
                return RotoRelayDecision(source: .device, route: .toHost, bytes: bytes, rule: "MIX mode, transport switches active")
            }
            return RotoRelayDecision(source: .device, route: .forLocal, bytes: bytes, rule: "MIX mode")
        }
    }

    // MARK: From the host

    /// Whether a SysEx message from the host is swallowed in every mode: DAW STARTED (`0A 01`),
    /// which would start the device's handshake again, DAW PING RESPONSE (`0A 03`), and REQUEST
    /// ROTO FW VERSION (`0A 0D`), which the relay answers itself if it knows the version.
    ///
    /// Per its code, the Bitwig extension sends REQUEST ROTO FW VERSION only on receiving ROTO-DAW
    /// CONNECTED, which the relay never passes to it. So with that extension as written the
    /// answer is never asked for; it is kept for a host that asks at another time.
    static func isSwallowedFromHost(_ group: UInt8, _ command: UInt8) -> Bool {
        group == 0x0A && (command == 0x01 || command == 0x03 || command == 0x0D)
    }

    /// Whether a SysEx message goes to the device from a host without the device's mode while the transport
    /// switches are active: only TRANSPORT STATUS (`0A 0B`).
    static func passesToDeviceWithTransport(_ group: UInt8, _ command: UInt8) -> Bool {
        group == 0x0A && command == 0x0B
    }

    /// SET PLUGIN MODE (`0B 01`) with macro page 0, as the relay sends it to a host that has
    /// started again while the device is in PLUGIN mode.
    static let setPluginModeForHost: [UInt8] = [0xF0, 0x00, 0x22, 0x03, 0x02, 0x0B, 0x01, 0x00, 0xF7]
    /// REQUEST TRANSPORT STATUS (`0A 0A`), as the relay sends it to a host that has started again
    /// while the transport switches are active.
    static let requestTransportStatusForHost: [UInt8] = [0xF0, 0x00, 0x22, 0x03, 0x02, 0x0A, 0x0A, 0xF7]

    /// What the relay itself sends the host on DAW STARTED, so that an extension the host has
    /// loaded again in the middle of a session comes up: if the host has the mode the device is in, SET PLUGIN
    /// MODE or the device's last MIX mode message; then REQUEST TRANSPORT STATUS if the transport switches are
    /// active; otherwise nothing.
    ///
    /// The reason is from the extension's code: a new instance drops every SysEx message until
    /// it receives SET PLUGIN MODE, SET MIX ALL TRACKS MODE, or REQUEST TRANSPORT STATUS. Seen
    /// once with Bitwig Studio, in PLUGIN mode: its plugin list followed within 1 ms
    /// (docs/ROTO-CONTROL.md, test 15). The macro page byte is 0, since the relay does not follow the page (an
    /// inference that the extension then asks for nothing more).
    var sentToHostOnDAWStarted: [[UInt8]] {
        var messages: [[UInt8]] = []
        if hostHasDevice, knobMode == .plugin {
            messages.append(Self.setPluginModeForHost)
        } else if hostHasDevice {
            // SET MIX TRACK MODE alone doesn't bring up a new instance.
            if !Self.isAllTracksMode(lastMixMode) { messages.append(forHost(lastAllTracksMode)) }
            messages.append(lastMixModeForHost)
        }
        if transportSwitchesActive { messages.append(Self.requestTransportStatusForHost) }
        return messages
    }

    /// Whether a message is SET MIX ALL TRACKS MODE (`0C 01`), whose first data byte is the track set.
    private static func isAllTracksMode(_ bytes: [UInt8]) -> Bool { bytes.count > 8 && bytes[5] == 0x0C && bytes[6] == 0x01 }

    /// `lastMixMode` as the host is told it: of the audio tracks where `trackSetsAreLocal`.
    private var lastMixModeForHost: [UInt8] { forHost(lastMixMode) }

    private func forHost(_ mode: [UInt8]) -> [UInt8] {
        guard trackSetsAreLocal, Self.isAllTracksMode(mode) else { return mode }
        var bytes = mode
        bytes[7] = 0
        return bytes
    }

    /// Takes bytes from the host and returns what to do with the messages they complete.
    public mutating func fromHost<S: Sequence>(_ bytes: S) -> RotoRelayOutput where S.Element == UInt8 {
        var output = RotoRelayOutput()
        for message in hostParser.feed(bytes) {
            switch message {
            case .sysEx(let sysEx):
                routeHostSysEx(sysEx, into: &output)
            case .controlChange(let channel, let controller, let value):
                let cc: [UInt8] = [0xB0 | (channel & 0x0F), controller, value]
                output.decisions.append(channel == RotoCC.channel
                    ? routeHostCC(cc, isTransportLight: Self.isHostTransportCC(channel: channel, controller: controller)) : Self.notForTheDevice(cc))
            case .other(let other):
                output.decisions.append(Self.notForTheDevice(other))
            }
        }
        return output
    }

    /// The Roto-Control's protocol from a host is its own SysEx and control changes on channel 16
    /// (docs/ROTO-CONTROL.md, section 5), and the Bitwig extension sends nothing else (a reading of its code). Anything
    /// else on the port is another program's, which may send to every port there is: Mackie Control messages have
    /// been observed to arrive (docs/ROTO-CONTROL.md, section 5).
    private static func notForTheDevice(_ bytes: [UInt8]) -> RotoRelayDecision {
        RotoRelayDecision(source: .host, route: .dropped, bytes: bytes, rule: "not a message for a Roto-Control")
    }

    private mutating func routeHostSysEx(_ bytes: [UInt8], into output: inout RotoRelayOutput) {
        func decide(_ route: RotoRelayDecision.Route, _ rule: String) {
            output.decisions.append(RotoRelayDecision(source: .host, route: route, bytes: bytes, rule: rule))
        }
        guard let (group, command, _) = RotoSysEx.unframe(bytes) else {
            output.decisions.append(Self.notForTheDevice(bytes))
            return
        }
        if Self.isSwallowedFromHost(group, command) {
            if command == 0x0D, let reply = firmwareVersionReply {
                decide(.dropped, "REQUEST ROTO FW VERSION: answered by the relay")
                output.decisions.append(RotoRelayDecision(source: .relay, route: .toHost, bytes: reply,
                                                          rule: "ROTO FW VERSION, as the device last sent it"))
            } else if command == 0x0D {
                decide(.dropped, "REQUEST ROTO FW VERSION: no version known")
            } else if command == 0x01 {
                decide(.dropped, "DAW STARTED: never passed to the device")
                for message in sentToHostOnDAWStarted {
                    output.decisions.append(RotoRelayDecision(source: .relay, route: .toHost, bytes: message,
                                                              rule: "the device's mode, for a host that has started again"))
                }
            } else {
                decide(.dropped, "DAW PING RESPONSE: never passed to the device")
            }
            return
        }
        if group == 0x0C, command == 0x0B {
            // The extension sends them only with its answer to PING DAW (a reading of its code). They would stay for TotalMix FX's meters.
            decide(.dropped, "SET MIX VU METER THRESHOLDS: the local owner sets them on connecting")
            return
        }
        remember(bytes, group: group, command: command)
        if hostHasDevice {
            decide(.toDevice, modeRule)
        } else if transportSwitchesActive, Self.passesToDeviceWithTransport(group, command) {
            decide(.toDevice, modeRule + ", transport switches active")
        } else {
            decide(.dropped, modeRule)
        }
    }

    private func routeHostCC(_ bytes: [UInt8], isTransportLight: Bool) -> RotoRelayDecision {
        if hostHasDevice { return RotoRelayDecision(source: .host, route: .toDevice, bytes: bytes, rule: modeRule) }
        if transportSwitchesActive, isTransportLight {
            return RotoRelayDecision(source: .host, route: .toDevice, bytes: bytes, rule: modeRule + ", transport switches active")
        }
        return RotoRelayDecision(source: .host, route: .dropped, bytes: bytes, rule: modeRule)
    }

    /// The device's mode and whether the host has it, for a log.
    private var modeRule: String {
        switch knobMode {
        case .plugin: return hostHasPluginMode ? "PLUGIN mode" : "PLUGIN mode, which the host doesn't have"
        case .mix: return hostHasMixMode ? "MIX mode, which the host has" : "MIX mode"
        }
    }
}
