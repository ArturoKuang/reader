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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                focusHeader
                if case .pausedOffline(let message) = learning.honestCheckPhase {
                    pausedBanner(message)
                }
                if let result = activeResult {
                    resultView(result)
                }
                if learning.localCompareOpen {
                    localCompareChecklist
                }
                if let twist = activeResult?.twist {
                    twistBlock(twist)
                }
                editorSection
                if learning.honestCheckRestoredFromDraft && activeResult == nil {
                    Text("Your unsaved draft from before.")
                        .font(AITheme.metaFont)
                        .foregroundStyle(AITheme.inkSecondary)
                }
                if learning.honestCheckPhase == .listingClaims {
                    stageProgress("Listing what the passage says, before reading your draft…")
                } else if learning.honestCheckPhase == .readingDraft {
                    stageProgress("Reading your draft against that list…")
                }
                actionRow
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private var focusHeader: some View {
        if let focus = activeFocus, !focus.text.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                Rectangle()
                    .fill(AITheme.ruleAccent)
                    .frame(width: 2)
                VStack(alignment: .leading, spacing: 3) {
                    Button(session.locationLabel(focus)) {
                        learning.jumpToEvidence(
                            quote: focus.text,
                            page: focus.page,
                            kind: .honestCheck,
                            label: "Back to my draft",
                            onReturn: { session.show(tab: .study, forceOpen: true) }
                        )
                    }
                    .font(AITheme.metaFont)
                    .buttonStyle(.borderless)
                    .foregroundStyle(AITheme.inkSecondary)
                    Text("“\(focus.text)”")
                        .font(AITheme.quoteFont)
                        .foregroundStyle(AITheme.inkPrimary.opacity(0.86))
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            Text("Select a passage in the book, then write what it says in your own words.")
                .font(AITheme.metaFont)
                .foregroundStyle(AITheme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func pausedBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Rectangle().fill(AITheme.statusWarn).frame(width: 2)
            VStack(alignment: .leading, spacing: 4) {
                Text("AI Check paused")
                    .font(.system(size: 12, weight: .semibold))
                Text(message)
                    .font(AITheme.metaFont)
                    .foregroundStyle(AITheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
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
        return VStack(alignment: .leading, spacing: 6) {
            Text("THE PASSAGE SAYS")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(AITheme.inkSecondary)
            Text("Tick each phrase your words account for.")
                .font(AITheme.metaFont)
                .foregroundStyle(AITheme.inkSecondary)
            ForEach(Array(clauses.enumerated()), id: \.offset) { index, clause in
                let checked = learning.checkedLocalClauses.contains(index)
                Button {
                    if checked {
                        learning.checkedLocalClauses.remove(index)
                    } else {
                        learning.checkedLocalClauses.insert(index)
                    }
                } label: {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: checked ? "checkmark.square.fill" : "square")
                            .font(.system(size: 12))
                            .foregroundStyle(checked ? AITheme.ruleAccent : AITheme.inkSecondary)
                        Text("“\(clause)”")
                            .font(AITheme.quoteFont)
                            .foregroundStyle(AITheme.inkPrimary)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var editorSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Your question, if you have one", text: $learning.honestCheckQuestion)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))
                .onChange(of: learning.honestCheckQuestion) { _, _ in
                    learning.stashHonestCheckDraft()
                }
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
                focusToken: learning.honestCheckFocusToken
            )
            .frame(minHeight: activeResult == nil ? 96 : 74, maxHeight: 160)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(AITheme.hairline, lineWidth: 0.75))
        }
    }

    private var actionRow: some View {
        let empty = learning.honestCheckDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let busy = learning.honestCheckPhase.isBusy
        return HStack(spacing: 8) {
            Button(activeResult == nil ? "Keep" : "Keep my words") {
                learning.keepHonestCheckDraft()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(empty || busy)
            .accessibilityIdentifier(AccessibilityID.honestCheckKeepButton)

            Button(activeResult == nil ? "Check" : "Check again") {
                learning.runHonestCheck()
            }
            .controlSize(.small)
            .disabled(empty || busy)
            .accessibilityIdentifier(AccessibilityID.honestCheckRunButton)

            Button("Compare") {
                learning.localCompareOpen.toggle()
            }
            .controlSize(.small)
            .disabled(busy)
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
