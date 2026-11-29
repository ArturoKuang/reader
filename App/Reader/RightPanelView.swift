import AppKit
import ReaderCore
import SwiftUI

struct RightPanelView: View {
    @ObservedObject var session: ReaderSession
    @FocusState private var questionFocused: Bool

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
                ask
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private func jumpAnnotation(_ item: Annotation) {
        guard let controller = ReaderWindowController.controller(for: session) else { return }
        controller.reveal(ReadingPosition(page: item.page, cfi: item.cfi, section: item.section, quote: item.quote))
    }

    private var ask: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let selection = session.selection, !selection.text.isEmpty {
                HStack {
                    Text("“\(selection.text)”").font(.callout).italic().lineLimit(3)
                    Spacer()
                    Button { session.selection = nil; session.chat = [] } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("Clear selected passage and chat")
                }
            }
            ControlGroup {
                Button("Explain") { session.withSelection { session.ask(purpose: .explainSimply) } }
                    .accessibilityIdentifier(AccessibilityID.askAIExplainButton)
                    .help("Explain the selected passage in plain language")
                Button("Summarize") { session.withSelection { session.ask(purpose: .summarizeSection) } }
                    .accessibilityIdentifier(AccessibilityID.askAISummarizeButton)
                    .help("Summarize the current section")
                Button("Define Terms") { session.withSelection { session.ask(purpose: .ask("Define the difficult terms in this passage.")) } }
                    .accessibilityIdentifier(AccessibilityID.askAIDefineButton)
                    .help("Define unfamiliar terms in this passage")
            }
            if session.tutorAvailable {
                Text("Tutor").font(.caption).foregroundStyle(.secondary)
                ControlGroup {
                    Button("Learn") { session.withSelection { session.askTutor(command: .learn, question: session.question) } }
                        .help("Start an interactive tutor exchange on this passage")
                    Button("Review") { session.withSelection { session.askTutor(command: .review, question: session.question) } }
                        .help("Review concepts from this chapter with the tutor")
                    Button("Wrap") { session.withSelection { session.askTutor(command: .wrap, question: session.question) } }
                        .help("Wrap up and log this chapter with the tutor")
                }
            }
            if let setup = session.aiSetup {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Set up AI").font(.headline)
                    Text(setup).font(.callout)
                    Button("Open Settings…") { NSApp.sendAction(#selector(AppDelegate.showSettings(_:)), to: nil, from: nil) }
                        .help("Open Reader Settings to configure AI providers")
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .quaternaryLabelColor).opacity(0.2))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            if session.chat.isEmpty {
                ContentUnavailableView("Ask about this passage", systemImage: "text.bubble", description: Text("Passages are sent to the chosen provider when you ask."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(session.chat) { line in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(line.text)
                                        .textSelection(.enabled)
                                        .padding(8)
                                        .background(line.mine ? Color.accentColor.opacity(0.15) : Color(nsColor: .quaternaryLabelColor).opacity(0.2))
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                    if !line.mine, !line.text.isEmpty {
                                        HStack {
                                            Button("Copy") {
                                                NSPasteboard.general.clearContents()
                                                NSPasteboard.general.setString(line.text, forType: .string)
                                            }
                                            .help("Copy answer to clipboard")
                                            Button("Save as Note") {
                                                session.answer = line.text
                                                session.saveAnswerAsNote()
                                            }
                                            .help("Save this answer as a note on the passage")
                                        }
                                        .buttonStyle(.borderless)
                                    }
                                }
                                .id(line.id)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onChange(of: session.chat.count) { _, _ in
                        if let last = session.chat.last?.id { proxy.scrollTo(last, anchor: .bottom) }
                    }
                }
            }
            ZStack(alignment: .topLeading) {
                TextEditor(text: $session.question)
                    .font(.body)
                    .focused($questionFocused)
                    .accessibilityIdentifier(AccessibilityID.askAIInput)
                    .accessibilityLabel("Ask AI question")
                    .frame(minHeight: 44, maxHeight: 80)
                    .onKeyPress(keys: [.return], phases: .down) { press in
                        if press.modifiers.contains(.shift) { return .ignored }
                        session.withSelection { session.askCurrentQuestion() }
                        return .handled
                    }
                if session.question.isEmpty {
                    Text("Ask about this passage — Return to send")
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .onChange(of: session.focusQuestion) { _, _ in questionFocused = true }
            HStack {
                Picker("Provider", selection: $session.askTarget) {
                    if session.tutorAvailable {
                        Text("Tutor (Claude Code · this book)").tag(AskTarget.tutor)
                    }
                    ForEach(ProviderID.allCases, id: \.self) { Text($0.label).tag(AskTarget.provider($0)) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .accessibilityIdentifier(AccessibilityID.askAIProviderPicker)
                .accessibilityLabel("AI provider")
                .help("Choose the AI provider for questions")
                if session.askTarget == .tutor {
                    Text(session.claudeSessionID == nil ? "New session" : "Resumed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if session.asking {
                    Button("Stop") { session.stopAsk() }
                        .help("Cancel the current AI request")
                }
            }
        }
    }
}
