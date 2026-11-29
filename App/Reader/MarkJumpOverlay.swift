import ReaderCore
import SwiftUI

struct MarkJumpOverlay: View {
    @ObservedObject var session: ReaderSession
    var jump: (MarkEntry) -> Void
    var close: () -> Void

    var body: some View {
        let sections = MarkList.sections(local: session.marks, global: session.globalMarks)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Marks").font(.headline)
                Spacer()
                Button("Close", action: close).buttonStyle(.borderless)
                    .help("Close marks overlay (Esc)")
            }
            if sections.isEmpty {
                Text("Press m and a letter to set a mark.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(sections) { section in
                    Text(section.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, section.id == sections.first?.id ? 0 : 6)
                    ForEach(section.lines) { line in
                        Button {
                            let mark = session.marks.first { $0.id == line.id } ?? session.globalMarks.first { $0.id == line.id }
                            if let mark { jump(mark) }
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(line.symbol).font(.body.monospaced().weight(.semibold)).frame(width: 22, alignment: .leading)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(line.location).font(.callout)
                                    if !line.snippet.isEmpty {
                                        Text(line.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
    }
}
