#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation
import Combine

/// A saved source folder a run can't use right now: it can't be reached, it
/// overlaps the destination, or a listed folder would skip it. It stays listed,
/// and nothing is previewed or copied until it can join the list or is removed.
public struct UnreachableSourceFolder: Identifiable, Equatable, Sendable {
    public let path: String
    public let isInTrash: Bool
    public let overlapsDestination: Bool
    /// The listed folder this one is inside, where reading that folder never
    /// looks (a hidden folder or a package).
    public let unreadInside: String?

    public init(path: String, isInTrash: Bool = false, overlapsDestination: Bool = false, unreadInside: String? = nil) {
        self.path = path
        self.isInTrash = isInTrash
        self.overlapsDestination = overlapsDestination
        self.unreadInside = unreadInside
    }

    public var id: String { path }

    public var name: String {
        let name = URL(fileURLWithPath: path).lastPathComponent
        return name.isEmpty ? path : name
    }
}

@MainActor
public final class SetupStore: ObservableObject {
    @Published public var sourcePath: String
    @Published public var destinationPath: String
    @Published public var sourceURL: URL?
    @Published public var selectedProfileName: String
    @Published public var newProfileName: String
    @Published public var profiles: [Profile]

    /// Set when the user populated the source by dragging files/folders
    /// instead of picking a directory. Used to show a friendly label in
    /// the UI and to suppress the transferred-sources history record
    /// (staging paths are ephemeral).
    @Published public var droppedSourceLabel: String?
    @Published public var droppedSourceItemCount: Int

    /// The folders the user has listed to organize. Independent of the selected
    /// profile, which stays single-folder (D-CLP-21).
    @Published public private(set) var sourceItems: [URL] = []
    /// Those of `sourceItems` that are loose files rather than folders, so
    /// Setup never has to ask the disk while it draws.
    @Published public private(set) var looseFileItems: Set<URL> = []
    /// True while a preview or copy waits to hear whether the folders are there.
    @Published public private(set) var isCheckingSourceFolders = false

    /// Saved folders of that list that can't be reached, kept apart from
    /// `sourceItems`, which holds only what a run would read.
    @Published public private(set) var unreachableSources: [UnreachableSourceFolder] = []

    public init(
        sourcePath: String = "",
        destinationPath: String = "",
        sourceURL: URL? = nil,
        selectedProfileName: String = "",
        newProfileName: String = "",
        profiles: [Profile] = [],
        droppedSourceLabel: String? = nil,
        droppedSourceItemCount: Int = 0
    ) {
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
        self.sourceURL = sourceURL
        self.selectedProfileName = selectedProfileName
        self.newProfileName = newProfileName
        self.profiles = profiles
        self.droppedSourceLabel = droppedSourceLabel
        self.droppedSourceItemCount = droppedSourceItemCount
    }

    public func setSourceItems(_ items: [URL], looseFiles: Set<URL> = []) {
        looseFileItems = looseFiles
        sourceItems = items
    }

    public func setCheckingSourceFolders(_ isChecking: Bool) {
        isCheckingSourceFolders = isChecking
    }

    public func setUnreachableSources(_ folders: [UnreachableSourceFolder]) {
        guard folders != unreachableSources else { return }
        unreachableSources = folders
    }

    /// The folders that stop a preview or copy. A selected profile reads its own
    /// folder, so the hidden list stops nothing while one is active.
    public var blockingUnreachableSources: [UnreachableSourceFolder] {
        usingProfile ? [] : unreachableSources
    }

    public var usingDroppedSource: Bool {
        droppedSourceLabel != nil
    }

    /// Clears the "source is from drag-and-drop" metadata. Call whenever
    /// the source is replaced via a manual picker, profile, or reset.
    public func clearDroppedSource() {
        droppedSourceLabel = nil
        droppedSourceItemCount = 0
    }

    public var usingProfile: Bool {
        !selectedProfileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var activeProfile: Profile? {
        profiles.first { $0.name == selectedProfileName }
    }

    public func updateProfiles(_ profiles: [Profile]) {
        self.profiles = profiles.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if usingProfile, activeProfile == nil {
            selectedProfileName = ""
        }
    }

    public func selectProfile(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        selectedProfileName = trimmed

        guard let profile = profiles.first(where: { $0.name == trimmed }) else { return }
        sourcePath = profile.sourcePath
        destinationPath = profile.destinationPath
        sourceURL = profile.sourcePath.isEmpty ? nil : URL(fileURLWithPath: profile.sourcePath)
        clearDroppedSource()
    }

    public func clearProfileSelection() {
        selectedProfileName = ""
    }

    public func makeConfiguration(preferences: PreferencesStore, mode: RunMode) -> RunConfiguration {
        RunConfiguration(
            mode: mode,
            sourcePath: sourcePath.trimmingCharacters(in: .whitespacesAndNewlines),
            destinationPath: destinationPath.trimmingCharacters(in: .whitespacesAndNewlines),
            profileName: usingProfile ? selectedProfileName : nil,
            verifyCopies: preferences.verifyCopies,
            parallelTransferEnabled: preferences.parallelTransferEnabled,
            workerCount: max(1, preferences.workerCount),
            folderStructure: preferences.folderStructure,
            eventSuggestionMode: preferences.smartEventSuggestionsEnabled ? .suggest : .off
        )
    }
}
