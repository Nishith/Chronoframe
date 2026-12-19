import Foundation

public struct PlanningFileCandidate: Equatable, Codable, Sendable {
    public var sourcePath: String
    public var identity: FileIdentity?
    public var capturedAt: Date?
    /// EXIF UTC offset (seconds) when `capturedAt` came from an offset-bearing
    /// timestamp, so the file buckets by its local day. `nil` (the default)
    /// preserves the historical UTC-day bucketing. See `ResolvedMediaDate`.
    public var capturedAtBucketOffsetSeconds: Int?
    public var eventNameOverride: String?

    public init(
        sourcePath: String,
        identity: FileIdentity?,
        capturedAt: Date?,
        capturedAtBucketOffsetSeconds: Int? = nil,
        eventNameOverride: String? = nil
    ) {
        self.sourcePath = sourcePath
        self.identity = identity
        self.capturedAt = capturedAt
        self.capturedAtBucketOffsetSeconds = capturedAtBucketOffsetSeconds
        self.eventNameOverride = ReviewOverride.normalizedEventName(eventNameOverride)
    }
}

public struct CopyPlanCounts: Equatable, Codable, Sendable {
    public var alreadyInDestinationCount: Int
    public var newCount: Int
    public var duplicateCount: Int
    public var hashErrorCount: Int

    public init(
        alreadyInDestinationCount: Int = 0,
        newCount: Int = 0,
        duplicateCount: Int = 0,
        hashErrorCount: Int = 0
    ) {
        self.alreadyInDestinationCount = alreadyInDestinationCount
        self.newCount = newCount
        self.duplicateCount = duplicateCount
        self.hashErrorCount = hashErrorCount
    }
}

public struct CopyPlanResult: Equatable, Codable, Sendable {
    public var transfers: [PlannedTransfer]
    public var counts: CopyPlanCounts
    public var warningMessages: [String]
    public var sequenceState: SequenceCounterState
    public var infoMessages: [String]
    public var dateHistogram: [DateHistogramBucket]
    public var unresolvedCompanions: [UnresolvedCompanion]

    /// The unresolved companions the preview warns about. A sidecar left with
    /// its uncopied photo (`.ownerNotCopied`) is in the Copy Summary only.
    public var warnedCompanions: [UnresolvedCompanion] {
        unresolvedCompanions.filter { $0.reason != .ownerNotCopied }
    }

    public init(
        transfers: [PlannedTransfer],
        counts: CopyPlanCounts,
        warningMessages: [String],
        sequenceState: SequenceCounterState,
        infoMessages: [String] = [],
        dateHistogram: [DateHistogramBucket] = [],
        unresolvedCompanions: [UnresolvedCompanion] = []
    ) {
        self.transfers = transfers
        self.counts = counts
        self.warningMessages = warningMessages
        self.sequenceState = sequenceState
        self.infoMessages = infoMessages
        self.dateHistogram = dateHistogram
        self.unresolvedCompanions = unresolvedCompanions
    }

    private enum CodingKeys: String, CodingKey {
        case transfers, counts, warningMessages, sequenceState, infoMessages, dateHistogram, unresolvedCompanions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.transfers = try container.decode([PlannedTransfer].self, forKey: .transfers)
        self.counts = try container.decode(CopyPlanCounts.self, forKey: .counts)
        self.warningMessages = try container.decodeIfPresent([String].self, forKey: .warningMessages) ?? []
        self.sequenceState = try container.decode(SequenceCounterState.self, forKey: .sequenceState)
        self.infoMessages = try container.decodeIfPresent([String].self, forKey: .infoMessages) ?? []
        self.dateHistogram = try container.decodeIfPresent([DateHistogramBucket].self, forKey: .dateHistogram) ?? []
        self.unresolvedCompanions = try container.decodeIfPresent([UnresolvedCompanion].self, forKey: .unresolvedCompanions) ?? []
    }

    public var transferCount: Int {
        transfers.count
    }

    public var copyJobs: [CopyJobRecord] {
        transfers.map { transfer in
            CopyJobRecord(
                sourcePath: transfer.sourcePath,
                destinationPath: transfer.destinationPath,
                identity: transfer.identity,
                status: .pending
            )
        }
    }
}

