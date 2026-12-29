import AppKit
import ReaderCore

extension ReaderWindowController {
    func configureLearningOverlay() {
        guard let session else { return }
        if learningOverlay == nil {
            learningOverlay = LearningOverlayHost(pane: paneHost.view)
        }
        learningOverlay?.bind(session: session)
    }

    @objc func showStudyTab(_ sender: Any?) {
        session?.show(tab: .study, forceOpen: true)
        presentStudyPanel()
    }

    @objc func checkMyWords(_ sender: Any?) {
        guard let session else { return }
        session.withSelection { [weak self] in
            session.learning.openHonestCheck(focus: session.selection)
            self?.presentStudyPanel()
        }
    }

    @objc func wrapUpChapter(_ sender: Any?) {
        session?.learning.startChapterWrap()
        presentStudyPanel()
    }

    private func presentStudyPanel() {
        // Study has captured the selection. Leave an open note or lookup alone.
        if helpCard.model?.isBareOffer == true { helpCard.close() }
        applyChrome()
    }

    @objc func showReentryCue(_ sender: Any?) {
        session?.learning.showReentryCue(force: true)
        learningOverlay?.bringToFront()
    }
}
