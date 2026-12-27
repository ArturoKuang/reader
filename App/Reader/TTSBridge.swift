import Foundation
import ReaderCore

/// What a document pane provides so `TTSEngine` can read it aloud. All calls,
/// including the `buildTTSChapters` completion, happen on the main thread.
@MainActor
protocol TTSDocumentBridge: AnyObject {
    /// True while the document cannot yet say what text it has.
    var isTTSDocumentLoading: Bool { get }
    /// Chapter plans whose locators match the live rendered document.
    func buildTTSChapters(completion: @escaping ([TTSChapterPlan]) -> Void)
    /// The first visible position. `chapterIndex` indexes `chapters`.
    func currentTTSViewportStart(in chapters: [TTSChapterPlan]) -> (chapterIndex: Int, segmentIndex: Int, utf16Offset: Int)
    /// Like `currentTTSViewportStart`, but asks the live document first.
    func resolveCurrentTTSViewportStart(in chapters: [TTSChapterPlan], completion: @escaping ((chapterIndex: Int, segmentIndex: Int, utf16Offset: Int)) -> Void)
    /// Paints the sentence and, when known, the spoken word (relative to `segment.text`).
    /// `intent` says whether this paint may scroll; `.none` never moves the view.
    func applyTTSHighlight(chapter: TTSChapterPlan, segment: TTSDocumentSegment, wordRangeInSegment: NSRange?, intent: TTSScrollIntent)
    func clearTTSHighlight()
    /// Removes the document's own text selection, so only the spoken highlight shows.
    func clearTTSSelection()
    /// Selects the words at `locator` as if the reader had, and leaves them in the session's selection.
    func selectText(at locator: TTSSegmentLocator, completion: @escaping (Bool) -> Void)
    /// Centers the painted position because the reader asked to see it.
    func scrollToActiveTTSHighlight(animated: Bool)
    /// Extra bottom scroll padding while the player covers the pane; 0 restores it.
    func setTTSBottomInset(_ inset: CGFloat)
    /// Softly dims the page outside the active sentence while Read Aloud or Silent Pacer is active.
    func setTTSSpotlight(_ enabled: Bool)
    /// Called for user-initiated scrolls only, never for the bridge's own scrolling.
    var onManualScrollDuringTTS: (() -> Void)? { get set }
    var preferredTTSAppearanceIsDark: Bool { get }
}

extension TTSDocumentBridge {
    var isTTSDocumentLoading: Bool { false }

    func setTTSSpotlight(_ enabled: Bool) {}

    func resolveCurrentTTSViewportStart(in chapters: [TTSChapterPlan], completion: @escaping ((chapterIndex: Int, segmentIndex: Int, utf16Offset: Int)) -> Void) {
        completion(currentTTSViewportStart(in: chapters))
    }
}
