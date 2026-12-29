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
        let width = view.widthAnchor.constraint(equalToConstant: 296)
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
            }
            if let guess = learning.state.reentry.travelingGuess {
                TravelingGuessSlipView(guess: guess, learning: learning)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ReentrySlipView: View {
    @ObservedObject var session: ReaderSession
    @ObservedObject var learning: LearningController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(learning.reentryStep == .offer
                         ? "You stopped here \(learning.reentryDaysAway) \(learning.reentryDaysAway == 1 ? "day" : "days") ago."
                         : (learning.reentryStep == .guess ? "Before reading" : "After \(learning.reentryDaysAway) \(learning.reentryDaysAway == 1 ? "day" : "days")"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(AITheme.inkPrimary)
                }
                Spacer(minLength: 4)
                Button {
                    learning.dismissReentry()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(AITheme.inkSecondary)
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
                            .controlSize(.small)
                            .accessibilityIdentifier(AccessibilityID.reentryRecallButton)
                    }
                    Button("Guess, then read") { learning.startReentryGuess() }
                        .controlSize(.small)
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
                    Text(note.extras["question"]?.string ?? "What did you note about this passage?")
                        .font(AITheme.proseFont)
                    LearningTextView(
                        text: Binding(
                            get: { learning.reentryRecallDraft },
                            set: { learning.updateReentryRecall($0) }
                        ),
                        placeholder: "Think it through or jot it here…",
                        accessibilityID: .reentryRecallInput,
                        accessibilityLabel: "Recall from memory",
                        useSerif: false
                    )
                    .frame(height: 58)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(AITheme.hairline, lineWidth: 0.75))
                    HStack(spacing: 8) {
                        Button("Show my note") { learning.revealReentryNote() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        Button("Read on") { learning.dismissReentry() }
                            .controlSize(.small)
                    }
                }

            case .shown:
                let typed = learning.reentryRecallDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                if !typed.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("JUST NOW").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(AITheme.inkSecondary)
                        Text(typed).font(.system(size: 12))
                    }
                }
                if let note = learning.reentryNote {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(learning.reentryDaysAway) \(learning.reentryDaysAway == 1 ? "DAY" : "DAYS") AGO")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(AITheme.inkSecondary)
                        Text(note.body).font(AITheme.proseFont)
                    }
                }
                HStack(spacing: 8) {
                    Button("In my words") { learning.openReentryInMyWords() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    if let note = learning.reentryNote {
                        Button("Go to that line") {
                            ReaderWindowController.controller(for: session)?
                                .reveal(ReadingPosition(page: note.page, cfi: note.cfi, section: note.section, quote: note.quote))
                        }
                        .controlSize(.small)
                    }
                    Button("Read on") { learning.dismissReentry() }
                        .controlSize(.small)
                }

            case .guess:
                if learning.reentryPreReadLoading {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Drafting a question…").font(AITheme.metaFont).foregroundStyle(AITheme.inkSecondary)
                    }
                } else {
                    Text(learning.preReadQuestion)
                        .font(AITheme.proseFont)
                        .fixedSize(horizontal: false, vertical: true)
                    if learning.reentryPreReadOffline {
                        Text("AI question paused — using a general prompt.")
                            .font(AITheme.metaFont)
                            .foregroundStyle(AITheme.statusWarn)
                    }
                }
                LearningTextView(
                    text: $learning.reentryGuessDraft,
                    placeholder: "A guess is fine…",
                    accessibilityID: .reentryGuessInput,
                    accessibilityLabel: "Your guess",
                    useSerif: false
                )
                .frame(height: 56)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(AITheme.hairline, lineWidth: 0.75))
                HStack(spacing: 8) {
                    Button("Hold my guess") { learning.commitTravelingGuess() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(learning.reentryGuessDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Just read") { learning.dismissReentry() }
                        .controlSize(.small)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(AITheme.hairline, lineWidth: 0.75))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.reentryBanner)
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
            Text(guess.guess)
                .font(AITheme.proseFont)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Rewrite as a note") { learning.rewriteGuessAsNote() }
                    .controlSize(.small)
                Button("Put away") { learning.dismissTravelingGuess() }
                    .controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(AITheme.hairline, lineWidth: 0.75))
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
