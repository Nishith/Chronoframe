#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

/// One selectable picture of how the new files would be arranged (C-25).
struct LayoutPictureCard: Equatable, Identifiable {
    var id: FolderStructure { structure }
    let structure: FolderStructure
    let title: String            // FolderLayoutPresentation.title(structure)
    let lines: [String]          // real folders, newest first, at most 6 lines, e.g. "2026/", "  10/  · 212", "  09/  · 148"
    let footer: String           // .yyyy "{years} folders"; .yyyyMM "{months} folders"; .yyyyMMDD "One folder for each day"
    let isSelected: Bool
}

/// Builds the folder pictures from `RunMetrics.newFilesByMonth`: new files that
/// land in each month folder, sidecars included. The histogram is not used
/// because its counts include exact copies, which go to the Duplicate folder.
enum LayoutPictureModel {
    static let offered: [FolderStructure] = [.yyyyMM, .yyyyMMDD, .yyyy]

    private static let maxLines = 6

    static func cards(newFilesByMonth: [String: Int], selected: FolderStructure) -> [LayoutPictureCard] {
        let months = datedMonths(newFilesByMonth)
        guard !months.isEmpty else { return [] }

        return offered.map { structure in
            LayoutPictureCard(
                structure: structure,
                title: FolderLayoutPresentation.title(structure),
                lines: lines(for: structure, months: months),
                footer: footer(for: structure, months: months),
                isSelected: structure == selected
            )
        }
    }

    // MARK: - Private

    private struct Month {
        let year: String
        let month: String
        let count: Int
    }

    /// Dated months, newest first. Undated keys ("Unknown") and empty months are left out.
    private static func datedMonths(_ newFilesByMonth: [String: Int]) -> [Month] {
        newFilesByMonth.compactMap { key, count -> Month? in
            let parts = key.split(separator: "-", omittingEmptySubsequences: false)
            guard count > 0,
                  parts.count == 2,
                  parts[0].count == 4, parts[0].allSatisfy(\.isNumber),
                  parts[1].count == 2, let monthNumber = Int(parts[1]), (1...12).contains(monthNumber)
            else { return nil }
            return Month(year: String(parts[0]), month: String(parts[1]), count: count)
        }
        .sorted { ($0.year, $0.month) > ($1.year, $1.month) }
    }

    private static func lines(for structure: FolderStructure, months: [Month]) -> [String] {
        var result: [String] = []
        switch structure {
        case .yyyy:
            var yearTotals: [(year: String, count: Int)] = []
            for month in months {
                if let last = yearTotals.last, last.year == month.year {
                    yearTotals[yearTotals.count - 1].count += month.count
                } else {
                    yearTotals.append((month.year, month.count))
                }
            }
            result = yearTotals.map { "\($0.year)/  · \($0.count.formatted())" }
        case .yyyyMM, .yyyyMMDD:
            var currentYear: String?
            var addedDayLine = false
            for month in months {
                if month.year != currentYear {
                    result.append("\(month.year)/")
                    currentYear = month.year
                }
                result.append("  \(month.month)/  · \(month.count.formatted())")
                // One third-level line under the newest month is enough to show the shape.
                if structure == .yyyyMMDD, !addedDayLine {
                    result.append("    " + AppLocalization.string("one folder per day"))
                    addedDayLine = true
                }
            }
        case .yyyyMonEvent, .flat:
            break
        }
        return Array(result.prefix(maxLines))
    }

    private static func footer(for structure: FolderStructure, months: [Month]) -> String {
        switch structure {
        case .yyyyMMDD:
            return AppLocalization.string("One folder for each day")
        case .yyyyMM:
            return folderCount(months.count)
        case .yyyy:
            return folderCount(Set(months.map(\.year)).count)
        case .yyyyMonEvent, .flat:
            return ""
        }
    }

    private static func folderCount(_ count: Int) -> String {
        count == 1
            ? AppLocalization.string("1 folder")
            : AppLocalization.format("%@ folders", count.formatted())
    }
}
