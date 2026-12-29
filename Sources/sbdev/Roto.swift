// sbdev roto: talks to a Roto-Control over MIDI, for the tests in docs/ROTO-CONTROL.md section 8.

import Foundation
import RotoControl
import MIDITransport
import TotalMixOSC

let rotoUsage = """
    Usage:
      sbdev roto ports
          Lists the MIDI sources and destinations.
      sbdev roto [--port NAME | --in NAME --out NAME] [--type ableton|bitwig|logic]
                 [--setup full|none] [--tracks N] [--sends N] [--gap MS] [--raw]
          Connects to the Roto-Control, runs the handshake, and prints everything the
          Roto-Control sends, with the time since starting. Then reads commands from the
          keyboard (type `help`).
          --port matches a source and a destination by name (default "Roto"; an exact name, or
          a part that matches only one port). --in and --out name them separately.
          --type is the DAW type claimed in DAW PING RESPONSE (default bitwig).
          --setup full (default) answers CONNECTED with the versions requests, the meter
          thresholds, NUM TRACKS, FIRST TRACK, and a page of TRACK DETAILS, and answers the
          Roto-Control's requests; --setup none sends only the handshake.
          --tracks is the number of tracks claimed (default 16); --sends the number of sends
          (default 16). --gap is the pause after each
          SysEx message sent (default 5 ms, as Ableton's integration waits). --raw also prints
          the bytes of every message in both directions.
    """

let rotoCommandHelp = """
    Commands (knobs, switches, and tracks on the page count from 1):
      knob K VALUE      move knob K: a 14-bit position (0–16383), a fraction with a point
                        (0.5), or a TotalMix FX gain (-6dB, 0dB) through the fader curve
      sweep K [MS]      move knob K from 0 to 16383 in 33 steps over MS (default 2000)
      led K on|off      light switch K, or turn it off
      meter K L [R]     set track K's meters (0–127; R defaults to L)
      show K TEXT       SHOW CONTROL VALUE on knob K's screen
      showsw K TEXT     SHOW CONTROL VALUE on switch K's screen
      name K TEXT       SET TRACK DETAILS for track K of the page, with a new name
      tracks N          send NUM TRACKS N, then FIRST TRACK 0 and that page's TRACK DETAILS
      sends N           send NUM SEND TRACKS N
      thresholds Y R    SET MIX VU METER THRESHOLDS
      refresh           REFRESH MIX MODE
    PLUGIN mode (stand-in plugins and parameters; `plugins` lists them):
      plugins           list the plugins and the selected plugin's parameters
      select P          DAW SELECT PLUGIN P (forced)
      learn N           LEARN PARAM for parameter N of the selected plugin: in learn mode,
                        after touching the control until it shows LEARNING
      ctl K NAME        SET PLUGIN CONTROL DETAILS: name knob K (1–64)
      ctlsw K NAME      the same for switch K
      unmap K           UNMAP CONTROL knob K;  unmapsw K for switch K
    A macro plugin (test R1; from a reading of Melbourne Instruments' Bitwig integration).
    `macro --wait`, the integration's order, worked on the device (docs/ROTO-CONTROL.md,
    test 15); plain `macro` is untested.
      macro [PAGES] --wait
                        replace the plugin list with one macro plugin, "Macro Test", with PAGES
                        macro pages (default 1), and send NUM PLUGINS, FIRST PLUGIN, PLUGIN
                        DETAILS, PLUGIN DETAILS END, and DAW SELECT PLUGIN. LEARN PARAM with
                        the macro flag is then sent only in answer to CONTROL MAPPED, as the
                        integration does (it sends all eight about 100 ms after one CONTROL
                        MAPPED; this tool sends the one asked for). Put the device in PLUGIN
                        mode first. Page 2 has eight other names.
      macro [PAGES]     the same, then LEARN PARAM for macros 1–8 and the eight knob positions
                        at once, unasked. This is this project's own variant: the integration
                        sends no LEARN PARAM on SET PLUGIN MODE.
      macrosend         send the eight LEARN PARAM messages and knob positions again
      macroname N TEXT  SET MAPPED CONTROL NAME: rename macro N (1–8) of the current page
      macropos N VALUE  LEARN PARAM for macro N with a new position (0 to 1), and move its knob
      macro steps       a macro plugin of one page that says it has three, to find out whether the
                        arrow buttons can step presets: each page change counts as a step, and
                        the device is sent back to the middle page. In learn mode, `learn 1`
                        and `learn 2` make a button Previous and Next, which step as well
      macro steps P     the same under the hash of stand-in plugin P (1–4), to see whether buttons
                        learned on that ordinary plugin come along: the first of each pair is
                        Previous, the second Next
      macro learn       four macros and four blank knobs, to find out whether LEARN and a blank knob
                        can be used to assign controls: each press of LEARN is reported and
                        turns assigning on or off, and the knob turned while it is on is named
      macro learn own   the same under a hash of its own instead of Bitwig's macro plugins'
      macro learn on    with assigning on from the start
      macro native      the same page, on which LEARN is left to the device: while it is on, a control
                        is given every 8 s, to find out whether the device says which knob took it.
                        Once it is off, the page is listed under a new hash if a knob was learned, to
                        find out whether all eight knobs come back
      macro buttons     the same page, for the buttons under the knobs: while LEARN is on, a control of two
                        steps is given every 5 s until one is taken. The page keeps its hash, to find
                        out which knobs and buttons are asked for afterward, and what a press sends
      macro buttons new the same page listed under a new hash, to find out whether the button is kept
      color K SCHEME NAME
                        SET PLUGIN CONTROL DETAILS with a color scheme (0–82): name knob K (1–64)
      macro off         back to the stand-in plugins
      hex BYTES         send raw bytes, e.g. hex F0 00 22 03 02 0A 0D F7
      restart           start the handshake again (DAW STARTED)
      quit
    """

struct RotoOptions {
    var inName = "Roto"
    var outName = "Roto"
    var hostType = RotoHostType.bitwig
    var fullSetup = true
    var trackCount = 16
    var sendCount = 16
    var gapMilliseconds = 5
    var raw = false
}

