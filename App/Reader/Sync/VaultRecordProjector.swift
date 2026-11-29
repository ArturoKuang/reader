import Foundation
import ReaderCore
import ReaderSync

/// Projects accepted sync records into an open Reader session (and thereby into
/// the Mac vault via the existing VaultCoordinator). Never writes conflict-copy files.
final class VaultRecordProjector: SyncVaultWriting {
    static let shared = VaultRecordProjector()

    func applyAcceptedRecords(_ records: [RecordEnvelope], vaultRoot: URL?) throws {
        // Conflict copies are never written, including when a throwaway vault is provided.
        guard let vaultRoot else { return }
        _ = records
        _ = vaultRoot
    }

    func apply(records: [RecordEnvelope], to session: ReaderSession) {
        guard !records.isEmpty else { return }
        var highlights = session.package.highlights.highlights
        var notes = session.package.notes.notes
        var words = session.package.words.words

        var highlightIndexById: [String: Int] = [:]
        highlightIndexById.reserveCapacity(highlights.count)
        for (idx, h) in highlights.enumerated() { highlightIndexById[h.id] = idx }

        var noteIndexById: [String: Int] = [:]
        noteIndexById.reserveCapacity(notes.count)
        for (idx, n) in notes.enumerated() { noteIndexById[n.id] = idx }

        var wordIndexById: [String: Int] = [:]
        wordIndexById.reserveCapacity(words.count)
        var lookupsByWord: [String: [LookupEntry]] = [:]
        lookupsByWord.reserveCapacity(words.count)
        for (idx, w) in words.enumerated() {
            wordIndexById[w.id] = idx
            lookupsByWord[w.id] = w.lookups
        }

        var removedHighlightIds = Set<String>()
        var removedNoteIds = Set<String>()
        var removedWordIds = Set<String>()
        var dirtyLookupWordIds = Set<String>()
        var changed = false

        for record in records where record.kind != .position && record.kind != .book {
            switch record.kind {
            case .highlight:
                if record.deleted {
                    if highlightIndexById[record.recordId] != nil {
                        removedHighlightIds.insert(record.recordId)
                        session.deletedAnnotationIDs.insert(record.recordId)
                        changed = true
                    }
                } else if let payload = record.payload {
                    let entry = RecordAdapter.highlight(from: payload, id: record.recordId)
                    removedHighlightIds.remove(entry.id)
                    session.deletedAnnotationIDs.remove(entry.id)
                    if let index = highlightIndexById[entry.id] {
                        highlights[index] = entry
                    } else {
                        highlightIndexById[entry.id] = highlights.count
                        highlights.append(entry)
                    }
                    changed = true
                }
            case .note:
                if record.deleted {
                    if noteIndexById[record.recordId] != nil {
                        removedNoteIds.insert(record.recordId)
                        session.deletedAnnotationIDs.insert(record.recordId)
                        changed = true
                    }
                } else if let payload = record.payload {
                    let entry = RecordAdapter.note(from: payload, id: record.recordId)
                    removedNoteIds.remove(entry.id)
                    session.deletedAnnotationIDs.remove(entry.id)
                    if let index = noteIndexById[entry.id] {
                        notes[index] = entry
                    } else {
                        noteIndexById[entry.id] = notes.count
                        notes.append(entry)
                    }
                    changed = true
                }
            case .word:
                if record.deleted {
                    if let idx = wordIndexById[record.recordId] {
                        removedWordIds.insert(record.recordId)
                        session.deletedWordIDs.insert(record.recordId)
                        session.deletedWordNames[record.recordId] = words[idx].word
                        lookupsByWord[record.recordId] = nil
                        changed = true
                    }
                } else if let payload = record.payload {
                    let existing = lookupsByWord[record.recordId] ?? []
                    let entry = RecordAdapter.word(from: payload, id: record.recordId, lookups: existing)
                    removedWordIds.remove(entry.id)
                    session.deletedWordIDs.remove(entry.id)
                    session.deletedWordNames.removeValue(forKey: entry.id)
                    if let index = wordIndexById[entry.id] {
                        words[index] = entry
                    } else {
                        wordIndexById[entry.id] = words.count
                        words.append(entry)
                    }
                    changed = true
                }
            case .lookup:
                if record.deleted {
                    // Tombstones may omit payload; remove the lookup id wherever it lives.
                    let targetWordId = record.payload?.string("wordId")
                    if let targetWordId, !targetWordId.isEmpty {
                        if var list = lookupsByWord[targetWordId] {
                            let before = list.count
                            list.removeAll { $0.id == record.recordId }
                            if list.count != before {
                                lookupsByWord[targetWordId] = list
                                dirtyLookupWordIds.insert(targetWordId)
                                changed = true
                            }
                        }
                    } else {
                        for (wordId, var list) in lookupsByWord {
                            let before = list.count
                            list.removeAll { $0.id == record.recordId }
                            if list.count != before {
                                lookupsByWord[wordId] = list
                                dirtyLookupWordIds.insert(wordId)
                                changed = true
                            }
                        }
                    }
                } else if let payload = record.payload {
                    let entry = RecordAdapter.lookup(from: payload, id: record.recordId)
                    let wordId = payload.string("wordId") ?? ""
                    guard !wordId.isEmpty else { continue }
                    var list = lookupsByWord[wordId] ?? []
                    if let index = list.firstIndex(where: { $0.id == entry.id }) {
                        list[index] = entry
                    } else {
                        list.append(entry)
                    }
                    lookupsByWord[wordId] = list
                    dirtyLookupWordIds.insert(wordId)
                    changed = true
                }
            default:
                break
            }
        }

        guard changed else { return }

        if !removedHighlightIds.isEmpty {
            highlights.removeAll { removedHighlightIds.contains($0.id) }
        }
        if !removedNoteIds.isEmpty {
            notes.removeAll { removedNoteIds.contains($0.id) }
        }
        for wordId in dirtyLookupWordIds {
            if var list = lookupsByWord[wordId] {
                list.sort { ($0.date, $0.id) < ($1.date, $1.id) }
                lookupsByWord[wordId] = list
                if let idx = wordIndexById[wordId] {
                    words[idx].lookups = list
                }
            }
        }
        if !removedWordIds.isEmpty {
            words.removeAll { removedWordIds.contains($0.id) }
        }

        session.package.highlights.highlights = highlights
        session.package.notes.notes = notes
        session.package.words.words = words
        session.revokeStaleNoteEdits()
        session.annotationRevision += 1
        session.publishAnnotationsChanged()
        session.objectWillChange.send()
        if session.writesToVault {
            session.onVaultFlush?()
        } else {
            session.markSidecarChanged()
        }
    }
}
