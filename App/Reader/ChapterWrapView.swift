import ReaderCore
import SwiftUI

struct ChapterWrapView: View {
    @ObservedObject var session: ReaderSession
    @ObservedObject var learning: LearningController
    @State private var beforeConnect: WrapStep = .recall

    private let stepLabels = ["Recall", "Check", "Connect"]

    private var activeStepIndex: Int {
        switch learning.wrapStep {
        case .recall: return 0
        case .check, .localCompare: return 1
        case .connect: return 2
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                switch learning.wrapStep {
                case .recall: recallStep
                case .check, .localCompare: gapStep
                case .connect: connectStep
                }
            }
            .padding(12)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(learning.wrapChapterTitle.isEmpty ? "Current Chapter" : learning.wrapChapterTitle)
                .font(AITheme.metaFont)
                .foregroundStyle(AITheme.inkSecondary)
            HStack(spacing: 10) {
                ForEach(Array(stepLabels.enumerated()), id: \.offset) { idx, label in
                    Text(label)
                        .font(.system(size: 11, weight: idx == activeStepIndex ? .semibold : .regular))
                        .foregroundStyle(idx == activeStepIndex ? AITheme.inkPrimary : AITheme.inkSecondary)
                }
            }
            Divider()
        }
    }

    private var recallStep: some View {
        let empty = learning.wrapRecallDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let busy = learning.wrapPhase.isBusy
        return VStack(alignment: .leading, spacing: 10) {
            Text("Without looking back, what are the 2–3 core claims worth keeping?")
                .font(AITheme.proseFont)
                .fixedSize(horizontal: false, vertical: true)
            LearningTextView(
                text: Binding(
                    get: { learning.wrapRecallDraft },
                    set: { learning.updateWrapRecall($0) }
                ),
                placeholder: "Write from memory…",
                accessibilityID: AccessibilityID.chapterWrapRecallInput,
                accessibilityLabel: "Chapter recall",
                isEditable: !busy,
                focusToken: learning.wrapFocusToken
            )
            .frame(minHeight: 120, maxHeight: 180)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(AITheme.hairline, lineWidth: 0.75))

            if learning.wrapPhase == .listingClaims {
                progressRow("Listing the chapter's claims, before reading yours…")
            } else if learning.wrapPhase == .readingRecall {
                progressRow("Reading your recall against that list…")
            } else {
                HStack(spacing: 8) {
                    Button("Check for gaps") { learning.runChapterGapCheck() }
                        .buttonStyle(.borderedProminent)
                        .disabled(empty || busy)
                        .accessibilityIdentifier(AccessibilityID.chapterWrapCheckGapsButton)
                    Button("Compare") { learning.wrapStep = .localCompare }
                        .disabled(empty)
                }
                Button("Connect two notes", action: connect)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier(AccessibilityID.chapterWrapPairButton)
            }
        }
    }

    private var gapStep: some View {
        let empty = learning.wrapRecallDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let stale = learning.wrapLastCheckedDraft != nil && learning.wrapLastCheckedDraft != learning.wrapRecallDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 10) {
            Paper.kicker("YOUR RECALL")
            LearningTextView(
                text: Binding(
                    get: { learning.wrapRecallDraft },
                    set: { learning.updateWrapRecall($0) }
                ),
                placeholder: "From memory…",
                accessibilityID: AccessibilityID.chapterWrapRecallInput,
                accessibilityLabel: "Revise your recall"
            )
            .frame(minHeight: 84, maxHeight: 140)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(AITheme.hairline, lineWidth: 0.75))

            HStack(spacing: 8) {
                Button(learning.wrapSavedNoteID == nil ? "Save recall" : "Update recall") {
                    learning.saveChapterRecall()
                }
                .buttonStyle(.borderedProminent)
                .disabled(empty)
                .accessibilityIdentifier(AccessibilityID.chapterWrapSaveRecallButton)
                Button("Pair two notes", action: connect)
                    .accessibilityIdentifier(AccessibilityID.chapterWrapPairButton)
            }
            Button(learning.wrapLastCheckedDraft == nil ? "Check for gaps" : "Recheck") {
                learning.runChapterGapCheck()
            }
            .buttonStyle(.borderless)
            .disabled(empty || learning.wrapPhase.isBusy)
            .accessibilityIdentifier(AccessibilityID.chapterWrapCheckGapsButton)

            Divider()

            if learning.wrapPhase.isBusy {
                progressRow("Checking the earlier version of your recall…")
            } else if case .pausedOffline(let message) = learning.wrapPhase {
                HStack(alignment: .top, spacing: 8) {
                    Rectangle().fill(AITheme.statusWarn).frame(width: 2)
                    Text(message)
                        .font(AITheme.metaFont)
                        .foregroundStyle(AITheme.inkSecondary)
                }
            } else if stale {
                Text("Edited since this check. Recheck to update.")
                    .font(AITheme.metaFont)
                    .foregroundStyle(AITheme.statusWarn)
            }

            if showLocalComparison || learning.wrapPhase.isBusy {
                localComparison
            } else {
                Text("LEFT OUT OR TURNED AROUND")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AITheme.inkSecondary)
                if learning.wrapGaps.isEmpty && learning.wrapOmittedHighlights.isEmpty {
                    Text("Nothing left out or turned around.")
                        .font(AITheme.metaFont)
                        .foregroundStyle(AITheme.inkSecondary)
                }
                ForEach(learning.wrapGaps) { gap in
                    VStack(alignment: .leading, spacing: 3) {
                        Text((gap.status == .inverted ? "Turned around" : "Missing") + (gap.wasHighlighted ? " · Your highlight" : ""))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(gap.status == .inverted ? AITheme.statusError : AITheme.statusWarn)
                        if let phrase = gap.readerPhrase {
                            Text("“\(phrase)”").font(.system(size: 11.5, weight: .medium))
                        }
                        Text(gap.explanation).font(.system(size: 11.5))
                        if !gap.quote.isEmpty {
                            Button("“\(gap.quote)” ↗") { jump(quote: gap.quote, page: gap.page) }
                                .font(AITheme.quoteFont)
                                .buttonStyle(.borderless)
                        }
                    }
                    .padding(.vertical, 3)
                }
                ForEach(learning.wrapOmittedHighlights.prefix(2)) { highlight in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("You highlighted this, and it isn't in your recall")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(AITheme.inkSecondary)
                        Button("“\(String(highlight.quote.prefix(110)))” ↗") {
                            jump(quote: highlight.quote, page: highlight.page)
                        }
                        .font(AITheme.quoteFont)
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 2)
                }
            }

            Button("← Edit recall") { learning.wrapStep = .recall }
                .font(.system(size: 12, weight: .medium))
                .buttonStyle(.borderless)
                .foregroundStyle(AITheme.inkSecondary)
        }
    }

    private var showLocalComparison: Bool {
        if case .pausedOffline = learning.wrapPhase { return true }
        return learning.wrapStep == .localCompare
    }

    private var localComparison: some View {
        let notes = learning.chapterWrapLocalNotes
        let highlights = session.highlights.filter { !$0.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return VStack(alignment: .leading, spacing: 8) {
            Paper.kicker("YOUR NOTES & HIGHLIGHTS")
            if notes.isEmpty && highlights.isEmpty {
                Text("No notes or highlights yet. You can save your recall as your first note.")
                    .foregroundStyle(Paper.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(notes) { note in
                Button {
                    jump(quote: note.quote, page: note.page, cfi: note.cfi)
                } label: {
                    Text(note.body)
                        .font(.system(size: 13))
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .modifier(OwnWordsSurface(word: false))
                }
                .buttonStyle(.plain)
                .help("Go to this note in the book")
            }
            ForEach(highlights) { highlight in
                Button {
                    jump(quote: highlight.quote, page: highlight.page, cfi: highlight.cfi)
                } label: {
                    Text("“\(highlight.quote)”")
                        .font(Paper.serif(15))
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 10)
                        .padding(.vertical, 4)
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color(nsColor: ReaderColor.nsColor(highlight.color))).frame(width: 3)
                        }
                }
                .buttonStyle(.plain)
                .help("Go to this highlight in the book")
            }
        }
    }

    private func connect() {
        beforeConnect = learning.wrapStep
        learning.wrapStep = .connect
    }

    private var backLabel: String {
        switch beforeConnect {
        case .localCompare: return "← Back to comparison"
        case .check: return "← Back to check"
        default: return "← Back to recall"
        }
    }

    private var connectStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let savedID = learning.wrapSavedSynthesisID,
               let saved = session.notes.first(where: { $0.id == savedID }) {
                Paper.kicker("YOUR CONNECTION")
                Text(saved.body)
                    .font(AITheme.proseFont)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .modifier(OwnWordsSurface(word: false))
                let links = learning.state.synthesisLinks[savedID] ?? []
                if !links.isEmpty {
                    Paper.kicker("CONNECTED NOTES")
                    ForEach(links, id: \.self) { link in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(link.bookTitle)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Paper.secondary)
                            Text(link.noteExcerpt)
                                .font(.system(size: 13))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Button("See in Notes") { session.show(tab: .notes, forceOpen: true) }
                    .buttonStyle(.borderedProminent)
                Button("Connect another pair") { learning.wrapSavedSynthesisID = nil }
            } else if let pair = learning.chapterPair {
                ChapterNoteChoice(
                    isFirst: true,
                    current: pair.first,
                    options: pair.firstOptions,
                    select: { selected in
                        if selected.id == pair.second.id { learning.wrapSelectedOtherNoteID = pair.first.id }
                        learning.wrapSelectedChapterNoteID = selected.note.id
                    }
                )
                .id("first-" + pair.first.id)
                ChapterNoteChoice(
                    isFirst: false,
                    current: pair.second,
                    options: pair.secondOptions,
                    select: { learning.wrapSelectedOtherNoteID = $0.id }
                )
                .id("second-" + pair.second.id)

                Text(learning.pairQuestion)
                    .font(AITheme.proseFont)
                    .fixedSize(horizontal: false, vertical: true)
                let draft = Binding(
                    get: { learning.state.drafts[pair.draftKey]?.body ?? "" },
                    set: { learning.updateConnectionDraft($0, for: pair) }
                )
                LearningTextView(
                    text: draft,
                    placeholder: "Write the connection in your own words…",
                    accessibilityID: AccessibilityID.chapterWrapSynthesisInput,
                    accessibilityLabel: "Connection in your own words",
                    focusToken: learning.wrapFocusToken
                )
                .id(pair.draftKey)
                .frame(minHeight: 96, maxHeight: 160)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(AITheme.hairline, lineWidth: 0.75))

                Button("Save linked note") { learning.saveSynthesisConnection() }
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier(AccessibilityID.chapterWrapSaveSynthesisButton)
            } else {
                Text(learning.chapterWrapLocalNotes.isEmpty
                     ? "Write a note in this book to connect it with another note."
                     : "Add one more note here or in another book to connect the two.")
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(Paper.secondary)
            }
            Button(backLabel) { learning.wrapStep = beforeConnect }
                .font(.system(size: 12, weight: .medium))
                .buttonStyle(.borderless)
                .foregroundStyle(AITheme.inkSecondary)
        }
    }

    private func progressRow(_ text: String) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text(text).font(AITheme.metaFont).foregroundStyle(AITheme.inkSecondary)
        }
    }

    private func jump(quote: String, page: Int?, cfi: String? = nil) {
        learning.jumpToEvidence(
            quote: quote,
            page: page,
            cfi: cfi,
            kind: .chapterWrap,
            label: "Back to chapter wrap",
            onReturn: {
                learning.studyMode = .chapterWrap
                session.show(tab: .study, forceOpen: true)
            }
        )
    }
}

