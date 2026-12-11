import Darwin
import Foundation
@testable import ChronoframeCore

/// Metadata-reader double for Takeout fixtures. Photo and video capture dates
/// are keyed by file name, so results never depend on EXIF. File-system dates
/// are the export day unless a name is listed as unreadable.
struct TakeoutFixtureMetadataReader: MediaMetadataDateReading {
    var captureDates: [String: Date]
    var unreadableFileSystemNames: Set<String>
    var fileSystemDate: Date

    func photoMetadataDate(at url: URL) -> Date? {
        captureDates[url.lastPathComponent]
    }

    func videoMetadataResolvedDate(at url: URL, isCancelled: @escaping @Sendable () -> Bool) -> PhotoMetadataDate? {
        captureDates[url.lastPathComponent].map { PhotoMetadataDate(date: $0) }
    }

    func fileSystemCreationDate(at url: URL) -> Date? {
        unreadableFileSystemNames.contains(url.lastPathComponent) ? nil : fileSystemDate
    }

    func fileSystemModificationDate(at url: URL) -> Date? {
        unreadableFileSystemNames.contains(url.lastPathComponent) ? nil : fileSystemDate
    }
}

/// What a fixture tree wrote, so a test can name the exact files.
struct TakeoutFixtureFiles {
    var media: [URL] = []
    var sidecars: [URL] = []

    func url(named name: String) -> URL? {
        (media + sidecars).first { $0.lastPathComponent == name }
    }
}

/// Writes Google Takeout style folders under
/// `FileManager.default.temporaryDirectory/TKO-<uuid>/Takeout/Google Photos/`
/// and removes only that folder. Fixture ids (TF-nn) follow CONTRACTS C-11.
///
/// `observedLegacyLimit` and `observedSupplementalLimit` exist only to build
/// shortened names for fixtures; the matcher never reads them.
final class TakeoutFixtureBuilder: @unchecked Sendable {
    static let observedLegacyLimit = 46
    static let observedSupplementalLimit = 51
    static let supplementalSuffix = ".supplemental-metadata"

    static let folder2019 = "Photos from 2019"
    static let folder2020 = "Photos from 2020"
    static let albumFolder = "Trip to Lisbon"

    /// The day the export is assumed to have been made; every media file's
    /// file-system dates are set to it.
    static let exportDay = utc(2024, 11, 2, 12, 0, 0)
    /// The scan date handed to the reader and resolver in tests.
    static let scanDate = utc(2026, 12, 6, 12, 0, 0)

    static let legacyLongName = "20190712_091500_Holiday_in_the_mountains_with_family_and_friends.jpg"

    enum SidecarTitle {
        /// The photo's own file name, as Google records it.
        case mediaName
        case text(String)
        case absent
    }

    let containerURL: URL
    let takeoutURL: URL
    let googlePhotosURL: URL
    private let ownsContainer: Bool

    private(set) var mediaURLs: [URL] = []
    private(set) var sidecarURLs: [URL] = []
    private var captureDates: [String: Date] = [:]
    private var unreadableFileSystemNames: Set<String> = []
    private var mediaCounter = 0

    /// A fresh `TKO-<uuid>` folder when `existingRoot` is nil. A given root is
    /// written into and never removed (used for the smoke folder).
    init(existingRoot: URL? = nil) throws {
        let fileManager = FileManager.default
        if let existingRoot {
            containerURL = existingRoot
            ownsContainer = false
        } else {
            let temporaryPath = fileManager.temporaryDirectory.path
            let resolved = realpath(temporaryPath, nil).map { pointer -> String in
                defer { free(pointer) }
                return String(cString: pointer)
            } ?? temporaryPath
            containerURL = URL(fileURLWithPath: resolved, isDirectory: true)
                .appendingPathComponent("TKO-\(UUID().uuidString)", isDirectory: true)
            ownsContainer = true
        }
        takeoutURL = containerURL.appendingPathComponent("Takeout", isDirectory: true)
        googlePhotosURL = takeoutURL.appendingPathComponent("Google Photos", isDirectory: true)
        try fileManager.createDirectory(at: googlePhotosURL, withIntermediateDirectories: true)
    }

