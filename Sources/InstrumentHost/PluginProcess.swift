import Foundation

/// Which of macOS's Audio Unit processes may be each plugin's, from the ones running before and after each load.
///
/// macOS doesn't say which process an Audio Unit runs in. It has been observed to use the process of the
/// instrument before for the next one, so one that a plugin let go may have left behind counts for the next too, and so does
/// what a load started that was dropped for another or that failed. With more than one, a plugin's isn't known, and none is
/// ended. A load that macOS never answers is never over, so everything started after it goes on counting.
///
/// One of another loaded plugin counts only where no new one was started: macOS may have put both in it (not observed). Such a
/// process isn't ended either, since the other plugin would go with it. Pure.
struct InstrumentProcesses {
    /// Those that may be each loaded plugin's, by the number of its load.
    private(set) var owned: [Int: Set<Int32>] = [:]
    /// Those that plugins let go and loads which came to nothing may have left behind.
    private var spare: Set<Int32> = []
    /// What ran before each load that isn't over yet, by its number.
    private var before: [Int: Set<Int32>] = [:]

    /// How many loads that began before this one macOS hasn't answered yet.
    func unanswered(before load: Int) -> Int { before.keys.filter { $0 < load }.count }

    /// A load begins, with these running.
    mutating func began(_ load: Int, running: Set<Int32>) { before[load] = running }

    /// A load gave a plugin, with these running now. Sets `owned`.
    mutating func loaded(_ load: Int, running: Set<Int32>) {
        let others = others(than: load)
        // Also what a dropped load that isn't over yet has started since it began.
        let new = before.values.reduce(into: Set<Int32>()) { $0.formUnion(running.subtracting($1)) }
        let own = new.union(spare.intersection(running)).subtracting(others)
        owned[load] = own.isEmpty ? others.intersection(running) : own
        spare = []
        before[load] = nil
    }

    /// A load came to nothing: another was begun meanwhile, or it failed.
    mutating func dropped(_ load: Int, running: Set<Int32>) {
        guard let earlier = before.removeValue(forKey: load) else { return }
        spare.formUnion(running.subtracting(earlier).subtracting(others(than: load)))
    }

    /// A loaded plugin was let go. Its process may stay, and macOS may use it for the next one.
    mutating func released(_ load: Int) {
        guard let own = owned.removeValue(forKey: load) else { return }
        spare.formUnion(own.subtracting(others(than: load)))
    }

    /// The one process that is this plugin's for certain, with these running now, or `nil`.
    func certain(_ load: Int, running: Set<Int32>) -> Int32? {
        let own = (owned[load] ?? []).intersection(running)
        return own.count == 1 && own.isDisjoint(with: others(than: load)) ? own.first : nil
    }

    /// Whether macOS's notice that some Audio Unit's process has ended can be about a plugin that may run in `processes`. It can't
    /// while all of them still run. A version 3 plugin runs in its own extension's process, which is not among those looked for
    /// (Model D's was "ModelDExtensionInstrument"), so for one every notice counts.
    static func mayHaveEnded(_ processes: Set<Int32>, running: Set<Int32>, isVersion3: Bool) -> Bool {
        isVersion3 || processes.isEmpty || !processes.isSubset(of: running)
    }

    private func others(than load: Int) -> Set<Int32> {
        owned.reduce(into: []) { if $1.key != load { $0.formUnion($1.value) } }
    }
}

/// What is said of a load that macOS hasn't answered.
enum LoadCheck {
    /// How long a load may take before that, in seconds.
    static let seconds = 20.0

    /// Why it is given up, or `nil` to go on waiting: an instrument may take long to load, so it is given up only
    /// where `stuck` others were left as they are or never loaded, since macOS may have put it in the process of one of those.
    static func problem(_ name: String, stuck count: Int) -> String? {
        count == 0 ? nil : "\(name) didn’t load. A plugin that stopped responding may be holding it up. Quit Performance Bridge and open it again."
    }
}

#if os(macOS)
import Darwin

/// The processes in which macOS runs Audio Units for other programs.
enum PluginProcess {
    /// The IDs of those running now. Named by observation: Pigments 7.0.1's was
    /// "AUHostingServiceXPC_arrow" on macOS 27.2.
    static func running() -> Set<pid_t> {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return [] }
        var path = [CChar](repeating: 0, count: 4096)
        return Set(pids.prefix(Int(count)).filter { pid in
            let length = proc_pidpath(pid, &path, UInt32(path.count))
            return length > 0 && String(cString: path).contains("AUHostingService")
        })
    }
}
#endif
