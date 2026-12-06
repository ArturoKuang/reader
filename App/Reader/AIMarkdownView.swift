import AppKit
import ReaderCore
import SwiftUI

/// Renders AI marginalia responses in New York serif with hairline code blocks
/// and clickable `(p. N)` citations that push navigation history and jump to the page.
struct AIMarkdownView: View {
    let markdown: String
    let maxPage: Int
    let onOpenPage: (Int) -> Void

    var body: some View {
        let blocks = AIMarkdownParser.parse(markdown)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == "reader-page",
                  let host = url.host,
                  let page = Int(host),
                  page >= 1 else {
                return .systemAction
            }
            onOpenPage(page)
            return .handled
        })
    }

    @ViewBuilder
    private func blockView(_ block: AIMarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let inlines):
            Text(attributed(inlines, baseFont: level <= 2 ? AITheme.headingFont : AITheme.subheadingFont))
                .foregroundStyle(AITheme.inkPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)

        case .paragraph(let inlines):
            Text(attributed(inlines, baseFont: AITheme.proseFont))
                .lineSpacing(4)
                .foregroundStyle(AITheme.inkPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

        case .bulletList(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, inlines in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•")
                            .font(AITheme.proseFont)
                            .foregroundStyle(AITheme.inkSecondary)
                        Text(attributed(inlines, baseFont: AITheme.proseFont))
                            .lineSpacing(3.5)
                            .foregroundStyle(AITheme.inkPrimary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

        case .numberedList(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(item.number).")
                            .font(AITheme.metaFont)
                            .foregroundStyle(AITheme.inkSecondary)
                        Text(attributed(item.inlines, baseFont: AITheme.proseFont))
                            .lineSpacing(3.5)
                            .foregroundStyle(AITheme.inkPrimary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

        case .blockquote(let inlines):
            HStack(alignment: .top, spacing: 8) {
                Rectangle()
                    .fill(AITheme.ruleUser)
                    .frame(width: 2)
                Text(attributed(inlines, baseFont: AITheme.quoteFont))
                    .lineSpacing(3.5)
                    .foregroundStyle(AITheme.inkSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)
            .fixedSize(horizontal: false, vertical: true)

        case .codeBlock(let language, let code):
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(language ?? "code")
                        .font(AITheme.metaFont)
                        .foregroundStyle(AITheme.inkSecondary)
                    Spacer()
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code, forType: .string)
                    }
                    .font(AITheme.metaFont)
                    .buttonStyle(.borderless)
                    .foregroundStyle(AITheme.inkSecondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                Divider()
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(code)
                        .font(AITheme.codeFont)
                        .foregroundStyle(AITheme.inkPrimary)
                        .textSelection(.enabled)
                        .padding(8)
                }
            }
            .background(AITheme.codeBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(AITheme.hairline, lineWidth: 0.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: 5))
        }
    }

    private func attributed(_ inlines: [AIMarkdownInline], baseFont: Font) -> AttributedString {
        var result = AttributedString()
        for inline in inlines {
            switch inline {
            case .text(let s):
                var part = AttributedString(s)
                part.font = baseFont
                result.append(part)
            case .bold(let s):
                var part = AttributedString(s)
                part.font = baseFont.weight(.semibold)
                result.append(part)
            case .italic(let s):
                var part = AttributedString(s)
                part.font = baseFont.italic()
                result.append(part)
            case .code(let s):
                var part = AttributedString(s)
                part.font = AITheme.codeFont
                part.backgroundColor = AITheme.codeBackground
                result.append(part)
            case .pageCitation(let page, let label):
                var part = AttributedString(label)
                if page >= 1 && (maxPage <= 1 || page <= maxPage),
                   let url = URL(string: "reader-page://\(page)") {
                    part.font = AITheme.metaFont.weight(.medium)
                    part.foregroundColor = AITheme.ruleAccent
                    part.link = url
                } else {
                    part.font = baseFont
                }
                result.append(part)
            }
        }
        return result
    }
}
