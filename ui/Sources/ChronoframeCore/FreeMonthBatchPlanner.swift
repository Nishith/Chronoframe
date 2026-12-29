import Foundation

// MARK: - The free whole month (FRX C-05, D-FRX-13)
//
// A month is only ever a *proposal*. Nothing here runs a copy: `select` names
// the transfers a free copy of a month would run, and the sheet then lists
// them and the copy runs on the confirmed paths and identities through
// `FreeTestBatchSelection`, as `FreeTestBatchPlanner.swift` requires. A month
// is never re-derived at run time.
//
// New photos and videos only, with their sidecars. Exact copies are written
// under `Duplicate/`, not in the month folders, and undated files have no month,
// so neither is ever part of a free month.

/// One month a person could copy for free.
public struct FreeMonthOption: Equatable, Sendable, Identifiable {
    public var id: String { key }
    /// `"yyyy-MM"`.
    public let key: String
    /// That month's new photos and videos plus their sidecars.
    public let fileCount: Int
    /// `fileCount <= remaining`.
    public let fits: Bool
}

public enum FreeMonthBatchPlanner {
    /// `"2026-10-14"` → `"2026-10"`. Nil for the unknown-date bucket or anything
    /// that is not `yyyy-MM-dd`.
    public static func monthKey(forDateBucket bucket: String) -> String? {
        let parts = bucket.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let month = Int(parts[1]), (1...12).contains(month),
              let day = Int(parts[2]), (1...31).contains(day)
        else { return nil }
        return "\(parts[0])-\(parts[1])"
    }

    /// Month key → new files that land in that month: owners with
    /// `isDuplicate == false` plus their companions. Exact copies and undated
    /// files are never counted.
    public static func newFilesByMonth(for result: DryRunPlanningResult) -> [String: Int] {
        var counts: [String: Int] = [:]
        for unit in newOwnerUnits(in: result) {
            counts[unit.monthKey, default: 0] += unit.size
        }
        return counts
    }

    /// Newest month first. Empty when `remaining <= 0`.
    public static func options(newFilesByMonth: [String: Int], remaining: Int) -> [FreeMonthOption] {
        guard remaining > 0 else { return [] }
        return newFilesByMonth
            .filter { $0.value > 0 }
            .sorted { $0.key > $1.key }
            .map { FreeMonthOption(key: $0.key, fileCount: $0.value, fits: $0.value <= remaining) }
    }

    /// The newest option that fits; when none fits, the newest option (a
    /// partial month).
    public static func suggestedOption(_ options: [FreeMonthOption]) -> FreeMonthOption? {
        options.first(where: \.fits) ?? options.first
    }

    /// The transfers a free copy of `monthKey` would run, never more than
    /// `limit`.
    ///
    /// Owners are transfers with no entry in `result.companionOwners`,
    /// `isDuplicate == false` and a matching month key. An owner always travels
    /// with every companion that names it. The whole month when it is within
    /// `limit`; otherwise whole days in ascending order while the running total
    /// stays within `limit`; if the first day alone exceeds `limit`, owners of
    /// that day in order while they fit. A shared RAW sequence and its sidecars
    /// occupy one indivisible unit, even on a partial day (INV-37).
    public static func select(
        from result: DryRunPlanningResult,
        monthKey: String,
        limit: Int
    ) -> [PlannedTransfer] {
        guard limit > 0 else { return [] }

        let monthUnits = newOwnerUnits(in: result).filter { $0.monthKey == monthKey }
        let unitsByOwner = Dictionary(monthUnits.map { ($0.owner.sourcePath, $0) }, uniquingKeysWith: { first, _ in first })
        let units = FreeTestBatchPlanner.inBatchOrder(monthUnits.map(\.owner)).compactMap { unitsByOwner[$0.sourcePath] }
        let total = units.reduce(0) { $0 + $1.size }

        let chosen: [OwnerUnit]
        if total <= limit {
            chosen = units
        } else {
            var days: [(bucket: String, units: [OwnerUnit])] = []
            for unit in units {
                if days.last?.bucket == unit.owner.dateBucket {
                    days[days.count - 1].units.append(unit)
                } else {
                    days.append((unit.owner.dateBucket, [unit]))
                }
            }

            var taken: [OwnerUnit] = []
            var running = 0
            for day in days {
                let daySize = day.units.reduce(0) { $0 + $1.size }
                guard running + daySize <= limit else { break }
                taken.append(contentsOf: day.units)
                running += daySize
            }

            if taken.isEmpty, let firstDay = days.first {
                // Use the actual planned stems. The allocator has already separated
                // different days, extension collisions and unrelated names.
                var groups = Dictionary(grouping: firstDay.units) { $0.destinationStem }
                for unit in firstDay.units {
                    guard let group = groups.removeValue(forKey: unit.destinationStem) else { continue }
                    let size = group.reduce(0) { $0 + $1.size }
                    guard running + size <= limit else { break }
                    taken.append(contentsOf: group)
                    running += size
                }
            }
            chosen = taken
        }

        return FreeTestBatchPlanner.inBatchOrder(chosen.flatMap { [$0.owner] + $0.companions })
    }

    // MARK: - Owners and their companions

    private struct OwnerUnit {
        let owner: PlannedTransfer
        let companions: [PlannedTransfer]
        let monthKey: String
        var size: Int { 1 + companions.count }
        var destinationStem: String {
            URL(fileURLWithPath: owner.destinationPath).deletingPathExtension().path
        }
    }

    /// Every new, dated owner with the companions that name it.
    private static func newOwnerUnits(in result: DryRunPlanningResult) -> [OwnerUnit] {
        let transfers = result.copyPlan.transfers
        var companionsByOwner: [String: [PlannedTransfer]] = [:]
        for transfer in transfers {
            guard let owner = result.companionOwners[transfer.sourcePath] else { continue }
            companionsByOwner[owner, default: []].append(transfer)
        }

        return transfers.compactMap { transfer in
            guard result.companionOwners[transfer.sourcePath] == nil,
                  !transfer.isDuplicate,
                  let key = monthKey(forDateBucket: transfer.dateBucket)
            else { return nil }
            return OwnerUnit(
                owner: transfer,
                companions: companionsByOwner[transfer.sourcePath] ?? [],
                monthKey: key
            )
        }
    }
}
