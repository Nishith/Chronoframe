import Foundation
import XCTest

/// Guards the owner's hard wording rule for the Google Takeout feature
/// (docs/plan/takeout-dates/CONTRACTS.md C-10): nothing written for it says or
/// implies that anything is safe to delete, remove, close or cancel in Google,
/// or that a Takeout folder is a complete or backed-up copy.
///
/// The scanned text is every `takeout:begin` to `takeout:end` region in the
/// docs and README, every `Localizable.xcstrings` entry that mentions
/// "Takeout", and every entry of `docs/plan/takeout-dates/strings/app.json`.
final class TakeoutWordingTests: XCTestCase {
    /// The exact C-10 list. Matching is case-insensitive.
    private static let bannedPatterns: [String] = [
        #"safe(ly)? to (delete|remove|erase|discard|cancel|close|stop)"#,
        #"(delete|remove|erase|clear out|get rid of).{0,60}(google|takeout)"#,
        #"(google|takeout).{0,60}(delete|remove|erase|get rid of)"#,
        #"free(s|d|ing)? up"#,
        #"back(ed)?[ -]?up"#,
        #"nothing (is )?(lost|missing)"#,
        #"everything (from|in) (your )?google"#,
        #"complete (copy|archive|export|library)"#,
        #"sicher.{0,20}(löschen|entfernen|kündigen)"#,
        #"(google|takeout).{0,60}(löschen|entfernen)"#,
        #"(löschen|entfernen).{0,60}(google|takeout)"#
    ]

    private static let docPaths = [
        "docs/FAQ.md",
        "docs/TROUBLESHOOTING.md",
        "docs/SAFETY_AND_RECOVERY.md",
        "docs/TECHNICAL.md",
        "README.md"
    ]

    // MARK: - Tests

    func testNoTakeoutDocSentenceImpliesItIsSafeToDeleteOrRemove() throws {
        var totalRegions = 0
        for path in Self.docPaths {
            let regions = try markedRegions(inFileAt: path)
            XCTAssertTrue(regions.problems.isEmpty, "\(path): \(regions.problems)")
            XCTAssertFalse(regions.texts.isEmpty, "\(path) has no takeout:begin / takeout:end region")
            totalRegions += regions.texts.count
            for text in regions.texts {
                let hits = Self.violations(in: text)
                XCTAssertTrue(hits.isEmpty, "\(path) matches a banned pattern \(hits) in: \(text)")
            }
        }
        XCTAssertGreaterThanOrEqual(totalRegions, Self.docPaths.count)
    }

    func testNoTakeoutStringImpliesIt() throws {
        // Entries already in the catalog (empty until the orchestrator applies app.json).
        let catalog = try xcstringsTexts(
            mentioning: "takeout",
            inFileAt: "ui/Sources/ChronoframeApp/Resources/Localizable.xcstrings"
        )
        for text in catalog {
            let hits = Self.violations(in: text)
            XCTAssertTrue(hits.isEmpty, "Localizable.xcstrings matches a banned pattern \(hits) in: \(text)")
        }

        // Entries waiting to be applied. This list is what keeps the test from passing on nothing.
        let pending = try appJSONTexts()
        XCTAssertFalse(pending.isEmpty, "strings/app.json has no entries")
        for text in pending {
            let hits = Self.violations(in: text)
            XCTAssertTrue(hits.isEmpty, "strings/app.json matches a banned pattern \(hits) in: \(text)")
        }
    }

    func testBannedPatternsActuallyMatchTheirExamples() {
        let mustMatch = [
            "It is safe to delete your photos from Google",
            "You can safely remove them from Google Photos",
            "Delete them from Google once the copy finishes",
            "Your Takeout folder is a backup",
            "Everything from Google is here",
            "Everything in your Google library is here",
            "This frees up space in Google Photos",
            "A complete copy of your library",
            "Nothing is lost",
            "Du kannst sie sicher bei Google löschen",
            "Sie können sie bei Google löschen",
            "Takeout-Ordner entfernen"
        ]
        for example in mustMatch {
            XCTAssertFalse(Self.violations(in: example).isEmpty, "No pattern flags: \(example)")
        }

        let mustPass = [
            "Chronoframe only reads the folder you give it. It does not sign in to Google and does not compare the folder with what is in Google Photos.",
            "Use Google Takeout Date",
            "Undo takes the .json away with its photo when it is unchanged.",
            "No date found. Alternative date Google Takeout, Jun 3, 2019."
        ]
        for example in mustPass {
            XCTAssertTrue(Self.violations(in: example).isEmpty, "A pattern flags: \(example)")
        }
    }

