import AppKit
import PDFKit
import ReaderCore
import ReaderSecrets

enum SettingsStore {
    static let didChangeNotification = Notification.Name("ReaderSettingsDidChange")

    static func load() -> AISettings {
        AppEnvironment.current.settings.load()
    }

    static func save(_ settings: AISettings) {
        AppEnvironment.current.settings.save(settings)
    }

    /// Detects installed AI CLIs (`agy`, `claude`, `codex`) and fills in missing or stale paths.
    /// If the current default provider is an API provider with no Keychain key (or a missing CLI),
    /// promotes the first available CLI (preferring `agy`) so models work out of the box.
    static func autoConfigureCLIsInBackground() {
        guard AppEnvironment.current.allowsCLIDiscovery else { return }
        Task.detached(priority: .utility) {
            let detected = CLIDiscoveryService.detectInstalled()
            await MainActor.run {
                let current = load()
                var updated = current
                CLIDiscoveryService.apply(
                    detected: detected,
                    to: &updated,
                    overwriteExisting: false,
                    promoteDefault: !CLIDiscoveryService.isProviderUsable(updated.defaultProvider, settings: updated)
                )
                if updated != current {
                    save(updated)
                }
            }
        }
    }
}

/// Centralized CLI path discovery & default-provider promotion shared by startup and Settings.
enum CLIDiscoveryService {
    struct DetectedCLIs: Sendable {
        var agy: String?
        var claude: String?
        var codex: String?

        var foundNames: [String] {
            [agy != nil ? "agy" : nil, claude != nil ? "claude" : nil, codex != nil ? "codex" : nil].compactMap { $0 }
        }
    }

    static func detectInstalled() -> DetectedCLIs {
        DetectedCLIs(
            agy: CLILocator.locate("agy"),
            claude: CLILocator.locate("claude"),
            codex: CLILocator.locate("codex")
        )
    }

    static func isProviderUsable(_ provider: ProviderID, settings: AISettings) -> Bool {
        let fm = FileManager.default
        switch provider {
        case .openai:
            return !(AppEnvironment.current.secrets.load(account: "openai")?.isEmpty ?? true)
        case .anthropic:
            return !(AppEnvironment.current.secrets.load(account: "anthropic")?.isEmpty ?? true)
        case .agyCLI:
            return settings.agyCLIPath.map { fm.isExecutableFile(atPath: $0) } ?? false
        case .claudeCLI:
            return settings.claudeCLIPath.map { fm.isExecutableFile(atPath: $0) } ?? false
        case .codexCLI:
            return settings.codexCLIPath.map { fm.isExecutableFile(atPath: $0) } ?? false
        }
    }

    static func apply(
        detected: DetectedCLIs,
        to settings: inout AISettings,
        overwriteExisting: Bool,
        promoteDefault: Bool
    ) {
        let fm = FileManager.default
        if overwriteExisting || (settings.agyCLIPath.map { !fm.isExecutableFile(atPath: $0) } ?? true) {
            settings.agyCLIPath = detected.agy
        }
        if overwriteExisting || (settings.claudeCLIPath.map { !fm.isExecutableFile(atPath: $0) } ?? true) {
            settings.claudeCLIPath = detected.claude
        }
        if overwriteExisting || (settings.codexCLIPath.map { !fm.isExecutableFile(atPath: $0) } ?? true) {
            settings.codexCLIPath = detected.codex
        }
        guard promoteDefault else { return }
        if let p = settings.agyCLIPath, fm.isExecutableFile(atPath: p) {
            settings.defaultProvider = .agyCLI
        } else if let p = settings.claudeCLIPath, fm.isExecutableFile(atPath: p) {
            settings.defaultProvider = .claudeCLI
        } else if let p = settings.codexCLIPath, fm.isExecutableFile(atPath: p) {
            settings.defaultProvider = .codexCLI
        }
    }
}

/// API keys. All of Reader's secrets share one keychain item that is read at most once per
/// launch (see `SecretStore`), so a new build asks for keychain access once, not once per key
/// and per read.
enum KeychainStore {
    static var service: String { AppEnvironment.current.secrets.service }

    static func load(account: String) -> String? {
        AppEnvironment.current.secrets.load(account: account)
    }

    static func lookup(account: String) -> SecretLookup {
        AppEnvironment.current.secrets.lookup(account: account)
    }

    /// Writes only when the value changed. Returns a line for the Settings status text, or nil
    /// when nothing was written.
    @discardableResult
    static func save(account: String, secret: String) -> String? {
        do {
            return try AppEnvironment.current.secrets.update(account: account, secret: secret) == .saved ? "Saved in Keychain" : nil
        } catch let error as SecretStoreError {
            return "Couldn't save to Keychain. \(error.message)"
        } catch {
            return "Couldn't save to Keychain."
        }
    }

