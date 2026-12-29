import AppKit
import Foundation
import SwiftUI

/// Typed parameterized accessibility identifier for dynamic per-item controls.
struct DynamicAccessibilityID: RawRepresentable, Hashable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }
}

/// Authoritative kebab-case accessibility identifiers for Reader's macOS UI.
/// Implemented as a `String, CaseIterable` enum so duplicate identifiers are compile-time
/// errors and every static ID is automatically included in `AccessibilityID.allCases`.
enum AccessibilityID: String, CaseIterable, Hashable, Sendable {
    // MARK: - Library
    case libraryOpenButton = "library-open-button"
    case librarySampleButton = "library-sample-button"
    case homeSidebar = "home-sidebar"
    case homeLibrary = "home-library"
    case homeNotes = "home-notes"
    case homeLibraryPage = "home-library-page"
    case homeContinue = "home-continue"
    case homeBook = "home-book"
    case homeNotesPage = "home-notes-page"
    case homeNotesGrouping = "home-notes-grouping"
    case homeNoteCard = "home-note-card"
    case homeSearchPage = "home-search-page"
    case homeFoundLine = "home-found-line"

    // MARK: - Reading Surface
    case readerSurface = "reader-surface"

    // MARK: - Toolbar
    case toolbarSidebar = "toolbar-sidebar"
    case toolbarBackForward = "toolbar-back-forward"
    case toolbarLibrary = "toolbar-library"
    case toolbarAppearance = "toolbar-appearance"
    case folioContents = "folio-contents"
    case folioPosition = "folio-position"
    case folioBookmark = "folio-bookmark"
    case toolbarReadAloud = "toolbar-read-aloud"
    case toolbarVault = "toolbar-vault"
    case toolbarInspector = "toolbar-inspector"

    // MARK: - Sidebar & Inspector Tabs
    case sidebarPicker = "sidebar-picker"
    case sidebarTabPages = "sidebar-tab-pages"
    case sidebarTabContents = "sidebar-tab-contents"
    case sidebarTabMarks = "sidebar-tab-marks"
    case sidebarNotice = "sidebar-notice"
    case sidebarReanchorButton = "sidebar-reanchor-button"
    case sidebarMoveNotesButton = "sidebar-move-notes-button"
    case sidebarDismissNoticeButton = "sidebar-dismiss-notice-button"

    case inspectorPicker = "inspector-picker"
    case inspectorTabNotes = "inspector-tab-notes"
    case inspectorTabWords = "inspector-tab-words"
    case inspectorTabAskAI = "inspector-tab-ask-ai"
    case inspectorTabStudy = "inspector-tab-study"
    case studyModePicker = "study-mode-picker"
    case honestCheckDraftInput = "honest-check-draft-input"
    case honestCheckRunButton = "honest-check-run-button"
    case honestCheckKeepButton = "honest-check-keep-button"
    case honestCheckCompareButton = "honest-check-compare-button"
    case honestCheckAuditDisclosure = "honest-check-audit-disclosure"
    case chapterWrapRecallInput = "chapter-wrap-recall-input"
    case chapterWrapCheckGapsButton = "chapter-wrap-check-gaps-button"
    case chapterWrapSaveRecallButton = "chapter-wrap-save-recall-button"
    case chapterWrapPairButton = "chapter-wrap-pair-button"
    case chapterWrapFirstNote = "chapter-wrap-first-note"
    case chapterWrapSecondNote = "chapter-wrap-second-note"
    case chapterWrapFirstDisclosure = "chapter-wrap-first-disclosure"
    case chapterWrapSecondDisclosure = "chapter-wrap-second-disclosure"
    case chapterWrapSynthesisInput = "chapter-wrap-synthesis-input"
    case chapterWrapSaveSynthesisButton = "chapter-wrap-save-synthesis-button"
    case reentryBanner = "reentry-banner"
    case reentryRecallButton = "reentry-recall-button"
    case reentryRecallInput = "reentry-recall-input"
    case reentryGuessButton = "reentry-guess-button"
    case reentryGuessInput = "reentry-guess-input"
    case reentryDismissButton = "reentry-dismiss-button"
    case evidenceReturnPill = "evidence-return-pill"
    case reviewWindow = "review-window"
    case reviewClozeInput = "review-cloze-input"
    case reviewRecallInput = "review-recall-input"
    case reviewRevealButton = "review-reveal-button"
    case reviewGradeForgot = "review-grade-forgot"
    case reviewGradeHard = "review-grade-hard"
    case reviewGradeGood = "review-grade-good"
    case reviewGradeEasy = "review-grade-easy"
    case reviewOverrideSameButton = "review-override-same-button"
    case homeReviewBanner = "home-review-banner"
    case askAIExplainButton = "ask-ai-explain-button"
    case askAISummarizeButton = "ask-ai-summarize-button"
    case askAIDefineButton = "ask-ai-define-button"
    case askAIInput = "ask-ai-input"
    case askAIProviderPicker = "ask-ai-provider-picker"
    case askAIModePicker = "ask-ai-mode-picker"
    case askAISendButton = "ask-ai-send-button"
    case askAIPinFocusButton = "ask-ai-pin-focus-button"
    case askAISwitchFocusButton = "ask-ai-switch-focus-button"
    case askAINewThreadButton = "ask-ai-new-thread-button"

