import AppKit
import ReaderCore
import SwiftUI

/// Renders a single editorial marginalia Q&A turn inside `AskAIView`:
/// left-ruled user prompt, live streaming/phase status, rich New York serif Markdown
/// with clickable `(p. N)` citations, and structured `AIErrorDiagnostic` recovery.
struct AskAITurnView: View {
    @ObservedObject var session: ReaderSession
    let turn: AskTurn
    let onJumpPage: (Int) -> Void

    @State private var copied = false
    @State private var saved = false
    @State private var copiedCommand = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Rectangle()
                    .fill(AITheme.ruleUser)
                    .frame(width: 2)
                    .padding(.vertical, 2)
                Text(turn.prompt)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AITheme.inkPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .fixedSize(horizontal: false, vertical: true)

            switch turn.status {
            case .inFlight(let phase, let partialText):
                inFlightPhaseRow(phase: phase)
                if !partialText.isEmpty {
                    AIMarkdownView(markdown: partialText, maxPage: session.pageCount, onOpenPage: onJumpPage)
                }

            case .completed(let text, _, let providerLabel, let elapsed):
                AIMarkdownView(markdown: text, maxPage: session.pageCount, onOpenPage: onJumpPage)
                completedFooter(text: text, providerLabel: providerLabel, elapsed: elapsed)

            case .failed(let diagnostic, let partialText):
                if !partialText.isEmpty {
                    AIMarkdownView(markdown: partialText, maxPage: session.pageCount, onOpenPage: onJumpPage)
                }
                failedTurnBlock(diagnostic: diagnostic)

            case .cancelled(let partialText):
                if !partialText.isEmpty {
                    AIMarkdownView(markdown: partialText, maxPage: session.pageCount, onOpenPage: onJumpPage)
                }
                HStack(spacing: 10) {
                    Text("Stopped")
                        .font(AITheme.metaFont)
                        .foregroundStyle(AITheme.inkSecondary)
                    Button("Retry") { session.retryAskTurn(id: turn.id) }
                        .font(AITheme.metaFont.weight(.medium))
                        .buttonStyle(.borderless)
                        .foregroundStyle(AITheme.ruleAccent)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inFlightPhaseRow(phase: AskPhase) -> some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { context in
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text(phase.description)
                    .font(AITheme.metaFont)
                    .foregroundStyle(AITheme.inkSecondary)
                    .lineLimit(1)
                if let startedAt = phase.startedAt {
                    let secs = max(0, context.date.timeIntervalSince(startedAt))
                    Text(String(format: "%.1fs", secs))
                        .font(AITheme.metaFont)
                        .foregroundStyle(AITheme.inkSecondary)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func completedFooter(text: String, providerLabel: String, elapsed: TimeInterval) -> some View {
        HStack(spacing: 10) {
            Text(elapsed >= 0.05 ? "\(providerLabel) · \(String(format: "%.1fs", elapsed))" : providerLabel)
                .font(AITheme.metaFont)
                .foregroundStyle(AITheme.inkSecondary)
                .lineLimit(1)
                .help(session.answerLabel.isEmpty ? providerLabel : session.answerLabel)

            Spacer(minLength: 4)

            Button(copied ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
            }
            .font(AITheme.metaFont)
            .buttonStyle(.borderless)
            .foregroundStyle(AITheme.inkSecondary)
            .help("Copy answer to clipboard")

            Button(saved ? "Saved" : "Save as Note") {
                session.saveAnswerAsNote(turnID: turn.id)
                saved = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { saved = false }
            }
            .font(AITheme.metaFont)
            .buttonStyle(.borderless)
            .foregroundStyle(saved ? AITheme.statusReady : AITheme.inkSecondary)
            .help("Save this answer as a note on the passage")
        }
        .padding(.top, 2)
    }

    private func failedTurnBlock(diagnostic: AIErrorDiagnostic) -> some View {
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
                        .font(.system(size: 11.5))
                        .foregroundStyle(AITheme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    Button("Retry") { session.retryAskTurn(id: turn.id) }
                        .font(AITheme.metaFont.weight(.medium))
                        .buttonStyle(.borderless)
                        .foregroundStyle(AITheme.ruleAccent)

                    let alternates = session.configuredAlternateProviders(excluding: session.effectiveAskProvider)
                    if !alternates.isEmpty {
                        Menu("Switch Provider") {
                            ForEach(alternates, id: \.self) { alt in
                                Button(alt.label) {
                                    session.switchProviderAndRetry(turnID: turn.id, provider: alt)
                                }
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .font(AITheme.metaFont)
                        .fixedSize()
                    }

                    if let cmd = diagnostic.copyableCommand {
                        Button(copiedCommand ? "Copied" : "Copy `\(cmd)`") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(cmd, forType: .string)
                            copiedCommand = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedCommand = false }
                        }
                        .font(AITheme.metaFont)
                        .buttonStyle(.borderless)
                        .foregroundStyle(AITheme.inkSecondary)
                    }

                    if diagnostic.needsSettings {
                        Button("Settings…") {
                            NSApp.sendAction(#selector(AppDelegate.showSettings(_:)), to: nil, from: nil)
                        }
                        .font(AITheme.metaFont)
                        .buttonStyle(.borderless)
                        .foregroundStyle(AITheme.ruleAccent)
                    }

                    if !diagnostic.technicalDetail.isEmpty {
                        Button("Copy Details") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(diagnostic.technicalDetail, forType: .string)
                            session.showToast("Copied diagnostic details")
                        }
                        .font(AITheme.metaFont)
                        .buttonStyle(.borderless)
                        .foregroundStyle(AITheme.inkSecondary)
                    }
                }
            }
        }
        .padding(.vertical, 3)
        .fixedSize(horizontal: false, vertical: true)
    }
}
