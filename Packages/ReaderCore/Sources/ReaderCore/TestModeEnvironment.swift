import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Resolved application support and cache directories.
public struct AppPathSet: Equatable, Sendable {
    public let support: String
    public let caches: String

    public init(support: String, caches: String) {
        self.support = support
        self.caches = caches
    }

    public var settingsFile: String { Paths.join(support, "settings.json") }
    public var indexFile: String { Paths.join(support, "index.json") }
}

/// Self-updater behavior for the current process.
public enum UpdaterPolicy: Equatable, Sendable {
    case live
    case disabled
}

/// Sync engine behavior for the current process.
public enum SyncPolicy: Equatable, Sendable {
    case live
    case disabled
    case testServer(URL)
}

/// Read Aloud TTS backend policy for the current process.
public enum TTSPolicy: Equatable, Sendable {
    case live
    case systemOnly
    case kokoro(modelsDirectory: String)
}

#if DEBUG
/// Result of resolving process environment variables into app runtime policies and paths.
public struct ResolvedProcessEnvironment: Equatable, Sendable {
    public let isTestMode: Bool
    public let paths: AppPathSet
    public let updater: UpdaterPolicy
    public let sync: SyncPolicy
    public let tts: TTSPolicy
    public let signalsFilePath: String?
    public let aiScriptPath: String?
    public let allowsCLIDiscovery: Bool
    public let showsWelcomeOnEmptyLaunch: Bool
    public let showsFirstRunTips: Bool

    public init(
        isTestMode: Bool,
        paths: AppPathSet,
        updater: UpdaterPolicy,
        sync: SyncPolicy,
        tts: TTSPolicy,
        signalsFilePath: String?,
        aiScriptPath: String?,
        allowsCLIDiscovery: Bool,
        showsWelcomeOnEmptyLaunch: Bool,
        showsFirstRunTips: Bool
    ) {
        self.isTestMode = isTestMode
        self.paths = paths
        self.updater = updater
        self.sync = sync
        self.tts = tts
        self.signalsFilePath = signalsFilePath
        self.aiScriptPath = aiScriptPath
        self.allowsCLIDiscovery = allowsCLIDiscovery
        self.showsWelcomeOnEmptyLaunch = showsWelcomeOnEmptyLaunch
        self.showsFirstRunTips = showsFirstRunTips
    }
}

/// Fail-closed validation errors when `READER_TEST_MODE=1` is active.
public enum TestModeEnvironmentError: Error, Equatable, LocalizedError, CustomStringConvertible, Sendable {
    case missingRoot
    case rootNotAbsolute(String)
    case rootDoesNotExist(String)
    case rootInsideUserLibrary(root: String, library: String)
    case rootIsFilesystemRoot
    case missingSupport
    case supportNotAbsolute(String)
    case supportOutsideRoot(support: String, root: String)
    case missingCaches
    case cachesNotAbsolute(String)
    case cachesOutsideRoot(caches: String, root: String)
    case invalidSyncURL(String)
    case invalidKokoroModelsDirectory(String)

    public var description: String {
        switch self {
        case .missingRoot:
            return "READER_TEST_MODE=1 requires READER_QA_ROOT to be set to an existing scratch directory."
        case .rootNotAbsolute(let value):
            return "READER_QA_ROOT must be an absolute path, got '\(value)'."
        case .rootDoesNotExist(let value):
            return "READER_QA_ROOT must point to an existing directory, but '\(value)' does not exist or is not a directory."
        case .rootInsideUserLibrary(let root, let library):
            return "READER_QA_ROOT ('\(root)') must not reside inside the user's Library directory ('\(library)')."
        case .rootIsFilesystemRoot:
            return "READER_QA_ROOT must not be '/'."
        case .missingSupport:
            return "READER_TEST_MODE=1 requires READER_QA_SUPPORT to be set inside READER_QA_ROOT."
        case .supportNotAbsolute(let value):
            return "READER_QA_SUPPORT must be an absolute path, got '\(value)'."
        case .supportOutsideRoot(let support, let root):
            return "READER_QA_SUPPORT ('\(support)') must resolve inside READER_QA_ROOT ('\(root)')."
        case .missingCaches:
            return "READER_TEST_MODE=1 requires READER_QA_CACHES to be set inside READER_QA_ROOT."
        case .cachesNotAbsolute(let value):
            return "READER_QA_CACHES must be an absolute path, got '\(value)'."
        case .cachesOutsideRoot(let caches, let root):
            return "READER_QA_CACHES ('\(caches)') must resolve inside READER_QA_ROOT ('\(root)')."
        case .invalidSyncURL(let value):
            return "READER_TEST_SYNC_URL must be a valid http/https URL, got '\(value)'."
        case .invalidKokoroModelsDirectory(let value):
            return "READER_TEST_KOKORO_MODELS must point to an existing directory, got '\(value)'."
        }
    }

