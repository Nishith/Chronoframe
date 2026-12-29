import Foundation
import XCTest
@testable import ChronoframeAppCore

/// Unit tests must not write into the developer's real home folder. Foundation ignores `HOME`
/// for its folder URLs and honors `CFFIXED_USER_HOME`, so the test scripts export both.
final class TestHomeIsolationTests: XCTestCase {
    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ChronoframeAppCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // ui
            .deletingLastPathComponent()
    }

    func testFoundationFoldersAreUnderTheIsolatedHome() throws {
        let isolatedHome = resolved(repositoryRoot.appendingPathComponent(".tmp/home").path)
        let home = ProcessInfo.processInfo.environment["HOME"].map(resolved)
        try XCTSkipUnless(
            home == isolatedHome,
            "Not run through script/swift_local.sh or the CI scripts, which set HOME to .tmp/home"
        )

        let folders = [
            "NSHomeDirectory": NSHomeDirectory(),
            "homeDirectoryForCurrentUser": FileManager.default.homeDirectoryForCurrentUser.path,
            "Application Support": RuntimePaths.applicationSupportDirectory().path,
            "Caches": FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].path,
        ]
        for (name, path) in folders {
            XCTAssertTrue(
                (resolved(path) + "/").hasPrefix(isolatedHome + "/"),
                "\(name) is \(path), outside \(isolatedHome): export CFFIXED_USER_HOME"
            )
        }
    }

    /// `CFFIXED_USER_HOME` does not move preferences: cfprefsd writes a suite named without a
    /// path into the real ~/Library/Preferences. A path as the name keeps the file there.
    func testDefaultsSuitesMadeByTestsAreFilesInTheTemporaryDirectory() throws {
        let suiteName = temporaryDefaultsSuiteName("TestHomeIsolationTests")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: "written")
        defaults.synchronize()

        XCTAssertTrue(suiteName.hasPrefix(NSTemporaryDirectory()))
        let file = suiteName + ".plist"
        let written = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in FileManager.default.fileExists(atPath: file) },
            object: nil
        )
        wait(for: [written], timeout: 10)
    }

    func testEveryTestFileThatOpensADefaultsSuiteNamesItWithAPath() throws {
        let tests = repositoryRoot.appendingPathComponent("ui/Tests")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil))
        var offenders: [String] = []
        var checked = 0
        for case let file as URL in files where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            guard source.contains("UserDefaults(suiteName:") else { continue }
            checked += 1
            if !source.contains("temporaryDefaultsSuiteName(") {
                offenders.append(file.lastPathComponent)
            }
        }

        XCTAssertGreaterThan(checked, 0)
        XCTAssertEqual(offenders.sorted(), [], "Name the suite with temporaryDefaultsSuiteName(_:)")
    }

    private func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }
}
