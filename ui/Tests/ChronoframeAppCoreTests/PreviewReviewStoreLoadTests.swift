import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// Loading the Review tab's `preview_review_*.jsonl`. The file is written in one
/// atomic replace, so a bad line means a damaged file: the store must say so
/// rather than show an empty review that reads as "nothing needs attention".
@MainActor
final class PreviewReviewStoreLoadTests: XCTestCase {
    nonisolated(unsafe) private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PreviewReviewStoreLoadTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        tempDir = nil
        super.tearDown()
    }

    private final class Box<T> { var value: T? }

    /// Drives the store synchronously: UndoManager inside an async XCTest body
    /// crashes the task allocator.
    @discardableResult
    private func runAsync<T>(
        timeout: TimeInterval = 5,
        _ operation: @escaping @MainActor () async -> T
    ) -> T? {
        let expectation = expectation(description: "async-op")
        let box = Box<T>()
        Task { @MainActor in
            box.value = await operation()
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: timeout)
        return box.value
    }

    private func needsAttentionLine(_ sourcePath: String) throws -> Data {
        let item = PreviewReviewItem(
            sourcePath: sourcePath,
            identityRawValue: "2048_feedfacecafe",
            resolvedDate: nil,
            dateSource: .unknown,
            dateConfidence: .unknown,
            plannedDestinationPath: nil,
            status: .ready,
            issues: [.unknownDate],
            alternativeDate: nil
        )
        var line = try JSONEncoder().encode(item)
        line.append(UInt8(ascii: "\n"))
        return line
    }

    private struct Loaded {
        var sourcePaths: [String]
        var errorMessage: String?
        var path: String
    }

    /// Loads `data` as a preview file and snapshots the store's main-actor state.
    private func load(_ data: Data) throws -> Loaded {
        let url = tempDir.appendingPathComponent("preview_review_test.jsonl")
        try data.write(to: url)
        let root = tempDir.path
        let snapshot = runAsync { () -> ([String], String?) in
            let store = PreviewReviewStore()
            await store.load(artifactPath: url.path, destinationRoot: root)
            return (store.items.map(\.sourcePath), store.errorMessage)
        }
        let (paths, message) = try XCTUnwrap(snapshot)
        return Loaded(sourcePaths: paths, errorMessage: message, path: url.path)
    }

    func testInvalidUTF8InPreviewFileReportsDamageInsteadOfAnEmptyReview() throws {
        var data = try needsAttentionLine("/src/IMG_0001.HEIC")
        data.append(Data(#"{"sourcePath":"/src/Caf"#.utf8))
        data.append(contentsOf: [0xC3, 0x28])
        data.append(Data(#".jpg"}"#.utf8))
        data.append(UInt8(ascii: "\n"))
        XCTAssertNil(String(data: data, encoding: .utf8), "precondition: the file is not valid UTF-8")

        let loaded = try load(data)

        XCTAssertTrue(loaded.sourcePaths.isEmpty)
        let expected = UserFacingErrorMessage.message(
            for: CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: loaded.path]),
            context: .run
        )
        XCTAssertEqual(loaded.errorMessage, expected, "A damaged preview file must be reported, not shown as an empty review")
    }

    func testMalformedJSONLineStillReportsAnError() throws {
        var data = try needsAttentionLine("/src/IMG_0001.HEIC")
        data.append(Data("{not json}\n".utf8))

        let loaded = try load(data)

        XCTAssertTrue(loaded.sourcePaths.isEmpty)
        XCTAssertNotNil(loaded.errorMessage)
    }

    func testValidPreviewFileWithNonASCIIPathsLoadsEveryItem() throws {
        var data = try needsAttentionLine("/src/Café.HEIC")
        data.append(try needsAttentionLine("/src/IMG_0002.HEIC"))

        let loaded = try load(data)

        XCTAssertNil(loaded.errorMessage)
        XCTAssertEqual(loaded.sourcePaths, ["/src/Café.HEIC", "/src/IMG_0002.HEIC"])
    }
}