func parseRotoOptions(_ arguments: ArraySlice<String>) -> RotoOptions {
    var options = RotoOptions()
    var rest = arguments
    func value(_ option: String) -> String {
        guard let text = rest.popFirst() else { fail("\(option) needs a value.\n\n\(rotoUsage)") }
        return text
    }
    while let argument = rest.popFirst() {
        switch argument {
        case "--port": let name = value(argument); options.inName = name; options.outName = name
        case "--in": options.inName = value(argument)
        case "--out": options.outName = value(argument)
        case "--type":
            switch value(argument).lowercased() {
            case "ableton", "1": options.hostType = .ableton
            case "bitwig", "2": options.hostType = .bitwig
            case "logic", "3": options.hostType = .logic
            default: fail("--type is ableton, bitwig, or logic.")
            }
        case "--setup":
            switch value(argument) {
            case "full": options.fullSetup = true
            case "none": options.fullSetup = false
            default: fail("--setup is full or none.")
            }
        case "--tracks":
            guard let count = Int(value(argument)), (0...16383).contains(count) else { fail("--tracks needs a number from 0 to 16383.") }
            options.trackCount = count
        case "--sends":
            guard let count = Int(value(argument)), (0...127).contains(count) else { fail("--sends needs a number from 0 to 127.") }
            options.sendCount = count
        case "--gap":
            guard let gap = Int(value(argument)), gap >= 0 else { fail("--gap needs a number of milliseconds.") }
            options.gapMilliseconds = gap
        case "--raw": options.raw = true
        case "-h", "--help": print(rotoUsage); exit(0)
        default: fail("Unknown option \(argument).\n\n\(rotoUsage)")
        }
    }
    return options
}

func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
}

func describe(_ message: RotoIncoming) -> String {
    switch message {
    case .pingDAW: return "PING DAW"
    case .connected: return "ROTO-DAW CONNECTED"
    case .setFirstTrack(let first): return "SET FIRST TRACK \(first)"
    case .selectTrack(let index): return "ROTO SELECT TRACK \(index)"
    case .requestTransportStatus: return "REQUEST TRANSPORT STATUS"
    case .firmwareVersion(let major, let minor, let patch, let commit): return "ROTO FW VERSION \(major).\(minor).\(patch) (\(commit))"
    case .sysExAPIVersion(let major, let minor): return "ROTO SYSEX API VERSION \(major).\(minor)"
    case .pageLeft: return "ROTO PAGE LEFT"
    case .pageRight: return "ROTO PAGE RIGHT"
    case .pluginMode: return "SET PLUGIN MODE"
    case .setFirstPlugin(let first): return "SET FIRST PLUGIN \(first)"
    case .selectPlugin(let index): return "ROTO SELECT PLUGIN \(index + 1) of the page"
    case .learnMode(let on): return "SET DEVICE LEARN \(on ? "on" : "off")"
    case .controlMapped(let mapping):
        return "CONTROL MAPPED \(mapping.kind) \(mapping.control + 1) → parameter \(mapping.parameterIndex) [hash \(hex(mapping.parameterHash.bytes))]\(mapping.isMacro ? " (macro)" : "")"
    case .pluginEnabled(let index, let enabled): return "SET PLUGIN ENABLED \(index + 1) \(enabled ? "on" : "off")"
    case .pluginsLocked(let locked): return "SET PLUGINS LOCK \(locked ? "on" : "off")"
    case .macroPage(let page): return "MACRO PLUGIN PAGE INDEX \(page)"
    case .controlLearned(let kind, let control): return "CONTROL LEARNED \(kind) \(control + 1)"
    case .toggleRemotePage: return "TOGGLE REMOTE PAGE"
    case .allTracksMode(let mode):
        return "SET MIX ALL TRACKS MODE: \(mode.trackSet) tracks, knobs \(mode.knobMode), switches \(mode.switchMode), send index \(mode.sendIndex)"
    case .singleTrackMode(let page):
        let asMultiple = RotoOutgoing.sendNamesStart(forControlPage: page, numbering: .multiplesOf8)
        let asNumber = RotoOutgoing.sendNamesStart(forControlPage: page, numbering: .pageNumbers)
        return "SET MIX TRACK MODE, page value \(page) (sends from \(asMultiple) if multiples of 8, from \(asNumber) if page numbers)"
    case .trackSet(let set): return "SET ALL TRACKS MODE: \(set) tracks"
    case .toggleTrackGrouping(let index): return "TOGGLE TRACK GROUPING \(index)"
    case .requestSendNames(let index): return "REQUEST SEND TRACK NAMES \(index)"
    case .other(let group, let command, let data):
        return String(format: "unknown %02X %02X", group, command) + (data.isEmpty ? "" : " data " + hex(data))
    }
}

func describe(_ event: RotoControlEvent) -> String {
    switch event {
    case .knob(let index, let position):
        let gain = gainText(FaderCurve.gainDB(position: RotoFeedback.fraction(position)))
        return "knob \(index + 1) = \(position)  (\(String(format: "%.4f", RotoFeedback.fraction(position))); as a TotalMix FX fader \(gain))"
    case .touch(let index, let touched): return "knob \(index + 1) \(touched ? "touched" : "released")"
    case .switch(let index, let value): return "switch \(index + 1) = \(value)"
    case .transport(let index, let pressed): return "transport switch \(index + 1) \(pressed ? "pressed" : "released")"
    case .levelToZeroDB(let index): return "level to 0 dB (CC 64), knob \(index + 1)"
    case .otherCC(let channel, let controller, let value): return "CC \(controller) = \(value) on channel \(channel + 1)"
    }
}

