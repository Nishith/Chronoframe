import Foundation

public enum DateResolutionSource: String, Codable, Sendable, CaseIterable {
    case photoMetadata
    case videoMetadata
    case photosAsset
    case filename
    case fileSystemCreation
    case fileSystemModification
    case userOverride
    case unknown
    case takeoutMetadata

    public var title: String {
        switch self {
        case .photoMetadata:
            return "Photo Metadata"
        case .videoMetadata:
            return "Video Metadata"
        case .photosAsset:
            return "Photos Capture Date"
        case .filename:
            return "Filename"
        case .fileSystemCreation:
            return "Created Date"
        case .fileSystemModification:
            return "Modified Date"
        case .userOverride:
            return "Edited"
        case .unknown:
            return "Unknown"
        case .takeoutMetadata:
            return "Google Takeout"
        }
    }
}

public enum DateResolutionConfidence: String, Codable, Sendable, CaseIterable {
    case high
    case medium
    case low
    case unknown

    public var title: String {
        switch self {
        case .high:
            return "High"
        case .medium:
            return "Medium"
        case .low:
            return "Low"
        case .unknown:
            return "Unknown"
        }
    }
}

public struct ResolvedMediaDate: Equatable, Codable, Sendable {
    public var date: Date?
    public var source: DateResolutionSource
    public var confidence: DateResolutionConfidence
    /// When the resolved date came from an EXIF timestamp carrying an explicit
    /// UTC offset (e.g. `+05:00`), the offset in seconds. `date` stays a true
    /// UTC instant for sorting/clustering; this only steers which calendar day
    /// the file buckets into, so a `02:00 +05:00` shot files under its local
    /// day rather than the previous UTC day. `nil` for offset-less EXIF
    /// (interpreted as UTC wall-clock), filename, filesystem, and user-override
    /// dates — all of which bucket by their UTC day as before. Absent in
    /// legacy persisted review rows (decodes to `nil`).
    public var bucketTimeZoneOffsetSeconds: Int?
    /// Review-only warning and candidate. Neither affects date selection or bucketing.
    /// Optional for rows and hints persisted by older app versions.
    public var dateReviewIssue: PreviewReviewIssueKind?
    public var alternativeDate: DateReviewAlternative?
    /// The camera make and model behind a photo-metadata date; `nil` for every
    /// other source and for values persisted by older versions.
    public var cameraModel: String?

    public init(
        date: Date?,
        source: DateResolutionSource,
        confidence: DateResolutionConfidence,
        bucketTimeZoneOffsetSeconds: Int? = nil,
        dateReviewIssue: PreviewReviewIssueKind? = nil,
        alternativeDate: DateReviewAlternative? = nil,
        cameraModel: String? = nil
    ) {
        self.date = date
        self.source = source
        self.confidence = confidence
        self.bucketTimeZoneOffsetSeconds = bucketTimeZoneOffsetSeconds
        self.dateReviewIssue = dateReviewIssue
        self.alternativeDate = alternativeDate
        self.cameraModel = cameraModel
    }

    public static let unknown = ResolvedMediaDate(
        date: nil,
        source: .unknown,
        confidence: .unknown
    )

    public func applying(_ override: ReviewOverride?) -> ResolvedMediaDate {
        guard let override else {
            return self
        }
        guard let captureDate = override.captureDate else {
            guard override.dateConflictAccepted, override.keepsChosenDate(against: alternativeDate) else {
                return self
            }
            // The user kept the chosen date: the date, its source, and its
            // bucket stay exactly as resolved; only the review warning goes.
            var kept = self
            kept.dateReviewIssue = nil
            kept.alternativeDate = nil
            return kept
        }
        // A user-entered date carries no timezone, so it buckets by its UTC day,
        // unless a batch correction stored the offset the item should bucket under.
        return ResolvedMediaDate(
            date: captureDate,
            source: .userOverride,
            confidence: .high,
            bucketTimeZoneOffsetSeconds: override.bucketTimeZoneOffsetSeconds,
            cameraModel: cameraModel
        )
    }
}

public struct DateReviewAlternative: Equatable, Codable, Sendable {
    public var date: Date
    public var source: DateResolutionSource

    public init(date: Date, source: DateResolutionSource) {
        self.date = date
        self.source = source
    }
}

