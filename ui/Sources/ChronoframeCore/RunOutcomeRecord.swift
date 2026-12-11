import Foundation

// The per-file account of one copy (FAA C-01). Every file Chronoframe found has
// one outcome, bound to evidence: only a receipt entry can make a file
// `copiedVerified` (INV-30). Nothing here is execution authority; reverting a
// copy still reads the receipt, never this record.

public enum RunItemOutcome: String, Codable, Sendable, CaseIterable {
    case copiedVerified      // a receipt entry lists this source; destination and hash come from the receipt
    case alreadyPresent      // preview status .alreadyInDestination and no receipt entry; destination = the existing file
    case skipped             // job row SKIPPED: the same file was found in the destination at copy time
    case unreadable          // preview status .hashError
    case failed              // job row FAILED
    case waiting             // free batch only: planned, outside the batch, no job row
    case companionNotCopied  // a sidecar the planner listed in unresolvedCompanions
    case unresolved          // anything else: no receipt entry and no evidence above
}

public enum RunItemRole: String, Codable, Sendable { case media, companion, editedVersion }
public enum RunOutcomeScope: String, Codable, Sendable { case full, freeBatch, resumed }
public enum RunOutcomeSourceKind: String, Codable, Sendable { case folder, applePhotos }

public struct RunOutcomeItem: Equatable, Codable, Sendable {
    public let sourcePath: String
    public let sourceName: String            // last path component
    public let role: RunItemRole
    public let ownerSourcePath: String?      // companion: its photo; editedVersion: its original; media: nil
    public let identityRawValue: String?     // receipt hash, else job identity, else preview identity
    public let outcome: RunItemOutcome
    public let destinationPath: String?      // copiedVerified: receipt dest; alreadyPresent: plannedDestinationPath; skipped: actualDestinationPath ?? destinationPath
    public let detail: String?               // machine reason, never shown raw: "copiedNotInReceipt", "pending", an UnresolvedCompanion reason raw value
    public let previewStatus: String?        // PreviewReviewStatus raw value when the item came from the preview
    public let photosAssetIdentifier: String?

    public init(
        sourcePath: String,
        sourceName: String,
        role: RunItemRole,
        ownerSourcePath: String? = nil,
        identityRawValue: String? = nil,
        outcome: RunItemOutcome,
        destinationPath: String? = nil,
        detail: String? = nil,
        previewStatus: String? = nil,
        photosAssetIdentifier: String? = nil
    ) {
        self.sourcePath = sourcePath
        self.sourceName = sourceName
        self.role = role
        self.ownerSourcePath = ownerSourcePath
        self.identityRawValue = identityRawValue
        self.outcome = outcome
        self.destinationPath = destinationPath
        self.detail = detail
        self.previewStatus = previewStatus
        self.photosAssetIdentifier = photosAssetIdentifier
    }
}

public enum RunExclusionReason: String, Codable, Sendable, CaseIterable {
    case hidden, unsupportedType, skipRule, symlinkOrPackage, cloudDataless, attributesUnreadable, outsideRoot
}

public struct RunExcludedItem: Equatable, Codable, Sendable {
    public let path: String
    public let reason: RunExclusionReason

    public init(path: String, reason: RunExclusionReason) {
        self.path = path
        self.reason = reason
    }
}

/// What discovery left out, collected by the planner (C-02). Counts are always complete; the list is capped.
public struct RunDiscoveryExclusions: Equatable, Codable, Sendable {
    public static let maxListed = 5_000
    public var counts: [String: Int]              // keyed by RunExclusionReason.rawValue
    public var listed: [RunExcludedItem]          // first maxListed, discovery order
    public var unassessedDirectories: [String]    // DirectoryIssue paths

    public init() {
        counts = [:]
        listed = []
        unassessedDirectories = []
    }

    private enum CodingKeys: String, CodingKey {
        case counts, listed, unassessedDirectories
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        counts = try container.decodeIfPresent([String: Int].self, forKey: .counts) ?? [:]
        listed = try container.decodeIfPresent([RunExcludedItem].self, forKey: .listed) ?? []
        unassessedDirectories = try container.decodeIfPresent([String].self, forKey: .unassessedDirectories) ?? []
    }

    public mutating func record(_ item: RunExcludedItem) {
        counts[item.reason.rawValue, default: 0] += 1
        if listed.count < Self.maxListed {
            listed.append(item)
        }
    }

