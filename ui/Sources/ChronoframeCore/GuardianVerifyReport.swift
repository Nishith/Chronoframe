import Foundation

// MARK: - Change log

/// One changed or missing file and when Verify first noticed it.
public struct GuardianVerifyChange: Equatable, Codable, Sendable {
    public let relativePath: String
    /// `.corrupt`, `.modified` or `.missing` only.
    public let status: GuardianIntegrityStatus
    public let firstFoundAt: Date
    public let lastSeenAt: Date
}

/// The "change found" dates, kept beside the manifest (D-GVF-07). The manifest has no
/// such date and its schema is not changed. An unreadable log is treated as empty by
/// the engine: the worst case is a later "found" date, never a lost finding.
public struct GuardianVerifyChangeLog: Equatable, Codable, Sendable {
    public static let currentVersion = 1

    public let version: Int
    public let changes: [String: GuardianVerifyChange]
    /// Pending-review files affirmatively confirmed matching their baseline on a
    /// subsequent check (INV-23 keeps them `changedPendingReview` until accepted,
    /// so this distinguishes a restored file from an unlogged change).
    public let restoredPaths: [String: Date]?

    public init(
        version: Int = GuardianVerifyChangeLog.currentVersion,
        changes: [String: GuardianVerifyChange] = [:],
        restoredPaths: [String: Date]? = nil
    ) {
        self.version = version
        self.changes = changes
        self.restoredPaths = restoredPaths?.isEmpty == true ? nil : restoredPaths
    }

    /// The log after one scan. `manifest` is the manifest as reloaded after `scanUpserts`.
    ///
    /// - A record whose manifest entry is absent, `trusted` or `retired` is removed.
    /// - A `.corrupt`, `.modified` or `.missing` finding with `changedPendingReview`
    ///   is recorded; `firstFoundAt` is kept from an existing record.
    /// - A `.verified` finding removes its record.
    /// - A path absent from the report, or with an ambiguous status, keeps its record.
    /// - Nothing is recorded for a file without a pending-review baseline.
    public func updated(
        report: GuardianIntegrityReport,
        manifest: [String: GuardianManifestEntry],
        now: Date
    ) -> GuardianVerifyChangeLog {
        var findingsByPath: [String: GuardianIntegrityFinding] = [:]
        for finding in report.findings where findingsByPath[finding.relativePath] == nil {
            findingsByPath[finding.relativePath] = finding
        }

        var result: [String: GuardianVerifyChange] = [:]
        var restored: [String: Date] = [:]

        for (path, restoredAt) in restoredPaths ?? [:] {
            if Self.entry(for: path, in: manifest)?.trustState == .changedPendingReview {
                restored[path] = restoredAt
            }
        }

        for (path, existing) in changes {
            let entryState = Self.entry(for: path, in: manifest)?.trustState
            switch entryState {
            case nil, .some(.trusted), .some(.retired):
                continue
            case .some(.unprotected), .some(.changedPendingReview):
                break
            }
            guard let finding = findingsByPath[path] else {
                result[path] = existing
                continue
            }
            switch finding.status {
            case .verified:
                if entryState == .changedPendingReview {
                    restored[path] = now
                }
                continue
            case .corrupt, .modified, .missing:
                guard entryState == .changedPendingReview,
                      finding.trustState == .changedPendingReview
                else {
                    result[path] = existing
                    continue
                }
                restored.removeValue(forKey: path)
                result[path] = GuardianVerifyChange(
                    relativePath: path,
                    status: finding.status,
                    firstFoundAt: existing.firstFoundAt,
                    lastSeenAt: now
                )
            case .new, .dataless, .unreadable, .changedDuringScan:
                result[path] = existing
            }
        }

        for (path, finding) in findingsByPath where changes[path] == nil {
            switch finding.status {
            case .corrupt, .modified, .missing:
                guard finding.trustState == .changedPendingReview,
                      Self.entry(for: path, in: manifest)?.trustState == .changedPendingReview
                else { continue }
                restored.removeValue(forKey: path)
                result[path] = GuardianVerifyChange(
                    relativePath: path,
                    status: finding.status,
                    firstFoundAt: now,
                    lastSeenAt: now
                )
            case .verified:
                if Self.entry(for: path, in: manifest)?.trustState == .changedPendingReview {
                    restored[path] = now
                }
            case .new, .dataless, .unreadable, .changedDuringScan:
                continue
            }
        }

        return GuardianVerifyChangeLog(
            version: version,
            changes: result,
            restoredPaths: restored.isEmpty ? nil : restored
        )
    }