/// The calendar day a review row is filed under, independent of the Mac's time zone.
///
/// The planner buckets every date by its UTC day unless an offset is known. A date the
/// user entered has none (a camera-clock correction keeps the photo's offset), so it is
/// stored, shown and picked as "midnight UTC of the day on the row": all three then
/// agree on the same day in any zone.
public enum ReviewDateDay {
    /// The zone whose calendar day the planner uses for a date from `source`.
    public static func bucketTimeZone(
        for source: DateResolutionSource,
        bucketTimeZoneOffsetSeconds: Int?
    ) -> TimeZone {
        let utc = TimeZone(secondsFromGMT: 0)!
        // Filename dates are midnight UTC. Any other date, a camera-clock correction
        // included, is filed under its offset when it has one.
        if source == .filename {
            return utc
        }
        if let offset = bucketTimeZoneOffsetSeconds, let zone = TimeZone(secondsFromGMT: offset) {
            return zone
        }
        return utc
    }

    /// Midnight UTC of `date`'s calendar day in `timeZone`.
    public static func utcMidnight(of date: Date, in timeZone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return utcCalendar.date(from: parts) ?? date
    }

    /// Midnight UTC of the day a row with this date is filed under (and shown as).
    public static func utcMidnight(
        of date: Date,
        source: DateResolutionSource,
        bucketTimeZoneOffsetSeconds: Int? = nil
    ) -> Date {
        utcMidnight(
            of: date,
            in: bucketTimeZone(for: source, bucketTimeZoneOffsetSeconds: bucketTimeZoneOffsetSeconds)
        )
    }
}

public enum EventSuggestionMode: String, Codable, Sendable, CaseIterable {
    case off
    case suggest
}

public enum EventSuggestionSource: String, Codable, Sendable {
    case sourceFolder
    case timeCluster
    case userOverride
}

public struct EventSuggestion: Equatable, Codable, Sendable {
    public var groupID: String
    public var suggestedName: String?
    public var source: EventSuggestionSource
    public var confidence: DateResolutionConfidence

    public init(
        groupID: String,
        suggestedName: String?,
        source: EventSuggestionSource,
        confidence: DateResolutionConfidence
    ) {
        self.groupID = groupID
        self.suggestedName = suggestedName
        self.source = source
        self.confidence = confidence
    }
}

public struct EventSuggestionCandidate: Equatable, Sendable {
    public var sourcePath: String
    public var sourceRoot: String
    public var capturedAt: Date
    public var dateBucket: String

    public init(
        sourcePath: String,
        sourceRoot: String,
        capturedAt: Date,
        dateBucket: String
    ) {
        self.sourcePath = sourcePath
        self.sourceRoot = sourceRoot
        self.capturedAt = capturedAt
        self.dateBucket = dateBucket
    }
}

public enum PreviewReviewStatus: String, Codable, Sendable, CaseIterable {
    case ready
    case alreadyInDestination
    case duplicate
    case hashError

    public var title: String {
        switch self {
        case .ready:
            return "Ready"
        case .alreadyInDestination:
            return "Already There"
        case .duplicate:
            return "Exact Copy"
        case .hashError:
            return "Needs Attention"
        }
    }
}

public enum PreviewReviewIssueKind: String, Codable, Sendable, CaseIterable {
    case unknownDate
    case lowConfidenceDate
    case conflictingDates
    case duplicate
    case alreadyInDestination
    case hashError

    public var title: String {
        switch self {
        case .unknownDate:
            return "Unknown date"
        case .lowConfidenceDate:
            return "Low confidence date"
        case .conflictingDates:
            return "Conflicting dates"
        case .duplicate:
            return "Exact Copy"
        case .alreadyInDestination:
            return "Already There"
        case .hashError:
            return "Could not read file"
        }
    }
}

