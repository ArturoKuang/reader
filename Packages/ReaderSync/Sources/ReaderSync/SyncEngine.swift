import Foundation
import ReaderCore

public struct BookSyncSnapshot: Sendable {
    public var fileURL: URL
    public let sha256: String
    public let fingerprint: String
    public let fileSize: Int
    private let cachedFileData: Data?
    public var format: String
    public var title: String
    public var docId: String?
    public var highlights: [HighlightEntry]
    public var notes: [NoteEntry]
    public var words: [WordEntry]
    public var locator: SyncLocator
    /// Nil until the page is on screen.
    public var place: PlaceRead?

    public init(
        fileURL: URL,
        fileData: Data,
        format: String,
        title: String,
        docId: String?,
        highlights: [HighlightEntry],
        notes: [NoteEntry],
        words: [WordEntry],
        locator: SyncLocator
    ) {
        let hex = SHA256.hex(fileData)
        self.fileURL = fileURL
        self.sha256 = hex
        self.fingerprint = "sha256:" + hex
        self.fileSize = fileData.count
        self.cachedFileData = fileData
        self.format = format
        self.title = title
        self.docId = docId
        self.highlights = highlights
        self.notes = notes
        self.words = words
        self.locator = locator
    }

    /// Lightweight initializer that avoids reading full book bytes on the UI thread;
    /// file data is only loaded on demand if a blob upload is actually needed.
    public init(
        fileURL: URL,
        sha256: String,
        fileSize: Int,
        format: String,
        title: String,
        docId: String?,
        highlights: [HighlightEntry],
        notes: [NoteEntry],
        words: [WordEntry],
        locator: SyncLocator
    ) {
        let cleanHex = sha256.hasPrefix("sha256:") ? String(sha256.dropFirst(7)) : sha256
        self.fileURL = fileURL
        self.sha256 = cleanHex
        self.fingerprint = "sha256:" + cleanHex
        self.fileSize = fileSize
        self.cachedFileData = nil
        self.format = format
        self.title = title
        self.docId = docId
        self.highlights = highlights
        self.notes = notes
        self.words = words
        self.locator = locator
    }

    public var fileData: Data {
        cachedFileData ?? (try? Data(contentsOf: fileURL)) ?? Data()
    }

    func loadFileData() throws -> Data {
        if let cachedFileData { return cachedFileData }
        return try Data(contentsOf: fileURL)
    }
}

public final class SyncEngine: @unchecked Sendable {
    /// SYNC_SPEC §5.3: at most 500 changes and 8 MiB per batch (use 7.5 MiB headroom for envelope framing).
    private static let maxBatchChanges = 500
    private static let maxBatchBytes = 7_500_000
    private static let maxPullPages = 500

    public let store: SyncStore
    public let credentials: CredentialStoring
    public let http: SyncHTTPClient
    public let api: TailDriveAPI
    public var vaultRoot: URL?

    private let lock = NSLock()
    private let pairingGate = PairingGate()
    private let syncGate = SerialAsyncGate()

    private var _devices: [PairedDevice] = []
    private var _lastQR: IssuedPairingToken?
    private var _unreachable = false
    private var _syncing = false
    private var _lastError: String?
    private var _appliedRecords: [RecordEnvelope] = []
    private var _pendingProjectionRecords: [RecordEnvelope] = []

    public var devices: [PairedDevice] {
        lock.lock(); defer { lock.unlock() }
        return _devices
    }
    public var lastQR: IssuedPairingToken? {
        lock.lock(); defer { lock.unlock() }
        return _lastQR
    }
    public var unreachable: Bool {
        lock.lock(); defer { lock.unlock() }
        return _unreachable
    }
    public var syncing: Bool {
        lock.lock(); defer { lock.unlock() }
        return _syncing
    }
    public var lastError: String? {
        lock.lock(); defer { lock.unlock() }
        return _lastError
    }
    public var appliedRecords: [RecordEnvelope] {
        lock.lock(); defer { lock.unlock() }
        return _appliedRecords
    }

    /// Returns newly pulled or conflict-resolved records waiting to be projected into open sessions
    /// without clearing them from SQLite or memory.
    public func peekPendingProjectionRecords(forBookIds bookIds: Set<String>) -> [RecordEnvelope] {
        guard !bookIds.isEmpty else { return [] }
        let persisted = store.pendingProjectionEnvelopes(forBookIds: bookIds)

        lock.lock()
        let matchedMemory = _pendingProjectionRecords.filter { bookIds.contains($0.bookId) }
        lock.unlock()

        var byKey: [RecordKey: RecordEnvelope] = [:]
        var order: [RecordKey] = []
        for envelope in persisted + matchedMemory {
            let key = RecordKey(bookId: envelope.bookId, kind: envelope.kind, recordId: envelope.recordId)
            if byKey[key] == nil { order.append(key) }
            byKey[key] = envelope
        }
        return order.compactMap { byKey[$0] }
    }

