import Foundation
import XCTest
@testable import ChronoframeCore

final class ChronoframeCoreDeduplicationProtectionTests: XCTestCase {

    // AGENTS-INVARIANT: 35
    func testFolderProtectsItsFilesAndNestedFolders() {
        let protection = DeduplicationProtection(folders: ["/lib/Album"])

        XCTAssertTrue(protection.contains("/lib/Album"), "the folder itself is protected")
        XCTAssertTrue(protection.contains("/lib/Album/a.jpg"))
        XCTAssertTrue(protection.contains("/lib/Album/Sub/deep/b.jpg"))
        XCTAssertFalse(protection.contains("/lib"))
        XCTAssertFalse(protection.contains("/lib/Other/a.jpg"))
        XCTAssertFalse(protection.protectsEverything)
        XCTAssertFalse(protection.isEmpty)
    }

    // AGENTS-INVARIANT: 35
    func testSharedPrefixSiblingIsNotProtected() {
        let protection = DeduplicationProtection(folders: ["/lib/Album"])

        XCTAssertFalse(protection.contains("/lib/Album2"))
        XCTAssertFalse(protection.contains("/lib/Album2/a.jpg"))
        XCTAssertFalse(protection.contains("/lib/Albums/a.jpg"))
        XCTAssertFalse(protection.contains("/lib/Album.jpg"))
        XCTAssertTrue(protection.contains("/lib/Album/a.jpg"))
    }

    // AGENTS-INVARIANT: 35
    func testDotDotCannotEscapeOrEnterAProtectedFolder() {
        let protection = DeduplicationProtection(folders: ["/lib/Album"])

        // Walks out of the protected folder: not protected.
        XCTAssertFalse(protection.contains("/lib/Album/../Other/a.jpg"))
        XCTAssertFalse(protection.contains("/lib/Album/../../etc/a.jpg"))
        // Walks into the protected folder from outside: protected.
        XCTAssertTrue(protection.contains("/lib/Other/../Album/a.jpg"))
        XCTAssertTrue(protection.contains("/lib/Other/../Album"))

        // A protected entry that itself contains ".." is standardized before matching.
        let indirect = DeduplicationProtection(folders: ["/lib/Other/../Album"])
        XCTAssertTrue(indirect.contains("/lib/Album/a.jpg"))
        XCTAssertFalse(indirect.contains("/lib/Other/a.jpg"))
    }

    // AGENTS-INVARIANT: 35
    func testNonAbsoluteOrEmptyEntryProtectsEverything() {
        let emptyEntry = DeduplicationProtection(folders: ["/lib/Album", ""])
        XCTAssertTrue(emptyEntry.protectsEverything)
        XCTAssertFalse(emptyEntry.isEmpty)
        XCTAssertTrue(emptyEntry.contains("/anywhere/at/all.jpg"))
        XCTAssertTrue(emptyEntry.contains("/lib/Other/a.jpg"))

        let relativeEntry = DeduplicationProtection(folders: ["relative/Album"])
        XCTAssertTrue(relativeEntry.protectsEverything)
        XCTAssertFalse(relativeEntry.isEmpty)
        XCTAssertTrue(relativeEntry.contains("/lib/Other/a.jpg"))

        let tildeEntry = DeduplicationProtection(folders: ["~/Pictures"])
        XCTAssertTrue(tildeEntry.protectsEverything, "a tilde path is not absolute and cannot be interpreted")
    }

    func testMatchIgnoresCase() {
        let protection = DeduplicationProtection(folders: ["/lib/Album"])

        XCTAssertTrue(protection.contains("/LIB/album/A.JPG"))
        XCTAssertTrue(protection.contains("/lib/ALBUM"))
        XCTAssertEqual(
            DeduplicationProtection.comparisonKey("/Lib/ALBUM"),
            DeduplicationProtection.comparisonKey("/lib/album")
        )
    }