    func testEveryMarkedRegionIsClosed() throws {
        for path in Self.docPaths {
            let regions = try markedRegions(inFileAt: path)
            XCTAssertTrue(regions.problems.isEmpty, "\(path): \(regions.problems)")
            XCTAssertGreaterThanOrEqual(regions.texts.count, 1, "\(path) has no marked region")
            for text in regions.texts {
                XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(path) has an empty region")
            }
        }

        // The scanner itself catches an unclosed, nested and stray marker.
        XCTAssertFalse(Self.scanRegions(in: "<!-- takeout:begin --> text").problems.isEmpty)
        XCTAssertFalse(Self.scanRegions(in: "<!-- takeout:begin --> a <!-- takeout:begin --> b <!-- takeout:end -->").problems.isEmpty)
        XCTAssertFalse(Self.scanRegions(in: "text <!-- takeout:end -->").problems.isEmpty)
        let good = Self.scanRegions(in: "x <!-- takeout:begin -->inside<!-- takeout:end --> y")
        XCTAssertTrue(good.problems.isEmpty)
        XCTAssertEqual(good.texts, ["inside"])
    }

    // MARK: - Scanning

    private static func violations(in text: String) -> [String] {
        let flattened = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let range = NSRange(flattened.startIndex..., in: flattened)
        return bannedPatterns.filter { pattern in
            guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                return true
            }
            return expression.firstMatch(in: flattened, options: [], range: range) != nil
        }
    }

    private static func scanRegions(in text: String) -> (texts: [String], problems: [String]) {
        guard let markers = try? NSRegularExpression(pattern: #"<!--\s*takeout:(begin|end)\s*-->"#) else {
            return ([], ["marker pattern did not compile"])
        }
        let nsText = text as NSString
        var texts: [String] = []
        var problems: [String] = []
        var openEnd: Int?
        for match in markers.matches(in: text, range: NSRange(location: 0, length: nsText.length)) {
            let isBegin = nsText.substring(with: match.range(at: 1)) == "begin"
            if isBegin {
                if openEnd != nil { problems.append("nested takeout:begin at offset \(match.range.location)") }
                openEnd = match.range.location + match.range.length
            } else if let start = openEnd {
                texts.append(nsText.substring(with: NSRange(location: start, length: match.range.location - start)))
                openEnd = nil
            } else {
                problems.append("takeout:end without begin at offset \(match.range.location)")
            }
        }
        if openEnd != nil { problems.append("takeout:begin is never closed") }
        return (texts, problems)
    }

    private func markedRegions(inFileAt relativePath: String) throws -> (texts: [String], problems: [String]) {
        let text = try String(contentsOf: repositoryRoot().appendingPathComponent(relativePath), encoding: .utf8)
        return Self.scanRegions(in: text)
    }

    private func xcstringsTexts(mentioning needle: String, inFileAt relativePath: String) throws -> [String] {
        let url = try repositoryRoot().appendingPathComponent(relativePath)
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        let strings = ((root as? [String: Any])?["strings"] as? [String: Any]) ?? [:]
        var found: [String] = []
        for (key, entry) in strings {
            let values = Self.collectValues(in: entry)
            let all = [key] + values
            if all.contains(where: { $0.range(of: needle, options: .caseInsensitive) != nil }) {
                found.append(contentsOf: all)
            }
        }
        return found
    }

    private func appJSONTexts() throws -> [String] {
        let url = try repositoryRoot().appendingPathComponent("docs/plan/takeout-dates/strings/app.json")
        let entries = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]] ?? []
        return entries.flatMap { entry in
            [entry["key"] as? String, entry["de"] as? String].compactMap { $0 }
        }
    }

    private static func collectValues(in node: Any) -> [String] {
        if let dictionary = node as? [String: Any] {
            var values: [String] = []
            for (key, child) in dictionary {
                if key == "value", let text = child as? String {
                    values.append(text)
                } else {
                    values.append(contentsOf: collectValues(in: child))
                }
            }
            return values
        }
        if let array = node as? [Any] {
            return array.flatMap { collectValues(in: $0) }
        }
        return []
    }

    private enum RepositoryRootError: Error {
        case notFound(String)
    }

    /// This file is `<root>/ui/Tests/ChronoframeAppCoreTests/TakeoutWordingTests.swift`.
    private func repositoryRoot(file: StaticString = #filePath) throws -> URL {
        var url = URL(fileURLWithPath: "\(file)")
        for _ in 0..<4 { url.deleteLastPathComponent() }
        let marker = url.appendingPathComponent("README.md").path
        guard FileManager.default.fileExists(atPath: marker) else {
            throw RepositoryRootError.notFound("\(file)")
        }
        return url
    }
}