    /// Removes the key. Leaves it alone when the keychain could not be read.
    @discardableResult
    static func delete(account: String) -> String? {
        do {
            return try AppEnvironment.current.secrets.remove(account: account) == .removed ? "Removed from Keychain" : nil
        } catch let error as SecretStoreError {
            return "Couldn't update Keychain. \(error.message)"
        } catch {
            return "Couldn't update Keychain."
        }
    }
}

enum CLILocator {
    /// Dock-launched apps do not see a login shell's PATH.
    static func locate(_ name: String) -> String? {
        guard AppEnvironment.current.allowsCLIDiscovery else { return nil }
        let home = NSHomeDirectory()
        let fm = FileManager.default
        var candidates: [String] = []
        if name == "claude" {
            candidates.append(contentsOf: ClaudeExecutable.searchPaths(home: home))
        }
        candidates.append(contentsOf: [
            home + "/.local/bin/\(name)",
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            home + "/.bun/bin/\(name)",
            home + "/.npm-global/bin/\(name)",
            home + "/.volta/bin/\(name)",
            home + "/.asdf/shims/\(name)",
            home + "/.fnm/current/bin/\(name)",
            home + "/.local/share/mise/shims/\(name)",
        ])
        let nvmRoot = home + "/.nvm/versions/node"
        if let versions = try? fm.contentsOfDirectory(atPath: nvmRoot) {
            for version in versions.sorted(by: { $0.localizedStandardCompare($1) == .orderedDescending }) {
                candidates.append(nvmRoot + "/\(version)/bin/\(name)")
            }
        }
        var seen = Set<String>()
        for path in candidates where seen.insert(path).inserted {
            if fm.isExecutableFile(atPath: path) {
                return path
            }
        }
        return loginCommand(name)
    }

    static func resolvedPath(override: String?, name: String) -> String? {
        guard AppEnvironment.current.allowsCLIDiscovery else {
            if let override, !override.isEmpty { return override }
            return nil
        }
        if let override, !override.isEmpty, FileManager.default.isExecutableFile(atPath: override) {
            return override
        }
        return locate(name)
    }

    static func loginCommand(_ name: String) -> String? {
        guard AppEnvironment.current.allowsCLIDiscovery else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", "command -v -- \"$1\"", "_", name]
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            return nil
        }
        var output = Data()
        let readerGroup = DispatchGroup()
        readerGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            output = pipe.fileHandleForReading.readDataToEndOfFile()
            readerGroup.leave()
        }
        if done.wait(timeout: .now() + 3) == .timedOut {
            if process.isRunning {
                let pid = process.processIdentifier
                process.terminate()
                if done.wait(timeout: .now() + 0.5) == .timedOut, pid > 0, process.isRunning {
                    kill(pid, SIGKILL)
                }
            }
            return nil
        }
        _ = readerGroup.wait(timeout: .now() + 1)
        let path = String(data: output, encoding: .utf8)?
            .split(whereSeparator: \.isNewline)
            .last
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        if let path, path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }
}

enum ReaderColor {
    static func nsColor(_ color: Int) -> NSColor {
        guard let rgb = HighlightPalette.rgb(color) else { return .systemYellow }
        return NSColor(calibratedRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
    }
}

struct SelectionContext: Equatable {
    var text: String
    var page: Int?
    var cfi: String?
    var section: String?
    var prefix: String
    var suffix: String
    var sentence: String
    var rects: [[Double]]
    /// Where the selection starts in the text Read Aloud plans from, when the document can say.
    var ttsStart: TTSTextPosition?
}

/// Target selected in the Ask AI picker. Eliminates magic `"tutor"` / `""` strings.
enum AskTarget: Hashable, Sendable {
    case tutor
    case provider(ProviderID)
}

enum AskMode: String, Hashable, CaseIterable, Sendable {
    case ask
    case tutor

    var label: String {
        switch self {
        case .ask: return "Ask"
        case .tutor: return "Tutor"
        }
    }
}

enum AskPhase: Equatable {
    case extractingBook
    case stagingWorkspace
    case running(providerLabel: String, activity: String?, startedAt: Date)
    case streaming(providerLabel: String, startedAt: Date)

    var startedAt: Date? {
        switch self {
        case .extractingBook, .stagingWorkspace: return nil
        case .running(_, _, let startedAt), .streaming(_, let startedAt): return startedAt
        }
    }