    func testMatchIgnoresUnicodeNormalizationForm() {
        let composed = "/lib/Caf\u{00E9}"      // e-acute as one scalar (NFC)
        let decomposed = "/lib/Cafe\u{0301}"   // e + combining acute (NFD)
        XCTAssertNotEqual(composed.unicodeScalars.count, decomposed.unicodeScalars.count)

        let protectsComposed = DeduplicationProtection(folders: [composed])
        XCTAssertTrue(protectsComposed.contains(decomposed + "/a.jpg"))
        XCTAssertTrue(protectsComposed.contains(decomposed))

        let protectsDecomposed = DeduplicationProtection(folders: [decomposed])
        XCTAssertTrue(protectsDecomposed.contains(composed + "/a.jpg"))
        XCTAssertEqual(
            DeduplicationProtection.comparisonKey(composed),
            DeduplicationProtection.comparisonKey(decomposed)
        )
    }

    func testTrailingSlashAndDotSegmentsAreStandardized() {
        let withSlash = DeduplicationProtection(folders: ["/lib/Album/"])
        XCTAssertTrue(withSlash.contains("/lib/Album/a.jpg"))
        XCTAssertTrue(withSlash.contains("/lib/Album"))
        XCTAssertFalse(withSlash.contains("/lib/Album2/a.jpg"))

        let withDots = DeduplicationProtection(folders: ["/lib/./Album/."])
        XCTAssertTrue(withDots.contains("/lib/Album/a.jpg"))
        XCTAssertTrue(withDots.contains("/lib/./Album/./a.jpg"))

        XCTAssertEqual(
            DeduplicationProtection.comparisonKey("/lib/Album/"),
            DeduplicationProtection.comparisonKey("/lib/Album")
        )
        XCTAssertEqual(
            DeduplicationProtection.comparisonKey("/lib/./Album"),
            DeduplicationProtection.comparisonKey("/lib/Album")
        )
    }

    func testEmptyProtectionContainsNothingAndIsEmpty() {
        let none = DeduplicationProtection.none
        XCTAssertTrue(none.isEmpty)
        XCTAssertFalse(none.protectsEverything)
        XCTAssertEqual(none.folders, [])
        XCTAssertFalse(none.contains("/lib/Album/a.jpg"))
        XCTAssertFalse(none.contains("/"))
        XCTAssertFalse(none.contains(""))

        let constructed = DeduplicationProtection(folders: [])
        XCTAssertTrue(constructed.isEmpty)
        XCTAssertEqual(constructed, none)
        XCTAssertFalse(constructed.contains("/lib/Album/a.jpg"))
    }

    func testMatchingFolderIsTheProtectedEntryNotTheFilesParent() {
        let protection = DeduplicationProtection(folders: ["/lib/Albums", "/lib/Trips/2019"])

        XCTAssertEqual(protection.matchingFolder(for: "/lib/Albums/2020/Summer/a.jpg"), "/lib/Albums", "the ancestor, not Summer")
        XCTAssertEqual(protection.matchingFolder(for: "/lib/Albums/a.jpg"), "/lib/Albums")
        XCTAssertEqual(protection.matchingFolder(for: "/lib/Albums"), "/lib/Albums", "the folder itself")
        XCTAssertEqual(protection.matchingFolder(for: "/LIB/trips/2019/../2019/Day 1/b.jpg"), "/lib/Trips/2019", "same lexical matching, entry as given")
        XCTAssertNil(protection.matchingFolder(for: "/lib/Albums2/a.jpg"), "component-bounded")
        XCTAssertNil(protection.matchingFolder(for: "/lib/Trips/a.jpg"))
        XCTAssertNil(DeduplicationProtection.none.matchingFolder(for: "/lib/Albums/a.jpg"))
        XCTAssertNil(
            DeduplicationProtection(folders: ["relative"]).matchingFolder(for: "/lib/a.jpg"),
            "A list that protects everything has no folder to name"
        )
        for path in ["/lib/Albums/2020/a.jpg", "/lib/Trips/2019/x.jpg", "/lib/other/y.jpg"] {
            XCTAssertEqual(protection.matchingFolder(for: path) != nil, protection.contains(path), "agrees with contains: \(path)")
        }
    }