public struct PreviewReviewItem: Identifiable, Equatable, Codable, Sendable {
    public var sourcePath: String
    public var identityRawValue: String?
    public var resolvedDate: Date?
    public var dateSource: DateResolutionSource
    public var dateConfidence: DateResolutionConfidence
    public var plannedDestinationPath: String?
    public var status: PreviewReviewStatus
    public var issues: [PreviewReviewIssueKind]
    public var eventSuggestion: EventSuggestion?
    public var acceptedEventName: String?
    public var alternativeDate: DateReviewAlternative?
    /// `true` once the user kept the chosen date on a row flagged with
    /// conflicting dates; otherwise `nil` (never `false`), so rows persisted by
    /// older versions decode unchanged.
    public var dateConflictAccepted: Bool?
    /// Where the alternative the user kept the chosen date against came from
    /// (`ReviewOverride.dateConflictAcceptedSource`). `nil` for rows without an
    /// accepted conflict and for rows persisted by older versions.
    public var dateConflictAcceptedSource: DateResolutionSource?
    /// A date chosen from a Takeout offer applies only to this path.
    public var dateIsItemSpecific: Bool?
    /// UTC offset (seconds) of the EXIF timestamp behind `resolvedDate`, when it
    /// carried one. Lets the review UI show the calendar day the file buckets
    /// into rather than the viewer's local day. `nil` when unknown or for rows
    /// persisted by older versions.
    public var bucketTimeZoneOffsetSeconds: Int?
    /// The camera make and model read from the photo's metadata at planning;
    /// `nil` for videos, undated-by-metadata files and rows from older versions.
    public var cameraModel: String?

    public var id: String { sourcePath }

    public init(
        sourcePath: String,
        identityRawValue: String?,
        resolvedDate: Date?,
        dateSource: DateResolutionSource,
        dateConfidence: DateResolutionConfidence,
        plannedDestinationPath: String?,
        status: PreviewReviewStatus,
        issues: [PreviewReviewIssueKind],
        eventSuggestion: EventSuggestion? = nil,
        acceptedEventName: String? = nil,
        alternativeDate: DateReviewAlternative? = nil,
        dateConflictAccepted: Bool? = nil,
        dateConflictAcceptedSource: DateResolutionSource? = nil,
        dateIsItemSpecific: Bool? = nil,
        bucketTimeZoneOffsetSeconds: Int? = nil,
        cameraModel: String? = nil
    ) {
        self.sourcePath = sourcePath
        self.identityRawValue = identityRawValue
        self.resolvedDate = resolvedDate
        self.dateSource = dateSource
        self.dateConfidence = dateConfidence
        self.plannedDestinationPath = plannedDestinationPath
        self.status = status
        self.issues = issues
        self.eventSuggestion = eventSuggestion
        self.acceptedEventName = acceptedEventName
        self.alternativeDate = alternativeDate
        self.dateConflictAccepted = dateConflictAccepted
        self.dateConflictAcceptedSource = dateConflictAcceptedSource
        self.dateIsItemSpecific = dateIsItemSpecific
        self.bucketTimeZoneOffsetSeconds = bucketTimeZoneOffsetSeconds
        self.cameraModel = cameraModel
    }

    public var needsAttention: Bool {
        issues.contains(.unknownDate)
            || issues.contains(.lowConfidenceDate)
            || issues.contains(.conflictingDates)
            || issues.contains(.hashError)
    }
}

public struct PreviewReviewSummary: Equatable, Codable, Sendable {
    public var totalCount: Int
    public var readyCount: Int
    public var needsAttentionCount: Int
    public var unknownDateCount: Int
    public var lowConfidenceDateCount: Int
    public var duplicateCount: Int
    public var alreadyInDestinationCount: Int
    public var hashErrorCount: Int

    public init(items: [PreviewReviewItem]) {
        totalCount = items.count
        readyCount = items.filter { $0.status == .ready }.count
        needsAttentionCount = items.filter(\.needsAttention).count
        unknownDateCount = items.filter { $0.issues.contains(.unknownDate) }.count
        lowConfidenceDateCount = items.filter { $0.issues.contains(.lowConfidenceDate) }.count
        duplicateCount = items.filter { $0.status == .duplicate }.count
        alreadyInDestinationCount = items.filter { $0.status == .alreadyInDestination }.count
        hashErrorCount = items.filter { $0.status == .hashError }.count
    }