public enum CopyPlanBuilder {
    public static func build(
        sourceFiles: [PlanningFileCandidate],
        destinationSnapshot: DestinationIndexSnapshot,
        destinationRoot: String,
        namingRules: PlannerNamingRules = .chronoframeDefault,
        folderStructure: FolderStructure = .yyyyMMDD,
        sourceRoot: String? = nil
    ) -> CopyPlanResult {
        var counts = CopyPlanCounts()
        var sourceSeen: [FileIdentity: PlanningFileCandidate] = [:]
        var newFilesByDate: [String: [(PlanningFileCandidate, FileIdentity)]] = [:]
        var duplicatesByDate: [String: [(PlanningFileCandidate, FileIdentity)]] = [:]

        for file in sourceFiles {
            guard let identity = file.identity else {
                counts.hashErrorCount += 1
                continue
            }

            let dateBucket = dateBucket(
                for: file.capturedAt,
                timeZoneOffsetSeconds: file.capturedAtBucketOffsetSeconds,
                namingRules: namingRules
            )

            if destinationSnapshot.pathsByIdentity[identity] != nil {
                counts.alreadyInDestinationCount += 1
                continue
            }

            if sourceSeen[identity] != nil {
                duplicatesByDate[dateBucket, default: []].append((file, identity))
                counts.duplicateCount += 1
                continue
            }

            sourceSeen[identity] = file
            newFilesByDate[dateBucket, default: []].append((file, identity))
            counts.newCount += 1
        }

        var primarySequences = destinationSnapshot.sequenceState.primaryByDate
        var duplicateSequences = destinationSnapshot.sequenceState.duplicatesByDate
        var overflowDates: [String] = []
        var infoMessages: [String] = []
        var plannedTransfers: [PlannedTransfer] = []
        // INV-37: RAW+JPEG partners share one number per day.
        var allocator = PairedSequenceAllocator()
        for (dateBucket, items) in newFilesByDate {
            for item in items {
                allocator.noteCandidate(sourcePath: item.0.sourcePath, dateBucket: dateBucket)
            }
        }

        for dateBucket in newFilesByDate.keys.sorted() {
            let groupedFiles = newFilesByDate[dateBucket] ?? []
            let existingMaxSequence = primarySequences[dateBucket] ?? 0
            // Sized by distinct numbers: RAW+JPEG partners share one (INV-37).
            let numberCount = allocator.distinctNumberCount(
                dateBucket: dateBucket,
                fileCount: groupedFiles.count
            ) { visit in
                for item in groupedFiles { visit(item.0.sourcePath) }
            }
            let startSequence = nextSequenceStart(after: existingMaxSequence, newItemCount: numberCount)
            let dayWidth = plannedSequenceWidth(
                existingMaxSequence: existingMaxSequence,
                newItemCount: numberCount,
                defaultWidth: namingRules.sequenceWidth
            )

            if shouldWarnAboutSequenceWidth(
                existingMaxSequence: existingMaxSequence,
                plannedWidth: dayWidth,
                defaultWidth: namingRules.sequenceWidth
            ) {
                overflowDates.append(dateBucket)
            } else if shouldEmitSequenceWidthInfo(
                existingMaxSequence: existingMaxSequence,
                plannedWidth: dayWidth,
                defaultWidth: namingRules.sequenceWidth
            ) {
                infoMessages.append(
                    sequenceWidthInfoMessage(
                        dateBucket: dateBucket,
                        count: numberCount,
                        width: dayWidth
                    )
                )
            }

            allocator.startDay(dateBucket: dateBucket, firstSequence: startSequence)
            for item in groupedFiles {
                let sequence = allocator.sequence(for: item.0.sourcePath)
                let destinationPath = buildDestinationPath(
                    for: item.0.sourcePath,
                    destinationRoot: destinationRoot,
                    dateBucket: dateBucket,
                    sequence: sequence,
                    duplicateDirectoryName: nil,
                    namingRules: namingRules,
                    folderStructure: folderStructure,
                    sourceRoot: sourceRoot,
                    eventNameOverride: item.0.eventNameOverride,
                    minimumSequenceWidth: dayWidth
                )
                plannedTransfers.append(
                    PlannedTransfer(
                        sourcePath: item.0.sourcePath,
                        destinationPath: destinationPath,
                        identity: item.1,
                        dateBucket: dateBucket,
                        isDuplicate: false
                    )
                )
            }

            primarySequences[dateBucket] = allocator.lastAssignedSequence ?? existingMaxSequence
        }

        for dateBucket in duplicatesByDate.keys.sorted() {
            let groupedFiles = duplicatesByDate[dateBucket] ?? []
            let existingMaxSequence = duplicateSequences[dateBucket] ?? 0
            let startSequence = nextSequenceStart(after: existingMaxSequence, newItemCount: groupedFiles.count)
            let endSequence = groupedFiles.isEmpty ? existingMaxSequence : startSequence + groupedFiles.count - 1
            let dayWidth = plannedSequenceWidth(
                existingMaxSequence: existingMaxSequence,
                newItemCount: groupedFiles.count,
                defaultWidth: namingRules.sequenceWidth
            )

            for (offset, item) in groupedFiles.enumerated() {
                let sequence = startSequence + offset
                let destinationPath = buildDestinationPath(
                    for: item.0.sourcePath,
                    destinationRoot: destinationRoot,
                    dateBucket: dateBucket,
                    sequence: sequence,
                    duplicateDirectoryName: namingRules.duplicateDirectoryName,
                    namingRules: namingRules,
                    folderStructure: folderStructure,
                    sourceRoot: sourceRoot,
                    eventNameOverride: item.0.eventNameOverride,
                    minimumSequenceWidth: dayWidth
                )
                plannedTransfers.append(
                    PlannedTransfer(
                        sourcePath: item.0.sourcePath,
                        destinationPath: destinationPath,
                        identity: item.1,
                        dateBucket: dateBucket,
                        isDuplicate: true
                    )
                )
            }

            duplicateSequences[dateBucket] = endSequence
        }

        let warningMessages = overflowDates.isEmpty
            ? []
            : [
                "Sequence overflow on dates (>\(maxSequence(for: namingRules.sequenceWidth)) files/day): \(overflowDates.joined(separator: ", "))",
            ]

        return CopyPlanResult(
            transfers: plannedTransfers,
            counts: counts,
            warningMessages: warningMessages,
            sequenceState: SequenceCounterState(
                primaryByDate: primarySequences,
                duplicatesByDate: duplicateSequences
            ),
            infoMessages: infoMessages,
            dateHistogram: dateHistogram(from: plannedTransfers, namingRules: namingRules)
        )
    }

