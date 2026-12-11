import Foundation

public enum TakeoutSidecarForm: String, Codable, Sendable {
    case fullName            // B == M                                   name.ext.json
    case supplementalName    // B == M + ".supplemental-metadata"        name.ext.supplemental-metadata.json
    case shortenedName       // observed truncation, confirmed by title
}

public struct TakeoutSidecarMatch: Equatable, Sendable {
    public let jsonPath: String
    public let mediaPath: String
    public let form: TakeoutSidecarForm
    /// Text appended to the owner's destination file name (D-TKO-15):
    /// ".supplemental-metadata.json" for supplementalName, and for shortenedName
    /// when B is longer than M (the cut fell inside the suffix); ".json" for
    /// fullName, and for shortenedName when B is not longer than M (a cut name
    /// cannot be told from a legacy one, so it takes the plain form).
    public let destinationSuffix: String
    public let photoTaken: Date?            // nil when the date was rejected (C-02)
}

public struct TakeoutResolution: Equatable, Sendable {
    public var matches: [TakeoutSidecarMatch] = []             // sorted by jsonPath
    public var ambiguous: [UnresolvedCompanion] = []           // reason .multipleOwners, sorted
    public var unmatched: [String] = []                        // candidate .json paths with no photo, sorted
    /// Exact-name sidecars of a photo that could not be read (permission, I/O,
    /// larger than 1 MiB, not a regular file), sorted. Not a verdict on the
    /// file: the pairing is unknown, so it is left out and said so.
    public var unreadable: [String] = []
    /// Photo path to its Takeout date. Keyed by the photo's full path, so two
    /// photos with the same name in different folders stay apart.
    public var datesByMedia: [String: Date] = [:]
    /// Photo paths whose sidecars do not give one agreed date.
    public var disagreeingMedia: Set<String> = []
    public var rejectedDateCount: Int = 0

    /// The `.json` files the Copy Summary lists as left out of the copy: those
    /// that belong to no photo, and exact-name sidecars that could not be read
    /// ("Could not read file"). An ambiguous sidecar is not here: it is
    /// reported once, as a companion that was not copied
    /// (`CompanionResolver.merging`), so each file found has one outcome
    /// (INV-30).
    public var leftOutExclusions: [RunExcludedItem] {
        unmatched.map { RunExcludedItem(path: $0, reason: .unsupportedType) }
            + unreadable.map { RunExcludedItem(path: $0, reason: .attributesUnreadable) }
    }
}

/// Pairs Google Takeout `.json` files with the one photo or video each belongs
/// to. All names are compared case-insensitively over their NFC form, in the
/// same folder only. The shortened-name form is observed in real exports, not
/// documented by Google, so no length limit is built in: a shortened name is
/// confirmed by the file name recorded inside the `.json`.
public enum TakeoutSidecarResolver {
    static let jsonExtension = ".json"
    static let supplementalSuffix = ".supplemental-metadata"

    private enum Outcome {
        case matched(TakeoutSidecarMatch, dateRejected: Bool)
        case ambiguous
        case unmatched
        case unreadable
    }

    /// One folder's photos by normalized file name.
    private typealias DirectoryIndex = [String: [String]]

    public static func resolve(
        candidatePaths: [String],
        mediaPaths: [String],
        reader: any TakeoutSidecarReading,
        scanDate: Date,
        isCancelled: @Sendable () -> Bool
    ) throws -> TakeoutResolution {
        // Index once: folder, then normalized file name, to the photo paths
        // with that name (more than one only on a case-sensitive volume).
        var index: [String: DirectoryIndex] = [:]
        for path in Set(mediaPaths).sorted() {
            let (directory, fileName) = split(path)
            index[directory, default: [:]][normalized(fileName), default: []].append(path)
        }

        var resolution = TakeoutResolution()
        for candidate in Set(candidatePaths).sorted() {
            if isCancelled() {
                throw CancellationError()
            }
            switch classify(candidate, index: index, reader: reader, scanDate: scanDate) {
            case let .matched(match, dateRejected):
                resolution.matches.append(match)
                if dateRejected {
                    resolution.rejectedDateCount += 1
                }
            case .ambiguous:
                resolution.ambiguous.append(UnresolvedCompanion(sourcePath: candidate, reason: .multipleOwners))
            case .unmatched:
                resolution.unmatched.append(candidate)
            case .unreadable:
                resolution.unreadable.append(candidate)
            }
        }
        if isCancelled() {
            throw CancellationError()
        }

        assignDates(to: &resolution)
        return resolution
    }

    // MARK: - Pairing

