// sbdev clock: a MIDI clock on a virtual port, for checking what hosted instruments and effects do with a tempo and with a
// clock's start and stop, with no DAW or drum machine running (docs/INSTRUMENT-HOST.md, section 10).

import Foundation
import MIDITransport

let clockUsage = """
    Usage: sbdev clock [<port name>] [--bpm <tempo>]
        Publishes a virtual MIDI source ("Test Clock" by default) that sends a MIDI clock, at 120 BPM by
        default, stopped at first. Type a command and press Return:

    """ + clockCommandHelp

let clockCommandHelp = """
      bpm <tempo>   changes the tempo (20 to 400)
      start         starts from the beginning
      stop          stops; the clock's ticks go on, as many devices' do
      continue      goes on from where it stopped
      off, on       ends the ticks, as if the cable were pulled, and sends them again
      help          this list
      quit          removes the port and exits
    """

/// Sends a clock's ticks, each at its own time, on a thread of its own.
final class ClockSender: @unchecked Sendable {
    private let port: VirtualMIDIPort
    private let lock = NSLock()
    private var bpm: Double
    private var isSending = true
    /// Keeps macOS from putting the ticks off to save power.
    private let activity: NSObjectProtocol

    init(port: VirtualMIDIPort, bpm: Double) {
        (self.port, self.bpm) = (port, bpm)
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Sending a MIDI clock")
        let thread = Thread { [self] in run() }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func setTempo(_ new: Double) { lock.withLock { bpm = new } }
    func setSending(_ new: Bool) { lock.withLock { isSending = new } }

    /// Sends a message between two ticks.
    func send(_ byte: UInt8) throws { try lock.withLock { try port.send([byte]) } }

    private func run() {
        var next = ProcessInfo.processInfo.systemUptime
        while true {
            next += lock.withLock { [next] in
                if isSending { try? port.send([0xF8], at: Self.hostTime(next)) }
                return 60 / bpm / 24
            }
            Self.wait(until: next)
        }
    }

    /// A time of the system's uptime in host ticks. Each tick carries its own, as a device's driver gives it, since the
    /// ticks have been observed to arrive up to 5 ms early or late in another program.
    private static func hostTime(_ time: Double) -> UInt64 {
        #if canImport(Darwin)
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return UInt64(time * 1e9 * Double(base.denom) / Double(base.numer))
        #else
        return 0
        #endif
    }

    /// Waits until a time of the system's uptime.
    private static func wait(until time: Double) {
        #if canImport(Darwin)
        mach_wait_until(hostTime(time))
        #else
        Thread.sleep(forTimeInterval: max(0, time - ProcessInfo.processInfo.systemUptime))
        #endif
    }
}

/// A tempo the clock can have, or `nil`.
func clockTempo(_ text: String?) -> Double? { text.flatMap(Double.init).flatMap { (20...400).contains($0) ? $0 : nil } }

func clockSource(_ arguments: ArraySlice<String>) -> Never {
    var name = "Test Clock", bpm = 120.0, rest = Array(arguments)
    if rest.contains("-h") || rest.contains("--help") { print(clockUsage); exit(0) }
    if let place = rest.firstIndex(of: "--bpm") {
        guard let tempo = clockTempo(rest.dropFirst(place + 1).first) else { fail("--bpm needs a tempo from 20 to 400.") }
        bpm = tempo
        rest.removeSubrange(place...(place + 1))
    }
    guard rest.count <= 1 else { fail(clockUsage) }
    if let given = rest.first { name = given }
    let start = Date(), port: VirtualMIDIPort
    do { port = try VirtualMIDIPort(clientName: "sbdev clock", name: name) { _ in } } catch { fail("\(error)") }
    let sender = ClockSender(port: port, bpm: bpm)
    print("Published \"\(name)\", \(bpm) BPM, stopped. Type help and press Return for the commands, or quit to stop.")
    flushOutput()
    while let line = readLine() {
        let words = line.split(separator: " ").map(String.init)
        guard let command = words.first else { continue }
        do {
            switch command {
            case "bpm":
                guard let tempo = clockTempo(words.dropFirst().first) else { print("bpm needs a tempo from 20 to 400."); continue }
                sender.setTempo(tempo)
            case "start": try sender.send(0xFA)
            case "continue": try sender.send(0xFB)
            case "stop": try sender.send(0xFC)
            case "off", "on": sender.setSending(command == "on")
            case "help": print(clockCommandHelp)
            case "quit", "exit":
                port.close()
                exit(0)
            default:
                print("Not understood. Type help for the commands.")
                flushOutput()
                continue
            }
            if command != "help" { print(vportStamp(since: start) + line) }
        } catch { print("Sending failed: \(error)") }
        flushOutput()
    }
    // Standard input has ended: go on until Ctrl-C.
    while true { Thread.sleep(forTimeInterval: 60) }
}
