import AppKit
import ReaderCore

extension ReaderSession {
    func recordJump(from: ReadingPosition, to: ReadingPosition) {
        navigation.jump(from: from, to: to)
    }

    func backPosition(current: ReadingPosition) -> ReadingPosition? { navigation.back(current: current) }
    func forwardPosition(current: ReadingPosition) -> ReadingPosition? { navigation.forward(current: current) }

    func handleMarkEvent(_ event: NSEvent, documentFocused: Bool, position: ReadingPosition) -> (consumed: Bool, jump: ReadingPosition?, otherBook: URL?) {
        let character = event.characters
        let textInput = event.window?.firstResponder is NSTextView
        let key = MarkKey(
            character: character?.count == 1 ? character : nil,
            isEscape: event.keyCode == 53,
            hasCommandModifier: event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) || event.modifierFlags.contains(.option),
            documentFocused: documentFocused,
            textInputFocused: textInput
        )
        var store = MarkStore(local: package.marks.marks, global: globalMarks)
        let result = MarkController.handle(
            chord: &markChord,
            key: key,
            store: &store,
            current: position,
            history: &navigation,
            bookFingerprint: fingerprint,
            bookPath: bookURL.path,
            title: bookURL.deletingPathExtension().lastPathComponent,
            now: ISO8601Clock.string(),
            makeID: { IDs.make("m") }
        )
        let changed = store.local != package.marks.marks || store.global != globalMarks
        package.marks.marks = store.local
        globalMarks = store.global
        if changed { dirty() }
        if result.effect == .showList { setSidebar(.marks) }
        if let toast = result.toast, result.effect != .showList { showToast(toast) }
        if let jump = result.jump, jump.openOtherBook, let path = jump.bookPath {
            return (!result.passThrough && result.effect != .none, jump.position, URL(fileURLWithPath: path))
        }
        return (!result.passThrough && result.effect != .none, result.jump?.position, nil)
    }

    func removeMark(id: String) {
        removeMarks(ids: [id])
    }

    func deleteSelectedMarks() {
        removeMarks(ids: markSelection)
    }

    func removeMarks(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        var store = MarkStore(local: package.marks.marks, global: globalMarks)
        let previousLocal = package.marks.marks
        let previousGlobal = globalMarks
        let beforeCount = previousLocal.count + previousGlobal.count
        guard store.remove(ids: ids) else { return }
        let removedCount = beforeCount - (store.local.count + store.global.count)
        package.marks.marks = store.local
        globalMarks = store.global
        markSelection.subtract(ids)
        undoManager?.registerUndo(withTarget: self) { session in
            session.restoreMarks(local: previousLocal, global: previousGlobal)
        }
        undoManager?.setActionName(removedCount == 1 ? "Delete Mark" : "Delete Marks")
        dirty()
        showToast(removedCount == 1 ? "Deleted mark" : "Deleted \(removedCount) marks")
    }

    private func restoreMarks(local: [MarkEntry], global: [MarkEntry]) {
        let previousLocal = package.marks.marks
        let previousGlobal = globalMarks
        package.marks.marks = local
        globalMarks = global
        undoManager?.registerUndo(withTarget: self) { session in
            session.restoreMarks(local: previousLocal, global: previousGlobal)
        }
        undoManager?.setActionName("Delete Mark")
        dirty()
    }
}
