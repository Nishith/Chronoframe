import Foundation

/// Single source of truth for accessibility identifiers used by interactive and
/// structural UI elements.
///
/// These identifiers are consumed by the XCUITest target
/// (`ui/Xcode/UITests/ChronoframeUITests.swift`) to locate elements. Keeping
/// them centralized — rather than scattered as bare string literals across the
/// view layer — prevents silent drift between a view and the test that looks it
/// up, and lets `AccessibilityTests` assert they are non-empty, space-free, and
/// unique.
///
/// String values must remain byte-identical to the literals that previously
/// lived inline, so existing XCUITest queries keep matching.
enum AccessibilityIdentifiers {

    // MARK: - Setup

    static let chooseSourceButton = "chooseSourceButton"
    static let chooseDestinationButton = "chooseDestinationButton"
    static let dropZone = "dropZone"
    static let folderStructurePicker = "folderStructurePicker"
    static let profilePicker = "profilePicker"
    static let previewButton = "previewButton"
    static let transferButton = "transferButton"
    static let setupPreflightChecklist = "setupPreflightChecklist"
    static let setupSafetyDetailsDisclosure = "setupSafetyDetailsDisclosure"
    static let setupHeroTitle = "setupHeroTitle"
    static let setupSourceItems = "setup.sourceItems"
    static let setupUnreachableSources = "setup.unreachableSources"
    static let setupUnreachableSourceRemovePrefix = "setup.unreachableSources.remove."
    static let setupFolderLayoutPicker = "setup.folderLayoutPicker"
    /// Prefix for the per-row remove buttons; the row index is appended.
    static let setupSourceItemRemovePrefix = "setup.sourceItem.remove."

    // MARK: - Run

    static let consoleScrollView = "consoleScrollView"
    static let openDestinationButton = "openDestinationButton"
    static let openReportButton = "openReportButton"
    static let openLogsButton = "openLogsButton"
    static let startTransferFromPreviewButton = "startTransferFromPreviewButton"
    static let runFreeMonthCopy = "runFreeMonthCopy"
    static let runFreeMonthMenu = "runFreeMonthMenu"
    static let runUnlockEverything = "runUnlockEverything"
    static let runWorkspaceTabs = "runWorkspaceTabs"
    static let runIdleOnboardingCard = "runIdleOnboardingCard"
    static let runOutcomeSummaryCard = "runOutcomeSummaryCard"
    static let runOutcomeUndoCopy = "runOutcomeUndoCopy"
    static let runOutcomeAddFolder = "runOutcomeAddFolder"
    static let runOutcomeUnlockRest = "runOutcomeUnlockRest"
    static let runOutcomeSeeEveryFile = "run.outcome.seeEveryFile"
    static let runPreviewSeeEveryFile = "run.preview.seeEveryFile"
    static let runOutcomeDetailClose = "run.outcome.detail.close"
    static let runOutcomeDetailFilter = "run.outcome.detail.filter"
    static let runOutcomeDetailSearch = "run.outcome.detail.search"
    static let runOutcomeDetailRebuildPreview = "run.outcome.detail.rebuildPreview"
    static let runOutcomeDetailList = "run.outcome.detail.list"
    static let runPreviewSummary = "run.preview.summary"
    static let runDetailsDisclosure = "runDetailsDisclosure"
    /// `layoutPicture.<FolderStructure.rawValue>` for the three offered layouts.
    static func layoutPicture(_ rawValue: String) -> String { "layoutPicture.\(rawValue)" }
    static let layoutPictureYearMonth = layoutPicture("YYYY/MM")
    static let layoutPictureYearMonthDay = layoutPicture("YYYY/MM/DD")
    static let layoutPictureYear = layoutPicture("YYYY")
    static let runNextStepCard = "run.nextStep.card"
    static let runNextStepFindDuplicates = "run.nextStep.findDuplicates"
    static let previewReviewFilter = "previewReviewFilter"
    static let previewReviewFixClock = "previewReviewFixClock"
    static let previewReviewUndoBatch = "previewReviewUndoBatch"
    static let batchClockSheet = "batchClockSheet"
    static let batchClockMode = "batchClockMode"
    static let batchClockApply = "batchClockApply"
    static let batchClockRow = "batchClockRow"

    // MARK: - Organize

    static let refreshLibraryHealthButton = "refreshLibraryHealthButton"
    static let reorganizeDestinationButton = "reorganizeDestinationButton"

    // MARK: - Watched Sources