    private static func classify(
        _ candidate: String,
        index: [String: DirectoryIndex],
        reader: any TakeoutSidecarReading,
        scanDate: Date
    ) -> Outcome {
        let (directory, fileName) = split(candidate)
        let normalizedName = normalized(fileName)
        guard normalizedName.hasSuffix(jsonExtension) else { return .unmatched }
        let base = String(normalizedName.dropLast(jsonExtension.count))
        // No photo in this folder: nothing to pair, nothing to read.
        guard !base.isEmpty, let photosByName = index[directory] else { return .unmatched }

        if let exact = exactMatch(base: base, photosByName: photosByName) {
            let info: TakeoutSidecarInfo
            switch reader.read(path: candidate, scanDate: scanDate) {
            case let .success(read):
                info = read
            case let .failure(rejection):
                // The name pairs it with a photo, so a read failure is worth
                // saying; a file that was read and is not Google-shaped is not.
                switch rejection {
                case .unreadable, .tooLarge, .notRegularFile: return .unreadable
                case .notJSON, .notGoogleShaped: return .unmatched
                }
            }
            // A recorded title that names a different file disqualifies the
            // pairing; an absent or empty title does not.
            if let title = info.title, !title.isEmpty, normalized(title) != exact.mediaName {
                return .unmatched
            }
            return outcome(
                candidate: candidate, photos: exact.photos, form: exact.form,
                destinationSuffix: exact.form == .fullName ? jsonExtension : supplementalSuffix + jsonExtension,
                info: info
            )
        }

        // Shortened name: only the title recorded inside the file can name the photo.
        guard case let .success(info) = reader.read(path: candidate, scanDate: scanDate),
              let title = info.title, !title.isEmpty else {
            return .unmatched
        }
        let mediaName = normalized(title)
        guard let photos = photosByName[mediaName], !photos.isEmpty,
              isStrictPrefix(base, of: mediaName + supplementalSuffix) else {
            return .unmatched
        }
        let cutInsideSuffix = base.unicodeScalars.count > mediaName.unicodeScalars.count
        return outcome(
            candidate: candidate, photos: photos, form: .shortenedName,
            destinationSuffix: cutInsideSuffix ? supplementalSuffix + jsonExtension : jsonExtension,
            info: info
        )
    }

    private static func exactMatch(
        base: String,
        photosByName: DirectoryIndex
    ) -> (photos: [String], form: TakeoutSidecarForm, mediaName: String)? {
        if let photos = photosByName[base] {
            return (photos, .fullName, base)
        }
        if base.hasSuffix(supplementalSuffix) {
            let mediaName = String(base.dropLast(supplementalSuffix.count))
            if let photos = photosByName[mediaName] {
                return (photos, .supplementalName, mediaName)
            }
        }
        return nil
    }

    private static func outcome(
        candidate: String,
        photos: [String],
        form: TakeoutSidecarForm,
        destinationSuffix: String,
        info: TakeoutSidecarInfo
    ) -> Outcome {
        guard photos.count == 1, let photo = photos.first else {
            return .ambiguous
        }
        return .matched(
            TakeoutSidecarMatch(
                jsonPath: candidate,
                mediaPath: photo,
                form: form,
                destinationSuffix: destinationSuffix,
                photoTaken: info.photoTaken
            ),
            dateRejected: info.dateRejected
        )
    }

    // MARK: - Dates

    /// A photo gets a date only when every one of its sidecars has a usable
    /// date and they agree to the second. Sidecars that give different or
    /// partly unusable dates mark the photo as disagreeing.
    private static func assignDates(to resolution: inout TakeoutResolution) {
        var matchesByMedia: [String: [TakeoutSidecarMatch]] = [:]
        for match in resolution.matches {
            matchesByMedia[match.mediaPath, default: []].append(match)
        }
        for (media, group) in matchesByMedia {
            let dates = group.compactMap(\.photoTaken)
            if dates.count == group.count, let first = dates.first {
                let second = wholeSecond(first)
                if dates.allSatisfy({ wholeSecond($0) == second }) {
                    resolution.datesByMedia[media] = first
                } else {
                    resolution.disagreeingMedia.insert(media)
                }
            } else if group.count > 1, !dates.isEmpty {
                resolution.disagreeingMedia.insert(media)
            }
        }
    }

    private static func wholeSecond(_ date: Date) -> Int64 {
        Int64(date.timeIntervalSince1970.rounded(.down))
    }

    // MARK: - Names

    private static func split(_ path: String) -> (directory: String, fileName: String) {
        guard let slash = path.lastIndex(of: "/") else { return ("", path) }
        return (String(path[..<slash]), String(path[path.index(after: slash)...]))
    }

    private static func normalized(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// `prefix` is a non-empty, shorter, leading run of `whole`, compared by
    /// Unicode scalar so a cut between a letter and its accent still counts.
    private static func isStrictPrefix(_ prefix: String, of whole: String) -> Bool {
        let cut = prefix.unicodeScalars
        let full = whole.unicodeScalars
        return !cut.isEmpty && cut.count < full.count && full.starts(with: cut)
    }
}
