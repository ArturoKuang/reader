import AppKit
import ReaderCore
import SwiftUI

/// Quiet Editorial Utility word lookup popover:
/// New York serif headword & gloss, 2pt margin rule for contextual meaning,
/// 0ms cached recall with Refresh (⌘R), fallback attribution, and Ask AI → handoff.
struct LookupCard: View {
    @ObservedObject var session: ReaderSession
    var dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let lookup = session.lookup {
                headerRow(lookup)
                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        statusBody(lookup)

                        if !lookup.sentence.isEmpty {
                            HStack(alignment: .top, spacing: 8) {
                                Rectangle()
                                    .fill(AITheme.ruleUser)
                                    .frame(width: 2)
                                Text("“\(lookup.sentence)”\(lookup.location.isEmpty ? "" : " · \(lookup.location)")")
                                    .font(AITheme.quoteFont)
                                    .foregroundStyle(AITheme.inkSecondary)
                                    .lineLimit(3)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 260)

                Divider()
                footerRow(lookup)
            }
        }
        .padding(14)
        .frame(width: 360, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.lookupCard)
        .onExitCommand { dismiss() }
    }

    private func headerRow(_ lookup: LookupPresentation) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(lookup.word)
                .font(.system(size: 17, weight: .bold, design: .serif))
                .foregroundStyle(AITheme.inkPrimary)
                .textSelection(.enabled)
                .lineLimit(2)

            if !lookup.partOfSpeech.isEmpty {
                Text(lookup.partOfSpeech)
                    .font(.system(size: 13, design: .serif).italic())
                    .foregroundStyle(AITheme.inkSecondary)
            }

            if let times = session.words.first(where: { $0.word.caseInsensitiveCompare(lookup.word) == .orderedSame })?.count, times > 1 {
                Text("\(times)×")
                    .font(AITheme.metaFont.weight(.medium))
                    .foregroundStyle(AITheme.inkSecondary)
                    .help("Looked up \(times) times in this book")
            }

            Spacer(minLength: 4)

            Button {
                session.refreshLookup()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(AITheme.inkSecondary)
            }
            .buttonStyle(.borderless)
            .readerKeyboardShortcut(.refreshLookup)
            .accessibilityIdentifier(AccessibilityID.lookupRefreshButton)
            .help(AppShortcuts.tooltip("Refresh definition for this passage", for: .refreshLookup))

            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(AITheme.inkSecondary)
            }
            .buttonStyle(.borderless)
            .help(AppShortcuts.tooltip("Close", for: .dismissOverlay))
        }
    }

    @ViewBuilder
    private func statusBody(_ lookup: LookupPresentation) -> some View {
        switch lookup.status {
        case .loading(let providerLabel, let startedAt, let preliminary):
            TimelineView(.periodic(from: .now, by: 0.2)) { context in
                let secs = max(0, context.date.timeIntervalSince(startedAt))
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Looking up with \(providerLabel) · \(String(format: "%.1fs", secs))")
                        .font(AITheme.metaFont)
                        .foregroundStyle(AITheme.inkSecondary)
                        .lineLimit(1)
                }
            }
            if let preliminary, !preliminary.isEmpty {
                Text(preliminary)
                    .font(AITheme.proseFont)
                    .lineSpacing(3.5)
                    .foregroundStyle(AITheme.inkPrimary.opacity(0.85))
                    .lineLimit(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .cached(let definition, let explanation, _, let sentenceDiffers):
            definitionAndContext(definition: definition, explanation: explanation)
            if sentenceDiffers {
                HStack(spacing: 8) {
                    Text("Saved from an earlier passage")
                        .font(AITheme.metaFont)
                        .foregroundStyle(AITheme.statusWarn)
                    Button("Refresh for this context") {
                        session.refreshLookup()
                    }
                    .font(AITheme.metaFont.weight(.medium))
                    .buttonStyle(.borderless)
                    .foregroundStyle(AITheme.ruleAccent)
                }
            }

        case .ready(let definition, let explanation, _, _):
            definitionAndContext(definition: definition, explanation: explanation)

        case .failed(let diagnostic, let fallbackDefinition):
            if let fallbackDefinition, !fallbackDefinition.isEmpty {
                Text(fallbackDefinition)
                    .font(AITheme.proseFont)
                    .lineSpacing(3.5)
                    .foregroundStyle(AITheme.inkPrimary)
                    .lineLimit(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .top, spacing: 8) {
                Rectangle()
                    .fill(AITheme.statusError)
                    .frame(width: 2)
                VStack(alignment: .leading, spacing: 5) {
                    Text(diagnostic.headline)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AITheme.statusError)
                        .fixedSize(horizontal: false, vertical: true)
                    if !diagnostic.recoveryHint.isEmpty {
                        Text(diagnostic.recoveryHint)
                            .font(AITheme.metaFont)
                            .foregroundStyle(AITheme.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 10) {
                        Button("Retry") { session.retryLookup() }
                            .font(AITheme.metaFont.weight(.medium))
                            .buttonStyle(.borderless)
                            .foregroundStyle(AITheme.ruleAccent)
                        if diagnostic.needsSettings {
                            Button("Open Settings…") {
                                dismiss()
                                NSApp.sendAction(#selector(AppDelegate.showSettings(_:)), to: nil, from: nil)
                            }
                            .font(AITheme.metaFont)
                            .buttonStyle(.borderless)
                            .foregroundStyle(AITheme.ruleAccent)
                        }
                    }
                }
            }
            .padding(.vertical, 2)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func definitionAndContext(definition: String, explanation: String) -> some View {
        if !definition.isEmpty {
            Text(definition)
                .font(AITheme.proseFont)
                .lineSpacing(3.5)
                .foregroundStyle(AITheme.inkPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        let cleanExplanation = explanation.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanExplanation.isEmpty && cleanExplanation.caseInsensitiveCompare(definition) != .orderedSame {
            HStack(alignment: .top, spacing: 8) {
                Rectangle()
                    .fill(AITheme.ruleAccent)
                    .frame(width: 2)
                VStack(alignment: .leading, spacing: 3) {
                    Text("IN THIS PASSAGE")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.5)
                        .foregroundStyle(AITheme.inkSecondary)
                    Text(cleanExplanation)
                        .font(.system(size: 13, design: .serif))
                        .lineSpacing(3)
                        .foregroundStyle(AITheme.inkPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 2)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func footerRow(_ lookup: LookupPresentation) -> some View {
        HStack(spacing: 10) {
            provenanceLabel(lookup)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button("Ask AI →") {
                session.handoffLookupToAskAI()
                dismiss()
            }
            .buttonStyle(.borderless)
            .font(AITheme.metaFont.weight(.medium))
            .foregroundStyle(AITheme.ruleAccent)
            .accessibilityIdentifier(AccessibilityID.lookupAskAIButton)
            .help("Continue asking about this word in the Ask AI inspector")

            Button("Words") {
                session.show(tab: .words, forceOpen: true)
                dismiss()
            }
            .buttonStyle(.borderless)
            .font(AITheme.metaFont)
            .foregroundStyle(AITheme.inkSecondary)
            .help("Open this word in the Words inspector")

            Button("Undo") {
                session.undoLookup()
                dismiss()
            }
            .buttonStyle(.borderless)
            .font(AITheme.metaFont)
            .foregroundStyle(AITheme.inkSecondary)
            .help("Remove this word from saved vocabulary")

            Button {
                var allowed = CharacterSet.alphanumerics
                allowed.insert(charactersIn: "-._~")
                let encoded = lookup.word.addingPercentEncoding(withAllowedCharacters: allowed) ?? lookup.word
                if let url = URL(string: "dict://\(encoded)") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Image(systemName: "book.closed")
                    .font(.system(size: 11))
                    .foregroundStyle(AITheme.inkSecondary)
            }
            .buttonStyle(.borderless)
            .help("Open in Apple Dictionary")
        }
    }

    @ViewBuilder
    private func provenanceLabel(_ lookup: LookupPresentation) -> some View {
        switch lookup.status {
        case .ready(_, _, let providerLabel, let fallbackFrom):
            if let fallbackFrom, !fallbackFrom.isEmpty {
                Text("\(providerLabel) · fallback")
                    .font(AITheme.metaFont)
                    .foregroundStyle(AITheme.statusWarn)
                    .help("\(fallbackFrom) was unavailable; answered by \(providerLabel)")
            } else {
                Text(providerLabel)
                    .font(AITheme.metaFont)
                    .foregroundStyle(AITheme.inkSecondary)
            }
        case .cached(_, _, let providerLabel, _):
            Text("Saved · \(providerLabel)")
                .font(AITheme.metaFont)
                .foregroundStyle(AITheme.inkSecondary)
        default:
            Text(lookup.providerLabel)
                .font(AITheme.metaFont)
                .foregroundStyle(AITheme.inkSecondary)
        }
    }
}
