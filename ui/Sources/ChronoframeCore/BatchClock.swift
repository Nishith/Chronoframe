import Foundation

// Batch camera-clock correction: the pure engine behind "Fix Camera Clock".
//
// Everything here is a function of its inputs. Nothing reads or writes a file
// except `BatchClockUnits.partners`, which opens source files read-only
// through the existing pair detector. The preview a customer approves and the
// plan the real planner then produces come from the same date and folder
// rules (`DateClassification.bucket`, `PlanningPathBuilder`), which is what
// keeps "what the sheet promised" equal to "where the file goes".

/// Where the planner will put files, as far as folders are concerned.
public struct BatchClockContext: Equatable, Sendable {
    public var sourceRoot: String
    /// The folders and files chosen together when `sourceRoot` is the staging
    /// folder that lists them; empty for a plain source folder.
    public var sourceFolders: [String] {
        didSet { chosenFolders = PlanningPathBuilder.chosenFolderSet(sourceFolders) }
    }
    /// `sourceFolders` as the path builder compares them, worked out once and
    /// not again for every row.
    private(set) var chosenFolders: Set<String>
    public var destinationRoot: String
    public var folderStructure: FolderStructure
    public var namingRules: PlannerNamingRules

    public init(
        sourceRoot: String,
        destinationRoot: String,
        folderStructure: FolderStructure,
        namingRules: PlannerNamingRules = .chronoframeDefault,
        sourceFolders: [String] = []
    ) {
        self.sourceRoot = sourceRoot
        self.sourceFolders = sourceFolders
        self.chosenFolders = PlanningPathBuilder.chosenFolderSet(sourceFolders)
        self.destinationRoot = destinationRoot
        self.folderStructure = folderStructure
        self.namingRules = namingRules
    }
}

public enum BatchClockCorrection: Equatable, Codable, Sendable {
    /// Move every selected capture time by this many seconds; negative is earlier.
    case shift(seconds: Int)
    /// Put every selected item on this calendar day, keeping its time of day.
    case assignDay(year: Int, month: Int, day: Int)

    /// Ten years either way.
    public static let maxShiftSeconds = 315_576_000

    public var isValid: Bool {
        switch self {
        case .shift(let seconds):
            return seconds >= -Self.maxShiftSeconds && seconds <= Self.maxShiftSeconds
        case .assignDay(let year, let month, let day):
            guard (1900...2100).contains(year), (1...12).contains(month), (1...31).contains(day) else {
                return false
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) else {
                return false
            }
            let components = calendar.dateComponents([.year, .month, .day], from: date)
            return components.year == year && components.month == month && components.day == day
        }
    }

    /// The ledger value: "shift" or "assignDay".
    public var kind: String {
        switch self {
        case .shift:
            return "shift"
        case .assignDay:
            return "assignDay"
        }
    }
}

public struct BatchClockChoice: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let itemCount: Int
}

public struct BatchClockSelection: Equatable, Sendable {
    /// Absolute source folders; an item matches when its folder is, or is inside, one.
    public var folders: Set<String>
    /// `BatchClockSelection.unknownCamera` selects items with no camera model.
    public var cameraModels: Set<String>
    /// "yyyy-MM-dd", inclusive, compared with the item's current date bucket.
    public var firstDay: String?
    public var lastDay: String?

    public static let unknownCamera = ""

    public init(
        folders: Set<String> = [],
        cameraModels: Set<String> = [],
        firstDay: String? = nil,
        lastDay: String? = nil
    ) {
        self.folders = folders
        self.cameraModels = cameraModels
        self.firstDay = firstDay
        self.lastDay = lastDay
    }

    /// An empty selection means every item in the preview.
    public var isEmpty: Bool {
        folders.isEmpty && cameraModels.isEmpty && firstDay == nil && lastDay == nil
    }
}

public enum BatchClockSkipReason: String, Equatable, Sendable {
    case alreadyInLibrary
    case unreadable
    case noDate
    case outOfRange
    /// An identical copy of this file cannot take the correction, so the whole group is left as it is.
    case identicalCopyBlocks
    /// A RAW+JPEG or Live Photo partner of this file cannot take the correction, so the pair is left as it is.
    case partnerBlocks
}