    public mutating func recordUnassessed(_ path: String) {
        unassessedDirectories.append(path)
    }

    public var total: Int {
        counts.values.reduce(0, +)
    }
}

public struct RunOutcomeRecord: Equatable, Codable, Sendable {
    public static let version = 1
    public static let filenamePrefix = "run_outcome_"
    public let version: Int
    public let runID: UUID
    public let scope: RunOutcomeScope
    public let sourceKind: RunOutcomeSourceKind
    public let receiptRelativePaths: [String]     // every receipt joined, ".organize_logs/audit_receipt_…json", sorted
    public let sourceRoot: String
    public let destinationRoot: String
    public let startedAt: Date
    public let finishedAt: Date
    public let runStatus: String                  // RunStatus raw value of the copy's summary
    public let items: [RunOutcomeItem]
    public let exclusions: RunDiscoveryExclusions

    public init(
        version: Int = RunOutcomeRecord.version,
        runID: UUID,
        scope: RunOutcomeScope,
        sourceKind: RunOutcomeSourceKind,
        receiptRelativePaths: [String],
        sourceRoot: String,
        destinationRoot: String,
        startedAt: Date,
        finishedAt: Date,
        runStatus: String,
        items: [RunOutcomeItem],
        exclusions: RunDiscoveryExclusions
    ) {
        self.version = version
        self.runID = runID
        self.scope = scope
        self.sourceKind = sourceKind
        self.receiptRelativePaths = receiptRelativePaths
        self.sourceRoot = sourceRoot
        self.destinationRoot = destinationRoot
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.runStatus = runStatus
        self.items = items
        self.exclusions = exclusions
    }

    private enum CodingKeys: String, CodingKey {
        case version, runID, scope, sourceKind, receiptRelativePaths, sourceRoot, destinationRoot
        case startedAt, finishedAt, runStatus, items, exclusions
    }

    /// Tolerant of added keys (the decoder ignores unknown ones) and of absent
    /// lists, which read as empty.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        runID = try container.decode(UUID.self, forKey: .runID)
        scope = try container.decode(RunOutcomeScope.self, forKey: .scope)
        sourceKind = try container.decodeIfPresent(RunOutcomeSourceKind.self, forKey: .sourceKind) ?? .folder
        receiptRelativePaths = try container.decodeIfPresent([String].self, forKey: .receiptRelativePaths) ?? []
        sourceRoot = try container.decode(String.self, forKey: .sourceRoot)
        destinationRoot = try container.decode(String.self, forKey: .destinationRoot)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        finishedAt = try container.decode(Date.self, forKey: .finishedAt)
        runStatus = try container.decode(String.self, forKey: .runStatus)
        items = try container.decodeIfPresent([RunOutcomeItem].self, forKey: .items) ?? []
        exclusions = try container.decodeIfPresent(RunDiscoveryExclusions.self, forKey: .exclusions) ?? RunDiscoveryExclusions()
    }

    public func count(_ outcome: RunItemOutcome, includingCompanions: Bool) -> Int {
        items.reduce(0) { total, item in
            guard item.outcome == outcome, includingCompanions || item.role != .companion else { return total }
            return total + 1
        }
    }

    public var mediaItemCount: Int {
        items.reduce(0) { $0 + ($1.role == .companion ? 0 : 1) }
    }

    /// True only for a full-scope record with no unresolved item and no unassessed folder.
    public var isComplete: Bool {
        scope == .full
            && exclusions.unassessedDirectories.isEmpty
            && !items.contains { $0.outcome == .unresolved }
    }
}

public enum RunOutcomeRecordBuilder {
    public struct Input: Sendable {
        public var runID: UUID
        public var scope: RunOutcomeScope
        public var sourceRoot: String, destinationRoot: String
        public var startedAt: Date, finishedAt: Date
        public var runStatus: String
        public var previewItems: [PreviewReviewItem]              // empty for .resumed
        public var companionOwners: [String: String]              // companion source → owner source
        public var unresolvedCompanions: [UnresolvedCompanion]
        public var batchSourcePaths: Set<String>?                 // non-nil ⇒ .freeBatch
        public var jobs: [CopyJobRecord]                          // rows for this run ID only
        public var receiptRelativePaths: [String]
        public var receiptTransfers: [RevertReceiptTransfer]      // union over every receipt of this run ID
        public var exclusions: RunDiscoveryExclusions
        public var photosAssetIdentifiers: [String: String]       // source path → asset identifier; non-empty ⇒ .applePhotos

