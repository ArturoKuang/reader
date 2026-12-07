import AppKit
import ReaderCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject private var updater = AppUpdater.shared
    @State private var settings = AppEnvironment.current.settings.load()
    @State private var suppressSelfNotification = false
    @State private var kokoroStatus: KokoroModelStatus = KokoroEngineService.isModelCachedOnDisk() ? .cached : .notDownloaded
    @State private var openInspector = UserDefaults.standard.object(forKey: "reader.openInspector") as? Bool ?? true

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
                            .foregroundStyle(isUpdateError ? AITheme.statusError : .secondary)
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

            AISettingsTab(settings: $settings)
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
            guard !suppressSelfNotification else { return }
            suppressSelfNotification = true
            SettingsStore.save(newValue)
            DispatchQueue.main.async { suppressSelfNotification = false }
            if abs(oldValue.ttsRateMultiplier - newValue.ttsRateMultiplier) > 0.0001
                || oldValue.ttsVoiceIdentifier != newValue.ttsVoiceIdentifier
                || oldValue.ttsPreferAudiobook != newValue.ttsPreferAudiobook {
                NotificationCenter.default.post(
                    name: .ttsSettingsDidChange,
                    object: nil,
                    userInfo: ["fromSettingsView": true]
                )
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: SettingsStore.didChangeNotification)) { _ in
            guard !suppressSelfNotification else { return }
            let latest = SettingsStore.load()
            if latest != settings {
                suppressSelfNotification = true
                settings = latest
                DispatchQueue.main.async { suppressSelfNotification = false }
            }
        }
        // Attached to the TabView so player speed/voice updates apply even while viewing another tab.
        .onReceive(NotificationCenter.default.publisher(for: .ttsSettingsDidChange)) { notification in
            if (notification.userInfo?["fromSettingsView"] as? Bool) == true { return }
            let saved = SettingsStore.load()
            if abs(settings.ttsRateMultiplier - saved.ttsRateMultiplier) > 0.0001
                || settings.ttsVoiceIdentifier != saved.ttsVoiceIdentifier
                || settings.ttsPreferAudiobook != saved.ttsPreferAudiobook {
                suppressSelfNotification = true
                settings.ttsRateMultiplier = saved.ttsRateMultiplier
                settings.ttsVoiceIdentifier = saved.ttsVoiceIdentifier
                settings.ttsPreferAudiobook = saved.ttsPreferAudiobook
                DispatchQueue.main.async { suppressSelfNotification = false }
            }
        }
        .padding()
        .frame(width: 560, height: 620)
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

    private var selectedKokoroVoiceID: Binding<String> {
        Binding(
            get: { KokoroVoiceCatalog.resolve(settings.ttsVoiceIdentifier).id },
            set: { settings.ttsVoiceIdentifier = $0 }
        )
    }

    private var readAloudSection: some View {
        Section("Read Aloud") {
            Toggle("Use audiobook when available", isOn: $settings.ttsPreferAudiobook)
            Text("Plays a sibling audio/*.m4b file with word sync (.sync.json or live Parakeet alignment), falling back to Kokoro-82M.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("Speed", selection: $settings.ttsRateMultiplier) {
                ForEach(TTSSpeedPreset.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
            }
            Picker("Kokoro Voice", selection: selectedKokoroVoiceID) {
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
            let fs = AppEnvironment.current.fs
            books = LibraryIndexRepository.shared.load().documents.filter { entry in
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
                    if let liveSession = Self.liveSession(for: entry.bookPath) {
                        if liveSession.vaultEnabled != value {
                            liveSession.vaultEnabled = value
                            liveSession.vaultBridge?.saveVaultState(for: liveSession)
                        }
                        return
                    }
                    let fs = AppEnvironment.current.fs
                    var settings = VaultBookSettings.load(bookFolder: folder, fs: fs)
                    settings.enabled = value
                    try? settings.save(bookFolder: folder, fs: fs)
                }
            Button("Reveal") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder) }
                .buttonStyle(.borderless)
        }
        .onAppear {
            enabled = Self.liveSession(for: entry.bookPath)?.vaultEnabled
                ?? VaultBookSettings.load(bookFolder: folder, fs: AppEnvironment.current.fs).enabled
        }
    }

    private static func liveSession(for bookPath: String) -> ReaderSession? {
        for case let doc as ReaderDocument in NSDocumentController.shared.documents {
            if let s = doc.session, s.bookURL.path == bookPath { return s }
            for wc in doc.windowControllers {
                guard let readerWC = wc as? ReaderWindowController else { continue }
                if let pane = readerWC.readingPanes.first(where: { $0.session.bookURL.path == bookPath }) {
                    return pane.session
                }
            }
        }
        return nil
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
