import Darwin
import Foundation
import ReaderCore

public struct BookHashViolation: Equatable, Sendable {
    public var path: String
    public var expectedSHA256: String
    public var actualSHA256: String?

    public init(path: String, expectedSHA256: String, actualSHA256: String?) {
        self.path = path
        self.expectedSHA256 = expectedSHA256
        self.actualSHA256 = actualSHA256
    }
}

public struct BookHashCheckResult: Equatable, Sendable {
    public var checkedCount: Int
    public var violations: [BookHashViolation]

    public init(checkedCount: Int, violations: [BookHashViolation]) {
        self.checkedCount = checkedCount
        self.violations = violations
    }

    public var passed: Bool { violations.isEmpty }
}

public struct IsolatedSession: Equatable, Sendable {
    public var scratchDir: String
    public var bundleID: String
    public var homeDir: String
    public var supportDir: String
    public var cachesDir: String
    public var tmpDir: String
    public var booksDir: String
    public var vaultDir: String?
    public var logPath: String
    public var metricsPath: String
    public var socketPath: String
    public var primaryBookPath: String?
    public var trackedBookHashes: [String: String]
    public var pid: Int32?

    public init(
        scratchDir: String,
        bundleID: String,
        homeDir: String,
        supportDir: String,
        cachesDir: String,
        tmpDir: String,
        booksDir: String,
        vaultDir: String? = nil,
        logPath: String,
        metricsPath: String,
        socketPath: String,
        primaryBookPath: String? = nil,
        trackedBookHashes: [String: String] = [:],
        pid: Int32? = nil
    ) {
        self.scratchDir = scratchDir
        self.bundleID = bundleID
        self.homeDir = homeDir
        self.supportDir = supportDir
        self.cachesDir = cachesDir
        self.tmpDir = tmpDir
        self.booksDir = booksDir
        self.vaultDir = vaultDir
        self.logPath = logPath
        self.metricsPath = metricsPath
        self.socketPath = socketPath
        self.primaryBookPath = primaryBookPath
        self.trackedBookHashes = trackedBookHashes
        self.pid = pid
    }
}

public enum LauncherError: Error, CustomStringConvertible, Equatable, Sendable {
    case missingAppBundle(String)
    case appExecutableNotFound(String)
    case launchFailed(String)
    case socketDidNotAppear(path: String, timeoutSeconds: Double)
    case unsafeProcessOwnership(pid: Int32, scratchDir: String)
    case bookHashMismatch([BookHashViolation])

    public var description: String {
        switch self {
        case .missingAppBundle(let path):
            return "App bundle not found: \(path)"
        case .appExecutableNotFound(let path):
            return "App executable not found at: \(path)"
        case .launchFailed(let detail):
            return "Failed to launch isolated Reader app: \(detail)"
        case .socketDidNotAppear(let path, let seconds):
            return "E2E driver socket did not appear at \(path) within \(String(format: "%.1fs", seconds))"
        case .unsafeProcessOwnership(let pid, let scratch):
            return "Refusing to signal PID \(pid): argv does not contain scratch path \(scratch)"
        case .bookHashMismatch(let violations):
            let lines = violations.map { v in
                "  \(v.path): expected \(v.expectedSHA256), actual \(v.actualSHA256 ?? "<missing>")"
            }
            return "Book file bytes changed during run:\n" + lines.joined(separator: "\n")
        }
    }
}

/// Protocol for isolated app lifecycle management so `FlowRunner` can be unit-tested without launching macOS apps.
public protocol AppLauncher: Sendable {
    func prepareSession(
        label: String,
        book: CorpusBook?,
        corpusRoot: String,
        storage: StorageMode
    ) throws -> IsolatedSession

    func launch(
        session: inout IsolatedSession,
        clearState: Bool,
        arguments: [String],
        env: [String: String]
    ) throws -> E2EDriver

    func stop(session: inout IsolatedSession, driver: E2EDriver?) throws

    func verifyBookHashes(session: IsolatedSession) throws -> BookHashCheckResult

    func refreshBookHash(session: inout IsolatedSession, bookPath: String) throws

    func stageAdditionalBook(session: inout IsolatedSession, sourcePath: String) throws -> String

    func cleanup(session: IsolatedSession, keepEvidence: Bool)

    func setAsyncCleanup(_ enabled: Bool)

    func waitForPendingCleanups()
}

public extension AppLauncher {
    func setAsyncCleanup(_ enabled: Bool) {}

    func waitForPendingCleanups() {}