    static let watchedSourcesTitle = "watchedSourcesTitle"
    static let watchedSourcesAddButton = "watchedSourcesAddButton"
    static let watchedSourcesRefreshButton = "watchedSourcesRefreshButton"
    static func watchedSourceRow(_ id: some CustomStringConvertible) -> String { "watchedSourceRow-\(id)" }
    static func watchedSourceImportButton(_ id: some CustomStringConvertible) -> String { "watchedSourceImport-\(id)" }

    // MARK: - Photos Import

    static let photosRequestAccessButton = "photosRequestAccessButton"
    static let photosOpenSettingsButton = "photosOpenSettingsButton"
    static let photosImportButton = "photosImportButton"
    static let photosAlbumPicker = "photosAlbumPicker"
    static let photosImportStopButton = "photos.import.stop"
    static let photosImportResumeButton = "photos.import.resume"
    static let photosImportDiscardButton = "photos.import.discard"
    static func photosAssetCell(_ id: some CustomStringConvertible) -> String { "photosAssetCell-\(id)" }

    // MARK: - Deduplicate

    static let dedupeAcceptAllSuggestionsButton = "dedupeAcceptAllSuggestionsButton"
    static let dedupeAcceptClusterSuggestionButton = "dedupeAcceptClusterSuggestionButton"
    static let dedupeAcceptHighConfidenceButton = "dedupeAcceptHighConfidenceButton"
    static let dedupeCancelCommitButton = "dedupeCancelCommitButton"
    static let dedupeChangeFolderButton = "dedupeChangeFolderButton"
    static let dedupeCommitButton = "dedupeCommitButton"
    static let dedupeCommitFooter = "dedupeCommitFooter"
    static let dedupeCommitReviewedButton = "dedupeCommitReviewedButton"
    static let dedupeDecisionControl = "dedupeDecisionControl"
    static let dedupeFolderHistorySection = "dedupeFolderHistorySection"
    static let dedupeLanes = "dedupe.lanes"
    static let dedupeLanesAcceptSafe = "dedupe.lanes.acceptSafe"
    static let dedupeLanesQuickReview = "dedupe.lanes.quickReview"
    static let dedupeLanesQuickReviewNearlyIdentical = "dedupe.lanes.quickReviewNearlyIdentical"
    static let quickReviewAcceptRest = "quickReview.acceptRest"
    static let dedupeFreeBatchCommit = "dedupe.freeBatchCommit"
    static let dedupeUnlockAll = "dedupe.unlockAll"
    static let dedupeMemberStrip = "dedupeMemberStrip"
    static let dedupeProtectedFoldersCard = "dedupeProtectedFoldersCard"
    static let dedupeAddProtectedFolderButton = "dedupeAddProtectedFolderButton"
    static let dedupeProtectedFolderRow = "dedupeProtectedFolderRow"
    static let dedupeRemoveProtectedFolderButton = "dedupeRemoveProtectedFolderButton"
    static let dedupeStartNewProtectedListButton = "dedupeStartNewProtectedListButton"
    static let dedupeProtectionBlockNote = "dedupeProtectionBlockNote"
    static let dedupeShowProtectedFoldersButton = "dedupeShowProtectedFoldersButton"
    static let dedupeProtectThisFolderButton = "dedupeProtectThisFolderButton"
    static let dedupeProtectedBadge = "dedupeProtectedBadge"
    static let dedupeProtectedKeptNote = "dedupeProtectedKeptNote"
    static let dedupeOpenRunHistoryButton = "dedupeOpenRunHistoryButton"
    static let dedupePausedScanSection = "dedupePausedScanSection"
    static let dedupeRapidTriageButton = "dedupeRapidTriageButton"
    static let dedupeResumePausedScanButton = "dedupeResumePausedScanButton"
    static let dedupeReviewActionsMenu = "dedupeReviewActionsMenu"
    static let dedupeReviewChangeFolderButton = "dedupeReviewChangeFolderButton"
    static let dedupeReviewClusterList = "dedupeReviewClusterList"
    static let dedupeReviewDetail = "dedupeReviewDetail"
    static let dedupeReviewSettingsButton = "dedupeReviewSettingsButton"
    static let dedupeRestoredBanner = "dedupe.restored.banner"
    static let dedupeRestoredBannerDismiss = "dedupe.restored.dismiss"
    static let dedupeSavedReviewDiscard = "dedupe.saved.discard"
    static let dedupeSavedReviewResume = "dedupe.saved.resume"
    static let dedupeUseHistoryFolderButton = "dedupeUseHistoryFolderButton"