    // MARK: - Help Card
    case helpCard = "help-card"
    case helpStartButton = "help-start-button"
    case helpMoreButton = "help-more-button"
    case helpCloseButton = "help-close-button"
    case helpRelatedNote = "help-related-note"
    case helpAnswer = "help-answer"
    case helpAskButton = "help-ask-button"
    case helpAskField = "help-ask-field"
    case helpAskSendButton = "help-ask-send-button"
    case helpAnotherWayButton = "help-another-way-button"
    case helpRetryButton = "help-retry-button"
    case helpShowLineButton = "help-show-line-button"
    case helpWriteButton = "help-write-button"
    case helpQuestionField = "help-question-field"
    case helpWordsField = "help-words-field"
    case helpKeepButton = "help-keep-button"
    case helpKeepMeaningButton = "help-keep-meaning-button"
    case helpCompareButton = "help-compare-button"
    case helpBackButton = "help-back-button"
    case helpOpenNoteButton = "help-open-note-button"
    case highlightColor1 = "highlight-color-1"
    case highlightColor2 = "highlight-color-2"
    case highlightColor3 = "highlight-color-3"
    case highlightColor4 = "highlight-color-4"
    case highlightColor5 = "highlight-color-5"
    case highlightColor6 = "highlight-color-6"
    case highlightRemove = "remove-highlight"

    // MARK: - Note Popover & Margin Rail
    case notePopover = "note-popover"
    case notePopoverEditor = "highlight-note-input"
    case notePopoverEditButton = "note-popover-edit-button"
    case notePopoverCloseButton = "note-popover-close-button"
    case notePopoverSavedLabel = "note-popover-saved-label"
    case notePopoverMoreButton = "note-popover-more-button"
    case notePopoverDraftButton = "note-popover-draft-button"
    case notePopoverDraftTray = "note-popover-draft-tray"
    case noteColor1 = "note-color-1"
    case noteColor2 = "note-color-2"
    case noteColor3 = "note-color-3"
    case noteColor4 = "note-color-4"
    case noteColor5 = "note-color-5"
    case noteColor6 = "note-color-6"
    case notePopoverQuestionField = "note-question-field"
    case notePopoverConnectButton = "note-connect-button"
    case notePopoverConnectedNote = "note-connected-note"
    case connectList = "connect-list"
    case connectSearchField = "connect-search-field"
    case connectRow = "connect-row"
    case notePeek = "note-peek"
    case notePeekConnected = "note-peek-connected"
    case notePeekRemoveButton = "note-peek-remove-button"

    // MARK: - Annotation Browser
    case annotationBrowser = "annotation-browser"
    case annotationSearchField = "annotation-search-field"
    case annotationFilterMenu = "annotation-filter-menu"
    case annotationList = "annotation-list"
    case annotationDeleteSelected = "annotation-delete-selected"

    // MARK: - Find Bar
    case findBar = "find-bar"
    case findField = "find-field"
    case findCountLabel = "find-count-label"
    case findPreviousButton = "find-previous-button"
    case findNextButton = "find-next-button"
    case findCloseButton = "find-close-button"

    // MARK: - Read Aloud Player
    case ttsPlayer = "tts-player"
    case ttsPlayPauseButton = "tts-play-pause-button"
    case ttsCloseButton = "tts-close-button"
    case ttsBackButton = "tts-back-button"
    case ttsForwardButton = "tts-forward-button"
    case ttsExplainButton = "tts-explain-button"
    case ttsSpeedVoiceButton = "tts-speed-voice-button"
    case ttsSpotlightButton = "tts-spotlight-button"
    case ttsFollowButton = "tts-follow-button"
    case ttsScrubber = "tts-scrubber"