    func stageAdditionalBook(session: inout IsolatedSession, sourcePath: String) throws -> String {
        let fm = FileManager.default
        let extraDir = session.booksDir + "/extra"
        try fm.createDirectory(atPath: extraDir, withIntermediateDirectories: true)
        let fileName = URL(fileURLWithPath: sourcePath).lastPathComponent
        let destPath = extraDir + "/" + fileName
        if !fm.fileExists(atPath: destPath) {
            try fm.copyItem(atPath: sourcePath, toPath: destPath)
        }
        session.trackedBookHashes[destPath] = try BookHasher.sha256(at: destPath)
        return destPath
    }
}

/// Computes a deterministic SHA-256 hex digest for either a file or a directory package (e.g. `.reader`).
public enum BookHasher {
    public static func sha256(at path: String) throws -> String {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT), userInfo: [
                NSLocalizedDescriptionKey: "Book path does not exist: \(path)",
            ])
        }
        if !isDir.boolValue {
            return try SHA256.hex(fileAt: URL(fileURLWithPath: path))
        }
        let baseURL = URL(fileURLWithPath: path).standardizedFileURL
        guard let enumerator = FileManager.default.enumerator(
            at: baseURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: []
        ) else {
            return SHA256.hex(Data())
        }
        var entries: [(rel: String, url: URL)] = []
        for case let fileURL as URL in enumerator {
            let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { continue }
            let rel = fileURL.path.replacingOccurrences(of: baseURL.path + "/", with: "")
            entries.append((rel: rel, url: fileURL))
        }
        entries.sort { $0.rel < $1.rel }
        var manifest = Data()
        for entry in entries {
            let fileHash = try SHA256.hex(fileAt: entry.url)
            manifest.append(Data("\(entry.rel):\(fileHash)\n".utf8))
        }
        return SHA256.hex(manifest)
    }
}

/// Real isolated macOS app launcher following spec §4 and `Scripts/lib/isolate.sh`.
public final class IsolatedAppLauncher: AppLauncher, @unchecked Sendable {
    public let appBundlePath: String
    public let tmpRoot: String
    public let enableMallocStackLogging: Bool
    public let socketStartupTimeoutSeconds: Double
    private let asyncCleanupLock = NSLock()
    private var asyncCleanupEnabled = false
    private let cleanupQueue = DispatchQueue(label: "com.reader.e2e.cleanup", qos: .utility, attributes: .concurrent)
    private let cleanupGroup = DispatchGroup()

    public init(
        appBundlePath: String,
        tmpRoot: String = ProcessInfo.processInfo.environment["READER_QA_TMP_ROOT"] ?? "/private/tmp",
        enableMallocStackLogging: Bool = true,
        socketStartupTimeoutSeconds: Double = 20.0
    ) {
        self.appBundlePath = appBundlePath
        self.tmpRoot = tmpRoot
        self.enableMallocStackLogging = enableMallocStackLogging
        self.socketStartupTimeoutSeconds = socketStartupTimeoutSeconds
    }

    public func prepareSession(
        label: String,
        book: CorpusBook?,
        corpusRoot: String,
        storage: StorageMode
    ) throws -> IsolatedSession {
        let fm = FileManager.default
        let stamp = Self.timestampStamp()
        let safeLabel = label.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "-", options: .regularExpression)
        // Keep scratchDir short so `<scratchDir>/e2e.sock` stays well within macOS's 103-byte sockaddr_un.sun_path limit.
        let shortLabel = String(safeLabel.prefix(20))
        let uniqueSuffix = String(UUID().uuidString.prefix(6))
        let dirName = "r-e2e-\(shortLabel)-\(stamp)-\(uniqueSuffix)"
        let rawScratch = URL(fileURLWithPath: tmpRoot).appendingPathComponent(dirName)
        try fm.createDirectory(at: rawScratch, withIntermediateDirectories: true)
        let scratchDir = Self.canonicalRealPath(rawScratch.path)

        let bundleID = "com.reader.Reader.e2e.\(shortLabel).\(stamp).\(uniqueSuffix)"
        let homeDir = scratchDir + "/home"
        let supportDir = scratchDir + "/support"
        let cachesDir = scratchDir + "/caches"
        let tmpDir = scratchDir + "/tmp"
        let booksDir = scratchDir + "/books"
        let logPath = scratchDir + "/app.log"
        let metricsPath = scratchDir + "/metrics.jsonl"
        let socketPath = scratchDir + "/e2e.sock"

        for dir in [homeDir, supportDir, cachesDir, tmpDir, booksDir] {
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }
        fm.createFile(atPath: logPath, contents: Data())

