import Darwin
import Foundation
import ReaderCore
import ReaderSecrets

/// Time source injected via `AppEnvironment`.
/// Timers stay real in both live and test modes; tests wait on readiness signals.
struct AppClock: Sendable {
    let now: @Sendable () -> Date
    let monotonicNanoseconds: @Sendable () -> UInt64

    static let live = AppClock(
        now: { Date() },
        monotonicNanoseconds: ReaderSignalClock.continuousNanoseconds
    )
}

/// File-backed `AISettings` store bound to one `FileSystem` and `settings.json` path.
final class AppSettingsStore: @unchecked Sendable {
    private let fs: FileSystem
    let settingsFile: String
    private let lock = NSLock()
    private var cached: AISettings?

    init(fs: FileSystem, settingsFile: String) {
        self.fs = fs
        self.settingsFile = settingsFile
    }

    func load() -> AISettings {
        lock.lock()
        if let cached {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let decoded: AISettings
        if let data = try? fs.read(settingsFile),
           let settings = try? JSONDecoder().decode(AISettings.self, from: data) {
            decoded = settings
        } else {
            decoded = .default
        }
        lock.lock()
        cached = decoded
        lock.unlock()
        return decoded
    }

    func save(_ settings: AISettings) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(settings) else { return }
        try? fs.createDirectory(Paths.parent(settingsFile))
        try? fs.write(settingsFile, data)
        lock.lock()
        cached = settings
        lock.unlock()
        if Thread.isMainThread {
            NotificationCenter.default.post(name: SettingsStore.didChangeNotification, object: nil)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: SettingsStore.didChangeNotification, object: nil)
            }
        }
    }

    func invalidateCache() {
        lock.lock()
        cached = nil
        lock.unlock()
    }
}

/// Process-wide dependency container for the macOS app (testing spec §7.3).
/// Configured once in `main.swift` before `NSApplication` starts and never replaced afterward.
struct AppEnvironment {
    let isTestMode: Bool
    let fs: FileSystem
    let paths: AppPathSet
    let settings: AppSettingsStore
    let secrets: SecretStore
    let http: HTTPTransport
    let commands: CommandRunning
    let makeCommandRunner: () -> CommandRunning
    let updater: UpdaterPolicy
    let sync: SyncPolicy
    let tts: TTSPolicy
    let clock: AppClock
    let signals: ReaderSignalLog
    let allowsCLIDiscovery: Bool
    let showsWelcomeOnEmptyLaunch: Bool
    let showsFirstRunTips: Bool

    #if DEBUG
    /// Test-mode handles exposed for hosted `ReaderAppTests` (nil in live mode).
    let inMemorySecretBackend: InMemorySecretBackend?
    let fakeHTTPTransport: FakeAITransport?
    let fakeCommandRunner: FakeCommandRunner?
    #endif

    private static let stateLock = NSLock()
    private static var _current: AppEnvironment?

    /// The process environment configured at launch.
    static var current: AppEnvironment {
        stateLock.lock()
        if let existing = _current {
            stateLock.unlock()
            return existing
        }
        stateLock.unlock()

        let fallback = live
        stateLock.lock()
        if _current == nil {
            _current = fallback
        }
        let resolved = _current ?? fallback
        stateLock.unlock()
        return resolved
    }

    /// Reproduces the live app configuration (local disk, Keychain, URLSession, real subprocesses).
    static var live: AppEnvironment {
        makeLive(paths: defaultLivePaths(), signalsFilePath: nil)
    }

