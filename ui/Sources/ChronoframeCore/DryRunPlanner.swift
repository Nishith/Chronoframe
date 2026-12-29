import Foundation

public struct DryRunPlanningResult: Equatable, Sendable {
    public var discoveredSourceCount: Int
    public var destinationIndexedCount: Int
    public var sourceHashedCount: Int
    public var copyPlan: CopyPlanResult
    public var previewReviewItems: [PreviewReviewItem]
    public var previewReviewSummary: PreviewReviewSummary
    public var phaseSequence: [String]
    public var completeStatus: String
    /// Companion source path to owner source path for planned companion
    /// transfers. In memory only; used to keep companions with their owner
    /// when a plan is reduced.
    public var companionOwners: [String: String]
    /// What discovery left out and the folders it could not read (FAA C-02).
    public var exclusions: RunDiscoveryExclusions
    /// Google Takeout sidecar counts for this pass. In memory only.
    public var takeout: TakeoutPlanSummary

    public init(
        discoveredSourceCount: Int,
        destinationIndexedCount: Int,
        sourceHashedCount: Int,
        copyPlan: CopyPlanResult,
        previewReviewItems: [PreviewReviewItem] = [],
        phaseSequence: [String] = Self.defaultPhaseSequence,
        completeStatus: String = Self.dryRunFinishedStatus,
        companionOwners: [String: String] = [:],
        exclusions: RunDiscoveryExclusions = RunDiscoveryExclusions(),
        takeout: TakeoutPlanSummary = TakeoutPlanSummary()
    ) {
        self.companionOwners = companionOwners
        self.exclusions = exclusions
        self.takeout = takeout
        self.discoveredSourceCount = discoveredSourceCount
        self.destinationIndexedCount = destinationIndexedCount
        self.sourceHashedCount = sourceHashedCount
        self.copyPlan = copyPlan
        self.previewReviewItems = previewReviewItems
        self.previewReviewSummary = PreviewReviewSummary(items: previewReviewItems)
        self.phaseSequence = phaseSequence
        self.completeStatus = completeStatus
    }

    public var copyJobs: [CopyJobRecord] {
        copyPlan.copyJobs
    }

    public var transfers: [PlannedTransfer] {
        copyPlan.transfers
    }

    public var transferCount: Int {
        copyPlan.transferCount
    }

    public var counts: CopyPlanCounts {
        copyPlan.counts
    }

    public var warningMessages: [String] {
        copyPlan.warningMessages
    }

    public var infoMessages: [String] {
        copyPlan.infoMessages
    }

    public var dateHistogram: [DateHistogramBucket] {
        copyPlan.dateHistogram
    }

    public static let dryRunFinishedStatus = "dry_run_finished"

    public static let defaultPhaseSequence = [
        "startup",
        "discovery:start",
        "discovery:complete",
        "dest_hash:start",
        "dest_hash:complete",
        "src_hash:start",
        "src_hash:complete",
        "classification:start",
        "classification:complete",
        "copy_plan_ready",
        "complete",
    ]
}

/// Collects what discovery leaves out while it runs. The directory-issue
/// callback is `@Sendable`, so the value it fills is guarded by a lock.
private final class DiscoveryExclusionCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var exclusions = RunDiscoveryExclusions()

    func record(_ item: RunExcludedItem) {
        lock.lock()
        exclusions.record(item)
        lock.unlock()
    }

    func recordUnassessed(_ path: String) {
        lock.lock()
        exclusions.recordUnassessed(path)
        lock.unlock()
    }

    var snapshot: RunDiscoveryExclusions {
        lock.lock()
        defer { lock.unlock() }
        return exclusions
    }
}

public struct DryRunPlanner: Sendable {
    public var fileHasher: FileIdentityHasher
    public var dateResolver: FileDateResolver

    public init(
        fileHasher: FileIdentityHasher = FileIdentityHasher(),
        dateResolver: FileDateResolver = FileDateResolver()
    ) {
        self.fileHasher = fileHasher
        self.dateResolver = dateResolver
    }

    /// Number of files processed between incremental progress events during planning.
    /// Low enough for responsive UI on slow volumes; high enough to avoid event flood.
    public static let planningProgressStride = 100

    /// Resolution only visits discovered files, so a prepared original that has
    /// vanished would otherwise be skipped and its Live Photo partner planned alone.
    private static func requireEveryHintedFile(in discoveredPaths: [String], hints: [String: SourceDateHint]) throws {
        guard !hints.isEmpty else { return }
        let discovered = Set(discoveredPaths.map(SourceDateHint.pathKey(for:)))
        if !Set(hints.keys).isSubset(of: discovered) {
            throw SourceDateHintError.changed
        }
    }

    private func resolveSourceDate(for path: String, result: ProcessedFileIdentity, hints: [String: SourceDateHint], takeoutDate: Date?, isCancelled: @escaping @Sendable () -> Bool) throws -> ResolvedMediaDate {
        guard !hints.isEmpty else {
            return TakeoutDateReview.applying(
                takeoutDate: takeoutDate,
                to: dateResolver.resolveResolvedDate(for: path, isCancelled: isCancelled),
                scanDate: dateResolver.scanDateProvider()
            )
        }
        // A Photos import is a closed snapshot. New or changed staging files
        // must be prepared again; cached size/mtime cannot authorize a hint.
        guard let hint = hints[SourceDateHint.pathKey(for: path)], result.identity == hint.identity else {
            throw SourceDateHintError.changed
        }
        if !result.wasHashed, try fileHasher.hashIdentity(at: URL(fileURLWithPath: path)) != hint.identity {
            throw SourceDateHintError.changed
        }
        try Self.throwIfCancelled(isCancelled)
        return hint.resolvedDate
    }