    /// Marks the given records as projected, clearing only those keys from SQLite and memory.
    /// Any other pending records stay queued so skipped records are never permanently dropped.
    public func acknowledgeProjectedRecords(_ records: [RecordEnvelope]) {
        guard !records.isEmpty else { return }
        let keys = Set(records.map { RecordKey(bookId: $0.bookId, kind: $0.kind, recordId: $0.recordId) })
        store.clearPendingProjection(keys: keys.map { ($0.bookId, $0.kind, $0.recordId) })

        lock.lock()
        _pendingProjectionRecords.removeAll { record in
            keys.contains(RecordKey(bookId: record.bookId, kind: record.kind, recordId: record.recordId))
        }
        lock.unlock()
    }

    /// Requeues previously taken records that could not yet be projected.
    public func requeuePendingProjectionRecords(_ records: [RecordEnvelope]) {
        guard !records.isEmpty else { return }
        for envelope in records where envelope.kind != .position && envelope.kind != .book {
            store.setPendingProjection(
                bookId: envelope.bookId,
                kind: envelope.kind,
                recordId: envelope.recordId,
                pending: true
            )
        }
        lock.lock()
        var pendingIndex: [RecordKey: Int] = [:]
        for (i, item) in _pendingProjectionRecords.enumerated() {
            pendingIndex[RecordKey(bookId: item.bookId, kind: item.kind, recordId: item.recordId)] = i
        }
        for envelope in records where envelope.kind != .position && envelope.kind != .book {
            let key = RecordKey(bookId: envelope.bookId, kind: envelope.kind, recordId: envelope.recordId)
            if let existing = pendingIndex[key] {
                _pendingProjectionRecords[existing] = envelope
            } else {
                pendingIndex[key] = _pendingProjectionRecords.count
                _pendingProjectionRecords.append(envelope)
            }
        }
        lock.unlock()
    }

    /// Returns newly pulled or conflict-resolved records matching `shouldTake`.
    /// Only accepted records are cleared from SQLite and memory; skipped records stay queued.
    public func takePendingProjectionRecords(
        forBookIds bookIds: Set<String>,
        where shouldTake: (RecordEnvelope) -> Bool
    ) -> [RecordEnvelope] {
        let candidates = peekPendingProjectionRecords(forBookIds: bookIds)
        let accepted = candidates.filter(shouldTake)
        acknowledgeProjectedRecords(accepted)
        return accepted
    }

    /// Returns newly pulled or conflict-resolved records waiting to be projected into open sessions.
    /// Reads durable pending records from SQLite (surviving restarts) and clears their pending flag.
    public func takePendingProjectionRecords(forBookIds bookIds: Set<String>) -> [RecordEnvelope] {
        takePendingProjectionRecords(forBookIds: bookIds, where: { _ in true })
    }

    /// Stages a local edit or deletion that happened in memory while a sync pass was in flight,
    /// using the record's pre-sync `baseVersion` so the next push opens a proper server conflict
    /// instead of silently overwriting either the local edit or the newly pulled remote change.
    public func stageMidPassLocalMutation(
        bookId: String,
        kind: RecordKind,
        recordId: String,
        baseVersion: Int,
        deleted: Bool,
        payload: JSONObject?
    ) {
        let payloadData = deleted ? nil : payload.map { JSONSupport.data($0) }
        let item = OutboxItem(
            changeId: newChangeId(),
            batchId: newBatchId(),
            bookId: bookId,
            kind: kind,
            recordId: recordId,
            baseVersion: baseVersion,
            deleted: deleted,
            payloadJSON: payloadData,
            clientTime: isoNow()
        )
        _ = try? store.inTransaction {
            store.mergeOutbox(for: (bookId, kind, recordId), into: item)
            store.upsertRecord(LocalRecordState(
                bookId: bookId,
                kind: kind,
                recordId: recordId,
                serverVersion: baseVersion,
                dirty: true,
                deleted: deleted,
                payloadJSON: payloadData,
                pendingProjection: false
            ))
        }
        lock.lock()
        _pendingProjectionRecords.removeAll { $0.bookId == bookId && $0.kind == kind && $0.recordId == recordId }
        if deleted {
            _appliedRecords.removeAll { $0.bookId == bookId && $0.kind == kind && $0.recordId == recordId }
        }
        lock.unlock()
    }

    /// Persisted position envelopes for opening-position restoration across restarts.
    public func positions(forBookIds bookIds: Set<String>) -> [RecordEnvelope] {
        let persisted = store.positions(forBookIds: bookIds)
        lock.lock()
        let inMemory = _appliedRecords.filter { $0.kind == .position && bookIds.contains($0.bookId) && !$0.deleted }
        lock.unlock()
        var byKey: [RecordKey: RecordEnvelope] = [:]
        for envelope in persisted + inMemory {
            let key = RecordKey(bookId: envelope.bookId, kind: envelope.kind, recordId: envelope.recordId)
            if let existing = byKey[key], (existing.seq ?? 0) > (envelope.seq ?? 0) {
                continue
            }
            byKey[key] = envelope
        }
        return Array(byKey.values)
    }

