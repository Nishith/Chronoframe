import Darwin
import Foundation

/// What "Start Tracking This Folder as It Is Today" may promote, decided from one
/// integrity report and the manifest it was classified against (INV-33).
public struct GuardianVerifyBaselinePlan: Equatable, Sendable {
    /// `!report.partialScan`.
    public let isComplete: Bool
    /// Paths that may become trusted: see `GuardianVerifyBaseline.plan`.
    public let startTrackingPaths: Set<String>
    /// Findings `.verified` with trust state `.trusted`.
    public let alreadyTrustedCount: Int
    /// Findings whose trust state is `.changedPendingReview` (any status).
    public let heldForReviewCount: Int
    /// Findings `.dataless`, `.unreadable` or `.changedDuringScan`.
    public let couldNotReadCount: Int

    public var hasBaseline: Bool { alreadyTrustedCount + heldForReviewCount > 0 }
}

public enum GuardianVerifyBaseline {
    /// A path is eligible only when its finding is `.new`, has an observed identity
    /// and its manifest entry is absent, `unprotected` or `retired`. A `trusted` or
    /// `changedPendingReview` path is never eligible, whatever its status. A partial
    /// scan makes nothing eligible.
    public static func plan(
        report: GuardianIntegrityReport,
        manifest: [String: GuardianManifestEntry]
    ) -> GuardianVerifyBaselinePlan {
        let isComplete = !report.partialScan
        var eligible = Set<String>()
        var alreadyTrusted = 0
        var heldForReview = 0
        var couldNotRead = 0

        for finding in report.findings {
            if finding.trustState == .changedPendingReview {
                heldForReview += 1
                continue
            }
            switch finding.status {
            case .verified:
                if finding.trustState == .trusted {
                    alreadyTrusted += 1
                }
            case .dataless, .unreadable, .changedDuringScan:
                couldNotRead += 1
            case .new:
                guard isComplete,
                      finding.observedIdentity != nil,
                      finding.trustState != .trusted
                else { continue }
                let entry = manifest[finding.relativePath]
                    ?? manifest[GuardianPathNormalization.canonicalKey(finding.relativePath)]
                switch entry?.trustState {
                case nil, .some(.unprotected), .some(.retired):
                    eligible.insert(finding.relativePath)
                case .some(.trusted), .some(.changedPendingReview):
                    break
                }
            case .corrupt, .modified, .missing:
                break
            }
        }

        return GuardianVerifyBaselinePlan(
            isComplete: isComplete,
            startTrackingPaths: eligible,
            alreadyTrustedCount: alreadyTrusted,
            heldForReviewCount: heldForReview,
            couldNotReadCount: couldNotRead
        )
    }

    /// The eligible paths whose bytes today differ from the identity a completed
    /// Organize receipt recorded for them. Such a file changed after Chronoframe
    /// copied and verified it, so tracking must not record it as it is today
    /// (INV-33: never re-bless a change).
    public static func receiptMismatchPaths(
        eligible: Set<String>,
        provenance: [String: FileIdentity],
        report: GuardianIntegrityReport
    ) -> Set<String> {
        var mismatched = Set<String>()
        for finding in report.findings where eligible.contains(finding.relativePath) {
            guard let observed = finding.observedIdentity,
                  let recorded = provenance[finding.relativePath],
                  recorded != observed
            else { continue }
            mismatched.insert(finding.relativePath)
        }
        return mismatched
    }

    /// Manifest entries for `receiptMismatchPaths`: the receipt's identity becomes
    /// the baseline and the entry starts as `changedPendingReview`, so every check
    /// reports the file as changed until the user marks it as expected. The observed
    /// modification time is kept, so a same-size change reads as possible damage
    /// (`.corrupt`) and a size change as an edit (`.modified`).
    public static func receiptMismatchEntries(
        paths: Set<String>,
        provenance: [String: FileIdentity],
        report: GuardianIntegrityReport,
        manifest: [String: GuardianManifestEntry],
        now: Date
    ) -> [GuardianManifestEntry] {
        var entries: [GuardianManifestEntry] = []
        var seen = Set<String>()
        for finding in report.findings where paths.contains(finding.relativePath) {
            guard seen.insert(finding.relativePath).inserted,
                  let recorded = provenance[finding.relativePath]
            else { continue }
            let existing = manifest[finding.relativePath]
                ?? manifest[GuardianPathNormalization.canonicalKey(finding.relativePath)]
            entries.append(
                GuardianManifestEntry(
                    relativePath: finding.relativePath,
                    size: recorded.size,
                    modificationTime: finding.observedModificationTime ?? existing?.modificationTime ?? 0,
                    digest: recorded.digest,
                    trustState: .changedPendingReview,
                    provenance: .verifiedTransfer,
                    firstObservedAt: existing?.firstObservedAt ?? now,
                    lastVerifiedAt: nil
                )
            )
        }
        return entries.sorted { $0.relativePath < $1.relativePath }
    }

