import AppKit
import ReaderCore
import SwiftUI

struct LookupCard: View {
    @ObservedObject var session: ReaderSession
    var dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let lookup = session.lookup {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(lookup.word)
                        .font(.title2.weight(.bold))
                        .textSelection(.enabled)
                    if !lookup.partOfSpeech.isEmpty {
                        Text(lookup.partOfSpeech)
                            .font(.callout)
                            .italic()
                            .foregroundStyle(.secondary)
                    }
                    if let times = session.words.first(where: { $0.word.caseInsensitiveCompare(lookup.word) == .orderedSame })?.count, times > 1 {
                        Text("\(times)×")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(nsColor: .quaternaryLabelColor).opacity(0.3))
                            .clipShape(Capsule())
                            .help("Looked up \(times) times in this book")
                    }
                    Spacer()
                    Button(action: dismiss) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Close (Esc)")
                }

                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        switch lookup.status {
                        case .loading(let preliminary):
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Looking up with \(lookup.providerLabel)…")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            if let preliminary, !preliminary.isEmpty {
                                Text(preliminary)
                                    .font(.body)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        case .ready(let definition, let explanation):
                            if !definition.isEmpty {
                                Text(definition)
                                    .font(.body)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            let cleanExplanation = explanation.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !cleanExplanation.isEmpty && cleanExplanation.caseInsensitiveCompare(definition) != .orderedSame {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("IN THIS PASSAGE")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                    Text(cleanExplanation)
                                        .font(.callout)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(9)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.accentColor.opacity(0.08))
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        case .failed(let message, let fallbackDefinition, let needsSettings):
                            if let fallbackDefinition, !fallbackDefinition.isEmpty {
                                Text(fallbackDefinition)
                                    .font(.body)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            VStack(alignment: .leading, spacing: 6) {
                                Text(message)
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                                HStack(spacing: 10) {
                                    Button("Retry") { session.retryLookup() }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    if needsSettings {
                                        Button("Open Settings…") {
                                            dismiss()
                                            NSApp.sendAction(#selector(AppDelegate.showSettings(_:)), to: nil, from: nil)
                                        }
                                        .buttonStyle(.borderless)
                                        .controlSize(.small)
                                    }
                                }
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.orange.opacity(0.1))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }

                        if !lookup.sentence.isEmpty {
                            HStack(alignment: .top, spacing: 6) {
                                Rectangle()
                                    .fill(Color.secondary.opacity(0.35))
                                    .frame(width: 2)
                                Text("“\(lookup.sentence)”\(lookup.location.isEmpty ? "" : " · \(lookup.location)")")
                                    .font(.caption)
                                    .italic()
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 240)

                Divider()

                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.caption2)
                        Text(lookup.providerLabel)
                            .font(.caption)
                            .lineLimit(1)
                    }
                    .foregroundStyle(.secondary)
                    Spacer()
                    Button("Undo") {
                        session.undoLookup()
                        dismiss()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .help("Remove this word from saved vocabulary")
                    Button("Words") {
                        session.show(tab: .words)
                        dismiss()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .help("Open this word in the Words inspector")
                    Button {
                        var allowed = CharacterSet.alphanumerics
                        allowed.insert(charactersIn: "-._~")
                        let encoded = lookup.word.addingPercentEncoding(withAllowedCharacters: allowed) ?? lookup.word
                        if let url = URL(string: "dict://\(encoded)") {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        Image(systemName: "book.closed")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .help("Open in Apple Dictionary")
                }
            }
        }
        .padding(14)
        .frame(width: 380, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onExitCommand { dismiss() }
    }
}