public enum BatchClockRowOutcome: Equatable, Sendable {
    case changes
    case unchanged
    case skipped(BatchClockSkipReason)
}

public struct BatchClockPreviewRow: Equatable, Identifiable, Sendable {
    public var id: String { sourcePath }
    public let sourcePath: String
    public let fileName: String
    /// Source path of the selected item this one travels with; nil when selected directly.
    public let pairedWith: String?
    public let status: PreviewReviewStatus
    public let identity: FileIdentity?
    public let oldDate: Date?
    public let newDate: Date?
    /// The offset that applies to both dates.
    public let bucketTimeZoneOffsetSeconds: Int?
    /// "yyyy-MM-dd" or the unknown-date directory name.
    public let oldDayBucket: String?
    public let newDayBucket: String?
    /// Absolute destination folders.
    public let oldFolder: String?
    public let newFolder: String?
    public let outcome: BatchClockRowOutcome

    /// The offset a batch writes with this row's new date. Always explicit: a
    /// row without an offset buckets by the UTC day, and 0 says so, so the
    /// Review list shows a written date on the day it is filed under rather
    /// than in the viewer's zone.
    public var writtenBucketTimeZoneOffsetSeconds: Int {
        bucketTimeZoneOffsetSeconds ?? 0
    }

    public var movesToAnotherFolder: Bool {
        guard outcome == .changes, let oldFolder, let newFolder else { return false }
        return oldFolder != newFolder
    }
}

extension BatchClockPreviewRow {
    /// The row as the sheet lists it when an identical copy cannot take the
    /// correction: nothing new is promised, the current date and folder stay.
    fileprivate func blocked(by reason: BatchClockSkipReason) -> BatchClockPreviewRow {
        BatchClockPreviewRow(
            sourcePath: sourcePath,
            fileName: fileName,
            pairedWith: pairedWith,
            status: status,
            identity: identity,
            oldDate: oldDate,
            newDate: nil,
            bucketTimeZoneOffsetSeconds: bucketTimeZoneOffsetSeconds,
            oldDayBucket: oldDayBucket,
            newDayBucket: nil,
            oldFolder: oldFolder,
            newFolder: nil,
            outcome: .skipped(reason)
        )
    }
}

public struct BatchClockPreview: Equatable, Sendable {
    /// Every selected item and every partner, skipped ones included, in source-path order.
    public let rows: [BatchClockPreviewRow]
    /// One per row whose outcome is `.changes`, in the same order.
    public let entries: [ReviewOverrideBatchEntry]

    /// Rows chosen directly by the selection.
    public var selectedCount: Int { rows.reduce(0) { $0 + ($1.pairedWith == nil ? 1 : 0) } }
    /// Rows that joined because they belong with a selected row.
    public var partnerCount: Int { rows.reduce(0) { $0 + ($1.pairedWith == nil ? 0 : 1) } }
    public var changeCount: Int { entries.count }
    public var movingCount: Int { rows.reduce(0) { $0 + ($1.movesToAnotherFolder ? 1 : 0) } }
    public var skippedCount: Int {
        rows.reduce(0) { count, row in
            if case .skipped = row.outcome { return count + 1 }
            return count
        }
    }

    public func skippedCount(_ reason: BatchClockSkipReason) -> Int {
        rows.reduce(0) { $0 + ($1.outcome == .skipped(reason) ? 1 : 0) }
    }
}

public enum BatchClockPlanner {
    /// Every directory that holds items or is an ancestor of one, below the
    /// source root, with the number of items beneath it, sorted by path. With
    /// `chosenFolders` (a staged source, whose items lie outside the source
    /// root) each chosen folder is listed under its name, with its subfolders.
    public static func choices(
        forFoldersIn items: [PreviewReviewItem],
        sourceRoot: String,
        chosenFolders: [String] = []
    ) -> [BatchClockChoice] {
        let chosen = chosenFolders.map(trimmingTrailingSlashes).filter { !$0.isEmpty }
        let listsChosen = !chosen.isEmpty
        // Outermost first, so a chosen folder inside another is titled under it.
        let roots = (listsChosen ? chosen : [trimmingTrailingSlashes(sourceRoot)].filter { !$0.isEmpty })
            .sorted { $0.count < $1.count }
        let labels = listsChosen ? folderLabels(chosen) : [:]

        var counts: [String: Int] = [:]
        var titles: [String: String] = [:]
        for item in items {
            var folder = parentDirectory(of: item.sourcePath)
            while !folder.isEmpty, let root = roots.first(where: {
                folder.hasPrefix($0 + "/") || (listsChosen && folder == $0)
            }) {
                counts[folder, default: 0] += 1
                let below = String(folder.dropFirst(root.count))
                titles[folder] = labels[root].map { $0 + below } ?? String(below.dropFirst())
                folder = parentDirectory(of: folder)
            }
        }
        return counts.keys.sorted().map { folder in
            BatchClockChoice(id: folder, title: titles[folder] ?? folder, itemCount: counts[folder] ?? 0)
        }
    }

