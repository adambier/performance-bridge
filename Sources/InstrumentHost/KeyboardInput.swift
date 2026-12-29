import Foundation
#if canImport(CoreMIDI)
import CoreMIDI

/// The MIDI sources that play the instrument, passed to it one channel message at a time on
/// CoreMIDI's own thread. Made and changed on the main thread.
final class KeyboardInput: @unchecked Sendable {
    /// What one source has sent: messages by kind (status 8–E, less 8), and those for control
    /// changes. Written by CoreMIDI's thread, read by the log.
    private struct Counts {
        var byKind: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0, 0, 0)
    }

    /// What CoreMIDI's thread uses. The lock is held while the plugin is given a message, which a stuck one may never take, so the
    /// main thread never waits for it for long.
    private final class Gate: @unchecked Sendable {
        let lock = NSLock()
        private let queue = DispatchQueue(label: "Performance Bridge note offs", qos: .userInteractive)
        var send: ((UnsafePointer<UInt8>, Int) -> Void)?
        var notes = SentNotes()
        /// When a note last came in. Under a lock of its own, which isn't held while the plugin is given a message: the main
        /// thread reads it all the time.
        private let timeLock = NSLock()
        private var time: UInt64 = 0
        var lastNote: UInt64 {
            get { timeLock.lock(); defer { timeLock.unlock() }; return time }
            set { timeLock.lock(); time = newValue; timeLock.unlock() }
        }

        /// Ends every note that was sent, on a queue of its own.
        func stopNotes() {
            queue.async { [self] in
                lock.lock()
                defer { lock.unlock() }
                guard let send else { return }
                notes.silence { bytes in withUnsafeBytes(of: bytes) { send($0.baseAddress!.assumingMemoryBound(to: UInt8.self), 3) } }
            }
        }
    }

    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private let gate = Gate()
    private var counts: [MIDIEndpointRef: (name: String, counts: UnsafeMutablePointer<Counts>)] = [:]
    private var connected: Set<MIDIEndpointRef> = []
    private var plays: (KeyboardID) -> Bool
    /// Called on the main queue with a line for the log.
    private let log: (String) -> Void

    /// Listens to every source for which `plays` is true, now and as sources come and go.
    init(plays: @escaping (KeyboardID) -> Bool, send: @escaping (UnsafePointer<UInt8>, Int) -> Void, log: @escaping (String) -> Void) {
        self.plays = plays
        self.log = log
        gate.send = send
        let gate = gate
        MIDIClientCreateWithBlock("Performance Bridge instrument" as CFString, &client) { [weak self] note in
            guard note.pointee.messageID == .msgSetupChanged else { return }
            DispatchQueue.main.async { self?.connect() }
        }
        let status = MIDIInputPortCreateWithProtocol(client, "Performance Bridge instrument in" as CFString, ._1_0, &port) { list, source in
            let counts = source?.assumingMemoryBound(to: Counts.self)
            gate.lock.lock()
            defer { gate.lock.unlock() }
            guard let send = gate.send else { return }
            for packet in list.unsafeSequence() {
                let offset = MemoryLayout<MIDIEventPacket>.offset(of: \MIDIEventPacket.words) ?? 12
                let words = UnsafeRawPointer(packet).advanced(by: offset).assumingMemoryBound(to: UInt32.self)
                KeyboardMessages.forEach(in: UnsafeBufferPointer(start: words, count: Int(packet.pointee.wordCount))) { bytes, count in
                    let kind = Int(bytes.0 >> 4) - 8
                    if let counts {
                        withUnsafeMutableBytes(of: &counts.pointee.byKind) { $0.bindMemory(to: UInt64.self)[kind] += 1 }
                    }
                    if kind <= 1 { gate.lastNote = DispatchTime.now().uptimeNanoseconds }
                    gate.notes.sent(bytes)
                    withUnsafeBytes(of: bytes) { send($0.baseAddress!.assumingMemoryBound(to: UInt8.self), count) }
                }
            }
        }
        if status != noErr { log("MIDI: CoreMIDI gave no input port (status \(status))") }
        connect()
    }

    /// The sources there are, by the names the system shows.
    static func sources() -> [(ref: MIDIEndpointRef, id: KeyboardID)] {
        (0..<MIDIGetNumberOfSources()).map { index in
            let source = MIDIGetSource(index)
            var name: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(source, kMIDIPropertyDisplayName, &name)
            var id: Int32 = 0
            MIDIObjectGetIntegerProperty(source, kMIDIPropertyUniqueID, &id)
            return (source, KeyboardID(uniqueID: id, name: (name?.takeRetainedValue() as String?) ?? "Unnamed port"))
        }
    }

    /// Changes which sources play.
    func setPlays(_ plays: @escaping (KeyboardID) -> Bool) {
        self.plays = plays
        connect()
    }

    private func connect() {
        guard port != 0 else { return }
        let sources = Self.sources()
        let gone = connected.subtracting(sources.map(\.ref))
        connected.subtract(gone)
        gone.forEach(releaseNotes)
        for (source, id) in sources {
            let wanted = plays(id)
            guard wanted != connected.contains(source) else { continue }
            if wanted {
                let memory = counts[source]?.counts ?? {
                    let memory = UnsafeMutablePointer<Counts>.allocate(capacity: 1)
                    memory.initialize(to: Counts())
                    counts[source] = (id.name, memory)
                    return memory
                }()
                let status = MIDIPortConnectSource(port, source, memory)
                if status == noErr { connected.insert(source) }
                log("MIDI: \(status == noErr ? "playing from" : "could not listen to") \"\(id.name)\"")
            } else {
                MIDIPortDisconnectSource(port, source)
                connected.remove(source)
                releaseNotes(of: source)
                log("MIDI: no longer playing from \"\(id.name)\"")
            }
        }
    }

    /// Lets go of the pedal and of every note once a source that has played has gone, since its own note
    /// offs won't come. That ends notes held on another keyboard too.
    private func releaseNotes(of source: MIDIEndpointRef) {
        guard let memory = counts[source]?.counts, memory.pointee.byKind.1 > 0 else { return }
        gate.stopNotes()
    }

    /// Ends every note the instrument was sent, from whichever keyboard, and the pedals.
    func stopNotes() { gate.stopNotes() }

    /// Seconds of the system's uptime at which a note last came in, or `nil`.
    var lastNote: Double? {
        let time = gate.lastNote
        return time == 0 ? nil : Double(time) / 1e9
    }

    /// What each source has sent so far, for the log.
    var report: [String] {
        let kinds = ["note offs", "note ons", "poly pressure", "control changes", "program changes", "channel pressure", "pitch bends"]
        return counts.values.sorted { $0.name < $1.name }.compactMap { name, memory in
            let parts = withUnsafeBytes(of: memory.pointee.byKind) { raw in
                zip(kinds, raw.bindMemory(to: UInt64.self)).filter { $0.1 > 0 }.map { "\($0.0) \($0.1)" }
            }
            return parts.isEmpty ? nil : "\"\(name)\": " + parts.joined(separator: ", ")
        }
    }

    /// Stops listening. No message reaches the instrument once this has returned `true`. It returns `false` where the instrument hasn't
    /// taken a message within `seconds`: it must then be left as it is.
    func close(within seconds: Double = 0.5) -> Bool {
        let gate = gate, port = port, client = client
        (self.port, self.client) = (0, 0)
        let dispose: @Sendable () -> Void = {
            if port != 0 { MIDIPortDispose(port) }
            if client != 0 { MIDIClientDispose(client) }
            // The counts' memory stays, since a delivery may still be on its way out; a few bytes a source.
        }
        guard gate.lock.lock(before: Date(timeIntervalSinceNow: seconds)) else {
            // Away from the main thread, since this may wait for the message too.
            DispatchQueue(label: "Performance Bridge keyboards left behind").async {
                gate.lock.lock()
                gate.send = nil
                gate.lock.unlock()
                dispose()
            }
            return false
        }
        gate.send = nil
        gate.lock.unlock()
        dispose()
        return true
    }
}

extension KeyboardID {
    /// The Mac's MIDI sources that can play an instrument, in the system's order.
    public static func offered(ownPortName: String?) -> [KeyboardID] {
        KeyboardInput.sources().map(\.id).filter { KeyboardMessages.isOffered($0.name, ownPortName: ownPortName) }
    }
}
#else
extension KeyboardID {
    /// None on this platform.
    public static func offered(ownPortName: String?) -> [KeyboardID] { [] }
}
#endif
