import AppKit
import ReaderCore
import ReaderSync
import SwiftUI

struct SettingsView: View {
    @ObservedObject private var updater = AppUpdater.shared
    @State private var settings = AppEnvironment.current.settings.load()
    // Read when the AI tab appears, not when the view is built.
    @State private var openAIKey = ""
    @State private var anthropicKey = ""
    /// Stays false until the keys were read, so closing Settings never "saves" empty fields
    /// over keys that were never shown.
    @State private var keysLoaded = false
    @State private var keyStatus = ""
    @State private var detectingCLIs = false
    @State private var kokoroStatus: KokoroModelStatus = KokoroEngineService.isModelCachedOnDisk() ? .cached : .notDownloaded
    @State private var openInspector = UserDefaults.standard.object(forKey: "reader.openInspector") as? Bool ?? true
    @FocusState private var keyField: String?

    var body: some View {
        TabView {
            Form {
                Section("General") {
                    Toggle("Show the annotation bar when selecting text", isOn: $settings.showSelectionBar)
                        .accessibilityIdentifier(AccessibilityID.settingsSelectionBarToggle)
                    Toggle("Open the inspector for notes and lookups", isOn: $openInspector)
                        .accessibilityIdentifier(AccessibilityID.settingsOpenInspectorToggle)
                        .onChange(of: openInspector) { _, value in
                            UserDefaults.standard.set(value, forKey: "reader.openInspector")
                        }
                }
                Section("Updates") {
                    Toggle("Automatically check for releases on main", isOn: $updater.autoCheckEnabled)
                    Toggle("Download updates in background and install on quit", isOn: $updater.autoInstallOnQuit)
                    LabeledContent("Current version") {
                        HStack(spacing: 8) {
                            Text(updater.currentBuild.version)
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if let release = updater.state.availableRelease {
                                Button(updater.state.stagedAppURL != nil ? "Restart to Update" : "Update & Restart") {
                                    (NSApp.delegate as? AppDelegate)?.installUpdate(release)
                                }
                                .disabled(updater.state.isBusy)
                            } else {
                                Button("Check for Updates") {
                                    updater.checkForUpdates(manual: true)
                                }
                                .disabled(updater.state.isBusy)
                            }
                        }
                    }
                    if let summary = updateStatusSummary {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(isUpdateError ? .red : .secondary)
                    }
                }
                readAloudSection
            }
            .formStyle(.grouped)
            .onAppear {
                Task { kokoroStatus = await KokoroEngineService.shared.currentStatus() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .kokoroStatusDidChange)) { _ in
                Task { kokoroStatus = await KokoroEngineService.shared.currentStatus() }
            }
            .tabItem { Text("General") }
            .accessibilityIdentifier(AccessibilityID.settingsGeneralTab)

            Form {
                Section("Default") {
                    Picker("Provider", selection: $settings.defaultProvider) {
                        ForEach(ProviderID.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .accessibilityIdentifier(AccessibilityID.settingsDefaultProviderPicker)
                    Text("Choose your default provider for Ask AI. Installed CLIs (Claude Code, Codex, Gemini CLI) are detected automatically.").font(.caption).foregroundStyle(.secondary)
                }
                Section("API keys") {
                    SecureField("OpenAI API key", text: $openAIKey)
                        .focused($keyField, equals: "openai")
                        .onSubmit { storeKey(account: "openai", value: openAIKey) }
                    TextField("OpenAI model", text: $settings.openAIModel)
                    SecureField("Anthropic API key", text: $anthropicKey)
                        .focused($keyField, equals: "anthropic")
                        .onSubmit { storeKey(account: "anthropic", value: anthropicKey) }
                    TextField("Anthropic model", text: $settings.anthropicModel)
                    if !keyStatus.isEmpty {
                        Text(keyStatus).font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Keys are stored in the login keychain under \(KeychainStore.service). They are not written into settings.json.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Terminal providers") {
                    TextField("claude path", text: Binding(get: { settings.claudeCLIPath ?? "" }, set: { settings.claudeCLIPath = $0.isEmpty ? nil : $0 }))
                    TextField("codex path", text: Binding(get: { settings.codexCLIPath ?? "" }, set: { settings.codexCLIPath = $0.isEmpty ? nil : $0 }))
                    TextField("gemini path", text: Binding(get: { settings.geminiCLIPath ?? "" }, set: { settings.geminiCLIPath = $0.isEmpty ? nil : $0 }))
                    HStack(spacing: 10) {
                        Button("Detect installed CLIs") { detectInstalledCLIs(manual: true) }
                            .disabled(detectingCLIs)
                        if detectingCLIs { ProgressView().controlSize(.small) }
                    }
                    HStack {
                        Circle().fill(aiReady ? Color.green : Color.secondary).frame(width: 8, height: 8)
                        Text(aiReady ? "Ready" : "Not configured").font(.caption)
                        Button("Test") { testAI() }
                    }
                    Text("A saved path overrides detection. Otherwise Reader checks ~/.local/bin, Homebrew, /usr/local/bin, Node/Bun bins, and `zsh -lc 'command -v …'`.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Look up") {
                    Toggle("Use fastest available low-effort model (Sonnet, Sol 6.2, or Gemini 4 Neon)", isOn: $settings.fastLookupEnabled)
                    Text("Automatically picks the fastest available low-effort model for Look Up definitions and falls back if a provider is unavailable.").font(.caption).foregroundStyle(.secondary)
                    if !settings.fastLookupEnabled {
                        Toggle("Use the default provider for word explanations", isOn: $settings.lookupUsesDefault)
                        if !settings.lookupUsesDefault {
                            Picker("Look up provider", selection: $settings.lookupProvider) {
                                ForEach(ProviderID.allCases, id: \.self) { Text($0.label).tag($0) }
                            }
                        }
                    }
                    Toggle("Suggested notes", isOn: $settings.suggestedNotes)
                    Text("Suggested notes stay off until you turn them on. Reader does not write a suggestion unless you ask.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .onAppear {
                loadKeysIfNeeded()
                guard AppEnvironment.current.allowsCLIDiscovery else { return }
                let fm = FileManager.default
                let needsDetect = (settings.claudeCLIPath.map { !fm.isExecutableFile(atPath: $0) } ?? true)
                    || (settings.codexCLIPath.map { !fm.isExecutableFile(atPath: $0) } ?? true)
                    || (settings.geminiCLIPath.map { !fm.isExecutableFile(atPath: $0) } ?? true)
                if needsDetect {
                    detectInstalledCLIs(manual: false)
                }
            }
            .tabItem { Text("AI") }
            .accessibilityIdentifier(AccessibilityID.settingsAITab)

            VaultLibrarySettings()
                .tabItem { Text("Vault") }
                .accessibilityIdentifier(AccessibilityID.settingsVaultTab)
            PhoneSettingsView()
                .tabItem { Text("Phone") }
                .accessibilityIdentifier(AccessibilityID.settingsPhoneTab)
            ShortcutList()
                .tabItem { Text("Shortcuts") }
                .accessibilityIdentifier(AccessibilityID.settingsShortcutsTab)
        }
        .accessibilityIdentifier(AccessibilityID.settingsTabView)
        .onChange(of: settings) { oldValue, newValue in
            SettingsStore.save(newValue)
            if abs(oldValue.ttsRateMultiplier - newValue.ttsRateMultiplier) > 0.0001
                || oldValue.ttsVoiceIdentifier != newValue.ttsVoiceIdentifier {
                NotificationCenter.default.post(
                    name: .ttsSettingsDidChange,
                    object: nil,
                    userInfo: ["fromSettingsView": true]
                )
            }
        }
        // Attached to the TabView so player speed/voice updates apply even while viewing another tab.
        .onReceive(NotificationCenter.default.publisher(for: .ttsSettingsDidChange)) { notification in
            if (notification.userInfo?["fromSettingsView"] as? Bool) == true { return }
            let saved = SettingsStore.load()
            settings.ttsRateMultiplier = saved.ttsRateMultiplier
            settings.ttsVoiceIdentifier = saved.ttsVoiceIdentifier
        }
        .onChange(of: keyField) { old, _ in
            guard let old else { return }
            storeKey(account: old, value: old == "openai" ? openAIKey : anthropicKey)
        }
        .onDisappear {
            storeKey(account: "openai", value: openAIKey)
            storeKey(account: "anthropic", value: anthropicKey)
        }
        .padding()
        .frame(width: 520, height: 600)
    }

    private var isUpdateError: Bool {
        if case .error = updater.state { return true }
        return false
    }

    private var updateStatusSummary: String? {
        switch updater.state {
        case .idle:
            return nil
        case .checking:
            return "Checking GitHub Releases…"
        case .upToDate:
            return "You are on the latest release (\(updater.currentBuild.shortSHA))."
        case .available(let release):
            return "New build available: \(release.version)"
        case .downloading(let release, let fraction):
            if let fraction {
                return "Downloading \(release.shortSHA) (\(Int(fraction * 100))%)…"
            }
            return "Downloading \(release.shortSHA)…"
        case .readyToInstall(let release, _):
            return updater.autoInstallOnQuit
                ? "Ready: \(release.version) — will install when you quit, or restart now."
                : "Ready: \(release.version) — click Restart to Update."
        case .installing(let release):
            return "Installing \(release.shortSHA) and restarting…"
        case .error(let message):
            return message
        }
    }

    private var aiReady: Bool {
        let fm = FileManager.default
        switch settings.defaultProvider {
        case .openai: return !openAIKey.isEmpty
        case .anthropic: return !anthropicKey.isEmpty
        case .claudeCLI: return settings.claudeCLIPath.map { fm.isExecutableFile(atPath: $0) } ?? false
        case .codexCLI: return settings.codexCLIPath.map { fm.isExecutableFile(atPath: $0) } ?? false
        case .geminiCLI: return settings.geminiCLIPath.map { fm.isExecutableFile(atPath: $0) } ?? false
        }
    }

    private func detectInstalledCLIs(manual: Bool) {
        guard AppEnvironment.current.allowsCLIDiscovery else {
            if manual { keyStatus = "CLI discovery is disabled in test mode." }
            return
        }
        detectingCLIs = true
        Task.detached(priority: .userInitiated) {
            let claude = CLILocator.locate("claude")
            let codex = CLILocator.locate("codex")
            let gemini = CLILocator.locate("gemini")
            await MainActor.run {
                let fm = FileManager.default
                if manual || (settings.claudeCLIPath.map { !fm.isExecutableFile(atPath: $0) } ?? true) {
                    settings.claudeCLIPath = claude
                }
                if manual || (settings.codexCLIPath.map { !fm.isExecutableFile(atPath: $0) } ?? true) {
                    settings.codexCLIPath = codex
                }
                if manual || (settings.geminiCLIPath.map { !fm.isExecutableFile(atPath: $0) } ?? true) {
                    settings.geminiCLIPath = gemini
                }
                if !aiReady {
                    if let p = settings.claudeCLIPath, fm.isExecutableFile(atPath: p) {
                        settings.defaultProvider = .claudeCLI
                    } else if let p = settings.codexCLIPath, fm.isExecutableFile(atPath: p) {
                        settings.defaultProvider = .codexCLI
                    } else if let p = settings.geminiCLIPath, fm.isExecutableFile(atPath: p) {
                        settings.defaultProvider = .geminiCLI
                    }
                }
                if manual {
                    let found = [claude != nil ? "claude" : nil, codex != nil ? "codex" : nil, gemini != nil ? "gemini" : nil].compactMap { $0 }
                    keyStatus = found.isEmpty ? "No CLI found on PATH." : "Detected: \(found.joined(separator: ", "))"
                }
                detectingCLIs = false
            }
        }
    }

    private func testAI() {
        let provider = settings.defaultProvider
        if provider == .openai, openAIKey.isEmpty {
            keyStatus = AIError.missingKey(provider: "ChatGPT").userMessage
            return
        }
        if provider == .anthropic, anthropicKey.isEmpty {
            keyStatus = AIError.missingKey(provider: "Claude").userMessage
            return
        }
        keyStatus = "Testing…"
        let current = settings
        let openAI = openAIKey
        let anthropic = anthropicKey
        Task.detached(priority: .userInitiated) {
            let tmpDir = Paths.join(NSTemporaryDirectory(), "reader-test-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(atPath: tmpDir) }
            var resolved = current
            resolved.claudeCLIPath = CLILocator.resolvedPath(override: resolved.claudeCLIPath, name: "claude")
            resolved.codexCLIPath = CLILocator.resolvedPath(override: resolved.codexCLIPath, name: "codex")
            resolved.geminiCLIPath = CLILocator.resolvedPath(override: resolved.geminiCLIPath, name: "gemini")
            let finalResolved = resolved
            let env = AppEnvironment.current
            let router = AIRouter(settings: finalResolved, openAIKey: openAI, anthropicKey: anthropic, transport: env.http, runner: env.makeCommandRunner())
            do {
                let book = BookText(title: "Test", pages: [BookPage(marker: "p. 1", text: "Hello.", page: 1)])
                _ = try await router.answer(book: book, focus: nil, purpose: .ask("Reply with one word."), provider: provider, cliDirectory: tmpDir, fs: env.fs)
                await MainActor.run {
                    settings = finalResolved
                    keyStatus = "Ready (\(provider.label))"
                }
            } catch {
                let message = (error as? AIError)?.userMessage ?? (error as? ReaderFailure)?.message ?? error.localizedDescription
                await MainActor.run {
                    keyStatus = message
                }
            }
        }
    }

    private var selectedKokoroVoiceID: Binding<String> {
        Binding(
            get: { KokoroVoiceCatalog.resolve(settings.ttsVoiceIdentifier).id },
            set: { settings.ttsVoiceIdentifier = $0 }
        )
    }

    private var readAloudSection: some View {
        Section("Read Aloud (Kokoro-82M)") {
            Picker("Speed", selection: $settings.ttsRateMultiplier) {
                ForEach(TTSSpeedPreset.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
            }
            Picker("Voice", selection: selectedKokoroVoiceID) {
                ForEach(KokoroVoiceCatalog.groups(), id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.voices) { Text($0.label).tag($0.id) }
                    }
                }
            }
            HStack {
                Text("Voice Model")
                Spacer()
                Text(kokoroStatus.summaryText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                kokoroActionButton
            }
        }
    }

    @ViewBuilder
    private var kokoroActionButton: some View {
        switch kokoroStatus {
        case .notDownloaded:
            Button("Download") { triggerKokoroDownload() }
                .controlSize(.small)
        case .failed:
            Button("Retry") { triggerKokoroDownload() }
                .controlSize(.small)
        default:
            EmptyView()
        }
    }

    private func triggerKokoroDownload() {
        let voiceID = KokoroVoiceCatalog.resolve(settings.ttsVoiceIdentifier).id
        Task { _ = try? await KokoroEngineService.shared.ensureReady(voiceID: voiceID) }
    }

    private func loadKeysIfNeeded() {
        guard !keysLoaded else { return }
        keysLoaded = true
        let openAI = KeychainStore.lookup(account: "openai")
        let anthropic = KeychainStore.lookup(account: "anthropic")
        openAIKey = openAI.value ?? ""
        anthropicKey = anthropic.value ?? ""
        if case .unavailable = openAI {
            keyStatus = "Reader couldn't read the Keychain, so saved keys aren't shown. They are unchanged."
        } else if case .unavailable = anthropic {
            keyStatus = "Reader couldn't read the Keychain, so saved keys aren't shown. They are unchanged."
        }
    }

    /// Writes only a key the user changed. An unreadable keychain is left alone.
    private func storeKey(account: String, value: String) {
        guard keysLoaded else { return }
        let message = value.isEmpty
            ? KeychainStore.delete(account: account)
            : KeychainStore.save(account: account, secret: value)
        if let message { keyStatus = message }
    }
}

struct VaultLibrarySettings: View {
    @State private var books: [LibraryEntry] = []

    var body: some View {
        Group {
            if books.isEmpty {
                ContentUnavailableView("No vault books", systemImage: "link", description: Text("Link a book from File, or open one that already lives in a vault."))
            } else {
                List(books, id: \.bookPath) { entry in
                    VaultBookRow(entry: entry)
                }
            }
        }
        .onAppear {
            let env = AppEnvironment.current
            let fs = env.fs
            books = LibraryIndex.load(from: env.paths.indexFile, fs: fs).documents.filter { entry in
                entry.vaultBookFolder != nil || fs.exists(Paths.join(entry.sidecarPath, ".reader-state.json"))
            }
        }
    }
}

private struct VaultBookRow: View {
    var entry: LibraryEntry
    @State private var enabled = true
    private var folder: String { entry.vaultBookFolder ?? entry.sidecarPath }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.title)
            Text(folder).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Toggle("Save notes here", isOn: $enabled)
                .onChange(of: enabled) { _, value in
                    let fs = AppEnvironment.current.fs
                    var settings = VaultBookSettings.load(bookFolder: folder, fs: fs)
                    settings.enabled = value
                    try? settings.save(bookFolder: folder, fs: fs)
                }
            Button("Reveal") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder) }
                .buttonStyle(.borderless)
        }
        .onAppear {
            enabled = VaultBookSettings.load(bookFolder: folder, fs: AppEnvironment.current.fs).enabled
        }
    }
}

struct ShortcutList: View {
    @State private var rows: [ShortcutRow] = []

    var body: some View {
        List(rows) { row in
            HStack {
                Text(row.title)
                Spacer()
                Text(row.keys).foregroundStyle(.secondary)
            }
        }
        .onAppear {
            if rows.isEmpty { rows = ShortcutCatalog.current() }
        }
    }
}