    // MARK: - History

    static let historyFilterControl = "historyFilterControl"
    static let historyMode = "history.mode"
    /// Every Find a Photo result row carries this identifier.
    static let historyFindRow = "history.find.row"
    static let historyFindOpenReceipt = "history.find.openReceipt"
    static let historyFindReveal = "history.find.reveal"
    static let historyFindTruncated = "history.find.truncated"
    static let recoveryCenterSection = "recoveryCenterSection"
    static let useHistoricalSourceButton = "useHistoricalSourceButton"
    static let revealHistoricalSourceButton = "revealHistoricalSourceButton"
    static let receiptFileCount = "receiptFileCount"
    static let receiptCloseButton = "receiptCloseButton"
    static let receiptItemList = "receiptItemList"
    static let receiptVerifyButton = "receiptVerifyButton"

    // MARK: - Profiles

    static let activeProfileBadge = "activeProfileBadge"

    // MARK: - NAS Library

    /// Identifiers for the NAS Library workspace. There is deliberately no
    /// identifier for any action that changes files on a NAS.
    enum NAS {
        static let chooseFolder = "nas.chooseFolder"
        static let startAssessment = "nas.startAssessment"
        static let stop = "nas.stop"
        static let reconnect = "nas.reconnect"
        static let confirmIdentity = "nas.confirmIdentity"
        static let groupList = "nas.groupList"
        static let groupRow = "nas.groupRow"
        static let loadPreview = "nas.loadPreview"
        static let keeperPicker = "nas.keeperPicker"
        static let folderSummary = "nas.folderSummary"
        static let stateBanner = "nas.stateBanner"

        static let all: [String] = [
            chooseFolder, startAssessment, stop, reconnect, confirmIdentity,
            groupList, groupRow, loadPreview, keeperPicker, folderSummary, stateBanner,
        ]
    }

    // MARK: - Verify

    /// Identifiers for the Verify workspace. There is deliberately no identifier for
    /// any action that changes a file in the checked folder.
    enum Verify {
        static let chooseFolder = "verify.chooseFolder"
        static let checkNow = "verify.checkNow"
        static let stop = "verify.stop"
        static let startTracking = "verify.startTracking"
        static let markExpected = "verify.markExpected"
        static let exportList = "verify.exportList"
        static let filter = "verify.filter"
        static let findingsTable = "verify.findingsTable"
        static let scheduleToggle = "verify.scheduleToggle"
        static let intervalPicker = "verify.intervalPicker"
        static let statusMessage = "verify.statusMessage"
        static let stateBlock = "verify.stateBlock"

        static let all: [String] = [
            chooseFolder, checkNow, stop, startTracking, markExpected, exportList,
            filter, findingsTable, scheduleToggle, intervalPicker, statusMessage, stateBlock,
        ]
    }

    // MARK: - Guided setup

    /// Identifiers for the guided first-run setup. The place buttons are keyed by
    /// `GuidedSourcePlace.rawValue`.
    enum Guided {
        static func source(_ place: GuidedSourcePlace) -> String { "guided.source.\(place.rawValue)" }
        static let sourceApplePhotos = "guided.source.applePhotos"
        static let destinationChoose = "guided.destination.choose"
        static let start = "guided.start"
        static let useFullSetup = "guided.useFullSetup"

        static let all: [String] = GuidedSourcePlace.allCases.map { source($0) } + [
            sourceApplePhotos, destinationChoose, start, useFullSetup,
        ]
    }

    // MARK: - Free trial

    static let trialIndicatorOrganize = "trialIndicator.organize"
    static let trialIndicatorDedupe = "trialIndicator.dedupe"

    // MARK: - Settings

    static let diagnosticsLogBufferStepper = "diagnosticsLogBufferStepper"
    static let smartEventSuggestionsToggle = "smartEventSuggestionsToggle"

    // MARK: - Per-row dynamic identifiers

    // Accept any `CustomStringConvertible` so these reproduce the original
    // string-interpolation behavior exactly — the row identifiers were keyed by
    // a `UUID` (`"openArtifact_\(entry.id)"`), whose interpolation equals its
    // `uuidString` — while still working with `String` keys (e.g. profile names).

