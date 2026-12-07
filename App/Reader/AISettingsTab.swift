import AppKit
import ReaderCore
import ReaderSecrets
import SwiftUI

/// Settings → AI tab: Default provider, 5-row Provider Health Matrix with lightweight
/// per-row `Test` probes, collapsible API keys & CLI path detection, Fast Lookup cascade
/// with `Reset Cooldowns`, and opt-in Suggested Notes toggle.
struct AISettingsTab: View {
    @Binding var settings: AISettings
    @State private var openAIKey = ""
    @State private var anthropicKey = ""
    /// Stays false until the keys were read, so closing Settings never "saves" empty fields
    /// over keys that were never shown.
    @State private var keysLoaded = false
    @State private var keyStatus = ""
    @State private var detectingCLIs = false
    @State private var showCLIPaths = false
    @State private var providerHealth: [ProviderID: ProviderHealthState] = [:]
    @State private var lookupCascade: [FastLookupProviderStatus] = []
    @FocusState private var keyField: String?

    var body: some View {
        Form {
            Section("Default") {
                Picker("Ask AI provider", selection: $settings.defaultProvider) {
                    ForEach(ProviderID.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .accessibilityIdentifier(AccessibilityID.settingsDefaultProviderPicker)
                Text("Installed CLIs (Agy, Claude Code, Codex) are detected automatically and run read-only.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Provider Health") {
                ForEach(ProviderID.allCases, id: \.self) { provider in
                    providerHealthRow(provider)
                }

                DisclosureGroup("API Keys & Models") {
                    SecureField("OpenAI API key", text: $openAIKey)
                        .focused($keyField, equals: "openai")
                        .onSubmit {
                            storeKey(account: "openai", value: openAIKey)
                            refreshProviderBaselineHealth()
                        }
                    TextField("OpenAI model", text: $settings.openAIModel)
                    SecureField("Anthropic API key", text: $anthropicKey)
                        .focused($keyField, equals: "anthropic")
                        .onSubmit {
                            storeKey(account: "anthropic", value: anthropicKey)
                            refreshProviderBaselineHealth()
                        }
                    TextField("Anthropic model", text: $settings.anthropicModel)
                    if !keyStatus.isEmpty {
                        Text(keyStatus).font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Keys are stored in the login keychain under \(KeychainStore.service) and never written to settings.json.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                DisclosureGroup("CLI Paths & Detection", isExpanded: $showCLIPaths) {
                    TextField("agy path", text: Binding(get: { settings.agyCLIPath ?? "" }, set: { settings.agyCLIPath = $0.isEmpty ? nil : $0 }))
                        .font(AITheme.codeFont)
                    TextField("agy model", text: $settings.agyModel)
                        .font(AITheme.codeFont)
                    TextField("claude path", text: Binding(get: { settings.claudeCLIPath ?? "" }, set: { settings.claudeCLIPath = $0.isEmpty ? nil : $0 }))
                        .font(AITheme.codeFont)
                    TextField("codex path", text: Binding(get: { settings.codexCLIPath ?? "" }, set: { settings.codexCLIPath = $0.isEmpty ? nil : $0 }))
                        .font(AITheme.codeFont)
                    HStack(spacing: 10) {
                        Button("Detect Installed CLIs") { detectInstalledCLIs(manual: true) }
                            .disabled(detectingCLIs)
                        if detectingCLIs { ProgressView().controlSize(.small) }
                        if !keyStatus.isEmpty {
                            Text(keyStatus)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Text("Checks ~/.local/bin, Homebrew, /usr/local/bin, Bun/Node/nvm/Volta/fnm/mise, and `zsh -lc 'command -v …'`.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Word Look Up") {
                Toggle("Use fastest available low-effort model (Agy Neon, Sonnet, or Sol)", isOn: $settings.fastLookupEnabled)
                if settings.fastLookupEnabled {
                    fastLookupCascadeView
                } else {
                    Toggle("Use the default provider for word explanations", isOn: $settings.lookupUsesDefault)
                    if !settings.lookupUsesDefault {
                        Picker("Look up provider", selection: $settings.lookupProvider) {
                            ForEach(ProviderID.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                    }
                }
            }

            Section("Reading Notes") {
                Toggle("Enable Suggested Notes button in note editor", isOn: $settings.suggestedNotes)
                Text("Off by default. Adds an optional Draft button to the note editor; nothing is sent until you click it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            settings = SettingsStore.load()
            loadKeysIfNeeded()
            refreshProviderBaselineHealth()
            guard AppEnvironment.current.allowsCLIDiscovery else { return }
            let fm = FileManager.default
            let needsDetect = (settings.agyCLIPath.map { !fm.isExecutableFile(atPath: $0) } ?? true)
                || (settings.claudeCLIPath.map { !fm.isExecutableFile(atPath: $0) } ?? true)
                || (settings.codexCLIPath.map { !fm.isExecutableFile(atPath: $0) } ?? true)
            if needsDetect {
                detectInstalledCLIs(manual: false)
            }
        }
        .onChange(of: settings) { _, _ in
            refreshProviderBaselineHealth()
        }
        .onChange(of: keyField) { old, _ in
            guard let old else { return }
            storeKey(account: old, value: old == "openai" ? openAIKey : anthropicKey)
            refreshProviderBaselineHealth()
        }
        .onDisappear {
            storeKey(account: "openai", value: openAIKey)
            storeKey(account: "anthropic", value: anthropicKey)
        }
    }

    private func providerHealthRow(_ provider: ProviderID) -> some View {
        let state = providerHealth[provider] ?? baselineHealth(for: provider)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                statusDot(for: state)
                VStack(alignment: .leading, spacing: 1) {
                    Text(provider.label)
                        .font(.system(size: 13, weight: .medium))
                    Text(statusSubtitle(for: state))
                        .font(AITheme.metaFont)
                        .foregroundStyle(statusSubtitleColor(for: state))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 6)
                if case .testing = state {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Test") { testProvider(provider) }
                        .controlSize(.small)
                        .accessibilityIdentifier(AccessibilityID.settingsProviderTest(provider.rawValue))
                }
            }
            if case .failed(let diagnostic) = state {
                HStack(spacing: 10) {
                    if !diagnostic.recoveryHint.isEmpty {
                        Text(diagnostic.recoveryHint)
                            .font(AITheme.metaFont)
                            .foregroundStyle(.secondary)
                    }
                    if let cmd = diagnostic.copyableCommand {
                        Button("Copy `\(cmd)`") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(cmd, forType: .string)
                        }
                        .font(AITheme.metaFont)
                        .buttonStyle(.borderless)
                        .foregroundStyle(AITheme.ruleAccent)
                    }
                }
                .padding(.leading, 16)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func statusDot(for state: ProviderHealthState) -> some View {
        switch state {
        case .verified:
            Circle().fill(AITheme.statusReady).frame(width: 8, height: 8)
        case .configured:
            Circle().fill(AITheme.statusReady.opacity(0.75)).frame(width: 8, height: 8)
        case .testing:
            Circle().fill(AITheme.statusWarn).frame(width: 8, height: 8)
        case .failed:
            Circle().fill(AITheme.statusError).frame(width: 8, height: 8)
        case .unconfigured:
            Circle().strokeBorder(Color.secondary.opacity(0.5), lineWidth: 1.25).frame(width: 8, height: 8)
        }
    }

    private func statusSubtitle(for state: ProviderHealthState) -> String {
        switch state {
        case .unconfigured(let reason): return reason
        case .configured(let detail): return detail
        case .testing: return "Testing…"
        case .verified(let latency, let detail):
            return String(format: "Verified · %.1fs · %@", latency, detail)
        case .failed(let diagnostic):
            return diagnostic.headline
        }
    }

    private func statusSubtitleColor(for state: ProviderHealthState) -> Color {
        switch state {
        case .verified: return AITheme.statusReady
        case .failed: return AITheme.statusError
        default: return .secondary
        }
    }

    private var fastLookupCascadeView: some View {
        VStack(alignment: .leading, spacing: 6) {
            if lookupCascade.isEmpty {
                Text("No fast CLI installed — Look Up will fall back to your default API provider.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                HStack(alignment: .center, spacing: 8) {
                    Text(cascadeSummary)
                        .font(AITheme.metaFont)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if lookupCascade.contains(where: { $0.cooldownUntil != nil }) {
                        Button("Reset Cooldowns") {
                            FastLookupRouter.shared.resetCooldowns()
                            refreshLookupCascade()
                        }
                        .controlSize(.small)
                        .accessibilityIdentifier(AccessibilityID.settingsResetCooldownsButton)
                    }
                }
            }
        }
    }

    private var cascadeSummary: String {
        let now = Date()
        return lookupCascade.enumerated().map { index, item in
            let name = item.label.replacingOccurrences(of: " · low effort", with: "")
            if let until = item.cooldownUntil, until > now {
                let mins = max(1, Int(ceil(until.timeIntervalSince(now) / 60)))
                return "\(index + 1). \(name) (cooldown \(mins)m)"
            }
            if let avg = item.averageLatencySeconds {
                return String(format: "%d. %@ (%.1fs)", index + 1, name, avg)
            }
            return "\(index + 1). \(name)"
        }.joined(separator: "  →  ")
    }

    private func baselineHealth(for provider: ProviderID) -> ProviderHealthState {
        let fm = FileManager.default
        let checksDisk = AppEnvironment.current.allowsCLIDiscovery
        switch provider {
        case .openai:
            return openAIKey.isEmpty ? .unconfigured(reason: "No API key") : .configured(detail: settings.openAIModel)
        case .anthropic:
            return anthropicKey.isEmpty ? .unconfigured(reason: "No API key") : .configured(detail: settings.anthropicModel)
        case .agyCLI:
            guard let path = settings.agyCLIPath, !path.isEmpty else { return .unconfigured(reason: "Not installed") }
            if checksDisk && !fm.isExecutableFile(atPath: path) { return .unconfigured(reason: "Not executable") }
            return .configured(detail: path)
        case .claudeCLI:
            guard let path = settings.claudeCLIPath, !path.isEmpty else { return .unconfigured(reason: "Not installed") }
            if checksDisk && !fm.isExecutableFile(atPath: path) { return .unconfigured(reason: "Not executable") }
            return .configured(detail: path)
        case .codexCLI:
            guard let path = settings.codexCLIPath, !path.isEmpty else { return .unconfigured(reason: "Not installed") }
            if checksDisk && !fm.isExecutableFile(atPath: path) { return .unconfigured(reason: "Not executable") }
            return .configured(detail: path)
        }
    }

    private func refreshProviderBaselineHealth() {
        for provider in ProviderID.allCases {
            if case .testing = providerHealth[provider] { continue }
            if case .verified = providerHealth[provider] { continue }
            providerHealth[provider] = baselineHealth(for: provider)
        }
        refreshLookupCascade()
    }

    private func refreshLookupCascade() {
        lookupCascade = FastLookupRouter.shared.snapshot(
            agyPath: settings.agyCLIPath,
            claudePath: settings.claudeCLIPath,
            codexPath: settings.codexCLIPath
        )
    }

    private var aiReady: Bool {
        let fm = FileManager.default
        switch settings.defaultProvider {
        case .openai: return !openAIKey.isEmpty
        case .anthropic: return !anthropicKey.isEmpty
        case .agyCLI: return settings.agyCLIPath.map { fm.isExecutableFile(atPath: $0) } ?? false
        case .claudeCLI: return settings.claudeCLIPath.map { fm.isExecutableFile(atPath: $0) } ?? false
        case .codexCLI: return settings.codexCLIPath.map { fm.isExecutableFile(atPath: $0) } ?? false
        }
    }

    private func detectInstalledCLIs(manual: Bool) {
        guard AppEnvironment.current.allowsCLIDiscovery else {
            if manual { keyStatus = "CLI discovery is disabled in test mode." }
            return
        }
        detectingCLIs = true
        Task.detached(priority: .userInitiated) {
            let agy = CLILocator.locate("agy")
            let claude = CLILocator.locate("claude")
            let codex = CLILocator.locate("codex")
            await MainActor.run {
                let fm = FileManager.default
                if manual || (settings.agyCLIPath.map { !fm.isExecutableFile(atPath: $0) } ?? true) {
                    settings.agyCLIPath = agy
                }
                if manual || (settings.claudeCLIPath.map { !fm.isExecutableFile(atPath: $0) } ?? true) {
                    settings.claudeCLIPath = claude
                }
                if manual || (settings.codexCLIPath.map { !fm.isExecutableFile(atPath: $0) } ?? true) {
                    settings.codexCLIPath = codex
                }
                if !aiReady {
                    if let p = settings.agyCLIPath, fm.isExecutableFile(atPath: p) {
                        settings.defaultProvider = .agyCLI
                    } else if let p = settings.claudeCLIPath, fm.isExecutableFile(atPath: p) {
                        settings.defaultProvider = .claudeCLI
                    } else if let p = settings.codexCLIPath, fm.isExecutableFile(atPath: p) {
                        settings.defaultProvider = .codexCLI
                    }
                }
                if manual {
                    let found = [agy != nil ? "agy" : nil, claude != nil ? "claude" : nil, codex != nil ? "codex" : nil].compactMap { $0 }
                    keyStatus = found.isEmpty ? "No CLI found on PATH." : "Detected: \(found.joined(separator: ", "))"
                }
                detectingCLIs = false
                refreshProviderBaselineHealth()
            }
        }
    }

    private func testProvider(_ provider: ProviderID) {
        if provider == .openai, openAIKey.isEmpty {
            providerHealth[provider] = .failed(diagnostic: .missingKey(provider: .openai))
            return
        }
        if provider == .anthropic, anthropicKey.isEmpty {
            providerHealth[provider] = .failed(diagnostic: .missingKey(provider: .anthropic))
            return
        }
        providerHealth[provider] = .testing
        let current = settings
        let openAI = openAIKey
        let anthropic = anthropicKey
        Task.detached(priority: .userInitiated) {
            let tmpDir = Paths.join(NSTemporaryDirectory(), "reader-ping-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(atPath: tmpDir) }
            var resolved = current
            resolved.agyCLIPath = CLILocator.resolvedPath(override: resolved.agyCLIPath, name: "agy")
            resolved.claudeCLIPath = CLILocator.resolvedPath(override: resolved.claudeCLIPath, name: "claude")
            resolved.codexCLIPath = CLILocator.resolvedPath(override: resolved.codexCLIPath, name: "codex")
            let finalResolved = resolved
            let env = AppEnvironment.current
            let router = AIRouter(
                settings: finalResolved,
                openAIKey: openAI,
                anthropicKey: anthropic,
                transport: env.http,
                runner: env.makeCommandRunner()
            )
            do {
                let elapsed = try await router.ping(provider: provider, cliDirectory: tmpDir, fs: env.fs)
                let detail = provider.isCLI ? "CLI ready" : (finalResolved.model(for: provider) ?? "API ready")
                await MainActor.run {
                    if finalResolved != settings { settings = finalResolved }
                    providerHealth[provider] = .verified(latencySeconds: elapsed, detail: detail)
                    refreshLookupCascade()
                }
            } catch {
                let diagnostic = AIErrorDiagnostic.from(error, provider: provider)
                await MainActor.run {
                    providerHealth[provider] = .failed(diagnostic: diagnostic)
                }
            }
        }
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

    private func storeKey(account: String, value: String) {
        guard keysLoaded else { return }
        let message = value.isEmpty
            ? KeychainStore.delete(account: account)
            : KeychainStore.save(account: account, secret: value)
        if let message { keyStatus = message }
    }
}