    /// Each folder's name, with as many parent names as it takes to tell it
    /// apart from the other folders.
    private static func folderLabels(_ folders: [String]) -> [String: String] {
        let components = Set(folders).map { ($0, $0.split(separator: "/")) }
        var labels: [String: String] = [:]
        for (folder, parts) in components {
            var length = 1
            while length < parts.count,
                  components.contains(where: { $0.0 != folder && $0.1.suffix(length) == parts.suffix(length) }) {
                length += 1
            }
            labels[folder] = parts.suffix(length).joined(separator: "/")
        }
        return labels
    }

    /// Camera models by item count (largest first, then by name), with
    /// "Unknown camera" last.
    public static func choices(forCamerasIn items: [PreviewReviewItem]) -> [BatchClockChoice] {
        var counts: [String: Int] = [:]
        for item in items {
            counts[cameraKey(of: item), default: 0] += 1
        }
        let known = counts
            .filter { $0.key != BatchClockSelection.unknownCamera }
            .sorted { lhs, rhs in
                lhs.value != rhs.value ? lhs.value > rhs.value : lhs.key < rhs.key
            }
            .map { BatchClockChoice(id: $0.key, title: $0.key, itemCount: $0.value) }
        guard let unknown = counts[BatchClockSelection.unknownCamera] else {
            return known
        }
        return known + [
            BatchClockChoice(id: BatchClockSelection.unknownCamera, title: "", itemCount: unknown),
        ]
    }