        public init(
            runID: UUID,
            scope: RunOutcomeScope,
            sourceRoot: String,
            destinationRoot: String,
            startedAt: Date,
            finishedAt: Date,
            runStatus: String,
            previewItems: [PreviewReviewItem] = [],
            companionOwners: [String: String] = [:],
            unresolvedCompanions: [UnresolvedCompanion] = [],
            batchSourcePaths: Set<String>? = nil,
            jobs: [CopyJobRecord] = [],
            receiptRelativePaths: [String] = [],
            receiptTransfers: [RevertReceiptTransfer] = [],
            exclusions: RunDiscoveryExclusions = RunDiscoveryExclusions(),
            photosAssetIdentifiers: [String: String] = [:]
        ) {
            self.runID = runID
            self.scope = scope
            self.sourceRoot = sourceRoot
            self.destinationRoot = destinationRoot
            self.startedAt = startedAt
            self.finishedAt = finishedAt
            self.runStatus = runStatus
            self.previewItems = previewItems
            self.companionOwners = companionOwners
            self.unresolvedCompanions = unresolvedCompanions
            self.batchSourcePaths = batchSourcePaths
            self.jobs = jobs
            self.receiptRelativePaths = receiptRelativePaths
            self.receiptTransfers = receiptTransfers
            self.exclusions = exclusions
            self.photosAssetIdentifiers = photosAssetIdentifiers
        }
    }