    /// The log without the given paths (after the user marks them as expected).
    public func removing(_ relativePaths: Set<String>) -> GuardianVerifyChangeLog {
        var remaining = changes
        var remainingRestored = restoredPaths ?? [:]
        for path in relativePaths {
            remaining.removeValue(forKey: path)
            remainingRestored.removeValue(forKey: path)
        }
        return GuardianVerifyChangeLog(
            version: version,
            changes: remaining,
            restoredPaths: remainingRestored.isEmpty ? nil : remainingRestored
        )
    }

    /// The log is keyed by the path the check saw, the manifest by its canonical key.
    fileprivate static func change(for key: String, in log: GuardianVerifyChangeLog) -> GuardianVerifyChange? {
        log.changes[key] ?? log.changes.first { GuardianPathNormalization.canonicalKey($0.key) == key }?.value
    }

    fileprivate static func entry(
        for path: String,
        in manifest: [String: GuardianManifestEntry]
    ) -> GuardianManifestEntry? {
        manifest[path] ?? manifest[GuardianPathNormalization.canonicalKey(path)]
    }
}

// MARK: - Report rows

public enum GuardianVerifyRowKind: String, Codable, Sendable, CaseIterable {
    case changed, missing, couldNotCheck, notTracked
}

public struct GuardianVerifyRow: Equatable, Sendable {
    public let relativePath: String
    public let kind: GuardianVerifyRowKind
    /// The finding's own status, for the detail text.
    public let status: GuardianIntegrityStatus
    /// The manifest entry's `lastVerifiedAt`.
    public let lastVerifiedAt: Date?
    /// The change log's `firstFoundAt` (changed and missing rows only).
    public let foundAt: Date?
}

public struct GuardianVerifySummary: Equatable, Sendable {
    public let checkedAt: Date
    /// Findings `.verified` (still, or again, matching their baseline).
    public let unchanged: Int
    public let changed: Int
    public let missing: Int
    public let couldNotCheck: Int
    public let notTracked: Int
    public let isComplete: Bool
}

public enum GuardianVerifyReportBuilder {
    public static func build(
        report: GuardianIntegrityReport,
        manifest: [String: GuardianManifestEntry],
        changeLog: GuardianVerifyChangeLog
    ) -> (summary: GuardianVerifySummary, rows: [GuardianVerifyRow]) {
        var rows: [GuardianVerifyRow] = []
        var unchanged = 0
        var changed = 0
        var missing = 0
        var couldNotCheck = 0
        var notTracked = 0

        for finding in report.findings {
            let kind: GuardianVerifyRowKind
            switch finding.status {
            case .verified:
                unchanged += 1
                continue
            case .corrupt, .modified:
                kind = .changed
                changed += 1
            case .missing:
                // Only a file with a pending-review baseline can go missing; an
                // untracked file that disappears has nothing to be compared with.
                guard finding.trustState == .changedPendingReview else { continue }
                kind = .missing
                missing += 1
            case .dataless, .unreadable, .changedDuringScan:
                kind = .couldNotCheck
                couldNotCheck += 1
            case .new:
                kind = .notTracked
                notTracked += 1
            }

            let path = finding.relativePath
            let foundAt: Date? = (kind == .changed || kind == .missing)
                ? changeLog.changes[path]?.firstFoundAt
                : nil
            rows.append(
                GuardianVerifyRow(
                    relativePath: path,
                    kind: kind,
                    status: finding.status,
                    lastVerifiedAt: GuardianVerifyChangeLog.entry(for: path, in: manifest)?.lastVerifiedAt,
                    foundAt: foundAt
                )
            )
        }

        let order: [GuardianVerifyRowKind: Int] = [
            .changed: 0, .missing: 1, .couldNotCheck: 2, .notTracked: 3,
        ]
        rows.sort { lhs, rhs in
            let lhsOrder = order[lhs.kind] ?? 0
            let rhsOrder = order[rhs.kind] ?? 0
            if lhsOrder != rhsOrder { return lhsOrder < rhsOrder }
            return lhs.relativePath < rhs.relativePath
        }

        let summary = GuardianVerifySummary(
            checkedAt: report.generatedAt,
            unchanged: unchanged,
            changed: changed,
            missing: missing,
            couldNotCheck: couldNotCheck,
            notTracked: notTracked,
            isComplete: !report.partialScan
        )
        return (summary, rows)
    }
}

// MARK: - Stored check