    /// What the correction would do to each selected item and each partner.
    /// Pure and deterministic: the same inputs give the same preview whatever
    /// the order of `items`.
    public static func preview(
        items: [PreviewReviewItem],
        selection: BatchClockSelection,
        correction: BatchClockCorrection,
        partners: [String: [String]],
        context: BatchClockContext
    ) -> BatchClockPreview {
        var itemsByPath: [String: PreviewReviewItem] = [:]
        for item in items where itemsByPath[item.sourcePath] == nil {
            itemsByPath[item.sourcePath] = item
        }
        let orderedPaths = itemsByPath.keys.sorted()

        // Rule 2: the selection.
        let folders = Set(selection.folders.map(trimmingTrailingSlashes))
        let selectedPaths = orderedPaths.filter { path in
            guard let item = itemsByPath[path] else { return false }
            return matches(item, selection: selection, folders: folders, namingRules: context.namingRules)
        }

        // Rule 3: partners of eligible selected items join the batch. So do the
        // exact twins (other preview items with the same identity) of every row
        // that will be written, the selected items and their partners: the
        // planner gives a lone override to every identical file, so a twin left
        // out of the preview would still move (rule 3a). A twin's own partners
        // and their twins join as well, until nothing new joins (rule 3b).
        var pathsByIdentity: [String: [String]] = [:]
        for path in orderedPaths {
            if let identity = itemsByPath[path]?.identityRawValue {
                pathsByIdentity[identity, default: []].append(path)
            }
        }
        let selectedSet = Set(selectedPaths)
        var pairedWith: [String: String] = [:]
        func join(_ path: String, to owner: String) {
            if itemsByPath[path] != nil, !selectedSet.contains(path), pairedWith[path] == nil {
                pairedWith[path] = owner
            }
        }
        func twins(of path: String) -> [String] {
            itemsByPath[path]?.identityRawValue.flatMap { pathsByIdentity[$0] } ?? []
        }
        func isEligible(_ path: String) -> Bool {
            guard let item = itemsByPath[path], case .eligible = eligibility(of: item) else { return false }
            return true
        }
        // Joined items are followed too, to a fixpoint: a twin's own RAW or Live
        // Photo partner joins (and so do that partner's twins), so a pair is
        // never split across day folders by a twin that moves alone.
        var queue = selectedPaths.filter(isEligible)
        var queued = Set(queue)
        func follow(_ path: String, from owner: String) {
            join(path, to: owner)
            if isEligible(path), queued.insert(path).inserted { queue.append(path) }
        }
        var head = 0
        while head < queue.count {
            let path = queue[head]
            head += 1
            for partner in partners[path] ?? [] where itemsByPath[partner] != nil {
                follow(partner, from: path)
            }
            for twin in twins(of: path) { follow(twin, from: path) }
        }

        let rowPaths = (selectedPaths + pairedWith.keys).sorted()
        var rows: [BatchClockPreviewRow] = []
        rows.reserveCapacity(rowPaths.count)
        for path in rowPaths {
            guard let item = itemsByPath[path] else { continue }
            rows.append(makeRow(for: item, pairedWith: pairedWith[path], correction: correction, context: context))
        }

        // Rule 3a: the planner would give the members of an identity group that
        // are not written the date of the one that is, so a group that cannot
        // change as a whole is left as it is.
        // Rule 3b: a RAW+JPEG or Live Photo pair moves together, so a member
        // whose partner is listed but skipped does not change either.
        // Each pass only turns `.changes` rows into skipped ones, so it ends.
        var indicesByIdentity: [FileIdentity: [Int]] = [:]
        var indexByPath: [String: Int] = [:]
        for (index, row) in rows.enumerated() {
            indexByPath[row.sourcePath] = index
            if let identity = row.identity {
                indicesByIdentity[identity, default: []].append(index)
            }
        }
        var partnerIndices: [Int: Set<Int>] = [:]
        for (path, others) in partners {
            guard let index = indexByPath[path] else { continue }
            for other in others {
                guard let otherIndex = indexByPath[other], otherIndex != index else { continue }
                partnerIndices[index, default: []].insert(otherIndex)
                partnerIndices[otherIndex, default: []].insert(index)
            }
        }
        var blockedSomething = true
        while blockedSomething {
            blockedSomething = false
            for indices in indicesByIdentity.values {
                let changing = indices.filter { rows[$0].outcome == .changes }.count
                if changing > 0, changing < indices.count {
                    for index in indices where rows[index].outcome != .skipped(.identicalCopyBlocks) {
                        rows[index] = rows[index].blocked(by: .identicalCopyBlocks)
                        blockedSomething = true
                    }
                }
            }
            for (index, others) in partnerIndices where rows[index].outcome == .changes {
                let partnerSkipped = others.contains { other in
                    if case .skipped = rows[other].outcome { return true }
                    return false
                }
                if partnerSkipped {
                    rows[index] = rows[index].blocked(by: .partnerBlocks)
                    blockedSomething = true
                }
            }
        }

        var entries: [ReviewOverrideBatchEntry] = []
        for row in rows where row.outcome == .changes {
            if let identity = row.identity, let newDate = row.newDate {
                entries.append(
                    ReviewOverrideBatchEntry(
                        identity: identity,
                        sourcePath: row.sourcePath,
                        captureDate: newDate,
                        bucketTimeZoneOffsetSeconds: row.writtenBucketTimeZoneOffsetSeconds
                    )
                )
            }
        }
        return BatchClockPreview(rows: rows, entries: entries)
    }

    /// The folder the planner puts a file in for this date: the parent of
    /// `PlanningPathBuilder.buildDestinationPath` with sequence 1. The sequence
    /// number only changes the file name, never the folder.
    public static func destinationFolder(
        sourcePath: String,
        date: Date?,
        bucketTimeZoneOffsetSeconds: Int?,
        isExactCopy: Bool,
        eventName: String?,
        context: BatchClockContext
    ) -> String {
        let rules = context.namingRules
        let bucket = DateClassification.bucket(
            for: date,
            timeZoneOffsetSeconds: bucketTimeZoneOffsetSeconds,
            namingRules: rules
        )
        let path = PlanningPathBuilder.buildDestinationPath(
            for: sourcePath,
            destinationRoot: context.destinationRoot,
            dateBucket: bucket,
            sequence: 1,
            duplicateDirectoryName: isExactCopy ? rules.duplicateDirectoryName : nil,
            namingRules: rules,
            folderStructure: context.folderStructure,
            sourceRoot: context.sourceRoot,
            chosenFolders: context.chosenFolders,
            eventNameOverride: eventName
        )
        return URL(fileURLWithPath: path).deletingLastPathComponent().path
    }

