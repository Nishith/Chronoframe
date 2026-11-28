import Foundation

/// INV-31: an edited variant keeps its link to its original through Organize.
///
/// Organize names every file by date and sequence, which would drop the
/// `-edited` stem that Deduplicate uses to recognise an edited variant. After
/// owner planning, a variant (`<stem>-edited.<ext>`) whose original
/// (`<stem>.<anyExt>`, same source folder) is planned in this run, or is
/// already in the destination, is moved to sit beside that original as
/// `<original destination stem>-edited.<ext>`.
///
/// Fails closed: when the linked name is already planned for another file or
/// exists on disk, the variant keeps the destination it was planned with. The
/// variant's own sequence number is left unused, so a day can show a gap.
public enum EditedVariantDestinations {
    /// - Parameters:
    ///   - transfers: the final owner plan (before companions).
    ///   - existingDestinationsBySource: source path to its existing
    ///     destination path, for sources skipped as already present.
    ///   - fileExists: lstat-style existence check for a destination path.
    public static func relink(
        _ transfers: [PlannedTransfer],
        existingDestinationsBySource: [String: String] = [:],
        fileExists: (String) -> Bool
    ) -> [PlannedTransfer] {
        struct Owner {
            var sourcePath: String
            var destinationPath: String
            var dateBucket: String?
            var isDuplicate: Bool
        }

        var ownersByKey: [String: [Owner]] = [:]
        for transfer in transfers {
            ownersByKey[DeduplicatePairDetector.editedVariantOriginalKey(forOriginalPath: transfer.sourcePath), default: []]
                .append(Owner(
                    sourcePath: transfer.sourcePath,
                    destinationPath: transfer.destinationPath,
                    dateBucket: transfer.dateBucket,
                    isDuplicate: transfer.isDuplicate
                ))
        }
        for (source, destination) in existingDestinationsBySource {
            ownersByKey[DeduplicatePairDetector.editedVariantOriginalKey(forOriginalPath: source), default: []]
                .append(Owner(sourcePath: source, destinationPath: destination, dateBucket: nil, isDuplicate: false))
        }

        // Candidate new destinations, by index into `transfers`.
        var candidates: [Int: (destination: String, owner: Owner)] = [:]
        for (index, transfer) in transfers.enumerated() {
            guard let key = DeduplicatePairDetector.editedVariantOriginalKey(forVariantPath: transfer.sourcePath),
                  let owner = ownersByKey[key]?
                      .filter({ $0.sourcePath != transfer.sourcePath })
                      .min(by: { $0.sourcePath < $1.sourcePath })
            else { continue }
            let ownerDestination = URL(fileURLWithPath: owner.destinationPath)
            let variantExtension = URL(fileURLWithPath: transfer.sourcePath).pathExtension
            let name = ownerDestination.deletingPathExtension().lastPathComponent + "-edited"
                + (variantExtension.isEmpty ? "" : ".\(variantExtension)")
            candidates[index] = (
                ownerDestination.deletingLastPathComponent().appendingPathComponent(name).path,
                owner
            )
        }
        guard !candidates.isEmpty else { return transfers }

        // A variant whose owner is itself being relinked keeps its plan, so a
        // chain never points at a name that moved.
        let relinkedSources = Set(candidates.keys.map { transfers[$0].sourcePath })
        candidates = candidates.filter { !relinkedSources.contains($0.value.owner.sourcePath) }

        var destinationCounts: [String: Int] = [:]
        for (index, transfer) in transfers.enumerated() {
            let destination = candidates[index]?.destination ?? transfer.destinationPath
            destinationCounts[destination.lowercased(), default: 0] += 1
        }

        var result = transfers
        for (index, candidate) in candidates {
            guard destinationCounts[candidate.destination.lowercased(), default: 0] == 1,
                  !fileExists(candidate.destination)
            else { continue }
            result[index].destinationPath = candidate.destination
            if let bucket = candidate.owner.dateBucket {
                result[index].dateBucket = bucket
                result[index].isDuplicate = candidate.owner.isDuplicate
            }
        }
        return result
    }
}
