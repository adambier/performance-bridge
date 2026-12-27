import Foundation

/// Which of macOS's Audio Unit processes may be the instrument's, from the ones running before and after each load.
///
/// macOS doesn't say which process an Audio Unit runs in. It has been observed to use the process of the
/// instrument before for the next one, so what an earlier load started counts too, also a load that was
/// dropped for another or that failed. With more than one the instrument's isn't known, and none is ended.
/// A load that macOS never answers is never over, so everything started after it goes on counting. Pure.
struct InstrumentProcesses {
    /// Those that may be the loaded instrument's, or were the last one's.
    private(set) var current: Set<Int32> = []
    /// Those that loads which came to nothing may have left behind.
    private var spare: Set<Int32> = []
    /// What ran before each load that isn't over yet, by its number.
    private var before: [Int: Set<Int32>] = [:]

    /// How many loads that began before this one macOS hasn't answered yet.
    func unanswered(before load: Int) -> Int { before.keys.filter { $0 < load }.count }

    /// A load begins, with these running.
    mutating func began(_ load: Int, running: Set<Int32>) { before[load] = running }

    /// A load gave an instrument, with these running now. Sets `current`.
    mutating func loaded(_ load: Int, running: Set<Int32>) {
        // Also what a dropped load that isn't over yet has started since it began.
        let new = before.values.reduce(into: Set<Int32>()) { $0.formUnion(running.subtracting($1)) }
        current = new.union(current.union(spare).intersection(running))
        spare = []
        before[load] = nil
    }

    /// A load came to nothing: another was begun meanwhile, or it failed.
    mutating func dropped(_ load: Int, running: Set<Int32>) {
        guard let earlier = before.removeValue(forKey: load) else { return }
        spare.formUnion(running.subtracting(earlier))
    }
}

/// What is said of a load that macOS hasn't answered.
enum LoadCheck {
    /// How long a load may take before that, in seconds.
    static let seconds = 20.0

    /// Why it is given up, or `nil` to go on waiting: an instrument may take long to load, so it is given up only
    /// where `stuck` others were left as they are or never loaded, since macOS may have put it in the process of one of those.
    static func problem(_ name: String, stuck count: Int) -> String? {
        count == 0 ? nil : "\(name) didn’t load. An instrument that stopped responding may be holding it up. Quit Performance Bridge and open it again."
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