    func testMatcherNeverTouchesTheFilesystem() {
        // None of these exist, and matching must not care (or fail).
        let missingRoot = "/chronoframe-protection-test-\(UUID().uuidString)"
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingRoot))

        let protection = DeduplicationProtection(folders: [missingRoot + "/Never Created"])
        XCTAssertTrue(protection.contains(missingRoot + "/Never Created/ghost.jpg"))
        XCTAssertFalse(protection.contains(missingRoot + "/Never Created Either/ghost.jpg"))
        XCTAssertEqual(protection.folders, [missingRoot + "/Never Created"], "folders are kept exactly as given")

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: missingRoot),
            "matching must not create anything"
        )
    }

    /// The key must come out the same whatever is on disk at the path. (That it also issues no
    /// `stat` is not observable from a unit test; `isDirectory: false` is what guarantees it, per
    /// Foundation's documentation, and the line carries a comment saying so.)
    func testComparisonKeyIsTheSameWhateverIsOnDisk() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProtectionKey-\(UUID().uuidString)", isDirectory: true)
        let directory = scratch.appendingPathComponent("Dir", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let file = scratch.appendingPathComponent("File.jpg")
        try Data([1]).write(to: file)
        let link = scratch.appendingPathComponent("Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: directory)

        func expected(_ path: String) -> String {
            URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL.path
                .precomposedStringWithCanonicalMapping.lowercased()
        }
        for path in [
            directory.path, directory.path + "/", directory.path + "/../Dir/./",
            file.path, link.path, scratch.path + "/missing/../Missing/x.jpg",
        ] {
            XCTAssertEqual(DeduplicationProtection.comparisonKey(path), expected(path), path)
        }
        XCTAssertEqual(
            DeduplicationProtection.comparisonKey(directory.path + "/"),
            DeduplicationProtection.comparisonKey(directory.path),
            "A trailing slash on a real directory does not change the key"
        )
    }

    func testConfigurationDefaultsToNoProtection() {
        let configuration = DeduplicateConfiguration(destinationPath: "/lib")
        XCTAssertEqual(configuration.protectedFolders, [])
        XCTAssertEqual(configuration.protection, DeduplicationProtection.none)
        XCTAssertTrue(configuration.protection.isEmpty)

        let protected = DeduplicateConfiguration(destinationPath: "/lib", protectedFolders: ["/lib/Album"])
        XCTAssertEqual(protected.protectedFolders, ["/lib/Album"])
        XCTAssertEqual(protected.protection, DeduplicationProtection(folders: ["/lib/Album"]))
        XCTAssertTrue(protected.protection.contains("/lib/Album/a.jpg"))
    }

    func testFingerprintIgnoresProtectedFolders() {
        let plain = DeduplicateConfiguration(destinationPath: "/lib")
        let protected = DeduplicateConfiguration(destinationPath: "/lib", protectedFolders: ["/lib/Album", "/lib/Keep"])

        XCTAssertNotEqual(plain, protected)
        XCTAssertEqual(
            plain.reviewFingerprint,
            protected.reviewFingerprint,
            "protection changes no cluster, so it must not raise the saved-review settings-changed banner"
        )
    }

    func testPlanProtectedKeptCountDefaultsToZero() {
        XCTAssertEqual(DeduplicationPlan(items: []).protectedKeptCount, 0)
        XCTAssertEqual(DeduplicationPlan(items: [], editedVariantsKeptCount: 3).protectedKeptCount, 0)
        XCTAssertEqual(DeduplicationPlan(items: [], editedVariantsKeptCount: 3).editedVariantsKeptCount, 3)

        let counted = DeduplicationPlan(items: [], editedVariantsKeptCount: 1, protectedKeptCount: 4)
        XCTAssertEqual(counted.protectedKeptCount, 4)
        XCTAssertEqual(counted.editedVariantsKeptCount, 1)
    }
}