    // MARK: - Study & Comprehension Sheets
    case chapterBriefSheet = "chapter-brief-sheet"
    case chapterBriefRegenerateButton = "chapter-brief-regenerate-button"
    case unpackPopover = "unpack-popover"
    case recallSheet = "recall-sheet"
    case recallResponseInput = "recall-response-input"
    case recallSaveNoteButton = "recall-save-note-button"
    case recallCheckAIButton = "recall-check-ai-button"

    // MARK: - Sync Chip & Sheets
    case syncStatusChip = "sync-status-chip"
    case syncStatusPopover = "sync-sheet"
    case syncNowButton = "sync-now"
    case syncRetryButton = "sync-retry-button"
    case syncCheckAgainButton = "sync-check-again-button"
    case syncReviewConflictsButton = "sync-review-conflicts-button"

    case conflictReviewSheet = "conflict-review-sheet"
    case conflictKeepMacButton = "conflict-keep-mac-button"
    case conflictKeepPhoneButton = "conflict-keep-phone-button"
    case conflictCombineButton = "conflict-combine-button"
    case conflictSaveCombinedButton = "conflict-save-combined-button"
    case conflictDoneButton = "conflict-done-button"

    case vaultSettingsSheet = "vault-settings-sheet"
    case vaultEnabledToggle = "vault-enabled-toggle"
    case vaultNotesFolderField = "vault-notes-folder-field"
    case vaultVocabularyFileField = "vault-vocabulary-file-field"
    case vaultSettingsDoneButton = "vault-settings-done-button"

    // MARK: - Settings & Words
    case settingsTabView = "settings-tab-view"
    case settingsGeneralTab = "settings-general-tab"
    case settingsAITab = "settings-ai-tab"
    case settingsVaultTab = "settings-vault-tab"
    case settingsPhoneTab = "settings-phone-tab"
    case settingsShortcutsTab = "settings-shortcuts-tab"
    case settingsSelectionBarToggle = "settings-selection-bar-toggle"
    case settingsOpenInspectorToggle = "settings-open-inspector-toggle"
    case settingsDefaultProviderPicker = "settings-default-provider-picker"
    case settingsResetCooldownsButton = "settings-reset-cooldowns-button"

    // MARK: - Lookup Card
    case lookupCard = "lookup-card"
    case lookupRefreshButton = "lookup-refresh-button"
    case lookupAskAIButton = "lookup-ask-ai-button"

    case wordsBrowser = "words-browser"
    case wordsSearchField = "words-search-field"
    case wordsList = "words-list"

    // MARK: - Image Lightbox
    case imageLightbox = "image-lightbox"
    case imageLightboxClose = "image-lightbox-close"
    case imageLightboxZoomIn = "image-lightbox-zoom-in"
    case imageLightboxZoomOut = "image-lightbox-zoom-out"
    case imageLightboxZoomReset = "image-lightbox-zoom-reset"

    // MARK: - Dynamic Identifiers
    static func honestCheckClause(_ index: Int) -> DynamicAccessibilityID {
        DynamicAccessibilityID(rawValue: "honest-check-clause-\(index)")
    }

    static func highlightColor(_ index: Int) -> DynamicAccessibilityID {
        DynamicAccessibilityID(rawValue: "highlight-color-\(index)")
    }

    static func noteColor(_ index: Int) -> DynamicAccessibilityID {
        DynamicAccessibilityID(rawValue: "note-color-\(index)")
    }

    static func settingsProviderTest(_ provider: String) -> DynamicAccessibilityID {
        DynamicAccessibilityID(rawValue: "settings-provider-test-\(provider)")
    }

    static func marginNoteCard(_ annotationID: String) -> DynamicAccessibilityID {
        DynamicAccessibilityID(rawValue: "margin-note-card-\(annotationID)")
    }
}

extension View {
    func accessibilityIdentifier(_ id: AccessibilityID) -> some View {
        accessibilityIdentifier(id.rawValue)
    }

    func accessibilityIdentifier(_ id: DynamicAccessibilityID) -> some View {
        accessibilityIdentifier(id.rawValue)
    }
}

extension NSView {
    func setAccessibilityIdentifier(_ id: AccessibilityID) {
        setAccessibilityIdentifier(id.rawValue)
    }

    func setAccessibilityIdentifier(_ id: DynamicAccessibilityID) {
        setAccessibilityIdentifier(id.rawValue)
    }
}

extension NSToolbarItem.Identifier {
    init(_ id: AccessibilityID) {
        self.init(id.rawValue)
    }
}
