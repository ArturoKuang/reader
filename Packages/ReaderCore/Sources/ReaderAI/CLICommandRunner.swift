import Foundation
import ReaderModels
import ReaderStorage
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }
    func string() -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

public final class ProcessCommandRunner: CommandRunning {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    public init() {}

    public func cancel() {
        lock.lock()
        cancelled = true
        let running = process
        lock.unlock()
        if let running, running.isRunning {
            let pid = running.processIdentifier
            if pid > 0 {
                kill(pid, SIGKILL)
            }
            running.terminate()
        }
    }

    /// Enriches PATH for GUI-launched apps so `#!/usr/bin/env node` CLIs (like codex)
    /// and user-local CLIs (like agy/claude) resolve Homebrew and user-local binaries reliably.
    public static func enrichedPATH(existing: String?, executable: String, home: String = NSHomeDirectory()) -> String {
        let trimmedHome = home.hasSuffix("/") ? String(home.dropLast()) : home
        let execURL = URL(fileURLWithPath: executable)
        let resolvedURL = execURL.resolvingSymlinksInPath()
        var parts: [String] = [
            execURL.deletingLastPathComponent().path,
            resolvedURL.deletingLastPathComponent().path,
            "\(trimmedHome)/.local/bin",
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "\(trimmedHome)/.bun/bin",
            "\(trimmedHome)/.npm-global/bin",
            "\(trimmedHome)/.volta/bin",
            "\(trimmedHome)/.asdf/shims",
            "\(trimmedHome)/.fnm/current/bin",
            "\(trimmedHome)/.local/share/mise/shims",
        ]
        let nvmRoot = "\(trimmedHome)/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvmRoot) {
            for version in versions.sorted(by: { $0.localizedStandardCompare($1) == .orderedDescending }) {
                parts.append("\(nvmRoot)/\(version)/bin")
            }
        }
        if let existing, !existing.isEmpty {
            parts.append(contentsOf: existing.split(separator: ":").map(String.init))
        }
        parts.append(contentsOf: ["/usr/bin", "/bin", "/usr/sbin", "/sbin"])
        var seen = Set<String>()
        var unique: [String] = []
        for dir in parts where !dir.isEmpty && seen.insert(dir).inserted {
            unique.append(dir)
        }
        return unique.joined(separator: ":")
    }

    public func run(_ invocation: CLIInvocation, timeout: TimeInterval, onStdout: @escaping (String) -> Void) throws -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: invocation.executable)
        process.arguments = invocation.arguments
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Self.enrichedPATH(existing: env["PATH"], executable: invocation.executable)
        process.environment = env
        if let directory = invocation.workingDirectory {
            process.currentDirectoryURL = URL(fileURLWithPath: directory)
        }
        process.standardInput = FileHandle.nullDevice
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        let exitSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exitSemaphore.signal()
        }
        lock.lock()
        cancelled = false
        self.process = process
        lock.unlock()

        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            lock.lock()
            self.process = nil
            lock.unlock()
            throw error
        }

        let outBox = LockedData()
        let errBox = LockedData()
        let group = DispatchGroup()
        group.enter()
        group.enter()
        DispatchQueue.global().async {
            let handle = stdout.fileHandleForReading
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                outBox.append(chunk)
                if let text = String(data: chunk, encoding: .utf8) {
                    onStdout(text)
                }
            }
            group.leave()
        }
        DispatchQueue.global().async {
            let handle = stderr.fileHandleForReading
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                errBox.append(chunk)
            }
            group.leave()
        }

        lock.lock()
        let cancelledBeforeStart = cancelled
        lock.unlock()
        if cancelledBeforeStart && process.isRunning {
            let pid = process.processIdentifier
            if pid > 0 { kill(pid, SIGKILL) }
            process.terminate()
        }

        let deadline: DispatchTime = timeout.isFinite
            ? .now() + max(0, timeout)
            : .distantFuture
        let waitResult = exitSemaphore.wait(timeout: deadline)
        var timedOut = false
        if waitResult == .timedOut {
            lock.lock()
            let alreadyCancelled = cancelled
            lock.unlock()
            if !alreadyCancelled {
                timedOut = true
                if process.isRunning {
                    let pid = process.processIdentifier
                    process.terminate()
                    if exitSemaphore.wait(timeout: .now() + 0.5) == .timedOut, pid > 0, process.isRunning {
                        kill(pid, SIGKILL)
                        _ = exitSemaphore.wait(timeout: .now() + 1.0)
                    }
                }
            }
        }
        if process.isRunning {
            process.waitUntilExit()
        }
        _ = group.wait(timeout: .now() + 2)

        lock.lock()
        let wasCancelled = cancelled
        self.process = nil
        lock.unlock()
        let output = outBox.string()
        let errors = errBox.string()
        return CommandResult(
            exitCode: process.terminationStatus,
            stdout: output,
            stderr: errors,
            timedOut: !wasCancelled && timedOut,
            cancelled: wasCancelled
        )
    }
}
