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

    /// Path → identity from completed Organize receipts, keyed like the manifest.
    /// A `dest` outside the root, a `hash` that does not parse as `FileIdentity`, or a
    /// path that two receipts map to different identities is dropped (fail closed).
    public static func receiptProvenance(
        receipts: [RevertReceipt],
        libraryRoot: URL
    ) -> [String: FileIdentity] {
        var identities: [String: FileIdentity] = [:]
        var conflicted = Set<String>()

        for receipt in receipts where receipt.status == "COMPLETED" {
            for transfer in receipt.transfers {
                guard transfer.dest.hasPrefix("/"),
                      let identity = FileIdentity(rawValue: transfer.hash),
                      let key = GuardianPathNormalization.relativeKey(
                          of: URL(fileURLWithPath: transfer.dest),
                          underRoot: libraryRoot
                      )
                else { continue }
                if let existing = identities[key], existing != identity {
                    conflicted.insert(key)
                } else {
                    identities[key] = identity
                }
            }
        }

        for key in conflicted {
            identities.removeValue(forKey: key)
        }
        return identities
    }
}

/// Reads completed Organize receipts from `<libraryRoot>/.organize_logs`. Read-only:
/// it never creates, writes or renames anything.
public struct GuardianVerifyReceiptReader: Sendable {
    public struct Result: Equatable, Sendable {
        public let receipts: [RevertReceipt]
        /// Receipt files skipped: link, unreadable, malformed, newer schema, not COMPLETED.
        public let skippedCount: Int
    }

    public init() {}

    public func loadCompletedOrganizeReceipts(libraryRoot: URL) -> Result {
        let logsURL = libraryRoot.appendingPathComponent(".organize_logs", isDirectory: true)

        var logsStat = stat()
        guard lstat(logsURL.path, &logsStat) == 0 else {
            return Result(receipts: [], skippedCount: 0)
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
            guard receipt.status == "COMPLETED" else {
                skipped += 1
                continue
            }
            receipts.append(receipt)
        }
        return Result(receipts: receipts, skippedCount: skipped)
    }
}
