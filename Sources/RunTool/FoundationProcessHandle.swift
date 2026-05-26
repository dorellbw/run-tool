import Foundation

/// `Foundation.Process` wrapper. Provided as a reference implementation and
/// fallback. Note: `pgid` inherits the parent's process group rather than
/// getting its own, so `hasLivingDescendants(pgid:)` is unreliable here —
/// prefer `POSIXProcessHandle` for services that fork to background.
final class FoundationProcessHandle: ProcessHandle {
    let pid: pid_t
    var pgid: pid_t { pid }   // inherits parent group — not useful for descendant tracking
    let outputPipe: Pipe
    var terminationHandler: (() -> Void)?
    private let process: Process

    private init(process: Process, pipe: Pipe, pid: pid_t) {
        self.process = process
        self.outputPipe = pipe
        self.pid = pid
    }

    static func spawn(
        executable: String = "/bin/zsh",
        arguments: [String],
        environment: [String: String],
        cwd: String
    ) throws -> FoundationProcessHandle {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.currentDirectoryURL = URL(fileURLWithPath: (cwd as NSString).expandingTildeInPath)
        proc.environment = environment
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        try proc.run()
        let handle = FoundationProcessHandle(process: proc, pipe: pipe, pid: proc.processIdentifier)
        proc.terminationHandler = { [weak handle] _ in
            DispatchQueue.main.async { handle?.terminationHandler?() }
        }
        return handle
    }

    func terminate() { process.terminate() }
}
