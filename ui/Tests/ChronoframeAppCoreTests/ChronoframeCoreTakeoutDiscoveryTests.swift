import Foundation
import XCTest
@testable import ChronoframeCore

final class ChronoframeCoreTakeoutDiscoveryTests: XCTestCase {
    private var temporaryDirectoryURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChronoframeCoreTakeoutDiscoveryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
        try super.tearDownWithError()
    }

    // MARK: - Routing

    func testCandidatesAreRoutedInsteadOfExcluded() throws {
        try writeFile("IMG_20240101_010101.jpg")
        try writeFile("IMG_20240101_010101.jpg.json")
        try writeFile("IMG_20240101_010101.jpg.supplemental-metadata.JSON")
        try writeFile("IMG_20240101_010101.xmp")
        try writeFile("album/metadata.json")
        try writeFile("album/VID_20240102_020202.mov")
        try writeFile("notes.txt")

        let excluded = TakeoutDiscoveryExclusions()
        let result = try MediaDiscovery.discoverMediaCompanionsAndTakeoutCandidates(
            at: temporaryDirectoryURL,
            onExcluded: { excluded.append($0) }
        )

        XCTAssertEqual(
            normalize(result.media),
            ["IMG_20240101_010101.jpg", "album/VID_20240102_020202.mov"]
        )
        XCTAssertEqual(normalize(result.companions), ["IMG_20240101_010101.xmp"])
        XCTAssertEqual(
            normalize(result.takeoutCandidates).sorted(),
            [
                "IMG_20240101_010101.jpg.json",
                "IMG_20240101_010101.jpg.supplemental-metadata.JSON",
                "album/metadata.json",
            ]
        )
        // Candidates are handed over instead of being reported as left out.
        XCTAssertEqual(
            excluded.values.map { normalize($0.path) },
            ["notes.txt"]
        )
        XCTAssertEqual(excluded.values.map(\.reason), [.unsupportedType])

        #if DEBUG
        // A candidate that is not downloaded from iCloud is still reported as such.
        let originalProvider = MediaDiscovery.isICloudDatalessProvider
        MediaDiscovery.isICloudDatalessProvider = { $0.lastPathComponent == "metadata.json" }
        defer { MediaDiscovery.isICloudDatalessProvider = originalProvider }
        let cloudExcluded = TakeoutDiscoveryExclusions()
        let cloudResult = try MediaDiscovery.discoverMediaCompanionsAndTakeoutCandidates(
            at: temporaryDirectoryURL,
            onExcluded: { cloudExcluded.append($0) }
        )
        XCTAssertFalse(cloudResult.takeoutCandidates.contains { $0.hasSuffix("album/metadata.json") })
        XCTAssertEqual(
            cloudExcluded.values.filter { $0.reason == .cloudDataless }.map { normalize($0.path) },
            ["album/metadata.json"]
        )
        #endif
    }

    func testHiddenAndSkipRuleJSONAreNotCandidates() throws {
        try writeFile("IMG_20240101_010101.jpg")
        try writeFile(".hidden.json")
        try writeFile(".hiddendir/IMG_20240101_010101.jpg.json")
        try writeFile("README.md")
        try writeFile("profiles.yaml")

        let excluded = TakeoutDiscoveryExclusions()
        let result = try MediaDiscovery.discoverMediaCompanionsAndTakeoutCandidates(
            at: temporaryDirectoryURL,
            onExcluded: { excluded.append($0) }
        )

        XCTAssertEqual(normalize(result.media), ["IMG_20240101_010101.jpg"])
        XCTAssertTrue(result.takeoutCandidates.isEmpty)
        let byName = Dictionary(grouping: excluded.values, by: { URL(fileURLWithPath: $0.path).lastPathComponent })
        XCTAssertEqual(byName[".hidden.json"]?.map(\.reason), [.hidden])
        XCTAssertEqual(byName[".hiddendir"]?.map(\.reason), [.hidden])
        XCTAssertEqual(byName["README.md"]?.map(\.reason), [.skipRule])
        XCTAssertEqual(byName["profiles.yaml"]?.map(\.reason), [.skipRule])

        // The skip-rule screen runs before the candidate check for a named manifest item too.
        let hiddenURL = temporaryDirectoryURL.appendingPathComponent(".hidden.json")
        let readmeURL = temporaryDirectoryURL.appendingPathComponent("README.md")
        try writeManifest(items: [
            (hiddenURL.path, false),
            (readmeURL.path, false),
        ])
        let manifestExcluded = TakeoutDiscoveryExclusions()
        let manifestResult = try MediaDiscovery.discoverMediaCompanionsAndTakeoutCandidates(
            at: temporaryDirectoryURL,
            onExcluded: { manifestExcluded.append($0) }
        )
        XCTAssertTrue(manifestResult.takeoutCandidates.isEmpty)
        let manifestByName = Dictionary(
            grouping: manifestExcluded.values,
            by: { URL(fileURLWithPath: $0.path).lastPathComponent }
        )
        XCTAssertEqual(manifestByName[".hidden.json"]?.map(\.reason), [.hidden])
        XCTAssertEqual(manifestByName["README.md"]?.map(\.reason), [.skipRule])
    }

    // AGENTS-INVARIANT: TKO-A
    // AGENTS-INVARIANT: 15
    func testSymlinkedJSONIsNotACandidate() throws {
        try writeFile("real/IMG_20240101_010101.jpg.json")
        let linkURL = temporaryDirectoryURL.appendingPathComponent("IMG_20240101_010101.jpg.json")
        try FileManager.default.createSymbolicLink(
            at: linkURL,
            withDestinationURL: temporaryDirectoryURL.appendingPathComponent("real/IMG_20240101_010101.jpg.json")
        )

        let excluded = TakeoutDiscoveryExclusions()
        let result = try MediaDiscovery.discoverMediaCompanionsAndTakeoutCandidates(
            at: temporaryDirectoryURL,
            onExcluded: { excluded.append($0) }
        )

        XCTAssertEqual(normalize(result.takeoutCandidates), ["real/IMG_20240101_010101.jpg.json"])
        XCTAssertEqual(
            excluded.values.filter { $0.reason == .symlinkOrPackage }.map { normalize($0.path) },
            ["IMG_20240101_010101.jpg.json"]
        )

        // A symlinked file named directly by a drop manifest is screened the same way.
        try writeManifest(items: [(linkURL.path, false)])
        let manifestExcluded = TakeoutDiscoveryExclusions()
        let manifestResult = try MediaDiscovery.discoverMediaCompanionsAndTakeoutCandidates(
            at: temporaryDirectoryURL,
            onExcluded: { manifestExcluded.append($0) }
        )
        XCTAssertTrue(manifestResult.takeoutCandidates.isEmpty)
        XCTAssertEqual(
            manifestExcluded.values.map(\.reason),
            [.symlinkOrPackage]
        )
    }

    func testDropManifestTraversalRoutesCandidates() throws {
        try writeFile("IMG_20240101_010101.jpg")
        try writeFile("IMG_20240101_010101.jpg.json")
        try writeFile("IMG_20240101_010101.xmp")
        try writeFile("album/VID_20240102_020202.mov")
        try writeFile("album/VID_20240102_020202.mov.json")
        try writeFile(".hidden.json")
        try writeFile("notes.txt")

        let outsideDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChronoframeTakeoutDiscoveryOutside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outsideDirectory) }
        let outsideJSON = outsideDirectory.appendingPathComponent("IMG_20240101_010101.jpg.json")
        try Data("outside".utf8).write(to: outsideJSON)

        let imageURL = temporaryDirectoryURL.appendingPathComponent("IMG_20240101_010101.jpg")
        let jsonURL = temporaryDirectoryURL.appendingPathComponent("IMG_20240101_010101.jpg.json")
        let xmpURL = temporaryDirectoryURL.appendingPathComponent("IMG_20240101_010101.xmp")
        let albumURL = temporaryDirectoryURL.appendingPathComponent("album", isDirectory: true)
        let hiddenURL = temporaryDirectoryURL.appendingPathComponent(".hidden.json")
        let notesURL = temporaryDirectoryURL.appendingPathComponent("notes.txt")
        try writeManifest(items: [
            (imageURL.path, false),
            (jsonURL.path, false),
            (jsonURL.path, false),
            (xmpURL.path, false),
            (albumURL.path, true),
            (hiddenURL.path, false),
            (notesURL.path, false),
            (outsideJSON.path, false),
        ])

        let excluded = TakeoutDiscoveryExclusions()
        let result = try MediaDiscovery.discoverMediaCompanionsAndTakeoutCandidates(
            at: temporaryDirectoryURL,
            onExcluded: { excluded.append($0) }
        )

        XCTAssertEqual(normalize(result.media), ["IMG_20240101_010101.jpg", "album/VID_20240102_020202.mov"])
        XCTAssertEqual(normalize(result.companions), ["IMG_20240101_010101.xmp"])
        XCTAssertEqual(
            normalize(result.takeoutCandidates),
            ["IMG_20240101_010101.jpg.json", "album/VID_20240102_020202.mov.json"]
        )
        let byName = Dictionary(grouping: excluded.values, by: { URL(fileURLWithPath: $0.path).lastPathComponent })
        XCTAssertEqual(byName[".hidden.json"]?.map(\.reason), [.hidden])
        XCTAssertEqual(byName["notes.txt"]?.map(\.reason), [.unsupportedType])
        // The outside file is rejected by the same containment rule as any other manifest entry.
        XCTAssertEqual(
            excluded.values.filter { $0.reason == .outsideRoot }.map { URL(fileURLWithPath: $0.path).lastPathComponent },
            ["IMG_20240101_010101.jpg.json"]
        )
        XCTAssertEqual(excluded.values.count, 3)

        #if DEBUG
        let originalProvider = MediaDiscovery.isICloudDatalessProvider
        MediaDiscovery.isICloudDatalessProvider = { $0.lastPathComponent == "IMG_20240101_010101.jpg.json" }
        defer { MediaDiscovery.isICloudDatalessProvider = originalProvider }
        let cloudExcluded = TakeoutDiscoveryExclusions()
        let cloudResult = try MediaDiscovery.discoverMediaCompanionsAndTakeoutCandidates(
            at: temporaryDirectoryURL,
            onExcluded: { cloudExcluded.append($0) }
        )
        XCTAssertEqual(normalize(cloudResult.takeoutCandidates), ["album/VID_20240102_020202.mov.json"])
        XCTAssertEqual(
            cloudExcluded.values.filter { $0.reason == .cloudDataless }.map { normalize($0.path) },
            ["IMG_20240101_010101.jpg.json"]
        )
        #endif
    }

    // MARK: - Existing entry points

    func testExistingEntryPointsStillExcludeJSONAsUnsupportedType() throws {
        try writeFile("IMG_20240101_010101.jpg")
        try writeFile("IMG_20240101_010101.jpg.json")
        try writeFile("IMG_20240101_010101.xmp")
        try writeFile("album/metadata.json")

        let withCompanions = TakeoutDiscoveryExclusions()
        let result = try MediaDiscovery.discoverMediaAndCompanions(
            at: temporaryDirectoryURL,
            onExcluded: { withCompanions.append($0) }
        )
        XCTAssertEqual(normalize(result.media), ["IMG_20240101_010101.jpg"])
        XCTAssertEqual(normalize(result.companions), ["IMG_20240101_010101.xmp"])
        XCTAssertEqual(
            withCompanions.values.map { normalize($0.path) }.sorted(),
            ["IMG_20240101_010101.jpg.json", "album/metadata.json"]
        )
        XCTAssertEqual(Set(withCompanions.values.map(\.reason)), [.unsupportedType])

        let plain = TakeoutDiscoveryExclusions()
        let media = try MediaDiscovery.discoverMediaFiles(
            at: temporaryDirectoryURL,
            onExcluded: { plain.append($0) }
        )
        XCTAssertEqual(normalize(media), ["IMG_20240101_010101.jpg"])
        XCTAssertEqual(
            plain.values.map { normalize($0.path) }.sorted(),
            ["IMG_20240101_010101.jpg.json", "IMG_20240101_010101.xmp", "album/metadata.json"]
        )
        XCTAssertEqual(Set(plain.values.map(\.reason)), [.unsupportedType])

        // The same holds for a drop manifest.
        let jsonURL = temporaryDirectoryURL.appendingPathComponent("IMG_20240101_010101.jpg.json")
        try writeManifest(items: [(jsonURL.path, false)])
        let manifestExcluded = TakeoutDiscoveryExclusions()
        let manifestResult = try MediaDiscovery.discoverMediaAndCompanions(
            at: temporaryDirectoryURL,
            onExcluded: { manifestExcluded.append($0) }
        )
        XCTAssertTrue(manifestResult.media.isEmpty)
        XCTAssertTrue(manifestResult.companions.isEmpty)
        XCTAssertEqual(manifestExcluded.values.map { normalize($0.path) }, ["IMG_20240101_010101.jpg.json"])
        XCTAssertEqual(manifestExcluded.values.map(\.reason), [.unsupportedType])
    }

    func testCompanionsAndMediaAreUnaffectedByCandidateRouting() throws {
        try writeFile("IMG_20240101_010101.jpg")
        try writeFile("IMG_20240101_010101.jpg.json")
        try writeFile("IMG_20240101_010101.xmp")
        try writeFile("IMG_E0001.AAE")
        try writeFile("album/VID_20240102_020202.mov")
        try writeFile("album/metadata.json")
        try writeFile(".hidden.jpg")
        try writeFile("README.md")
        try writeFile("notes.txt")

        let before = TakeoutDiscoveryExclusions()
        let existing = try MediaDiscovery.discoverMediaAndCompanions(
            at: temporaryDirectoryURL,
            onExcluded: { before.append($0) }
        )
        let after = TakeoutDiscoveryExclusions()
        let routed = try MediaDiscovery.discoverMediaCompanionsAndTakeoutCandidates(
            at: temporaryDirectoryURL,
            onExcluded: { after.append($0) }
        )

        XCTAssertEqual(routed.media, existing.media)
        XCTAssertEqual(routed.companions, existing.companions)

        // Only the two candidates leave the exclusion list; everything else, with its reason, stays.
        let candidateNames: Set<String> = ["IMG_20240101_010101.jpg.json", "metadata.json"]
        let keep = { (items: [RunExcludedItem]) -> [String] in
            items
                .filter { !candidateNames.contains(URL(fileURLWithPath: $0.path).lastPathComponent) }
                .map { "\($0.path)|\($0.reason.rawValue)" }
                .sorted()
        }
        XCTAssertEqual(keep(after.values), keep(before.values))
        XCTAssertEqual(
            before.values.count - after.values.count,
            routed.takeoutCandidates.count
        )
        XCTAssertEqual(normalize(routed.takeoutCandidates).sorted(), ["IMG_20240101_010101.jpg.json", "album/metadata.json"])
    }

    // MARK: - Rules

    func testIsCompanionFileIsUnchangedForJSON() {
        XCTAssertFalse(MediaLibraryRules.isCompanionFile(path: "/x/IMG_0001.jpg.json"))
        XCTAssertFalse(MediaLibraryRules.isCompanionFile(path: "/x/IMG_0001.JPG.JSON"))
        XCTAssertFalse(MediaLibraryRules.isCompanionFile(path: "/x/metadata.json"))
        XCTAssertEqual(MediaLibraryRules.companionExtensions, [".xmp", ".aae"])
        XCTAssertFalse(MediaLibraryRules.allExtensions.contains(".json"))
        XCTAssertTrue(MediaLibraryRules.isCompanionFile(path: "/x/IMG_0001.xmp"))
        XCTAssertTrue(MediaLibraryRules.isCompanionFile(path: "/x/IMG_E0001.AAE"))
    }

    func testIsCopiedCompanionFileAcceptsXmpAaeAndJSON() {
        XCTAssertTrue(MediaLibraryRules.isCopiedCompanionFile(path: "/x/IMG_0001.xmp"))
        XCTAssertTrue(MediaLibraryRules.isCopiedCompanionFile(path: "/x/IMG_E0001.AAE"))
        XCTAssertTrue(MediaLibraryRules.isCopiedCompanionFile(path: "/x/IMG_0001.jpg.json"))
        XCTAssertTrue(MediaLibraryRules.isCopiedCompanionFile(path: "/x/IMG_0001.jpg.JSON"))
        XCTAssertFalse(MediaLibraryRules.isCopiedCompanionFile(path: "/x/IMG_0001.jpg"))
        XCTAssertFalse(MediaLibraryRules.isCopiedCompanionFile(path: "/x/notes.txt"))
        XCTAssertFalse(MediaLibraryRules.isCopiedCompanionFile(path: "/x/json"))

        XCTAssertTrue(MediaLibraryRules.isTakeoutSidecarCandidate(path: "/x/a.json"))
        XCTAssertTrue(MediaLibraryRules.isTakeoutSidecarCandidate(path: "/x/a.Json"))
        XCTAssertFalse(MediaLibraryRules.isTakeoutSidecarCandidate(path: "/x/a.xmp"))
        XCTAssertFalse(MediaLibraryRules.isTakeoutSidecarCandidate(path: "/x/a.json.txt"))
        XCTAssertFalse(MediaLibraryRules.isTakeoutSidecarCandidate(path: "/x/a.jpg"))
    }

    // MARK: - Helpers

    private func writeFile(_ relativePath: String) throws {
        let url = temporaryDirectoryURL.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("chronoframe".utf8).write(to: url)
    }

    private func writeManifest(items: [(path: String, isDirectory: Bool)]) throws {
        let manifest: [String: Any] = [
            "items": items.map { ["path": $0.path, "isDirectory": $0.isDirectory] as [String: Any] }
        ]
        try JSONSerialization.data(withJSONObject: manifest)
            .write(to: temporaryDirectoryURL.appendingPathComponent(".chronoframe_drop_manifest.json"))
    }

    private func normalize(_ paths: [String]) -> [String] {
        paths.map(normalize)
    }

    private func normalize(_ path: String) -> String {
        let absolute = URL(fileURLWithPath: path).standardizedFileURL.path
        let root = temporaryDirectoryURL.standardizedFileURL.path + "/"
        return absolute.replacingOccurrences(of: root, with: "")
    }
}

/// Thread-safe exclusion collector for the discovery callback.
private final class TakeoutDiscoveryExclusions: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [RunExcludedItem] = []

    var values: [RunExcludedItem] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ item: RunExcludedItem) {
        lock.lock()
        storage.append(item)
        lock.unlock()
    }
}
