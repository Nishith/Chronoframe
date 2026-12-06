import Darwin
import Foundation
import XCTest
@testable import ChronoframeCore

final class ChronoframeCoreTakeoutSidecarReaderTests: XCTestCase {
    private let reader = FileTakeoutSidecarReader()
    /// A whole-second scan date so the +86,400 s boundary is exact.
    private let scanDate = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("TKO-reader-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    @discardableResult
    private func write(_ text: String, named name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func read(_ url: URL) -> Result<TakeoutSidecarInfo, TakeoutSidecarRejection> {
        reader.read(path: url.path, scanDate: scanDate)
    }

    /// A Google-shaped file whose `photoTakenTime.timestamp` is the raw JSON
    /// text `timestampJSON`.
    private func sidecar(timestampJSON: String, in directory: URL) throws -> URL {
        try write(
            #"{"title":"IMG_1.jpg","photoTakenTime":{"timestamp":\#(timestampJSON),"formatted":"x"}}"#,
            named: "ts-\(UUID().uuidString).json",
            in: directory
        )
    }

    private func info(_ result: Result<TakeoutSidecarInfo, TakeoutSidecarRejection>) throws -> TakeoutSidecarInfo {
        switch result {
        case let .success(info): return info
        case let .failure(rejection):
            XCTFail("Expected a read, got \(rejection.rawValue)")
            throw rejection
        }
    }

    func testReadsTitleAndPhotoTakenTime() throws {
        let directory = try makeDirectory()
        let url = try write(
            #"{"title":"IMG_20190603_153000.jpg","photoTakenTime":{"timestamp":"1559575800","formatted":"Jun 3, 2019"}}"#,
            named: "a.json", in: directory
        )

        let result = try info(read(url))

        XCTAssertEqual(result.title, "IMG_20190603_153000.jpg")
        XCTAssertEqual(result.photoTaken, Date(timeIntervalSince1970: 1_559_575_800))
        XCTAssertFalse(result.dateRejected)
    }

    func testIgnoresCreationTimeGeoDataAndEverythingElse() throws {
        let directory = try makeDirectory()
        // No `photoTakenTime`: the upload time and location give no date.
        let withoutTaken = try write(
            #"{"title":"a.jpg","creationTime":{"timestamp":"1700000000"},"geoData":{"latitude":1.5},"people":[{"name":"x"}],"description":"hello"}"#,
            named: "a.json", in: directory
        )
        let first = try info(read(withoutTaken))
        XCTAssertEqual(first, TakeoutSidecarInfo(title: "a.jpg", photoTaken: nil, dateRejected: false))

        // With both, only `photoTakenTime` is used.
        let both = try write(
            #"{"title":"b.jpg","creationTime":{"timestamp":"1700000000"},"photoTakenTime":{"timestamp":"1500000000"}}"#,
            named: "b.json", in: directory
        )
        XCTAssertEqual(try info(read(both)).photoTaken, Date(timeIntervalSince1970: 1_500_000_000))

        // A bad `photoTakenTime` does not fall back to `creationTime`.
        let bad = try write(
            #"{"title":"c.jpg","creationTime":{"timestamp":"1500000000"},"photoTakenTime":{"timestamp":"junk"}}"#,
            named: "c.json", in: directory
        )
        let rejected = try info(read(bad))
        XCTAssertNil(rejected.photoTaken)
        XCTAssertTrue(rejected.dateRejected)

        // No title is fine when `photoTakenTime` is an object.
        let noTitle = try write(
            #"{"photoTakenTime":{"timestamp":"1500000000"}}"#, named: "d.json", in: directory
        )
        XCTAssertEqual(try info(read(noTitle)).title, nil)
    }

    // AGENTS-INVARIANT: TKO-A
    // AGENTS-INVARIANT: 15
    func testReaderRefusesSymlinkAndOversizedFile() throws {
        let directory = try makeDirectory()
        let real = try write(
            #"{"title":"IMG_1.jpg","photoTakenTime":{"timestamp":"1500000000"}}"#,
            named: "real.json", in: directory
        )
        let link = directory.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: real.path)

        // A link is refused although its target is a real Google-shaped file.
        XCTAssertEqual(read(link), .failure(.notRegularFile))
        XCTAssertEqual(try info(read(real)).title, "IMG_1.jpg")

        // A 2 MiB file is refused by size; the result is `tooLarge`, not a
        // read or parse failure, so no bytes were taken from it.
        let big = directory.appendingPathComponent("big.json")
        try TakeoutFixtureBuilder.sidecarData(
            title: "IMG_1.jpg", takenAt: Date(timeIntervalSince1970: 1_500_000_000), paddingByteCount: 2 * 1_048_576
        ).write(to: big)
        XCTAssertEqual(read(big), .failure(.tooLarge))

        // The cap is exact: 1,048,576 bytes reads, one more does not.
        let base = try TakeoutFixtureBuilder.sidecarData(
            title: "IMG_1.jpg", takenAt: Date(timeIntervalSince1970: 1_500_000_000)
        ).count
        let atCap = directory.appendingPathComponent("atcap.json")
        let atCapData = try TakeoutFixtureBuilder.sidecarData(
            title: "IMG_1.jpg", takenAt: Date(timeIntervalSince1970: 1_500_000_000),
            paddingByteCount: 1_048_576 - base
        )
        XCTAssertEqual(atCapData.count, 1_048_576)
        try atCapData.write(to: atCap)
        XCTAssertEqual(try info(read(atCap)).title, "IMG_1.jpg")

        let overCap = directory.appendingPathComponent("overcap.json")
        try TakeoutFixtureBuilder.sidecarData(
            title: "IMG_1.jpg", takenAt: Date(timeIntervalSince1970: 1_500_000_000),
            paddingByteCount: 1_048_576 - base + 1
        ).write(to: overCap)
        XCTAssertEqual(read(overCap), .failure(.tooLarge))
    }

    // AGENTS-INVARIANT: TKO-A
    func testRefusesNonRegularFile() throws {
        let directory = try makeDirectory()
        let fifo = directory.appendingPathComponent("pipe.json")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)

        // Opening must not wait for a writer.
        XCTAssertEqual(read(fifo), .failure(.notRegularFile))

        let folder = directory.appendingPathComponent("folder.json", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertEqual(read(folder), .failure(.notRegularFile))
    }

    func testMalformedAndArrayJSONAreNotJSON() throws {
        let directory = try makeDirectory()
        let whole = #"{"title":"IMG_7.jpg","photoTakenTime":{"timestamp":"1500000000"}}"#
        let cases: [(String, String)] = [
            ("truncated.json", String(whole.prefix(whole.count / 2))),
            ("array.json", "[1, 2, 3]"),
            ("arrayOfObjects.json", #"[{"title":"a.jpg"}]"#),
            ("empty.json", ""),
            ("text.json", "not json at all"),
            ("fragment.json", #""just a string""#),
            ("number.json", "42"),
        ]
        for (name, text) in cases {
            let url = try write(text, named: name, in: directory)
            XCTAssertEqual(read(url), .failure(.notJSON), name)
        }

        let notGoogle = try write(#"{"items":[],"name":"x"}"#, named: "other.json", in: directory)
        XCTAssertEqual(read(notGoogle), .failure(.notGoogleShaped))
        let wrongTypes = try write(#"{"title":5,"photoTakenTime":"soon"}"#, named: "types.json", in: directory)
        XCTAssertEqual(read(wrongTypes), .failure(.notGoogleShaped))
    }

    func testTimestampForms() throws {
        let directory = try makeDirectory()
        let accepted: [(String, Int64)] = [
            (#""1500000000""#, 1_500_000_000),
            (#""-86400""#, -86_400),
            (#""000150000000""#, 150_000_000),   // 12 digits with leading zeros
            ("1500000000", 1_500_000_000),
            ("-86400", -86_400),
            (#""1699999999""#, 1_699_999_999),
        ]
        for (json, seconds) in accepted {
            let result = try info(read(sidecar(timestampJSON: json, in: directory)))
            XCTAssertEqual(result.photoTaken, Date(timeIntervalSince1970: TimeInterval(seconds)), json)
            XCTAssertFalse(result.dateRejected, json)
        }

        let rejected = [
            #""1500000000000""#,   // 13 digits
            #""1500000000.5""#,    // decimal text
            #""1.5e9""#,           // exponent text
            #""""#,                // empty
            #""junk""#,
            #"" 1500000000""#,     // leading space
            #""+1500000000""#,
            "1500000000.5",        // non-integral number
            "1.5e9",               // exponent number
            "1500000000000",       // 13-digit number
            "true",
            "null",
            "[1500000000]",
            #"{"a":1}"#,
        ]
        for json in rejected {
            let result = try info(read(sidecar(timestampJSON: json, in: directory)))
            XCTAssertNil(result.photoTaken, json)
            // JSON null reads as "no timestamp"; every other form is "present but unusable".
            XCTAssertEqual(result.dateRejected, json != "null", json)
        }
    }

    func testZeroPastAndFutureTimestampsAreRejected() throws {
        let directory = try makeDirectory()
        let limit = Int64(scanDate.timeIntervalSince1970) + 86_400
        let rejected = [
            #""0""#, "0", #""-0""#,
            #""-3000000000""#,              // 1874: before 1900
            #""\#(limit + 1)""#,            // one second beyond the allowance
            #""\#(limit + 31_536_000)""#,   // a year ahead
        ]
        for json in rejected {
            let result = try info(read(sidecar(timestampJSON: json, in: directory)))
            XCTAssertNil(result.photoTaken, json)
            XCTAssertTrue(result.dateRejected, json)
            XCTAssertEqual(result.title, "IMG_1.jpg")
        }

        // The allowance itself, and an old but valid date, are kept.
        let atLimit = try info(read(sidecar(timestampJSON: #""\#(limit)""#, in: directory)))
        XCTAssertEqual(atLimit.photoTaken, Date(timeIntervalSince1970: TimeInterval(limit)))
        XCTAssertFalse(atLimit.dateRejected)
        let oldValid = try info(read(sidecar(timestampJSON: #""-2000000000""#, in: directory)))
        XCTAssertEqual(oldValid.photoTaken, Date(timeIntervalSince1970: -2_000_000_000))
    }

    // AGENTS-INVARIANT: 1
    func testReadingNeverChangesTheFile() throws {
        let directory = try makeDirectory()
        let url = try write(
            #"{"title":"IMG_1.jpg","photoTakenTime":{"timestamp":"1500000000"}}"#,
            named: "keep.json", in: directory
        )
        let oldDate = Date(timeIntervalSince1970: 1_400_000_000)
        try FileManager.default.setAttributes([.modificationDate: oldDate, .posixPermissions: 0o640], ofItemAtPath: url.path)

        func fingerprint() throws -> (Data, Int, Date?, Int64) {
            var status = stat()
            XCTAssertEqual(stat(url.path, &status), 0)
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            return (
                try Data(contentsOf: url),
                (attributes[.posixPermissions] as? Int) ?? -1,
                attributes[.modificationDate] as? Date,
                Int64(status.st_size)
            )
        }
        let before = try fingerprint()

        _ = read(url)
        _ = read(url)

        let after = try fingerprint()
        XCTAssertEqual(before.0, after.0)
        XCTAssertEqual(before.1, after.1)
        XCTAssertEqual(before.2, after.2)
        XCTAssertEqual(before.3, after.3)
        XCTAssertEqual(before.2, oldDate)
        XCTAssertEqual(
            Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)), ["keep.json"]
        )
    }

    func testRejectionCarriesNoErrorText() throws {
        let directory = try makeDirectory()
        let missing = directory.appendingPathComponent("missing.json")

        let result = read(missing)
        XCTAssertEqual(result, .failure(.unreadable))

        // A rejection is a bare case: it holds no path, system or parser text.
        let all: [TakeoutSidecarRejection] = [.notRegularFile, .tooLarge, .unreadable, .notJSON, .notGoogleShaped]
        XCTAssertEqual(Set(all.map(\.rawValue)), ["notRegularFile", "tooLarge", "unreadable", "notJSON", "notGoogleShaped"])
        for rejection in all {
            XCTAssertEqual(String(describing: rejection), rejection.rawValue)
        }
        let description = String(describing: result)
        for text in [directory.path, "POSIX", "NSCocoa", "No such file", "errno", "Domain"] {
            XCTAssertFalse(description.contains(text), text)
        }
    }
}