    public init(
        directory: URL,
        configuration: SyncClientConfiguration,
        credentials: CredentialStoring,
        transport: SyncTransporting = URLSessionSyncTransport()
    ) throws {
        self.store = try SyncStore(directory: directory)
        self.credentials = credentials
        // The credential is read from the keychain on first use, not here: that read can
        // show a prompt, and building the engine should not.
        let http = SyncHTTPClient(configuration: configuration, credential: nil, transport: transport)
        self.http = http
        self.api = TailDriveAPI(http: http)
        if !configuration.deviceName.isEmpty {
            store.deviceName = configuration.deviceName
        }
    }

    /// Never touches the keychain: `status()` runs on every refresh.
    /// The server id is saved in the sync database when the Mac pairs.
    public var isPaired: Bool {
        if let credential = http.credential, !credential.isEmpty { return true }
        return !(store.serverId ?? "").isEmpty
    }

    public var macDeviceId: String { store.deviceId }

    public func status() -> SyncStatusSnapshot {
        let conflicts = store.conflicts()
        let waiting = store.waitingBookCount()
        let paired = isPaired
        lock.lock()
        let isUnreachable = _unreachable
        let isSyncing = _syncing
        let errorText = _lastError
        lock.unlock()
        let state = SyncChipState.resolve(
            unreachable: isUnreachable,
            storageFull: store.storageFull || waiting > 0,
            conflictCount: conflicts.count,
            offline: !paired,
            syncing: isSyncing
        )
        return SyncStatusSnapshot(
            state: state,
            conflictCount: conflicts.count,
            waitingBookCount: waiting,
            lastError: errorText,
            hostCaption: http.configuration.hostCaption,
            isPaired: paired
        )
    }

    public func conflicts() -> [OpenConflict] { store.conflicts() }

    public func waitingBooks() -> [(sha256: String, title: String, filename: String, size: Int)] {
        store.waitingBooks()
    }

    // MARK: - Pairing

    @discardableResult
    public func ensureMacPaired() async throws -> RedeemResponse {
        try await pairingGate.run {
            try await self.performEnsureMacPaired()
        }
    }

    private func performEnsureMacPaired() async throws -> RedeemResponse {
        if let credential = try restoreCredential() {
            return RedeemResponse(deviceId: store.deviceId, credential: credential, serverId: store.serverId ?? "", kind: .mac)
        }
        let issued = try await api.issuePairingToken(kind: .mac)
        let redeemed = try await api.redeem(
            token: issued.token,
            deviceId: store.deviceId,
            name: store.deviceName ?? http.configuration.deviceName,
            platform: "macos",
            appVersion: http.configuration.appVersion
        )
        try saveCredential(redeemed)
        return redeemed
    }

    public func issuePhoneQR() async throws -> IssuedPairingToken {
        try await ensureMacPaired()
        let issued = try await api.issuePairingToken(kind: .phone)
        lock.withLock {
            _lastQR = issued
        }
        return issued
    }

    public func refreshDevices() async throws -> [PairedDevice] {
        try await ensureMacPaired()
        let list = try await api.devices()
        let active = list.filter { !$0.revoked }
        lock.withLock {
            _devices = active
            _unreachable = false
            _lastError = nil
        }
        return active
    }

    public func revokeDevice(id: String) async throws {
        try await ensureMacPaired()
        try await api.revokeDevice(id)
        lock.withLock {
            _devices = _devices.filter { $0.deviceId != id }
        }
    }

    // MARK: - Sync loop

    public func sync(snapshot: BookSyncSnapshot? = nil) async throws {
        try await sync(snapshots: snapshot.map { [$0] } ?? [])
    }

    public func sync(snapshots: [BookSyncSnapshot]) async throws {
        try await syncGate.run {
            self.setSyncing(true)
            defer { self.setSyncing(false) }
            do {
                try await self.ensureMacPaired()
                for snapshot in snapshots {
                    try await self.performIngest(snapshot)
                }
                try await self.performPushOutbox()
                try await self.performPullAll()
                if self.store.storageFull || self.store.waitingBookCount() > 0 {
                    try await self.performRetryWaitingUploads()
                }
                _ = try? await self.refreshDevices()
            } catch let error as SyncAPIError {
                self.handleAPIError(error)
                throw error
            }
        }
    }

    public func ingest(_ snapshot: BookSyncSnapshot) async throws {
        try await syncGate.run {
            _ = try self.restoreCredential()
            try await self.performIngest(snapshot)
        }
    }

