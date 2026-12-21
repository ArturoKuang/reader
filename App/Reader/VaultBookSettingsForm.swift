import ReaderCore
import SwiftUI

/// This book's vault mapping: whether Reader writes into the vault, the notes folder, and the vocabulary file.
/// Shown as a sheet from Tools → Vault Settings… and the toolbar's vault menu.
struct VaultBookSettingsForm: View {
    @ObservedObject var session: ReaderSession
    var done: () -> Void
    @State private var notesDraft = ""
    @State private var vocabDraft = ""
    @FocusState private var field: Field?
    private enum Field { case notes, vocab }

    private var folderCaption: String {
        guard let root = session.vaultRoot, let folder = session.bookFolder else { return session.bookFolder ?? "" }
        return ObsidianLink.displayPath(vaultRoot: root, absolute: folder)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Vault Settings")
                    .font(Paper.serif(25))
                    .foregroundStyle(Paper.ink)
                Text(folderCaption)
                    .font(.caption)
                    .foregroundStyle(Paper.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Rectangle().fill(Paper.line).frame(height: 1)
            Toggle("Write notes into this vault", isOn: $session.vaultEnabled)
                .accessibilityIdentifier(AccessibilityID.vaultEnabledToggle)
                .onChange(of: session.vaultEnabled) { _, _ in session.vaultBridge?.saveVaultState(for: session) }
            LabeledContent("Notes folder") {
                TextField("notes", text: $notesDraft)
                    .accessibilityIdentifier(AccessibilityID.vaultNotesFolderField)
                    .focused($field, equals: .notes)
                    .onSubmit { commitNotes() }
            }
            LabeledContent("Vocabulary file") {
                TextField("Automatic", text: $vocabDraft)
                    .accessibilityIdentifier(AccessibilityID.vaultVocabularyFileField)
                    .focused($field, equals: .vocab)
                    .onSubmit { commitVocabulary() }
            }
            Text("Paths are relative to the book folder. An empty vocabulary file uses learner/vocabulary.md when it exists, otherwise words.md.")
                .font(.caption)
                .foregroundStyle(Paper.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Done") {
                    commitNotes()
                    commitVocabulary()
                    done()
                }
                .accessibilityIdentifier(AccessibilityID.vaultSettingsDoneButton)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
        .tint(Paper.accent)
        .background(Paper.sheet)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.vaultSettingsSheet)
        .onAppear {
            notesDraft = session.vaultNotesFolder
            vocabDraft = session.vaultVocabularyFile
        }
        .onChange(of: field) { _, _ in
            commitNotes()
            commitVocabulary()
        }
    }

    private func commitNotes() {
        let next = notesDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard next != session.vaultNotesFolder else { return }
        guard Paths.isSafeRelative(next) else {
            notesDraft = session.vaultNotesFolder
            return
        }
        let alert = NSAlert()
        alert.messageText = "Move existing notes?"
        alert.informativeText = "Notes currently live in \(session.vaultNotesFolder)."
        alert.addButton(withTitle: "Move Existing Notes")
        alert.addButton(withTitle: "Start Empty")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            session.vaultBridge?.relocateNotesFolder(for: session, from: session.vaultNotesFolder, to: next, move: true)
        case .alertSecondButtonReturn:
            session.vaultBridge?.relocateNotesFolder(for: session, from: session.vaultNotesFolder, to: next, move: false)
        default:
            notesDraft = session.vaultNotesFolder
        }
    }

    private func commitVocabulary() {
        let next = vocabDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard next != session.vaultVocabularyFile else { return }
        guard next.isEmpty || Paths.isSafeRelative(next) else {
            vocabDraft = session.vaultVocabularyFile
            return
        }
        session.vaultVocabularyFile = next
        session.vaultBridge?.saveVaultState(for: session)
    }
}