    public static func build(_ input: Input) -> RunOutcomeRecord {
        let scope: RunOutcomeScope
        if input.scope == .resumed {
            scope = .resumed
        } else if input.batchSourcePaths != nil {
            scope = .freeBatch
        } else {
            scope = .full
        }

        // The first entry for a source wins, so repeated input is deterministic.
        var receiptBySource: [String: RevertReceiptTransfer] = [:]
        for transfer in input.receiptTransfers where receiptBySource[transfer.source] == nil {
            receiptBySource[transfer.source] = transfer
        }
        var jobBySource: [String: CopyJobRecord] = [:]
        for job in input.jobs where jobBySource[job.sourcePath] == nil {
            jobBySource[job.sourcePath] = job
        }
        let assets = PhotosAssetLookup(input.photosAssetIdentifiers)

        func makeItem(
            source: String,
            role: RunItemRole,
            owner: String?,
            preview: PreviewReviewItem?
        ) -> RunOutcomeItem {
            let receipt = receiptBySource[source]
            let job = jobBySource[source]
            var outcome: RunItemOutcome
            var destination: String?
            var detail: String?

            if let receipt {
                outcome = .copiedVerified
                destination = receipt.dest
            } else if let job {
                switch job.status {
                case .failed:
                    outcome = .failed
                case .skipped:
                    outcome = .skipped
                    destination = job.actualDestinationPath ?? job.destinationPath
                case .copied:
                    outcome = .unresolved
                    detail = "copiedNotInReceipt"
                case .pending:
                    outcome = .unresolved
                    detail = "pending"
                }
            } else if preview?.status == .alreadyInDestination {
                outcome = .alreadyPresent
                destination = preview?.plannedDestinationPath
            } else if preview?.status == .hashError {
                outcome = .unreadable
            } else if let batch = input.batchSourcePaths, !batch.contains(source) {
                outcome = .waiting
            } else {
                outcome = .unresolved
            }

            return RunOutcomeItem(
                sourcePath: source,
                sourceName: URL(fileURLWithPath: source).lastPathComponent,
                role: role,
                ownerSourcePath: owner,
                identityRawValue: receipt?.hash ?? job?.identity.rawValue ?? preview?.identityRawValue,
                outcome: outcome,
                destinationPath: destination,
                detail: detail,
                previewStatus: preview?.status.rawValue,
                photosAssetIdentifier: assets.identifier(for: source)
            )
        }

        // Rule 1: the first rule that claims a source path wins.
        var claimed = Set<String>()
        var itemsByPath: [String: RunOutcomeItem] = [:]
        var previewOrder: [String] = []

        if scope == .resumed {
            for job in input.jobs where claimed.insert(job.sourcePath).inserted {
                let isCompanion = MediaLibraryRules.isCopiedCompanionFile(path: job.sourcePath)
                itemsByPath[job.sourcePath] = makeItem(
                    source: job.sourcePath,
                    role: isCompanion ? .companion : .media,
                    owner: isCompanion ? input.companionOwners[job.sourcePath] : nil,
                    preview: nil
                )
            }
        } else {
            let editedOwners = editedVersionOwners(in: input.previewItems)
            for preview in input.previewItems where claimed.insert(preview.sourcePath).inserted {
                let owner = editedOwners[preview.sourcePath]
                itemsByPath[preview.sourcePath] = makeItem(
                    source: preview.sourcePath,
                    role: owner == nil ? .media : .editedVersion,
                    owner: owner,
                    preview: preview
                )
                previewOrder.append(preview.sourcePath)
            }
        }

        for (companion, owner) in input.companionOwners.sorted(by: { $0.key < $1.key })
        where claimed.insert(companion).inserted {
            itemsByPath[companion] = makeItem(source: companion, role: .companion, owner: owner, preview: nil)
        }

        for unresolved in input.unresolvedCompanions where claimed.insert(unresolved.sourcePath).inserted {
            itemsByPath[unresolved.sourcePath] = RunOutcomeItem(
                sourcePath: unresolved.sourcePath,
                sourceName: URL(fileURLWithPath: unresolved.sourcePath).lastPathComponent,
                role: .companion,
                ownerSourcePath: nil,
                identityRawValue: nil,
                outcome: .companionNotCopied,
                destinationPath: nil,
                detail: unresolved.reason.rawValue,
                previewStatus: nil,
                photosAssetIdentifier: assets.identifier(for: unresolved.sourcePath)
            )
        }

        // A receipt entry no rule above claimed is still evidence of a copy.
        for transfer in input.receiptTransfers where claimed.insert(transfer.source).inserted {
            itemsByPath[transfer.source] = makeItem(
                source: transfer.source,
                role: MediaLibraryRules.isCopiedCompanionFile(path: transfer.source) ? .companion : .media,
                owner: nil,
                preview: nil
            )
        }

        // Rule 6: preview order, each owner followed by its edited version(s)
        // and its companions, then leftovers sorted by path.
        var editedByOwner: [String: [String]] = [:]
        var companionsByOwner: [String: [String]] = [:]
        for path in previewOrder {
            if let item = itemsByPath[path], item.role == .editedVersion, let owner = item.ownerSourcePath {
                editedByOwner[owner, default: []].append(path)
            }
        }
        for path in itemsByPath.keys.sorted() {
            if let item = itemsByPath[path], item.role == .companion, let owner = item.ownerSourcePath {
                companionsByOwner[owner, default: []].append(path)
            }
        }

        var ordered: [RunOutcomeItem] = []
        var emitted = Set<String>()
        func emit(_ path: String) {
            guard let item = itemsByPath[path], emitted.insert(path).inserted else { return }
            ordered.append(item)
            for edited in editedByOwner[path] ?? [] { emit(edited) }
            for companion in companionsByOwner[path] ?? [] { emit(companion) }
        }
        for path in previewOrder where itemsByPath[path]?.role != .editedVersion {
            emit(path)
        }
        for path in itemsByPath.keys.sorted() {
            emit(path)
        }

        return RunOutcomeRecord(
            runID: input.runID,
            scope: scope,
            sourceKind: input.photosAssetIdentifiers.isEmpty ? .folder : .applePhotos,
            receiptRelativePaths: input.receiptRelativePaths.sorted(),
            sourceRoot: input.sourceRoot,
            destinationRoot: input.destinationRoot,
            startedAt: input.startedAt,
            finishedAt: input.finishedAt,
            runStatus: input.runStatus,
            items: ordered,
            exclusions: input.exclusions
        )
    }

    /// Rule 5: an edited version's path maps to its original when exactly one
    /// other preview item is that original.
    private static func editedVersionOwners(in previewItems: [PreviewReviewItem]) -> [String: String] {
        var originalsByKey: [String: [String]] = [:]
        for item in previewItems {
            originalsByKey[DeduplicatePairDetector.editedVariantOriginalKey(forOriginalPath: item.sourcePath), default: []]
                .append(item.sourcePath)
        }
        var owners: [String: String] = [:]
        for item in previewItems {
            guard let key = DeduplicatePairDetector.editedVariantOriginalKey(forVariantPath: item.sourcePath) else { continue }
            let candidates = Set((originalsByKey[key] ?? []).filter { $0 != item.sourcePath })
            if candidates.count == 1, let original = candidates.first {
                owners[item.sourcePath] = original
            }
        }
        return owners
    }