func describe(_ message: RotoOutgoing) -> String {
    switch message {
    case .dawStarted: return "DAW STARTED"
    case .pingResponse(let type): return "DAW PING RESPONSE (\(type))"
    case .trackCount(let count): return "NUM TRACKS \(count)"
    case .firstTrack(let first): return "FIRST TRACK \(first)"
    case .trackDetails(let details, let immediate):
        return "\(immediate ? "SET TRACK DETAILS" : "TRACK DETAILS") \(details.index) \"\(details.name)\" scheme \(details.colorScheme)"
    case .trackDetailsEnd: return "TRACK DETAILS END"
    case .resetTrackDetails(let index): return "RESET TRACK DETAILS \(index)"
    case .trackColor(let index, let color): return "SET TRACK COLOUR \(index) \(color.red)/\(color.green)/\(color.blue)"
    case .transportStatus: return "TRANSPORT STATUS"
    case .requestFirmwareVersion: return "REQUEST ROTO FW VERSION"
    case .requestSysExAPIVersion: return "REQUEST ROTO SYSEX API VERSION"
    case .currentTrackName(let name): return "SET CURRENT TRACK NAME \"\(name)\""
    case .currentTrackColor: return "SET CURRENT TRACK COLOUR"
    case .showValue(let kind, let control, let text): return "SHOW CONTROL VALUE \(kind) \(control + 1) \"\(text)\""
    case .sendCount(let count): return "NUM SEND TRACKS \(count)"
    case .selectTrack(let details): return "DAW SELECT TRACK \(details.index)"
    case .sendNames(let start, _): return "SEND TRACK NAMES from \(start)"
    case .refreshMixMode: return "REFRESH MIX MODE"
    case .selectFocusTrack(let index, _): return "DAW SELECT FOCUS TRACK \(index)"
    case .meterThresholds(let yellow, let red): return "SET MIX VU METER THRESHOLDS \(yellow) \(red)"
    case .pluginCount(let count): return "NUM PLUGINS \(count)"
    case .firstPlugin(let first): return "FIRST PLUGIN \(first)"
    case .pluginDetails(let details):
        return "PLUGIN DETAILS \(details.index) \"\(details.name)\"" + (details.type == .macro ? ", macro, \(details.macroPages) pages" : "")
    case .pluginDetailsEnd: return "PLUGIN DETAILS END"
    case .dawSelectPlugin(let index, let page, let force): return "DAW SELECT PLUGIN \(index), macro page \(page)\(force ? " (forced)" : "")"
    case .learnParameter(let details):
        var text = "LEARN PARAM \(details.index) \"\(details.name)\" at \(details.position)"
        if details.isMacro { text += ", macro" }
        if details.centerIndent { text += ", center detent" }
        if details.steps > 0 { text += ", \(details.steps) steps" }
        return text
    case .unmapControl(let kind, let control): return "UNMAP CONTROL \(kind) \(control + 1)"
    case .mappedControlName(let index, _, let name): return "SET MAPPED CONTROL NAME \(index) \"\(name)\""
    case .controlDetails(let kind, let control, let name, _): return "SET PLUGIN CONTROL DETAILS \(kind) \(control + 1) \"\(name)\""
    case .resetControlDetails(let kind, let control): return "RESET PLUGIN CONTROL DETAILS \(kind) \(control + 1)"
    case .meterStates(let states): return "meter states \(states.map { $0 ? "1" : "0" }.joined())"
    }
}

/// One connection to the Roto-Control: the handshake, what is printed, and what is sent.
final class RotoSession: @unchecked Sendable {
    private let options: RotoOptions
    private let lock = NSLock()
    private let start = Date()
    private var handshake: RotoHandshake
    private var decoder = RotoInputDecoder()
    private var connection: MIDIConnection?
    private var firstTrack = 0
    private var selectedTrack = 0
    private var trackCount: Int
    private var knobCommandTimes: [Int: Date] = [:]
    private var sendCount: Int
    private var inPluginMode = false
    private var plugins = testPlugins
    private var firstPlugin = 0
    private var selectedPlugin = 0
    /// The plugin and parameter of the last `learn` command, until CONTROL LEARNED.
    private var pendingLearn: (plugin: Int, parameter: Int)?
    /// The parameter each control of the current plugin page is mapped to, by kind and control.
    private var mappings: [String: Int] = [:]
    /// The macro plugin of the `macro` command, while it replaces the stand-in plugins.
    private var macro: MacroTest?
    /// The presses of LEARN counted, and the way now being tried to end the device's learn mode.
    private var learnEnder = 0, learnStep: Int?

    init(options: RotoOptions) {
        self.options = options
        handshake = RotoHandshake(hostType: options.hostType)
        trackCount = options.trackCount
        sendCount = options.sendCount
    }

    func connect() {
        // Held until the handshake has started, so that input arriving meanwhile waits.
        lock.lock()
        defer { lock.unlock() }
        do {
            connection = try MIDIConnection(clientName: "sbdev", sourceName: options.inName, destinationName: options.outName) { [weak self] bytes in
                self?.received(bytes)
            }
        } catch {
            fail("\(error)")
        }
        log("Listening to \"\(connection!.source.name)\", sending to \"\(connection!.destination.name)\". Claiming \(options.hostType). Type `help` for commands.")
        send(handshake.start())
    }

    // MARK: Output

    /// Prints a line with the time since starting (or since `at`). Called with the lock held.
    private func log(_ text: String, at time: Date = Date()) {
        print(String(format: "%9.3f  ", time.timeIntervalSince(start)) + text)
        flushOutput()
    }

    /// Sends messages, printing each, and pauses after each SysEx. Called with the lock held.
    private func send(_ messages: [RotoOutgoing]) {
        for message in messages {
            sendBytes(message.bytes, label: describe(message))
        }
    }

    private func sendBytes(_ bytes: [UInt8], label: String) {
        log("→ " + label + (options.raw ? "   [\(hex(bytes))]" : ""))
        guard let connection else { log("   not sent: no connection"); return }
        do {
            try connection.send(bytes)
        } catch {
            log("   could not send: \(error)")
        }
        if bytes.first == 0xF0, options.gapMilliseconds > 0 {
            Thread.sleep(forTimeInterval: Double(options.gapMilliseconds) / 1000)
        }
    }

    // MARK: Input