        var vaultDir: String?
        var primaryBookPath: String?
        var trackedHashes: [String: String] = [:]

        if let book {
            let sourcePath = book.resolvedPath(corpusRoot: corpusRoot)
            let fileName = URL(fileURLWithPath: sourcePath).lastPathComponent
            let destPath: String

            switch storage {
            case .sidecar:
                destPath = booksDir + "/" + fileName
                try fm.copyItem(atPath: sourcePath, toPath: destPath)

            case .fallback:
                let roDir = booksDir + "/readonly"
                try fm.createDirectory(atPath: roDir, withIntermediateDirectories: true)
                destPath = roDir + "/" + fileName
                try fm.copyItem(atPath: sourcePath, toPath: destPath)
                // Make the parent directory read-only so Reader falls back to Application Support.
                try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: roDir)

            case .vault:
                let vRoot = scratchDir + "/vault"
                let obsidianDir = vRoot + "/.obsidian"
                let bookFolder = vRoot + "/" + URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
                let notesFolder = bookFolder + "/notes"
                try fm.createDirectory(atPath: obsidianDir, withIntermediateDirectories: true)
                try fm.createDirectory(atPath: notesFolder, withIntermediateDirectories: true)
                destPath = bookFolder + "/" + fileName
                try fm.copyItem(atPath: sourcePath, toPath: destPath)
                vaultDir = vRoot
            }

