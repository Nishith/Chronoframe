import Foundation
import XCTest
@testable import ChronoframeCore

final class ChronoframeCoreFolderSizeEstimatorTests: XCTestCase {
    private var root: URL!
    private let fileManager = FileManager.default

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = fileManager.temporaryDirectory
            .appendingPathComponent("FolderSizeEstimator-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // Restore any permission a test removed before deleting what the test created.
        if let root, fileManager.fileExists(atPath: root.path) {
            try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
            try fileManager.removeItem(at: root)
        }
        root = nil
        try super.tearDownWithError()
    }

    func testCountsRegularFilesAndBytes() throws {
        try write(Data(repeating: 1, count: 100), to: "a.jpg")
        try write(Data(repeating: 2, count: 250), to: "2024/06/b.heic")
        try write(Data(), to: "2024/06/empty.txt")
        try fileManager.createDirectory(at: root.appendingPathComponent("empty-dir"), withIntermediateDirectories: true)

        let estimate = try XCTUnwrap(FolderSizeEstimator.estimate(root: root))

        XCTAssertEqual(estimate.fileCount, 3)
        XCTAssertEqual(estimate.totalBytes, 350)
        XCTAssertTrue(estimate.isComplete)
    }

    // AGENTS-INVARIANT: 15
    func testSkipsSymlinksWithoutFollowing() throws {
        let outside = fileManager.temporaryDirectory
            .appendingPathComponent("FolderSizeEstimatorOutside-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: outside) }
        try Data(repeating: 9, count: 5_000).write(to: outside.appendingPathComponent("big.bin"))
        try Data(repeating: 9, count: 777).write(to: outside.appendingPathComponent("target.jpg"))

        try write(Data(repeating: 1, count: 10), to: "real.jpg")
        try fileManager.createSymbolicLink(
            at: root.appendingPathComponent("linked-folder"),
            withDestinationURL: outside
        )
        try fileManager.createSymbolicLink(
            at: root.appendingPathComponent("linked-file.jpg"),
            withDestinationURL: outside.appendingPathComponent("target.jpg")
        )

        let estimate = try XCTUnwrap(FolderSizeEstimator.estimate(root: root))

        XCTAssertEqual(estimate.fileCount, 1)
        XCTAssertEqual(estimate.totalBytes, 10)
    }

    func testSkipsHiddenFilesAndPackages() throws {
        try write(Data(repeating: 1, count: 10), to: "visible.jpg")
        try write(Data(repeating: 1, count: 20), to: ".hidden.jpg")
        try write(Data(repeating: 1, count: 30), to: ".hidden-dir/inside.jpg")
        try write(Data(repeating: 1, count: 40), to: "Thing.app/Contents/Info.plist")
        try write(Data(repeating: 1, count: 50), to: "Photos.photoslibrary/original.jpg")

        let estimate = try XCTUnwrap(FolderSizeEstimator.estimate(root: root))

        XCTAssertEqual(estimate.fileCount, 1)
        XCTAssertEqual(estimate.totalBytes, 10)
    }

    func testNilForUnreadableRoot() throws {
        let missing = root.appendingPathComponent("does-not-exist", isDirectory: true)
        XCTAssertNil(FolderSizeEstimator.estimate(root: missing))

        let locked = root.appendingPathComponent("locked", isDirectory: true)
        try fileManager.createDirectory(at: locked, withIntermediateDirectories: true)
        try write(Data(repeating: 1, count: 10), to: "locked/x.jpg")
        try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        XCTAssertNil(FolderSizeEstimator.estimate(root: locked))
    }

    func testIncompleteWhenCancelled() throws {
        for index in 0..<1_200 {
            try write(Data(repeating: 1, count: 1), to: "bulk/\(index).jpg")
        }

        let alwaysCancelled = try XCTUnwrap(FolderSizeEstimator.estimate(root: root, isCancelled: { true }))
        XCTAssertFalse(alwaysCancelled.isComplete)
        XCTAssertLessThan(alwaysCancelled.fileCount, 1_200)

        let cancelAfterFirstCheck = CallCounter()
        let partial = try XCTUnwrap(
            FolderSizeEstimator.estimate(root: root, isCancelled: { cancelAfterFirstCheck.next() > 1 })
        )
        XCTAssertFalse(partial.isComplete)
        XCTAssertGreaterThan(partial.fileCount, 0)
        XCTAssertLessThan(partial.fileCount, 1_200)

        let finished = try XCTUnwrap(FolderSizeEstimator.estimate(root: root))
        XCTAssertTrue(finished.isComplete)
        XCTAssertEqual(finished.fileCount, 1_200)
    }

    func testUnreadableSubfolderIsSkippedAndMarksTheEstimateIncomplete() throws {
        try write(Data(repeating: 1, count: 10), to: "readable.jpg")
        try write(Data(repeating: 2, count: 999), to: "locked/hidden-from-us.jpg")
        let locked = root.appendingPathComponent("locked", isDirectory: true)
        try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        let estimate = try XCTUnwrap(FolderSizeEstimator.estimate(root: root))

        // What could be read is still counted, but the figure must not claim to be the whole folder.
        XCTAssertEqual(estimate.fileCount, 1)
        XCTAssertEqual(estimate.totalBytes, 10)
        XCTAssertFalse(estimate.isComplete)
    }

    // AGENTS-INVARIANT: 1
    func testCreatesAndModifiesNothing() throws {
        try write(Data(repeating: 1, count: 100), to: "a.jpg")
        try write(Data(repeating: 2, count: 200), to: "sub/b.jpg")
        try write(Data(repeating: 3, count: 300), to: ".hidden/c.jpg")
        try fileManager.createSymbolicLink(
            at: root.appendingPathComponent("link.jpg"),
            withDestinationURL: root.appendingPathComponent("a.jpg")
        )

        let before = try snapshot()
        _ = FolderSizeEstimator.estimate(root: root)
        let after = try snapshot()

        XCTAssertEqual(before, after)
    }

    // MARK: - Helpers

    private func write(_ data: Data, to relativePath: String) throws {
        let url = root.appendingPathComponent(relativePath)
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    /// Every path under the root (hidden entries included) with its size and modification date.
    private func snapshot() throws -> [String] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]
        var lines: [String] = []
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: nil
        ) else {
            return lines
        }
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: Set(keys))
            lines.append(
                "\(url.path)|\(values.fileSize ?? -1)|\(values.contentModificationDate?.timeIntervalSince1970 ?? -1)|\(values.isDirectory ?? false)"
            )
        }
        return lines.sorted()
    }
}

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}