    /// Identifier for the "Open" action of a history artifact row.
    static func openArtifact(_ id: some CustomStringConvertible) -> String { "openArtifact_\(id)" }
    /// Identifier for the "Reveal in Finder" action of a history artifact row.
    static func revealArtifact(_ id: some CustomStringConvertible) -> String { "revealArtifact_\(id)" }
    /// Identifier for the "Revert" action of a history artifact row.
    static func revertArtifact(_ id: some CustomStringConvertible) -> String { "revertArtifact_\(id)" }
    /// Identifier for the "Copy Path" action of a history artifact row.
    static func copyArtifactPath(_ id: some CustomStringConvertible) -> String { "copyArtifactPath_\(id)" }
    /// Identifier for a saved-profile row, keyed by profile name.
    static func profileName(_ name: some CustomStringConvertible) -> String { "profileName-\(name)" }
    /// Identifier for a primary sidebar destination, keyed by its raw value.
    static func sidebarDestination(_ id: some CustomStringConvertible) -> String { "sidebarDestination-\(id)" }

    // MARK: - Enumeration

    /// All static (non-parameterized) identifiers. Used by `AccessibilityTests`
    /// to assert non-emptiness, absence of spaces, and uniqueness. Parameterized
    /// identifiers (e.g. per-row artifact actions) are intentionally excluded.
    static let all: [String] = [
        chooseSourceButton, chooseDestinationButton, dropZone, folderStructurePicker,
        profilePicker, previewButton, transferButton, setupPreflightChecklist,
        setupSafetyDetailsDisclosure, setupHeroTitle, setupSourceItems, setupUnreachableSources,
        consoleScrollView, openDestinationButton, openReportButton, openLogsButton,
        startTransferFromPreviewButton, runFreeMonthCopy, runFreeMonthMenu, runUnlockEverything,
        runWorkspaceTabs, runIdleOnboardingCard,
        runOutcomeSummaryCard, runOutcomeUndoCopy, runOutcomeAddFolder, runOutcomeUnlockRest,
        runOutcomeSeeEveryFile, runPreviewSeeEveryFile, runOutcomeDetailClose, runOutcomeDetailFilter, runOutcomeDetailSearch,
        runOutcomeDetailRebuildPreview, runOutcomeDetailList,
        runPreviewSummary, previewReviewFilter,
        previewReviewFixClock, previewReviewUndoBatch,
        batchClockSheet, batchClockMode, batchClockApply, batchClockRow,
        runDetailsDisclosure, layoutPictureYearMonth, layoutPictureYearMonthDay, layoutPictureYear,
        refreshLibraryHealthButton, reorganizeDestinationButton,
        dedupeAcceptAllSuggestionsButton, dedupeAcceptClusterSuggestionButton,
        dedupeAcceptHighConfidenceButton, dedupeCancelCommitButton, dedupeChangeFolderButton,
        dedupeCommitButton, dedupeCommitFooter, dedupeCommitReviewedButton,
        dedupeDecisionControl, dedupeFolderHistorySection, dedupeMemberStrip, dedupeOpenRunHistoryButton,
        dedupePausedScanSection, dedupeRapidTriageButton, dedupeResumePausedScanButton,
        dedupeReviewActionsMenu, dedupeReviewChangeFolderButton, dedupeReviewClusterList,
        dedupeReviewDetail, dedupeReviewSettingsButton, dedupeUseHistoryFolderButton,
        dedupeRestoredBanner, dedupeRestoredBannerDismiss, dedupeSavedReviewDiscard, dedupeSavedReviewResume,
        dedupeProtectedFoldersCard, dedupeAddProtectedFolderButton, dedupeProtectedFolderRow,
        dedupeRemoveProtectedFolderButton, dedupeStartNewProtectedListButton, dedupeProtectionBlockNote,
        dedupeShowProtectedFoldersButton,
        dedupeProtectThisFolderButton, dedupeProtectedBadge, dedupeProtectedKeptNote,
        dedupeLanes, dedupeLanesAcceptSafe, dedupeLanesQuickReview,
        dedupeLanesQuickReviewNearlyIdentical, quickReviewAcceptRest, dedupeFreeBatchCommit, dedupeUnlockAll,
        historyFilterControl, historyMode, historyFindRow, historyFindOpenReceipt, historyFindReveal, historyFindTruncated,
        recoveryCenterSection, useHistoricalSourceButton,
        revealHistoricalSourceButton, receiptFileCount, receiptCloseButton, receiptItemList, receiptVerifyButton,
        activeProfileBadge,
        trialIndicatorOrganize, trialIndicatorDedupe,
        diagnosticsLogBufferStepper, smartEventSuggestionsToggle,
    ] + NAS.all + Verify.all + Guided.all
}