    private func received(_ bytes: [UInt8]) {
        // Taken before waiting for the lock, which a reply's pauses may hold for tens of ms.
        let arrived = Date()
        lock.lock()
        defer { lock.unlock() }
        if options.raw { log("   [\(hex(bytes))]", at: arrived) }
        for input in decoder.feed(bytes) {
            switch input {
            case .message(let message):
                log("← " + describe(message), at: arrived)
                react(to: message)
            case .control(let event):
                var line = "← " + describe(event)
                if inPluginMode, let note = pluginNote(for: event) { line += "   [\(note)]" }
                if case .knob(let index, _) = event, let sent = knobCommandTimes[index] {
                    let elapsed = arrived.timeIntervalSince(sent)
                    if elapsed < 2 { line += String(format: "   [%.0f ms after a knob command]", elapsed * 1000) }
                }
                log(line, at: arrived)
                if inPluginMode, case .knob(let index, _) = event { turnedWhileAssigning(index) }
            }
        }
    }

    private func react(to message: RotoIncoming) {
        let (reply, justConnected) = handshake.handle(message)
        send(reply)
        if justConnected {
            log("   handshake complete")
            if options.fullSetup {
                send([.requestFirmwareVersion, .requestSysExAPIVersion, .meterThresholds(yellow: 87, red: 113)])
                sendPage()
            }
            return
        }
        guard options.fullSetup, handshake.isConnected else { return }
        switch message {
        case .setFirstTrack(let first):
            firstTrack = first
            sendPage(countFirst: false)
        case .requestTransportStatus:
            send([.transportStatus(RotoTransportStatus())])
        case .allTracksMode(let mode):
            // Test 2: on returning to all-tracks mode the track screens are blank until the page is sent.
            send([.sendCount(sendCount), sendNames(from: RotoOutgoing.sendNamesStart(forSendIndex: mode.sendIndex))])
            sendPage(countFirst: true)
        case .selectTrack(let index):
            selectedTrack = index
        case .requestSendNames(let index):
            send([sendNames(from: RotoOutgoing.sendNamesStart(forSendIndex: index))])
        case .singleTrackMode(let page):
            // Test 2: the Roto-Control numbers these pages 0, 1, 2.
            // Test 2: the send labels are drawn on DAW SELECT TRACK, not on SEND TRACK NAMES alone.
            send([.sendCount(sendCount), sendNames(from: RotoOutgoing.sendNamesStart(forControlPage: page, numbering: .pageNumbers)),
                  .selectTrack(trackDetails(selectedTrack))])
        default:
            break
        }
        reactInPluginMode(to: message)
    }

    // MARK: PLUGIN mode

    private func key(_ kind: RotoControlKind, _ control: Int) -> String { "\(kind) \(control)" }

    private func reactInPluginMode(to message: RotoIncoming) {
        if macro != nil {
            reactInMacroMode(to: message)
            return
        }
        switch message {
        case .pluginMode:
            inPluginMode = true
            mappings.removeAll()
            pendingLearn = nil
            sendPluginPage(countFirst: true)
            send([.dawSelectPlugin(index: selectedPlugin, macroPage: 0, force: false)])
        case .allTracksMode, .singleTrackMode, .trackSet:
            inPluginMode = false
        case .setFirstPlugin(let first) where first < plugins.count:
            firstPlugin = first
            sendPluginPage(countFirst: false)
        case .selectPlugin(let index) where firstPlugin + index < plugins.count:
            selectedPlugin = firstPlugin + index
            mappings.removeAll()
            pendingLearn = nil
            log("   selected \"\(plugins[selectedPlugin].name)\"")
        case .controlMapped(let mapping):
            let plugin = plugins[selectedPlugin]
            guard let index = plugin.parameters.indices.first(where: { plugin.parameterHash($0) == mapping.parameterHash }) else {
                log("   no parameter of \"\(plugin.name)\" has that hash"); return
            }
            mappings[key(mapping.kind, mapping.control)] = index
            send([.learnParameter(plugin.parameterDetails(index))])
        case .controlLearned(let kind, let control):
            if let pending = pendingLearn, pending.plugin == selectedPlugin,
               plugins[selectedPlugin].parameters.indices.contains(pending.parameter) {
                mappings[key(kind, control)] = pending.parameter
                log("   \(kind) \(control + 1) now controls \"\(plugins[selectedPlugin].parameters[pending.parameter].name)\"")
            }
            pendingLearn = nil
        case .learnMode(let on):
            if on { log("   learn mode: touch the control until it shows LEARNING, then type `learn N`") } else { pendingLearn = nil }
        default:
            break
        }
    }

    // MARK: The macro plugin (test R1)