    // MARK: - Rows

    private enum Eligibility {
        case eligible(FileIdentity)
        case skipped(BatchClockSkipReason)
    }

    /// Rule 1.
    private static func eligibility(of item: PreviewReviewItem) -> Eligibility {
        switch item.status {
        case .alreadyInDestination:
            return .skipped(.alreadyInLibrary)
        case .hashError:
            return .skipped(.unreadable)
        case .ready, .duplicate:
            guard let raw = item.identityRawValue, let identity = FileIdentity(rawValue: raw) else {
                return .skipped(.unreadable)
            }
            return .eligible(identity)
        }
    }

    private static func makeRow(
        for item: PreviewReviewItem,
        pairedWith: String?,
        correction: BatchClockCorrection,
        context: BatchClockContext
    ) -> BatchClockPreviewRow {
        let offset = item.bucketTimeZoneOffsetSeconds
        let oldDate = item.resolvedDate
        let rules = context.namingRules
        let oldDayBucket = DateClassification.bucket(for: oldDate, timeZoneOffsetSeconds: offset, namingRules: rules)
        let fileName = URL(fileURLWithPath: item.sourcePath).lastPathComponent
        let parsedIdentity = item.identityRawValue.flatMap(FileIdentity.init(rawValue:))

        func row(
            identity: FileIdentity?,
            newDate: Date?,
            oldFolder: String?,
            newFolder: String?,
            outcome: BatchClockRowOutcome
        ) -> BatchClockPreviewRow {
            BatchClockPreviewRow(
                sourcePath: item.sourcePath,
                fileName: fileName,
                pairedWith: pairedWith,
                status: item.status,
                identity: identity,
                oldDate: oldDate,
                newDate: newDate,
                bucketTimeZoneOffsetSeconds: offset,
                oldDayBucket: oldDayBucket,
                newDayBucket: newDate.map {
                    DateClassification.bucket(for: $0, timeZoneOffsetSeconds: offset, namingRules: rules)
                },
                oldFolder: oldFolder,
                newFolder: newFolder,
                outcome: outcome
            )
        }

        let identity: FileIdentity
        switch eligibility(of: item) {
        case .skipped(let reason):
            // The item already has its place, or could not be read: its folder is not claimed.
            return row(
                identity: reason == .unreadable ? nil : parsedIdentity,
                newDate: nil,
                oldFolder: nil,
                newFolder: nil,
                outcome: .skipped(reason)
            )
        case .eligible(let eligibleIdentity):
            identity = eligibleIdentity
        }

        let isExactCopy = item.status == .duplicate
        let oldFolder = destinationFolder(
            sourcePath: item.sourcePath,
            date: oldDate,
            bucketTimeZoneOffsetSeconds: offset,
            isExactCopy: isExactCopy,
            eventName: item.acceptedEventName,
            context: context
        )

        func skipped(_ reason: BatchClockSkipReason) -> BatchClockPreviewRow {
            row(identity: identity, newDate: nil, oldFolder: oldFolder, newFolder: nil, outcome: .skipped(reason))
        }

        // An invalid correction writes nothing: fail closed.
        guard correction.isValid else { return skipped(.outOfRange) }

        let newDate: Date?
        switch correction {
        case .shift(let seconds):
            guard let oldDate else { return skipped(.noDate) }
            newDate = oldDate.addingTimeInterval(TimeInterval(seconds))
        case .assignDay(let year, let month, let day):
            newDate = assignedDate(from: oldDate, offset: offset, year: year, month: month, day: day)
        }
        guard let newDate, isInValidRange(newDate, offset: offset) else { return skipped(.outOfRange) }

        let newFolder = destinationFolder(
            sourcePath: item.sourcePath,
            date: newDate,
            bucketTimeZoneOffsetSeconds: offset,
            isExactCopy: isExactCopy,
            eventName: item.acceptedEventName,
            context: context
        )
        return row(
            identity: identity,
            newDate: newDate,
            oldFolder: oldFolder,
            newFolder: newFolder,
            outcome: newDate == oldDate ? .unchanged : .changes
        )
    }

