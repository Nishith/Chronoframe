import Darwin
import Foundation
import XCTest
@testable import ChronoframeCore

final class TakeoutFixtureBuilderTests: XCTestCase {
    func testBuilderWritesEveryFixtureTreeAndRemovesOnlyItsOwnFolder() throws {
        let fileManager = FileManager.default
        let sentinel = fileManager.temporaryDirectory
            .appendingPathComponent("TKO-sentinel-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: sentinel, withIntermediateDirectories: true)
        let sentinelFile = sentinel.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: sentinelFile)
        addTeardownBlock { try? FileManager.default.removeItem(at: sentinel) }

        let builder = try TakeoutFixtureBuilder()
        addTeardownBlock { builder.remove() }
        let destination = builder.containerURL.appendingPathComponent("dest", isDirectory: true)
        try builder.writeEveryTree(destinationRoot: destination)

        // Layout: TKO-<uuid>/Takeout/Google Photos/<folder>/...
        XCTAssertTrue(builder.containerURL.lastPathComponent.hasPrefix("TKO-"))
        XCTAssertTrue(builder.googlePhotosURL.path.hasSuffix("/Takeout/Google Photos"))
        for folderName in [
            TakeoutFixtureBuilder.folder2019,
            TakeoutFixtureBuilder.folder2020,
            TakeoutFixtureBuilder.albumFolder,
        ] {
            var isDirectory: ObjCBool = false
            XCTAssertTrue(
                fileManager.fileExists(
                    atPath: builder.googlePhotosURL.appendingPathComponent(folderName).path,
                    isDirectory: &isDirectory
                ) && isDirectory.boolValue,
                folderName
            )
        }

        // Every recorded file exists; media bytes are distinct.
        for url in builder.mediaURLs + builder.sidecarURLs {
            XCTAssertNotNil(try? fileManager.attributesOfItem(atPath: url.path), url.lastPathComponent)
        }
        let mediaBytes = try builder.mediaURLs.map { try Data(contentsOf: $0) }
        XCTAssertEqual(Set(mediaBytes).count, mediaBytes.count)
        for url in builder.mediaURLs {
            let attributes = try fileManager.attributesOfItem(atPath: url.path)
            XCTAssertEqual(attributes[.modificationDate] as? Date, TakeoutFixtureBuilder.exportDay)
        }

        // Shortened-name fixtures use the observed limits (fixtures only).
        let long = TakeoutFixtureBuilder.legacyLongName
        XCTAssertEqual(long.count, 68)
        let legacyCut = String(long.prefix(TakeoutFixtureBuilder.observedLegacyLimit)) + ".json"
        XCTAssertNotNil(builder.sidecarURLs.first { $0.lastPathComponent == legacyCut })
        let supplementalCut = String((long + TakeoutFixtureBuilder.supplementalSuffix)
            .prefix(TakeoutFixtureBuilder.observedSupplementalLimit)) + ".json"
        XCTAssertNotNil(builder.sidecarURLs.first { $0.lastPathComponent == supplementalCut })
        let forty = try XCTUnwrap(builder.mediaURLs.first {
            $0.lastPathComponent.count == 40 && $0.lastPathComponent.hasPrefix("20190801_101500_")
        })
        let fortyCut = String((forty.lastPathComponent + TakeoutFixtureBuilder.supplementalSuffix)
            .prefix(TakeoutFixtureBuilder.observedSupplementalLimit)) + ".json"
        XCTAssertGreaterThan(fortyCut.count - 5, 40)
        XCTAssertNotNil(builder.sidecarURLs.first { $0.lastPathComponent == fortyCut })

        // Hostile files: a link, an oversized file, a cut-off file.
        let link = builder.googlePhotosURL
            .appendingPathComponent(TakeoutFixtureBuilder.folder2019)
            .appendingPathComponent("IMG_5.jpg.json")
        XCTAssertEqual(
            (try fileManager.attributesOfItem(atPath: link.path))[.type] as? FileAttributeType,
            .typeSymbolicLink
        )
        let destinationOfLink = try fileManager.destinationOfSymbolicLink(atPath: link.path)
        XCTAssertFalse(destinationOfLink.hasPrefix(builder.googlePhotosURL.path))
        let big = link.deletingLastPathComponent().appendingPathComponent("IMG_6.jpg.json")
        XCTAssertGreaterThan(
            (try fileManager.attributesOfItem(atPath: big.path))[.size] as? Int ?? 0,
            1_048_576
        )

        // TF-18 wrote the name that is already taken in the destination.
        XCTAssertTrue(fileManager.fileExists(
            atPath: destination.appendingPathComponent("2019/06/03/2019-06-03_001.jpg.json").path
        ))

        // The reader double answers by file name and keeps TF-15 undated.
        let reader = builder.metadataReader
        let plain = try XCTUnwrap(builder.mediaURLs.first { $0.lastPathComponent == "IMG_20190603_153000.jpg" })
        XCTAssertEqual(reader.photoMetadataDate(at: plain), TakeoutFixtureBuilder.utc(2019, 6, 3, 15, 30, 0))
        let undated = try XCTUnwrap(builder.mediaURLs.first { $0.lastPathComponent == "Scan_without_a_date.jpg" })
        XCTAssertNil(reader.photoMetadataDate(at: undated))
        XCTAssertNil(reader.fileSystemCreationDate(at: undated))
        XCTAssertNil(reader.fileSystemModificationDate(at: undated))
        XCTAssertEqual(reader.fileSystemCreationDate(at: plain), TakeoutFixtureBuilder.exportDay)

        // Sidecar bodies carry the ignored fields beside the two that are read.
        let sidecarURL = try XCTUnwrap(builder.sidecarURLs.first { $0.lastPathComponent == "IMG_20190603_153000.jpg.json" })
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: sidecarURL)) as? [String: Any]
        )
        XCTAssertEqual(object["title"] as? String, "IMG_20190603_153000.jpg")
        XCTAssertNotNil(object["creationTime"])
        XCTAssertNotNil(object["geoData"])
        let taken = try XCTUnwrap(object["photoTakenTime"] as? [String: Any])
        XCTAssertEqual(taken["timestamp"] as? String, "1559575800")

        // Removal takes this builder's folder and nothing else.
        let container = builder.containerURL
        builder.remove()
        XCTAssertFalse(fileManager.fileExists(atPath: container.path))
        XCTAssertTrue(fileManager.fileExists(atPath: sentinelFile.path))
    }

    func testBuilderWritesSmokeFolderWhenAsked() throws {
        guard let smokePath = ProcessInfo.processInfo.environment["TKO_SMOKE_DIR"], !smokePath.isEmpty else {
            throw XCTSkip("TKO_SMOKE_DIR is not set.")
        }
        let smoke = URL(fileURLWithPath: smokePath, isDirectory: true)
        try FileManager.default.createDirectory(at: smoke, withIntermediateDirectories: true)

        let builder = try TakeoutFixtureBuilder(existingRoot: smoke)
        try builder.writeSmokeTrees()
        // A given root is kept: `remove()` must not delete it.
        builder.remove()

        XCTAssertTrue(FileManager.default.fileExists(atPath: builder.googlePhotosURL.path))
        let names = Set((builder.mediaURLs + builder.sidecarURLs).map(\.lastPathComponent))
        for expected in [
            "IMG_20190603_153000.jpg.json", "DSC_0042.jpg.supplemental-metadata.json",
            "IMG_1.jpg.json", "Photo.jpg(1).json", "metadata.json",
            "IMG_12.jpg.supplemental-metadata.json", "IMG_20190603_160000.jpg",
            "Scan_without_a_date.jpg",
        ] {
            XCTAssertTrue(names.contains(expected), expected)
        }
        for url in builder.mediaURLs + builder.sidecarURLs {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent)
        }
    }
}