    /// Source-compatible entry point for CLI/tests and older callers. The app
    /// uses the async overload below; this wrapper preserves the established
    /// synchronous API while the planner internals migrate to structured
    /// concurrency.
    public func plan(
        sourceRoot: URL,
        destinationRoot: URL,
        databaseURL: URL? = nil,
        workerCount: Int = 1,
        namingRules: PlannerNamingRules = .chronoframeDefault,
        folderStructure: FolderStructure = .yyyyMMDD,
        eventSuggestionMode: EventSuggestionMode = .off,
        sourceDateHints: [String: SourceDateHint] = [:],
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onEvent: (@Sendable (RunEvent) -> Void)? = nil
    ) throws -> DryRunPlanningResult {
        let organizerDatabaseURL = databaseURL
            ?? destinationRoot.appendingPathComponent(EngineArtifactLayout.chronoframeDefault.queueDatabaseFilename)
        let database = try OrganizerDatabase(url: organizerDatabaseURL)
        defer { database.close() }

        try Self.throwIfCancelled(isCancelled)
        onEvent?(.phaseStarted(phase: .discovery, total: nil))
        let exclusionCollector = DiscoveryExclusionCollector()
        // A Photos import (hints) never uses Takeout sidecars: it keeps today's discovery.
        let sourceDiscovery: (media: [String], companions: [String], takeoutCandidates: [String])
        if sourceDateHints.isEmpty {
            sourceDiscovery = try MediaDiscovery.discoverMediaCompanionsAndTakeoutCandidates(
                at: sourceRoot,
                isCancelled: isCancelled,
                onDirectoryIssue: { issue in
                    exclusionCollector.recordUnassessed(issue.path)
                    onEvent?(.issue(RunIssue(severity: .warning, message: issue.message)))
                },
                onExcluded: { exclusionCollector.record($0) }
            )
        } else {
            let hinted = try MediaDiscovery.discoverMediaAndCompanions(
                at: sourceRoot,
                isCancelled: isCancelled,
                onDirectoryIssue: { issue in
                    exclusionCollector.recordUnassessed(issue.path)
                    onEvent?(.issue(RunIssue(severity: .warning, message: issue.message)))
                },
                onExcluded: { exclusionCollector.record($0) }
            )
            sourceDiscovery = (hinted.media, hinted.companions, [])
        }
        let sourcePaths = Self.deduplicatedPaths(sourceDiscovery.media)
        let companionSourcePaths = Self.deduplicatedPaths(sourceDiscovery.companions)
        try Self.requireEveryHintedFile(in: sourcePaths, hints: sourceDateHints)
        let discoveredSourceCount = sourcePaths.count
        onEvent?(.phaseCompleted(phase: .discovery, result: RunPhaseResult(found: discoveredSourceCount)))
        try Self.throwIfCancelled(isCancelled)

        // Pair Takeout sidecars with their photos once, before any date is resolved.
        let takeoutResolution: TakeoutResolution
        if sourceDiscovery.takeoutCandidates.isEmpty {
            takeoutResolution = TakeoutResolution()
        } else {
            takeoutResolution = try TakeoutSidecarResolver.resolve(
                candidatePaths: sourceDiscovery.takeoutCandidates,
                mediaPaths: sourcePaths,
                reader: FileTakeoutSidecarReader(),
                scanDate: dateResolver.scanDateProvider(),
                isCancelled: isCancelled
            )
        }
        for item in takeoutResolution.leftOutExclusions {
            exclusionCollector.record(item)
        }
        var takeoutDatesOffered = 0

        let destinationIndex = try buildDestinationIndexSync(
            destinationRoot: destinationRoot,
            database: database,
            workerCount: workerCount,
            namingRules: namingRules,
            isCancelled: isCancelled,
            onEvent: onEvent
        )

        let reviewOverrides = try database.loadReviewOverrides()
        let reviewOverridesByKey = Dictionary(
            uniqueKeysWithValues: reviewOverrides.map { (Self.reviewOverrideKey(identity: $0.identity, sourcePath: $0.sourcePath), $0) }
        )
        let reviewOverridesByIdentity = Dictionary(grouping: reviewOverrides) { $0.identity }
        let planningSpool = try PlanningSpool()
        var counts = CopyPlanCounts()
        var sourceSeen: Set<FileIdentity> = []
        var planningErrors: [String] = []
        var reviewItemsBySourcePath: [String: PreviewReviewItem] = [:]
        var eventCandidates: [EventSuggestionCandidate] = []

        onEvent?(.phaseStarted(phase: .sourceHashing, total: sourcePaths.count))
        let sourceCheckpoint = FileCacheCheckpointWriter(namespace: .source, database: database)
        let sourceResults = try processFilesSync(
            sourcePaths,
            database: database,
            workerCount: workerCount,
            phase: .sourceHashing,
            total: sourcePaths.count,
            checkpoint: sourceCheckpoint,
            isCancelled: isCancelled,
            onEvent: onEvent
        )

        for (index, path) in sourcePaths.enumerated() {
            try Self.throwIfCancelled(isCancelled)
            let result = sourceResults[index]
            let resolvedWithoutOverride = try resolveSourceDate(
                for: path,
                result: result,
                hints: sourceDateHints,
                takeoutDate: takeoutResolution.datesByMedia[path],
                isCancelled: isCancelled
            )

            guard let identity = result.identity else {
                counts.hashErrorCount += 1
                if resolvedWithoutOverride.alternativeDate?.source == .takeoutMetadata {
                    takeoutDatesOffered += 1
                }
                reviewItemsBySourcePath[path] = PreviewReviewItem(
                    sourcePath: path,
                    identityRawValue: nil,
                    resolvedDate: resolvedWithoutOverride.date,
                    dateSource: resolvedWithoutOverride.source,
                    dateConfidence: resolvedWithoutOverride.confidence,
                    plannedDestinationPath: nil,
                    status: .hashError,
                    issues: Self.reviewIssues(
                        for: resolvedWithoutOverride,
                        status: .hashError
                    ),
                    alternativeDate: resolvedWithoutOverride.alternativeDate,
                    bucketTimeZoneOffsetSeconds: resolvedWithoutOverride.bucketTimeZoneOffsetSeconds,
                    cameraModel: resolvedWithoutOverride.cameraModel
                )
                continue
            }

            let override = reviewOverridesByKey[Self.reviewOverrideKey(identity: identity, sourcePath: path)]
                ?? Self.identityOnlyOverride(
                    identity: identity,
                    overridesByIdentity: reviewOverridesByIdentity,
                    takeoutDates: takeoutResolution.datesByMedia
                )
            let resolvedDate = resolvedWithoutOverride.applying(override)
            // Counted once the review state is final: a Keep or a chosen date
            // on this row has already answered the offer.
            if resolvedDate.alternativeDate?.source == .takeoutMetadata {
                takeoutDatesOffered += 1
            }
            let keptConflict = Self.keptDateConflict(override, offering: resolvedWithoutOverride.alternativeDate)
            let dateBucket = DateClassification.bucket(
                for: resolvedDate.date,
                timeZoneOffsetSeconds: resolvedDate.bucketTimeZoneOffsetSeconds,
                namingRules: namingRules
            )
            let acceptedEventName = ReviewOverride.normalizedEventName(override?.eventName)

            if eventSuggestionMode == .suggest,
               let capturedAt = resolvedDate.date,
               // A file system date says when the file was written (for a
               // download, all of them at once), not when the event was.
               resolvedDate.source != .fileSystemCreation,
               resolvedDate.source != .fileSystemModification,
               dateBucket != namingRules.unknownDateDirectoryName,
               acceptedEventName == nil {
                eventCandidates.append(
                    EventSuggestionCandidate(
                        sourcePath: path,
                        sourceRoot: sourceRoot.path,
                        capturedAt: capturedAt,
                        dateBucket: dateBucket
                    )
                )
            }

            if let existingDestinationPath = destinationIndex.snapshot.pathsByIdentity[identity] {
                counts.alreadyInDestinationCount += 1
                reviewItemsBySourcePath[path] = PreviewReviewItem(
                    sourcePath: path,
                    identityRawValue: identity.rawValue,
                    resolvedDate: resolvedDate.date,
                    dateSource: resolvedDate.source,
                    dateConfidence: resolvedDate.confidence,
                    plannedDestinationPath: existingDestinationPath,
                    status: .alreadyInDestination,
                    issues: Self.reviewIssues(
                        for: resolvedDate,
                        status: .alreadyInDestination
                    ),
                    acceptedEventName: acceptedEventName,
                    alternativeDate: resolvedDate.alternativeDate,
                    dateConflictAccepted: keptConflict.accepted,
                    dateConflictAcceptedSource: keptConflict.source,
                    bucketTimeZoneOffsetSeconds: resolvedDate.bucketTimeZoneOffsetSeconds,
                    cameraModel: resolvedDate.cameraModel
                )
                continue
            }

            if !sourceSeen.insert(identity).inserted {
                do {
                    try planningSpool.appendDuplicate(
                        sourcePath: path,
                        identity: identity,
                        dateBucket: dateBucket,
                        eventNameOverride: acceptedEventName
                    )
                    counts.duplicateCount += 1
                    reviewItemsBySourcePath[path] = PreviewReviewItem(
                        sourcePath: path,
                        identityRawValue: identity.rawValue,
                        resolvedDate: resolvedDate.date,
                        dateSource: resolvedDate.source,
                        dateConfidence: resolvedDate.confidence,
                        plannedDestinationPath: nil,
                        status: .duplicate,
                        issues: Self.reviewIssues(
                            for: resolvedDate,
                            status: .duplicate
                        ),
                        acceptedEventName: acceptedEventName,
                        alternativeDate: resolvedDate.alternativeDate,
                        dateConflictAccepted: keptConflict.accepted,
                        dateConflictAcceptedSource: keptConflict.source,
                        bucketTimeZoneOffsetSeconds: resolvedDate.bucketTimeZoneOffsetSeconds,
                        cameraModel: resolvedDate.cameraModel
                    )
                } catch {
                    planningErrors.append("Failed to plan duplicate file: \(path) (\(error.localizedDescription))")
                }
                continue
            }

            do {
                try planningSpool.appendPrimary(
                    sourcePath: path,
                    identity: identity,
                    dateBucket: dateBucket,
                    eventNameOverride: acceptedEventName
                )
                counts.newCount += 1
                reviewItemsBySourcePath[path] = PreviewReviewItem(
                    sourcePath: path,
                    identityRawValue: identity.rawValue,
                    resolvedDate: resolvedDate.date,
                    dateSource: resolvedDate.source,
                    dateConfidence: resolvedDate.confidence,
                    plannedDestinationPath: nil,
                    status: .ready,
                    issues: Self.reviewIssues(
                        for: resolvedDate,
                        status: .ready
                    ),
                    acceptedEventName: acceptedEventName,
                    alternativeDate: resolvedDate.alternativeDate,
                    dateConflictAccepted: keptConflict.accepted,
                    dateConflictAcceptedSource: keptConflict.source,
                    bucketTimeZoneOffsetSeconds: resolvedDate.bucketTimeZoneOffsetSeconds,
                    cameraModel: resolvedDate.cameraModel
                )
            } catch {
                planningErrors.append("Failed to plan file: \(path) (\(error.localizedDescription))")
            }
        }

        onEvent?(.phaseCompleted(phase: .sourceHashing, result: RunPhaseResult(found: discoveredSourceCount)))

        var primarySequences = destinationIndex.snapshot.sequenceState.primaryByDate
        var duplicateSequences = destinationIndex.snapshot.sequenceState.duplicatesByDate
        var overflowDates: Set<String> = []
        var infoMessages: [String] = []
        // The folders and loose files behind a staged source; each is a source root of its own.
        let stagedItems = Self.stagedItemPaths(inSourceRoot: sourceRoot)
        let chosenFolders = PlanningPathBuilder.chosenFolderSet(stagedItems)
        var transfers: [PlannedTransfer] = []
        // INV-37: RAW+JPEG partners share one number per day.
        var pairAllocator = planningSpool.pairedSequenceAllocator

        for dateBucket in planningSpool.primaryDateBuckets.sorted() {
            try Self.throwIfCancelled(isCancelled)
            // Sized by distinct numbers: RAW+JPEG partners share one (INV-37).
            let groupedFileTotal = try pairAllocator.distinctNumberCount(
                dateBucket: dateBucket,
                fileCount: planningSpool.primaryCount(for: dateBucket)
            ) { visit in
                try planningSpool.enumeratePrimaryRecords(for: dateBucket) { visit($0.sourcePath) }
            }
            let existingMaxSequence = primarySequences[dateBucket] ?? 0
            let startSequence = CopyPlanBuilder.nextSequenceStart(
                after: existingMaxSequence,
                newItemCount: groupedFileTotal
            )
            let dayWidth = CopyPlanBuilder.plannedSequenceWidth(
                existingMaxSequence: existingMaxSequence,
                newItemCount: groupedFileTotal,
                defaultWidth: namingRules.sequenceWidth
            )

            if CopyPlanBuilder.shouldWarnAboutSequenceWidth(
                existingMaxSequence: existingMaxSequence,
                plannedWidth: dayWidth,
                defaultWidth: namingRules.sequenceWidth
            ) {
                overflowDates.insert(dateBucket)
            } else if CopyPlanBuilder.shouldEmitSequenceWidthInfo(
                existingMaxSequence: existingMaxSequence,
                plannedWidth: dayWidth,
                defaultWidth: namingRules.sequenceWidth
            ) {
                infoMessages.append(
                    CopyPlanBuilder.sequenceWidthInfoMessage(
                        dateBucket: dateBucket,
                        count: groupedFileTotal,
                        width: dayWidth
                    )
                )
            }

            pairAllocator.startDay(dateBucket: dateBucket, firstSequence: startSequence)

            try planningSpool.enumeratePrimaryRecords(for: dateBucket) { record in
                try Self.throwIfCancelled(isCancelled)
                let sequence = pairAllocator.sequence(for: record.sourcePath)

                transfers.append(
                    PlannedTransfer(
                        sourcePath: record.sourcePath,
                        destinationPath: PlanningPathBuilder.buildDestinationPath(
                            for: record.sourcePath,
                            destinationRoot: destinationRoot.path,
                            dateBucket: dateBucket,
                            sequence: sequence,
                            duplicateDirectoryName: nil,
                            namingRules: namingRules,
                            folderStructure: folderStructure,
                            sourceRoot: sourceRoot.path,
                            chosenFolders: chosenFolders,
                            eventNameOverride: record.eventNameOverride,
                            minimumSequenceWidth: dayWidth
                        ),
                        identity: record.identity,
                        dateBucket: dateBucket,
                        isDuplicate: false
                    )
                )
            }

            if let lastSequence = pairAllocator.lastAssignedSequence {
                primarySequences[dateBucket] = lastSequence
            }
        }

        for dateBucket in planningSpool.duplicateDateBuckets.sorted() {
            try Self.throwIfCancelled(isCancelled)
            let groupedFileCount = planningSpool.duplicateCount(for: dateBucket)
            let existingMaxSequence = duplicateSequences[dateBucket] ?? 0
            let startSequence = CopyPlanBuilder.nextSequenceStart(
                after: existingMaxSequence,
                newItemCount: groupedFileCount
            )
            let dayWidth = CopyPlanBuilder.plannedSequenceWidth(
                existingMaxSequence: existingMaxSequence,
                newItemCount: groupedFileCount,
                defaultWidth: namingRules.sequenceWidth
            )
            var plannedCount = 0

            try planningSpool.enumerateDuplicateRecords(for: dateBucket) { duplicate in
                try Self.throwIfCancelled(isCancelled)
                plannedCount += 1
                let sequence = startSequence + plannedCount - 1

                transfers.append(
                    PlannedTransfer(
                        sourcePath: duplicate.sourcePath,
                        destinationPath: PlanningPathBuilder.buildDestinationPath(
                            for: duplicate.sourcePath,
                            destinationRoot: destinationRoot.path,
                            dateBucket: dateBucket,
                            sequence: sequence,
                            duplicateDirectoryName: namingRules.duplicateDirectoryName,
                            namingRules: namingRules,
                            folderStructure: folderStructure,
                            sourceRoot: sourceRoot.path,
                            chosenFolders: chosenFolders,
                            eventNameOverride: duplicate.eventNameOverride,
                            minimumSequenceWidth: dayWidth
                        ),
                        identity: duplicate.identity,
                        dateBucket: dateBucket,
                        isDuplicate: true
                    )
                )
            }

            if plannedCount > 0 {
                duplicateSequences[dateBucket] = startSequence + plannedCount - 1
            }
        }

        let sortedOverflowDates = overflowDates.sorted()
        var warningMessages = sortedOverflowDates.isEmpty
            ? [String]()
            : [
                "Sequence overflow on dates (>\(PlanningPathBuilder.maxSequence(for: namingRules.sequenceWidth)) files/day): \(sortedOverflowDates.joined(separator: ", "))",
            ]

        if !planningErrors.isEmpty {
            warningMessages.append(contentsOf: planningErrors)
        }

        transfers = Self.relinkEditedVariants(
            transfers,
            reviewItemsBySourcePath: reviewItemsBySourcePath,
            namingRules: namingRules
        )
        Self.reconcileRelinkedOwnerTransfers(
            transfers,
            counts: &counts,
            reviewItemsBySourcePath: &reviewItemsBySourcePath
        )

        if eventSuggestionMode == .suggest {
            try Self.throwIfCancelled(isCancelled)
            let suggestions = EventSuggestionEngine.suggestions(
                for: eventCandidates,
                chosenFolders: stagedItems
            )
            for (sourcePath, suggestion) in suggestions {
                try Self.throwIfCancelled(isCancelled)
                guard var item = reviewItemsBySourcePath[sourcePath] else { continue }
                item.eventSuggestion = suggestion
                reviewItemsBySourcePath[sourcePath] = item
            }
        }

        let reviewItems = sourcePaths.compactMap { path -> PreviewReviewItem? in
            guard var item = reviewItemsBySourcePath[path] else { return nil }
            if let raw = item.identityRawValue, let identity = FileIdentity(rawValue: raw) {
                item.dateIsItemSpecific = reviewOverridesByKey[
                    Self.reviewOverrideKey(identity: identity, sourcePath: path)
                ]?.dateIsItemSpecific == true ? true : nil
            }
            return item
        }

        // Histogram describes owners only; companions are appended afterwards.
        let dateHistogram = CopyPlanBuilder.dateHistogram(from: transfers, namingRules: namingRules)
        let companionResolution = CompanionResolver.merging(
            CompanionResolver.resolve(
                companionPaths: companionSourcePaths,
                mediaPaths: sourcePaths
            ),
            takeout: takeoutResolution
        )
        let companionCandidates = Self.companionCandidatePaths(resolution: companionResolution, ownerTransfers: transfers)
        try Self.throwIfCancelled(isCancelled)
        let companionResults = try processFilesSync(
            companionCandidates,
            database: database,
            workerCount: workerCount,
            phase: .sourceHashing,
            total: companionCandidates.count,
            checkpoint: FileCacheCheckpointWriter(namespace: .source, database: database),
            isCancelled: isCancelled,
            onEvent: nil
        )
        let plannedCompanions = Self.planCompanions(
            resolution: companionResolution,
            ownerTransfers: transfers,
            candidatePaths: companionCandidates,
            results: companionResults
        )
        transfers.append(contentsOf: plannedCompanions.transfers)

        return DryRunPlanningResult(
            discoveredSourceCount: discoveredSourceCount,
            destinationIndexedCount: destinationIndex.indexedFileCount,
            sourceHashedCount: discoveredSourceCount,
            copyPlan: CopyPlanResult(
                transfers: transfers,
                counts: counts,
                warningMessages: warningMessages,
                sequenceState: SequenceCounterState(
                    primaryByDate: primarySequences,
                    duplicatesByDate: duplicateSequences
                ),
                infoMessages: infoMessages,
                dateHistogram: dateHistogram,
                unresolvedCompanions: plannedCompanions.unresolved
            ),
            previewReviewItems: reviewItems,
            companionOwners: plannedCompanions.companionOwners,
            exclusions: exclusionCollector.snapshot,
            takeout: TakeoutPlanSummary(
                matchedSidecars: takeoutResolution.matches.count,
                datesOffered: takeoutDatesOffered,
                rejectedDates: takeoutResolution.rejectedDateCount,
                disagreeing: takeoutResolution.disagreeingMedia.count,
                ambiguous: takeoutResolution.ambiguous.count,
                unmatched: takeoutResolution.unmatched.count,
                unreadable: takeoutResolution.unreadable.count
            )
        )
    }

