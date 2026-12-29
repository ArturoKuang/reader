import ReaderCore
import SwiftUI

struct HonestCheckView: View {
    @ObservedObject var session: ReaderSession
    @ObservedObject var learning: LearningController

    private var activeFocus: SelectionContext? {
        learning.honestCheckFocus ?? session.selection
    }

    private var activeResult: HonestCheckResult? {
        if case .done(let result) = learning.honestCheckPhase { return result }
        return nil
    }

    private var isStale: Bool {
        guard let result = activeResult else { return false }
        return learning.honestCheckDraft.trimmingCharacters(in: .whitespacesAndNewlines) != result.draft
    }

    private var hasPassage: Bool {
        !(activeFocus?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    private enum Reading {
        case passage, checklist, working, result
    }

    private var readingMode: Reading {
        if learning.honestCheckPhase.isBusy { return .working }
        if learning.localCompareOpen && hasPassage { return .checklist }
        return activeResult == nil ? .passage : .result
    }

    private var compareTitle: String {
        guard readingMode == .checklist else { return "Compare" }
        return activeResult == nil ? "Passage" : "Feedback"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            editorSection
            actionRow
            Divider()
            if hasPassage || learning.honestCheckRestoredFromDraft {
                HStack {
                    location
                    if learning.honestCheckRestoredFromDraft {
                        Spacer(minLength: 4)
                        Text("Draft resumed")
                            .font(AITheme.metaFont)
                            .foregroundStyle(Paper.secondary)
                            .fixedSize()
                    }
                }
            }
            reading
        }
        .padding(12)
    }

    @ViewBuilder
    private var location: some View {
        if let focus = activeFocus, hasPassage {
            Button(session.locationLabel(focus)) {
                learning.jumpToEvidence(
                    quote: focus.text,
                    page: focus.page,
                    kind: .honestCheck,
                    label: "Back to my draft",
                    onReturn: { session.show(tab: .study, forceOpen: true) }
                )
            }
            .buttonStyle(.borderless)
            .font(AITheme.metaFont)
            .lineLimit(1)
            .help("Show this passage in the book")
        }
    }

    @ViewBuilder
    private var passage: some View {
        if let focus = activeFocus, hasPassage {
            Text("“\(focus.text)”")
                .font(Paper.serif(15))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 9)
                .overlay(alignment: .leading) { Rectangle().fill(Paper.secondary.opacity(0.35)).frame(width: 2) }
        } else {
            Text("Select a passage to compare it with your words. You can still keep a note here.")
                .font(AITheme.metaFont)
                .foregroundStyle(Paper.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var details: some View {
        switch readingMode {
        case .passage:
            passage
        case .checklist:
            if case .pausedOffline(let message) = learning.honestCheckPhase {
                Text(message)
                    .font(AITheme.metaFont)
                    .foregroundStyle(Paper.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            localCompareChecklist
        case .working:
            stageProgress(learning.honestCheckPhase == .listingClaims
                ? "Listing the claims in the passage…" : "Comparing your words to the claims…")
        case .result:
            if let result = activeResult {
                resultView(result)
                if let twist = result.twist { twistBlock(twist) }
            }
        }
    }

    private var reading: some View {
        StudyScrollView(focusOnOpen: readingMode == .checklist) {
            VStack(alignment: .leading, spacing: 10) {
                details
            }
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(readingMode)
        .id(learning.honestCheckFocusToken)
    }

    private func resultView(_ result: HonestCheckResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if isStale {
                Text("This check was on your earlier wording.")
                    .font(AITheme.metaFont)
                    .foregroundStyle(AITheme.statusWarn)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("WHAT HOLDS UP")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AITheme.inkSecondary)
                if result.holds.isEmpty {
                    Text("Nothing in this draft matches the passage yet.")
                        .font(AITheme.metaFont)
                        .foregroundStyle(AITheme.inkSecondary)
                } else {
                    ForEach(result.holds) { claim in
                        Button {
                            jump(quote: claim.quote)
                        } label: {
                            Text(claim.claim)
                                .font(.system(size: 12))
                                .foregroundStyle(AITheme.inkPrimary)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text("MISSING OR TURNED AROUND")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AITheme.inkSecondary)
                if result.issues.isEmpty {
                    Text("Nothing on the list is missing or turned around.")
                        .font(AITheme.metaFont)
                        .foregroundStyle(AITheme.inkSecondary)
                } else {
                    ForEach(result.issues) { issue in
                        Button {
                            jump(quote: issue.quote)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(issue.readerPhrase.map { "“\($0)”" } ?? "Not in your draft")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(issue.status == .inverted ? AITheme.statusError : AITheme.statusWarn)
                                if !issue.quote.isEmpty {
                                    Text("“\(issue.quote)”")
                                        .font(AITheme.quoteFont)
                                        .foregroundStyle(AITheme.inkSecondary)
                                }
                                Text(issue.explanation)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(AITheme.inkPrimary.opacity(0.9))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 3)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            DisclosureGroup("How this was checked") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("This list came from the passage before your draft was read. The check never changes your draft.")
                        .font(AITheme.metaFont)
                        .foregroundStyle(AITheme.inkSecondary)
                    ForEach(result.rubricClaims) { claim in
                        HStack(alignment: .top, spacing: 6) {
                            Text(statusLabel(claim.status))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(claim.status == .holds ? AITheme.statusReady : (claim.status == .inverted ? AITheme.statusError : AITheme.statusWarn))
                                .frame(width: 78, alignment: .leading)
                            Text(claim.claim)
                                .font(AITheme.metaFont)
                                .foregroundStyle(AITheme.inkPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.top, 4)
            }
            .font(AITheme.metaFont)
            .accessibilityIdentifier(AccessibilityID.honestCheckAuditDisclosure)
        }
    }

    private func twistBlock(_ twist: HonestCheckTwist) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("CHANGE ONE THING")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(AITheme.inkSecondary)
            Button {
                jump(quote: twist.quote ?? activeFocus?.text ?? "")
            } label: {
                Text(twist.prompt)
                    .font(.system(size: 12))
                    .foregroundStyle(AITheme.inkPrimary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 4)
    }

    private var localCompareChecklist: some View {
        let clauses = LearningTextAnalyzer.passageClauses(from: activeFocus?.text ?? "")
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Mark what your words explain")
                Spacer(minLength: 2)
                Text("\(learning.checkedLocalClauses.count) of \(clauses.count)")
                    .monospacedDigit()
                    .accessibilityLabel("\(learning.checkedLocalClauses.count) of \(clauses.count) parts marked")
            }
            .font(AITheme.metaFont)
            .foregroundStyle(Paper.secondary)
            ForEach(Array(clauses.enumerated()), id: \.offset) { index, clause in
                Toggle(isOn: Binding(
                    get: { learning.checkedLocalClauses.contains(index) },
                    set: { checked in
                        if checked {
                            learning.checkedLocalClauses.insert(index)
                        } else {
                            learning.checkedLocalClauses.remove(index)
                        }
                    }
                )) {
                    Text(clause)
                        .font(Paper.serif(15))
                        .lineSpacing(1)
                        .foregroundStyle(AITheme.inkPrimary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.checkbox)
                .accessibilityIdentifier(AccessibilityID.honestCheckClause(index))
            }
        }
    }

    private var editorSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Question (optional)", text: Binding(
                get: { learning.honestCheckQuestion },
                set: {
                    learning.honestCheckQuestion = $0
                    learning.stashHonestCheckDraft()
                }
            ))
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12))
            LearningTextView(
                text: Binding(
                    get: { learning.honestCheckDraft },
                    set: {
                        learning.honestCheckDraft = $0
                        learning.stashHonestCheckDraft()
                    }
                ),
                placeholder: "Write in your own words…",
                accessibilityID: AccessibilityID.honestCheckDraftInput,
                accessibilityLabel: "In your own words",
                isEditable: !learning.honestCheckPhase.isBusy,
                focusToken: learning.honestCheckFocusToken,
                focusPosition: .end
            )
            .frame(height: 114)
            .overlay(alignment: .leading) {
                Rectangle().fill(Color(nsColor: HelpInk.ownLine)).frame(width: 3)
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(AITheme.hairline, lineWidth: 0.75))
        }
    }

    private var actionRow: some View {
        let empty = learning.honestCheckDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let busy = learning.honestCheckPhase.isBusy
        return HStack(spacing: 8) {
            Button("Keep") {
                learning.keepHonestCheckDraft()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .disabled(empty || busy)
            .accessibilityIdentifier(AccessibilityID.honestCheckKeepButton)

            Button(activeResult == nil ? "Check with AI" : "Check again") {
                learning.runHonestCheck()
            }
            .controlSize(.regular)
            .disabled(!hasPassage || empty || busy)
            .help("Ask your AI provider to check your words against this passage")
            .accessibilityIdentifier(AccessibilityID.honestCheckRunButton)

            Button(compareTitle) {
                learning.localCompareOpen.toggle()
            }
            .controlSize(.regular)
            .disabled(!hasPassage || busy)
            .help(readingMode == .checklist ? "Leave the checklist" : "Compare your words with the passage offline")
            .accessibilityIdentifier(AccessibilityID.honestCheckCompareButton)
            Spacer(minLength: 0)
        }
    }

    private func stageProgress(_ label: String) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text(label)
                .font(AITheme.metaFont)
                .foregroundStyle(AITheme.inkSecondary)
        }
    }

    private func statusLabel(_ status: ClaimStatus) -> String {
        switch status {
        case .holds: return "In your draft"
        case .missing: return "Missing"
        case .inverted: return "Turned around"
        }
    }

    private func jump(quote: String) {
        learning.jumpToEvidence(
            quote: quote,
            page: activeFocus?.page,
            kind: .honestCheck,
            label: "Back to my draft",
            onReturn: { session.show(tab: .study, forceOpen: true) }
        )
    }
}