    /// Whether an Organize receipt's `status` lists transfers Chronoframe copied and
    /// verified. `COMPLETED` does; so does `ABORTED` (a stopped or crash-recovered run
    /// lists exactly the transfers that finished); and a receipt with no `status` is
    /// the legacy shape that `RevertReceipt` accepts deliberately. Anything else
    /// (`PENDING`, whose transfers are still in a spool, or a status this reader does
    /// not know) is not usable and is reported as skipped.
    public static func isUsableOrganizeReceiptStatus(_ status: String?) -> Bool {
        switch status {
        case nil, "COMPLETED", "ABORTED": return true
        default: return false
        }
    }

    /// Path → identity from usable Organize receipts, keyed like the manifest, for a
    /// receipt whose recorded root is the library's current path.
    /// A `dest` outside the root, a `hash` that does not parse as `FileIdentity`, or a
    /// path with conflicting evidence and no unique latest identity is omitted.
    public static func receiptProvenance(
        receipts: [RevertReceipt],
        libraryRoot: URL
    ) -> [String: FileIdentity] {
        resolveReceiptProvenance(receipts: receipts, libraryRoot: libraryRoot, libraryPaths: []).identities
    }

    /// Why provenance can't be trusted to be complete (see `requiresRefusal`).
    public enum ProvenanceRefusal: Equatable, Sendable {
        /// Receipts have usable transfers, but none of them can be placed under the
        /// folder: it was renamed, moved or remounted and nothing recorded is left.
        case noTransferMapsUnderRoot
        /// Two different recorded roots would each fit the folder equally well.
        case recordedRootIsAmbiguous
    }

    public struct ResolvedProvenance: Equatable, Sendable {
        public let identities: [String: FileIdentity]
        fileprivate let conflicts: [String: Set<FileIdentity>]
        public let reason: ProvenanceRefusal?
        /// Tracking must not go on as if these receipts said nothing (INV-33).
        public var requiresRefusal: Bool { reason != nil }

        /// An unresolved conflict cannot seed trust. For the pending-review
        /// entry, retain a recorded digest that differs from the observed bytes.
        /// Resolve ties deterministically, independent of directory order.
        public func comparisonIdentities(in report: GuardianIntegrityReport) -> [String: FileIdentity] {
            guard !conflicts.isEmpty else { return identities }
            var comparisons = identities
            for finding in report.findings {
                guard let choices = conflicts[finding.relativePath],
                      let observed = finding.observedIdentity else { continue }
                comparisons[finding.relativePath] = choices.filter { $0 != observed }
                    .min { $0.rawValue < $1.rawValue }
            }
            return comparisons
        }
    }

    /// `receiptProvenance`, also for a folder that is no longer at the path its receipts
    /// recorded (renamed, moved, remounted as `/Volumes/Photos 1`, a different case or a
    /// symlink).
    ///
    /// A receipt does not store its destination root, so a receipt whose `dest` paths do
    /// not start with the current root is placed by finding the one prefix depth at which
    /// the most of its transfers name a file that is in the folder now
    /// (`libraryPaths`, canonical relative keys). Placing a transfer wrongly can only
    /// hold a file for review, never accept one: a path is trusted from a receipt only
    /// when its bytes equal the receipt's identity.
    public static func resolveReceiptProvenance(
        receipts: [RevertReceipt],
        libraryRoot: URL,
        libraryPaths: Set<String>
    ) -> ResolvedProvenance {
        var identities: [String: FileIdentity] = [:]
        var conflicts: [String: Set<FileIdentity>] = [:]
        var newest: [String: Date] = [:]
        var receiptsWithTransfers = 0
        var mappedTransfers = 0
        var ambiguous = false

        func record(_ key: String, _ identity: FileIdentity, at timestamp: Date?) {
            mappedTransfers += 1
            if let timestamp {
                if let existing = newest[key], existing > timestamp { return }
                newest[key] = timestamp
            }
            if let existing = identities[key], existing != identity {
                conflicts[key, default: [existing]].insert(identity)
            } else {
                identities[key] = identity
            }
        }

        // Undo leaves completed receipts in place. A later copy can reuse the
        // path. Compare by recorded run time, never by filename or directory
        // order. Undated receipts could be newer, so always consider them too.
        let formatter = ISO8601DateFormatter()
        let ordered = receipts.filter { isUsableOrganizeReceiptStatus($0.status) }
            .map { ($0, $0.timestamp.flatMap { formatter.date(from: $0) }) }
            .sorted { ($0.1 ?? .distantPast) > ($1.1 ?? .distantPast) }
        for (receipt, timestamp) in ordered {
            var parsed: [(components: [String], identity: FileIdentity)] = []
            var exact: [(key: String, identity: FileIdentity)] = []
            for transfer in receipt.transfers {
                guard transfer.dest.hasPrefix("/"),
                      let identity = FileIdentity(rawValue: transfer.hash)
                else { continue }
                let url = URL(fileURLWithPath: transfer.dest)
                if let key = GuardianPathNormalization.relativeKey(of: url, underRoot: libraryRoot) {
                    exact.append((key, identity))
                }
                let components = url.standardizedFileURL.pathComponents
                // A path that climbs out of itself says nothing about where it lives.
                if !transfer.dest.split(separator: "/").contains("..") {
                    parsed.append((components, identity))
                }
            }
            guard !parsed.isEmpty else { continue }
            receiptsWithTransfers += 1

            // The receipt's own root is where the library is now.
            if !exact.isEmpty {
                for (key, identity) in exact { record(key, identity, at: timestamp) }
                continue
            }

            // Otherwise: which prefix depth puts the most transfers on files in the folder?
            let shortest = parsed.map(\.components.count).min() ?? 0
            var commonDepth = 0
            while commonDepth < shortest - 1,
                  parsed.allSatisfy({ $0.components[commonDepth] == parsed[0].components[commonDepth] }) {
                commonDepth += 1
            }
            func key(_ components: [String], dropping depth: Int) -> String {
                GuardianPathNormalization.canonicalKey(components.dropFirst(depth).joined(separator: "/"))
            }
            var scores: [Int: Int] = [:]
            if commonDepth >= 1 {
                for depth in 1...commonDepth {
                    scores[depth] = parsed.filter { libraryPaths.contains(key($0.components, dropping: depth)) }.count
                }
            }
            let best = scores.values.max() ?? 0
            guard best > 0 else { continue }
            let winners = scores.filter { $0.value == best }.map(\.key)
            guard winners.count == 1, let depth = winners.first else {
                ambiguous = true
                continue
            }
            for item in parsed { record(key(item.components, dropping: depth), item.identity, at: timestamp) }
        }

        for key in conflicts.keys {
            identities.removeValue(forKey: key)
        }
        let reason: ProvenanceRefusal?
        if ambiguous {
            reason = .recordedRootIsAmbiguous
        } else if receiptsWithTransfers > 0, mappedTransfers == 0 {
            reason = .noTransferMapsUnderRoot
        } else {
            reason = nil
        }
        return ResolvedProvenance(identities: identities, conflicts: conflicts, reason: reason)
    }
}

