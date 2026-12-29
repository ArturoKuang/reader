import AppKit
import Combine
import ReaderCore
import SwiftUI

final class LearningOverlayHost {
    private weak var pane: NSView?
    private weak var boundSession: ReaderSession?
    private var topHost: NSHostingView<LearningTopOverlayView>?
    private var bottomHost: NSHostingView<EvidenceReturnPillHostView>?
    private var cancellables: Set<AnyCancellable> = []

    init(pane: NSView) {
        self.pane = pane
    }

    deinit {
        tearDown()
    }

    func bind(session: ReaderSession) {
        tearDown()
        boundSession = session
        let learning = session.learning

        Publishers.CombineLatest(learning.$reentryVisible, learning.$state)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak session] visible, state in
                guard let self, let session else { return }
                let shouldShow = visible || state.reentry.travelingGuess != nil
                self.updateTopOverlay(show: shouldShow, session: session)
            }
            .store(in: &cancellables)

        learning.$evidenceReturn
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak session] target in
                guard let self, let session else { return }
                self.updateBottomPill(show: target != nil, session: session)
            }
            .store(in: &cancellables)
    }

    func bringToFront() {
        if let pane, let topHost {
            pane.addSubview(topHost, positioned: .above, relativeTo: nil)
        }
        if let pane, let bottomHost {
            pane.addSubview(bottomHost, positioned: .above, relativeTo: nil)
        }
    }

    func tearDown() {
        cancellables.removeAll()
        topHost?.removeFromSuperview()
        bottomHost?.removeFromSuperview()
        topHost = nil
        bottomHost = nil
        boundSession = nil
    }

    private func updateTopOverlay(show: Bool, session: ReaderSession) {
        guard show else {
            topHost?.removeFromSuperview()
            topHost = nil
            return
        }
        guard let pane else { return }
        if let existing = topHost {
            pane.addSubview(existing, positioned: .above, relativeTo: nil)
            pane.layoutSubtreeIfNeeded()
            return
        }
        let view = NSHostingView(rootView: LearningTopOverlayView(session: session, learning: session.learning))
        view.translatesAutoresizingMaskIntoConstraints = false
        view.sizingOptions = [.intrinsicContentSize]
        pane.addSubview(view, positioned: .above, relativeTo: nil)
        let width = view.widthAnchor.constraint(equalToConstant: 390)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: pane.safeAreaLayoutGuide.topAnchor, constant: 12),
            view.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -18),
            view.leadingAnchor.constraint(greaterThanOrEqualTo: pane.leadingAnchor, constant: 18),
            width,
        ])
        topHost = view
        pane.layoutSubtreeIfNeeded()
    }

    private func updateBottomPill(show: Bool, session: ReaderSession) {
        guard show else {
            bottomHost?.removeFromSuperview()
            bottomHost = nil
            return
        }
        guard let pane else { return }
        if let existing = bottomHost {
            pane.addSubview(existing, positioned: .above, relativeTo: nil)
            pane.layoutSubtreeIfNeeded()
            return
        }
        let view = NSHostingView(rootView: EvidenceReturnPillHostView(learning: session.learning))
        view.translatesAutoresizingMaskIntoConstraints = false
        view.sizingOptions = [.intrinsicContentSize]
        pane.addSubview(view, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: pane.centerXAnchor),
            view.bottomAnchor.constraint(equalTo: pane.bottomAnchor, constant: -24),
        ])
        bottomHost = view
        pane.layoutSubtreeIfNeeded()
    }
}

private struct LearningTopOverlayView: View {
    @ObservedObject var session: ReaderSession
    @ObservedObject var learning: LearningController

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if learning.reentryVisible {
                ReentrySlipView(session: session, learning: learning)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let guess = learning.state.reentry.travelingGuess {
                TravelingGuessSlipView(guess: guess, learning: learning)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxHeight: .infinity, alignment: .topTrailing)
    }
}

private struct ReentrySlipView: View {
    @ObservedObject var session: ReaderSession
    @ObservedObject var learning: LearningController

