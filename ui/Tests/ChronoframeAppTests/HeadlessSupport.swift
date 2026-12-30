import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
#if canImport(ChronoframeAppCore)
@testable import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
@testable import ChronoframeCore
#endif
@testable import ChronoframeApp

// MARK: - What a folder holds

/// Every entry under a folder, without following links. Chronoframe's own records are left out.
struct HeadlessFolderSnapshot: Equatable {
    enum Entry: Equatable {
        case directory
        case file(Data)
        case link(String)
        case other
    }

    private(set) var entries: [String: Entry] = [:]

    init(of root: URL) {
        let base = root.resolvingSymlinksInPath().path
        guard let enumerator = FileManager.default.enumerator(atPath: base) else { return }
        for case let relative as String in enumerator {
            if relative.hasPrefix(".organize") { continue }
            let path = base + "/" + relative
            var info = stat()
            guard lstat(path, &info) == 0 else { continue }
            switch info.st_mode & S_IFMT {
            case S_IFDIR: entries[relative] = .directory
            case S_IFREG: entries[relative] = .file(FileManager.default.contents(atPath: path) ?? Data("unreadable".utf8))
            case S_IFLNK: entries[relative] = .link((try? FileManager.default.destinationOfSymbolicLink(atPath: path)) ?? "")
            default: entries[relative] = .other
            }
        }
    }

    /// Relative paths of every file and link.
    var files: [String] {
        entries.filter { $0.value != .directory }.keys.sorted()
    }

    /// The bytes of every file, with repeats, in a stable order.
    var contents: [Data] {
        entries.values
            .compactMap { if case let .file(data) = $0 { return data } else { return nil } }
            .sorted { $0.lexicographicallyPrecedes($1) }
    }
}

// MARK: - Small real photos

/// A small JPEG of seeded noise: different seeds neither match exactly nor look alike.
func headlessJPEG(seed: UInt64) -> Data {
    let side = 48
    var state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 1
    var pixels = [UInt8](repeating: 0, count: side * side * 4)
    // Blocks of 6 pixels, so the difference survives JPEG and the perceptual hash.
    var block = [UInt8](repeating: 0, count: 8 * 8 * 3)
    for index in block.indices {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        block[index] = UInt8(truncatingIfNeeded: state >> 24)
    }
    for y in 0..<side {
        for x in 0..<side {
            let source = ((y / 6) * 8 + (x / 6)) * 3
            let target = (y * side + x) * 4
            pixels[target] = block[source]
            pixels[target + 1] = block[source + 1]
            pixels[target + 2] = block[source + 2]
            pixels[target + 3] = 255
        }
    }
    let output = NSMutableData()
    pixels.withUnsafeMutableBytes { buffer in
        let context = CGContext(
            data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
    }
    return output as Data
}

// MARK: - Fakes at the system edge

/// Moves to a folder instead of the real Trash.
final class HeadlessTrash: DeduplicateFileOperations, @unchecked Sendable {
    private let root: URL
    init(root: URL) { self.root = root }

    func removeItem(at url: URL) throws { try FileManager.default.removeItem(at: url) }
    func trashItem(at url: URL) throws -> URL? {
        let target = root.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
        try FileManager.default.moveItem(at: url, to: target)
        return target
    }
    func moveItem(at sourceURL: URL, to destinationURL: URL) throws {
        try FileManager.default.moveItem(at: sourceURL, to: destinationURL)
    }
    func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: createIntermediates)
    }
}

/// A Photos library of a few invented assets. The real library is never touched.
struct HeadlessPhotosLibrary: PhotosCatalogReading, PhotosResourceExporting {
    static let assetIDs = ["asset-1", "asset-2", "asset-3"]

    func albums() -> [PhotosAlbumSummary] {
        [PhotosAlbumSummary(id: "all", title: "All Photos", kind: .allPhotos, approximateCount: Self.assetIDs.count)]
    }

    func assetPage(in album: PhotosAlbumSummary, pageIndex: Int, pageSize: Int) -> PhotosCatalogPage {
        let assets = Self.assetIDs.enumerated().map { index, id in
            PhotosAssetSummary(
                id: id, mediaKind: .photo, creationDate: Date(timeIntervalSince1970: 1_715_342_400),
                pixelWidth: 48, pixelHeight: 48, originalFilename: "IMG_20240510_12000\(index).jpg",
                isFavorite: false, isCloudStoredOnly: false
            )
        }
        return PhotosCatalogPage(
            assets: pageIndex == 0 ? assets : [], pageIndex: pageIndex, pageSize: pageSize, totalCount: assets.count
        )
    }