    public func resolve(conflict: OpenConflict, choice: ConflictChoice) async throws {
        try await syncGate.run {
            _ = try self.restoreCredential()
            let macIds = Set(self.devices.filter(\.isMac).map(\.deviceId) + [self.macDeviceId])
            let prepared = try ConflictResolution.prepare(conflict: conflict, choice: choice, macDeviceIds: macIds)
            do {
                let serverResult = try await self.api.resolve(conflictId: conflict.conflictId, request: prepared.request)
                let resolvedVersion = serverResult.version > 0
                    ? serverResult.version
                    : ConflictResolution.currentHeadVersion(conflict) + 1
                self.store.removeConflict(conflict.conflictId)
                // Apply the winning record through the normal vault writer, never as a conflict file.
                let envelope = RecordEnvelope(
                    bookId: conflict.bookId,
                    kind: conflict.kind,
                    recordId: conflict.recordId,
                    version: resolvedVersion,
                    baseVersion: prepared.request.baseVersion,
                    deleted: prepared.request.deleted,
                    deviceId: self.macDeviceId,
                    changeId: prepared.request.changeId,
                    clientTime: isoNow(),
                    seq: serverResult.seq > 0 ? serverResult.seq : nil,
                    payload: prepared.request.payload,
                    conflict: nil
                )
                let payloadData = envelope.payload.map { JSONSupport.data($0) }
                let shouldProject = envelope.kind != .position && envelope.kind != .book
                self.store.recordPulled(envelope, payloadJSON: payloadData, pendingProjection: shouldProject)
                self.recordApplied([envelope])
            } catch let error as SyncAPIError where error.status == 409 && error.errorCode == .alreadyResolved {
                self.store.removeConflict(conflict.conflictId)
                try? await self.performPullAll()
            }
        }
    }

    public func retryWaitingUploads() async throws {
        try await syncGate.run {
            _ = try self.restoreCredential()
            try await self.performRetryWaitingUploads()
        }
    }

    // MARK: - Internals

    private func setSyncing(_ value: Bool) {
        lock.lock()
        _syncing = value
        lock.unlock()
    }

    private func setUnreachable(_ value: Bool, error: String? = nil) {
        lock.lock()
        _unreachable = value
        _lastError = error
        lock.unlock()
    }

    private func handleAPIError(_ error: SyncAPIError) {
        if error.isNetwork {
            setUnreachable(true, error: error.message)
        } else if error.isUnauthorized {
            credentials.delete(account: SyncKeychainAccount.credential)
            http.credential = nil
            setUnreachable(false, error: error.message)
        } else {
            lock.lock()
            _lastError = error.message
            lock.unlock()
        }
    }

    private func performIngest(_ snapshot: BookSyncSnapshot) async throws {
        let bookId = try await registerAndMaybeUpload(snapshot)
        enqueueLocalRecords(snapshot, bookId: bookId)
    }

    private func performRetryWaitingUploads() async throws {
        for book in store.waitingBooksWithPaths() {
            do {
                let head = try await api.headBlob(sha256: book.sha256)
                if head.complete {
                    store.clearWaiting(sha256: book.sha256)
                    continue
                }
                guard let path = book.filePath,
                      let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                      SHA256.hex(data) == book.sha256 else {
                    continue
                }
                try await api.uploadBlob(sha256: book.sha256, data: data, existingOffset: head.offset)
                store.clearWaiting(sha256: book.sha256)
            } catch let error as SyncAPIError where error.isDiskFull {
                store.storageFull = true
                return
            } catch let error as SyncAPIError where error.isNetwork {
                setUnreachable(true, error: error.message)
                return
            }
        }
    }

    /// Loads the saved credential into the HTTP client the first time it is needed.
    /// Returns nil when this Mac has never paired. Throws when the keychain refused, so a
    /// denied prompt does not make Reader pair again as a new device.
    @discardableResult
    private func restoreCredential() throws -> String? {
        if let credential = http.credential, !credential.isEmpty { return credential }
        switch credentials.lookup(account: SyncKeychainAccount.credential) {
        case .found(let credential):
            http.credential = credential
            recoverIdentifiersIfNeeded()
            return credential
        case .notFound:
            return nil
        case .unavailable(let status):
            let error = SyncAPIError(
                status: 0,
                code: "keychain",
                message: "Reader can't read its sync credential from the Keychain (\(status)). Quit and reopen Reader, then allow access."
            )
            lock.withLock {
                _lastError = error.message
            }
            throw error
        }
    }

    /// Device and server ids live in the sync database. Older builds also kept them in the
    /// keychain; read those only if the database lost its copy.
    private func recoverIdentifiersIfNeeded() {
        if (store.meta("deviceId") ?? "").isEmpty,
           let deviceId = credentials.legacyValue(account: SyncKeychainAccount.deviceId), !deviceId.isEmpty {
            store.setMeta("deviceId", deviceId)
        }
        if (store.serverId ?? "").isEmpty,
           let serverId = credentials.legacyValue(account: SyncKeychainAccount.serverId), !serverId.isEmpty {
            store.serverId = serverId
        }
    }

    private func saveCredential(_ redeemed: RedeemResponse) throws {
        // Only the credential is secret. The ids go to the sync database, not the keychain.
        try credentials.save(account: SyncKeychainAccount.credential, secret: redeemed.credential)
        store.setMeta("deviceId", redeemed.deviceId)
        store.serverId = redeemed.serverId
        http.credential = redeemed.credential
    }