    /// Rule 4: asset identifiers are matched by exact path, then by
    /// `standardizedFileURL.path`, then by `resolvingSymlinksInPath().path`.
    private struct PhotosAssetLookup {
        private let exact: [String: String]
        private let standardized: [String: String]
        private let resolved: [String: String]

        init(_ identifiers: [String: String]) {
            exact = identifiers
            var standardized: [String: String] = [:]
            var resolved: [String: String] = [:]
            for (path, identifier) in identifiers.sorted(by: { $0.key < $1.key }) {
                let url = URL(fileURLWithPath: path)
                let standardizedPath = url.standardizedFileURL.path
                if standardized[standardizedPath] == nil { standardized[standardizedPath] = identifier }
                let resolvedPath = url.resolvingSymlinksInPath().path
                if resolved[resolvedPath] == nil { resolved[resolvedPath] = identifier }
            }
            self.standardized = standardized
            self.resolved = resolved
        }

        func identifier(for path: String) -> String? {
            guard !exact.isEmpty else { return nil }
            if let identifier = exact[path] { return identifier }
            let url = URL(fileURLWithPath: path)
            if let identifier = standardized[url.standardizedFileURL.path] { return identifier }
            return resolved[url.resolvingSymlinksInPath().path]
        }
    }
}

public enum RunOutcomeRecordIOError: Error, Equatable, Sendable {
    /// The file was written by a newer version of Chronoframe.
    case unsupportedVersion(Int)
    /// The stem would place the file outside `.organize_logs`.
    case invalidStem
}

public enum RunOutcomeRecordIO {
    /// <destinationRoot>/.organize_logs/run_outcome_<stem>.json through DestinationMetadataFile.replaceFile (INV-26).
    /// stem = the first receipt's stem without "audit_receipt_" when a receipt exists, else "<yyyyMMdd_HHmmss>_<RUNID>" (local time, like the receipt).
    /// A resumed record appends "_resumed" (and "_resumed_2"… if taken) so it never replaces the first record.
    public static func write(_ record: RunOutcomeRecord, destinationRoot: URL, stem: String) throws -> URL {
        guard !stem.isEmpty, !stem.contains("/"), !stem.contains("\0") else {
            throw RunOutcomeRecordIOError.invalidStem
        }
        let logsDirectory = destinationRoot.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)

        func url(for name: String) -> URL {
            logsDirectory.appendingPathComponent("\(RunOutcomeRecord.filenamePrefix)\(name).json")
        }
        var target = url(for: stem)
        if record.scope == .resumed {
            target = url(for: "\(stem)_resumed")
            var attempt = 2
            while entryExists(at: target) {
                target = url(for: "\(stem)_resumed_\(attempt)")
                attempt += 1
            }
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(record)
        try DestinationMetadataFile.replaceFile(at: target) { handle in
            try handle.write(contentsOf: data)
        }
        return target
    }

