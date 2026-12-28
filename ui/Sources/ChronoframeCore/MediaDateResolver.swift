import Foundation
import ImageIO

public enum MediaLibraryRules {
    public static let photoExtensions: Set<String> = [
        ".jpg", ".jpeg", ".heic", ".png", ".gif", ".bmp", ".tiff", ".tif",
        ".dng", ".nef", ".cr2", ".cr3", ".arw", ".raf", ".orf", ".rw2",
    ]

    public static let videoExtensions: Set<String> = [
        ".mov", ".mp4", ".m4v", ".avi", ".mkv", ".wmv", ".3gp",
    ]

    public static let allExtensions = photoExtensions.union(videoExtensions)

    public static let companionExtensions: Set<String> = [".xmp", ".aae"]

    public static let skippedFilenames: Set<String> = [
        "run_organize.sh", "run_new_folder.sh", "reorganize_structure.sh",
        "profiles.yaml", "README.md",
    ]

    public static func normalizedExtension(for path: String) -> String {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        return ext.isEmpty ? "" : ".\(ext)"
    }

    public static func isPhotoFile(path: String) -> Bool {
        photoExtensions.contains(normalizedExtension(for: path))
    }

    public static func isVideoFile(path: String) -> Bool {
        videoExtensions.contains(normalizedExtension(for: path))
    }

    public static func isSupportedMediaFile(path: String) -> Bool {
        allExtensions.contains(normalizedExtension(for: path))
    }

    public static func isCompanionFile(path: String) -> Bool {
        companionExtensions.contains(normalizedExtension(for: path))
    }

    /// A `.json` file that discovery hands to the Takeout matcher instead of
    /// listing it as unsupported. Not a companion extension (D-TKO-20).
    public static func isTakeoutSidecarCandidate(path: String) -> Bool {
        normalizedExtension(for: path) == ".json"
    }

    /// Files copied beside their photo: `.xmp`, `.aae` and a matched Takeout `.json`.
    public static func isCopiedCompanionFile(path: String) -> Bool {
        isCompanionFile(path: path) || isTakeoutSidecarCandidate(path: path)
    }

    public static func shouldSkipDiscoveredFile(named name: String) -> Bool {
        name.hasPrefix(".") || skippedFilenames.contains(name)
    }
}

public enum FilenameDateParser {
    public static func parse(from path: String) -> Date? {
        let filename = URL(fileURLWithPath: path).lastPathComponent

        for pattern in patterns {
            let searchRange = NSRange(filename.startIndex..<filename.endIndex, in: filename)
            guard let match = pattern.firstMatch(in: filename, range: searchRange) else {
                continue
            }

            let rawDate: String?
            if match.numberOfRanges > 3,
               let yearRange = Range(match.range(at: 1), in: filename),
               let monthRange = Range(match.range(at: 2), in: filename),
               let dayRange = Range(match.range(at: 3), in: filename) {
                rawDate = "\(filename[yearRange])\(filename[monthRange])\(filename[dayRange])"
            } else if let range = Range(match.range(at: 1), in: filename) {
                rawDate = String(filename[range])
            } else {
                rawDate = nil
            }

            guard let rawDate, let date = parseYYYYMMDD(rawDate) else { continue }

            return date
        }

        return nil
    }

    private static func parseYYYYMMDD(_ rawValue: String) -> Date? {
        guard rawValue.count == 8 else { return nil }

        guard
            let year = Int(rawValue.prefix(4)),
            let month = Int(rawValue.dropFirst(4).prefix(2)),
            let day = Int(rawValue.suffix(2)),
            (1900...2100).contains(year)
        else {
            return nil
        }

        var components = DateComponents()
        components.calendar = calendar
        components.timeZone = TimeZone(secondsFromGMT: 0)
        components.year = year
        components.month = month
        components.day = day
        guard let date = components.date else {
            return nil
        }

        let resolved = calendar.dateComponents(in: TimeZone(secondsFromGMT: 0)!, from: date)
        guard
            resolved.year == year,
            resolved.month == month,
            resolved.day == day
        else {
            return nil
        }

        return date
    }