    private func registerAndMaybeUpload(_ snapshot: BookSyncSnapshot) async throws -> String {
        let sha = snapshot.sha256
        if let existing = store.bookId(forSha256: sha) {
            if store.isWaitingForSpace(sha256: sha) {
                try await uploadBook(snapshot)
            }
            return existing
        }
        let registered = try await api.registerBook(
            sha256: sha,
            size: snapshot.fileSize,
            format: snapshot.format,
            title: snapshot.title,
            filename: snapshot.fileURL.lastPathComponent,
            docId: snapshot.docId
        )
        store.rememberBook(
            sha256: sha,
            bookId: registered.bookId,
            format: snapshot.format,
            title: snapshot.title,
            filename: snapshot.fileURL.lastPathComponent,
            docId: snapshot.docId,
            size: snapshot.fileSize,
            waitingForSpace: false,
            filePath: snapshot.fileURL.path
        )
        try await uploadBook(snapshot)
        return registered.bookId
    }

    private func uploadBook(_ snapshot: BookSyncSnapshot) async throws {
        let sha = snapshot.sha256
        do {
            let head = try await api.headBlob(sha256: sha)
            if head.complete {
                store.clearWaiting(sha256: sha)
                return
            }
            let data = try snapshot.loadFileData()
            try await api.uploadBlob(sha256: sha, data: data, existingOffset: head.offset)
            store.clearWaiting(sha256: sha)
        } catch let error as SyncAPIError where error.isDiskFull {
            store.storageFull = true
            store.rememberBook(
                sha256: sha,
                bookId: store.bookId(forSha256: sha),
                format: snapshot.format,
                title: snapshot.title,
                filename: snapshot.fileURL.lastPathComponent,
                docId: snapshot.docId,
                size: snapshot.fileSize,
                waitingForSpace: true,
                filePath: snapshot.fileURL.path
            )
            // Record pushes keep going; book upload waits.
        }
    }

    private struct RecordKey: Hashable {
        let bookId: String
        let kind: RecordKind
        let recordId: String
    }

    private func recordApplied(_ records: [RecordEnvelope]) {
        guard !records.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var appliedIndex: [RecordKey: Int] = [:]
        appliedIndex.reserveCapacity(_appliedRecords.count)
        for (i, item) in _appliedRecords.enumerated() {
            appliedIndex[RecordKey(bookId: item.bookId, kind: item.kind, recordId: item.recordId)] = i
        }
        var pendingIndex: [RecordKey: Int] = [:]
        pendingIndex.reserveCapacity(_pendingProjectionRecords.count)
        for (i, item) in _pendingProjectionRecords.enumerated() {
            pendingIndex[RecordKey(bookId: item.bookId, kind: item.kind, recordId: item.recordId)] = i
        }
        for envelope in records {
            let key = RecordKey(bookId: envelope.bookId, kind: envelope.kind, recordId: envelope.recordId)
            if let existing = appliedIndex[key] {
                _appliedRecords[existing] = envelope
            } else {
                appliedIndex[key] = _appliedRecords.count
                _appliedRecords.append(envelope)
            }
            if envelope.kind != .position && envelope.kind != .book {
                if let pending = pendingIndex[key] {
                    _pendingProjectionRecords[pending] = envelope
                } else {
                    pendingIndex[key] = _pendingProjectionRecords.count
                    _pendingProjectionRecords.append(envelope)
                }
            }
        }
    }

    private func dropLocallyDeletedFromApplied(bookId: String, kind: RecordKind, recordId: String) {
        lock.lock()
        defer { lock.unlock() }
        _appliedRecords.removeAll { $0.bookId == bookId && $0.kind == kind && $0.recordId == recordId }
        _pendingProjectionRecords.removeAll { $0.bookId == bookId && $0.kind == kind && $0.recordId == recordId }
    }