/// Reads usable Organize receipts from `<libraryRoot>/.organize_logs`. Read-only:
/// it never creates, writes or renames anything.
public struct GuardianVerifyReceiptReader: Sendable {
    public struct Result: Equatable, Sendable {
        public let receipts: [RevertReceipt]
        /// Receipt files skipped: link, unreadable, malformed, newer schema, or a status
        /// that lists no verified transfers. Includes an unreadable logs folder. A
        /// caller that would otherwise treat a file as "no provenance" must refuse
        /// when this is not zero (INV-33).
        public let skippedCount: Int
    }

    public init() {}

    public func loadCompletedOrganizeReceipts(libraryRoot: URL) -> Result {
        // Confirm the library root itself exists as a directory before treating
        // a missing `.organize_logs` as "no Organize receipts" (INV-33).
        var rootStat = stat()
        guard stat(libraryRoot.path, &rootStat) == 0,
              (rootStat.st_mode & S_IFMT) == S_IFDIR else {
            return Result(receipts: [], skippedCount: 1)
        }

        let logsURL = libraryRoot.appendingPathComponent(".organize_logs", isDirectory: true)

        var logsStat = stat()
        guard lstat(logsURL.path, &logsStat) == 0 else {
            // Only ENOENT means `.organize_logs` genuinely does not exist; any
            // other failure (EACCES, EPERM, EIO, etc.) must fail closed (INV-33).
            return Result(receipts: [], skippedCount: errno == ENOENT ? 0 : 1)
        }
        // A link standing in for the logs folder is not followed.
        guard (logsStat.st_mode & S_IFMT) == S_IFDIR else {
            return Result(receipts: [], skippedCount: 1)
        }

        guard let names = try? FileManager.default.contentsOfDirectory(atPath: logsURL.path) else {
            return Result(receipts: [], skippedCount: 1)
        }

        var receipts: [RevertReceipt] = []
        var skipped = 0
        for name in names.sorted() where name.hasPrefix("audit_receipt_") && name.hasSuffix(".json") {
            let url = logsURL.appendingPathComponent(name)

            var fileStat = stat()
            guard lstat(url.path, &fileStat) == 0, (fileStat.st_mode & S_IFMT) == S_IFREG else {
                skipped += 1
                continue
            }
            guard let handle = try? DestinationMetadataFile.openForReading(at: url) else {
                skipped += 1
                continue
            }
            defer { try? handle.close() }
            guard let data = try? handle.readToEnd(),
                  let receipt = try? JSONDecoder().decode(RevertReceipt.self, from: data)
            else {
                skipped += 1
                continue
            }
            if let version = receipt.schemaVersion, version > RevertReceipt.maxSupportedSchemaVersion {
                skipped += 1
                continue
            }
            guard GuardianVerifyBaseline.isUsableOrganizeReceiptStatus(receipt.status) else {
                skipped += 1
                continue
            }
            receipts.append(receipt)
        }
        return Result(receipts: receipts, skippedCount: skipped)
    }
}
