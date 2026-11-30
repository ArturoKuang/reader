import Foundation
import ReaderCore

/// Pre-sync per-record baseline of an open book session plus the `SyncStore` server versions
/// observed before `engine.sync(...)` started. Used to detect edits typed while a sync pass
/// was in flight so pulled records never overwrite them.
public struct SessionSyncBaseline: Sendable {
    public struct LookupSnapshot: Equatable, Sendable {
        public var wordId: String
        public var entry: LookupEntry

        public init(wordId: String, entry: LookupEntry) {
            self.wordId = wordId
            self.entry = entry
        }
    }

    public struct RecordVersionKey: Hashable, Sendable {
        public var bookId: String
        public var kind: RecordKind
        public var recordId: String

        public init(bookId: String, kind: RecordKind, recordId: String) {
            self.bookId = bookId
            self.kind = kind
            self.recordId = recordId
        }
    }

    public var highlightsById: [String: HighlightEntry]
    public var notesById: [String: NoteEntry]
    public var wordsById: [String: WordEntry]
    public var lookupsById: [String: LookupSnapshot]
    public var preSyncServerVersions: [RecordVersionKey: Int]

    public init(
        highlights: [HighlightEntry],
        notes: [NoteEntry],
        words: [WordEntry],
        store: SyncStore,
        bookIds: Set<String>
    ) {
        self.highlightsById = Dictionary(highlights.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        self.notesById = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var wMap: [String: WordEntry] = [:]
        var lMap: [String: LookupSnapshot] = [:]
        for word in words {
            if word.id.hasPrefix("hand_") || word.id.hasPrefix("hand-") { continue }
            let normalizedId = word.id.hasPrefix("w_") ? word.id : RecordAdapter.wordId(for: word.word)
            wMap[normalizedId] = word
            for lookup in word.lookups {
                lMap[lookup.id] = LookupSnapshot(wordId: normalizedId, entry: lookup)
            }
        }
        self.wordsById = wMap
        self.lookupsById = lMap

        var versions: [RecordVersionKey: Int] = [:]
        for bookId in bookIds {
            for rec in store.records(bookId: bookId) {
                versions[RecordVersionKey(bookId: bookId, kind: rec.kind, recordId: rec.recordId)] = rec.serverVersion
            }
        }
        self.preSyncServerVersions = versions
    }

    public func preSyncServerVersion(bookId: String, kind: RecordKind, recordId: String) -> Int {
        preSyncServerVersions[RecordVersionKey(bookId: bookId, kind: kind, recordId: recordId)] ?? 0
    }
}

public struct SessionProjectionPlan: Sendable {
    public var recordsToProject: [RecordEnvelope]
    public var skippedPendingRecords: [RecordEnvelope]
    public var deferredForActiveEditors: [RecordEnvelope]
    public var stagedConflictRecordIds: [String]
    public var needsFollowUpSync: Bool