    private func enqueueLocalRecords(_ snapshot: BookSyncSnapshot, bookId: String) {
        let existingRecords = store.records(bookId: bookId)
        var existingByKey: [RecordKey: LocalRecordState] = [:]
        existingByKey.reserveCapacity(existingRecords.count)
        for record in existingRecords {
            existingByKey[RecordKey(bookId: bookId, kind: record.kind, recordId: record.recordId)] = record
        }

        var liveKeys = Set<RecordKey>()
        let batchId = newBatchId()
        let now = isoNow()
        var deletedKeys: [(RecordKind, String)] = []
        var clearedPendingKeys = Set<RecordKey>()

        _ = try? store.inTransaction {
            func enqueue(kind: RecordKind, recordId: String, payload: JSONObject?, deleted: Bool = false) {
                let key = RecordKey(bookId: bookId, kind: kind, recordId: recordId)
                if !deleted {
                    liveKeys.insert(key)
                }
                let current = existingByKey[key]
                let payloadData = payload.map { JSONSupport.data($0) }
                if let current, !current.dirty {
                    if current.pendingProjection {
                        // A pulled remote update (or delete) is waiting to project into the session.
                        if let pinnedVersion = current.projectedVersion, let pinnedDeleted = current.projectedDeleted {
                            // Compare the live session record against the pinned pre-projection baseline,
                            // never against the unprojected remote version/payload.
                            if pinnedDeleted == deleted && (deleted || current.projectedPayloadJSON == payloadData) {
                                // Session is still at its pre-projection baseline (untouched locally):
                                // leave the pending remote update/delete queued for projection.
                                return
                            }
                            if current.deleted == deleted && (deleted || current.payloadJSON == payloadData) {
                                // Session independently matches the pulled remote record; clear pending flag.
                                store.clearPendingProjection(keys: [(bookId, kind, recordId)])
                                var converged = current
                                converged.pendingProjection = false
                                converged.projectedVersion = nil
                                converged.projectedDeleted = nil
                                converged.projectedPayloadJSON = nil
                                existingByKey[key] = converged
                                clearedPendingKeys.insert(key)
                                return
                            }
                            // Session diverged from the pinned pre-projection baseline (e.g. a flushed draft
                            // edited against v1 while remote advanced to v2/v3 or deleted at v2):
                            // stage against `pinnedVersion` so the server sees the true conflict.
                            let item = OutboxItem(
                                changeId: newChangeId(),
                                batchId: batchId,
                                bookId: bookId,
                                kind: kind,
                                recordId: recordId,
                                baseVersion: pinnedVersion,
                                deleted: deleted,
                                payloadJSON: deleted ? nil : payloadData,
                                clientTime: now
                            )
                            store.mergeOutbox(for: (bookId, kind, recordId), into: item)
                            let updated = LocalRecordState(
                                bookId: bookId,
                                kind: kind,
                                recordId: recordId,
                                serverVersion: pinnedVersion,
                                dirty: true,
                                deleted: deleted,
                                payloadJSON: deleted ? nil : payloadData,
                                pendingProjection: false
                            )
                            store.upsertRecord(updated)
                            existingByKey[key] = updated
                            clearedPendingKeys.insert(key)
                            if deleted {
                                deletedKeys.append((kind, recordId))
                            }
                            return
                        }
                        // Legacy/unknown baseline (`projectedVersion == nil` or `projectedDeleted == nil`):
                        // identical content converges cleanly; any differing local entry must push at
                        // `baseVersion = 0` so the server opens a conflict instead of overwriting remote.
                        if current.deleted == deleted && (deleted || current.payloadJSON == payloadData) {
                            store.clearPendingProjection(keys: [(bookId, kind, recordId)])
                            var converged = current
                            converged.pendingProjection = false
                            converged.projectedVersion = nil
                            converged.projectedDeleted = nil
                            converged.projectedPayloadJSON = nil
                            existingByKey[key] = converged
                            clearedPendingKeys.insert(key)
                            return
                        }
                        let item = OutboxItem(
                            changeId: newChangeId(),
                            batchId: batchId,
                            bookId: bookId,
                            kind: kind,
                            recordId: recordId,
                            baseVersion: 0,
                            deleted: deleted,
                            payloadJSON: deleted ? nil : payloadData,
                            clientTime: now
                        )
                        store.mergeOutbox(for: (bookId, kind, recordId), into: item)
                        let updated = LocalRecordState(
                            bookId: bookId,
                            kind: kind,
                            recordId: recordId,
                            serverVersion: 0,
                            dirty: true,
                            deleted: deleted,
                            payloadJSON: deleted ? nil : payloadData,
                            pendingProjection: false
                        )
                        store.upsertRecord(updated)
                        existingByKey[key] = updated
                        clearedPendingKeys.insert(key)
                        if deleted {
                            deletedKeys.append((kind, recordId))
                        }
                        return
                    }
                    if current.deleted == deleted && (deleted || current.payloadJSON == payloadData) {
                        return
                    }
                }
                let base = current?.serverVersion ?? 0
                let item = OutboxItem(
                    changeId: newChangeId(),
                    batchId: batchId,
                    bookId: bookId,
                    kind: kind,
                    recordId: recordId,
                    baseVersion: base,
                    deleted: deleted,
                    payloadJSON: deleted ? nil : payloadData,
                    clientTime: now
                )
                store.mergeOutbox(for: (bookId, kind, recordId), into: item)
                let updated = LocalRecordState(
                    bookId: bookId,
                    kind: kind,
                    recordId: recordId,
                    serverVersion: base,
                    dirty: true,
                    deleted: deleted,
                    payloadJSON: deleted ? nil : payloadData,
                    pendingProjection: false
                )
                store.upsertRecord(updated)
                existingByKey[key] = updated
                if deleted {
                    deletedKeys.append((kind, recordId))
                }
            }

            let notesById = Dictionary(snapshot.notes.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            var linkedNoteIds = Set<String>()
            linkedNoteIds.reserveCapacity(snapshot.highlights.count)
            for highlight in snapshot.highlights {
                enqueue(kind: .highlight, recordId: highlight.id, payload: RecordAdapter.highlightPayload(highlight))
                if let noteId = highlight.noteID, let note = notesById[noteId] {
                    linkedNoteIds.insert(noteId)
                    enqueue(kind: .note, recordId: note.id, payload: RecordAdapter.notePayload(note, highlightId: highlight.id))
                }
            }
            for note in snapshot.notes where !linkedNoteIds.contains(note.id) {
                enqueue(kind: .note, recordId: note.id, payload: RecordAdapter.notePayload(note, highlightId: nil))
            }
            for word in snapshot.words {
                // SYNC_SPEC §10 D12: hand-entered vocabulary is never synced.
                if RecordAdapter.isHandWrittenVaultWord(word) { continue }
                let id = word.id.hasPrefix("w_") ? word.id : RecordAdapter.wordId(for: word.word)
                enqueue(kind: .word, recordId: id, payload: RecordAdapter.wordPayload(word))
                for lookup in word.lookups {
                    enqueue(kind: .lookup, recordId: lookup.id, payload: RecordAdapter.lookupPayload(lookup, wordId: id))
                }
            }

            // Propagate local deletions as tombstones so deleted notes, highlights, and words
            // stay deleted instead of being resurrected by sync pulls. Never tombstone records
            // that were freshly pulled and never existed in the open session yet.
            let deletableKinds: Set<RecordKind> = [.highlight, .note, .word, .lookup]
            for stored in existingRecords where deletableKinds.contains(stored.kind) && !stored.deleted {
                if stored.pendingProjection && (stored.projectedDeleted ?? true) {
                    continue
                }
                let key = RecordKey(bookId: bookId, kind: stored.kind, recordId: stored.recordId)
                if !liveKeys.contains(key) {
                    enqueue(kind: stored.kind, recordId: stored.recordId, payload: nil, deleted: true)
                }
            }

            let positionId = RecordAdapter.positionId(bookId: bookId, deviceId: store.deviceId)
            var payload = RecordAdapter.positionPayload(
                bookId: bookId,
                deviceId: store.deviceId,
                locator: snapshot.locator,
                place: snapshot.place
            )
            // A book is ingested again for a note that arrived from the phone, too. It was read when its place changed.
            if let stored = existingByKey[RecordKey(bookId: bookId, kind: .position, recordId: positionId)]?.payloadJSON
                .flatMap({ try? JSONSupport.jsonObject(from: $0) }),
               stored["locator"] == payload["locator"], let extras = stored["extras"], let known = PlaceRead(extras: extras.object),
               snapshot.place?.isSamePlace(as: known) != false {
                payload["extras"] = extras
            }
            enqueue(kind: .position, recordId: positionId, payload: payload)
        }

        if !clearedPendingKeys.isEmpty {
            lock.lock()
            _pendingProjectionRecords.removeAll { envelope in
                clearedPendingKeys.contains(RecordKey(bookId: envelope.bookId, kind: envelope.kind, recordId: envelope.recordId))
            }
            lock.unlock()
        }
        for (kind, recordId) in deletedKeys {
            dropLocallyDeletedFromApplied(bookId: bookId, kind: kind, recordId: recordId)
        }
    }

    private func performPushOutbox() async throws {
        let items = store.outbox()
        guard !items.isEmpty else { return }
        let batches = splitOutboxIntoBatches(items)
        for batchItems in batches {
            let distinctBatchIds = Set(batchItems.map(\.batchId))
            let batchId: String
            if distinctBatchIds.count == 1, let single = distinctBatchIds.first, !single.isEmpty {
                batchId = single
            } else {
                batchId = newBatchId()
                store.updateOutboxBatchId(batchId, forChangeIds: batchItems.map(\.changeId))
            }
            let itemsByChangeId = Dictionary(batchItems.map { ($0.changeId, $0) }, uniquingKeysWith: { _, latest in latest })
            let changes: [PushChange] = batchItems.map { item in
                let payload = item.payloadJSON.flatMap { try? JSONSupport.jsonObject(from: $0) }
                return PushChange(
                    changeId: item.changeId,
                    bookId: item.bookId,
                    kind: item.kind,
                    recordId: item.recordId,
                    baseVersion: item.baseVersion,
                    deleted: item.deleted,
                    clientTime: item.clientTime,
                    payload: payload
                )
            }
            do {
                let response = try await api.push(batchId: batchId, changes: changes)
                setUnreachable(false, error: nil)
                _ = try? store.inTransaction {
                    var toRemove: [String] = []
                    toRemove.reserveCapacity(response.results.count)
                    for result in response.results {
                        guard let item = itemsByChangeId[result.changeId] else {
                            switch result.outcome {
                            case .applied, .noop, .conflict:
                                toRemove.append(result.changeId)
                            case .rejected(let code, _) where code != .unknownBook:
                                toRemove.append(result.changeId)
                            case .rejected, .unknown:
                                break
                            }
                            continue
                        }
                        switch result.outcome {
                        case .applied(let version, _):
                            store.markCleanIfMatches(
                                bookId: item.bookId,
                                kind: item.kind,
                                recordId: item.recordId,
                                expectedPayloadJSON: item.payloadJSON,
                                expectedDeleted: item.deleted,
                                version: version
                            )
                            toRemove.append(result.changeId)
                        case .noop(let version, _):
                            if let version {
                                store.markCleanIfMatches(
                                    bookId: item.bookId,
                                    kind: item.kind,
                                    recordId: item.recordId,
                                    expectedPayloadJSON: item.payloadJSON,
                                    expectedDeleted: item.deleted,
                                    version: version
                                )
                            }
                            toRemove.append(result.changeId)
                        case .conflict:
                            toRemove.append(result.changeId)
                            store.upsertRecord(LocalRecordState(
                                bookId: item.bookId,
                                kind: item.kind,
                                recordId: item.recordId,
                                serverVersion: item.baseVersion,
                                dirty: false,
                                deleted: item.deleted,
                                payloadJSON: item.payloadJSON
                            ))
                        case .rejected(let code, _):
                            // Leave in the outbox only for transient unknown_book; clear dirty on permanent rejection so pulls aren't blocked.
                            if code == .unknownBook { continue }
                            toRemove.append(result.changeId)
                            store.clearDirty(bookId: item.bookId, kind: item.kind, recordId: item.recordId)
                        case .unknown:
                            break
                        }
                    }
                    store.removeOutbox(changeIds: toRemove)
                }
            } catch let error as SyncAPIError where error.isNetwork {
                setUnreachable(true, error: error.message)
                throw error
            }
        }
    }

    private func splitOutboxIntoBatches(_ items: [OutboxItem]) -> [[OutboxItem]] {
        var batches: [[OutboxItem]] = []
        var current: [OutboxItem] = []
        var currentBytes = 64
        for item in items {
            let estimated = 256 + (item.payloadJSON?.count ?? 4)
            if !current.isEmpty && (current.count >= Self.maxBatchChanges || currentBytes + estimated > Self.maxBatchBytes) {
                batches.append(current)
                current = []
                currentBytes = 64
            }
            current.append(item)
            currentBytes += estimated
        }
        if !current.isEmpty {
            batches.append(current)
        }
        return batches
    }

    private func performPullAll() async throws {
        let health: HealthResponse
        do {
            health = try await api.health()
        } catch let error as SyncAPIError {
            if error.isNetwork {
                setUnreachable(true, error: error.message)
            }
            throw error
        }
        if let previous = store.serverId, !previous.isEmpty, previous != health.serverId {
            store.resetForNewServer()
            store.serverId = health.serverId
        } else if store.serverId == nil {
            store.serverId = health.serverId
        }
        var since = store.cursor
        var accepted: [RecordEnvelope] = []
        var pagesFetched = 0
        while pagesFetched < Self.maxPullPages {
            pagesFetched += 1
            let page = try await api.pull(since: since)
            if !page.serverId.isEmpty && page.serverId != store.serverId {
                store.resetForNewServer()
                since = 0
                store.serverId = page.serverId
                accepted.removeAll()
                continue
            }
            var pageAccepted: [RecordEnvelope] = []
            _ = try? store.inTransaction {
                for change in page.changes {
                    if let conflict = change.conflict {
                        store.saveConflict(conflict, json: JSONSupport.data(conflict.jsonObject()))
                    }
                    if let existing = store.record(bookId: change.bookId, kind: change.kind, recordId: change.recordId), existing.dirty {
                        // Never overwrite a dirty local record; push and let the server decide.
                        continue
                    }
                    let payloadData = change.payload.map { JSONSupport.data($0) }
                    let shouldProject = change.kind != .position && change.kind != .book
                    store.recordPulled(change, payloadJSON: payloadData, pendingProjection: shouldProject)
                    pageAccepted.append(change)
                }
                store.cursor = page.cursor
            }
            accepted.append(contentsOf: pageAccepted)
            let progressed = page.cursor > since
            since = page.cursor
            if !page.hasMore || (!progressed && page.changes.isEmpty) { break }
        }
        setUnreachable(false, error: nil)
        recordApplied(accepted)
        if let listed = try? await api.conflicts() {
            let encoded = listed.map { (conflict: $0, json: JSONSupport.data($0.jsonObject())) }
            store.replaceConflicts(encoded)
        }
    }
}

/// Serializes Mac pairing so concurrent refreshDevices() / issuePhoneQR() / sync()
/// calls share one in-flight pair instead of racing on meta writes or double-redeeming.
private actor PairingGate {
    private var inFlight: Task<RedeemResponse, Error>?

    func run(_ operation: @escaping @Sendable () async throws -> RedeemResponse) async throws -> RedeemResponse {
        if let inFlight {
            return try await inFlight.value
        }
        let task = Task { try await operation() }
        inFlight = task
        defer { inFlight = nil }
        return try await task.value
    }
}

/// FIFO async gate ensuring at most one sync/ingest/resolve cycle mutates SyncStore and
/// pushes/pulls at a time, eliminating concurrent cursor/outbox/dirty races.
private actor SerialAsyncGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func run<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        if busy {
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }
        busy = true
        defer {
            if let next = waiters.first {
                waiters.removeFirst()
                next.resume()
            } else {
                busy = false
            }
        }
        return try await operation()
    }
}
