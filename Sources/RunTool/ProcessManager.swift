import Foundation

// MARK: - ManagedProcess

class ManagedProcess {
    var config: ServiceConfig
    private var handle: (any ProcessHandle)?
    private var lineBuffer = ""
    private(set) var outputLines: [String] = []
    private let maxBufferSize = 500
    private var logFileHandle: FileHandle?
    private var generation = 0  // incremented on each start; stale callbacks self-discard
    private var pendingStart: DispatchWorkItem?

    var onOutput: ((String, String) -> Void)?
    var onStatusChange: ((String, Bool) -> Void)?

    private(set) var isRunning: Bool = false

    init(config: ServiceConfig) {
        self.config = config
    }

    /// Honours `config.startDelay`. Called from group-start and launch auto-start
    /// paths; a single-card Start button still uses `start()` directly so it fires
    /// immediately. Cancels any prior pending start before scheduling.
    func scheduleStart() {
        guard !isRunning else { return }
        pendingStart?.cancel()
        let delay = config.startDelay
        if delay <= 0 {
            pendingStart = nil
            start()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingStart = nil
            self.start()
        }
        pendingStart = work
        debugLog("RunTool [\(config.name)]: scheduling start in \(delay)s")
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(delay), execute: work)
    }

    func start() {
        guard !isRunning else { return }
        openLogFile()
        generation += 1
        let myGeneration = generation

        do {
            let h = try POSIXProcessHandle.spawn(
                arguments: ["-c", config.command],
                environment: loginEnvironment.merging(loadDotEnv(cwd: config.cwd)) { $1 },
                cwd: config.cwd
            )

            // Capture values (not h itself) to avoid a retain cycle through h.terminationHandler
            let pgid = h.pgid
            let outputPipe = h.outputPipe

            outputPipe.fileHandleForReading.readabilityHandler = { [weak self] fh in
                let data = fh.availableData
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                self?.handleOutput(text)
            }

            h.terminationHandler = { [weak self] in
                guard let self else { return }
                outputPipe.fileHandleForReading.readabilityHandler = nil
                self.logFileHandle?.closeFile()
                self.logFileHandle = nil
                debugLog("RunTool [\(self.config.name)]: shell exited (pid \(h.pid)), scanning pgid \(pgid)")
                self.waitForProcessGroup(pgid: pgid, generation: myGeneration)
            }

            handle = h
            isRunning = true
            debugLog("RunTool [\(config.name)]: started (pid \(h.pid), pgid \(pgid))")
            onStatusChange?(config.id, true)
            NotificationCenter.default.post(name: .runToolStatusChanged, object: nil)
        } catch {
            debugLog("RunTool [\(config.name)]: failed to start — \(error)")
        }
    }

    func stop() {
        if let pending = pendingStart {
            pending.cancel()
            pendingStart = nil
            debugLog("RunTool [\(config.name)]: cancelled pending start")
        }
        guard let h = handle, isRunning else { return }
        let pgid = h.pgid
        debugLog("RunTool [\(config.name)]: stopping (pgid \(pgid))")
        kill(-pgid, SIGTERM)    // signal entire process group at once
        h.terminate()
        handle = nil
        isRunning = false
        onStatusChange?(config.id, false)
        NotificationCenter.default.post(name: .runToolStatusChanged, object: nil)
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            kill(-pgid, SIGKILL)
        }
        if let cmd = config.stopCommand {
            DispatchQueue.global(qos: .userInitiated).async {
                self.runStopCommand(cmd)
            }
        }
    }

    /// Synchronous stop — call only from a background thread (used at app quit).
    func stopSync() {
        pendingStart?.cancel()
        pendingStart = nil
        if let h = handle, isRunning {
            let pgid = h.pgid
            debugLog("RunTool [\(config.name)]: stopping (pgid \(pgid))")
            kill(-pgid, SIGTERM)
            h.terminate()
            Thread.sleep(forTimeInterval: 0.5)
            kill(-pgid, SIGKILL)
            handle = nil
        }
        isRunning = false
        if let cmd = config.stopCommand {
            runStopCommand(cmd)
        }
    }

    // MARK: - Process group tracking

    /// Called (on main) when the direct child exits. Checks whether any
    /// descendants are still alive in the process group before declaring stopped.
    private func waitForProcessGroup(pgid: pid_t, generation: Int) {
        guard self.generation == generation else { return }
        // sysctl scan is cheap but not instant — do it off the main thread
        DispatchQueue.global().async { [weak self] in
            guard let self, self.generation == generation else { return }
            if hasLivingDescendants(pgid: pgid) {
                debugLog("RunTool [\(self.config.name)]: orphaned descendants in pgid \(pgid), polling")
                self.pollProcessGroup(pgid: pgid, generation: generation)
            } else {
                DispatchQueue.main.async { self.markStopped(generation: generation) }
            }
        }
    }

    private func pollProcessGroup(pgid: pid_t, generation: Int) {
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.generation == generation else { return }
            if hasLivingDescendants(pgid: pgid) {
                self.pollProcessGroup(pgid: pgid, generation: generation)
            } else {
                DispatchQueue.main.async { self.markStopped(generation: generation) }
            }
        }
    }

    private func markStopped(generation: Int) {
        guard self.generation == generation, isRunning else { return }
        isRunning = false
        onStatusChange?(config.id, false)
        NotificationCenter.default.post(name: .runToolStatusChanged, object: nil)
    }

    // MARK: - Private helpers

    private func runStopCommand(_ cmd: String) {
        debugLog("RunTool [\(config.name)]: running stop command: \(cmd)")
        guard let h = try? POSIXProcessHandle.spawn(
            arguments: ["-c", cmd],
            environment: loginEnvironment.merging(loadDotEnv(cwd: config.cwd)) { $1 },
            cwd: config.cwd
        ) else { return }
        // Block until the stop command and all its descendants exit
        var status: Int32 = 0
        waitpid(h.pid, &status, 0)
        kill(-h.pgid, SIGKILL)
    }

    private func openLogFile() {
        guard let logPath = config.logFile else { return }
        let expanded = (logPath as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: expanded) {
            FileManager.default.createFile(atPath: expanded, contents: nil)
        }
        logFileHandle = try? FileHandle(forWritingTo: url)
        logFileHandle?.seekToEndOfFile()
    }

    private func handleOutput(_ text: String) {
        if let handle = logFileHandle, let data = text.data(using: .utf8) {
            handle.write(data)
        }
        lineBuffer += text
        let parts = lineBuffer.components(separatedBy: "\n")
        let completeLines = parts.dropLast()
        lineBuffer = parts.last ?? ""

        let stripped = completeLines
            .map { stripAnsi($0) }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }

        guard !stripped.isEmpty else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.outputLines.append(contentsOf: stripped)
            if self.outputLines.count > self.maxBufferSize {
                self.outputLines.removeFirst(self.outputLines.count - self.maxBufferSize)
            }
            for line in stripped {
                self.onOutput?(self.config.id, line)
            }
        }
    }

    private func stripAnsi(_ text: String) -> String {
        guard text.contains("\u{1b}") else { return text }
        guard let regex = try? NSRegularExpression(pattern: "\u{1b}\\[[0-9;]*[A-Za-z]") else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }
}