    public init(
        recordsToProject: [RecordEnvelope] = [],
        skippedPendingRecords: [RecordEnvelope] = [],
        deferredForActiveEditors: [RecordEnvelope] = [],
        stagedConflictRecordIds: [String] = [],
        needsFollowUpSync: Bool = false
    ) {
        self.recordsToProject = recordsToProject
        self.skippedPendingRecords = skippedPendingRecords
        self.deferredForActiveEditors = deferredForActiveEditors
        self.stagedConflictRecordIds = stagedConflictRecordIds
        self.needsFollowUpSync = needsFollowUpSync
    }
}

extension SyncEngine {
    /// Plans which pending remote records may safely project into an open session without
    /// overwriting local edits made while `sync(...)` was in flight, and without dropping
    /// skipped records from the projection queue.
    ///
    /// - Records whose local store entry is already `dirty`, or locally `deleted` against a
    ///   non-delete remote record, are skipped and kept queued.
    /// - Notes actively open in an editor (`activeEditingNoteIDs`) are skipped and kept queued.
    /// - Records modified or deleted in memory relative to `baseline` are NOT overwritten;
    ///   instead, the live local mutation is staged into the outbox against its pre-sync
    ///   `baseVersion` so the next sync pass opens a real conflict rather than losing either edit.
    /// - Only safe-to-project (or already-matching) records are acknowledged out of the queue.
    public func planSessionProjection(
        bookIds: Set<String>,
        baseline: SessionSyncBaseline?,
        liveHighlights: [HighlightEntry],
        liveNotes: [NoteEntry],
        liveWords: [WordEntry],
        activeEditingNoteIDs: Set<String> = []
    ) -> SessionProjectionPlan {
        let pending = peekPendingProjectionRecords(forBookIds: bookIds)
        guard !pending.isEmpty else { return SessionProjectionPlan() }

        let liveHighlightsById = Dictionary(liveHighlights.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let liveNotesById = Dictionary(liveNotes.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var highlightIdByNoteId: [String: String] = [:]
        for h in liveHighlights {
            if let noteId = h.noteID {
                highlightIdByNoteId[noteId] = h.id
            }
        }
        var liveWordsById: [String: WordEntry] = [:]
        var liveLookupsById: [String: SessionSyncBaseline.LookupSnapshot] = [:]
        for word in liveWords {
            if word.id.hasPrefix("hand_") || word.id.hasPrefix("hand-") { continue }
            let normalizedId = word.id.hasPrefix("w_") ? word.id : RecordAdapter.wordId(for: word.word)
            liveWordsById[normalizedId] = word
            for lookup in word.lookups {
                liveLookupsById[lookup.id] = SessionSyncBaseline.LookupSnapshot(wordId: normalizedId, entry: lookup)
            }
        }

        var toProject: [RecordEnvelope] = []
        var toAcknowledge: [RecordEnvelope] = []
        var skipped: [RecordEnvelope] = []
        var deferredEditors: [RecordEnvelope] = []
        var stagedConflictIds: [String] = []
        var needsFollowUp = false

        for record in pending {
            // 1. Respect store-level dirty / delete guards and keep skipped records queued.
            if let local = store.record(bookId: record.bookId, kind: record.kind, recordId: record.recordId) {
                if local.dirty {
                    skipped.append(record)
                    continue
                }
                if local.deleted && !record.deleted {
                    skipped.append(record)
                    continue
                }
            }

            // 2. Never clobber a note while the user has an active uncommitted editor open on it.
            // Keep it queued without requesting an immediate follow-up sync (which would loop
            // while the editor stays open); retry projection once the editor closes.
            if record.kind == .note && activeEditingNoteIDs.contains(record.recordId) {
                skipped.append(record)
                deferredEditors.append(record)
                continue
            }

            // 3. Detect local edits/deletes made in memory while `engine.sync(...)` was in flight.
            if let baseline, let conflict = detectMidPassMutation(
                record: record,
                baseline: baseline,
                liveHighlightsById: liveHighlightsById,
                liveNotesById: liveNotesById,
                highlightIdByNoteId: highlightIdByNoteId,
                liveWordsById: liveWordsById,
                liveLookupsById: liveLookupsById
            ) {
                if conflict.matchesIncoming {
                    // Local edit matches what the server already has; acknowledge without overwriting.
                    toAcknowledge.append(record)
                } else {
                    let baseVersion = baseline.preSyncServerVersion(
                        bookId: record.bookId,
                        kind: record.kind,
                        recordId: record.recordId
                    )
                    stageMidPassLocalMutation(
                        bookId: record.bookId,
                        kind: record.kind,
                        recordId: record.recordId,
                        baseVersion: baseVersion,
                        deleted: conflict.deleted,
                        payload: conflict.payload
                    )
                    stagedConflictIds.append(record.recordId)
                    needsFollowUp = true
                }
                continue
            }

            toProject.append(record)
            toAcknowledge.append(record)
        }

        acknowledgeProjectedRecords(toAcknowledge)
        return SessionProjectionPlan(
            recordsToProject: toProject,
            skippedPendingRecords: skipped,
            deferredForActiveEditors: deferredEditors,
            stagedConflictRecordIds: stagedConflictIds,
            needsFollowUpSync: needsFollowUp
        )
    }

    private struct MidPassMutation {
        var deleted: Bool
        var payload: JSONObject?
        var matchesIncoming: Bool
    }

    private func detectMidPassMutation(
        record: RecordEnvelope,
        baseline: SessionSyncBaseline,
        liveHighlightsById: [String: HighlightEntry],
        liveNotesById: [String: NoteEntry],
        highlightIdByNoteId: [String: String],
        liveWordsById: [String: WordEntry],
        liveLookupsById: [String: SessionSyncBaseline.LookupSnapshot]
    ) -> MidPassMutation? {
        switch record.kind {
        case .note:
            let base = baseline.notesById[record.recordId]
            let live = liveNotesById[record.recordId]
            guard live != base else { return nil }
            if let live {
                let payload = RecordAdapter.notePayload(live, highlightId: highlightIdByNoteId[live.id])
                let matches = !record.deleted && record.payload.map { JSONSupport.data($0) == JSONSupport.data(payload) } == true
                return MidPassMutation(deleted: false, payload: payload, matchesIncoming: matches)
            } else {
                return MidPassMutation(deleted: true, payload: nil, matchesIncoming: record.deleted)
            }

        case .highlight:
            let base = baseline.highlightsById[record.recordId]
            let live = liveHighlightsById[record.recordId]
            guard live != base else { return nil }
            if let live {
                let payload = RecordAdapter.highlightPayload(live)
                let matches = !record.deleted && record.payload.map { JSONSupport.data($0) == JSONSupport.data(payload) } == true
                return MidPassMutation(deleted: false, payload: payload, matchesIncoming: matches)
            } else {
                return MidPassMutation(deleted: true, payload: nil, matchesIncoming: record.deleted)
            }

        case .word:
            let base = baseline.wordsById[record.recordId]
            let live = liveWordsById[record.recordId]
            if let base, let live {
                let basePayload = RecordAdapter.wordPayload(base)
                let livePayload = RecordAdapter.wordPayload(live)
                guard JSONSupport.data(basePayload) != JSONSupport.data(livePayload) else { return nil }
                let matches = !record.deleted && record.payload.map { JSONSupport.data($0) == JSONSupport.data(livePayload) } == true
                return MidPassMutation(deleted: false, payload: livePayload, matchesIncoming: matches)
            }
            guard (base == nil) != (live == nil) else { return nil }
            if let live {
                let payload = RecordAdapter.wordPayload(live)
                let matches = !record.deleted && record.payload.map { JSONSupport.data($0) == JSONSupport.data(payload) } == true
                return MidPassMutation(deleted: false, payload: payload, matchesIncoming: matches)
            } else {
                return MidPassMutation(deleted: true, payload: nil, matchesIncoming: record.deleted)
            }

        case .lookup:
            let base = baseline.lookupsById[record.recordId]
            let live = liveLookupsById[record.recordId]
            guard live != base else { return nil }
            if let live {
                let payload = RecordAdapter.lookupPayload(live.entry, wordId: live.wordId)
                let matches = !record.deleted && record.payload.map { JSONSupport.data($0) == JSONSupport.data(payload) } == true
                return MidPassMutation(deleted: false, payload: payload, matchesIncoming: matches)
            } else {
                return MidPassMutation(deleted: true, payload: nil, matchesIncoming: record.deleted)
            }

        default:
            return nil
        }
    }
}
