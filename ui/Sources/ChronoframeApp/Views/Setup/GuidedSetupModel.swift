#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

/// The two questions of the first-run guided setup.
enum GuidedSetupStep: Equatable { case source, destination }

/// The places the first question offers. The raw value is part of each button's
/// accessibility identifier, so it is never renamed.
enum GuidedSourcePlace: String, CaseIterable { case pictures, desktop, downloads, externalDrive, other }

enum GuidedSourceKind: Equatable { case folder, applePhotos }

/// What `GuidedSetupGate` reads. Everything but `isEligible` describes whether
/// the person has already set anything up.
struct GuidedSetupGateInputs: Equatable {
    var isEligible: Bool
    var didOnboard: Bool
    var sourcePath: String
    var sourceItemCount: Int
    var destinationPath: String
    var hasHistory: Bool
    var hasProfiles: Bool
}

enum GuidedSetupGate {
    /// True only for an eligible person who has not been through onboarding and
    /// has no folders, history or saved setups.
    static func shouldShow(_ inputs: GuidedSetupGateInputs) -> Bool {
        inputs.isEligible
            && !inputs.didOnboard
            && inputs.sourcePath.isEmpty
            && inputs.sourceItemCount == 0
            && inputs.destinationPath.isEmpty
            && !inputs.hasHistory
            && !inputs.hasProfiles
    }
}

/// Copy and decisions for the guided setup screen. Holds no state of its own
/// beyond what the view gives it, so every sentence is testable.
struct GuidedSetupModel: Equatable {
    var step: GuidedSetupStep
    var sourceKind: GuidedSourceKind
    var sourcePath: String
    var destinationPath: String
    var isMeasuring: Bool
    var estimate: FolderSizeEstimate?
    /// The free-space figure and the destination it was measured for. The figure is only ever read
    /// back for that same destination, so a newly chosen folder never shows the previous one's figure.
    private var measuredFreeBytes: Int64?
    private var measuredFreeBytesPath: String?

    var destinationFreeBytes: Int64? {
        measuredFreeBytesPath == destinationPath ? measuredFreeBytes : nil
    }

    init(
        step: GuidedSetupStep = .source,
        sourceKind: GuidedSourceKind = .folder,
        sourcePath: String = "",
        destinationPath: String = "",
        isMeasuring: Bool = false,
        estimate: FolderSizeEstimate? = nil,
        destinationFreeBytes: Int64? = nil
    ) {
        self.step = step
        self.sourceKind = sourceKind
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
        self.isMeasuring = isMeasuring
        self.estimate = estimate
        self.measuredFreeBytes = destinationFreeBytes
        self.measuredFreeBytesPath = destinationPath
    }

    mutating func recordDestinationFreeBytes(_ bytes: Int64?, for path: String) {
        measuredFreeBytes = bytes
        measuredFreeBytesPath = path
    }

    mutating func clearDestinationFreeBytes() {
        measuredFreeBytes = nil
        measuredFreeBytesPath = nil
    }

    /// True when a source appeared from outside the screen (the Library menu's Add Folders, say) while
    /// either question is up. A drop already ends guided setup on both steps (SetupView's onDrop sets
    /// didOnboard); this makes the menu route do the same. The screen's own picker is excluded: on the
    /// first question by `isChoosingSource`, on the second because the picker's result is the
    /// `acknowledgedSourcePath` the screen recorded when it moved on.
    static func sourceAddedElsewhereEndsGuidedSetup(
        step: GuidedSetupStep,
        isChoosingSource: Bool,
        sourcePath: String,
        acknowledgedSourcePath: String
    ) -> Bool {
        guard !isChoosingSource, !sourcePath.isEmpty else { return false }
        switch step {
        case .source: return true
        case .destination: return sourcePath != acknowledgedSourcePath
        }
    }

    var title: String {
        switch step {
        case .source:
            return AppLocalization.string("Where are most of your photos?")
        case .destination:
            return AppLocalization.string("Where should the organized copy go?")
        }
    }