// MARK: - Login environment

/// Captures the full interactive login shell environment once so spawned processes
/// find Homebrew, nvm, mise, and anything else sourced in .zshrc.
/// Uses -lic so .zshrc is sourced; stderr is suppressed to discard compdef/tput noise.
let loginEnvironment: [String: String] = {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
    proc.arguments = ["-lic", "env"]
    let out = Pipe(), err = Pipe()
    proc.standardOutput = out
    proc.standardError = err
    try? proc.run()
    proc.waitUntilExit()
    let output = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""

    var env = ProcessInfo.processInfo.environment
    for line in output.components(separatedBy: "\n") {
        guard let eqIdx = line.firstIndex(of: "=") else { continue }
        let key = String(line[..<eqIdx])
        let value = String(line[line.index(after: eqIdx)...])
        guard !key.isEmpty else { continue }
        env[key] = value
    }
    if env["PATH"] == nil {
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    }
    env["TERM"] = env["TERM"] ?? "xterm-256color"
    return env
}()

// MARK: - .env loader

/// Parses `<cwd>/.env` into a dictionary. Silently returns empty if the file
/// doesn't exist. Skips blank lines and `#` comments; strips surrounding
/// single/double quotes from values.
func loadDotEnv(cwd: String) -> [String: String] {
    let path = (cwd as NSString).expandingTildeInPath + "/.env"
    guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else { return [:] }
    var result: [String: String] = [:]
    for line in contents.components(separatedBy: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#"),
              let eqIdx = trimmed.firstIndex(of: "=") else { continue }
        let key = String(trimmed[..<eqIdx]).trimmingCharacters(in: .whitespaces)
        var value = String(trimmed[trimmed.index(after: eqIdx)...])
        // Strip inline comments (unquoted # not inside a value)
        if (value.hasPrefix("\"") && value.hasSuffix("\"")) ||
           (value.hasPrefix("'")  && value.hasSuffix("'")) {
            value = String(value.dropFirst().dropLast())
        }
        guard !key.isEmpty else { continue }
        result[key] = value
    }
    return result
}

// MARK: - ProcessManager

class ProcessManager {
    static let shared = ProcessManager()

    private var processes: [String: ManagedProcess] = [:]

    var onOutput: ((String, String) -> Void)?
    var onStatusChange: ((String, Bool) -> Void)?

    var runningCount: Int { processes.values.filter(\.isRunning).count }

    func load(configs: [ServiceConfig]) {
        let newIds = Set(configs.map(\.id))
        for id in processes.keys where !newIds.contains(id) {
            processes[id]?.stop()
            processes.removeValue(forKey: id)
        }
        for config in configs {
            if let existing = processes[config.id] {
                existing.config = config
            } else {
                let mp = ManagedProcess(config: config)
                mp.onOutput = { [weak self] id, line in self?.onOutput?(id, line) }
                mp.onStatusChange = { [weak self] id, running in self?.onStatusChange?(id, running) }
                processes[config.id] = mp
            }
        }
    }

    func start(id: String) { processes[id]?.start() }
    func scheduleStart(id: String) { processes[id]?.scheduleStart() }
    func stop(id: String) { processes[id]?.stop() }
    func isRunning(id: String) -> Bool { processes[id]?.isRunning ?? false }
    func outputLines(id: String) -> [String] { processes[id]?.outputLines ?? [] }

    func stopAll() {
        let all = Array(processes.values)
        let group = DispatchGroup()
        for mp in all {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                mp.stopSync()
                group.leave()
            }
        }
        group.wait()
    }
}

extension Notification.Name {
    static let runToolStatusChanged = Notification.Name("RunToolStatusChanged")
    static let runToolBPMChanged = Notification.Name("runToolBPMChanged")
    static let runToolAnimChanged = Notification.Name("runToolAnimChanged")
}