    public func planAsync(
        sourceRoot: URL,
        destinationRoot: URL,
        databaseURL: URL? = nil,
        workerCount: Int = 1,
        namingRules: PlannerNamingRules = .chronoframeDefault,
        folderStructure: FolderStructure = .yyyyMMDD,
        eventSuggestionMode: EventSuggestionMode = .off,
        sourceDateHints: [String: SourceDateHint] = [:],
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onEvent: (@Sendable (RunEvent) -> Void)? = nil
    ) async throws -> DryRunPlanningResult {
        let organizerDatabaseURL = databaseURL
            ?? destinationRoot.appendingPathComponent(EngineArtifactLayout.chronoframeDefault.queueDatabaseFilename)
        let database = try OrganizerDatabase(url: organizerDatabaseURL)
        defer { database.close() }

        try Self.throwIfCancelled(isCancelled)
        onEvent?(.phaseStarted(phase: .discovery, total: nil))
        let exclusionCollector = DiscoveryExclusionCollector()
        // A Photos import (hints) never uses Takeout sidecars: it keeps today's discovery.
        let sourceDiscovery: (media: [String], companions: [String], takeoutCandidates: [String])
        if sourceDateHints.isEmpty {
            sourceDiscovery = try MediaDiscovery.discoverMediaCompanionsAndTakeoutCandidates(
                at: sourceRoot,
                isCancelled: isCancelled,
                onDirectoryIssue: { issue in
                    exclusionCollector.recordUnassessed(issue.path)
                    onEvent?(.issue(RunIssue(severity: .warning, message: issue.message)))
                },
                onExcluded: { exclusionCollector.record($0) }
            )
        } else {
            let hinted = try MediaDiscovery.discoverMediaAndCompanions(
                at: sourceRoot,
                isCancelled: isCancelled,
                onDirectoryIssue: { issue in
                    exclusionCollector.recordUnassessed(issue.path)
                    onEvent?(.issue(RunIssue(severity: .warning, message: issue.message)))
                },
                onExcluded: { exclusionCollector.record($0) }
            )
            sourceDiscovery = (hinted.media, hinted.companions, [])
        }
        let sourcePaths = Self.deduplicatedPaths(sourceDiscovery.media)
        let companionSourcePaths = Self.deduplicatedPaths(sourceDiscovery.companions)
        try Self.requireEveryHintedFile(in: sourcePaths, hints: sourceDateHints)
        let discoveredSourceCount = sourcePaths.count
        onEvent?(.phaseCompleted(phase: .discovery, result: RunPhaseResult(found: discoveredSourceCount)))
        try Self.throwIfCancelled(isCancelled)

        // Pair Takeout sidecars with their photos once, before any date is resolved.
        let takeoutResolution: TakeoutResolution
        if sourceDiscovery.takeoutCandidates.isEmpty {
            takeoutResolution = TakeoutResolution()
        } else {
            takeoutResolution = try TakeoutSidecarResolver.resolve(
                candidatePaths: sourceDiscovery.takeoutCandidates,
                mediaPaths: sourcePaths,
                reader: FileTakeoutSidecarReader(),
                scanDate: dateResolver.scanDateProvider(),
                isCancelled: isCancelled
            )
        }
        for item in takeoutResolution.leftOutExclusions {
            exclusionCollector.record(item)
        }
        var takeoutDatesOffered = 0

        let destinationIndex = try await buildDestinationIndex(
            destinationRoot: destinationRoot,
            database: database,
            workerCount: workerCount,
            namingRules: namingRules,
            isCancelled: isCancelled,
            onEvent: onEvent
        )

        let reviewOverrides = try database.loadReviewOverrides()
        let reviewOverridesByKey = Dictionary(
            uniqueKeysWithValues: reviewOverrides.map { (Self.reviewOverrideKey(identity: $0.identity, sourcePath: $0.sourcePath), $0) }
        )
        let reviewOverridesByIdentity = Dictionary(grouping: reviewOverrides) { $0.identity }
        let planningSpool = try PlanningSpool()
        var counts = CopyPlanCounts()
        var sourceSeen: Set<FileIdentity> = []
        var planningErrors: [String] = []
        var reviewItemsBySourcePath: [String: PreviewReviewItem] = [:]
        var eventCandidates: [EventSuggestionCandidate] = []

        onEvent?(.phaseStarted(phase: .sourceHashing, total: sourcePaths.count))
        let sourceCheckpoint = FileCacheCheckpointWriter(namespace: .source, database: database)
        let sourceResults = try await processFiles(
            sourcePaths,
            database: database,
            workerCount: workerCount,
            phase: .sourceHashing,
            total: sourcePaths.count,
            checkpoint: sourceCheckpoint,
            isCancelled: isCancelled,
            onEvent: onEvent
        )

        for (index, path) in sourcePaths.enumerated() {
            try Self.throwIfCancelled(isCancelled)
            let result = sourceResults[index]
            let resolvedWithoutOverride = try resolveSourceDate(
                for: path,
                result: result,
                hints: sourceDateHints,
                takeoutDate: takeoutResolution.datesByMedia[path],
                isCancelled: isCancelled
            )

            guard let identity = result.identity else {
                counts.hashErrorCount += 1
                if resolvedWithoutOverride.alternativeDate?.source == .takeoutMetadata {
                    takeoutDatesOffered += 1
                }
                reviewItemsBySourcePath[path] = PreviewReviewItem(
                    sourcePath: path,
                    identityRawValue: nil,
                    resolvedDate: resolvedWithoutOverride.date,
                    dateSource: resolvedWithoutOverride.source,
                    dateConfidence: resolvedWithoutOverride.confidence,
                    plannedDestinationPath: nil,
                    status: .hashError,
                    issues: Self.reviewIssues(
                        for: resolvedWithoutOverride,
                        status: .hashError
                    ),
                    alternativeDate: resolvedWithoutOverride.alternativeDate,
                    bucketTimeZoneOffsetSeconds: resolvedWithoutOverride.bucketTimeZoneOffsetSeconds,
                    cameraModel: resolvedWithoutOverride.cameraModel
                )
                continue
            }

            let override = reviewOverridesByKey[Self.reviewOverrideKey(identity: identity, sourcePath: path)]
                ?? Self.identityOnlyOverride(
                    identity: identity,
                    overridesByIdentity: reviewOverridesByIdentity,
                    takeoutDates: takeoutResolution.datesByMedia
                )
            let resolvedDate = resolvedWithoutOverride.applying(override)
            // Counted once the review state is final: a Keep or a chosen date
            // on this row has already answered the offer.
            if resolvedDate.alternativeDate?.source == .takeoutMetadata {
                takeoutDatesOffered += 1
            }
            let keptConflict = Self.keptDateConflict(override, offering: resolvedWithoutOverride.alternativeDate)
            let dateBucket = DateClassification.bucket(
                for: resolvedDate.date,
                timeZoneOffsetSeconds: resolvedDate.bucketTimeZoneOffsetSeconds,
                namingRules: namingRules
            )
            let acceptedEventName = ReviewOverride.normalizedEventName(override?.eventName)

            if eventSuggestionMode == .suggest,
               let capturedAt = resolvedDate.date,
               // A file system date says when the file was written (for a
               // download, all of them at once), not when the event was.
               resolvedDate.source != .fileSystemCreation,
               resolvedDate.source != .fileSystemModification,
               dateBucket != namingRules.unknownDateDirectoryName,
               acceptedEventName == nil {
                eventCandidates.append(
                    EventSuggestionCandidate(
                        sourcePath: path,
                        sourceRoot: sourceRoot.path,
                        capturedAt: capturedAt,
                        dateBucket: dateBucket
                    )
                )
            }

            if let existingDestinationPath = destinationIndex.snapshot.pathsByIdentity[identity] {
                counts.alreadyInDestinationCount += 1
                reviewItemsBySourcePath[path] = PreviewReviewItem(
                    sourcePath: path,
                    identityRawValue: identity.rawValue,
                    resolvedDate: resolvedDate.date,
                    dateSource: resolvedDate.source,
                    dateConfidence: resolvedDate.confidence,
                    plannedDestinationPath: existingDestinationPath,
                    status: .alreadyInDestination,
                    issues: Self.reviewIssues(
                        for: resolvedDate,
                        status: .alreadyInDestination
                    ),
                    acceptedEventName: acceptedEventName,
                    alternativeDate: resolvedDate.alternativeDate,
                    dateConflictAccepted: keptConflict.accepted,
                    dateConflictAcceptedSource: keptConflict.source,
                    bucketTimeZoneOffsetSeconds: resolvedDate.bucketTimeZoneOffsetSeconds,
                    cameraModel: resolvedDate.cameraModel
                )
                continue
            }

            if !sourceSeen.insert(identity).inserted {
                do {
                    try planningSpool.appendDuplicate(
                        sourcePath: path,
                        identity: identity,
                        dateBucket: dateBucket,
                        eventNameOverride: acceptedEventName
                    )
                    counts.duplicateCount += 1
                    reviewItemsBySourcePath[path] = PreviewReviewItem(
                        sourcePath: path,
                        identityRawValue: identity.rawValue,
                        resolvedDate: resolvedDate.date,
                        dateSource: resolvedDate.source,
                        dateConfidence: resolvedDate.confidence,
                        plannedDestinationPath: nil,
                        status: .duplicate,
                        issues: Self.reviewIssues(
                            for: resolvedDate,
                            status: .duplicate
                        ),
                        acceptedEventName: acceptedEventName,
                        alternativeDate: resolvedDate.alternativeDate,
                        dateConflictAccepted: keptConflict.accepted,
                        dateConflictAcceptedSource: keptConflict.source,
                        bucketTimeZoneOffsetSeconds: resolvedDate.bucketTimeZoneOffsetSeconds,
                        cameraModel: resolvedDate.cameraModel
                    )
                } catch {
                    planningErrors.append("Failed to plan duplicate file: \(path) (\(error.localizedDescription))")
                }
                continue
            }

            do {
                try planningSpool.appendPrimary(
                    sourcePath: path,
                    identity: identity,
                    dateBucket: dateBucket,
                    eventNameOverride: acceptedEventName
                )
                counts.newCount += 1
                reviewItemsBySourcePath[path] = PreviewReviewItem(
                    sourcePath: path,
                    identityRawValue: identity.rawValue,
                    resolvedDate: resolvedDate.date,
                    dateSource: resolvedDate.source,
                    dateConfidence: resolvedDate.confidence,
                    plannedDestinationPath: nil,
                    status: .ready,
                    issues: Self.reviewIssues(
                        for: resolvedDate,
                        status: .ready
                    ),
                    acceptedEventName: acceptedEventName,
                    alternativeDate: resolvedDate.alternativeDate,
                    dateConflictAccepted: keptConflict.accepted,
                    dateConflictAcceptedSource: keptConflict.source,
                    bucketTimeZoneOffsetSeconds: resolvedDate.bucketTimeZoneOffsetSeconds,
                    cameraModel: resolvedDate.cameraModel
                )
            } catch {
                planningErrors.append("Failed to plan file: \(path) (\(error.localizedDescription))")
            }
        }

        onEvent?(.phaseCompleted(phase: .sourceHashing, result: RunPhaseResult(found: discoveredSourceCount)))

        var primarySequences = destinationIndex.snapshot.sequenceState.primaryByDate
        var duplicateSequences = destinationIndex.snapshot.sequenceState.duplicatesByDate
        var overflowDates: Set<String> = []
        var infoMessages: [String] = []
        // The folders and loose files behind a staged source; each is a source root of its own.
        let stagedItems = Self.stagedItemPaths(inSourceRoot: sourceRoot)
        let chosenFolders = PlanningPathBuilder.chosenFolderSet(stagedItems)
        var transfers: [PlannedTransfer] = []
        // INV-37: RAW+JPEG partners share one number per day.
        var pairAllocator = planningSpool.pairedSequenceAllocator

        for dateBucket in planningSpool.primaryDateBuckets.sorted() {
            try Self.throwIfCancelled(isCancelled)
            // Sized by distinct numbers: RAW+JPEG partners share one (INV-37).
            let groupedFileTotal = try pairAllocator.distinctNumberCount(
                dateBucket: dateBucket,
                fileCount: planningSpool.primaryCount(for: dateBucket)
            ) { visit in
                try planningSpool.enumeratePrimaryRecords(for: dateBucket) { visit($0.sourcePath) }
            }
            let existingMaxSequence = primarySequences[dateBucket] ?? 0
            let startSequence = CopyPlanBuilder.nextSequenceStart(
                after: existingMaxSequence,
                newItemCount: groupedFileTotal
            )
            let dayWidth = CopyPlanBuilder.plannedSequenceWidth(
                existingMaxSequence: existingMaxSequence,
                newItemCount: groupedFileTotal,
                defaultWidth: namingRules.sequenceWidth
            )

            if CopyPlanBuilder.shouldWarnAboutSequenceWidth(
                existingMaxSequence: existingMaxSequence,
                plannedWidth: dayWidth,
                defaultWidth: namingRules.sequenceWidth
            ) {
                overflowDates.insert(dateBucket)
            } else if CopyPlanBuilder.shouldEmitSequenceWidthInfo(
                existingMaxSequence: existingMaxSequence,
                plannedWidth: dayWidth,
                defaultWidth: namingRules.sequenceWidth
            ) {
                infoMessages.append(
                    CopyPlanBuilder.sequenceWidthInfoMessage(
                        dateBucket: dateBucket,
                        count: groupedFileTotal,
                        width: dayWidth
                    )
                )
            }

            pairAllocator.startDay(dateBucket: dateBucket, firstSequence: startSequence)

            try planningSpool.enumeratePrimaryRecords(for: dateBucket) { record in
                try Self.throwIfCancelled(isCancelled)
                let sequence = pairAllocator.sequence(for: record.sourcePath)

                transfers.append(
                    PlannedTransfer(
                        sourcePath: record.sourcePath,
                        destinationPath: PlanningPathBuilder.buildDestinationPath(
                            for: record.sourcePath,
                            destinationRoot: destinationRoot.path,
                            dateBucket: dateBucket,
                            sequence: sequence,
                            duplicateDirectoryName: nil,
                            namingRules: namingRules,
                            folderStructure: folderStructure,
                            sourceRoot: sourceRoot.path,
                            chosenFolders: chosenFolders,
                            eventNameOverride: record.eventNameOverride,
                            minimumSequenceWidth: dayWidth
                        ),
                        identity: record.identity,
                        dateBucket: dateBucket,
                        isDuplicate: false
                    )
                )
            }

            if let lastSequence = pairAllocator.lastAssignedSequence {
                primarySequences[dateBucket] = lastSequence
            }
        }

        for dateBucket in planningSpool.duplicateDateBuckets.sorted() {
            try Self.throwIfCancelled(isCancelled)
            let groupedFileCount = planningSpool.duplicateCount(for: dateBucket)
            let existingMaxSequence = duplicateSequences[dateBucket] ?? 0
            let startSequence = CopyPlanBuilder.nextSequenceStart(
                after: existingMaxSequence,
                newItemCount: groupedFileCount
            )
            let dayWidth = CopyPlanBuilder.plannedSequenceWidth(
                existingMaxSequence: existingMaxSequence,
                newItemCount: groupedFileCount,
                defaultWidth: namingRules.sequenceWidth
            )
            var plannedCount = 0

            try planningSpool.enumerateDuplicateRecords(for: dateBucket) { duplicate in
                try Self.throwIfCancelled(isCancelled)
                plannedCount += 1
                let sequence = startSequence + plannedCount - 1

                transfers.append(
                    PlannedTransfer(
                        sourcePath: duplicate.sourcePath,
                        destinationPath: PlanningPathBuilder.buildDestinationPath(
                            for: duplicate.sourcePath,
                            destinationRoot: destinationRoot.path,
                            dateBucket: dateBucket,
                            sequence: sequence,
                            duplicateDirectoryName: namingRules.duplicateDirectoryName,
                            namingRules: namingRules,
                            folderStructure: folderStructure,
                            sourceRoot: sourceRoot.path,
                            chosenFolders: chosenFolders,
                            eventNameOverride: duplicate.eventNameOverride,
                            minimumSequenceWidth: dayWidth
                        ),
                        identity: duplicate.identity,
                        dateBucket: dateBucket,
                        isDuplicate: true
                    )
                )
            }

            if plannedCount > 0 {
                duplicateSequences[dateBucket] = startSequence + plannedCount - 1
            }
        }

        let sortedOverflowDates = overflowDates.sorted()
        var warningMessages = sortedOverflowDates.isEmpty
            ? [String]()
            : [
                "Sequence overflow on dates (>\(PlanningPathBuilder.maxSequence(for: namingRules.sequenceWidth)) files/day): \(sortedOverflowDates.joined(separator: ", "))",
            ]

        if !planningErrors.isEmpty {
            warningMessages.append(contentsOf: planningErrors)
        }

        transfers = Self.relinkEditedVariants(
            transfers,
            reviewItemsBySourcePath: reviewItemsBySourcePath,
            namingRules: namingRules
        )
        Self.reconcileRelinkedOwnerTransfers(
            transfers,
            counts: &counts,
            reviewItemsBySourcePath: &reviewItemsBySourcePath
        )

        if eventSuggestionMode == .suggest {
            try Self.throwIfCancelled(isCancelled)
            let suggestions = EventSuggestionEngine.suggestions(
                for: eventCandidates,
                chosenFolders: stagedItems
            )
            for (sourcePath, suggestion) in suggestions {
                try Self.throwIfCancelled(isCancelled)
                guard var item = reviewItemsBySourcePath[sourcePath] else { continue }
                item.eventSuggestion = suggestion
                reviewItemsBySourcePath[sourcePath] = item
            }
        }

        let reviewItems = sourcePaths.compactMap { path -> PreviewReviewItem? in
            guard var item = reviewItemsBySourcePath[path] else { return nil }
            if let raw = item.identityRawValue, let identity = FileIdentity(rawValue: raw) {
                item.dateIsItemSpecific = reviewOverridesByKey[
                    Self.reviewOverrideKey(identity: identity, sourcePath: path)
                ]?.dateIsItemSpecific == true ? true : nil
            }
            return item
        }

        // Histogram describes owners only; companions are appended afterwards.
        let dateHistogram = CopyPlanBuilder.dateHistogram(from: transfers, namingRules: namingRules)
        let companionResolution = CompanionResolver.merging(
            CompanionResolver.resolve(
                companionPaths: companionSourcePaths,
                mediaPaths: sourcePaths
            ),
            takeout: takeoutResolution
        )
        let companionCandidates = Self.companionCandidatePaths(resolution: companionResolution, ownerTransfers: transfers)
        try Self.throwIfCancelled(isCancelled)
        let companionResults = try await processFiles(
            companionCandidates,
            database: database,
            workerCount: workerCount,
            phase: .sourceHashing,
            total: companionCandidates.count,
            checkpoint: FileCacheCheckpointWriter(namespace: .source, database: database),
            isCancelled: isCancelled,
            onEvent: nil
        )
        let plannedCompanions = Self.planCompanions(
            resolution: companionResolution,
            ownerTransfers: transfers,
            candidatePaths: companionCandidates,
            results: companionResults
        )
        transfers.append(contentsOf: plannedCompanions.transfers)

        return DryRunPlanningResult(
            discoveredSourceCount: discoveredSourceCount,
            destinationIndexedCount: destinationIndex.indexedFileCount,
            sourceHashedCount: discoveredSourceCount,
            copyPlan: CopyPlanResult(
                transfers: transfers,
                counts: counts,
                warningMessages: warningMessages,
                sequenceState: SequenceCounterState(
                    primaryByDate: primarySequences,
                    duplicatesByDate: duplicateSequences
                ),
                infoMessages: infoMessages,
                dateHistogram: dateHistogram,
                unresolvedCompanions: plannedCompanions.unresolved
            ),
            previewReviewItems: reviewItems,
            companionOwners: plannedCompanions.companionOwners,
            exclusions: exclusionCollector.snapshot,
            takeout: TakeoutPlanSummary(
                matchedSidecars: takeoutResolution.matches.count,
                datesOffered: takeoutDatesOffered,
                rejectedDates: takeoutResolution.rejectedDateCount,
                disagreeing: takeoutResolution.disagreeingMedia.count,
                ambiguous: takeoutResolution.ambiguous.count,
                unmatched: takeoutResolution.unmatched.count,
                unreadable: takeoutResolution.unreadable.count
            )
        )
    }

