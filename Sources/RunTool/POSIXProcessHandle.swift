import Foundation

/// Spawns a child via `posix_spawn` with `POSIX_SPAWN_SETPGROUP` so the child
/// becomes its own process group leader (PGID = PID). All descendants inherit
/// that PGID unless they explicitly call `setsid`/`setpgid`, so
/// `hasLivingDescendants(pgid:)` remains accurate after the direct child exits.
final class POSIXProcessHandle: ProcessHandle {
    let pid: pid_t
    let pgid: pid_t       // == pid due to POSIX_SPAWN_SETPGROUP
    let outputPipe: Pipe
    var terminationHandler: (() -> Void)?
    private var exitSource: DispatchSourceProcess?

    // MARK: - Spawn

    static func spawn(
        executable: String = "/bin/zsh",
        arguments: [String],
        environment: [String: String],
        cwd: String
    ) throws -> POSIXProcessHandle {
        // These are opaque pointer types on Darwin — init to nil, then call _init
        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        var attrs: posix_spawnattr_t?
        posix_spawnattr_init(&attrs)
        defer { posix_spawnattr_destroy(&attrs) }

        // Child gets its own process group: PGID = child PID
        posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attrs, 0)

        // Working directory (macOS 10.15+, well within our macOS 13 floor)
        posix_spawn_file_actions_addchdir_np(&fileActions, (cwd as NSString).expandingTildeInPath)

        // Redirect stdout + stderr into a pipe; silence stdin
        let pipe = Pipe()
        let wfd = pipe.fileHandleForWriting.fileDescriptor
        posix_spawn_file_actions_adddup2(&fileActions, wfd, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, wfd, STDERR_FILENO)
        posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)

        // Build null-terminated C string arrays
        var argPtrs: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        let envStrings = environment.map { "\($0.key)=\($0.value)" }
        var envPtrs: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) } + [nil]
        defer {
            argPtrs.compactMap { $0 }.forEach { free($0) }
            envPtrs.compactMap { $0 }.forEach { free($0) }
        }

        var childPid: pid_t = 0
        let rc = argPtrs.withUnsafeMutableBufferPointer { argv in
            envPtrs.withUnsafeMutableBufferPointer { envv in
                posix_spawn(&childPid, executable, &fileActions, &attrs, argv.baseAddress, envv.baseAddress)
            }
        }
        pipe.fileHandleForWriting.closeFile()  // parent doesn't write

        guard rc == 0 else { throw POSIXError(POSIXErrorCode(rawValue: rc) ?? .EINVAL) }
        return POSIXProcessHandle(pid: childPid, pipe: pipe)
    }

    // MARK: - Init

    private init(pid: pid_t, pipe: Pipe) {
        self.pid = pid
        self.pgid = pid
        self.outputPipe = pipe
        watchForExit()
    }

    private func watchForExit() {
        let src = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())
        src.setEventHandler { [weak self] in
            guard let self else { return }
            var status: Int32 = 0
            waitpid(self.pid, &status, 0)
            debugLog("RunTool [posix]: pid \(self.pid) exited (status \(status))")
            DispatchQueue.main.async { self.terminationHandler?() }
        }
        src.resume()
        exitSource = src
    }

    // MARK: - ProcessHandle

    func terminate() { kill(pid, SIGTERM) }

    deinit { exitSource?.cancel() }
}
