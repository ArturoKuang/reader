import Foundation
import ReaderFormats
import ReaderModels

public enum VaultAnnotationSync {
    /// One block per highlight, using the highlight's id, with the linked note's body inside it.
    /// A note that has no highlight keeps its own id. `removeIDs` are Reader blocks to drop.
    public static func render(existing: String, bookPath: String, annotations: [Annotation], removeIDs: Set<String> = [], updatingLocations: Bool = false) -> String {
        var blocks: [VaultNoteBlock] = []
        for item in annotations {
            if let highlight = item.highlight {
                let location = highlight.cfi ?? highlight.page.map { "page=\($0)" }
                blocks.append(VaultNoteBlock(
                    id: highlight.id,
                    quote: highlight.quote,
                    body: item.note?.body ?? "",
                    color: highlight.color,
                    link: ReaderLink(path: bookPath, location: location, id: highlight.id),
                    chapter: item.section.flatMap { ChapterFiles.number(in: $0) }
                ))
            } else if let note = item.note {
                if note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                let location = note.cfi ?? note.page.map { "page=\($0)" }
                blocks.append(VaultNoteBlock(
                    id: note.id,
                    quote: note.quote,
                    body: note.body,
                    color: nil,
                    link: ReaderLink(path: bookPath, location: location, id: note.id)
                ))
            }
        }
        var text = updatingLocations
            ? blocks.reduce(existing) { VaultNoteFile.upsert($0, block: $1) }
            : VaultNoteFile.upsertPreservingLocations(existing, blocks: blocks)
        let blockIDs = Set(blocks.map(\.id))
        for id in removeIDs where !blockIDs.contains(id) {
            text = OwnedBlocks.remove(text, id: id)
        }
        return text
    }

    /// Three-way merge of one note file, block by block. `baseline` is the file as Reader last saw it,
    /// `disk` is the file now, and `annotations` and `removeIDs` are Reader's side. A block changed on
    /// one side takes that side. When both changed the note text, both texts are kept and the id is returned.
    /// Blocks are keyed the way `render` writes them, so a linked note never gets a block of its own.
    public static func merge(baseline: String, disk: String, bookPath: String, annotations: [Annotation], removeIDs: Set<String> = [], updatingLocations: Bool = false) -> (text: String, conflicts: [String]) {
        let mine = render(existing: baseline, bookPath: bookPath, annotations: annotations, removeIDs: removeIDs, updatingLocations: updatingLocations)
        if disk == baseline { return (mine, []) }
        func blocks(_ text: String) -> [String: VaultNoteBlock] {
            Dictionary(VaultNoteFile.blocks(text).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        let before = blocks(baseline)
        let theirs = blocks(disk)
        let ours = blocks(mine)
        var output = disk
        var conflicts: [String] = []
        for id in annotations.map(\.id) {
            guard let ourBlock = ours[id] else { continue }
            let base = before[id]
            if ourBlock == base { continue }
            let rendered = OwnedBlocks.body(id: id, in: mine) ?? ourBlock.markdown()
            guard let theirBlock = theirs[id] else {
                // Deleted outside Reader while Reader changed it: keep Reader's text.
                output = OwnedBlocks.upsert(output, id: id, body: rendered)
                continue
            }
            if theirBlock == base {
                output = OwnedBlocks.upsert(output, id: id, body: rendered)
                continue
            }
            var combined = theirBlock
            if ourBlock.color != base?.color { combined.color = ourBlock.color }
            if ourBlock.body != base?.body, ourBlock.body != theirBlock.body {
                if theirBlock.body == base?.body {
                    combined.body = ourBlock.body
                } else {
                    combined.body = [ourBlock.body, "**Also changed outside Reader:**", theirBlock.body]
                        .filter { !$0.isEmpty }.joined(separator: "\n\n")
                    conflicts.append(id)
                }
            }
            if combined != theirBlock { output = OwnedBlocks.upsert(output, id: id, body: combined.markdown()) }
        }
        for id in removeIDs where ours[id] == nil && theirs[id] == before[id] {
            output = OwnedBlocks.remove(output, id: id)
        }
        return (output, conflicts)
    }

    /// Adds sidecar notes that are not already in the file. Existing block ids are left untouched.
    public static func mergeSidecarOnce(existing: String, bookPath: String, annotations: [Annotation]) -> String {
        let present = Set(VaultNoteFile.blocks(existing).map(\.id))
        let fresh = annotations.filter { !present.contains($0.id) }
        guard !fresh.isEmpty else { return existing }
        return render(existing: existing, bookPath: bookPath, annotations: fresh)
    }
}