    /// Resolved companions whose owner is among the final owner transfers, in
    /// source-path order. Companions of skipped owners are never hashed.
    private static func companionCandidatePaths(
        resolution: CompanionResolver.Resolution,
        ownerTransfers: [PlannedTransfer]
    ) -> [String] {
        let ownerSources = Set(ownerTransfers.map(\.sourcePath))
        return resolution.ownersByCompanion
            .filter { ownerSources.contains($0.value) }
            .keys
            .sorted()
    }

    /// INV-31: edited variants sit beside their original in the destination,
    /// so Deduplicate still recognises them after Organize renames files.
    private static func relinkEditedVariants(
        _ transfers: [PlannedTransfer],
        reviewItemsBySourcePath: [String: PreviewReviewItem],
        namingRules: PlannerNamingRules
    ) -> [PlannedTransfer] {
        var existing: [String: String] = [:]
        var existingBuckets: [String: String] = [:]
        for (source, item) in reviewItemsBySourcePath where item.status == .alreadyInDestination {
            if let destination = item.plannedDestinationPath {
                existing[source] = destination
                existingBuckets[source] = DateClassification.bucket(
                    for: item.resolvedDate,
                    timeZoneOffsetSeconds: item.bucketTimeZoneOffsetSeconds,
                    namingRules: namingRules
                )
            }
        }
        return EditedVariantDestinations.relink(
            transfers,
            existingDestinationsBySource: existing,
            existingDateBucketsBySource: existingBuckets,
            namingRules: namingRules,
            // lstat-based, so a dangling symlink at the name still counts as taken.
            fileExists: { (try? FileManager.default.attributesOfItem(atPath: $0)) != nil }
        )
    }

