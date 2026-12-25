#if os(macOS)
import Darwin
import Foundation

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