    public var errorDescription: String? { description }
}

/// Pure, testable resolver for live vs test-mode environment variables and path containment.
public enum ProcessEnvironmentResolver {
    public static let testModeKey = "READER_TEST_MODE"
    public static let qaRootKey = "READER_QA_ROOT"
    public static let qaSupportKey = "READER_QA_SUPPORT"
    public static let qaCachesKey = "READER_QA_CACHES"
    public static let qaPerPidKey = "READER_QA_PER_PID"
    public static let testSyncURLKey = "READER_TEST_SYNC_URL"
    public static let testKokoroModelsKey = "READER_TEST_KOKORO_MODELS"
    public static let testAIScriptKey = "READER_TEST_AI_SCRIPT"
    public static let testSignalsKey = "READER_TEST_SIGNALS"

    public static func resolve(
        environment: [String: String],
        defaultSupport: String,
        defaultCaches: String,
        realHomeDirectory: String,
        pathExists: (String) -> Bool = defaultPathExists,
        isDirectory: (String) -> Bool = defaultIsDirectory,
        resolveSymlink: (String) -> String = defaultResolveSymlink
    ) throws -> ResolvedProcessEnvironment {
        let isTestMode = environment[testModeKey] == "1"
        let signalsFile = nonEmpty(environment[testSignalsKey])

        if !isTestMode {
            let support = nonEmpty(environment[qaSupportKey]) ?? defaultSupport
            let caches = nonEmpty(environment[qaCachesKey]) ?? defaultCaches
            return ResolvedProcessEnvironment(
                isTestMode: false,
                paths: AppPathSet(support: support, caches: caches),
                updater: .live,
                sync: .live,
                tts: .live,
                signalsFilePath: signalsFile,
                aiScriptPath: nil,
                allowsCLIDiscovery: true,
                showsWelcomeOnEmptyLaunch: true,
                showsFirstRunTips: true
            )
        }

        guard let rawRoot = nonEmpty(environment[qaRootKey]) else {
            throw TestModeEnvironmentError.missingRoot
        }
        guard rawRoot.hasPrefix("/") else {
            throw TestModeEnvironmentError.rootNotAbsolute(rawRoot)
        }
        let resolvedRoot = canonicalizePath(
            rawRoot,
            pathExists: pathExists,
            resolveSymlink: resolveSymlink
        )
        guard isDirectory(resolvedRoot) else {
            throw TestModeEnvironmentError.rootDoesNotExist(resolvedRoot)
        }
        guard resolvedRoot != "/" else {
            throw TestModeEnvironmentError.rootIsFilesystemRoot
        }

        let resolvedHome = canonicalizePath(
            realHomeDirectory,
            pathExists: pathExists,
            resolveSymlink: resolveSymlink
        )
        let realLibrary = Paths.join(resolvedHome, "Library")
        if isSameOrDescendant(resolvedRoot, of: realLibrary) {
            throw TestModeEnvironmentError.rootInsideUserLibrary(root: resolvedRoot, library: realLibrary)
        }

        guard let rawSupport = nonEmpty(environment[qaSupportKey]) else {
            throw TestModeEnvironmentError.missingSupport
        }
        guard rawSupport.hasPrefix("/") else {
            throw TestModeEnvironmentError.supportNotAbsolute(rawSupport)
        }
        let resolvedSupport = canonicalizePath(
            rawSupport,
            pathExists: pathExists,
            resolveSymlink: resolveSymlink
        )
        guard isSameOrDescendant(resolvedSupport, of: resolvedRoot) else {
            throw TestModeEnvironmentError.supportOutsideRoot(support: resolvedSupport, root: resolvedRoot)
        }

        guard let rawCaches = nonEmpty(environment[qaCachesKey]) else {
            throw TestModeEnvironmentError.missingCaches
        }
        guard rawCaches.hasPrefix("/") else {
            throw TestModeEnvironmentError.cachesNotAbsolute(rawCaches)
        }
        let resolvedCaches = canonicalizePath(
            rawCaches,
            pathExists: pathExists,
            resolveSymlink: resolveSymlink
        )
        guard isSameOrDescendant(resolvedCaches, of: resolvedRoot) else {
            throw TestModeEnvironmentError.cachesOutsideRoot(caches: resolvedCaches, root: resolvedRoot)
        }

        let syncPolicy: SyncPolicy
        if let rawURL = nonEmpty(environment[testSyncURLKey]) {
            guard let url = URL(string: rawURL),
                  let scheme = url.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https"),
                  let host = url.host,
                  !host.isEmpty else {
                throw TestModeEnvironmentError.invalidSyncURL(rawURL)
            }
            syncPolicy = .testServer(url)
        } else {
            syncPolicy = .disabled
        }

        let ttsPolicy: TTSPolicy
        if let rawKokoro = nonEmpty(environment[testKokoroModelsKey]) {
            guard rawKokoro.hasPrefix("/") else {
                throw TestModeEnvironmentError.invalidKokoroModelsDirectory(rawKokoro)
            }
            let resolvedKokoro = canonicalizePath(
                rawKokoro,
                pathExists: pathExists,
                resolveSymlink: resolveSymlink
            )
            guard isDirectory(resolvedKokoro) else {
                throw TestModeEnvironmentError.invalidKokoroModelsDirectory(resolvedKokoro)
            }
            ttsPolicy = .kokoro(modelsDirectory: resolvedKokoro)
        } else {
            ttsPolicy = .systemOnly
        }

        let aiScript = nonEmpty(environment[testAIScriptKey])

        var finalSupport = resolvedSupport
        var finalCaches = resolvedCaches
        var finalSignals = signalsFile
        if environment[qaPerPidKey] == "1" {
            let pidTag = "pid-\(getpid())"
            finalSupport = Paths.join(resolvedSupport, pidTag)
            finalCaches = Paths.join(resolvedCaches, pidTag)
            if let sig = signalsFile {
                let sigName = URL(fileURLWithPath: sig).lastPathComponent
                finalSignals = Paths.join(Paths.parent(sig), "\(pidTag)-\(sigName)")
            }
        }

        return ResolvedProcessEnvironment(
            isTestMode: true,
            paths: AppPathSet(support: finalSupport, caches: finalCaches),
            updater: .disabled,
            sync: syncPolicy,
            tts: ttsPolicy,
            signalsFilePath: finalSignals,
            aiScriptPath: aiScript,
            allowsCLIDiscovery: false,
            showsWelcomeOnEmptyLaunch: false,
            showsFirstRunTips: false
        )
    }