    func originalResources(forAssetID id: String) async throws -> [PhotosExportableResource] {
        guard let index = Self.assetIDs.firstIndex(of: id) else { return [] }
        return [PhotosExportableResource(
            assetID: id, resourceIndex: 0, fileExtension: "jpg",
            originalFilename: "IMG_20240510_12000\(index).jpg"
        )]
    }

    func writeResource(_ resource: PhotosExportableResource, to destinationURL: URL) async throws {
        let index = Self.assetIDs.firstIndex(of: resource.assetID) ?? 0
        try headlessJPEG(seed: UInt64(900 + index)).write(to: destinationURL)
    }
}

/// Never asked for anything: the run engines are given unlimited access.
struct HeadlessStoreKit: StoreKitClient {
    func product(for productID: String) async -> StoreProductInfo? { nil }
    func ownedProducts() async -> Result<[OwnedProduct], EntitlementLookupFailure> { .success([]) }
    func purchase(productID: String) async -> PurchaseOutcome { .userCancelled }
    func sync() async throws {}
    func transactionUpdates() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}

struct HeadlessAppTransaction: AppTransactionClient {
    func appTransaction() async -> Result<AppTransactionInfo, EntitlementLookupFailure> { .failure(.unavailable) }
}

// MARK: - A hosted screen

/// One screen, hosted offscreen and read the way VoiceOver reads it. It stays alive, so a
/// test can change a store and see whether the screen follows.
@MainActor
final class HeadlessScreen {
    private static var openCount = 0
    private let hosting: NSView
    private let window: NSWindow
    private var isClosed = false

    init(_ view: some View, size: NSSize = NSSize(width: 1300, height: 1800)) {
        // SwiftUI builds its accessibility tree only for an assistive client.
        _ = NSApplication.shared
        Self.openCount += 1
        if Self.openCount == 1 { Self.setAssistiveClient(true) }
        let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        self.hosting = hosting
    }

    static func setAssistiveClient(_ on: Bool) {
        NSApplication.shared.accessibilitySetValue(
            on, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        )
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        window.contentView = nil
        window.close()
        Self.openCount = max(0, Self.openCount - 1)
        if Self.openCount == 0 { Self.setAssistiveClient(false) }
    }

    /// Every label, value and title on the screen, in order, then what its tables hold: an
    /// offscreen table makes no rows until asked.
    var texts: [String] {
        hosting.layoutSubtreeIfNeeded()
        var out: [String] = []
        func read(_ object: NSObject, _ name: String) -> Any? {
            let selector = NSSelectorFromString(name)
            guard object.responds(to: selector) else { return nil }
            return object.perform(selector)?.takeUnretainedValue()
        }
        func walk(_ element: Any, depth: Int) {
            guard let object = element as? NSObject, depth < 80 else { return }
            for name in ["accessibilityLabel", "accessibilityValue", "accessibilityTitle"] {
                if let text = read(object, name) as? String, !text.isEmpty { out.append(text) }
            }
            for child in read(object, "accessibilityChildren") as? [Any] ?? [] { walk(child, depth: depth + 1) }
        }
        walk(hosting, depth: 0)
        func tables(in view: NSView) -> [NSTableView] {
            if let table = view as? NSTableView { return [table] }
            return view.subviews.flatMap { tables(in: $0) }
        }
        for table in tables(in: hosting) {
            for row in 0..<table.numberOfRows {
                for column in 0..<table.numberOfColumns {
                    if let cell = table.view(atColumn: column, row: row, makeIfNecessary: true) {
                        cell.layoutSubtreeIfNeeded()
                        walk(cell, depth: 0)
                    }
                }
            }
        }
        return out
    }

    /// The screen's text once `condition` holds for it, or after a timeout.
    @discardableResult
    func texts(until condition: @escaping @MainActor ([String]) -> Bool) async -> [String] {
        _ = await waitForCondition(timeoutNanoseconds: 10_000_000_000) { condition(self.texts) }
        return texts
    }

    /// The text once some part of it says `phrase`, or after a timeout. A status view reads its
    /// title and message as one element.
    func texts(saying phrase: String) async -> [String] {
        await texts { $0.contains { $0.contains(phrase) } }
    }

    /// The text once it has stopped changing: the screen's own `.task` work is done.
    func settledTexts() async -> [String] {
        var previous = texts
        var unchanged = 0
        for _ in 0..<200 where unchanged < 5 {
            try? await Task.sleep(nanoseconds: 20_000_000)
            let current = texts
            unchanged = current == previous && !current.isEmpty ? unchanged + 1 : 0
            previous = current
        }
        return previous
    }
}