    private static func reconcileRelinkedOwnerTransfers(
        _ transfers: [PlannedTransfer],
        counts: inout CopyPlanCounts,
        reviewItemsBySourcePath: inout [String: PreviewReviewItem]
    ) {
        var newCount = 0
        var duplicateCount = 0
        for transfer in transfers {
            if transfer.isDuplicate {
                duplicateCount += 1
            } else {
                newCount += 1
            }
            guard var item = reviewItemsBySourcePath[transfer.sourcePath] else { continue }
            item.plannedDestinationPath = transfer.destinationPath
            let expectedStatus: PreviewReviewStatus = transfer.isDuplicate ? .duplicate : .ready
            if item.status != expectedStatus {
                item.status = expectedStatus
                item.issues.removeAll { $0 == .duplicate }
                if transfer.isDuplicate {
                    item.issues.append(.duplicate)
                }
            }
            reviewItemsBySourcePath[transfer.sourcePath] = item
        }
        counts.newCount = newCount
        counts.duplicateCount = duplicateCount
    }

    private static func planCompanions(
        resolution: CompanionResolver.Resolution,
        ownerTransfers: [PlannedTransfer],
        candidatePaths: [String],
        results: [ProcessedFileIdentity]
    ) -> CompanionResolver.PlannedCompanions {
        var identities: [String: FileIdentity] = [:]
        for (index, path) in candidatePaths.enumerated() where index < results.count {
            if let identity = results[index].identity {
                identities[path] = identity
            }
        }
        return CompanionResolver.plan(
            ownerTransfers: ownerTransfers,
            resolution: resolution,
            identity: { identities[$0] },
            // lstat-based, so a dangling symlink at the name still counts as taken.
            fileExists: { (try? FileManager.default.attributesOfItem(atPath: $0)) != nil }
        )
    }