    var description: String {
        switch self {
        case .extractingBook:
            return "Extracting book text…"
        case .stagingWorkspace:
            return "Staging workspace…"
        case .running(let label, let activity, _):
            if let activity, !activity.isEmpty {
                return "\(label) · \(activity)"
            }
            return "Running \(label)…"
        case .streaming(let label, _):
            return "Streaming from \(label)…"
        }
    }
}

enum AskTurnStatus: Equatable {
    case inFlight(phase: AskPhase, partialText: String)
    case completed(text: String, provider: ProviderID?, providerLabel: String, elapsedSeconds: TimeInterval)
    case failed(diagnostic: AIErrorDiagnostic, partialText: String)
    case cancelled(partialText: String)
}

struct AskTurn: Identifiable, Equatable {
    let id: UUID
    let prompt: String
    let purpose: AIPurpose?
    let tutorCommand: TutorCommand?
    let createdAt: Date
    var status: AskTurnStatus

    var displayText: String {
        switch status {
        case .inFlight(_, let partial): return partial
        case .completed(let text, _, _, _): return text
        case .failed(let diagnostic, let partial): return partial.isEmpty ? diagnostic.headline : partial
        case .cancelled(let partial): return partial.isEmpty ? "Stopped." : partial
        }
    }
}

/// Non-destructive passage focus state for the Ask AI inspector.
enum AskFocusState: Equatable {
    case none
    case active(focus: SelectionContext, pinned: Bool)
    case diverged(threadFocus: SelectionContext, pinned: Bool, liveSelection: SelectionContext)

    var activeFocus: SelectionContext? {
        switch self {
        case .none: return nil
        case .active(let focus, _): return focus
        case .diverged(let threadFocus, _, _): return threadFocus
        }
    }

    var isPinned: Bool {
        switch self {
        case .none: return false
        case .active(_, let pinned), .diverged(_, let pinned, _): return pinned
        }
    }
}

/// Exclusive state of an in-flight or finished word lookup popover.
/// Prevents impossible combinations such as `busy == true` alongside an error message.
enum LookupStatus: Equatable {
    case loading(providerLabel: String, startedAt: Date, preliminaryDefinition: String?)
    case cached(definition: String, explanation: String, providerLabel: String, sentenceDiffers: Bool)
    case ready(definition: String, explanation: String, providerLabel: String, fallbackFrom: String?)
    case failed(diagnostic: AIErrorDiagnostic, fallbackDefinition: String?)
}

/// Opt-in NotePopover suggestion state. Hidden when `settings.suggestedNotes == false`.
enum NoteSuggestionState: Equatable {
    case hidden
    case loading(providerLabel: String)
    case ready(draft: String, providerLabel: String)
    case failed(diagnostic: AIErrorDiagnostic)
}

/// Per-provider health state in Settings → AI Provider Health Matrix.
enum ProviderHealthState: Equatable {
    case unconfigured(reason: String)
    case configured(detail: String)
    case testing
    case verified(latencySeconds: TimeInterval, detail: String)
    case failed(diagnostic: AIErrorDiagnostic)
}

/// Mutually exclusive loaded document payload owned by `ReaderSession`.
/// Replaces independent `pdfDocument?`, `epub?`, `epubRoot?`, and `markdown?` optionals.
enum LoadedDocument {
    case pdf(PDFDocument)
    case epub(book: EPUBBook, root: URL)
    case markdown(MarkdownDocumentModel)
    case failed(kind: BookKind, message: String)
}

/// Capability protocol shared by all document pane view controllers so split-pane
/// operations remain polymorphic and extensible to future document renderers.
protocol ReadingPaneContent: NSViewController, TTSDocumentBridge {
    var publishesPosition: Bool { get set }
    var ownsFindSession: Bool { get set }
    var isFindVisible: Bool { get }
    func setPaneActive(_ active: Bool)
    func consumePendingJump()
    func publishCurrentPosition()
    func capturePositionForSave()
    func currentPosition() -> ReadingPosition
    func showInPane(_ position: ReadingPosition)
    func reveal(_ position: ReadingPosition)
    func applyDisplayMode()
    func actualSize()
    func zoomToFit()
    func fitWidth()
    func zoomIn()
    func zoomOut()
    func nextPage()
    func previousPage()
    func focusFind()
    func setFindCount(_ text: String)
    func findNext()
    func findPrevious()
    func refreshAnnotations()
    func setContactSheet(_ visible: Bool)
    func dismissFind()
    @discardableResult func dismissLookupIfShown() -> Bool
    func tearDown()
    func freezeLayout()
}

extension ReadingPaneContent {
    func capturePositionForSave() {}
    func tearDown() {}
    func freezeLayout() {}
    func refreshAnnotations() {}
}

extension PDFContainerViewController: ReadingPaneContent {}
extension WebDocumentContainerViewController: ReadingPaneContent {
    func zoomIn() { zoom(by: 1.15) }
    func zoomOut() { zoom(by: 1 / 1.15) }
    func findNext() { find(forward: true) }
    func findPrevious() { find(forward: false) }
}

struct LookupPresentation: Identifiable, Equatable {
    var id = UUID()
    var word: String
    var partOfSpeech: String
    var sentence: String
    var location: String
    var providerLabel: String
    var undo: WordUndo
    var status: LookupStatus
}

struct SearchHit: Identifiable, Equatable {
    var id: Int
    var page: Int
    var snippet: String
    var section: String
}

struct ShortcutRow: Identifiable {
    var id: String { title }
    var title: String
    var keys: String
}

enum ShortcutCatalog {
    static func current() -> [ShortcutRow] {
        var rows: [ShortcutRow] = []
        if let menu = NSApp.mainMenu { walk(menu, into: &rows) }
        rows.append(ShortcutRow(title: "Set a vim mark", keys: "m, then a key"))
        rows.append(ShortcutRow(title: "Jump to a mark", keys: "` or ', then the key"))
        rows.append(ShortcutRow(title: "Show marks", keys: "`, then ?"))
        rows.append(ShortcutRow(title: "Split the page", keys: "Ctrl-W, then v"))
        rows.append(ShortcutRow(title: "Close the pane", keys: "Ctrl-W, then q"))
        rows.append(ShortcutRow(title: "Jump back", keys: "`, then `"))
        rows.append(ShortcutRow(title: "Next search hit", keys: "n"))
        rows.append(ShortcutRow(title: "Previous search hit", keys: "N"))
        return rows
    }

