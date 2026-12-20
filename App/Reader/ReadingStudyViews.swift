import AppKit
import ReaderCore
import SwiftUI

struct ChapterBriefSheetView: View {
    @ObservedObject var session: ReaderSession
    let onOpenPage: (Int) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pre-Read Chapter Brief")
                        .font(.headline)
                    Text(session.currentStudyChapterTitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if case .ready(let brief, let fromCache) = session.chapterBriefState {
                    Text(fromCache ? "\(brief.providerLabel) · Cached" : brief.providerLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }
            }

            Divider()

            Group {
                switch session.chapterBriefState {
                case .idle:
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Preparing chapter brief…")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .loading(let chapterTitle, let providerLabel):
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Building Pre-Read Brief for \(chapterTitle)…")
                            .font(.callout)
                        Text("Using \(providerLabel)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .ready(let brief, _):
                    ScrollView {
                        AIMarkdownView(
                            markdown: brief.markdown,
                            maxPage: max(session.pageCount, 1),
                            onOpenPage: { page in
                                onOpenPage(page)
                                onClose()
                            }
                        )
                        .padding(.vertical, 4)
                    }

                case .failed(_, let message):
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Could not generate chapter brief", systemImage: "exclamationmark.triangle")
                            .font(.headline)
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Button("Try Again") {
                            session.loadOrGenerateChapterBrief(forceRegenerate: true)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }

            Divider()

            HStack {
                Button("Regenerate") {
                    session.loadOrGenerateChapterBrief(forceRegenerate: true)
                }
                .accessibilityIdentifier(AccessibilityID.chapterBriefRegenerateButton)
                .disabled(isLoading)

                if case .ready(let brief, _) = session.chapterBriefState {
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(brief.markdown, forType: .string)
                        session.showToast("Copied chapter brief")
                    }
                }

                Spacer()

                Button("Done") {
                    session.cancelStudyTasks()
                    onClose()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 560, height: 480)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.chapterBriefSheet)
    }

    private var isLoading: Bool {
        if case .loading = session.chapterBriefState { return true }
        return false
    }
}

struct UnpackPassageSheetView: View {
    @ObservedObject var session: ReaderSession
    let onOpenPage: (Int) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Unpack Passage")
                    .font(.headline)
                Spacer()
                if case .ready(let entry, _, let fromCache) = session.unpackState {
                    Text(fromCache ? "\(entry.providerLabel) · Cached" : entry.providerLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }
            }

            if let quote = activeQuote {
                Text("“\(quote)”")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            Group {
                switch session.unpackState {
                case .idle:
                    Text("Select a passage to unpack.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .loading(_, let providerLabel):
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("Unpacking with \(providerLabel)…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .ready(let entry, _, _):
                    ScrollView {
                        AIMarkdownView(
                            markdown: entry.markdown,
                            maxPage: max(session.pageCount, 1),
                            onOpenPage: onOpenPage
                        )
                        .padding(.vertical, 2)
                    }

                case .failed(_, let message):
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Could not unpack passage", systemImage: "exclamationmark.triangle")
                            .font(.subheadline.weight(.semibold))
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }

            Divider()

            HStack {
                if case .ready(let entry, let selection, _) = session.unpackState {
                    Button("Save as Note") {
                        session.saveUnpackAsNote(entry: entry, selection: selection)
                        onClose()
                    }
                    Button("Ask Follow-Up") {
                        session.openAskAI(pinSelection: selection)
                        onClose()
                    }
                    Button("Regenerate") {
                        session.unpackPassage(selection, forceRegenerate: true)
                    }
                }
                Spacer()
                Button("Close") {
                    session.cancelStudyTasks()
                    onClose()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 480, height: 340)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.unpackPopover)
    }

    private var activeQuote: String? {
        switch session.unpackState {
        case .idle: return nil
        case .loading(let quote, _): return quote
        case .ready(let entry, _, _): return entry.quote
        case .failed(let quote, _): return quote
        }
    }
}

struct RecallCheckpointSheetView: View {
    @ObservedObject var session: ReaderSession
    let onClose: () -> Void

    @State private var prompt: String = RecallCheckpointEntry.defaultPrompt
    @State private var response: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recall Checkpoint")
                        .font(.headline)
                    Text(session.currentStudyChapterTitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("AI Question") {
                    session.generateRecallQuestion { generated in
                        prompt = generated
                    }
                }
                .disabled(isBusy)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(prompt)
                    .font(.callout.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

                Text("Put it in your own words (1–3 sentences):")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextEditor(text: $response)
                    .font(.body)
                    .frame(minHeight: 110, maxHeight: 160)
                    .padding(4)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    )
                    .accessibilityIdentifier(AccessibilityID.recallResponseInput)
            }

            switch session.recallAIState {
            case .idle:
                EmptyView()
            case .generatingQuestion(let provider):
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Generating recall question with \(provider)…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .checkingAnswer(let provider):
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking your recall against the book with \(provider)…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .feedback(let text, let provider):
                VStack(alignment: .leading, spacing: 4) {
                    Text("AI Feedback · \(provider)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ScrollView {
                        Text(text)
                            .font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 96)
                }
                .padding(10)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            case .failed(let message):
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Divider()

            HStack {
                Button("Check with AI") {
                    session.checkRecallAnswer(question: prompt, response: response)
                }
                .accessibilityIdentifier(AccessibilityID.recallCheckAIButton)
                .disabled(response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isBusy)

                Spacer()

                Button("Cancel") {
                    session.cancelStudyTasks()
                    session.recallAIState = .idle
                    onClose()
                }
                .keyboardShortcut(.cancelAction)

                Button("Save to Notes") {
                    let saved = session.saveRecallCheckpoint(
                        prompt: prompt,
                        response: response,
                        feedback: currentFeedback
                    )
                    if saved {
                        session.recallAIState = .idle
                        onClose()
                    }
                }
                .accessibilityIdentifier(AccessibilityID.recallSaveNoteButton)
                .keyboardShortcut(.defaultAction)
                .disabled(response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 520)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.recallSheet)
    }

    private var isBusy: Bool {
        switch session.recallAIState {
        case .generatingQuestion, .checkingAnswer: return true
        default: return false
        }
    }

    private var currentFeedback: String? {
        if case .feedback(let text, _) = session.recallAIState { return text }
        return nil
    }
}