/// What Verify's records still say about the last check, for a launch before any new
/// check. A check's full summary isn't stored, so this holds only the date and the
/// changes still waiting for review.
///
/// The date is the last complete check's when one is recorded. Otherwise it may be
/// that of a check that couldn't read everything.
public struct GuardianVerifyStoredCheck: Equatable, Sendable {
    public let checkedAt: Date
    public let changed: Int
    public let missing: Int
    /// Waiting for review with no recorded finding: held back when tracking started,
    /// or the change log couldn't be read.
    public let awaitingReview: Int
    /// False when `checkedAt` may belong to a check that couldn't read every file.
    public let isCompleteCheckDate: Bool

    public init(checkedAt: Date, changed: Int, missing: Int, awaitingReview: Int, isCompleteCheckDate: Bool = true) {
        self.isCompleteCheckDate = isCompleteCheckDate
        self.checkedAt = checkedAt
        self.changed = changed
        self.missing = missing
        self.awaitingReview = awaitingReview
    }

    /// `nil` for a folder with no baseline, or with no date in any record.
    /// Pass `changeLog: nil` when the change log is missing or unreadable so
    /// every pending-review entry fails closed into `awaitingReview`.
    public init?(
        entries: [GuardianManifestEntry],
        changeLog: GuardianVerifyChangeLog?,
        lastSucceededAt: Date?
    ) {
        guard entries.contains(where: { $0.trustState != .unprotected }) else { return nil }
        var changed = 0
        var missing = 0
        var awaitingReview = 0
        var dates = entries.compactMap(\.lastVerifiedAt)

        var changesByCanonicalKey: [String: GuardianVerifyChange] = [:]
        var restoredByCanonicalKey: [String: Date] = [:]
        if let changeLog {
            for (path, change) in changeLog.changes {
                changesByCanonicalKey[GuardianPathNormalization.canonicalKey(path)] = change
            }
            for (path, restoredAt) in changeLog.restoredPaths ?? [:] {
                restoredByCanonicalKey[GuardianPathNormalization.canonicalKey(path)] = restoredAt
            }
        }

        for entry in entries where entry.trustState == .changedPendingReview {
            let key = GuardianPathNormalization.canonicalKey(entry.relativePath)
            if let change = changeLog?.changes[entry.relativePath] ?? changesByCanonicalKey[key] {
                dates.append(change.lastSeenAt)
                if change.status == .missing {
                    missing += 1
                } else {
                    changed += 1
                }
            } else if let restoredAt = changeLog?.restoredPaths?[entry.relativePath] ?? restoredByCanonicalKey[key] {
                // Affirmative evidence from a later matching check that the
                // original bytes came back, so nothing awaits review.
                dates.append(restoredAt)
            } else {
                // Missing/unreadable change log, held back at tracking start, or
                // interrupted before the log wrote: fail closed and keep it visible.
                awaitingReview += 1
            }
        }
        guard let checkedAt = lastSucceededAt ?? dates.max() else { return nil }
        self.init(
            checkedAt: checkedAt,
            changed: changed,
            missing: missing,
            awaitingReview: awaitingReview,
            isCompleteCheckDate: lastSucceededAt != nil
        )
    }
}

// MARK: - CSV

/// The exported list. English header and tokens, stable for scripts (D-GVF-12).
public enum GuardianVerifyCSV {
    public static let header = "path,status,detail,last_verified,change_found"

    /// UTF-8 text, `\n` line ends, one line per row after the header.
    public static func render(rows: [GuardianVerifyRow]) -> String {
        let formatter = ISO8601DateFormatter()
        func date(_ value: Date?) -> String {
            value.map { formatter.string(from: $0) } ?? ""
        }

        var lines = [header]
        lines.reserveCapacity(rows.count + 1)
        for row in rows {
            let fields = [
                field(row.relativePath),
                field(row.kind.rawValue),
                field(row.status.rawValue),
                field(date(row.lastVerifiedAt)),
                field(date(row.foundAt)),
            ]
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Neutralises a leading formula character with `'`, then quotes per RFC 4180.
    private static func field(_ raw: String) -> String {
        var value = raw
        if let first = value.unicodeScalars.first,
           ["=", "+", "-", "@", "\t", "\r"].contains(Character(first)) {
            value = "'" + value
        }
        let needsQuoting = value.unicodeScalars.contains { scalar in
            scalar == "," || scalar == "\"" || scalar == "\n" || scalar == "\r"
        }
        guard needsQuoting else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
