import Foundation
import ReaderModels

/// Reads what the reader has written in every book they have opened, from the same files
/// each book saves to. Nothing is copied into a separate index.
public enum NoteLibrary {
    public static func notes(in index: LibraryIndex, fs: FileSystem) -> [EarlierNote] {
        var seen = Set<String>()
        return index.documents.flatMap { entry -> [EarlierNote] in
            // A moved or copied book can be listed twice.
            guard seen.insert(entry.vaultBookFolder ?? entry.sidecarPath).inserted else { return [] }
            return notes(for: entry, fs: fs)
        }
    }

    public static func notes(for entry: LibraryEntry, fs: FileSystem) -> [EarlierNote] {
        if let folder = entry.vaultBookFolder ?? vaultFolder(entry.sidecarPath, fs: fs) {
            return vaultNotes(for: entry, folder: folder, fs: fs)
        }
        guard let package = try? SidecarPackage.read(from: entry.sidecarPath, fs: fs) else { return [] }
        return notes(package.notes.notes, words: package.words.words, book: entry.title, path: entry.bookPath, fingerprint: entry.fingerprint)
    }

    /// The open book's notes come from memory, where the newest edits are.
    public static func notes(_ notes: [NoteEntry], words: [WordEntry], book: String, path: String, fingerprint: String) -> [EarlierNote] {
        let written = notes.compactMap { note -> EarlierNote? in
            let text = NoteText(note.body)
            guard text.words.contains(where: \.isLetter) else { return nil }
            return EarlierNote(
                id: note.id, bookTitle: book, bookPath: path, fingerprint: fingerprint, quote: flowing(note.quote), body: text.words, question: text.question,
                connections: text.connections,
                position: ReadingPosition(page: note.page, cfi: note.cfi, section: note.section, quote: note.quote,
                                          prefix: note.prefix, suffix: note.suffix, annotationID: note.id),
                updated: note.updated ?? note.created ?? ""
            )
        }
        return written + words.compactMap { word in
            let meaning = WordStore.effectiveDefinition(for: word)
            guard !meaning.isEmpty else { return nil }
            let sighting = word.lookups.first
            return EarlierNote(
                id: word.id, bookTitle: book, bookPath: path, fingerprint: fingerprint,
                quote: flowing(sighting?.sentence ?? ""), body: meaning, word: word.word,
                position: ReadingPosition(page: sighting?.page, cfi: sighting?.cfi, section: sighting?.section, quote: sighting?.quote ?? word.word,
                                          prefix: sighting?.prefix, suffix: sighting?.suffix),
                updated: sighting?.date ?? ""
            )
        }
    }

    /// A passage as running text. A PDF's own line breaks mean nothing away from its page.
    static func flowing(_ quote: String) -> String {
        quote.replacingOccurrences(of: "-\\s*\\n\\s*", with: "-", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func vaultFolder(_ path: String, fs: FileSystem) -> String? {
        fs.exists(Paths.join(path, ".reader-state.json")) ? path : nil
    }

    private static func vaultNotes(for entry: LibraryEntry, folder: String, fs: FileSystem) -> [EarlierNote] {
        let settings = VaultBookSettings.load(bookFolder: folder, fs: fs)
        let directory = VaultPaths.notesDirectory(bookFolder: folder, settings: settings)
        let files = ((try? fs.list(directory)) ?? []).filter { $0.hasSuffix(".md") }.sorted()
        let written = files.flatMap { name -> [NoteEntry] in
            guard let text = try? fs.readString(Paths.join(directory, name)) else { return [] }
            return VaultNoteFile.blocks(text).map { block in
                let cfi = block.link.location.flatMap { $0.hasPrefix("epubcfi(") || $0.hasPrefix("mdloc(") ? $0 : nil }
                return NoteEntry(id: block.id, page: block.link.pageNumber, cfi: cfi, quote: block.quote, body: block.body)
            }
        }
        let vocabulary = (try? fs.readString(VaultPaths.vocabularyFile(bookFolder: folder, settings: settings, fs: fs))) ?? ""
        return notes(written, words: WordStore.fromVault(VocabularyFile.parse(vocabulary)), book: entry.title, path: entry.bookPath, fingerprint: entry.fingerprint)
    }
}
