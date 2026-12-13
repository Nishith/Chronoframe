import Foundation
import XCTest
@testable import ChronoframeCore
@testable import ChronoframeAppCore

final class DroppedItemStagerTests: XCTestCase {
    private var temporaryDirectory: URL!
    private var stagingRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DroppedItemStagerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        stagingRoot = temporaryDirectory.appendingPathComponent("drops", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectory {
            try? FileManager.default.removeItem(at: temporaryDirectory)
        }
        temporaryDirectory = nil
        stagingRoot = nil
        try super.tearDownWithError()
    }

    func testStageSingleFolderReturnsFolderWithoutCreatingStagingDirectory() throws {
        let folder = temporaryDirectory.appendingPathComponent("Camera Roll", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let stager = DroppedItemStager(stagingRoot: stagingRoot)
        let result = try stager.stage(urls: [folder])

        XCTAssertEqual(result.sourceDirectory, folder.standardizedFileURL)
        XCTAssertTrue(result.wasSingleFolder)
        XCTAssertEqual(result.itemCount, 1)
        XCTAssertEqual(result.displayLabel, folder.standardizedFileURL.path)
        XCTAssertFalse(stager.isStagingPath(result.sourceDirectory.path))
    }

    func testStageFilesCreatesManifestSourceAndHumanLabel() throws {
        let firstFolder = temporaryDirectory.appendingPathComponent("A", isDirectory: true)
        let secondFolder = temporaryDirectory.appendingPathComponent("B", isDirectory: true)
        try FileManager.default.createDirectory(at: firstFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondFolder, withIntermediateDirectories: true)
        let firstPhoto = firstFolder.appendingPathComponent("IMG_0001.JPG")
        let secondPhoto = secondFolder.appendingPathComponent("IMG_0001.JPG")
        try Data([0x01]).write(to: firstPhoto)
        try Data([0x02]).write(to: secondPhoto)

        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let stager = DroppedItemStager(stagingRoot: stagingRoot)
        let result = try stager.stage(
            urls: [firstPhoto, secondPhoto, firstPhoto, temporaryDirectory.appendingPathComponent("missing.jpg")],
            at: date
        )

        XCTAssertTrue(result.wasSingleFolder == false)
        XCTAssertEqual(result.itemCount, 2)
        XCTAssertTrue(stager.isStagingPath(result.sourceDirectory.path))
        XCTAssertTrue(result.displayLabel.contains("2 items"))

        let stagedNames = try FileManager.default.contentsOfDirectory(atPath: result.sourceDirectory.path).sorted()
        XCTAssertEqual(stagedNames, [DroppedItemStager.manifestFilename])

        let discovered = try MediaDiscovery.discoverMediaFiles(at: result.sourceDirectory).sorted()
        XCTAssertEqual(discovered.map { URL(fileURLWithPath: $0).standardizedFileURL }, [
            firstPhoto.standardizedFileURL,
            secondPhoto.standardizedFileURL,
        ])
    }

    func testStageThrowsNoItemsForEmptyOrMissingDrops() throws {
        let stager = DroppedItemStager(stagingRoot: stagingRoot)
        XCTAssertThrowsError(try stager.stage(urls: [])) { error in
            XCTAssertTrue(error is DroppedItemStagerError)
            XCTAssertEqual(error.localizedDescription, DroppedItemStagerError.noItems.localizedDescription)
        }

        XCTAssertThrowsError(
            try stager.stage(urls: [temporaryDirectory.appendingPathComponent("missing.jpg")])
        ) { error in
            XCTAssertEqual(error.localizedDescription, DroppedItemStagerError.noItems.localizedDescription)
        }
    }

    func testCleanupOnlyRemovesStagingPaths() throws {
        let stagedFolder = stagingRoot
            .appendingPathComponent("drop-test", isDirectory: true)
        let externalFolder = temporaryDirectory.appendingPathComponent("external", isDirectory: true)
        try FileManager.default.createDirectory(at: stagedFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalFolder, withIntermediateDirectories: true)

        let stager = DroppedItemStager(stagingRoot: stagingRoot)
        stager.cleanup(stagingDirectory: externalFolder)
        XCTAssertTrue(FileManager.default.fileExists(atPath: externalFolder.path))

        stager.cleanup(stagingDirectory: stagedFolder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagedFolder.path))
    }

