import Foundation

/// Authoritative kebab-case accessibility identifiers for Reader's macOS UI (testing spec §7.5.5).
/// Shared between AppKit/SwiftUI views, E2E flows, and `ReaderAppTests` (C4) so identifiers stay
/// consistent across platforms and cannot silently regress.
enum AccessibilityID {
    // MARK: - Reading Surface
    static let readerSurface = "reader-surface"

    // MARK: - Toolbar
    static let toolbarSidebar = "toolbar-sidebar"
    static let toolbarBackForward = "toolbar-back-forward"
    static let toolbarHighlight = "toolbar-highlight"
    static let toolbarZoomOut = "toolbar-zoom-out"
    static let toolbarZoomIn = "toolbar-zoom-in"
    static let toolbarAppearance = "toolbar-appearance"
    static let toolbarReadAloud = "toolbar-read-aloud"
    static let toolbarVault = "toolbar-vault"
    static let toolbarInspector = "toolbar-inspector"

    // MARK: - Sidebar & Inspector Tabs
    static let sidebarPicker = "sidebar-picker"
    static let sidebarTabPages = "sidebar-tab-pages"
    static let sidebarTabContents = "sidebar-tab-contents"
    static let sidebarTabMarks = "sidebar-tab-marks"
    static let sidebarNotice = "sidebar-notice"
    static let sidebarReanchorButton = "sidebar-reanchor-button"
    static let sidebarMoveNotesButton = "sidebar-move-notes-button"
    static let sidebarDismissNoticeButton = "sidebar-dismiss-notice-button"

    static let inspectorPicker = "inspector-picker"
    static let inspectorTabNotes = "inspector-tab-notes"
    static let inspectorTabWords = "inspector-tab-words"
    static let inspectorTabAskAI = "inspector-tab-ask-ai"
    static let askAIExplainButton = "ask-ai-explain-button"
    static let askAISummarizeButton = "ask-ai-summarize-button"
    static let askAIDefineButton = "ask-ai-define-button"
    static let askAIInput = "ask-ai-input"
    static let askAIProviderPicker = "ask-ai-provider-picker"
    static let askAIModePicker = "ask-ai-mode-picker"
    static let askAISendButton = "ask-ai-send-button"
    static let askAIPinFocusButton = "ask-ai-pin-focus-button"
    static let askAISwitchFocusButton = "ask-ai-switch-focus-button"
    static let askAINewThreadButton = "ask-ai-new-thread-button"

    // MARK: - Selection Bar
    static let selectionBar = "selection-bar"
    static let highlightColor1 = "highlight-color-1"
    static let highlightColor2 = "highlight-color-2"
    static let highlightColor3 = "highlight-color-3"
    static let highlightColor4 = "highlight-color-4"
    static let highlightColor5 = "highlight-color-5"
    static let highlightColor6 = "highlight-color-6"
    static let highlightRemove = "remove-highlight"
    static let selectionNoteButton = "selection-note-button"
    static let selectionLookupButton = "selection-lookup-button"
    static let selectionAIButton = "selection-ai-button"
    static let selectionAIMenuButton = "selection-ai-menu-button"
    static let selectionListenButton = "selection-listen-button"
    static let selectionCopyButton = "selection-copy-button"

    static func highlightColor(_ index: Int) -> String {
        "highlight-color-\(index)"
    }

    // MARK: - Note Popover
    static let notePopover = "note-popover"
    static let notePopoverEditor = "highlight-note-input"
    static let notePopoverSavedLabel = "note-popover-saved-label"
    static let notePopoverMoreButton = "note-popover-more-button"
    static let notePopoverDraftButton = "note-popover-draft-button"
    static let notePopoverDraftTray = "note-popover-draft-tray"
    static let noteColor1 = "note-color-1"
    static let noteColor2 = "note-color-2"
    static let noteColor3 = "note-color-3"
    static let noteColor4 = "note-color-4"
    static let noteColor5 = "note-color-5"
    static let noteColor6 = "note-color-6"

    static func noteColor(_ index: Int) -> String {
        "note-color-\(index)"
    }

    // MARK: - Annotation Browser
    static let annotationBrowser = "annotation-browser"
    static let annotationSearchField = "annotation-search-field"
    static let annotationFilterMenu = "annotation-filter-menu"
    static let annotationList = "annotation-list"
    static let annotationDeleteSelected = "annotation-delete-selected"

    // MARK: - Find Bar
    static let findBar = "find-bar"
    static let findField = "find-field"
    static let findCountLabel = "find-count-label"
    static let findPreviousButton = "find-previous-button"
    static let findNextButton = "find-next-button"
    static let findCloseButton = "find-close-button"