    /// Removes this builder's own `TKO-<uuid>` folder and nothing else.
    func remove() {
        guard ownsContainer, containerURL.lastPathComponent.hasPrefix("TKO-") else { return }
        try? FileManager.default.removeItem(at: containerURL)
    }

    var metadataReader: TakeoutFixtureMetadataReader {
        TakeoutFixtureMetadataReader(
            captureDates: captureDates,
            unreadableFileSystemNames: unreadableFileSystemNames,
            fileSystemDate: Self.exportDay
        )
    }

    var mediaPaths: [String] { mediaURLs.map(\.path) }
    var sidecarPaths: [String] { sidecarURLs.map(\.path) }

    // MARK: - Primitives

    static func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let components = DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: second
        )
        return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    func folder(_ name: String) throws -> URL {
        let url = googlePhotosURL.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Writes a small distinct media file. `metadataDate` is what the reader
    /// double reports for it (nil: no metadata date).
    @discardableResult
    func addMedia(
        _ name: String,
        in folderName: String = TakeoutFixtureBuilder.folder2019,
        metadataDate: Date? = nil,
        fileSystemDatesUnreadable: Bool = false
    ) throws -> URL {
        let url = try folder(folderName).appendingPathComponent(name)
        mediaCounter += 1
        let bytes = Data("tko-fixture-media-\(mediaCounter)-\(folderName)-\(name)\n".utf8)
        try bytes.write(to: url)
        try FileManager.default.setAttributes(
            [.creationDate: Self.exportDay, .modificationDate: Self.exportDay],
            ofItemAtPath: url.path
        )
        if let metadataDate {
            captureDates[name] = metadataDate
        }
        if fileSystemDatesUnreadable {
            unreadableFileSystemNames.insert(name)
        }
        mediaURLs.append(url)
        return url
    }

    /// Writes raw bytes as a candidate `.json` file.
    @discardableResult
    func addSidecarFile(named name: String, in directory: URL, data: Data) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        sidecarURLs.append(url)
        return url
    }

    /// A Google-shaped sidecar: `title`, `photoTakenTime` (timestamp text plus
    /// `formatted`), and an upload time and location that tests prove are
    /// ignored. `timestampText` overrides the timestamp for hostile cases;
    /// a nil `takenAt` with no override leaves `photoTakenTime` out.
    static func sidecarData(
        title: String?,
        takenAt: Date?,
        timestampText: String? = nil,
        paddingByteCount: Int = 0
    ) throws -> Data {
        var object: [String: Any] = [
            "description": "",
            "imageViews": "3",
            "creationTime": [
                "timestamp": String(Int64(exportDay.timeIntervalSince1970)),
                "formatted": "Nov 2, 2024, 12:00:00 PM UTC",
            ],
            "geoData": [
                "latitude": 38.7223,
                "longitude": -9.1393,
                "altitude": 12.0,
                "latitudeSpan": 0.0,
                "longitudeSpan": 0.0,
            ],
        ]
        if let title {
            object["title"] = title
        }
        if let timestampText {
            object["photoTakenTime"] = ["timestamp": timestampText, "formatted": "fixture"]
        } else if let takenAt {
            object["photoTakenTime"] = [
                "timestamp": String(Int64(takenAt.timeIntervalSince1970)),
                "formatted": "Fixture date, UTC",
            ]
        }
        if paddingByteCount > 0 {
            object["description"] = String(repeating: "x", count: paddingByteCount)
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// Writes `<media name><suffix>` beside `media` with a Google-shaped body.
    @discardableResult
    func sidecar(
        for media: URL,
        takenAt: Date?,
        title: SidecarTitle = .mediaName,
        suffix: String = ".json",
        timestampText: String? = nil
    ) throws -> URL {
        let recorded: String?
        switch title {
        case .mediaName: recorded = media.lastPathComponent
        case let .text(text): recorded = text
        case .absent: recorded = nil
        }
        let data = try Self.sidecarData(title: recorded, takenAt: takenAt, timestampText: timestampText)
        return try addSidecarFile(
            named: media.lastPathComponent + suffix,
            in: media.deletingLastPathComponent(),
            data: data
        )
    }

    // MARK: - Fixture trees (CONTRACTS C-11)

    /// TF-01 plain, and TF-20 when `withSidecars` is false.
    @discardableResult
    func tf01Plain(withSidecars: Bool = true) throws -> TakeoutFixtureFiles {
        var files = TakeoutFixtureFiles()
        let media = try addMedia(
            "IMG_20190603_153000.jpg",
            metadataDate: Self.utc(2019, 6, 3, 15, 30, 0)
        )
        files.media.append(media)
        if withSidecars {
            files.sidecars.append(try sidecar(for: media, takenAt: Self.utc(2019, 6, 3, 15, 30, 0)))
        }
        return files
    }

    /// TF-02 supplemental, and TF-20 when `withSidecars` is false.
    @discardableResult
    func tf02Supplemental(withSidecars: Bool = true) throws -> TakeoutFixtureFiles {
        var files = TakeoutFixtureFiles()
        let media = try addMedia("DSC_0042.jpg")
        files.media.append(media)
        if withSidecars {
            files.sidecars.append(try sidecar(
                for: media,
                takenAt: Self.utc(2018, 7, 21, 10, 0, 0),
                suffix: Self.supplementalSuffix + ".json"
            ))
        }
        return files
    }

    /// TF-03 legacy shortened: the sidecar name is the first 46 characters of
    /// the 68-character photo name plus `.json`; the title is the full name.
    @discardableResult
    func tf03LegacyShortened() throws -> TakeoutFixtureFiles {
        var files = TakeoutFixtureFiles()
        let name = Self.legacyLongName
        let media = try addMedia(name, in: Self.folder2019, metadataDate: Self.utc(2019, 7, 12, 9, 15, 0))
        files.media.append(media)
        let cutName = String(name.prefix(Self.observedLegacyLimit)) + ".json"
        files.sidecars.append(try addSidecarFile(
            named: cutName,
            in: media.deletingLastPathComponent(),
            data: Self.sidecarData(title: name, takenAt: Self.utc(2019, 7, 12, 9, 15, 0))
        ))
        return files
    }

    /// TF-04 supplemental shortened: a 40-character photo name; the cut falls
    /// inside the suffix, so the sidecar name is longer than the photo name.
    @discardableResult
    func tf04SupplementalShortened() throws -> TakeoutFixtureFiles {
        var files = TakeoutFixtureFiles()
        let stem = String(("20190801_101500_" + String(repeating: "a", count: 36)).prefix(36))
        let name = stem + ".jpg"
        let media = try addMedia(name, in: Self.folder2019, metadataDate: Self.utc(2019, 8, 1, 10, 15, 0))
        files.media.append(media)
        let cutName = String((name + Self.supplementalSuffix).prefix(Self.observedSupplementalLimit)) + ".json"
        files.sidecars.append(try addSidecarFile(
            named: cutName,
            in: media.deletingLastPathComponent(),
            data: Self.sidecarData(title: name, takenAt: Self.utc(2019, 8, 1, 10, 15, 0))
        ))
        return files
    }

    /// TF-04b supplemental, cut inside the photo name: the 68-character name
    /// from TF-03 (in the 2020 folder so both fit one tree).
    @discardableResult
    func tf04bSupplementalCutShortName() throws -> TakeoutFixtureFiles {
        var files = TakeoutFixtureFiles()
        let name = Self.legacyLongName
        let media = try addMedia(name, in: Self.folder2020, metadataDate: Self.utc(2019, 7, 12, 9, 15, 0))
        files.media.append(media)
        let cutName = String((name + Self.supplementalSuffix).prefix(Self.observedSupplementalLimit)) + ".json"
        files.sidecars.append(try addSidecarFile(
            named: cutName,
            in: media.deletingLastPathComponent(),
            data: Self.sidecarData(title: name, takenAt: Self.utc(2019, 7, 12, 9, 15, 0))
        ))
        return files
    }

    /// TF-05 shared prefix: two photos sharing their first 46 characters; one
    /// shortened sidecar names part one; a second names a photo that is not
    /// here; a third has no title.
    @discardableResult
    func tf05SharedPrefix() throws -> TakeoutFixtureFiles {
        var files = TakeoutFixtureFiles()
        let stem = "20190801_120000_Birthday_party_at_the_lake_house_part_"
        let one = stem + "one.jpg"
        let two = stem + "two.jpg"
        let missing = stem + "three.jpg"
        let taken = Self.utc(2019, 8, 1, 12, 0, 0)
        let first = try addMedia(one, in: Self.folder2019, metadataDate: taken)
        files.media.append(first)
        files.media.append(try addMedia(two, in: Self.folder2019, metadataDate: taken))
        let directory = first.deletingLastPathComponent()
        let limit = Self.observedLegacyLimit
        files.sidecars.append(try addSidecarFile(
            named: String(one.prefix(limit)) + ".json", in: directory,
            data: Self.sidecarData(title: one, takenAt: taken)
        ))
        files.sidecars.append(try addSidecarFile(
            named: String(one.prefix(limit - 2)) + ".json", in: directory,
            data: Self.sidecarData(title: missing, takenAt: taken)
        ))
        files.sidecars.append(try addSidecarFile(
            named: String(one.prefix(limit - 3)) + ".json", in: directory,
            data: Self.sidecarData(title: nil, takenAt: taken)
        ))
        return files
    }

    /// TF-06 edited copies.
    @discardableResult
    func tf06EditedCopies() throws -> TakeoutFixtureFiles {
        var files = TakeoutFixtureFiles()
        let taken = Self.utc(2019, 5, 1, 8, 0, 0)
        let original = try addMedia("IMG_1.jpg", metadataDate: taken)
        files.media.append(original)
        files.media.append(try addMedia("IMG_1-edited.jpg", metadataDate: taken))
        files.sidecars.append(try sidecar(for: original, takenAt: taken))
        files.media.append(try addMedia("IMG_3-edited.jpg", metadataDate: taken))
        files.sidecars.append(try addSidecarFile(
            named: "IMG_3.jpg.json",
            in: original.deletingLastPathComponent(),
            data: Self.sidecarData(title: "IMG_3.jpg", takenAt: taken)
        ))
        return files
    }

    /// TF-07 numbered duplicates.
    @discardableResult
    func tf07NumberedDuplicates() throws -> TakeoutFixtureFiles {
        var files = TakeoutFixtureFiles()
        let taken = Self.utc(2019, 5, 2, 8, 0, 0)
        let first = try addMedia("Photo.jpg", metadataDate: taken)
        files.media.append(first)
        files.media.append(try addMedia("Photo(1).jpg", metadataDate: taken))
        files.sidecars.append(try sidecar(for: first, takenAt: taken))
        files.sidecars.append(try addSidecarFile(
            named: "Photo.jpg(1).json",
            in: first.deletingLastPathComponent(),
            data: Self.sidecarData(title: "Photo.jpg", takenAt: taken)
        ))
        return files
    }

    /// TF-08 album and account files beside one ordinary pair.
    @discardableResult
    func tf08AlbumAndNoise() throws -> TakeoutFixtureFiles {
        var files = TakeoutFixtureFiles()
        let album = try folder(Self.albumFolder)
        let taken = Self.utc(2019, 6, 10, 10, 0, 0)
        let media = try addMedia("IMG_20190610_100000.jpg", in: Self.albumFolder, metadataDate: taken)
        files.media.append(media)
        files.sidecars.append(try sidecar(for: media, takenAt: taken))
        files.sidecars.append(try addSidecarFile(
            named: "metadata.json", in: album,
            data: Self.sidecarData(title: Self.albumFolder, takenAt: nil)
        ))
        try FileManager.default.createDirectory(at: takeoutURL, withIntermediateDirectories: true)
        for name in ["print-subscriptions.json", "shared_album_comments.json", "user-generated-memory-titles.json"] {
            files.sidecars.append(try addSidecarFile(
                named: name, in: takeoutURL,
                data: Data(#"{"items":[],"note":"account data"}"#.utf8)
            ))
        }
        return files
    }

    /// TF-09 hostile files. The symlink points at a file outside the source
    /// folder (kept inside this builder's own container).
    @discardableResult
    func tf09HostileFiles() throws -> TakeoutFixtureFiles {
        var files = TakeoutFixtureFiles()
        let taken = Self.utc(2019, 3, 3, 9, 0, 0)
        let directory = try folder(Self.folder2019)
        let fileManager = FileManager.default

        let outside = containerURL.appendingPathComponent("outside", isDirectory: true)
        try fileManager.createDirectory(at: outside, withIntermediateDirectories: true)
        let outsideTarget = outside.appendingPathComponent("target.json")
        try Self.sidecarData(title: "IMG_5.jpg", takenAt: taken).write(to: outsideTarget)

        for name in ["IMG_5", "IMG_6", "IMG_7", "IMG_8", "IMG_10", "IMG_11", "IMG_14"] {
            files.media.append(try addMedia("\(name).jpg", metadataDate: taken))
        }

        let link = directory.appendingPathComponent("IMG_5.jpg.json")
        try fileManager.createSymbolicLink(atPath: link.path, withDestinationPath: outsideTarget.path)
        sidecarURLs.append(link)
        files.sidecars.append(link)

        files.sidecars.append(try addSidecarFile(
            named: "IMG_6.jpg.json", in: directory,
            data: Self.sidecarData(title: "IMG_6.jpg", takenAt: taken, paddingByteCount: 2 * 1_048_576)
        ))
        let valid = try Self.sidecarData(title: "IMG_7.jpg", takenAt: taken)
        files.sidecars.append(try addSidecarFile(
            named: "IMG_7.jpg.json", in: directory, data: valid.prefix(valid.count / 2)
        ))
        files.sidecars.append(try addSidecarFile(
            named: "IMG_8.jpg.json", in: directory,
            data: Self.sidecarData(title: "IMG_8.jpg", takenAt: nil, timestampText: "0")
        ))
        let future = Self.scanDate.addingTimeInterval(366 * 86_400)
        files.sidecars.append(try addSidecarFile(
            named: "IMG_10.jpg.json", in: directory,
            data: Self.sidecarData(title: "IMG_10.jpg", takenAt: future)
        ))
        files.sidecars.append(try addSidecarFile(
            named: "IMG_11.jpg.json", in: directory,
            data: Self.sidecarData(title: "IMG_11.jpg", takenAt: nil)
        ))
        files.sidecars.append(try addSidecarFile(
            named: "IMG_14.jpg.json", in: directory, data: Data("[1, 2, 3]".utf8)
        ))
        return files
    }

    /// TF-10 both forms: IMG_12 agrees, IMG_13 disagrees by two days.
    @discardableResult
    func tf10BothForms() throws -> TakeoutFixtureFiles {
        var files = TakeoutFixtureFiles()
        let taken = Self.utc(2019, 9, 9, 9, 0, 0)
        let agreeing = try addMedia("IMG_12.jpg", metadataDate: taken)
        files.media.append(agreeing)
        files.sidecars.append(try sidecar(for: agreeing, takenAt: taken))
        files.sidecars.append(try sidecar(for: agreeing, takenAt: taken, suffix: Self.supplementalSuffix + ".json"))
        let disagreeing = try addMedia("IMG_13.jpg", metadataDate: taken)
        files.media.append(disagreeing)
        files.sidecars.append(try sidecar(for: disagreeing, takenAt: taken))
        files.sidecars.append(try sidecar(
            for: disagreeing,
            takenAt: taken.addingTimeInterval(2 * 86_400),
            suffix: Self.supplementalSuffix + ".json"
        ))
        return files
    }

    /// TF-11 case and Unicode: `IMG_15.JPG` with `img_15.jpg.JSON`; an NFD
    /// photo name with an NFC sidecar name.
    @discardableResult
    func tf11CaseAndUnicode() throws -> TakeoutFixtureFiles {
        var files = TakeoutFixtureFiles()
        let taken = Self.utc(2019, 10, 1, 7, 0, 0)
        let upper = try addMedia("IMG_15.JPG", metadataDate: taken)
        files.media.append(upper)
        files.sidecars.append(try addSidecarFile(
            named: "img_15.jpg.JSON", in: upper.deletingLastPathComponent(),
            data: Self.sidecarData(title: "IMG_15.JPG", takenAt: taken)
        ))
        let decomposed = "Cafe\u{301}.jpg"
        let composed = "Caf\u{E9}.jpg"
        let cafe = try addMedia(decomposed, metadataDate: taken)
        files.media.append(cafe)
        files.sidecars.append(try addSidecarFile(
            named: composed + ".json", in: cafe.deletingLastPathComponent(),
            data: Self.sidecarData(title: composed, takenAt: taken)
        ))
        return files
    }

    /// TF-12 split folders: the photo and its `.json` sit in different folders.
    @discardableResult
    func tf12SplitFolders() throws -> TakeoutFixtureFiles {
        var files = TakeoutFixtureFiles()
        let taken = Self.utc(2019, 12, 31, 23, 0, 0)
        files.media.append(try addMedia("IMG_16.jpg", in: Self.folder2019, metadataDate: taken))
        files.sidecars.append(try addSidecarFile(
            named: "IMG_16.jpg.json", in: try folder(Self.folder2020),
            data: Self.sidecarData(title: "IMG_16.jpg", takenAt: taken)
        ))
        return files
    }

    /// TF-13 video.
    @discardableResult
    func tf13Video() throws -> TakeoutFixtureFiles {
        var files = TakeoutFixtureFiles()
        let taken = Self.utc(2019, 4, 4, 14, 0, 0)
        let media = try addMedia("MVI_1.mp4", metadataDate: taken)
        files.media.append(media)
        files.sidecars.append(try sidecar(for: media, takenAt: taken))
        return files
    }

    /// TF-14 existing conflict: the metadata date is the 2000-01-01 default.
    @discardableResult
    func tf14ExistingConflict() throws -> TakeoutFixtureFiles {
        var files = TakeoutFixtureFiles()
        let media = try addMedia("IMG_20190603_160000.jpg", metadataDate: Self.utc(2000, 1, 1))
        files.media.append(media)
        files.sidecars.append(try sidecar(for: media, takenAt: Self.utc(2019, 6, 3, 16, 0, 0)))
        return files
    }

    /// TF-15 no date: no metadata date, no parsable name, unreadable
    /// file-system dates.
    @discardableResult
    func tf15NoDate() throws -> TakeoutFixtureFiles {
        var files = TakeoutFixtureFiles()
        let media = try addMedia("Scan_without_a_date.jpg", fileSystemDatesUnreadable: true)
        files.media.append(media)
        files.sidecars.append(try sidecar(for: media, takenAt: Self.utc(2017, 3, 15, 12, 0, 0)))
        return files
    }

    /// TF-16 day boundary: one photo one day off, one two days off.
    @discardableResult
    func tf16DayBoundary() throws -> TakeoutFixtureFiles {
        var files = TakeoutFixtureFiles()
        let oneDay = try addMedia("Boundary_one_day.jpg", metadataDate: Self.utc(2019, 6, 3, 23, 30, 0))
        files.media.append(oneDay)
        files.sidecars.append(try sidecar(for: oneDay, takenAt: Self.utc(2019, 6, 4, 0, 10, 0)))
        let twoDays = try addMedia("Boundary_two_days.jpg", metadataDate: Self.utc(2019, 6, 3, 12, 0, 0))
        files.media.append(twoDays)
        files.sidecars.append(try sidecar(for: twoDays, takenAt: Self.utc(2019, 6, 5, 12, 0, 0)))
        return files
    }

    /// TF-17 collision: the same name in two folders, each with a sidecar.
    @discardableResult
    func tf17Collision() throws -> TakeoutFixtureFiles {
        var files = TakeoutFixtureFiles()
        let taken = Self.utc(2019, 6, 3, 19, 0, 0)
        for folderName in [Self.folder2019, Self.folder2020] {
            let media = try addMedia("IMG_20190603_190000.jpg", in: folderName, metadataDate: taken)
            files.media.append(media)
            files.sidecars.append(try sidecar(for: media, takenAt: taken))
        }
        return files
    }

    /// TF-18 existing destination: the destination already holds the name the
    /// new sidecar would take.
    @discardableResult
    func tf18ExistingDestination(destinationRoot: URL) throws -> TakeoutFixtureFiles {
        var files = TakeoutFixtureFiles()
        let taken = Self.utc(2019, 6, 3, 20, 0, 0)
        let media = try addMedia("IMG_20190603_200000.jpg", metadataDate: taken)
        files.media.append(media)
        files.sidecars.append(try sidecar(for: media, takenAt: taken))
        let dayFolder = destinationRoot.appendingPathComponent("2019/06/03", isDirectory: true)
        try FileManager.default.createDirectory(at: dayFolder, withIntermediateDirectories: true)
        try Data("already here\n".utf8).write(to: dayFolder.appendingPathComponent("2019-06-03_001.jpg.json"))
        return files
    }

    /// TF-21 photos hints: staged files with a `.json` beside each. The hints
    /// themselves belong to the planner test.
    @discardableResult
    func tf21StagedFilesWithJSON() throws -> TakeoutFixtureFiles {
        var files = TakeoutFixtureFiles()
        let taken = Self.utc(2019, 2, 2, 2, 0, 0)
        let media = try addMedia("Staged_photo_0001.jpg", metadataDate: taken)
        files.media.append(media)
        files.sidecars.append(try sidecar(for: media, takenAt: taken))
        return files
    }

    /// TF-19 scale: paths only (no files), `photoCount` photos each with a
    /// `fullName` sidecar, spread across `folderCount` folders.
    static func scalePaths(
        root: String,
        photoCount: Int,
        folderCount: Int
    ) -> (media: [String], sidecars: [String]) {
        var media: [String] = []
        var sidecars: [String] = []
        media.reserveCapacity(photoCount)
        sidecars.reserveCapacity(photoCount)
        for index in 0..<photoCount {
            let directory = "\(root)/Photos from \(2000 + index % folderCount)"
            media.append("\(directory)/IMG_\(index).jpg")
            sidecars.append("\(directory)/IMG_\(index).jpg.json")
        }
        return (media, sidecars)
    }

    /// The nine trees the smoke folder holds (used by the final gate).
    func writeSmokeTrees() throws {
        try tf01Plain()
        try tf02Supplemental()
        try tf03LegacyShortened()
        try tf06EditedCopies()
        try tf07NumberedDuplicates()
        try tf08AlbumAndNoise()
        try tf10BothForms()
        try tf14ExistingConflict()
        try tf15NoDate()
    }

    /// Every tree except the ones that need a destination or paths only.
    func writeEveryTree(destinationRoot: URL) throws {
        try tf01Plain()
        try tf02Supplemental()
        try tf03LegacyShortened()
        try tf04SupplementalShortened()
        try tf04bSupplementalCutShortName()
        try tf05SharedPrefix()
        try tf06EditedCopies()
        try tf07NumberedDuplicates()
        try tf08AlbumAndNoise()
        try tf09HostileFiles()
        try tf10BothForms()
        try tf11CaseAndUnicode()
        try tf12SplitFolders()
        try tf13Video()
        try tf14ExistingConflict()
        try tf15NoDate()
        try tf16DayBoundary()
        try tf17Collision()
        try tf18ExistingDestination(destinationRoot: destinationRoot)
        try tf21StagedFilesWithJSON()
    }
}