    public static func read(at url: URL) throws -> RunOutcomeRecord {
        let data = try DestinationMetadataFile.readContents(at: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // A newer file may not decode as this version's shape, so its version
        // is read on its own first.
        let probe = try decoder.decode(VersionProbe.self, from: data)
        guard probe.version <= RunOutcomeRecord.version else {
            throw RunOutcomeRecordIOError.unsupportedVersion(probe.version)
        }
        return try decoder.decode(RunOutcomeRecord.self, from: data)
    }

    /// Keeps only the newest Copy Summary of a copy that copied nothing, per
    /// source folder (C-16, D-FAA-251). Returns the files it removed. It never
    /// throws, and anything it cannot fully decide is left in place.
    ///
    /// Does nothing unless the new record lists no receipt and is not `.resumed`.
    /// A candidate is a `run_outcome_*.json` other than `written` whose name carries
    /// a run ID that no `audit_receipt_*` name in the same listing carries; that is
    /// decided from names alone, before any file is read (D-FAA-255). It is removed
    /// only when it is a plain file with one link, reads as a version this build
    /// understands, lists no receipt and no `copiedVerified` or `unresolved` item (D-FAA-257), matches the new
    /// record's `sourceRoot`, `scope` and `sourceKind`, and is not newer (INV-26, INV-30).
    public static func removeSupersededNoCopyRecords(
        keeping written: URL,
        record: RunOutcomeRecord,
        destinationRoot: URL
    ) -> [URL] {
        guard record.receiptRelativePaths.isEmpty, record.scope != .resumed else { return [] }
        let logsDirectory = destinationRoot.appendingPathComponent(".organize_logs", isDirectory: true)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: logsDirectory.path) else { return [] }

        let receiptRunIDs = Set(
            names.filter { $0.hasPrefix("audit_receipt_") }.flatMap { runIDs(inFileName: $0) }
        )
        var removed: [URL] = []
        for name in names.sorted() {
            guard name.hasPrefix(RunOutcomeRecord.filenamePrefix), name.hasSuffix(".json"),
                  name != written.lastPathComponent else { continue }
            let ids = runIDs(inFileName: name)
            guard !ids.isEmpty, ids.isDisjoint(with: receiptRunIDs) else { continue }

            let url = logsDirectory.appendingPathComponent(name)
            guard let before = plainSingleLinkFile(at: url) else { continue }
            guard let candidate = try? read(at: url),
                  candidate.receiptRelativePaths.isEmpty,
                  !candidate.items.contains(where: { $0.outcome == .copiedVerified || $0.outcome == .unresolved }),
                  candidate.sourceRoot == record.sourceRoot,
                  candidate.scope == record.scope,
                  candidate.sourceKind == record.sourceKind,
                  candidate.finishedAt <= record.finishedAt
            else { continue }

            // Checked again immediately before the unlink: the same plain file, still one link.
            guard let after = plainSingleLinkFile(at: url),
                  after.st_dev == before.st_dev, after.st_ino == before.st_ino
            else { continue }
            if unlink(url.path) == 0 { removed.append(url) }
        }
        return removed
    }

    /// The `lstat` of `url` when it is a regular file with exactly one link; nil
    /// for a symlink, a hard-linked file, anything else, or a failed `lstat`.
    private static func plainSingleLinkFile(at url: URL) -> stat? {
        var status = stat()
        guard lstat(url.path, &status) == 0,
              (status.st_mode & S_IFMT) == S_IFREG,
              status.st_nlink == 1
        else { return nil }
        return status
    }

    /// Every UUID in `<prefix>_<timestamp>_<UUID>[_suffix].<ext>`. A UUID has no
    /// underscore, so splitting the name on "_" isolates it.
    private static func runIDs(inFileName name: String) -> Set<UUID> {
        let stem = name.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? name
        return Set(stem.split(separator: "_").compactMap { UUID(uuidString: String($0)) })
    }

    private struct VersionProbe: Decodable {
        let version: Int
    }

    /// lstat semantics: a dangling link still counts as taken.
    private static func entryExists(at url: URL) -> Bool {
        var status = stat()
        return lstat(url.path, &status) == 0
    }
}

/// One source of truth for the headline (approved Q1): the shipped line stays; the record must agree with it.
public enum RunOutcomeReconciliation {
    public struct Result: Equatable, Sendable {
        public let agrees: Bool
        public let difference: Int

        public init(agrees: Bool, difference: Int) {
            self.agrees = agrees
            self.difference = difference
        }
    }

    /// .resumed → agrees (not comparable; the sheet says the list is partial).
    /// Otherwise compares, over items with role != .companion: mediaItemCount == accounting.found,
    /// count(.copiedVerified) == accounting.copiedMedia, count(.alreadyPresent) == accounting.alreadyThere,
    /// count(.unreadable) == accounting.unreadable. difference = the largest absolute gap.
    public static func check(_ record: RunOutcomeRecord, against accounting: RunAccounting) -> Result {
        guard record.scope != .resumed else { return Result(agrees: true, difference: 0) }
        let gaps = [
            record.mediaItemCount - accounting.found,
            record.count(.copiedVerified, includingCompanions: false) - accounting.copiedMedia,
            record.count(.alreadyPresent, includingCompanions: false) - accounting.alreadyThere,
            record.count(.unreadable, includingCompanions: false) - accounting.unreadable,
        ]
        let difference = gaps.map { abs($0) }.max() ?? 0
        return Result(agrees: difference == 0, difference: difference)
    }
}