    /// What the `macro` command's plugin does with a message from the Roto-Control. Every step
    /// here follows a reading of Bitwig's integration, or is a guess where the comment says so.
    /// One step is neither: LEARN PARAM sent unasked (plain `macro`) is this project's own
    /// variant. The integration sends none on SET PLUGIN MODE, only after CONTROL MAPPED (all
    /// eight, about 100 ms later) or when a macro's name, existence, steps, or origin changes, so
    /// `macro --wait` is its order.
    private func reactInMacroMode(to message: RotoIncoming) {
        guard var test = macro else { return }
        switch message {
        case .pluginMode:
            inPluginMode = true
            sendMacroPlugin()
        case .allTracksMode, .singleTrackMode, .trackSet:
            inPluginMode = false
        case .setFirstPlugin(let first):
            // A guess: one plugin has one page, so the list is sent again only for page 0.
            if first == 0 { sendMacroPlugin() }
        case .selectPlugin(let index):
            guard index == 0 else { log("   only plugin 1 exists"); break }
            // A guess: the device selected the plugin itself, so only the parameters are sent.
            if !test.wait { sendMacroParameters() }
        case .learnMode(let on) where test.isNative:
            learnEnder += 1
            log("   LEARN \(on ? "ON: turn a knob" : "OFF")")
            if on { giveControl(learnEnder); break }
            guard !test.learned.isEmpty, !test.isForButtons else { break }
            for (knob, name) in test.learned { (test.names[0][knob], test.positions[0][knob]) = (name, 8192) }
            test.learned = [:]
            test.nativeRound += 1
            macro = test
            log("   a NEW HASH for the page")
            sendMacroPlugin()
        case .controlLearned(let kind, let control) where test.isNative:
            let name = test.givenCount > 0 ? test.givenNames[(test.givenCount - 1) % test.givenNames.count] : "nothing given"
            // One control for each time LEARN is on.
            if test.isForButtons { learnEnder += 1 }
            if kind == .knob, (0..<8).contains(control) { test.learned[control] = name }
            macro = test
            log("   LEARNED: \(kind) \(control + 1) took \"\(name)\"")
        case .controlMapped(let mapping) where test.isNative && mapping.parameterIndex >= MacroTest.firstGiven:
            let number = mapping.parameterIndex - MacroTest.firstGiven
            guard test.givenNames.indices.contains(number) else { break }
            log("   \(mapping.kind) \(mapping.control + 1) KEPT \"\(test.givenNames[number])\"")
            send([.learnParameter(test.given(number))])
        case .learnMode(let on) where test.isAssigning != nil:
            // In the device's own learn mode a turned knob sends nothing, so it is brought out of it again;
            // the "off" that follows is then not a press.
            if on {
                learnEnder += 1
                endLearnMode(learnEnder, step: 0)
            } else if let step = learnStep {
                log("   learn mode ENDED by: \(Self.learnEnders[step].name)")
                learnStep = nil
                break
            }
            guard let was = test.isAssigning else { break }
            test.isAssigning = !was
            test.chosenKnob = nil
            macro = test
            log("   LEARN PRESSED: assigning \(was ? "off" : "on")")
            send([.currentTrackName(was ? "Glass" : "Assign Knobs")])
        case .controlMapped(let mapping) where test.preset != nil && MacroTest.stepIndexes.contains(mapping.parameterIndex):
            test.stepButtons[mapping.control] = mapping.parameterIndex
            macro = test
            send([.learnParameter(test.stepParameter(mapping.parameterIndex))])
        case .controlMapped(let mapping) where test.preset != nil && mapping.control < 8 && mapping.kind == .knob:
            // Under a hash the device had not seen, it numbered the knobs of page 2 from 9 to 16; the
            // answer carries the index and hash it asked for.
            var details = test.parameter(mapping.control + 1)
            details.index = mapping.parameterIndex
            details.hash = mapping.parameterHash
            send([.learnParameter(details)])
        case .controlMapped(let mapping) where test.preset != nil && mapping.kind == .switch:
            // A button learned on the ordinary plugin of the same hash: the even ones step back.
            let step = MacroTest.stepIndexes.lowerBound + mapping.control % 2
            test.stepButtons[mapping.control] = step
            macro = test
            var details = test.stepParameter(step)
            details.index = mapping.parameterIndex
            details.hash = mapping.parameterHash
            send([.learnParameter(details)])
        case .controlLearned(.switch, let control):
            guard let index = pendingLearn?.parameter else { break }
            test.stepButtons[control] = index
            macro = test
            pendingLearn = nil
        case .controlMapped(let mapping):
            // The device asks for a mapped control's details; a macro is found by its index (1–8),
            // as Bitwig's integration finds it. (The integration then sends all eight LEARN PARAMs;
            // here only the one asked for is sent.)
            guard (1...8).contains(mapping.parameterIndex) else {
                log("   not a macro index (1–8); no answer sent"); break
            }
            if !mapping.isMacro { log("   the macro flag is off; answering as for a macro all the same") }
            if mapping.parameterHash != RotoHash.macroParameter(mapping.parameterIndex) {
                log("   the hash is not that of \"Macro \(mapping.parameterIndex)\"")
            }
            send([.learnParameter(test.parameter(mapping.parameterIndex))])
        case .macroPage(let page) where test.preset != nil:
            // An arrow moved off the middle page: a step to the next or previous preset. The device is
            // sent back to the middle, so that there is always a page on both sides.
            guard page != 1, let preset = test.preset else { break }
            test.preset = max(1, preset + (page > 1 ? 1 : -1))
            macro = test
            log("   STEP \(page > 1 ? "next" : "previous"): preset \(test.preset ?? 0)")
            send([.dawSelectPlugin(index: 0, macroPage: 1, force: true), .currentTrackName("Preset \(test.preset ?? 0)")])
        case .macroPage(let page):
            test.page = page
            macro = test
            log("   macro page \(page + 1) of \(test.pages)" + (page >= test.names.count ? " (past the last page; showing the last)" : ""))
            // A guess: Bitwig's integration changes its own page and then sends whatever changed
            // (names and positions). Here the whole page is sent again, unless waiting.
            if !test.wait { sendMacroParameters() }
        default:
            break
        }
    }