    private static func walk(_ menu: NSMenu, into rows: inout [ShortcutRow]) {
        for item in menu.items {
            if let submenu = item.submenu {
                walk(submenu, into: &rows)
                continue
            }
            if item.isSeparatorItem || item.isHidden || item.isAlternate || item.keyEquivalent.isEmpty { continue }
            rows.append(ShortcutRow(title: item.title, keys: format(item)))
        }
    }

    private static func format(_ item: NSMenuItem) -> String {
        var prefix = ""
        let mask = item.keyEquivalentModifierMask
        if mask.contains(.control) { prefix += "⌃" }
        if mask.contains(.option) { prefix += "⌥" }
        if mask.contains(.shift) { prefix += "⇧" }
        if mask.contains(.command) { prefix += "⌘" }
        let key = item.keyEquivalent
        if key == String(UnicodeScalar(UInt32(NSDownArrowFunctionKey))!) { return prefix + "↓" }
        if key == String(UnicodeScalar(UInt32(NSUpArrowFunctionKey))!) { return prefix + "↑" }
        if key == String(UnicodeScalar(UInt32(NSLeftArrowFunctionKey))!) { return prefix + "←" }
        if key == String(UnicodeScalar(UInt32(NSRightArrowFunctionKey))!) { return prefix + "→" }
        return prefix + key.uppercased()
    }
}

/// Find's search field action also fires when the field resigns first responder.
/// Only Return/Enter should advance to the next match.
enum FindCommit {
    static func isExplicitAdvance(_ event: NSEvent? = NSApp.currentEvent) -> Bool {
        guard let event else { return false }
        switch event.type {
        case .keyDown, .keyUp:
            return event.keyCode == 36 || event.keyCode == 76
        default:
            return false
        }
    }
}


/// Serializes all read-modify-write access to `index.json` across windows, settings, and background tasks.
final class LibraryIndexRepository: @unchecked Sendable {
    static let shared = LibraryIndexRepository()
    private let lock = NSRecursiveLock()

    func load() -> LibraryIndex {
        lock.lock(); defer { lock.unlock() }
        let env = AppEnvironment.current
        return LibraryIndex.load(from: env.paths.indexFile, fs: env.fs)
    }

    @discardableResult
    func mutate<T>(_ body: (inout LibraryIndex, FileSystem) throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        let env = AppEnvironment.current
        var index = LibraryIndex.load(from: env.paths.indexFile, fs: env.fs)
        let result = try body(&index, env.fs)
        try? index.save(to: env.paths.indexFile, fs: env.fs)
        return result
    }
}

/// Replaces scattered vault closures on `ReaderSession` with one typed, weak-held bridge.
protocol VaultSessionBridge: AnyObject {
    func fallbackState() -> PausedVaultState
    func scheduleVaultFlush(for session: ReaderSession)
    func saveVaultNotes(for session: ReaderSession)
    func flushVaultNow(for session: ReaderSession, force: Bool) throws
    func relocateVaultNotes(for session: ReaderSession)
    func saveVaultState(for session: ReaderSession)
    func relocateNotesFolder(for session: ReaderSession, from: String, to: String, move: Bool)
    func insertConcept(_ concept: Concept)
    func holdOwnVaultWrite()
}