    /// Rule 4, "Set Date": the chosen calendar day in the item's own zone with
    /// the item's own time of day (12:00:00 when it has no date).
    private static func assignedDate(from oldDate: Date?, offset: Int?, year: Int, month: Int, day: Int) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: offset ?? 0) ?? .gmt
        guard let startOfDay = calendar.date(
            from: DateComponents(year: year, month: month, day: day, hour: 0, minute: 0, second: 0)
        ) else {
            return nil
        }
        let timeOfDay: TimeInterval
        if let oldDate {
            timeOfDay = oldDate.timeIntervalSince(calendar.startOfDay(for: oldDate))
        } else {
            timeOfDay = 12 * 3_600
        }
        return startOfDay.addingTimeInterval(timeOfDay)
    }

    /// A result must fall in 1900...2100 in the item's own zone, and must not
    /// be a date the planner files under the unknown-date folder.
    private static func isInValidRange(_ date: Date, offset: Int?) -> Bool {
        guard !DateClassification.isUnknown(date) else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: offset ?? 0) ?? .gmt
        return (1900...2100).contains(calendar.component(.year, from: date))
    }

    // MARK: - Selection

    private static func matches(
        _ item: PreviewReviewItem,
        selection: BatchClockSelection,
        folders: Set<String>,
        namingRules: PlannerNamingRules
    ) -> Bool {
        if !folders.isEmpty, !isInside(item.sourcePath, anyOf: folders) {
            return false
        }
        if !selection.cameraModels.isEmpty, !selection.cameraModels.contains(cameraKey(of: item)) {
            return false
        }
        if selection.firstDay != nil || selection.lastDay != nil {
            guard let date = item.resolvedDate else { return false }
            let day = DateClassification.bucket(
                for: date,
                timeZoneOffsetSeconds: item.bucketTimeZoneOffsetSeconds,
                namingRules: namingRules
            )
            guard day != namingRules.unknownDateDirectoryName else { return false }
            if let firstDay = selection.firstDay, day < firstDay { return false }
            if let lastDay = selection.lastDay, day > lastDay { return false }
        }
        return true
    }

    private static func cameraKey(of item: PreviewReviewItem) -> String {
        guard let model = item.cameraModel, !model.isEmpty else { return BatchClockSelection.unknownCamera }
        return model
    }

    /// `true` when the item's folder is, or is inside, one of `folders` (on a `/` boundary).
    private static func isInside(_ sourcePath: String, anyOf folders: Set<String>) -> Bool {
        if folders.contains("") { return true }
        var folder = parentDirectory(of: sourcePath)
        while !folder.isEmpty {
            if folders.contains(folder) { return true }
            folder = parentDirectory(of: folder)
        }
        return false
    }

    private static func parentDirectory(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    private static func trimmingTrailingSlashes(_ path: String) -> String {
        var trimmed = Substring(path)
        while trimmed.hasSuffix("/") {
            trimmed = trimmed.dropLast()
        }
        return String(trimmed)
    }
}

public enum BatchClockUnits {
    /// path → paths that travel with it (RAW+JPEG by base name in one folder;
    /// Live Photo HEIC+MOV by content identifier), both directions. Opens
    /// source files read-only and never looks outside the folders of the given
    /// paths.
    public static func partners(
        for sourcePaths: [String],
        includeLivePhotos: Bool = true,
        movieMetadataLoader: any LivePhotoMetadataLoading = BoundedLivePhotoMetadataLoader()
    ) async -> [String: [String]] {
        let detection = await DeduplicatePairDetector.detectPairResult(
            in: sourcePaths,
            includeLivePhotos: includeLivePhotos,
            movieMetadataLoader: movieMetadataLoader
        )
        var result: [String: [String]] = [:]
        for (path, pair) in detection.pairs {
            let partner = pair.primaryPath == path ? pair.secondaryPath : pair.primaryPath
            result[path, default: []].append(partner)
        }
        return result
    }
}