    /// Gives the device in learn mode the next control every 8 s (5 s for a button), until LEARN is pressed again. Called
    /// with the lock held.
    private func giveControl(_ press: Int) {
        DispatchQueue.global().asyncAfter(deadline: .now() + (macro?.isForButtons == true ? 5 : 8)) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            guard press == self.learnEnder, var test = self.macro, test.isNative else { return }
            let number = test.givenCount % test.givenNames.count, details = test.given(number)
            test.givenCount += 1
            self.macro = test
            self.log("   GIVING \"\(details.name)\"\(details.isMacro ? ", with the macro flag" : "")")
            self.send([.learnParameter(details)])
            self.giveControl(press)
        }
    }

    /// What might bring the device out of its learn mode, tried in this order.
    private static let learnEnders: [(name: String, messages: (MacroTest) -> [RotoOutgoing])] = [
        ("DAW SELECT PLUGIN, forced", { [.dawSelectPlugin(index: 0, macroPage: $0.pageIndex, force: true)] }),
        ("the plugin list", { [.pluginCount(1), .firstPlugin(0), .pluginDetails($0.details), .pluginDetailsEnd,
                               .dawSelectPlugin(index: 0, macroPage: $0.pageIndex, force: true)] }),
        ("an empty plugin list, then the list", { [.pluginCount(0), .firstPlugin(0), .pluginDetailsEnd,
                                                   .pluginCount(1), .firstPlugin(0), .pluginDetails($0.details), .pluginDetailsEnd,
                                                   .dawSelectPlugin(index: 0, macroPage: $0.pageIndex, force: true)] }),
    ]

    /// Tries one way after another, 0.7 s apart, until the device says that learn mode is off.
    private func endLearnMode(_ press: Int, step: Int) {
        guard let test = macro, press == learnEnder, step == 0 || learnStep != nil else { return }
        guard Self.learnEnders.indices.contains(step) else {
            learnStep = nil
            return log("   nothing ended learn mode")
        }
        learnStep = step
        send(Self.learnEnders[step].messages(test))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.endLearnMode(press, step: step + 1)
            self.lock.unlock()
        }
    }

    /// Notes the knob turned while `macro learn` assigns.
    private func turnedWhileAssigning(_ knob: Int) {
        guard var test = macro, test.isAssigning == true, test.chosenKnob != knob else { return }
        test.chosenKnob = knob
        macro = test
        log("   KNOB CHOSEN: \(knob + 1)")
        send([.currentTrackName("Knob \(knob + 1): move")])
    }

    /// Steps 1–3 of the macro sequence: NUM PLUGINS, FIRST PLUGIN, PLUGIN DETAILS, PLUGIN DETAILS
    /// END, and DAW SELECT PLUGIN; then, unless waiting, the parameters (unasked: this project's
    /// own variant, since Bitwig's integration stops after DAW SELECT PLUGIN). The integration sets
    /// DAW SELECT PLUGIN's force byte only while its plugin lock is on, so it is off here.
    private func sendMacroPlugin() {
        guard let test = macro else { return }
        send([.pluginCount(1), .firstPlugin(0), .pluginDetails(test.details), .pluginDetailsEnd,
              .dawSelectPlugin(index: 0, macroPage: test.pageIndex, force: false)])
        if let preset = test.preset { send([.currentTrackName("Preset \(preset)")]) }
        if let assigning = test.isAssigning { send([.currentTrackName(assigning ? "Assign Knobs" : "Glass")]) }
        if !test.wait { sendMacroParameters() }
    }

    /// Steps 4 and 5: LEARN PARAM with the macro flag for macros 1–8, then the eight knob positions.
    private func sendMacroParameters() {
        guard let test = macro else { return }
        send((1...8).map { .learnParameter(test.parameter($0)) })
        for knob in 0..<8 { sendMacroKnob(knob, position: test.positions[test.pageIndex][knob]) }
    }

    private func sendMacroKnob(_ knob: Int, position: Int) {
        knobCommandTimes[knob] = Date()
        sendBytes(RotoFeedback.knob(knob, position: position), label: "knob \(knob + 1) to \(position)")
    }

    /// NUM PLUGINS (optionally), FIRST PLUGIN, and PLUGIN DETAILS for the plugins of the current page.
    private func sendPluginPage(countFirst: Bool) {
        var messages: [RotoOutgoing] = countFirst ? [.pluginCount(plugins.count)] : []
        messages.append(.firstPlugin(firstPlugin))
        for index in firstPlugin..<max(firstPlugin, min(firstPlugin + 8, plugins.count)) {
            messages.append(.pluginDetails(plugins[index].details(index: index)))
        }
        messages.append(.pluginDetailsEnd)
        send(messages)
    }

    /// The parameter a knob or switch event changed, updating its position. Called with the lock held.
    private func pluginNote(for event: RotoControlEvent) -> String? {
        if var test = macro {
            if case .switch(let control, let value) = event, let preset = test.preset {
                guard let index = test.stepButtons[control] else { return "not learned" }
                test.preset = max(1, preset + (index == MacroTest.stepIndexes.lowerBound ? -1 : 1))
                macro = test
                send([.currentTrackName("Preset \(test.preset ?? 0)")])
                return "STEP by button, value \(value): preset \(test.preset ?? 0)"
            }
            if case .switch(let control, let value) = event, test.isForButtons { return "button \(control + 1) sent \(value)" }
            // An inference from Bitwig's integration: knob K is macro K of the current page.
            guard case .knob(let control, let position) = event else { return nil }
            test.positions[test.pageIndex][control] = position
            macro = test
            return "\(MacroTest.pluginName) › \(test.names[test.pageIndex][control]) (macro \(control + 1), page \(test.pageIndex + 1))"
        }
        switch event {
        case .knob(let control, let position):
            guard let index = mappings[key(.knob, control)],
                  plugins[selectedPlugin].parameters.indices.contains(index) else { return "not mapped" }
            plugins[selectedPlugin].parameters[index].position = position
            return "\(plugins[selectedPlugin].name) › \(plugins[selectedPlugin].parameters[index].name)"
        case .switch(let control, let value):
            guard let index = mappings[key(.switch, control)],
                  plugins[selectedPlugin].parameters.indices.contains(index) else { return "not mapped" }
            plugins[selectedPlugin].parameters[index].position = Int(value) * RotoSysEx.maximum14Bit / 127
            let parameter = plugins[selectedPlugin].parameters[index]
            var note = "\(plugins[selectedPlugin].name) › \(parameter.name)"
            if parameter.steps >= 2 {
                // Test 2 observed 42, 84, 127, and 0 for four steps; showing them as steps is untested on the device.
                let step = RotoParameterDetails.step(forSwitchValue: value, steps: parameter.steps)
                let names = parameter.stepNames
                note += ", step \(step + 1) of \(parameter.steps)" + (step < names.count ? " (\(names[step]))" : "")
            }
            return note
        default:
            return nil
        }
    }

    private func sendNames(from start: Int) -> RotoOutgoing {
        .sendNames(start: start, names: (start..<max(start, min(start + 8, sendCount))).map { "Send \($0 + 1)" })
    }

    /// NUM TRACKS (optionally), FIRST TRACK, and TRACK DETAILS for the tracks of the current page.
    private func sendPage(countFirst: Bool = true) {
        var messages: [RotoOutgoing] = countFirst ? [.trackCount(trackCount)] : []
        messages.append(.firstTrack(firstTrack))
        for index in firstTrack..<max(firstTrack, min(firstTrack + 8, trackCount)) {
            messages.append(.trackDetails(trackDetails(index), immediate: false))
        }
        messages.append(.trackDetailsEnd)
        send(messages)
    }

    private func trackDetails(_ index: Int, name: String? = nil) -> RotoTrackDetails {
        RotoTrackDetails(index: index, name: name ?? "Track \(index + 1)", colorScheme: UInt8((index * 11) % 83))
    }

    // MARK: Commands

    /// Runs one command typed at the keyboard. Returns false for `quit`.
    func run(_ line: String) -> Bool {
        let words = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let command = words.first?.lowercased() else { return true }
        func index(_ position: Int) -> Int? {
            guard words.count > position, let number = Int(words[position]), (1...8).contains(number) else { return nil }
            return number - 1
        }
        func rest(from position: Int) -> String { words.dropFirst(position).joined(separator: " ") }

        lock.lock()
        defer { lock.unlock() }
        switch command {
        case "help", "?":
            print(rotoCommandHelp)
        case "quit", "exit", "q":
            return false
        case "knob":
            guard let knob = index(1), words.count > 2, let position = knobPosition(words[2]) else {
                log("knob K VALUE: K from 1 to 8; VALUE 0–16383, a fraction such as 0.5, or a gain such as -6dB"); break
            }
            knobCommandTimes[knob] = Date()
            sendBytes(RotoFeedback.knob(knob, position: position), label: "knob \(knob + 1) to \(position)")
        case "sweep":
            guard let knob = index(1) else { log("sweep K [MS]: K from 1 to 8"); break }
            let duration = words.count > 2 ? (Double(words[2]) ?? 2000) / 1000 : 2
            for step in 0...32 {
                let position = min(step * 512, RotoSysEx.maximum14Bit)
                knobCommandTimes[knob] = Date()
                sendBytes(RotoFeedback.knob(knob, position: position), label: "knob \(knob + 1) to \(position)")
                if step < 32 {
                    lock.unlock()
                    Thread.sleep(forTimeInterval: duration / 32)
                    lock.lock()
                }
            }
        case "led":
            guard let control = index(1), words.count > 2, ["on", "off"].contains(words[2].lowercased()) else {
                log("led K on|off: K from 1 to 8"); break
            }
            let on = words[2].lowercased() == "on"
            sendBytes(RotoFeedback.switchLight(control, on: on), label: "switch \(control + 1) light \(on ? "on" : "off")")
        case "meter":
            guard let track = index(1), words.count > 2, let left = UInt8(words[2]) else { log("meter K L [R]: K from 1 to 8, L and R from 0 to 127"); break }
            let right = words.count > 3 ? UInt8(words[3]) ?? left : left
            sendBytes(RotoFeedback.meter(track, left: left, right: right), label: "meter \(track + 1) \(left)/\(right)")
        case "show", "showsw":
            guard let control = index(1) else { log("\(command) K TEXT: K from 1 to 8"); break }
            send([.showValue(command == "show" ? .knob : .switch, control: control, text: rest(from: 2))])
        case "name":
            guard let track = index(1) else { log("name K TEXT: K from 1 to 8"); break }
            send([.trackDetails(trackDetails(firstTrack + track, name: rest(from: 2)), immediate: true)])
        case "tracks":
            guard words.count > 1, let count = Int(words[1]), (0...16383).contains(count) else { log("tracks N"); break }
            trackCount = count
            firstTrack = 0
            sendPage()
        case "sends":
            guard words.count > 1, let count = Int(words[1]), (0...127).contains(count) else { log("sends N: 0 to 127"); break }
            sendCount = count
            send([.sendCount(count)])
        case "thresholds":
            guard words.count > 2, let yellow = UInt8(words[1]), let red = UInt8(words[2]) else { log("thresholds Y R"); break }
            send([.meterThresholds(yellow: yellow, red: red)])
        case "refresh":
            send([.refreshMixMode])
        case "macro":
            if words.count > 1, words[1].lowercased() == "off" {
                macro = nil
                mappings.removeAll()
                pendingLearn = nil
                firstPlugin = 0
                selectedPlugin = 0
                log("back to the stand-in plugins")
                if inPluginMode {
                    sendPluginPage(countFirst: true)
                    send([.dawSelectPlugin(index: selectedPlugin, macroPage: 0, force: false)])
                }
                break
            }
            if (2...3).contains(words.count), words[1].lowercased() == "steps" {
                var test = MacroTest.steps
                if words.count == 3 {
                    guard let number = index(2), testPlugins.indices.contains(number) else { log("macro steps [P]: P from 1 to \(testPlugins.count)"); break }
                    test.stepsHash = testPlugins[number].hash
                }
                macro = test
                mappings.removeAll()
                pendingLearn = nil
                sendMacroPlugin()
                break
            }
            if words.count == 2, words[1].lowercased() == "native" {
                macro = .native
                mappings.removeAll()
                pendingLearn = nil
                sendMacroPlugin()
                break
            }
            if (2...3).contains(words.count), words[1].lowercased() == "buttons" {
                if words.count == 3 {
                    guard words[2].lowercased() == "new", macro?.isForButtons == true else { log("macro buttons new: after `macro buttons`"); break }
                    macro?.nativeRound += 1
                } else {
                    macro = .buttons
                    mappings.removeAll()
                    pendingLearn = nil
                }
                sendMacroPlugin()
                break
            }
            if words.count > 1, words[1].lowercased() == "learn" {
                macro = .learn(ownHash: words.contains("own"))
                if words.contains("on") { macro?.isAssigning = true }
                mappings.removeAll()
                pendingLearn = nil
                sendMacroPlugin()
                break
            }
            let arguments = words.dropFirst().filter { $0 != "--wait" }
            let wait = words.contains("--wait")
            var pages = 1
            if let text = arguments.first {
                guard arguments.count == 1, let count = Int(text), (1...127).contains(count) else {
                    log("macro [PAGES] [--wait]: PAGES from 1 to 127; or macro off"); break
                }
                pages = count
            }
            macro = MacroTest(pages: pages, wait: wait)
            mappings.removeAll()
            pendingLearn = nil
            if !inPluginMode { log("the device has not reported PLUGIN mode; sending all the same") }
            sendMacroPlugin()
        case "macrosend":
            guard macro != nil else { log("macrosend: type `macro` first"); break }
            sendMacroParameters()
        case "macroname":
            guard var test = macro else { log("macroname: type `macro` first"); break }
            guard let knob = index(1), words.count > 2 else { log("macroname N TEXT: N from 1 to 8"); break }
            test.names[test.pageIndex][knob] = rest(from: 2)
            macro = test
            send([.mappedControlName(parameterIndex: knob + 1, hash: .macroParameter(knob + 1), name: rest(from: 2))])
        case "macropos":
            guard var test = macro else { log("macropos: type `macro` first"); break }
            guard let knob = index(1), words.count > 2, let fraction = Double(words[2]), (0...1).contains(fraction) else {
                log("macropos N VALUE: N from 1 to 8, VALUE from 0 to 1"); break
            }
            let position = RotoFeedback.position(fraction)
            test.positions[test.pageIndex][knob] = position
            macro = test
            send([.learnParameter(test.parameter(knob + 1))])
            sendMacroKnob(knob, position: position)
        case "plugins":
            if let test = macro {
                print("  1. \(MacroTest.pluginName)   (macro plugin, \(test.pages) pages, on page \(test.pageIndex + 1)\(test.wait ? ", waiting for CONTROL MAPPED" : ""))")
                for knob in 0..<8 {
                    print("       \(knob + 1). \(test.names[test.pageIndex][knob]) at \(test.positions[test.pageIndex][knob])")
                }
                break
            }
            for (number, plugin) in plugins.enumerated() {
                print("  \(number + 1). \(plugin.name)\(number == selectedPlugin ? "   (selected)" : "")")
            }
            for (number, parameter) in plugins[selectedPlugin].parameters.enumerated() {
                var text = "       \(number + 1). \(parameter.name) at \(parameter.position)"
                if parameter.centerIndent { text += ", center detent" }
                if parameter.steps > 0 { text += ", \(parameter.steps) steps" }
                print(text)
            }
        case "select":
            if let test = macro {
                send([.dawSelectPlugin(index: 0, macroPage: test.pageIndex, force: true)])
                break
            }
            guard words.count > 1, let number = Int(words[1]), (1...plugins.count).contains(number) else { log("select P: P from 1 to \(plugins.count)"); break }
            selectedPlugin = number - 1
            mappings.removeAll()
            pendingLearn = nil
            send([.dawSelectPlugin(index: selectedPlugin, macroPage: 0, force: true)])
        case "learn":
            if let test = macro, test.preset != nil, words.count > 1, let number = Int(words[1]), (1...2).contains(number) {
                let index = MacroTest.stepIndexes.lowerBound + number - 1
                pendingLearn = (plugin: 0, parameter: index)
                send([.learnParameter(test.stepParameter(index))])
                break
            }
            guard macro == nil else { log("learn: not with the macro plugin; use macrosend or macropos"); break }
            let parameters = plugins[selectedPlugin].parameters
            guard words.count > 1, let number = Int(words[1]), (1...parameters.count).contains(number) else {
                log("learn N: N from 1 to \(parameters.count) (`plugins` lists them)"); break
            }
            pendingLearn = (plugin: selectedPlugin, parameter: number - 1)
            send([.learnParameter(plugins[selectedPlugin].parameterDetails(number - 1))])
        case "ctl", "ctlsw":
            guard words.count > 2, let number = Int(words[1]), (1...64).contains(number) else { log("\(command) K NAME: K from 1 to 64"); break }
            send([.controlDetails(command == "ctl" ? .knob : .switch, control: number - 1, name: rest(from: 2), colorScheme: 21)])
        case "color":
            guard words.count > 3, let number = Int(words[1]), (1...64).contains(number), let scheme = UInt8(words[2]), scheme <= 82 else {
                log("color K SCHEME NAME: K from 1 to 64, SCHEME from 0 to 82"); break
            }
            send([.controlDetails(.knob, control: number - 1, name: rest(from: 3), colorScheme: scheme)])
        case "unmap", "unmapsw":
            guard let control = index(1) else { log("\(command) K: K from 1 to 8"); break }
            let kind: RotoControlKind = command == "unmap" ? .knob : .switch
            mappings[key(kind, control)] = nil
            send([.unmapControl(kind, control: control)])
        case "hex":
            let bytes = words.dropFirst().compactMap { UInt8($0, radix: 16) }
            guard bytes.count == words.count - 1, !bytes.isEmpty else { log("hex BYTES: two hex digits each, e.g. hex F0 00 22 03 02 0A 0D F7"); break }
            guard UniversalPackets.bytes(fromWords: UniversalPackets.words(fromBytes: bytes)) == bytes else {
                log("hex: not sent. Give complete MIDI 1.0 messages: no running status, and SysEx from F0 to F7 with only data bytes between."); break
            }
            sendBytes(bytes, label: "raw \(hex(bytes))")
        case "restart":
            send(handshake.start())
        default:
            log("Unknown command \"\(command)\". Type `help`.")
        }
        return true
    }

    private func knobPosition(_ text: String) -> Int? {
        if text.lowercased().hasSuffix("db"), let gain = Double(text.dropLast(2)) {
            return RotoFeedback.position(FaderCurve.position(gainDB: gain))
        }
        if text.contains("."), let fraction = Double(text) { return RotoFeedback.position(fraction) }
        if let position = Int(text), (0...RotoSysEx.maximum14Bit).contains(position) { return position }
        return nil
    }

    func close() {
        connection?.close()
    }
}

func rotoPorts() -> Never {
    let sources = MIDIConnection.sources()
    let destinations = MIDIConnection.destinations()
    print("MIDI sources (what devices send):")
    for endpoint in sources { print("  \(endpoint.name)") }
    if sources.isEmpty { print("  (none)") }
    print("MIDI destinations (what devices receive):")
    for endpoint in destinations { print("  \(endpoint.name)") }
    if destinations.isEmpty { print("  (none)") }
    exit(0)
}

func roto(_ arguments: ArraySlice<String>) -> Never {
    if arguments.first == "ports" { rotoPorts() }
    let session = RotoSession(options: parseRotoOptions(arguments))
    session.connect()
    var quit = false
    while let line = readLine() {
        if !session.run(line) { quit = true; break }
    }
    if !quit, !standardInputIsTerminal() {
        // Standard input is not a terminal and has ended: keep listening until Ctrl-C.
        while true { Thread.sleep(forTimeInterval: 60) }
    }
    session.close()
    exit(0)
}
