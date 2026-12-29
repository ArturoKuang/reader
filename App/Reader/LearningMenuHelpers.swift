import AppKit
import ReaderCore

final class LearningMenuActionTarget: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func invoke(_ sender: Any?) { action() }
}

enum LearningMenuHelpers {
    private static var targets: [ObjectIdentifier: [LearningMenuActionTarget]] = [:]

    static func appendNoteMenuItems(
        to menu: NSMenu,
        annotationID: String,
        session: ReaderSession,
        onCheck: (() -> Void)? = nil
    ) {
        guard let item = session.annotation(matching: annotationID),
              let note = item.note else { return }
        let menuKey = ObjectIdentifier(menu)
        var retained: [LearningMenuActionTarget] = []
        menu.addItem(.separator())

        let checkTarget = LearningMenuActionTarget {
            let focus = SelectionContext(
                text: item.quote,
                page: item.page,
                cfi: item.cfi,
                section: item.section,
                prefix: note.prefix,
                suffix: note.suffix,
                sentence: item.quote,
                rects: [],
                ttsStart: nil
            )
            onCheck?()
            session.learning.openHonestCheck(focus: focus, noteID: note.id)
        }
        let checkItem = NSMenuItem(title: "Check My Words", action: #selector(LearningMenuActionTarget.invoke(_:)), keyEquivalent: "")
        checkItem.target = checkTarget
        retained.append(checkTarget)
        menu.addItem(checkItem)

        let inReview = session.learning.isInReview(id: note.id)
        let reviewTitle = inReview ? "Remove from Review" : "Bring Back in 3 Days"
        let reviewTarget = LearningMenuActionTarget {
            if inReview {
                session.learning.removeFromReview(id: note.id)
            } else {
                session.learning.addToReview(noteID: note.id)
            }
        }
        let reviewItem = NSMenuItem(title: reviewTitle, action: #selector(LearningMenuActionTarget.invoke(_:)), keyEquivalent: "")
        reviewItem.target = reviewTarget
        retained.append(reviewTarget)
        menu.addItem(reviewItem)
        targets[menuKey] = retained
        // Clear retained closures on next run-loop turn after popup returns.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            targets.removeValue(forKey: menuKey)
        }
    }
}
