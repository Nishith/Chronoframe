#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
@testable import ChronoframeCore
#endif
import Foundation
import XCTest

/// Which event name the preview offers each file, planned from real folders.
class EventSuggestionPlanningTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("event-suggestion-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Several chosen folders are staged, so none of them is the source root.
    /// They are still the chosen folders, not events (chronoframe-planning#113).
    func testAChosenFolderIsNeverOfferedAsAnEventName() throws {
        try write("A/IMG_20240501_090000.jpg")
        try write("A/Beach/IMG_20240501_091000.jpg")
        try write("B/IMG_20240501_092000.jpg")
        let stagingRoot = root.appendingPathComponent("drops", isDirectory: true)
        let staged = try DroppedItemStager(stagingRoot: stagingRoot).stage(urls: [
            root.appendingPathComponent("A", isDirectory: true),
            root.appendingPathComponent("B", isDirectory: true),
        ]).sourceDirectory

        let names = try suggestedNames(source: staged)

        XCTAssertEqual(names, [
            "IMG_20240501_090000.jpg": "-",
            "IMG_20240501_091000.jpg": "Beach",
            "IMG_20240501_092000.jpg": "-",
        ])
    }

    func testOneSourceFolderOffersItsSubfoldersAndNeverItself() throws {
        try write("A/IMG_20240501_090000.jpg")
        try write("A/Beach/IMG_20240501_091000.jpg")

        let names = try suggestedNames(source: root.appendingPathComponent("A", isDirectory: true))

        XCTAssertEqual(names, [
            "IMG_20240501_090000.jpg": "-",
            "IMG_20240501_091000.jpg": "Beach",
        ])
    }

    /// A file system date says when the file was written, not when the
    /// event was (chronoframe-planning#119).
    func testAFileDatedOnlyByTheFileSystemGetsNoSuggestion() throws {
        try write("source/Trip/photo.jpg")
        try write("source/Trip/IMG_20240501_090000.jpg")

        let names = try suggestedNames(source: root.appendingPathComponent("source", isDirectory: true))

        XCTAssertEqual(names, [
            "photo.jpg": "-",
            "IMG_20240501_090000.jpg": "Trip",
        ])
    }

    /// A directly dropped loose file must not suggest its parent directory (e.g. Desktop).
    func testDirectlyDroppedLooseFileDoesNotSuggestItsParentFolder() throws {
        try write("Desktop/IMG_20240501_090000.jpg")
        let looseFile = root.appendingPathComponent("Desktop/IMG_20240501_090000.jpg")
        let stager = DroppedItemStager()
        let staged = try stager.stage(urls: [looseFile])
        defer { stager.cleanup(stagingDirectory: staged.sourceDirectory) }

        let names = try suggestedNames(source: staged.sourceDirectory)
        XCTAssertEqual(names, ["IMG_20240501_090000.jpg": "-"])
    }

    /// File name to offered name, "-" for none.
    private func suggestedNames(source: URL) throws -> [String: String] {
        let destination = root.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let result = try planOnSelectedPath(DryRunPlanner(), sourceRoot: source,
            destinationRoot: destination,
            eventSuggestionMode: .suggest
        )
        return Dictionary(uniqueKeysWithValues: result.previewReviewItems.map {
            (URL(fileURLWithPath: $0.sourcePath).lastPathComponent, $0.eventSuggestion?.suggestedName ?? "-")
        })
    }

    private func write(_ relativePath: String) throws {
        let url = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(relativePath.utf8).write(to: url)
    }
}

/// The same tests through the entry points the app uses (LivePathSupport.swift).
final class EventSuggestionPlanningLivePathTests: EventSuggestionPlanningTests {}
