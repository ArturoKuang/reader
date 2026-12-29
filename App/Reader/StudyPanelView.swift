import ReaderCore
import SwiftUI

struct StudyPanelView: View {
    @ObservedObject var session: ReaderSession
    @ObservedObject var learning: LearningController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Picker("Study mode", selection: $learning.studyMode) {
                    ForEach(StudyMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityIdentifier(AccessibilityID.studyModePicker)
                .accessibilityLabel("Study mode")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            switch learning.studyMode {
            case .honestCheck:
                HonestCheckView(session: session, learning: learning)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            case .chapterWrap:
                ChapterWrapView(session: session, learning: learning)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            if learning.studyMode == .chapterWrap, learning.wrapChapterKey.isEmpty {
                learning.startChapterWrap()
            }
        }
        .onChange(of: learning.studyMode) { _, mode in
            if mode == .chapterWrap, learning.wrapChapterKey.isEmpty {
                learning.startChapterWrap()
            }
        }
    }
}