    static func dateHistogram(
        from transfers: [PlannedTransfer],
        namingRules: PlannerNamingRules
    ) -> [DateHistogramBucket] {
        // Cap on how many source paths each bucket carries forward. Twelve
        // fills the timeline's sample grid without bloating the
        // receipt/snapshot — even a 50K-file run with 200 buckets only
        // adds ~2,400 path strings to the histogram.
        let samplePathLimit = 12
        var countsByBucket: [String: Int] = [:]
        var samplesByBucket: [String: [String]] = [:]
        // Exact copies are kept apart so they only top up a bucket that has
        // fewer than `samplePathLimit` new files.
        var duplicateSamplesByBucket: [String: [String]] = [:]
        for transfer in transfers {
            let key = histogramKey(for: transfer.dateBucket, namingRules: namingRules)
            countsByBucket[key, default: 0] += 1
            if transfer.isDuplicate {
                if (duplicateSamplesByBucket[key]?.count ?? 0) < samplePathLimit {
                    duplicateSamplesByBucket[key, default: []].append(transfer.sourcePath)
                }
            } else if (samplesByBucket[key]?.count ?? 0) < samplePathLimit {
                samplesByBucket[key, default: []].append(transfer.sourcePath)
            }
        }

        return countsByBucket.keys.sorted(by: histogramSort).map { key in
            DateHistogramBucket(
                key: key,
                plannedCount: countsByBucket[key] ?? 0,
                samplePaths: {
                    let newFiles = samplesByBucket[key] ?? []
                    let exactCopies = duplicateSamplesByBucket[key] ?? []
                    return newFiles + exactCopies.prefix(max(0, samplePathLimit - newFiles.count))
                }()
            )
        }
    }

    /// Reconstructs a `[DateHistogramBucket]` from the destination filenames of
    /// queued copy jobs. Used by the resume path, which restarts a previously
    /// interrupted transfer straight from the persisted job queue (no planner
    /// run, so `PlannedTransfer.dateBucket` is unavailable).
    ///
    /// Planner-built filenames carry the bucket in their prefix:
    /// `YYYY-MM-DD_<seq>.<ext>` for dated files and
    /// `<unknownFilenamePrefix><seq>.<ext>` for undated ones (see
    /// `PlanningPathBuilder.buildDestinationPath`).
    public static func dateHistogram(
        fromDestinationPaths paths: some Sequence<String>,
        namingRules: PlannerNamingRules
    ) -> [DateHistogramBucket] {
        var countsByBucket: [String: Int] = [:]
        for path in paths {
            guard let key = histogramKey(forDestinationPath: path, namingRules: namingRules) else {
                continue
            }
            countsByBucket[key, default: 0] += 1
        }

        return countsByBucket.keys.sorted(by: histogramSort).map { key in
            DateHistogramBucket(key: key, plannedCount: countsByBucket[key] ?? 0)
        }
    }

    static func histogramKey(
        forDestinationPath path: String,
        namingRules: PlannerNamingRules
    ) -> String? {
        let filename = (path as NSString).lastPathComponent
        if filename.hasPrefix(namingRules.unknownFilenamePrefix) {
            return "Unknown"
        }
        // Expect "YYYY-MM-DD_..." — 10 chars of date, then '_'.
        guard filename.count >= 11 else { return nil }
        let underscoreIndex = filename.index(filename.startIndex, offsetBy: 10)
        guard filename[underscoreIndex] == "_" else { return nil }
        let datePart = filename[filename.startIndex..<underscoreIndex]
        guard isISODayString(datePart) else { return nil }
        return String(datePart.prefix(7))
    }

