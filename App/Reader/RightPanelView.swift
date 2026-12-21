import AppKit
import ReaderCore
import SwiftUI

struct RightPanelView: View {
    @ObservedObject var session: ReaderSession

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("Panel", selection: $session.panelTab) {
                Text("Notes \(session.annotations.count)").tag(PanelTab.notes)
                    .accessibilityIdentifier(AccessibilityID.inspectorTabNotes)
                Text("Words \(session.words.count)").tag(PanelTab.words)
                    .accessibilityIdentifier(AccessibilityID.inspectorTabWords)
                Text("Ask AI").tag(PanelTab.askAI)
                    .accessibilityIdentifier(AccessibilityID.inspectorTabAskAI)
            }
            .pickerStyle(.segmented)
            .padding(8)
            .labelsHidden()
            .accessibilityIdentifier(AccessibilityID.inspectorPicker)
            .accessibilityLabel("Inspector tab")
            .help("Switch inspector tab between Notes, Words, and Ask AI")
            Divider()
            switch session.panelTab {
            case .notes, .highlights:
                AnnotationBrowser(session: session) { item in jumpAnnotation(item) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .words:
                WordList(session: session)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .askAI:
                AskAIView(session: session)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .tint(AITheme.ruleAccent)
        .background(Color(nsColor: ReaderCardPalette.paper))
    }

    private func jumpAnnotation(_ item: Annotation) {
        guard let controller = ReaderWindowController.controller(for: session) else { return }
        controller.reveal(item.readingPosition)
    }
}