    /// The folders and files behind a staged source; empty for a plain folder.
    private static func stagedItemPaths(inSourceRoot sourceRoot: URL) -> [String] {
        guard case let .items(paths) = MediaDiscovery.dropManifestLookup(inSourceRoot: sourceRoot.path) else {
            return []
        }
        return paths
    }

    private static func deduplicatedPaths(_ paths: [String]) -> [String] {
        var seen: Set<String> = []
        seen.reserveCapacity(paths.count)
        return paths.filter { path in
            let key = URL(fileURLWithPath: path).standardizedFileURL.path
            return seen.insert(key).inserted
        }
    }

    private static func reviewOverrideKey(identity: FileIdentity, sourcePath: String) -> String {
        "\(identity.rawValue)\u{1F}\(sourcePath)"
    }

    private static func identityOnlyOverride(
        identity: FileIdentity,
        overridesByIdentity: [FileIdentity: [ReviewOverride]],
        takeoutDates: [String: Date]
    ) -> ReviewOverride? {
        guard let overrides = overridesByIdentity[identity], overrides.count == 1,
              let override = overrides.first, !override.dateIsItemSpecific else { return nil }
        // Older rows have no scope marker. A date matching the original
        // Takeout offer is treated as an item choice while that offer exists.
        if override.batchID == nil, let chosen = override.captureDate,
           let offered = takeoutDates[override.sourcePath],
           ReviewDateDay.utcMidnight(of: chosen, source: .takeoutMetadata)
            == ReviewDateDay.utcMidnight(of: offered, source: .takeoutMetadata) {
            return nil
        }
        return override
    }

    /// `true` only while the kept decision is what cleared the warning; a
    /// user-entered date supersedes it.
    private static func keptDateConflict(
        _ override: ReviewOverride?,
        offering alternative: DateReviewAlternative?
    ) -> (accepted: Bool?, source: DateResolutionSource?) {
        guard let override, override.captureDate == nil, override.keepsChosenDate(against: alternative) else {
            return (nil, nil)
        }
        return (true, override.dateConflictAcceptedSource)
    }

    private static func reviewIssues(
        for resolvedDate: ResolvedMediaDate,
        status: PreviewReviewStatus
    ) -> [PreviewReviewIssueKind] {
        var issues: [PreviewReviewIssueKind] = []
        if resolvedDate.date == nil {
            issues.append(.unknownDate)
        } else if resolvedDate.confidence == .low {
            issues.append(.lowConfidenceDate)
        }
        if let dateReviewIssue = resolvedDate.dateReviewIssue, !issues.contains(dateReviewIssue) {
            issues.append(dateReviewIssue)
        }

        switch status {
        case .ready:
            break
        case .alreadyInDestination:
            issues.append(.alreadyInDestination)
        case .duplicate:
            issues.append(.duplicate)
        case .hashError:
            issues.append(.hashError)
        }
        return issues
    }

    private func buildDestinationIndexSync(
        destinationRoot: URL,
        database: OrganizerDatabase,
        workerCount: Int,
        namingRules: PlannerNamingRules,
        isCancelled: @escaping @Sendable () -> Bool,
        onEvent: (@Sendable (RunEvent) -> Void)? = nil
    ) throws -> DestinationIndexBuildResult {
        var snapshotBuilder = DestinationIndexSnapshotBuilder(
            destinationRoot: destinationRoot,
            namingRules: namingRules
        )
        var indexedFileCount = 0

        guard FileManager.default.fileExists(atPath: destinationRoot.path) else {
            return DestinationIndexBuildResult(indexedFileCount: 0, snapshot: snapshotBuilder.snapshot)
        }

        let destinationPaths = try MediaDiscovery.discoverMediaFiles(
            at: destinationRoot,
            isCancelled: isCancelled,
            onDirectoryIssue: { issue in
                onEvent?(.issue(RunIssue(severity: .warning, message: issue.message)))
            }
        )
        onEvent?(.phaseStarted(phase: .destinationIndexing, total: destinationPaths.count))
        let destinationCheckpoint = FileCacheCheckpointWriter(namespace: .destination, database: database)
        let destinationResults = try processFilesSync(
            destinationPaths,
            database: database,
            workerCount: workerCount,
            phase: .destinationIndexing,
            total: destinationPaths.count,
            checkpoint: destinationCheckpoint,
            isCancelled: isCancelled,
            onEvent: onEvent
        )

        for (index, path) in destinationPaths.enumerated() {
            try Self.throwIfCancelled(isCancelled)
            let result = destinationResults[index]
            snapshotBuilder.consume(path: path, identity: result.identity)
            if result.identity != nil {
                indexedFileCount += 1
            }
        }

        onEvent?(.phaseCompleted(phase: .destinationIndexing, result: RunPhaseResult(found: destinationPaths.count)))
        return DestinationIndexBuildResult(indexedFileCount: indexedFileCount, snapshot: snapshotBuilder.snapshot)
    }

    private func processFilesSync(
        _ paths: [String],
        database: OrganizerDatabase,
        workerCount: Int,
        phase: RunPhase,
        total: Int,
        checkpoint: FileCacheCheckpointWriter? = nil,
        isCancelled: @escaping @Sendable () -> Bool,
        onEvent: (@Sendable (RunEvent) -> Void)?
    ) throws -> [ProcessedFileIdentity] {
        guard !paths.isEmpty else {
            return []
        }

        let maxWorkers = max(1, workerCount)
        let namespace: CacheNamespace = (phase == .sourceHashing) ? .source : .destination

        if maxWorkers == 1 || paths.count == 1 {
            var results: [ProcessedFileIdentity] = []
            results.reserveCapacity(paths.count)
            for (index, path) in paths.enumerated() {
                try Self.throwIfCancelled(isCancelled)
                let cachedRecord = try? database.loadCacheRecord(namespace: namespace, path: path)
                let result = fileHasher.processFile(at: path, cachedRecord: cachedRecord)
                checkpoint?.append(path: path, result: result)
                try checkpoint?.throwIfNeeded()
                results.append(result)
                let completed = index + 1
                if completed % Self.planningProgressStride == 0 || completed == total {
                    onEvent?(.phaseProgress(phase: phase, completed: completed,
                                            total: total, copiedCount: nil,
                                            bytesCopied: nil, bytesTotal: nil,
                                            currentFilePath: nil))
                }
            }
            try checkpoint?.finish()
            return results
        }

        let results = OrderedFileProcessingResults(count: paths.count)
        let semaphore = DispatchSemaphore(value: maxWorkers)
        let group = DispatchGroup()

        for (index, path) in paths.enumerated() {
            if checkpoint?.hasError == true || isCancelled() {
                break
            }
            semaphore.wait()
            let fileHasher = self.fileHasher
            let checkpoint = checkpoint
            let database = database
            let onEvent = onEvent

            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                defer { semaphore.signal() }
                let cachedRecord = try? database.loadCacheRecord(namespace: namespace, path: path)
                let result = fileHasher.processFile(at: path, cachedRecord: cachedRecord)
                checkpoint?.append(path: path, result: result)
                let completed = results.store(result, at: index)
                if completed % Self.planningProgressStride == 0 || completed == total {
                    onEvent?(.phaseProgress(phase: phase, completed: completed,
                                            total: total, copiedCount: nil,
                                            bytesCopied: nil, bytesTotal: nil,
                                            currentFilePath: nil))
                }
            }
        }
        group.wait()