    /// Installs `environment` as `AppEnvironment.current` if not yet configured.
    /// Returns false if already configured (immutability invariant).
    @discardableResult
    static func configureOnce(_ environment: AppEnvironment) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard _current == nil else { return false }
        _current = environment
        return true
    }

    /// Called once at the very start of `main.swift` before `NSApplication` runs.
    /// In test mode (`READER_TEST_MODE=1`), fails closed to stderr and exits non-zero if
    /// scratch isolation variables are missing, invalid, or escape `READER_QA_ROOT`.
    static func bootstrapProcess(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        #if DEBUG
        let defaults = defaultLivePaths()
        let realHome = realUserHomeDirectory()
        do {
            let resolved = try ProcessEnvironmentResolver.resolve(
                environment: environment,
                defaultSupport: defaults.support,
                defaultCaches: defaults.caches,
                realHomeDirectory: realHome
            )
            let appEnv: AppEnvironment
            if resolved.isTestMode {
                appEnv = try makeTest(resolved: resolved)
            } else {
                appEnv = makeLive(
                    paths: resolved.paths,
                    signalsFilePath: resolved.signalsFilePath
                )
            }
            configureOnce(appEnv)
        } catch {
            fputs("Reader test mode error: \(error.localizedDescription)\n", stderr)
            fflush(stderr)
            exit(2)
        }
        #else
        configureOnce(makeLive())
        #endif
    }

    static func makeLive(
        paths: AppPathSet = defaultLivePaths(),
        signalsFilePath: String? = nil
    ) -> AppEnvironment {
        let fs = LocalFileSystem()
        #if DEBUG
        return AppEnvironment(
            isTestMode: false,
            fs: fs,
            paths: paths,
            settings: AppSettingsStore(fs: fs, settingsFile: paths.settingsFile),
            secrets: SecretStore.shared,
            http: URLSessionTransport(),
            commands: ProcessCommandRunner(),
            makeCommandRunner: { ProcessCommandRunner() },
            updater: .live,
            sync: .live,
            tts: .live,
            clock: .live,
            signals: ReaderSignalLog(filePath: signalsFilePath, maxEntries: 256),
            allowsCLIDiscovery: true,
            showsWelcomeOnEmptyLaunch: true,
            showsFirstRunTips: true,
            inMemorySecretBackend: nil,
            fakeHTTPTransport: nil,
            fakeCommandRunner: nil
        )
        #else
        return AppEnvironment(
            isTestMode: false,
            fs: fs,
            paths: paths,
            settings: AppSettingsStore(fs: fs, settingsFile: paths.settingsFile),
            secrets: SecretStore.shared,
            http: URLSessionTransport(),
            commands: ProcessCommandRunner(),
            makeCommandRunner: { ProcessCommandRunner() },
            updater: .live,
            sync: .live,
            tts: .live,
            clock: .live,
            signals: ReaderSignalLog(filePath: signalsFilePath, maxEntries: 256),
            allowsCLIDiscovery: true,
            showsWelcomeOnEmptyLaunch: true,
            showsFirstRunTips: true
        )
        #endif
    }

    #if DEBUG
    static func makeTest(resolved: ResolvedProcessEnvironment) throws -> AppEnvironment {
        let fs = LocalFileSystem()
        try fs.createDirectory(resolved.paths.support)
        try fs.createDirectory(resolved.paths.caches)

        let secretBackend = InMemorySecretBackend(
            service: Bundle.main.bundleIdentifier ?? "com.reader.Reader.test"
        )
        let secretStore = SecretStore(backend: secretBackend, legacyAccounts: [])

        let fakeHTTP = FakeAITransport()
        let fakeCommands = FakeCommandRunner()
        if let scriptPath = resolved.aiScriptPath {
            let script = try TestAIScript.load(from: scriptPath, fs: fs)
            fakeHTTP.loadScript(script.http, defaultStub: script.defaultHTTP)
            fakeCommands.loadScript(script.commands, defaultStub: script.defaultCommand)
        }

        return AppEnvironment(
            isTestMode: true,
            fs: fs,
            paths: resolved.paths,
            settings: AppSettingsStore(fs: fs, settingsFile: resolved.paths.settingsFile),
            secrets: secretStore,
            http: fakeHTTP,
            commands: fakeCommands,
            makeCommandRunner: { fakeCommands },
            updater: resolved.updater,
            sync: resolved.sync,
            tts: resolved.tts,
            clock: .live,
            signals: ReaderSignalLog(filePath: resolved.signalsFilePath, maxEntries: nil),
            allowsCLIDiscovery: resolved.allowsCLIDiscovery,
            showsWelcomeOnEmptyLaunch: resolved.showsWelcomeOnEmptyLaunch,
            showsFirstRunTips: resolved.showsFirstRunTips,
            inMemorySecretBackend: secretBackend,
            fakeHTTPTransport: fakeHTTP,
            fakeCommandRunner: fakeCommands
        )
    }
    #endif

    /// Ensures the support and caches directories exist on disk before access.
    func ensureDirectory(_ path: String) -> String {
        try? fs.createDirectory(path)
        return path
    }

    private static func defaultLivePaths() -> AppPathSet {
        let fm = FileManager.default
        let support = (fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true))
            .appendingPathComponent("Reader", isDirectory: true)
            .path
        let caches = (fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches", isDirectory: true))
            .appendingPathComponent("Reader", isDirectory: true)
            .path
        return AppPathSet(support: support, caches: caches)
    }

    #if DEBUG
    private static func realUserHomeDirectory() -> String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            let path = String(cString: dir)
            if !path.isEmpty { return path }
        }
        return FileManager.default.homeDirectoryForCurrentUser.path
    }
    #endif
}

extension ReaderSignals {
    /// Records the signal to `AppEnvironment.current.signals` (and `$READER_TEST_SIGNALS` if set)
    /// and posts the corresponding `Notification` on `NotificationCenter.default`.
    @discardableResult
    static func emit(
        _ name: Notification.Name,
        object: Any? = nil,
        document: String? = nil,
        info: [String: String] = [:]
    ) -> ReaderSignalEvent {
        post(
            name,
            object: object,
            document: document,
            info: info,
            log: AppEnvironment.current.signals
        )
    }
}
