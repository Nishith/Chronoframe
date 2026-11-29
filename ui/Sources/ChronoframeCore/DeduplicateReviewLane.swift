import Foundation

/// Which review lane a duplicate group belongs to. Pure and read-only: it
/// classifies a cluster against an immutable scan snapshot and never changes
/// what `DeduplicationPlanner` would delete.
public enum DeduplicateReviewLane: String, Sendable, CaseIterable {
    /// Every member is the same file, byte for byte.
    case identical
    /// Auto-eligible, but the files differ.
    case nearlyIdentical
    /// Not auto-eligible.
    case lookAtEach

    public static func lane(for cluster: DuplicateCluster, snapshot: DeduplicateScanSnapshot) -> DeduplicateReviewLane {
        guard DeduplicationPlanner.isAutomaticCommitEligible(cluster) else {
            return .lookAtEach
        }
        guard cluster.kind == .exactDuplicate else {
            return .nearlyIdentical
        }
        // Fail closed: an exact group counts as identical only when the scan
        // recorded an identity for every member and all of them match.
        guard cluster.members.count >= 2 else {
            return .lookAtEach
        }
        var firstIdentity: FileIdentity?
        for member in cluster.members {
            guard let identity = snapshot.identitiesByPath[member.path] else {
                return .lookAtEach
            }
            if let firstIdentity, firstIdentity != identity {
                return .lookAtEach
            }
            firstIdentity = identity
        }
        return .identical
    }
}
