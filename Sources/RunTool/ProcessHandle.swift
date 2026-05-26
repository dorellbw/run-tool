import Foundation

// MARK: - ProcessHandle

/// Represents a running child process.
/// `terminationHandler` is always called on the main queue when the *direct*
/// child exits. For `POSIXProcessHandle`, `pgid == pid` (via `POSIX_SPAWN_SETPGROUP`),
/// so every descendant is findable by PGID scan even after re-parenting to launchd.
protocol ProcessHandle: AnyObject {
    var pid: pid_t { get }
    /// Process group ID. `POSIXProcessHandle` sets this equal to `pid`, making all
    /// descendants findable by PGID even after the direct child exits and orphans
    /// are adopted by launchd. `FoundationProcessHandle` inherits the parent group.
    var pgid: pid_t { get }
    var outputPipe: Pipe { get }
    /// Called on the main queue when the direct child exits.
    var terminationHandler: (() -> Void)? { get set }
    func terminate()
}

// MARK: - PGID scan

/// Returns `true` if any live process belongs to process group `pgid`.
/// PGID is stable on descendants after re-parenting, so this works without
/// a pre-exit snapshot.
func hasLivingDescendants(pgid: pid_t) -> Bool {
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
    var size = 0
    guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return false }
    var buf = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
    guard sysctl(&mib, u_int(mib.count), &buf, &size, nil, 0) == 0 else { return false }
    let actual = size / MemoryLayout<kinfo_proc>.stride
    return buf.prefix(actual).contains { $0.kp_eproc.e_pgid == pgid }
}