    /// Resolves symlinks component-by-component so symlinks on any existing ancestor
    /// are expanded even when trailing leaf directories have not been created yet.
    public static func canonicalizePath(
        _ path: String,
        pathExists: (String) -> Bool = defaultPathExists,
        resolveSymlink: (String) -> String = defaultResolveSymlink
    ) -> String {
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        var current = "/"
        for component in components {
            if component == "." { continue }
            if component == ".." {
                current = Paths.parent(current)
                continue
            }
            let next = Paths.join(current, String(component))
            if pathExists(next) {
                current = Paths.normalize(resolveSymlink(next))
            } else {
                current = next
            }
        }
        return Paths.normalize(current)
    }

    /// True when `candidate` equals `ancestor` or lies strictly inside `ancestor`.
    public static func isSameOrDescendant(_ candidate: String, of ancestor: String) -> Bool {
        let normCandidate = Paths.normalize(candidate)
        let normAncestor = Paths.normalize(ancestor)
        if normCandidate == normAncestor { return true }
        let prefix = normAncestor == "/" ? "/" : normAncestor + "/"
        return normCandidate.hasPrefix(prefix)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    public static func defaultPathExists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    public static func defaultIsDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    public static func defaultResolveSymlink(_ path: String) -> String {
        if let resolved = realpath(path, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        return URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }
}
#endif