    public init(
        totalCount: Int = 0,
        readyCount: Int = 0,
        needsAttentionCount: Int = 0,
        unknownDateCount: Int = 0,
        lowConfidenceDateCount: Int = 0,
        duplicateCount: Int = 0,
        alreadyInDestinationCount: Int = 0,
        hashErrorCount: Int = 0
    ) {
        self.totalCount = totalCount
        self.readyCount = readyCount
        self.needsAttentionCount = needsAttentionCount
        self.unknownDateCount = unknownDateCount
        self.lowConfidenceDateCount = lowConfidenceDateCount
        self.duplicateCount = duplicateCount
        self.alreadyInDestinationCount = alreadyInDestinationCount
        self.hashErrorCount = hashErrorCount
    }
}

public struct ReviewOverride: Equatable, Codable, Sendable {
    public var identity: FileIdentity
    public var sourcePath: String
    public var captureDate: Date?
    /// True for a Takeout choice, which must never be inherited by another path.
    public var dateIsItemSpecific: Bool
    public var eventName: String?
    /// The user kept the chosen date on a row flagged with conflicting dates.
    /// Clears the warning only; it never changes the date or the destination.
    public var dateConflictAccepted: Bool
    /// The source of the alternative date the user kept the chosen date
    /// against. The kept decision hides only an alternative from that source,
    /// so an old Keep on a filename conflict never hides a later Google Takeout
    /// offer. `nil` on a decision saved before this was recorded: it applies to
    /// every alternative except a Takeout one.
    public var dateConflictAcceptedSource: DateResolutionSource?
    public var updatedAt: Date
    /// UTC offset (seconds) the capture date buckets under; nil buckets by the UTC day.
    public var bucketTimeZoneOffsetSeconds: Int?
    /// The camera-clock batch that wrote this row; nil for every hand-made row.
    public var batchID: UUID?

    public init(
        identity: FileIdentity,
        sourcePath: String,
        captureDate: Date? = nil,
        dateIsItemSpecific: Bool = false,
        eventName: String? = nil,
        dateConflictAccepted: Bool = false,
        dateConflictAcceptedSource: DateResolutionSource? = nil,
        updatedAt: Date = Date(),
        bucketTimeZoneOffsetSeconds: Int? = nil,
        batchID: UUID? = nil
    ) {
        self.identity = identity
        self.sourcePath = sourcePath
        self.captureDate = captureDate
        self.dateIsItemSpecific = dateIsItemSpecific
        self.eventName = Self.normalizedEventName(eventName)
        self.dateConflictAccepted = dateConflictAccepted
        self.dateConflictAcceptedSource = dateConflictAccepted ? dateConflictAcceptedSource : nil
        self.updatedAt = updatedAt
        self.bucketTimeZoneOffsetSeconds = bucketTimeZoneOffsetSeconds
        self.batchID = batchID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        identity = try container.decode(FileIdentity.self, forKey: .identity)
        sourcePath = try container.decode(String.self, forKey: .sourcePath)
        captureDate = try container.decodeIfPresent(Date.self, forKey: .captureDate)
        dateIsItemSpecific = try container.decodeIfPresent(Bool.self, forKey: .dateIsItemSpecific) ?? false
        eventName = try container.decodeIfPresent(String.self, forKey: .eventName)
        dateConflictAccepted = try container.decodeIfPresent(Bool.self, forKey: .dateConflictAccepted) ?? false
        dateConflictAcceptedSource = try container.decodeIfPresent(DateResolutionSource.self, forKey: .dateConflictAcceptedSource)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        bucketTimeZoneOffsetSeconds = try container.decodeIfPresent(Int.self, forKey: .bucketTimeZoneOffsetSeconds)
        batchID = try container.decodeIfPresent(UUID.self, forKey: .batchID)
    }

    /// Whether a kept-date decision applies to `alternative`: the one it was
    /// made against, or, for a decision that recorded no source, any
    /// alternative that is not a Takeout offer. With no alternative there is
    /// nothing to keep the date against, so it applies (as it always has).
    public func keepsChosenDate(against alternative: DateReviewAlternative?) -> Bool {
        guard dateConflictAccepted else { return false }
        guard let alternative else { return true }
        guard let accepted = dateConflictAcceptedSource else {
            return alternative.source != .takeoutMetadata
        }
        return alternative.source == accepted
    }