    var body: String {
        switch step {
        case .source:
            return AppLocalization.string(
                "Pick one place to start. You can add more later. Chronoframe only reads this place: nothing in it is moved, renamed or deleted."
            )
        case .destination:
            switch sourceKind {
            case .folder:
                return AppLocalization.string(
                    "Chronoframe builds a new, organized copy there. Your originals stay exactly where they are."
                )
            case .applePhotos:
                return AppLocalization.string(
                    "Chronoframe copies your photos out of Apple Photos into this folder. Your Photos library is never changed."
                )
            }
        }
    }

    /// The line about the size of the chosen folder; nil for Apple Photos and on the first step.
    var measureLine: String? {
        guard step == .destination, sourceKind == .folder else { return nil }
        if isMeasuring {
            return AppLocalization.string("Measuring your folder…")
        }
        guard let estimate else {
            return AppLocalization.string(
                "Chronoframe could not measure this folder. Space is checked again before copying."
            )
        }
        let size = Self.sizeText(estimate.totalBytes)
        if estimate.isComplete {
            return Self.format(
                "Your folder holds about %@ in %@.",
                size,
                PluralPhrases.files(estimate.fileCount)
            )
        }
        return AppLocalization.format("Your folder holds at least %@.", size)
    }

    /// The line about room on the destination drive, once a destination is chosen.
    var spaceLine: String? {
        guard step == .destination, !destinationPath.isEmpty else { return nil }
        guard let free = destinationFreeBytes else {
            return AppLocalization.string("Free space on this drive is unknown.")
        }
        let freeText = Self.sizeText(free)
        guard let estimate = settledEstimate else {
            return AppLocalization.format("%@ free here.", freeText)
        }
        if free < estimate.totalBytes {
            // An incomplete estimate is a lower bound: say "at least", as measureLine does.
            return Self.format(
                estimate.isComplete
                    ? "%@ free here, and your folder holds about %@. It may not all fit. Pick a bigger drive, or continue: the copy pauses safely if space runs out."
                    : "%@ free here, and your folder holds at least %@. It may not all fit. Pick a bigger drive, or continue: the copy pauses safely if space runs out.",
                freeText,
                Self.sizeText(estimate.totalBytes)
            )
        }
        // An incomplete estimate is only a lower bound, so it cannot promise the folder fits.
        guard estimate.isComplete else {
            return AppLocalization.format("%@ free here.", freeText)
        }
        return Self.format(
            "%@ free here. That is enough for about %@ (estimate, checked again when the copy starts).",
            freeText,
            Self.sizeText(estimate.totalBytes)
        )
    }

    /// True when the folder is bigger than the free space. A warning only: it never stops the person.
    var spaceIsWarning: Bool {
        guard step == .destination,
              !destinationPath.isEmpty,
              let free = destinationFreeBytes,
              let estimate = settledEstimate
        else { return false }
        return free < estimate.totalBytes
    }

    var primaryTitle: String {
        guard step == .destination else { return "" }
        switch sourceKind {
        case .folder:
            return AppLocalization.string("Look at My Photos")
        case .applePhotos:
            return AppLocalization.string("Choose Photos to Copy")
        }
    }

    var canContinue: Bool {
        step == .destination && !destinationPath.isEmpty
    }

    /// Where the folder picker opens for each place. `home` is the person's real home folder.
    static func startingDirectory(for place: GuidedSourcePlace, home: URL) -> URL? {
        switch place {
        case .pictures:
            return home.appendingPathComponent("Pictures", isDirectory: true)
        case .desktop:
            return home.appendingPathComponent("Desktop", isDirectory: true)
        case .downloads:
            return home.appendingPathComponent("Downloads", isDirectory: true)
        case .externalDrive:
            return URL(fileURLWithPath: "/Volumes", isDirectory: true)
        case .other:
            return nil
        }
    }

    /// The estimate for a folder, once measuring has finished and only for a folder source.
    private var settledEstimate: FolderSizeEstimate? {
        guard sourceKind == .folder, !isMeasuring else { return nil }
        return estimate
    }

    private static func sizeText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Looks the template up first and fills both values in afterwards.
    private static func format(_ key: String, _ first: String, _ second: String) -> String {
        String(format: AppLocalization.string(key), first, second)
    }
}
