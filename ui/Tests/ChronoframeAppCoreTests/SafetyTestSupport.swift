import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

// Stand-ins shared by the hostile-folder matrix, the end-of-feature sweeps and the seeded walks.

/// A seeded generator, so a walk that fails can be run again step for step.
struct SplitMix {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func below(_ count: Int) -> Int { Int(next() % UInt64(count)) }
}

/// Moves to a folder instead of the real Trash.
final class FolderTrash: DeduplicateFileOperations, @unchecked Sendable {
    private let root: URL
    init(root: URL) { self.root = root }

    func removeItem(at url: URL) throws { try FileManager.default.removeItem(at: url) }
    func trashItem(at url: URL) throws -> URL? {
        let destination = root.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }
    func moveItem(at sourceURL: URL, to destinationURL: URL) throws {
        try FileManager.default.moveItem(at: sourceURL, to: destinationURL)
    }
    func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: createIntermediates)
    }
}

struct AllowedPhotosLibrary: PhotosLibraryAccessing {
    func currentAuthorization() -> PhotosAuthorizationStatus { .authorized }
    func requestReadAccess() async -> PhotosAuthorizationStatus { .authorized }
}

/// Stands in for PhotoKit: every asset is one JPEG whose bytes name it.
struct NamedBytesPhotosExporter: PhotosResourceExporting {
    static func bytes(of assetID: String) -> String { "bytes of \(assetID)" }

    func originalResources(forAssetID id: String) async throws -> [PhotosExportableResource] {
        [PhotosExportableResource(assetID: id, resourceIndex: 0, fileExtension: "jpg", originalFilename: "\(id).jpg")]
    }
    func editedStillResource(forAssetID id: String) async throws -> PhotosExportableResource? { nil }
    func writeResource(_ resource: PhotosExportableResource, to destinationURL: URL) async throws {
        try Data(Self.bytes(of: resource.assetID).utf8).write(to: destinationURL)
    }
}

@MainActor
private final class PumpedResult<T> { var value: Result<T, Error>? }

extension XCTestCase {
    /// Runs main-actor async work from a synchronous test, by pumping the run loop. A test that
    /// binds an `UndoManager` must be synchronous: inside an async XCTest method one corrupts the
    /// Swift task allocator.
    @MainActor
    @discardableResult
    func pumping<T>(
        timeout: TimeInterval = 120,
        _ operation: @escaping @MainActor () async throws -> T
    ) throws -> T {
        let box = PumpedResult<T>()
        let done = expectation(description: "async work")
        Task { @MainActor in
            do { box.value = .success(try await operation()) } catch { box.value = .failure(error) }
            done.fulfill()
        }
        wait(for: [done], timeout: timeout)
        return try XCTUnwrap(box.value, "async work did not finish").get()
    }
}