private struct ChapterNoteChoice: View {
    let isFirst: Bool
    let current: CrossBookNote
    let options: [CrossBookNote]
    let select: (CrossBookNote) -> Void
    @State private var expanded = false

    private var position: String { isFirst ? "First note" : "Second note" }

    private var disclosure: some View {
        Button {
            expanded.toggle()
        } label: {
            HStack(spacing: 4) {
                Text(expanded ? "Show less" : "Show full note").underline()
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
            }
            .font(.system(size: 12, weight: .medium))
            .frame(minHeight: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(isFirst ? AccessibilityID.chapterWrapFirstDisclosure : .chapterWrapSecondDisclosure)
    }

    private func label(for item: CrossBookNote) -> String {
        let text = item.note.body.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return item.bookTitle + " · " + text.prefix(64) + (text.count > 64 ? "…" : "")
    }

    private var words: some View {
        let text = Text(current.note.body).font(.system(size: 13))
        return VStack(alignment: .leading, spacing: 3) {
            if expanded {
                text.fixedSize(horizontal: false, vertical: true)
                disclosure
            } else {
                ViewThatFits(in: .vertical) {
                    text.fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 4) {
                        text.lineLimit(3)
                        disclosure
                    }
                }
                .frame(maxHeight: 84, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var choice: some View {
        HStack(spacing: 6) {
            Text(position + " · " + current.bookTitle)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .help(current.bookTitle)
            Spacer(minLength: 0)
            if options.count > 1 {
                Menu("Change") {
                    ForEach(options) { item in
                        Button {
                            select(item)
                        } label: {
                            if current.id == item.id {
                                Label(label(for: item), systemImage: "checkmark")
                            } else {
                                Text(label(for: item))
                            }
                        }
                    }
                }
                .accessibilityLabel("Change \(position.lowercased())")
                .accessibilityIdentifier(isFirst ? AccessibilityID.chapterWrapFirstNote : .chapterWrapSecondNote)
                .fixedSize()
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            choice
            words
        }
        .padding(10)
        .modifier(OwnWordsSurface(word: false))
    }
}