        try Self.throwIfCancelled(isCancelled)
        try checkpoint?.finish()
        return results.values()
    }

    private func buildDestinationIndex(
        destinationRoot: URL,
        database: OrganizerDatabase,
        workerCount: Int,
        namingRules: PlannerNamingRules,
        isCancelled: @escaping @Sendable () -> Bool,
        onEvent: (@Sendable (RunEvent) -> Void)? = nil
    ) async throws -> DestinationIndexBuildResult {
        var snapshotBuilder = DestinationIndexSnapshotBuilder(
            destinationRoot: destinationRoot,
            namingRules: namingRules
        )
        var indexedFileCount = 0

        let destinationPaths = try MediaDiscovery.discoverMediaFiles(
            at: destinationRoot,
            isCancelled: isCancelled,
            onDirectoryIssue: { issue in
                onEvent?(.issue(RunIssue(severity: .warning, message: issue.message)))
            }
        )
        onEvent?(.phaseStarted(phase: .destinationIndexing, total: destinationPaths.count))
        let destinationCheckpoint = FileCacheCheckpointWriter(namespace: .destination, database: database)
        let destinationResults = try await processFiles(
            destinationPaths,
            database: database,
            workerCount: workerCount,
            phase: .destinationIndexing,
            total: destinationPaths.count,
            checkpoint: destinationCheckpoint,
            isCancelled: isCancelled,
            onEvent: onEvent
        )

        for (index, path) in destinationPaths.enumerated() {
            try Self.throwIfCancelled(isCancelled)
            indexedFileCount += 1
            let result = destinationResults[index]
            snapshotBuilder.consume(path: path, identity: result.identity)
        }

        onEvent?(.phaseCompleted(phase: .destinationIndexing, result: RunPhaseResult()))

        return DestinationIndexBuildResult(
            indexedFileCount: indexedFileCount,
            snapshot: snapshotBuilder.snapshot
        )
    }

    private func processFiles(
        _ paths: [String],
        database: OrganizerDatabase,
        workerCount: Int,
        phase: RunPhase,
        total: Int,
        checkpoint: FileCacheCheckpointWriter? = nil,
        isCancelled: @escaping @Sendable () -> Bool,
        onEvent: (@Sendable (RunEvent) -> Void)?
    ) async throws -> [ProcessedFileIdentity] {
        guard !paths.isEmpty else {
            return []
        }

        let maxWorkers = max(1, workerCount)
        let namespace: CacheNamespace = (phase == .sourceHashing) ? .source : .destination

        if maxWorkers == 1 || paths.count == 1 {
            var results: [ProcessedFileIdentity] = []
            results.reserveCapacity(paths.count)
            for (index, path) in paths.enumerated() {
                try Self.throwIfCancelled(isCancelled)
                let cachedRecord = try? database.loadCacheRecord(namespace: namespace, path: path)
                let result = fileHasher.processFile(at: path, cachedRecord: cachedRecord)
                checkpoint?.append(path: path, result: result)
                try checkpoint?.throwIfNeeded()
                results.append(result)
                let completed = index + 1
                if completed % Self.planningProgressStride == 0 || completed == total {
                    onEvent?(.phaseProgress(phase: phase, completed: completed,
                                            total: total, copiedCount: nil,
                                            bytesCopied: nil, bytesTotal: nil,
                                            currentFilePath: nil))
                }
            }
            try checkpoint?.finish()
            return results
        }

        let results = OrderedFileProcessingResults(count: paths.count)

        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                var activeTasks = 0
                for (index, path) in paths.enumerated() {
                    try Self.throwIfCancelled(isCancelled)
                    try checkpoint?.throwIfNeeded()

                    if activeTasks >= maxWorkers {
                        _ = try await group.next()
                        activeTasks -= 1
                    }

                    activeTasks += 1
                    let fileHasher = self.fileHasher
                    let checkpoint = checkpoint
                    let database = database
                    let onEvent = onEvent

                    group.addTask {
                        let cachedRecord = try? database.loadCacheRecord(namespace: namespace, path: path)
                        let result = fileHasher.processFile(at: path, cachedRecord: cachedRecord)
                        checkpoint?.append(path: path, result: result)
                        try checkpoint?.throwIfNeeded()
                        let completed = results.store(result, at: index)
                        if completed % Self.planningProgressStride == 0 || completed == total {
                            onEvent?(.phaseProgress(phase: phase, completed: completed,
                                                    total: total, copiedCount: nil,
                                                    bytesCopied: nil, bytesTotal: nil,
                                                    currentFilePath: nil))
                        }
                    }
                }

                while activeTasks > 0 {
                    _ = try await group.next()
                    activeTasks -= 1
                }
            }
        } catch {
            if !isCancelled() {
                try checkpoint?.throwIfNeeded()
            }
            throw error
        }

        try Self.throwIfCancelled(isCancelled)
        try checkpoint?.finish()
        return results.values()
    }

    private static func throwIfCancelled(_ isCancelled: @Sendable () -> Bool) throws {
        if isCancelled() {
            throw CancellationError()
        }
    }
}

private struct DestinationIndexBuildResult {
    var indexedFileCount: Int
    var snapshot: DestinationIndexSnapshot
}

private final class FileCacheCheckpointWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let namespace: CacheNamespace
    private let database: OrganizerDatabase
    private let batchSize: Int
    private var pending: [FileCacheRecord] = []
    private var error: Error?

    init(namespace: CacheNamespace, database: OrganizerDatabase, batchSize: Int = 512) {
        self.namespace = namespace
        self.database = database
        self.batchSize = max(1, batchSize)
        pending.reserveCapacity(self.batchSize)
    }

    var hasError: Bool {
        lock.lock()
        let hasError = error != nil
        lock.unlock()
        return hasError
    }

    func append(path: String, result: ProcessedFileIdentity) {
        guard let identity = result.identity, result.wasHashed else { return }

        lock.lock()
        defer { lock.unlock() }

        guard error == nil else { return }

        pending.append(
            FileCacheRecord(
                namespace: namespace,
                path: path,
                identity: identity,
                size: result.size,
                modificationTime: result.modificationTime
            )
        )

        guard pending.count >= batchSize else { return }
        do {
            try savePendingLocked()
        } catch {
            self.error = error
        }
    }

    func throwIfNeeded() throws {
        lock.lock()
        let storedError = error
        lock.unlock()
        if let storedError {
            throw storedError
        }
    }

    func finish() throws {
        lock.lock()
        defer { lock.unlock() }

        if let error {
            throw error
        }

        do {
            try savePendingLocked()
        } catch {
            self.error = error
            throw error
        }
    }

    private func savePendingLocked() throws {
        guard !pending.isEmpty else { return }
        try database.saveCacheRecords(pending)
        pending.removeAll(keepingCapacity: true)
    }
}

private struct DestinationIndexSnapshotBuilder {
    private let destinationRoot: URL
    private let namingRules: PlannerNamingRules
    // Compile-time constant pattern — try! ensures a typo crashes loudly at
    // startup rather than silently disabling sequence-number tracking.
    private let filenamePattern = try! NSRegularExpression(pattern: #"^(\d{4}-\d{2}-\d{2}|Unknown)_(\d+)"#)

    private(set) var pathsByIdentity: [FileIdentity: String] = [:]
    private var duplicateIdentities: Set<FileIdentity> = []
    private(set) var primaryByDate: [String: Int] = [:]
    private(set) var duplicatesByDate: [String: Int] = [:]

    init(destinationRoot: URL, namingRules: PlannerNamingRules) {
        self.destinationRoot = destinationRoot
        self.namingRules = namingRules
    }

    mutating func consume(path: String, identity: FileIdentity?) {
        let isDuplicate = DestinationIndexSnapshot.isDuplicateDestinationPath(
            path,
            destinationRoot: destinationRoot,
            namingRules: namingRules
        )
        if let identity {
            if pathsByIdentity[identity] == nil || (!isDuplicate && duplicateIdentities.contains(identity)) {
                pathsByIdentity[identity] = path
                if isDuplicate {
                    duplicateIdentities.insert(identity)
                } else {
                    duplicateIdentities.remove(identity)
                }
            }
        }

        let filename = URL(fileURLWithPath: path).lastPathComponent
        let searchRange = NSRange(filename.startIndex..<filename.endIndex, in: filename)
        guard let match = filenamePattern.firstMatch(in: filename, range: searchRange) else {
            return
        }

        guard
            let prefixRange = Range(match.range(at: 1), in: filename),
            let sequenceRange = Range(match.range(at: 2), in: filename),
            let sequence = Int(filename[sequenceRange]),
            sequence <= DestinationIndexSnapshot.maxTrackableSequence
        else {
            return
        }

        let dateBucket = String(filename[prefixRange]) == "Unknown"
            ? namingRules.unknownDateDirectoryName
            : String(filename[prefixRange])

        if isDuplicate {
            duplicatesByDate[dateBucket] = max(duplicatesByDate[dateBucket] ?? 0, sequence)
        } else {
            primaryByDate[dateBucket] = max(primaryByDate[dateBucket] ?? 0, sequence)
        }
    }

    var snapshot: DestinationIndexSnapshot {
        DestinationIndexSnapshot(
            pathsByIdentity: pathsByIdentity,
            sequenceState: SequenceCounterState(
                primaryByDate: primaryByDate,
                duplicatesByDate: duplicatesByDate
            )
        )
    }
}

private final class OrderedFileProcessingResults: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [ProcessedFileIdentity?]
    private var completedCount = 0