    private var heading: String {
        switch learning.reentryStep {
        case .offer: return learning.reentryHeading
        case .recall: return "What do you remember?"
        case .shown: return "Compare with your note"
        case .guess: return "Before reading"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Text(heading)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Paper.ink)
                    .frame(minHeight: 24)
                Spacer(minLength: 4)
                Button {
                    learning.dismissReentry()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Paper.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(AccessibilityID.reentryDismissButton)
                .accessibilityLabel("Dismiss re-entry cue")
            }

            switch learning.reentryStep {
            case .offer:
                HStack(spacing: 8) {
                    if learning.reentryNote != nil {
                        Button("Recall my note") { learning.startReentryRecall() }
                            .controlSize(.regular)
                            .accessibilityIdentifier(AccessibilityID.reentryRecallButton)
                    }
                    Button("Guess, then read") { learning.startReentryGuess() }
                        .controlSize(.regular)
                        .accessibilityIdentifier(AccessibilityID.reentryGuessButton)
                }
                if !learning.reentryEchoes.isEmpty {
                    DisclosureGroup(
                        "\(learning.reentryEchoes.count == 1 ? "A note" : "Two notes") from other books on this part",
                        isExpanded: $learning.reentryCrossExpanded
                    ) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(learning.reentryEchoes) { echo in
                                Button {
                                    ReaderWindowController.controller(for: session)?
                                        .openBookInOtherPane(
                                            url: URL(fileURLWithPath: echo.bookPath),
                                            position: ReadingPosition(page: echo.note.page, cfi: echo.note.cfi, section: echo.note.section, quote: echo.note.quote)
                                        )
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(echo.bookTitle)
                                            .font(.system(size: 11, weight: .semibold))
                                        Text(echo.note.body)
                                            .font(AITheme.metaFont)
                                            .foregroundStyle(AITheme.inkSecondary)
                                            .lineLimit(2)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.top, 4)
                    }
                    .font(AITheme.metaFont)
                }

            case .recall:
                if let note = learning.reentryNote {
                    let question = note.extras["question"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let quote = note.quote.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !question.isEmpty || !quote.isEmpty {
                        ReentryText(limit: 92) {
                            Text(question.isEmpty ? "“\(quote)”" : question)
                                .font(question.isEmpty ? Paper.serif(16) : .system(size: 14, weight: .medium))
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    LearningTextView(
                        text: Binding(
                            get: { learning.reentryRecallDraft },
                            set: { learning.updateReentryRecall($0) }
                        ),
                        placeholder: "Think it through or jot it here…",
                        accessibilityID: .reentryRecallInput,
                        accessibilityLabel: "Recall from memory",
                        useSerif: false,
                        focusToken: 1
                    )
                    .frame(height: 82)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(AITheme.hairline, lineWidth: 0.75))
                    HStack(spacing: 8) {
                        Button("Show my note") { learning.revealReentryNote() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)
                        Button("Read on") { learning.dismissReentry() }
                            .controlSize(.regular)
                    }
                }

            case .shown:
                let typed = learning.reentryRecallDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                HStack(alignment: .top, spacing: 12) {
                    if !typed.isEmpty {
                        Paper.kicker("YOU RECALLED")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Paper.kicker("SAVED NOTE")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ReentryText(limit: 164, focusOnOpen: true) {
                    HStack(alignment: .top, spacing: 12) {
                        if !typed.isEmpty {
                            Text(typed)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 8)
                        }
                        if let note = learning.reentryNote {
                            Text(note.body)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                                .modifier(OwnWordsSurface(word: false))
                        }
                    }
                    .font(.system(size: 13))
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Button("In my words") { learning.openReentryInMyWords() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                    if let note = learning.reentryNote {
                        Button("Go to line") {
                            learning.dismissReentry()
                            ReaderWindowController.controller(for: session)?
                                .reveal(ReadingPosition(page: note.page, cfi: note.cfi, section: note.section, quote: note.quote))
                        }
                        .controlSize(.regular)
                    }
                    Button("Read on") { learning.dismissReentry() }
                        .controlSize(.regular)
                }

            case .guess:
                ReentryText(limit: 92) {
                    Text(learning.preReadQuestion)
                        .font(AITheme.proseFont)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if learning.reentryPreReadLoading && learning.reentryGuessDraft.isEmpty {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Looking for a more specific question…")
                            .font(AITheme.metaFont).foregroundStyle(AITheme.inkSecondary)
                    }
                } else if learning.reentryPreReadOffline {
                    Text("Using a general question offline.")
                        .font(AITheme.metaFont)
                        .foregroundStyle(AITheme.inkSecondary)
                }
                LearningTextView(
                    text: $learning.reentryGuessDraft,
                    placeholder: "A guess is fine…",
                    accessibilityID: .reentryGuessInput,
                    accessibilityLabel: "Your guess",
                    useSerif: false,
                    focusToken: 1
                )
                .frame(height: 82)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(AITheme.hairline, lineWidth: 0.75))
                HStack(spacing: 8) {
                    Button("Hold my guess") { learning.commitTravelingGuess() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .disabled(learning.reentryGuessDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Just read") { learning.dismissReentry() }
                        .controlSize(.regular)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        }
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(AITheme.hairline, lineWidth: 0.75))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.reentryBanner)
    }
}

/// Let short text take its natural height. Only the long passage scrolls.
private struct ReentryText<Content: View>: View {
    let limit: CGFloat
    var focusOnOpen = false
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
                .fixedSize(horizontal: false, vertical: true)
            StudyScrollView(focusOnOpen: focusOnOpen) {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 8)
            }
            .frame(height: limit)
        }
        .frame(maxWidth: .infinity, maxHeight: limit, alignment: .topLeading)
    }
}

private struct TravelingGuessSlipView: View {
    let guess: TravelingGuess
    @ObservedObject var learning: LearningController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("YOUR GUESS, BEFORE READING")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(AITheme.inkSecondary)
            ReentryText(limit: 120) {
                Text(guess.guess)
                    .font(AITheme.proseFont)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button("Rewrite as a note") { learning.rewriteGuessAsNote() }
                    .controlSize(.regular)
                Button("Put away") { learning.dismissTravelingGuess() }
                    .controlSize(.regular)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(AITheme.hairline, lineWidth: 0.75))
        .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
    }
}

private struct EvidenceReturnPillHostView: View {
    @ObservedObject var learning: LearningController

    var body: some View {
        if let target = learning.evidenceReturn {
            Button {
                learning.triggerEvidenceReturn()
            } label: {
                Label(target.label, systemImage: "arrow.uturn.backward")
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().stroke(AITheme.hairline, lineWidth: 0.75))
                    .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(AccessibilityID.evidenceReturnPill)
        }
    }
}
