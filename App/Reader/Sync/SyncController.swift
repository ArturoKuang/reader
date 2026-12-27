import AppKit
import Combine
import Foundation
import ReaderCore
import ReaderSync
import SwiftUI

struct WaitingBookSummary: Identifiable, Equatable {
    let sha256: String
    let title: String
    let filename: String
    let size: Int
    var id: String { sha256 }
}

@MainActor
final class SyncController: ObservableObject {
    static let shared = SyncController()

    @Published private(set) var status = SyncStatusSnapshot(state: .offline, hostCaption: SyncClientConfiguration.productionBaseURL.host ?? "")
    @Published private(set) var devices: [PairedDevice] = []
    @Published private(set) var openConflicts: [OpenConflict] = []
    @Published private(set) var waitingBooks: [WaitingBookSummary] = []
    @Published private(set) var issuedQR: IssuedPairingToken?
    @Published private(set) var qrImage: NSImage?
    @Published var confirmRevokeId: String?
    @Published var lastMessage: String = ""
    /// Goes up when a pass has ended, so the library can look for places from other devices.
    @Published private(set) var passes = 0

    let engine: SyncEngine?
    private var timer: Timer?
    private var openSessions: [ObjectIdentifier: WeakSession] = [:]
    private var debouncedSyncTask: Task<Void, Never>?
    private var isSyncing = false
    /// A book changed while a pass was running, so one more pass follows it.
    private var syncAgain = false
    /// Changed books the next pass must ingest, held so one closed in the meantime is not lost.
    private var changedSessions: [ObjectIdentifier: ReaderSession] = [:]
    /// What was last ingested for each open book, so unchanged books are not ingested again.
    private var ingested: [ObjectIdentifier: IngestedBook] = [:]
    /// Pre-sync baseline retained while a pulled note waits for an open note editor to close.
    private var deferredEditorBaselines: [ObjectIdentifier: SessionSyncBaseline] = [:]

    private struct IngestedBook {
        var signature: BookIngestSignature
        var sha256: String
    }

    private struct WeakSession {
        weak var session: ReaderSession?
    }

    private init() {
        let env = AppEnvironment.current
        switch env.sync {
        case .disabled:
            engine = nil
            return
        case .live, .testServer:
            break
        }
        let support = URL(fileURLWithPath: env.ensureDirectory(env.paths.support)).appendingPathComponent("Sync", isDirectory: true)
        let baseURL: URL
        var loopback: String?
        switch env.sync {
        case .testServer(let testURL):
            baseURL = testURL
            if let host = testURL.host, host == "127.0.0.1" || host == "localhost" {
                loopback = "arturo@local"
            }
        case .live:
            let defaults = UserDefaults.standard
            let urlString = defaults.string(forKey: "reader.sync.baseURL") ?? SyncClientConfiguration.productionBaseURL.absoluteString
            baseURL = URL(string: urlString) ?? SyncClientConfiguration.productionBaseURL
            loopback = defaults.string(forKey: "reader.sync.loopbackLogin")
            if loopback == nil, let host = baseURL.host, host == "127.0.0.1" || host == "localhost" {
                loopback = "arturo@local"
            }
        case .disabled:
            engine = nil
            return
        }
        let configuration = SyncClientConfiguration(
            baseURL: baseURL,
            loopbackLogin: loopback,
            deviceName: Host.current().localizedName ?? "Mac",
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        )
        do {
            engine = try SyncEngine(
                directory: support,
                configuration: configuration,
                credentials: env.secrets
            )
        } catch {
            engine = nil
            lastMessage = error.localizedDescription
        }
        refreshStatus()
    }

    var macDeviceId: String { engine?.macDeviceId ?? "" }