            primaryBookPath = destPath
            trackedHashes[destPath] = try BookHasher.sha256(at: destPath)
        }

        return IsolatedSession(
            scratchDir: scratchDir,
            bundleID: bundleID,
            homeDir: homeDir,
            supportDir: supportDir,
            cachesDir: cachesDir,
            tmpDir: tmpDir,
            booksDir: booksDir,
            vaultDir: vaultDir,
            logPath: logPath,
            metricsPath: metricsPath,
            socketPath: socketPath,
            primaryBookPath: primaryBookPath,
            trackedBookHashes: trackedHashes,
            pid: nil
        )
    }

    public func launch(
        session: inout IsolatedSession,
        clearState: Bool,
        arguments: [String],
        env: [String: String]
    ) throws -> E2EDriver {
        let fm = FileManager.default
        guard fm.fileExists(atPath: appBundlePath) else {
            throw LauncherError.missingAppBundle(appBundlePath)
        }

        if clearState {
            for dir in [session.homeDir, session.supportDir, session.cachesDir, session.tmpDir] {
                if fm.fileExists(atPath: dir) {
                    try? fm.removeItem(atPath: dir)
                }
                try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            }
        }

        // Always remove stale socket before launch.
        if fm.fileExists(atPath: session.socketPath) {
            try? fm.removeItem(atPath: session.socketPath)
        }

        // Copy app bundle inside scratch directory so argv ALWAYS contains scratchDir (spec §4).
        // Prefer atomic APFS clonefile(2) so 10 parallel workers do not copy ~90 MB x 180 files concurrently.
        let scratchApp = session.scratchDir + "/Reader.app"
        if !fm.fileExists(atPath: scratchApp) {
            if Darwin.clonefile(appBundlePath, scratchApp, 0) != 0 {
                try fm.copyItem(atPath: appBundlePath, toPath: scratchApp)
            }
        }
        let executablePath = scratchApp + "/Contents/MacOS/Reader"
        guard fm.isExecutableFile(atPath: executablePath) else {
            throw LauncherError.appExecutableNotFound(executablePath)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = ["-ApplePersistenceIgnoreState", "YES"] + arguments

        var childEnv = ProcessInfo.processInfo.environment
        childEnv["HOME"] = session.homeDir
        childEnv["CFFIXED_USER_HOME"] = session.homeDir
        childEnv["READER_QA_ROOT"] = session.scratchDir
        childEnv["READER_QA_SUPPORT"] = session.supportDir
        childEnv["READER_QA_CACHES"] = session.cachesDir
        childEnv["TMPDIR"] = session.tmpDir + "/"
        childEnv["READER_TEST_MODE"] = "1"
        childEnv["READER_E2E_SOCKET"] = session.socketPath
        childEnv["READER_TEST_METRICS"] = session.metricsPath
        if enableMallocStackLogging {
            childEnv["MallocStackLogging"] = "1"
        }
        for (k, v) in env {
            if k == "MallocStackLogging" && (v == "0" || v.isEmpty || v.lowercased() == "false") {
                childEnv.removeValue(forKey: "MallocStackLogging")
            } else {
                childEnv[k] = v
            }
        }
        process.environment = childEnv

        if !fm.fileExists(atPath: session.logPath) {
            fm.createFile(atPath: session.logPath, contents: Data())
        }
        if let logHandle = FileHandle(forWritingAtPath: session.logPath) {
            logHandle.seekToEndOfFile()
            process.standardOutput = logHandle
            process.standardError = logHandle
        }

        do {
            try process.run()
        } catch {
            throw LauncherError.launchFailed(error.localizedDescription)
        }

        let pid = process.processIdentifier
        session.pid = pid

        // Wait until the socket appears or the process exits.
        let deadline = Date().addingTimeInterval(socketStartupTimeoutSeconds)
        while Date() < deadline {
            if fm.fileExists(atPath: session.socketPath) {
                return SocketE2EDriver(socketPath: session.socketPath)
            }
            if !process.isRunning {
                throw LauncherError.launchFailed("Reader process \(pid) exited early with status \(process.terminationStatus)")
            }
            SystemRunnerClock.strictSleep(seconds: 0.004)
        }
        // A launch that never opened its socket must not outlive the run: the flow fails here, and
        // the copy it started used to stay behind as a PPID 1 orphan in /private/tmp.
        terminateOwnedProcess(pid: pid, scratchDir: session.scratchDir)
        session.pid = nil
        throw LauncherError.socketDidNotAppear(path: session.socketPath, timeoutSeconds: socketStartupTimeoutSeconds)
    }

    public func stop(session: inout IsolatedSession, driver: E2EDriver?) throws {
        if let driver {
            _ = try? driver.quit()
        }
        guard let pid = session.pid else { return }
        defer { session.pid = nil }

        // Wait up to 5 seconds for graceful exit after quit command.
        let graceDeadline = Date().addingTimeInterval(5.0)
        while Date() < graceDeadline && isProcessAlive(pid) {
            SystemRunnerClock.strictSleep(seconds: 0.01)
        }

        guard isProcessAlive(pid) else { return }

        // Safety invariant (spec §4): only signal PIDs whose argv contains our scratch path.
        guard processOwnsScratch(pid: pid, scratchDir: session.scratchDir) else {
            throw LauncherError.unsafeProcessOwnership(pid: pid, scratchDir: session.scratchDir)
        }
        Darwin.kill(pid, SIGTERM)

        let termDeadline = Date().addingTimeInterval(5.0)
        while Date() < termDeadline && isProcessAlive(pid) {
            SystemRunnerClock.strictSleep(seconds: 0.05)
        }
        if isProcessAlive(pid) && processOwnsScratch(pid: pid, scratchDir: session.scratchDir) {
            Darwin.kill(pid, SIGKILL)
        }
    }

    public func verifyBookHashes(session: IsolatedSession) throws -> BookHashCheckResult {
        var violations: [BookHashViolation] = []
        for (path, expected) in session.trackedBookHashes.sorted(by: { $0.key < $1.key }) {
            let actual = try? BookHasher.sha256(at: path)
            if actual != expected {
                violations.append(BookHashViolation(path: path, expectedSHA256: expected, actualSHA256: actual))
            }
        }
        return BookHashCheckResult(checkedCount: session.trackedBookHashes.count, violations: violations)
    }

    public func refreshBookHash(session: inout IsolatedSession, bookPath: String) throws {
        session.trackedBookHashes[bookPath] = try BookHasher.sha256(at: bookPath)
    }

    public func setAsyncCleanup(_ enabled: Bool) {
        asyncCleanupLock.lock()
        asyncCleanupEnabled = enabled
        asyncCleanupLock.unlock()
    }

    public func cleanup(session: IsolatedSession, keepEvidence: Bool) {
        // stop() clears session.pid once the app is gone; a pid still set here means stop() threw or
        // was skipped, so end the scratch copy synchronously before scheduling disk/LaunchServices cleanup.
        if let pid = session.pid {
            terminateOwnedProcess(pid: pid, scratchDir: session.scratchDir)
        }
        let bundleID = session.bundleID
        let scratchDir = session.scratchDir
        let booksDir = session.booksDir
        let runCleanup = { [self] in
            cleanBundleState(bundleID: bundleID)
            unregisterScratchApp(scratchDir: scratchDir)
            guard !keepEvidence else { return }
            restoreWritablePermissions(under: booksDir)
            try? FileManager.default.removeItem(atPath: scratchDir)
        }

        asyncCleanupLock.lock()
        let isAsync = asyncCleanupEnabled
        asyncCleanupLock.unlock()

        if isAsync {
            cleanupGroup.enter()
            cleanupQueue.async { [self] in
                defer { cleanupGroup.leave() }
                runCleanup()
            }
        } else {
            runCleanup()
        }
    }

    public func waitForPendingCleanups() {
        cleanupGroup.wait()
    }

    // MARK: - Safety Helpers

    /// Verifies that `pid` is alive and its command line contains `scratchDir` (matching `reader_iso_owns`).
    public func processOwnsScratch(pid: Int32, scratchDir: String) -> Bool {
        guard pid > 0, !scratchDir.isEmpty else { return false }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-p", String(pid), "-o", "command="]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard let command = String(data: data, encoding: .utf8) else { return false }
            return Self.command(command, containsScratch: scratchDir)
        } catch {
            return false
        }
    }

    /// SIGTERM, then SIGKILL after 5 s, and only for a pid whose argv contains our scratch path.
    private func terminateOwnedProcess(pid: Int32, scratchDir: String) {
        guard isProcessAlive(pid), processOwnsScratch(pid: pid, scratchDir: scratchDir) else { return }
        Darwin.kill(pid, SIGTERM)
        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline && isProcessAlive(pid) {
            SystemRunnerClock.strictSleep(seconds: 0.05)
        }
        if isProcessAlive(pid) && processOwnsScratch(pid: pid, scratchDir: scratchDir) {
            Darwin.kill(pid, SIGKILL)
        }
    }

    /// scratchDir is canonical (`/private/tmp/r-e2e-…`), but ps reports the path the process was
    /// exec'd under, which on macOS is often the `/tmp` symlink form. Accept either spelling of the
    /// same unique scratch folder.
    static func command(_ command: String, containsScratch scratchDir: String) -> Bool {
        guard !scratchDir.isEmpty else { return false }
        var forms = [scratchDir]
        for (canonical, alias) in [("/private/tmp/", "/tmp/"), ("/private/var/", "/var/"), ("/private/etc/", "/etc/")] {
            if scratchDir.hasPrefix(canonical) {
                forms.append(alias + scratchDir.dropFirst(canonical.count))
            } else if scratchDir.hasPrefix(alias) {
                forms.append(canonical + scratchDir.dropFirst(alias.count))
            }
        }
        return forms.contains { command.contains($0) }
    }

    private func isProcessAlive(_ pid: Int32) -> Bool {
        if Darwin.kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    private func restoreWritablePermissions(under directory: String) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(atPath: directory) else { return }
        _ = try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory)
        while let rel = enumerator.nextObject() as? String {
            let full = directory + "/" + rel
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue {
                _ = try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: full)
            }
        }
    }

    static let lsregisterPath =
        "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    /// Launching the scratch copy registers it with LaunchServices. Deleting the scratch folder does
    /// not remove that record, so every launch used to leave one behind; with ~1,900 stale records on
    /// the CI Mac mini, cold launch slowed by ~70 ms. Unregister the copy before it is deleted
    /// (and even when evidence is kept, since nothing launches it again).
    private func unregisterScratchApp(scratchDir: String) {
        guard !scratchDir.isEmpty,
              FileManager.default.isExecutableFile(atPath: Self.lsregisterPath) else { return }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: Self.lsregisterPath)
        proc.arguments = ["-u", scratchDir + "/Reader.app"]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        guard (try? proc.run()) != nil else { return }
        proc.waitUntilExit()
    }

    private func cleanBundleState(bundleID: String) {
        guard !bundleID.isEmpty else { return }
        let realHome = NSHomeDirectory()
        let fm = FileManager.default
        let plistPath = "\(realHome)/Library/Preferences/\(bundleID).plist"
        if fm.fileExists(atPath: plistPath) {
            let defaults = Process()
            defaults.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
            defaults.arguments = ["delete", bundleID]
            defaults.standardOutput = Pipe()
            defaults.standardError = Pipe()
            try? defaults.run()
            defaults.waitUntilExit()
        }

        let paths = [
            plistPath,
            "\(realHome)/Library/Preferences/\(bundleID).plist.lockfile",
            "\(realHome)/Library/Saved Application State/\(bundleID).savedState",
            "\(realHome)/Library/Caches/\(bundleID)",
            "\(realHome)/Library/HTTPStorages/\(bundleID)",
        ]
        for path in paths where fm.fileExists(atPath: path) {
            try? fm.removeItem(atPath: path)
        }
    }

    private static func timestampStamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "\(formatter.string(from: Date()))-\(ProcessInfo.processInfo.processIdentifier)"
    }

    private static func canonicalRealPath(_ path: String) -> String {
        if let resolved = Darwin.realpath(path, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }
}