    init(count: Int) {
        storage = Array(repeating: nil, count: count)
    }

    func store(_ result: ProcessedFileIdentity, at index: Int) -> Int {
        lock.lock()
        storage[index] = result
        completedCount += 1
        let completed = completedCount
        lock.unlock()
        return completed
    }

    func values() -> [ProcessedFileIdentity] {
        lock.lock()
        let values = storage.map {
            $0 ?? ProcessedFileIdentity(identity: nil, size: 0, modificationTime: 0, wasHashed: false)
        }
        lock.unlock()
        return values
    }
}

private enum PlanningSpoolError: Error {
    case invalidRecord(String)
}

private struct PrimaryPlanningRecord {
    var sourcePath: String
    var identity: FileIdentity
    var eventNameOverride: String?
}

private struct DuplicatePlanningRecord {
    var sourcePath: String
    var identity: FileIdentity
    var eventNameOverride: String?
}

private final class PlanningSpool {
    private let directoryURL: URL
    private let fileManager: FileManager

    private var primaryHandlesByDateBucket: [String: FileHandle] = [:]
    private var primaryURLsByDateBucket: [String: URL] = [:]
    private var primaryCountsByDateBucket: [String: Int] = [:]
    /// Knows every primary file's RAW pair key once appending is done (INV-37).
    private(set) var pairedSequenceAllocator = PairedSequenceAllocator()
    private var duplicateHandlesByDateBucket: [String: FileHandle] = [:]
    private var duplicateURLsByDateBucket: [String: URL] = [:]
    private var duplicateCountsByDateBucket: [String: Int] = [:]
    private var sealed = false

    init(
        fileManager: FileManager = .default,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) throws {
        self.fileManager = fileManager
        self.directoryURL = temporaryDirectory.appendingPathComponent(
            "ChronoframePlanning-\(UUID().uuidString)",
            isDirectory: true
        )

        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    }

    deinit {
        try? closeOpenHandles()
        try? fileManager.removeItem(at: directoryURL)
    }

    var primaryDateBuckets: [String] {
        Array(primaryCountsByDateBucket.keys)
    }

    var duplicateDateBuckets: [String] {
        Array(duplicateCountsByDateBucket.keys)
    }

    func primaryCount(for dateBucket: String) -> Int {
        primaryCountsByDateBucket[dateBucket] ?? 0
    }

    func duplicateCount(for dateBucket: String) -> Int {
        duplicateCountsByDateBucket[dateBucket] ?? 0
    }

    func appendPrimary(
        sourcePath: String,
        identity: FileIdentity,
        dateBucket: String,
        eventNameOverride: String?
    ) throws {
        let handle = try primaryHandle(for: dateBucket)
        try handle.write(contentsOf: encodeLine([sourcePath, identity.rawValue, eventNameOverride ?? ""]))
        primaryCountsByDateBucket[dateBucket, default: 0] += 1
        pairedSequenceAllocator.noteCandidate(sourcePath: sourcePath, dateBucket: dateBucket)
    }

    func appendDuplicate(
        sourcePath: String,
        identity: FileIdentity,
        dateBucket: String,
        eventNameOverride: String?
    ) throws {
        let handle = try duplicateHandle(for: dateBucket)
        try handle.write(contentsOf: encodeLine([sourcePath, identity.rawValue, eventNameOverride ?? ""]))
        duplicateCountsByDateBucket[dateBucket, default: 0] += 1
    }

    func enumeratePrimaryRecords(
        for dateBucket: String,
        _ body: (PrimaryPlanningRecord) throws -> Void
    ) throws {
        try sealIfNeeded()
        guard let url = primaryURLsByDateBucket[dateBucket] else {
            return
        }

        try Self.enumerateLines(at: url) { line in
            let fields = try decodeFields(from: line, expectedCount: 3)
            guard let identity = FileIdentity(rawValue: fields[1]) else {
                throw PlanningSpoolError.invalidRecord(line)
            }
            try body(
                PrimaryPlanningRecord(
                    sourcePath: fields[0],
                    identity: identity,
                    eventNameOverride: ReviewOverride.normalizedEventName(fields[2])
                )
            )
        }
    }

    func enumerateDuplicateRecords(
        for dateBucket: String,
        _ body: (DuplicatePlanningRecord) throws -> Void
    ) throws {
        try sealIfNeeded()
        guard let url = duplicateURLsByDateBucket[dateBucket] else {
            return
        }

        try Self.enumerateLines(at: url) { line in
            let fields = try decodeFields(from: line, expectedCount: 3)
            guard let identity = FileIdentity(rawValue: fields[1]) else {
                throw PlanningSpoolError.invalidRecord(line)
            }
            try body(
                DuplicatePlanningRecord(
                    sourcePath: fields[0],
                    identity: identity,
                    eventNameOverride: ReviewOverride.normalizedEventName(fields[2])
                )
            )
        }
    }

    private func evictHandlesIfNeeded() throws {
        if primaryHandlesByDateBucket.count + duplicateHandlesByDateBucket.count >= 100 {
            try closeOpenHandles()
        }
    }

    private func primaryHandle(for dateBucket: String) throws -> FileHandle {
        if let handle = primaryHandlesByDateBucket[dateBucket] {
            return handle
        }

        try evictHandlesIfNeeded()

        if let fileURL = primaryURLsByDateBucket[dateBucket] {
            let handle = try FileHandle(forWritingTo: fileURL)
            try handle.seekToEnd()
            primaryHandlesByDateBucket[dateBucket] = handle
            return handle
        }

        let fileURL = directoryURL.appendingPathComponent("primary_\(primaryURLsByDateBucket.count).tsv")
        fileManager.createFile(atPath: fileURL.path, contents: Data())
        let handle = try FileHandle(forWritingTo: fileURL)
        primaryHandlesByDateBucket[dateBucket] = handle
        primaryURLsByDateBucket[dateBucket] = fileURL
        return handle
    }

    private func duplicateHandle(for dateBucket: String) throws -> FileHandle {
        if let handle = duplicateHandlesByDateBucket[dateBucket] {
            return handle
        }

        try evictHandlesIfNeeded()

        if let fileURL = duplicateURLsByDateBucket[dateBucket] {
            let handle = try FileHandle(forWritingTo: fileURL)
            try handle.seekToEnd()
            duplicateHandlesByDateBucket[dateBucket] = handle
            return handle
        }

        let fileURL = directoryURL.appendingPathComponent("duplicate_\(duplicateURLsByDateBucket.count).tsv")
        fileManager.createFile(atPath: fileURL.path, contents: Data())
        let handle = try FileHandle(forWritingTo: fileURL)
        duplicateHandlesByDateBucket[dateBucket] = handle
        duplicateURLsByDateBucket[dateBucket] = fileURL
        return handle
    }

    private func sealIfNeeded() throws {
        guard !sealed else {
            return
        }
        try closeOpenHandles()
        sealed = true
    }

    private func closeOpenHandles() throws {
        for handle in primaryHandlesByDateBucket.values {
            try handle.close()
        }
        primaryHandlesByDateBucket.removeAll()

        for handle in duplicateHandlesByDateBucket.values {
            try handle.close()
        }
        duplicateHandlesByDateBucket.removeAll()
    }

    private func encodeLine(_ fields: [String]) -> Data {
        let encodedFields = fields.map { Data($0.utf8).base64EncodedString() }
        return Data((encodedFields.joined(separator: "\t") + "\n").utf8)
    }

    private func decodeFields(from line: String, expectedCount: Int) throws -> [String] {
        let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard parts.count == expectedCount else {
            throw PlanningSpoolError.invalidRecord(line)
        }

        return try parts.map { part in
            guard
                let data = Data(base64Encoded: String(part)),
                let string = String(data: data, encoding: .utf8)
            else {
                throw PlanningSpoolError.invalidRecord(line)
            }
            return string
        }
    }

    private static func enumerateLines(
        at url: URL,
        _ body: (String) throws -> Void
    ) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer {
            try? handle.close()
        }

        var remainder = Data()

        while true {
            let chunk = try handle.read(upToCount: 64 * 1024) ?? Data()
            if chunk.isEmpty {
                break
            }

            remainder.append(chunk)

            var searchRange: Range<Data.Index> = remainder.startIndex..<remainder.endIndex
            while let newlineIndex = remainder[searchRange].firstIndex(of: 0x0A) {
                let lineData = remainder[searchRange.lowerBound..<newlineIndex]
                if !lineData.isEmpty {
                    try body(String(decoding: lineData, as: UTF8.self))
                }
                searchRange = (newlineIndex + 1)..<remainder.endIndex
            }
            remainder = Data(remainder[searchRange])
        }

        if !remainder.isEmpty {
            try body(String(decoding: remainder, as: UTF8.self))
        }
    }
}
