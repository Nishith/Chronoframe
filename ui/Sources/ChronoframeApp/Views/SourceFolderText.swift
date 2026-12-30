#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import Foundation

/// How a source is written on screen. Several folders (or loose files), and a
/// Photos import, are staged into one internal folder, whose path means nothing
/// to the person who chose them and must never be shown
/// (chronoframe-planning#86, #170).
enum SourceFolderText {
    /// The longest list that is named; a longer one is counted.
    private static let maximumNamedFolders = 3

    /// The folder under Application Support that a Photos import is prepared in.
    static let photosStagingFolderName = "photos_import_staging"

    static func isStaged(_ sourcePath: String) -> Bool {
        DroppedItemStager.isStagingPath(sourcePath) || isPhotosImport(sourcePath)
    }

    /// Matched by the folder's name: debug builds and tests keep it elsewhere.
    private static func isPhotosImport(_ sourcePath: String) -> Bool {
        URL(fileURLWithPath: sourcePath).pathComponents.contains(photosStagingFolderName)
    }

    static func text(sourcePath: String, folders: [String]) -> String {
        guard isStaged(sourcePath) else { return sourcePath }
        if isPhotosImport(sourcePath) { return AppLocalization.string("Apple Photos") }
        switch folders.count {
        case 0:
            return AppLocalization.string("Folders added")
        case 1:
            return folders[0]
        default:
            let names = folders.map { URL(fileURLWithPath: $0).lastPathComponent }
            // Two folders called "DCIM" can't be told apart by name.
            guard names.count <= maximumNamedFolders, Set(names).count == names.count else {
                return SourceItemList.summaryLabel(count: folders.count)
            }
            return names.joined(separator: ", ")
        }
    }
}