    private static let calendar = Calendar(identifier: .gregorian)

    private static let patterns: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?:IMG|VID|PANO|BURST|MVIMG|PXL)_(\d{8})[_-]\d{6}"#),
        try! NSRegularExpression(pattern: #"^(?:IMG|VID)-(\d{8})-WA\d+"#),
        try! NSRegularExpression(pattern: #"^(\d{8})[_-]\d{6}"#),
        try! NSRegularExpression(pattern: #"(\d{4})-(\d{2})-(\d{2})"#),
        try! NSRegularExpression(pattern: #"_(\d{8})_"#),
    ]
}

public enum DateClassification {
    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    public static func isUnknown(_ date: Date) -> Bool {
        utcCalendar.component(.year, from: date) < 1900
    }

    public static func bucket(
        for date: Date?,
        timeZoneOffsetSeconds: Int? = nil,
        namingRules: PlannerNamingRules = .chronoframeDefault
    ) -> String {
        guard let date else {
            return namingRules.unknownDateDirectoryName
        }
        // Offset-less dates keep the historical UTC-day formatter byte-for-byte.
        // An offset-bearing EXIF date buckets by its day in that offset's
        // timezone, so a `02:00 +05:00` shot files under its local day.
        guard let timeZoneOffsetSeconds,
              let timeZone = TimeZone(secondsFromGMT: timeZoneOffsetSeconds) else {
            guard !isUnknown(date) else {
                return namingRules.unknownDateDirectoryName
            }
            return dayFormatter.string(from: date)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = components.year,
              let month = components.month,
              let day = components.day else {
            return isUnknown(date) ? namingRules.unknownDateDirectoryName : dayFormatter.string(from: date)
        }
        guard year >= 1900 else {
            return namingRules.unknownDateDirectoryName
        }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

/// A photo-metadata capture date plus, when the EXIF timestamp carried an
/// explicit UTC offset, that offset in seconds. The `date` is always a true
/// UTC instant; `bucketTimeZoneOffsetSeconds` only steers date-folder
/// bucketing (local-day vs UTC-day).
public struct PhotoMetadataDate: Equatable, Sendable {
    public var date: Date
    public var bucketTimeZoneOffsetSeconds: Int?
    /// The camera's make and model from the photo's TIFF properties, normalised
    /// by `CameraModelName`. `nil` for videos and for any date that did not
    /// come from a photo's metadata.
    public var cameraModel: String? = nil

    public init(date: Date, bucketTimeZoneOffsetSeconds: Int? = nil, cameraModel: String? = nil) {
        self.date = date
        self.bucketTimeZoneOffsetSeconds = bucketTimeZoneOffsetSeconds
        self.cameraModel = cameraModel
    }
}

/// Builds the one display name a photo's camera is grouped under.
public enum CameraModelName {
    /// Trims and collapses whitespace. `nil` when the model is empty (a make
    /// alone names no camera). The result is the model alone when it already
    /// starts with the make, or with the make's first word as a whole word
    /// ("NIKON CORPORATION" and "NIKON Z 6"), case-insensitively; otherwise
    /// `"<make> <model>"`.
    public static func normalize(make: String?, model: String?) -> String? {
        guard let model = collapsed(model), !model.isEmpty else { return nil }
        guard let make = collapsed(make), !make.isEmpty else { return model }
        let lowercasedModel = model.lowercased()
        let lowercasedMake = make.lowercased()
        if lowercasedModel.hasPrefix(lowercasedMake)
            || lowercasedModel.split(separator: " ").first == lowercasedMake.split(separator: " ").first {
            return model
        }
        return "\(make) \(model)"
    }

    private static func collapsed(_ value: String?) -> String? {
        value?
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }
}

public protocol MediaMetadataDateReading: Sendable {
    func photoMetadataDate(at url: URL) -> Date?
    /// Like `photoMetadataDate`, but also surfaces the EXIF UTC offset when the
    /// timestamp carried one, so bucketing can file the photo under its local
    /// calendar day. Defaulted to wrap `photoMetadataDate` (offset `nil`), so
    /// existing readers and test doubles need not implement it.
    func photoMetadataResolvedDate(at url: URL) -> PhotoMetadataDate?
    func videoMetadataResolvedDate(at url: URL, isCancelled: @escaping @Sendable () -> Bool) -> PhotoMetadataDate?
    func fileSystemCreationDate(at url: URL) -> Date?
    func fileSystemModificationDate(at url: URL) -> Date?
}

public extension MediaMetadataDateReading {
    func videoMetadataResolvedDate(at url: URL, isCancelled: @escaping @Sendable () -> Bool) -> PhotoMetadataDate? { nil }
    func photoMetadataResolvedDate(at url: URL) -> PhotoMetadataDate? {
        photoMetadataDate(at: url).map { PhotoMetadataDate(date: $0, bucketTimeZoneOffsetSeconds: nil) }
    }
}

public struct NativeMediaMetadataDateReader: MediaMetadataDateReading {
    public init() {}

    public func videoMetadataResolvedDate(at url: URL, isCancelled: @escaping @Sendable () -> Bool) -> PhotoMetadataDate? {
        guard MediaLibraryRules.isVideoFile(path: url.path) else { return nil }
        return VideoMetadataDateReader.read(at: url, isCancelled: isCancelled)
    }

    public func photoMetadataDate(at url: URL) -> Date? {
        photoMetadataResolvedDate(at: url)?.date
    }

    public func photoMetadataResolvedDate(at url: URL) -> PhotoMetadataDate? {
        guard MediaLibraryRules.isPhotoFile(path: url.path) else {
            return nil
        }

        guard
            let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else {
            return nil
        }

        if
            let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
            let rawValue = exif[kCGImagePropertyExifDateTimeOriginal] as? String,
            var parsed = Self.parseImagePropertyDateWithOffset(
                rawValue,
                offset: exif[kCGImagePropertyExifOffsetTimeOriginal] as? String
            )
        {
            parsed.cameraModel = Self.cameraModel(from: properties)
            return parsed
        }

        if
            let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
            let rawValue = tiff[kCGImagePropertyTIFFDateTime] as? String,
            let parsed = Self.parseImagePropertyDate(rawValue)
        {
            return PhotoMetadataDate(
                date: parsed,
                bucketTimeZoneOffsetSeconds: nil,
                cameraModel: Self.cameraModel(from: properties)
            )
        }

        return nil
    }

    private static func cameraModel(from properties: [CFString: Any]) -> String? {
        guard let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] else { return nil }
        return CameraModelName.normalize(
            make: tiff[kCGImagePropertyTIFFMake] as? String,
            model: tiff[kCGImagePropertyTIFFModel] as? String
        )
    }

    public func fileSystemCreationDate(at url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
    }

    public func fileSystemModificationDate(at url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    static func parseImagePropertyDate(_ rawValue: String, offset: String? = nil) -> Date? {
        parseImagePropertyDateWithOffset(rawValue, offset: offset)?.date
    }

    /// Parse an EXIF/TIFF timestamp, retaining the UTC offset (in seconds) when
    /// the timestamp carried one and parsed successfully against an
    /// offset-aware formatter. Offset-less timestamps yield a `nil` offset and
    /// continue to be read as UTC wall-clock.
    static func parseImagePropertyDateWithOffset(_ rawValue: String, offset: String? = nil) -> PhotoMetadataDate? {
        if let offset {
            let trimmedOffset = offset.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedOffset.isEmpty {
                for formatter in offsetDateFormatters {
                    if let date = formatter.date(from: "\(rawValue) \(trimmedOffset)") {
                        return PhotoMetadataDate(
                            date: date,
                            bucketTimeZoneOffsetSeconds: offsetSeconds(from: trimmedOffset)
                        )
                    }
                }
            }
        }
        for formatter in dateFormatters {
            if let date = formatter.date(from: rawValue) {
                return PhotoMetadataDate(date: date, bucketTimeZoneOffsetSeconds: nil)
            }
        }
        return nil
    }

    /// Parse an EXIF UTC-offset string (`+05:00`, `-0530`, `Z`) into seconds.
    /// Returns `nil` for malformed offsets so bucketing falls back to UTC.
    static func offsetSeconds(from raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "Z" || trimmed == "z" { return 0 }
        guard let sign = trimmed.first, sign == "+" || sign == "-" else { return nil }
        let tail = String(trimmed.dropFirst())
        guard tail.range(of: #"^\d{2}:?\d{2}$"#, options: .regularExpression) != nil else { return nil }
        let digits = tail.filter(\.isNumber)
        guard digits.count == 4,
              let hours = Int(digits.prefix(2)),
              let minutes = Int(digits.suffix(2)),
              hours <= 14, minutes < 60, hours < 14 || minutes == 0 else {
            return nil
        }
        let magnitude = hours * 3600 + minutes * 60
        return sign == "-" ? -magnitude : magnitude
    }

    private static var dateFormatters: [DateFormatter] {
        [
            Self.exifFormatter,
            Self.isoLikeFormatter,
        ]
    }

    private static var offsetDateFormatters: [DateFormatter] {
        [
            Self.exifOffsetFormatter,
            Self.isoLikeOffsetFormatter,
        ]
    }

    private static let exifFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter
    }()

    private static let isoLikeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private static let exifOffsetFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss XXX"
        return formatter
    }()

    private static let isoLikeOffsetFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss XXX"
        return formatter
    }()
}

public struct FileDateResolver: Sendable {
    public var metadataReader: any MediaMetadataDateReading
    public var scanDateProvider: @Sendable () -> Date

    public init(
        metadataReader: any MediaMetadataDateReading = NativeMediaMetadataDateReader(),
        scanDateProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.metadataReader = metadataReader
        self.scanDateProvider = scanDateProvider
    }

    public func resolveDate(for path: String) -> Date? {
        resolveResolvedDate(for: path).date
    }

    public func resolveResolvedDate(for path: String, isCancelled: @escaping @Sendable () -> Bool = { false }) -> ResolvedMediaDate {
        resolveResolvedDate(for: path, precomputedPhotoMetadataDate: nil, shouldReadPhotoMetadata: true, isCancelled: isCancelled)
    }

    /// Photos staging has synthetic filesystem dates. Its caller supplies
    /// the asset date separately and disables filesystem fallback entirely.
    public func resolveCaptureDate(for path: String, isCancelled: @escaping @Sendable () -> Bool = { false }) -> ResolvedMediaDate {
        resolveResolvedDate(for: path, precomputedPhotoMetadataDate: nil, shouldReadPhotoMetadata: true,
                            allowFileSystemDates: false, isCancelled: isCancelled)
    }

    func resolveDate(for path: String, precomputedPhotoMetadataDate: Date?) -> Date? {
        resolveResolvedDate(
            for: path,
            precomputedPhotoMetadataDate: precomputedPhotoMetadataDate,
            shouldReadPhotoMetadata: !(metadataReader is NativeMediaMetadataDateReader)
        ).date
    }

    func resolveResolvedDate(for path: String, precomputedPhotoMetadataDate: Date?) -> ResolvedMediaDate {
        resolveResolvedDate(
            for: path,
            precomputedPhotoMetadataDate: precomputedPhotoMetadataDate,
            shouldReadPhotoMetadata: !(metadataReader is NativeMediaMetadataDateReader)
        )
    }

    private func resolveResolvedDate(
        for path: String,
        precomputedPhotoMetadataDate: Date?,
        shouldReadPhotoMetadata: Bool,
        allowFileSystemDates: Bool = true,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) -> ResolvedMediaDate {
        let url = URL(fileURLWithPath: path)
        let filenameDate = FilenameDateParser.parse(from: path)

        if MediaLibraryRules.isPhotoFile(path: path) {
            if let precomputedPhotoMetadataDate,
               !DateClassification.isUnknown(precomputedPhotoMetadataDate) {
                return Self.addingDateReview(
                    to: ResolvedMediaDate(
                        date: precomputedPhotoMetadataDate,
                        source: .photoMetadata,
                        confidence: .high
                    ),
                    filenameDate: filenameDate,
                    scanDate: scanDateProvider()
                )
            }

            if shouldReadPhotoMetadata,
               let metadata = metadataReader.photoMetadataResolvedDate(at: url),
               !DateClassification.isUnknown(metadata.date) {
                return Self.addingDateReview(
                    to: ResolvedMediaDate(
                        date: metadata.date,
                        source: .photoMetadata,
                        confidence: .high,
                        bucketTimeZoneOffsetSeconds: metadata.bucketTimeZoneOffsetSeconds,
                        cameraModel: metadata.cameraModel
                    ),
                    filenameDate: filenameDate,
                    scanDate: scanDateProvider()
                )
            }
        }

        if MediaLibraryRules.isVideoFile(path: path),
           let metadata = metadataReader.videoMetadataResolvedDate(at: url, isCancelled: isCancelled),
           !DateClassification.isUnknown(metadata.date) {
            return Self.addingDateReview(
                to: ResolvedMediaDate(date: metadata.date, source: .videoMetadata, confidence: .high,
                                      bucketTimeZoneOffsetSeconds: metadata.bucketTimeZoneOffsetSeconds),
                filenameDate: filenameDate, scanDate: scanDateProvider()
            )
        }

        if let filenameDate {
            return ResolvedMediaDate(
                date: filenameDate,
                source: .filename,
                confidence: .medium
            )
        }

        guard allowFileSystemDates else { return .unknown }

        if let creationDate = metadataReader.fileSystemCreationDate(at: url),
           !DateClassification.isUnknown(creationDate) {
            return ResolvedMediaDate(
                date: creationDate,
                source: .fileSystemCreation,
                confidence: .low
            )
        }

        if let modificationDate = metadataReader.fileSystemModificationDate(at: url),
           !DateClassification.isUnknown(modificationDate) {
            return ResolvedMediaDate(
                date: modificationDate,
                source: .fileSystemModification,
                confidence: .low
            )
        }

        return .unknown
    }

    private static func addingDateReview(
        to resolved: ResolvedMediaDate,
        filenameDate: Date?,
        scanDate: Date
    ) -> ResolvedMediaDate {
        guard let metadataDate = resolved.date else { return resolved }
        let localWallClock = metadataDate.addingTimeInterval(TimeInterval(resolved.bucketTimeZoneOffsetSeconds ?? 0))
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = utcCalendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: localWallClock)
        // Documented reset/default timestamp: Nikon Coolpix 990 manual (photos
        // before clock setup: 2000/01/01 0:00),
        // https://cdn-10.nikon-cdn.com/pdf/manuals/coolpix/cp990rm.pdf;
        // Ricoh RDC-6000 manual (initial date/time: 2000/01/01 00:00),
        // https://www.ricoh-imaging.co.jp/english/r_dc/support/manual/pdf/rdc-6000/RDC-6000.pdf.
        let isKnownDefault = components.year == 2000 && components.month == 1 && components.day == 1
            && components.hour == 0 && components.minute == 0 && components.second == 0
        let isFuture = metadataDate.timeIntervalSince(scanDate) > 86_400
        let hasFilenameConflict: Bool
        let filenameHasDifferentDay: Bool
        if let filenameDate {
            var filenameCalendar = Calendar(identifier: .gregorian)
            filenameCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
            let metadataDay = utcCalendar.startOfDay(for: localWallClock)
            let filenameDay = filenameCalendar.startOfDay(for: filenameDate)
            let dayDifference = abs(utcCalendar.dateComponents([.day], from: metadataDay, to: filenameDay).day ?? 0)
            hasFilenameConflict = dayDifference > 1
            filenameHasDifferentDay = dayDifference > 0
        } else {
            hasFilenameConflict = false
            filenameHasDifferentDay = false
        }
        guard isKnownDefault || isFuture || hasFilenameConflict else { return resolved }

        var reviewed = resolved
        reviewed.dateReviewIssue = .conflictingDates
        if let filenameDate, filenameHasDifferentDay {
            // The filename parser has day precision; preserve that exact candidate and source.
            reviewed.alternativeDate = DateReviewAlternative(date: filenameDate, source: .filename)
        }
        return reviewed
    }
}