    func start() {
        guard AppEnvironment.current.sync != .disabled, engine != nil else { return }
        refreshStatus()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.syncNow()
            }
        }
        Task { await syncNow() }
    }

    func stop() {
        // Synchronously stage any flushed edits on deferred records into the durable outbox
        // before termination so relaunch pushes them against their pinned pre-projection base versions.
        var sessionsToReconcile: [ObjectIdentifier: ReaderSession] = changedSessions
        for session in liveSessions() {
            sessionsToReconcile[ObjectIdentifier(session)] = session
        }
        for session in sessionsToReconcile.values {
            _ = stageDeferredMutationsOnClose(for: session)
        }
        timer?.invalidate()
        timer = nil
        debouncedSyncTask?.cancel()
        debouncedSyncTask = nil
    }

    func register(_ session: ReaderSession) {
        guard session.supportsSync else { return }
        let key = ObjectIdentifier(session)
        let alreadyRegistered = openSessions[key]?.session != nil
        ingested[key] = nil
        openSessions[key] = WeakSession(session: session)
        if !alreadyRegistered {
            session.onSyncNeeded = { [weak self, weak session] in
                guard let self, let session else { return }
                Task { @MainActor in
                    self.scheduleDebouncedSync(for: session)
                }
            }
            session.onNoteEditEnded = { [weak self, weak session] in
                guard let self, let session else { return }
                Task { @MainActor in
                    await self.retryDeferredProjectionAfterNoteEditClosed(for: session)
                }
            }
        }
        Task { await applyPulledRecords(to: session) }
    }

    func unregister(_ session: ReaderSession) {
        let staged = stageDeferredMutationsOnClose(for: session)
        let key = ObjectIdentifier(session)
        // The page the reader closed the book at, too.
        let unsent = engine.map { pendingIngest(for: session, engine: $0) != nil } ?? false
        openSessions.removeValue(forKey: key)
        ingested[key] = nil
        deferredEditorBaselines.removeValue(forKey: key)
        session.onSyncNeeded = nil
        session.onNoteEditEnded = nil
        if staged || unsent {
            changedSessions[key] = session
            scheduleDebouncedSync(for: session)
        }
    }

    func refreshStatus() {
        guard let engine else { return }
        status = engine.status()
        devices = engine.devices
        openConflicts = engine.conflicts()
        waitingBooks = engine.waitingBooks().map {
            WaitingBookSummary(sha256: $0.sha256, title: $0.title, filename: $0.filename, size: $0.size)
        }
    }

    /// Runs one sync pass. A call made while a pass is running returns at once, and
    /// another pass follows if a book changed.
    func syncNow() async {
        guard let engine else { return }
        if isSyncing {
            if !changedSessions.isEmpty { syncAgain = true }
            return
        }
        debouncedSyncTask?.cancel()
        debouncedSyncTask = nil
        isSyncing = true
        defer { isSyncing = false }
        repeat {
            syncAgain = false
            await runSyncPass(engine)
        } while syncAgain
    }

    private func runSyncPass(_ engine: SyncEngine) async {
        // Every open book, plus changed books that were closed before this pass.
        var sessions = changedSessions
        changedSessions = [:]
        for session in liveSessions() {
            sessions[ObjectIdentifier(session)] = session
        }
        let pending = sessions.compactMapValues { pendingIngest(for: $0, engine: engine) }
        var preSyncBaselines: [ObjectIdentifier: SessionSyncBaseline] = [:]
        for session in liveSessions() where session.supportsSync {
            let fingerprint = session.fingerprint
            let sha = fingerprint.hasPrefix("sha256:") ? String(fingerprint.dropFirst(7)) : fingerprint
            let bookId = engine.store.bookId(forSha256: sha) ?? fingerprint
            preSyncBaselines[ObjectIdentifier(session)] = SessionSyncBaseline(
                highlights: session.package.highlights.highlights,
                notes: session.package.notes.notes,
                words: session.package.words.words,
                store: engine.store,
                bookIds: [bookId, fingerprint]
            )
        }
        do {
            // Ingest what changed, then push/pull.
            try await engine.sync(snapshots: pending.values.map(\.snapshot))
            for (id, item) in pending where openSessions[id] != nil {
                // Only record `ingested` if the session was not modified again while sync was in flight.
                if let live = openSessions[id]?.session,
                   let stamp = BookFileStamp(url: live.bookURL),
                   let currentSnap = snapshot(from: live),
                   BookIngestSignature(file: stamp, snapshot: currentSnap) == item.record.signature {
                    ingested[id] = item.record
                }
            }
            lastMessage = ""
            passes &+= 1
            for session in liveSessions() {
                await applyPulledRecords(to: session, baseline: preSyncBaselines[ObjectIdentifier(session)])
            }
        } catch let error as SyncAPIError {
            lastMessage = error.message
        } catch {
            lastMessage = error.localizedDescription
        }
        if let token = issuedQR, token.expiresAt < Date() {
            issuedQR = nil
            qrImage = nil
        }
        refreshStatus()
    }

    func checkAgain() async {
        await syncNow()
    }

    func retry() async {
        await syncNow()
    }

    func showPhoneQR() async {
        guard let engine else { return }
        do {
            let issued = try await engine.issuePhoneQR()
            issuedQR = issued
            qrImage = QRCodeImage.make(issued.qr)
            devices = (try? await engine.refreshDevices()) ?? engine.devices
            lastMessage = ""
        } catch let error as SyncAPIError {
            lastMessage = error.message
        } catch {
            lastMessage = error.localizedDescription
        }
        refreshStatus()
    }

    func dismissQR() {
        issuedQR = nil
        qrImage = nil
    }

    func refreshDevices() async {
        guard let engine else { return }
        do {
            devices = try await engine.refreshDevices()
            lastMessage = ""
        } catch let error as SyncAPIError {
            lastMessage = error.message
        } catch {
            lastMessage = error.localizedDescription
        }
        refreshStatus()
    }

    func revoke(_ deviceId: String) async {
        guard let engine else { return }
        do {
            try await engine.revokeDevice(id: deviceId)
            confirmRevokeId = nil
            devices = engine.devices
            lastMessage = ""
        } catch let error as SyncAPIError {
            lastMessage = error.message
        } catch {
            lastMessage = error.localizedDescription
        }
        refreshStatus()
    }

    func conflicts() -> [OpenConflict] { openConflicts }

    func resolve(conflict: OpenConflict, choice: ConflictChoice) async {
        guard let engine else { return }
        do {
            try await engine.resolve(conflict: conflict, choice: choice)
            for session in liveSessions() {
                await applyPulledRecords(to: session)
            }
            lastMessage = ""
        } catch let error as SyncAPIError {
            lastMessage = error.message
        } catch {
            lastMessage = error.localizedDescription
        }
        refreshStatus()
    }

    // MARK: - Session

    private func scheduleDebouncedSync(for session: ReaderSession) {
        guard engine != nil else { return }
        changedSessions[ObjectIdentifier(session)] = session
        debouncedSyncTask?.cancel()
        debouncedSyncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self else { return }
            // Cleared first, so the pass does not cancel the task it runs in.
            self.debouncedSyncTask = nil
            await self.syncNow()
        }
    }

    /// The book's snapshot, if its file or annotations changed since it was last
    /// ingested, or the engine still owes the server something from it.
    private func pendingIngest(for session: ReaderSession, engine: SyncEngine) -> (snapshot: BookSyncSnapshot, record: IngestedBook)? {
        guard let stamp = BookFileStamp(url: session.bookURL), let snapshot = snapshot(from: session) else { return nil }
        let record = IngestedBook(signature: BookIngestSignature(file: stamp, snapshot: snapshot), sha256: snapshot.sha256)
        if let last = ingested[ObjectIdentifier(session)], last.signature == record.signature,
           !engine.needsReingest(sha256: last.sha256) { return nil }
        return (snapshot, record)
    }

    private func liveSessions() -> [ReaderSession] {
        var result: [ReaderSession] = []
        var staleKeys: [ObjectIdentifier] = []
        for (key, wrapper) in openSessions {
            if let session = wrapper.session {
                result.append(session)
            } else {
                staleKeys.append(key)
            }
        }
        for key in staleKeys {
            openSessions.removeValue(forKey: key)
            deferredEditorBaselines.removeValue(forKey: key)
        }
        return result
    }

    /// Never reads the file's bytes.
    private func snapshot(from session: ReaderSession) -> BookSyncSnapshot? {
        guard session.supportsSync else { return nil }
        let url = session.bookURL
        let format = session.bookKind.rawValue
        let docId = session.isPDF
            ? session.package.notes.frontMatter.pdfID
            : (session.isEPUB ? session.package.notes.frontMatter.epubID : nil)
        let fileSize = session.bookData.count
        let locator: SyncLocator
        if session.isPDF {
            locator = .pdf(page: session.package.state.page)
        } else if session.isEPUB {
            locator = .epub(cfi: EPUBPosition.chapterStart(cfi: session.currentEPUBCFI()))
        } else {
            let progression = session.pageCount > 1
                ? Double(min(max(session.page - 1, 0), session.pageCount - 1)) / Double(session.pageCount - 1)
                : nil
            locator = .markdown(
                anchor: MarkdownPosition.sectionAnchor(session.currentLocation()),
                progression: progression
            )
        }
        var snapshot = BookSyncSnapshot(
            fileURL: url,
            sha256: session.fingerprint,
            fileSize: fileSize,
            format: format,
            title: url.deletingPathExtension().lastPathComponent,
            docId: docId,
            highlights: session.package.highlights.highlights,
            notes: session.package.notes.notes,
            words: session.package.words.words,
            locator: locator
        )
        if !session.viewRestorePending { snapshot.place = session.placeRead }
        return snapshot
    }

    // MARK: - Other devices

    /// The last place another device was at in each of these books, by fingerprint.
    func placesElsewhere(in fingerprints: [String]) -> [String: PlaceElsewhere] {
        guard let engine else { return [:] }
        var books: [String: String] = [:]
        for fingerprint in fingerprints {
            books[fingerprint] = fingerprint
            if let id = engine.store.bookId(forSha256: Self.sha(fingerprint)) { books[id] = fingerprint }
        }
        let others = engine.positions(forBookIds: Set(books.keys)).filter { $0.deviceId != engine.macDeviceId && $0.placeRead != nil }
        return Dictionary(grouping: others) { books[$0.bookId] ?? $0.bookId }.compactMapValues { positions in
            guard let newest = RecordEnvelope.newestPosition(positions), let place = newest.placeRead, let position = newest.readingPosition else { return nil }
            var section = place.section
            if section == nil, case .pdf(let page, _) = newest.positionLocator { section = "Page \(page)" }
            return PlaceElsewhere(device: label(for: newest.deviceId), read: place.read, line: place.line, section: section, position: position)
        }
    }

    /// Where another device went on in an open book after its page was last moved here.
    func placeSince(_ session: ReaderSession) -> PlaceElsewhere? {
        guard session.supportsSync, let place = placesElsewhere(in: [session.fingerprint])[session.fingerprint], place.read > session.readAt else { return nil }
        return place
    }

    private func label(for deviceId: String?) -> String {
        let device = devices.first { $0.deviceId == deviceId }
        return device?.isPhone == true ? "your phone" : device?.name ?? "another device"
    }

    private static func sha(_ fingerprint: String) -> String {
        fingerprint.hasPrefix("sha256:") ? String(fingerprint.dropFirst(7)) : fingerprint
    }

    private func stageDeferredMutationsOnClose(for session: ReaderSession) -> Bool {
        guard let engine, session.supportsSync else { return false }
        session.flushNoteBodies()
        let key = ObjectIdentifier(session)
        let fingerprint = session.fingerprint
        let sha = fingerprint.hasPrefix("sha256:") ? String(fingerprint.dropFirst(7)) : fingerprint
        let bookId = engine.store.bookId(forSha256: sha) ?? fingerprint
        let staged = engine.stageDeferredSessionMutations(
            bookIds: [bookId, fingerprint],
            baseline: deferredEditorBaselines[key],
            liveHighlights: session.package.highlights.highlights,
            liveNotes: session.package.notes.notes,
            liveWords: session.package.words.words
        )
        return !staged.isEmpty
    }

    private func retryDeferredProjectionAfterNoteEditClosed(for session: ReaderSession) async {
        guard !isSyncing, let engine, session.supportsSync else { return }
        let key = ObjectIdentifier(session)
        let fingerprint = session.fingerprint
        let sha = fingerprint.hasPrefix("sha256:") ? String(fingerprint.dropFirst(7)) : fingerprint
        let bookId = engine.store.bookId(forSha256: sha) ?? fingerprint
        let hasPending = !engine.peekPendingProjectionRecords(forBookIds: [bookId, fingerprint]).isEmpty
        guard deferredEditorBaselines[key] != nil || hasPending else { return }
        await applyPulledRecords(to: session, baseline: deferredEditorBaselines[key])
    }

    private func applyPulledRecords(to session: ReaderSession, baseline: SessionSyncBaseline? = nil) async {
        guard let engine, session.supportsSync else { return }
        let key = ObjectIdentifier(session)
        let fingerprint = session.fingerprint
        let sha = fingerprint.hasPrefix("sha256:") ? String(fingerprint.dropFirst(7)) : fingerprint
        let bookId = engine.store.bookId(forSha256: sha) ?? fingerprint
        // Protect in-flight edits made during the sync pass and leave skipped records queued
        // in SQLite/memory so they are never permanently dropped.
        let bookIds: Set<String> = [bookId, fingerprint]
        let activeNoteIDs = Set(session.noteEdits.tokens.compactMap { token -> String? in
            guard let editKey = session.noteEdits.annotationID(for: token) else { return nil }
            return AnnotationIndex.resolve(id: editKey, in: session.package)?.note?.id ?? editKey
        })
        let effectiveBaseline = deferredEditorBaselines[key] ?? baseline
        let plan = engine.planSessionProjection(
            bookIds: bookIds,
            baseline: effectiveBaseline,
            liveHighlights: session.package.highlights.highlights,
            liveNotes: session.package.notes.notes,
            liveWords: session.package.words.words,
            activeEditingNoteIDs: activeNoteIDs
        )
        if !plan.deferredForActiveEditors.isEmpty {
            if deferredEditorBaselines[key] == nil {
                deferredEditorBaselines[key] = effectiveBaseline ?? SessionSyncBaseline(
                    highlights: session.package.highlights.highlights,
                    notes: session.package.notes.notes,
                    words: session.package.words.words,
                    store: engine.store,
                    bookIds: bookIds
                )
            }
        } else {
            deferredEditorBaselines.removeValue(forKey: key)
        }
        if !plan.recordsToProject.isEmpty {
            VaultRecordProjector.shared.apply(records: plan.recordsToProject, to: session)
        }
        if plan.needsFollowUpSync {
            changedSessions[key] = session
            if isSyncing {
                syncAgain = true
            } else {
                scheduleDebouncedSync(for: session)
            }
        }
    }

    func applyOpeningPosition(to session: ReaderSession) {
        // Positions apply only when a book is opened, never mid-session.
        guard let engine, session.supportsSync else { return }
        let fingerprint = session.fingerprint
        let sha = fingerprint.hasPrefix("sha256:") ? String(fingerprint.dropFirst(7)) : fingerprint
        let bookId = engine.store.bookId(forSha256: sha) ?? fingerprint
        guard let newest = RecordEnvelope.newestPosition(engine.positions(forBookIds: [bookId, fingerprint])),
              newest.deviceId != engine.macDeviceId, let locator = newest.positionLocator, var opening = newest.readingPosition else { return }
        let here = LibraryIndexRepository.shared.load().documents.last { $0.fingerprint == fingerprint }
        // This Mac has gone on in the book since.
        if let read = newest.placeRead?.read, let own = here?.read, own >= read { return }
        // A chapter is long, so two places in it are the same only when they are at the same line.
        let sameLine = opening.quote == nil || opening.quote == here?.line
        let previous = ReadingPosition(page: session.package.state.page, scrollY: session.package.state.scrollY)
        switch locator {
        case .pdf(let page, _) where session.isPDF:
            guard page >= 1, page <= session.pageCount, page != previous.page || !sameLine else { return }
        case .epub(let cfi, _) where session.isEPUB:
            guard !sameLine || !EPUBPosition.sameChapter(cfi, session.currentEPUBCFI()) else { return }
        case .markdown(let anchor, _) where session.isMarkdown:
            guard !sameLine || !MarkdownPosition.sameSection(anchor, session.currentLocation()) else { return }
        case .pdf, .epub, .markdown, .other:
            return
        }
        opening.page = min(max(opening.page ?? 1, 1), session.pageCount)
        if here?.line != nil { session.recordJump(from: previous, to: opening) }
        session.setOpeningPosition(opening)
        session.openedFrom = label(for: newest.deviceId)
    }
}

enum QRCodeImage {
    static func make(_ payload: String) -> NSImage? {
        let data = Data(payload.utf8)
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: NSSize(width: 160, height: 160))
        image.addRepresentation(rep)
        return image
    }
}
