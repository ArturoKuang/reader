import AppKit
import ReaderCore
import SwiftUI

/// Keep the source visible while reading an answer or composing a follow-up.
struct AskAIView: View {
    @ObservedObject var session: ReaderSession
    @State private var composerHeight: CGFloat = 32
    @State private var expandedQuote = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topZone
            Divider()
            marginaliaStream
            composerZone
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Top Control Zone (Mode + Passage Focus + Quick Actions)

    private var topZone: some View {
        VStack(alignment: .leading, spacing: 0) {
            if session.tutorAvailable {
                HStack(spacing: 8) {
                    Picker("Mode", selection: Binding(
                        get: { session.askMode },
                        set: { session.askMode = $0 }
                    )) {
                        ForEach(AskMode.allCases, id: \.self) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityIdentifier(AccessibilityID.askAIModePicker)
                    .accessibilityLabel("AI mode")

                    Spacer(minLength: 4)

                    if session.askMode == .tutor {
                        HStack(spacing: 6) {
                            Text(session.claudeSessionID == nil ? "New session" : "Resumed")
                                .font(AITheme.metaFont)
                                .foregroundStyle(AITheme.inkSecondary)
                            if session.claudeSessionID != nil {
                                Button("Reset") { session.resetTutorSession() }
                                    .font(AITheme.metaFont)
                                    .buttonStyle(.borderless)
                                    .foregroundStyle(AITheme.inkSecondary)
                                    .help("Start a fresh Claude Code Tutor session")
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                Divider()
            }

            passageFocusBar
            Divider()
            quickActionsStrip
        }
    }

    @ViewBuilder
    private var passageFocusBar: some View {
        switch session.askFocusState {
        case .none:
            HStack(spacing: 8) {
                Text(session.sectionTitle.isEmpty ? "Whole book · p. \(session.page)" : "Whole book · \(session.sectionTitle)")
                    .font(AITheme.metaFont)
                    .foregroundStyle(AITheme.inkSecondary)
                    .lineLimit(1)
                Spacer()
                if !session.askTurns.isEmpty {
                    Button("Clear") { session.clearAskThread() }
                        .font(AITheme.metaFont)
                        .buttonStyle(.borderless)
                        .foregroundStyle(AITheme.inkSecondary)
                        .accessibilityIdentifier(AccessibilityID.askAINewThreadButton)
                        .help("Clear this conversation")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)

        case .active(let focus, let pinned):
            activeQuoteHeader(focus: focus, pinned: pinned)

        case .diverged(let threadFocus, let pinned, let live):
            VStack(alignment: .leading, spacing: 0) {
                activeQuoteHeader(focus: threadFocus, pinned: pinned)
                Divider()
                HStack(spacing: 8) {
                    Text("New selection on \(session.locationLabel(live))")
                        .font(AITheme.metaFont)
                        .foregroundStyle(AITheme.inkSecondary)
                        .lineLimit(1)
                    Spacer()
                    Button("Switch") { session.switchAskFocusToLiveSelection() }
                        .font(AITheme.metaFont.weight(.medium))
                        .buttonStyle(.borderless)
                        .foregroundStyle(AITheme.ruleAccent)
                        .accessibilityIdentifier(AccessibilityID.askAISwitchFocusButton)
                        .help("Start a fresh thread on the newly selected passage")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
        }
    }

    private func activeQuoteHeader(focus: SelectionContext, pinned: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Rectangle()
                .fill(pinned ? AITheme.ruleAccent : AITheme.ruleUser)
                .frame(width: 2)
                .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Button(session.locationLabel(focus)) {
                        jumpToSelection(focus)
                    }
                    .font(AITheme.metaFont)
                    .buttonStyle(.borderless)
                    .foregroundStyle(AITheme.inkSecondary)
                    .help("Jump to this passage")

                    Spacer(minLength: 4)

                    Button {
                        session.togglePinAskFocus()
                    } label: {
                        Text(pinned ? "Pinned" : "Pin")
                            .font(AITheme.metaFont)
                            .foregroundStyle(pinned ? AITheme.ruleAccent : AITheme.inkSecondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier(AccessibilityID.askAIPinFocusButton)
                    .help(pinned ? "Unpin this passage" : "Pin this passage across reading")

                    if !session.askTurns.isEmpty {
                        Button("Clear") { session.clearAskThread() }
                            .font(AITheme.metaFont)
                            .buttonStyle(.borderless)
                            .foregroundStyle(AITheme.inkSecondary)
                            .accessibilityIdentifier(AccessibilityID.askAINewThreadButton)
                            .help("Clear this conversation")
                    } else {
                        Button {
                            session.clearAskFocus()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(AITheme.inkSecondary)
                        }
                        .buttonStyle(.borderless)
                        .help("Clear passage focus")
                    }
                }

                Text("“\(focus.text)”")
                    .font(AITheme.quoteFont)
                    .foregroundStyle(Paper.ink)
                    .lineLimit(expandedQuote ? 8 : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .onTapGesture { withAnimation(ReaderMotion.unfold(opening: !expandedQuote)) { expandedQuote.toggle() } }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Paper.subtle, in: RoundedRectangle(cornerRadius: 10))
        .padding(10)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var quickActionsStrip: some View {
        HStack(spacing: 12) {
            if session.askMode == .tutor && session.tutorAvailable {
                quickActionButton("Learn", help: "Start an interactive tutor exchange on this passage") {
                    session.withSelection { session.askTutor(command: .learn, question: session.question) }
                }
                quickActionButton("Review", help: "Review concepts from this chapter with the tutor") {
                    session.withSelection { session.askTutor(command: .review, question: session.question) }
                }
                quickActionButton("Wrap", help: "Wrap up and log this chapter with the tutor") {
                    session.withSelection { session.askTutor(command: .wrap, question: session.question) }
                }
            } else {
                quickActionButton("Explain", id: AccessibilityID.askAIExplainButton, help: "Explain the selected passage in plain language") {
                    session.withSelection { session.askUsingActiveTarget(purpose: .explainSimply) }
                }
                quickActionButton("Summarize", id: AccessibilityID.askAISummarizeButton, help: "Summarize the current section") {
                    session.withSelection { session.askUsingActiveTarget(purpose: .summarizeSection) }
                }
                quickActionButton("Define Terms", id: AccessibilityID.askAIDefineButton, help: "Define unfamiliar terms in this passage") {
                    session.withSelection { session.askUsingActiveTarget(purpose: .ask("Define the difficult terms in this passage.")) }
                }
                quickActionButton("Check Words", help: "Write in your own words and run an honest check") {
                    session.withSelection { session.learning.openHonestCheck(focus: session.askFocusState.activeFocus ?? session.selection) }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private func quickActionButton(
        _ title: String,
        id: AccessibilityID? = nil,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        let btn = Button(title, action: action)
            .font(.system(size: 12, weight: .medium))
            .buttonStyle(.borderless)
            .foregroundStyle(Paper.ink)
            .help(help)
        return Group {
            if let id {
                btn.accessibilityIdentifier(id)
            } else {
                btn
            }
        }
    }

    // MARK: - Marginalia Stream

    private var marginaliaStream: some View {
        Group {
            if session.askTurns.isEmpty {
                emptyStreamView
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(session.askTurns.enumerated()), id: \.element.id) { index, turn in
                                if index > 0 {
                                    Divider()
                                        .padding(.horizontal, 12)
                                }
                                AskAITurnView(session: session, turn: turn) { page in
                                    jumpToPage(page)
                                }
                                .id(turn.id)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onChange(of: session.askTurns.count) { _, _ in
                        if let lastID = session.askTurns.last?.id {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
            }
        }
    }

    private var emptyStreamView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let setup = session.aiSetup {
                    setupNotice(message: setup)
                }

                VStack(alignment: .leading, spacing: 9) {
                    Paper.kicker(session.askFocusState == .none ? "This book" : "Selected passage")
                    Text("What would you like to understand?")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(Paper.ink)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("Only when you ask, Reader sends your question and book context to \(activeTargetLabel).")
                        .font(.system(size: 13))
                        .lineSpacing(2)
                        .foregroundStyle(AITheme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 8)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func setupNotice(message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Rectangle()
                .fill(AITheme.statusWarn)
                .frame(width: 2)
            VStack(alignment: .leading, spacing: 6) {
                Text("Set up AI")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AITheme.inkPrimary)
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(AITheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Button("Open Settings…") {
                        NSApp.sendAction(#selector(AppDelegate.showSettings(_:)), to: nil, from: nil)
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .buttonStyle(.borderless)
                    .foregroundStyle(AITheme.ruleAccent)
                }
            }
        }
        .padding(.vertical, 4)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Composer Zone

    private var composerZone: some View {
        VStack(alignment: .leading, spacing: 6) {
            AskComposerTextView(
                text: $session.question,
                placeholder: session.askTurns.isEmpty ? "Ask a question…" : "Ask a follow-up…",
                focusToken: session.focusQuestion,
                history: session.askPromptHistory,
                onSubmit: {
                    session.withSelection { session.askCurrentQuestion() }
                },
                onEscape: {
                    if session.isAskInFlight {
                        session.stopAsk()
                    } else {
                        NSApp.keyWindow?.makeFirstResponder(nil)
                    }
                },
                measuredHeight: $composerHeight
            )
            .frame(height: composerHeight)
            .help("Return to send · Shift-Return for a new line")

            HStack(spacing: 8) {
                Picker("Provider", selection: $session.askTarget) {
                    if session.tutorAvailable {
                        Text("Tutor (Claude Code · this book)").tag(AskTarget.tutor)
                    }
                    ForEach(ProviderID.allCases, id: \.self) {
                        Text($0.label).tag(AskTarget.provider($0))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .accessibilityIdentifier(AccessibilityID.askAIProviderPicker)
                .accessibilityLabel("AI provider")
                .help("Choose the AI provider for questions")

                Spacer(minLength: 4)

                if session.isAskInFlight {
                    Button {
                        session.stopAsk()
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(AITheme.statusError)
                    .accessibilityIdentifier(AccessibilityID.askAISendButton)
                    .accessibilityLabel("Stop AI request")
                    .help(AppShortcuts.tooltip("Stop request", for: .dismissOverlay))
                } else {
                    let canSend = !session.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Button {
                        session.withSelection { session.askCurrentQuestion() }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 18))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(canSend ? AITheme.ruleAccent : AITheme.inkSecondary.opacity(0.4))
                    .disabled(!canSend)
                    .accessibilityIdentifier(AccessibilityID.askAISendButton)
                    .accessibilityLabel("Send question")
                    .help(AppShortcuts.tooltip("Send question", for: .sendAskAI))
                }
            }
        }
        .padding(9)
        .background(Paper.subtle, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Paper.line, lineWidth: 0.7))
        .padding(12)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Helpers

    private var activeTargetLabel: String {
        switch session.askTarget {
        case .tutor where session.tutorAvailable:
            return "Vault Tutor (Claude Code)"
        case .tutor:
            return session.provider.label
        case .provider(let chosen):
            return chosen.label
        }
    }

    private func jumpToPage(_ page: Int) {
        guard let controller = ReaderWindowController.controller(for: session) else { return }
        let current = controller.activePaneController?.currentPosition() ?? ReadingPosition(page: session.page, zoom: session.zoom)
        let destination = ReadingPosition(page: page)
        session.recordJump(from: current, to: destination)
        controller.reveal(destination)
    }

    private func jumpToSelection(_ sel: SelectionContext) {
        guard let controller = ReaderWindowController.controller(for: session) else { return }
        controller.reveal(ReadingPosition(page: sel.page, cfi: sel.cfi, section: sel.section, quote: sel.text))
    }
}
