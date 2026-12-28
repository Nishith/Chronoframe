import ChronoframeCore
import Foundation

extension OrganizerDatabase {
    /// Reads one override through `loadReviewOverrides`, the reader the app uses.
    func loadReviewOverride(identity: FileIdentity, sourcePath: String) throws -> ReviewOverride? {
        try loadReviewOverrides().first { $0.identity == identity && $0.sourcePath == sourcePath }
    }
}