    // MARK: - Read Aloud Player
    static let ttsPlayer = "tts-player"
    static let ttsPlayPauseButton = "tts-play-pause-button"
    static let ttsCloseButton = "tts-close-button"
    static let ttsBackButton = "tts-back-button"
    static let ttsForwardButton = "tts-forward-button"
    static let ttsSpeedVoiceButton = "tts-speed-voice-button"
    static let ttsFollowButton = "tts-follow-button"
    static let ttsScrubber = "tts-scrubber"

    // MARK: - Sync Chip & Sheets
    static let syncStatusChip = "sync-status-chip"
    static let syncStatusPopover = "sync-sheet"
    static let syncNowButton = "sync-now"
    static let syncRetryButton = "sync-retry-button"
    static let syncCheckAgainButton = "sync-check-again-button"
    static let syncReviewConflictsButton = "sync-review-conflicts-button"

    static let conflictReviewSheet = "conflict-review-sheet"
    static let conflictKeepMacButton = "conflict-keep-mac-button"
    static let conflictKeepPhoneButton = "conflict-keep-phone-button"
    static let conflictCombineButton = "conflict-combine-button"
    static let conflictSaveCombinedButton = "conflict-save-combined-button"
    static let conflictDoneButton = "conflict-done-button"

    static let vaultSettingsSheet = "vault-settings-sheet"
    static let vaultEnabledToggle = "vault-enabled-toggle"
    static let vaultNotesFolderField = "vault-notes-folder-field"
    static let vaultVocabularyFileField = "vault-vocabulary-file-field"
    static let vaultSettingsDoneButton = "vault-settings-done-button"

    // MARK: - Settings & Words
    static let settingsTabView = "settings-tab-view"
    static let settingsGeneralTab = "settings-general-tab"
    static let settingsAITab = "settings-ai-tab"
    static let settingsVaultTab = "settings-vault-tab"
    static let settingsPhoneTab = "settings-phone-tab"
    static let settingsShortcutsTab = "settings-shortcuts-tab"
    static let settingsSelectionBarToggle = "settings-selection-bar-toggle"
    static let settingsOpenInspectorToggle = "settings-open-inspector-toggle"
    static let settingsDefaultProviderPicker = "settings-default-provider-picker"
    static let settingsResetCooldownsButton = "settings-reset-cooldowns-button"
    static func settingsProviderTest(_ provider: String) -> String {
        "settings-provider-test-\(provider)"
    }

    // MARK: - Lookup Card
    static let lookupCard = "lookup-card"
    static let lookupRefreshButton = "lookup-refresh-button"
    static let lookupAskAIButton = "lookup-ask-ai-button"

    static let wordsBrowser = "words-browser"
    static let wordsSearchField = "words-search-field"
    static let wordsList = "words-list"

    // MARK: - Image Lightbox
    static let imageLightbox = "image-lightbox"
    static let imageLightboxClose = "image-lightbox-close"
    static let imageLightboxZoomIn = "image-lightbox-zoom-in"
    static let imageLightboxZoomOut = "image-lightbox-zoom-out"
    static let imageLightboxZoomReset = "image-lightbox-zoom-reset"

    /// Static list of required accessibility identifiers verified by `ReaderAppTests` (C4).
    static let required: [String] = [
        readerSurface,
        toolbarSidebar,
        toolbarBackForward,
        toolbarHighlight,
        toolbarZoomOut,
        toolbarZoomIn,
        toolbarAppearance,
        toolbarReadAloud,
        toolbarVault,
        sidebarPicker,
        inspectorPicker,
        selectionBar,
        highlightColor1,
        highlightColor2,
        highlightColor3,
        highlightColor4,
        highlightColor5,
        highlightColor6,
        highlightRemove,
        selectionNoteButton,
        selectionLookupButton,
        selectionAIButton,
        selectionListenButton,
        selectionCopyButton,
        notePopover,
        notePopoverEditor,
        notePopoverSavedLabel,
        notePopoverMoreButton,
        annotationBrowser,
        annotationSearchField,
        annotationFilterMenu,
        annotationList,
        findBar,
        findField,
        findCountLabel,
        findPreviousButton,
        findNextButton,
        findCloseButton,
        ttsPlayer,
        ttsPlayPauseButton,
        ttsCloseButton,
        ttsBackButton,
        ttsForwardButton,
        ttsSpeedVoiceButton,
        ttsFollowButton,
        ttsScrubber,
        syncStatusChip,
        syncStatusPopover,
        conflictReviewSheet,
        vaultSettingsSheet,
        settingsTabView,
        wordsBrowser,
    ]
}