    private static func isISODayString(_ value: Substring) -> Bool {
        guard value.count == 10 else { return false }
        for (offset, char) in value.enumerated() {
            switch offset {
            case 4, 7:
                if char != "-" { return false }
            default:
                if !char.isASCII || !char.isNumber { return false }
            }
        }
        return true
    }

    static func nextSequenceStart(
        after existingMaxSequence: Int,
        newItemCount: Int
    ) -> Int {
        guard existingMaxSequence >= 0 else { return 1 }
        let count = max(1, newItemCount)
        let (_, overflow) = existingMaxSequence.addingReportingOverflow(count)
        return overflow ? 1 : existingMaxSequence + 1
    }

    static func plannedSequenceWidth(
        existingMaxSequence: Int,
        newItemCount: Int,
        defaultWidth: Int
    ) -> Int {
        guard newItemCount > 0 else {
            return existingSequenceWidth(existingMaxSequence, defaultWidth: defaultWidth)
        }
        let endSequence: Int
        if existingMaxSequence < 0 {
            endSequence = newItemCount
        } else {
            let (sum, overflow) = existingMaxSequence.addingReportingOverflow(newItemCount)
            endSequence = overflow ? newItemCount : sum
        }
        return max(defaultWidth, digitCount(endSequence))
    }

    static func shouldWarnAboutSequenceWidth(
        existingMaxSequence: Int,
        plannedWidth: Int,
        defaultWidth: Int
    ) -> Bool {
        guard existingMaxSequence > 0 else {
            return false
        }
        return plannedWidth > existingSequenceWidth(existingMaxSequence, defaultWidth: defaultWidth)
    }

    static func shouldEmitSequenceWidthInfo(
        existingMaxSequence: Int,
        plannedWidth: Int,
        defaultWidth: Int
    ) -> Bool {
        existingMaxSequence == 0 && plannedWidth > defaultWidth
    }

    static func sequenceWidthInfoMessage(
        dateBucket: String,
        count: Int,
        width: Int
    ) -> String {
        "Day \(dateBucket): \(decimalString(count)) files — using \(width)-digit sequence numbers."
    }

    private static func buildDestinationPath(
        for sourcePath: String,
        destinationRoot: String,
        dateBucket: String,
        sequence: Int,
        duplicateDirectoryName: String?,
        namingRules: PlannerNamingRules,
        folderStructure: FolderStructure,
        sourceRoot: String?,
        eventNameOverride: String?,
        minimumSequenceWidth: Int
    ) -> String {
        PlanningPathBuilder.buildDestinationPath(
            for: sourcePath,
            destinationRoot: destinationRoot,
            dateBucket: dateBucket,
            sequence: sequence,
            duplicateDirectoryName: duplicateDirectoryName,
            namingRules: namingRules,
            folderStructure: folderStructure,
            sourceRoot: sourceRoot,
            eventNameOverride: eventNameOverride,
            minimumSequenceWidth: minimumSequenceWidth
        )
    }

    private static func maxSequence(for width: Int) -> Int {
        PlanningPathBuilder.maxSequence(for: width)
    }

    private static func dateBucket(
        for capturedAt: Date?,
        timeZoneOffsetSeconds: Int? = nil,
        namingRules: PlannerNamingRules
    ) -> String {
        DateClassification.bucket(
            for: capturedAt,
            timeZoneOffsetSeconds: timeZoneOffsetSeconds,
            namingRules: namingRules
        )
    }

    private static func histogramKey(
        for dateBucket: String,
        namingRules: PlannerNamingRules
    ) -> String {
        guard dateBucket != namingRules.unknownDateDirectoryName else {
            return "Unknown"
        }

        let components = dateBucket.split(separator: "-")
        guard components.count >= 2 else {
            return "Unknown"
        }

        return "\(components[0])-\(components[1])"
    }

    private static func histogramSort(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == "Unknown" {
            return false
        }
        if rhs == "Unknown" {
            return true
        }
        return lhs < rhs
    }

    private static func existingSequenceWidth(
        _ existingMaxSequence: Int,
        defaultWidth: Int
    ) -> Int {
        max(defaultWidth, digitCount(existingMaxSequence))
    }

    private static func digitCount(_ value: Int) -> Int {
        String(max(0, value)).count
    }

    private static func decimalString(_ value: Int) -> String {
        var result = ""
        for (index, character) in String(value).reversed().enumerated() {
            if index > 0, index.isMultiple(of: 3) {
                result.insert(",", at: result.startIndex)
            }
            result.insert(character, at: result.startIndex)
        }
        return result
    }
}
