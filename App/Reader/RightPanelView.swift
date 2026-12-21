import AppKit
import ReaderCore
import SwiftUI

struct RightPanelView: View {
    @ObservedObject var session: ReaderSession

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                NotebookTabButton(title: "Notes", selected: session.panelTab == .notes || session.panelTab == .highlights,
                                  count: session.annotations.count) { session.panelTab = .notes }
                    .accessibilityIdentifier(AccessibilityID.inspectorTabNotes)
                NotebookTabButton(title: "Words", selected: session.panelTab == .words,
                                  count: session.words.count) { session.panelTab = .words }
                    .accessibilityIdentifier(AccessibilityID.inspectorTabWords)
                Spacer(minLength: 0)
                NotebookTabButton(title: "Ask AI", selected: session.panelTab == .askAI, size: 16) {
                    session.panelTab = .askAI
                }
                .accessibilityIdentifier(AccessibilityID.inspectorTabAskAI)
            }
            .padding(.horizontal, 14)
            .padding(.top, 5)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityID.inspectorPicker)
            .accessibilityLabel("Inspector tab")
            .help("Switch inspector tab between Notes, Words, and Ask AI")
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
        .tint(Paper.accent)
        .background(Paper.sheet)
    }

    private func jumpAnnotation(_ item: Annotation) {
        guard let controller = ReaderWindowController.controller(for: session) else { return }
        controller.reveal(item.readingPosition)
    }
}

struct NotebookTabButton: View {
    let title: String
    let selected: Bool
    var count: Int?
    var size: CGFloat = 20
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(title)
                    .font(Paper.serif(size))
                    .foregroundStyle(selected ? Paper.ink : hovering ? Paper.accent : Paper.secondary)
                    .layoutPriority(1)
                if selected, let count {
                    Text("\(count)")
                        .font(Paper.serif(14, italic: true))
                        .foregroundStyle(Paper.rust)
                }
            }
            .lineLimit(1)
            .frame(minHeight: 37)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                if selected { Rectangle().fill(Paper.rust).frame(height: 1.5) }
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(count.map { "\(title) \($0)" } ?? title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Keep the native field and its focus ring. The small magnifier and Clear
/// action share the same inset as the mobile notebook's search field.
struct NotebookSearch: View {
    let prompt: String
    @Binding var text: String
    var identifier: AccessibilityID?
    @FocusState private var focused: Bool

    private var field: some View {
        TextField(prompt, text: $text)
            .textFieldStyle(.plain)
            .focused($focused)
            .accessibilityLabel(prompt)
    }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(Paper.secondary).accessibilityHidden(true)
            if let identifier { field.accessibilityIdentifier(identifier) } else { field }
            if !text.isEmpty {
                Button {
                    text = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Paper.secondary)
                .accessibilityLabel("Clear search")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 9)
        .frame(minHeight: 31)
        .background(Paper.subtle, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: 8).strokeBorder(Paper.accent, lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
    }
}
