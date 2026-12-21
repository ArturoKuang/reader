import AppKit
import ReaderCore
import SwiftUI

extension View {
    /// Keep native macOS controls and keyboard navigation on a shared settings surface.
    func paperSettingsForm() -> some View {
        formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(Paper.canvas)
            .tint(Paper.accent)
    }
}

struct SettingsView: View {
    @ObservedObject private var updater = AppUpdater.shared
    @State private var settings = AppEnvironment.current.settings.load()
    @State private var suppressSelfNotification = false
    @State private var kokoroStatus: KokoroModelStatus = KokoroEngineService.isModelCachedOnDisk() ? .cached : .notDownloaded
    @State private var openInspector = UserDefaults.standard.bool(forKey: "reader.openInspector")

    @State private var tab = AccessibilityID.settingsGeneralTab

    private func tabButton(_ title: String, _ id: AccessibilityID) -> some View {
        NotebookTabButton(title: title, selected: tab == id, size: 17) { tab = id }
            .accessibilityIdentifier(id)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 26) {
                tabButton("General", .settingsGeneralTab)
                tabButton("AI", .settingsAITab)
                tabButton("Vault", .settingsVaultTab)
                tabButton("Phone", .settingsPhoneTab)
                tabButton("Shortcuts", .settingsShortcutsTab)
            }
            .padding(.top, 6)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityID.settingsTabView)
            Paper.line.frame(height: 0.5)
            Group {
                switch tab {
                case .settingsAITab: AISettingsTab(settings: $settings)
                case .settingsVaultTab: VaultLibrarySettings()
                case .settingsPhoneTab: PhoneSettingsView()
                case .settingsShortcutsTab: ShortcutsView(embedded: true)
                default: general
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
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
        // Attached to the window content so player speed/voice updates apply even while viewing another tab.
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
        .frame(width: 560, height: 620)
        .tint(Paper.accent)
        .background(Paper.sheet)
    }

    private var general: some View {
        Form {
            Section(header: Paper.kicker("General")) {
                Toggle("Show the annotation bar when selecting text", isOn: $settings.showSelectionBar)
                    .accessibilityIdentifier(AccessibilityID.settingsSelectionBarToggle)
                Toggle("Open the inspector for notes and lookups", isOn: $openInspector)
                    .accessibilityIdentifier(AccessibilityID.settingsOpenInspectorToggle)
                    .onChange(of: openInspector) { _, value in
                        UserDefaults.standard.set(value, forKey: "reader.openInspector")
                    }
            }
            Section(header: Paper.kicker("Updates")) {
                Toggle("Automatically check for releases on main", isOn: $updater.autoCheckEnabled)
                Toggle("Download updates in background and install on quit", isOn: $updater.autoInstallOnQuit)
                LabeledContent("Current version") {
                    HStack(spacing: 8) {
                        Text(updater.currentBuild.version)
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(Paper.secondary)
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
                        .foregroundStyle(isUpdateError ? AITheme.statusError : Paper.secondary)
                }
            }
            readAloudSection
        }
        .paperSettingsForm()
        .onAppear {
            Task { kokoroStatus = await KokoroEngineService.shared.currentStatus() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .kokoroStatusDidChange)) { _ in
            Task { kokoroStatus = await KokoroEngineService.shared.currentStatus() }
        }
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
        Section(header: Paper.kicker("Read Aloud")) {
            Toggle("Use audiobook when available", isOn: $settings.ttsPreferAudiobook)
            Text("Plays a sibling audio/*.m4b file with word sync (.sync.json or live Parakeet alignment), falling back to Kokoro-82M.")
                .font(.caption)
                .foregroundStyle(Paper.secondary)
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
                    .foregroundStyle(Paper.secondary)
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
                VStack(spacing: 10) {
                    Image(systemName: "link").font(.title2).foregroundStyle(Paper.accent)
                    Text("No vault books").font(Paper.serif(23)).foregroundStyle(Paper.ink)
                    Text("Link a book from File, or open one that already lives in a vault.")
                        .foregroundStyle(Paper.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 295)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Paper.sheet)
            } else {
                List(books, id: \.bookPath) { entry in
                    VaultBookRow(entry: entry).listRowBackground(Paper.sheet)
                }
                .scrollContentBackground(.hidden)
                .background(Paper.sheet)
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
        VStack(alignment: .leading, spacing: 6) {
            Text(entry.title).font(Paper.serif(19)).foregroundStyle(Paper.ink)
            Text(folder).font(.caption).foregroundStyle(Paper.secondary).lineLimit(1)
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
        .padding(.vertical, 7)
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