    public static func normalizedEventName(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

public enum EventSuggestionEngine {
    public static let defaultGapSeconds: TimeInterval = 8 * 60 * 60

    /// `chosenFolders` are the folders behind a staged source. Like the source
    /// root, none of them is ever offered as an event name.
    public static func suggestions(
        for candidates: [EventSuggestionCandidate],
        gapSeconds: TimeInterval = defaultGapSeconds,
        chosenFolders: [String] = []
    ) -> [String: EventSuggestion] {
        guard !candidates.isEmpty else { return [:] }

        let grouped = Dictionary(grouping: candidates) { $0.dateBucket }
        var suggestionsByPath: [String: EventSuggestion] = [:]
        let chosen = Set(chosenFolders.map(standardizedDirectoryPath))

        for dateBucket in grouped.keys.sorted() {
            let sorted = (grouped[dateBucket] ?? []).sorted {
                if $0.capturedAt == $1.capturedAt {
                    return $0.sourcePath < $1.sourcePath
                }
                return $0.capturedAt < $1.capturedAt
            }

            var clusters: [[EventSuggestionCandidate]] = []
            for candidate in sorted {
                guard var current = clusters.popLast() else {
                    clusters.append([candidate])
                    continue
                }

                let previous = current[current.count - 1]
                if candidate.capturedAt.timeIntervalSince(previous.capturedAt) > gapSeconds {
                    clusters.append(current)
                    clusters.append([candidate])
                } else {
                    current.append(candidate)
                    clusters.append(current)
                }
            }

            for (index, cluster) in clusters.enumerated() {
                let groupID = "\(dateBucket)-\(index + 1)"
                for candidate in cluster {
                    // Only the file's own folder: the others in the cluster say
                    // nothing about where this one belongs.
                    let folderName = sourceFolderName(for: candidate, chosenFolders: chosen)
                    let suggestedName = folderName.flatMap { isGenericFolderName($0) ? nil : $0 }
                    suggestionsByPath[candidate.sourcePath] = EventSuggestion(
                        groupID: groupID,
                        suggestedName: suggestedName,
                        source: suggestedName == nil ? .timeCluster : .sourceFolder,
                        confidence: suggestedName == nil ? .low : .medium
                    )
                }
            }
        }

        return suggestionsByPath
    }

    private static func sourceFolderName(
        for candidate: EventSuggestionCandidate,
        chosenFolders: Set<String>
    ) -> String? {
        let candidatePath = URL(fileURLWithPath: candidate.sourcePath).standardizedFileURL.path
        guard !chosenFolders.contains(candidatePath) else { return nil }

        let parentURL = URL(fileURLWithPath: candidate.sourcePath)
            .deletingLastPathComponent()
            .standardizedFileURL

        guard parentURL.path != standardizedDirectoryPath(candidate.sourceRoot),
              !chosenFolders.contains(parentURL.path)
        else { return nil }
        let name = parentURL.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    private static func standardizedDirectoryPath(_ path: String) -> String {
        URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
    }

    private static func isGenericFolderName(_ value: String) -> Bool {
        let name = normalizedFolderName(value)
        return genericFolderNames.contains(name) || isTakeoutYearFolderName(name)
    }

    static func isTakeoutYearFolder(named value: String) -> Bool {
        isTakeoutYearFolderName(normalizedFolderName(value))
    }

    private static func normalizedFolderName(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
            .lowercased()
    }

    /// Google Takeout's per-year folders, "Photos from 2019" and its
    /// translations (`name` is lowercased).
    private static func isTakeoutYearFolderName(_ name: String) -> Bool {
        takeoutYearFolderPrefixes.contains { prefix in
            guard name.hasPrefix(prefix) else { return false }
            let year = name.dropFirst(prefix.count)
            return year.count == 4 && year.allSatisfy { $0.isASCII && $0.isNumber }
        }
    }

    /// English, German, Spanish, Italian, French and Dutch. The Dutch export writes
    /// the apostrophe of "Foto's" as an underscore.
    private static let takeoutYearFolderPrefixes = [
        "photos from ",
        "fotos von ",
        "fotos de ",
        "foto da ",
        "photos de ",
        "foto_s van ",
    ]

    private static let genericFolderNames: Set<String> = [
        "dcim",
        "camera",
        "photos",
        "photo",
        "imports",
        "import",
        "downloads",
        "download",
        "100apple",
        "101apple",
        "102apple",
        "100media",
    ]
}