    func testCleanupAllStagingDirectoriesRemovesStagingRoot() throws {
        let marker = stagingRoot
            .appendingPathComponent("drop-test", isDirectory: true)
            .appendingPathComponent("marker")
        try FileManager.default.createDirectory(
            at: marker.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data().write(to: marker)

        DroppedItemStager(stagingRoot: stagingRoot).cleanupAllStagingDirectories()

        XCTAssertFalse(FileManager.default.fileExists(atPath: stagingRoot.path))
    }

    // AGENTS-INVARIANT: 30
    func testStageFolderAndContainedFilePrunesRedundantChildren() throws {
        let trip = temporaryDirectory.appendingPathComponent("Trip", isDirectory: true)
        let nested = trip.appendingPathComponent("Day1", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let photoInside = nested.appendingPathComponent("IMG_20240501_120000.jpg")
        try Data("photo".utf8).write(to: photoInside)

        let stager = DroppedItemStager(stagingRoot: stagingRoot)

        // Dropping folder + file inside it (and subfolder inside it) collapses to single folder.
        let collapsed = try stager.stage(urls: [photoInside, trip, nested])
        XCTAssertTrue(collapsed.wasSingleFolder)
        XCTAssertEqual(collapsed.itemCount, 1)
        XCTAssertEqual(collapsed.sourceDirectory, trip.resolvingSymlinksInPath().standardizedFileURL)

        // Dropping folder + child file + sibling file keeps only [folder, sibling file].
        let sibling = temporaryDirectory.appendingPathComponent("IMG_20240502_120000.jpg")
        try Data("sibling".utf8).write(to: sibling)
        let staged = try stager.stage(urls: [trip, photoInside, sibling])
        XCTAssertFalse(staged.wasSingleFolder)
        XCTAssertEqual(staged.itemCount, 2)
        let discovered = try MediaDiscovery.discoverMediaFiles(at: staged.sourceDirectory)
        XCTAssertEqual(discovered.count, 2)
    }

    // AGENTS-INVARIANT: 30
    func testStageKeepsDroppedItemsThatTheFolderWalkSkips() throws {
        let trip = temporaryDirectory.appendingPathComponent("Trip", isDirectory: true)
        let bundle = trip.appendingPathComponent("Foo.bundle", isDirectory: true)
        let hidden = trip.appendingPathComponent(".hidden", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        let insideBundle = bundle.appendingPathComponent("IMG_20240501_120000.jpg")
        let insideHidden = hidden.appendingPathComponent("IMG_20240502_120000.jpg")
        let visible = trip.appendingPathComponent("IMG_20240503_120000.jpg")
        try Data("bundle".utf8).write(to: insideBundle)
        try Data("hidden".utf8).write(to: insideHidden)
        try Data("visible".utf8).write(to: visible)

        let stager = DroppedItemStager(stagingRoot: stagingRoot)
        let staged = try stager.stage(urls: [trip, insideBundle, insideHidden])

        // The walk of Trip/ skips Foo.bundle and .hidden, so the explicitly
        // dropped files inside them must stay in the drop and be found.
        XCTAssertFalse(staged.wasSingleFolder)
        XCTAssertEqual(staged.itemCount, 3)
        let discovered = Set(
            try MediaDiscovery.discoverMediaFiles(at: staged.sourceDirectory)
                .map { URL(fileURLWithPath: $0).lastPathComponent }
        )
        XCTAssertEqual(discovered, [
            "IMG_20240501_120000.jpg",
            "IMG_20240502_120000.jpg",
            "IMG_20240503_120000.jpg",
        ])
    }

    // AGENTS-INVARIANT: 30
    func testStageDoesNotPruneSiblingFolderWithSharedNamePrefix() throws {
        let trip = temporaryDirectory.appendingPathComponent("Trip", isDirectory: true)
        let trip2 = temporaryDirectory.appendingPathComponent("Trip2", isDirectory: true)
        try FileManager.default.createDirectory(at: trip, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trip2, withIntermediateDirectories: true)
        let photo1 = trip.appendingPathComponent("IMG_20240501_120000.jpg")
        let photo2 = trip2.appendingPathComponent("IMG_20240502_120000.jpg")
        try Data("p1".utf8).write(to: photo1)
        try Data("p2".utf8).write(to: photo2)

        let stager = DroppedItemStager(stagingRoot: stagingRoot)
        let staged = try stager.stage(urls: [trip, photo2])
        XCTAssertFalse(staged.wasSingleFolder)
        XCTAssertEqual(staged.itemCount, 2)
        let discovered = try MediaDiscovery.discoverMediaFiles(at: staged.sourceDirectory)
        XCTAssertEqual(discovered.count, 2)
    }
}
