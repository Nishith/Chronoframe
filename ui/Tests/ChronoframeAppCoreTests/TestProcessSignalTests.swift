import Foundation
import XCTest

/// A test run must never signal a process it didn't start. One once ran `ui/build.sh`,
/// whose `pkill -x Chronoframe` quit the developer's open app (chronoframe-planning#92).
final class TestProcessSignalTests: XCTestCase {
    /// Signal tools a test may let a script call, if it puts its own stand-in first on PATH.
    private static let tools = ["pkill", "killall"]

    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ChronoframeAppCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // ui
            .deletingLastPathComponent()
    }

    func testNoTestCodeSignalsAProcess() throws {
        let scripts = try signallingScripts()
        XCTAssertNotNil(scripts["build.sh"], "ui/build.sh quits the app; if it no longer does, update this check")

        var offenders: [String] = []
        var checked = 0
        for folder in ["ui/Tests", "ui/Xcode/UITests"] {
            for file in try files(under: folder, extension: "swift") where file.lastPathComponent != "TestProcessSignalTests.swift" {
                checked += 1
                // Cheap look first: matching every test file line by line takes seconds.
                let source = try String(contentsOf: file, encoding: .utf8)
                guard source.contains("kill") || source.contains("forceTerminate")
                    || scripts.keys.contains(where: { source.contains($0) }) else { continue }
                let code = try code(of: file, commentPrefix: "//")
                offenders += Self.offences(in: code, signallingScripts: scripts)
                    .map { "\(file.lastPathComponent): \($0)" }
            }
        }

        XCTAssertGreaterThan(checked, 0)
        XCTAssertEqual(offenders.sorted(), [], "Put a stand-in for the tool on the script's PATH")
    }

    func testTheCheckCatchesEachWayOfSignalling() {
        let scripts = ["build.sh": Set(["pkill"])]
        func offences(_ code: String) -> Int {
            Self.offences(in: code, signallingScripts: scripts).count
        }

        XCTAssertEqual(offences(#"run("/usr/bin/pkill", ["-x", "Chronoframe"])"#), 1)
        XCTAssertEqual(offences(#"shell("killall Dock")"#), 1)
        XCTAssertEqual(offences("kill(pid, SIGTERM)"), 1)
        XCTAssertEqual(offences(#"shell("kill -9 $PPID")"#), 1)
        XCTAssertEqual(offences("running.forceTerminate()"), 1)
        XCTAssertEqual(offences(#"run("/bin/bash", arguments: ["build.sh"])"#), 1)
        XCTAssertEqual(offences(#"""
        let fake = bin.appendingPathComponent("pkill")
        run("/bin/bash", arguments: ["build.sh"])
        """#), 0)
        XCTAssertEqual(offences("app.terminate()\nlet skill = SIGKILL"), 0)
    }

    private static func offences(in code: String, signallingScripts: [String: Set<String>]) -> [String] {
        var found: [String] = []
        // Signals sent directly: there is no stand-in for these.
        for pattern in [#"\bkill(pg)?\s*\("#, #"\bkill\s+-"#, #"\bforceTerminate\s*\("#] where matches(pattern, in: code) {
            found.append("signals a process (\(pattern))")
        }
        let standIns = Set(tools.filter { code.contains("appendingPathComponent(\"\($0)\")") })
        for tool in tools where !standIns.contains(tool) && matches("\\b\(tool)\\b", in: code) {
            found.append("names \(tool) without a stand-in")
        }
        for (script, needed) in signallingScripts where matches("[\"/]\(NSRegularExpression.escapedPattern(for: script))\"", in: code) {
            for tool in needed.subtracting(standIns).sorted() {
                found.append("runs \(script), which calls \(tool), without a stand-in")
            }
        }
        return found
    }

    private static func matches(_ pattern: String, in text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    /// The repository's shell scripts that call a signal tool, by file name.
    private func signallingScripts() throws -> [String: Set<String>] {
        var scripts: [String: Set<String>] = [:]
        for folder in ["ui", "ui/Packaging", "script"] {
            let directory = repositoryRoot.appendingPathComponent(folder)
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            for name in names where name.hasSuffix(".sh") {
                let code = try code(of: directory.appendingPathComponent(name), commentPrefix: "#")
                let called = Self.tools.filter { Self.matches("\\b\($0)\\b", in: code) }
                if !called.isEmpty {
                    scripts[name] = Set(called)
                }
            }
        }
        return scripts
    }

    private func files(under folder: String, extension pathExtension: String) throws -> [URL] {
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(
            at: repositoryRoot.appendingPathComponent(folder),
            includingPropertiesForKeys: nil
        ))
        return enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == pathExtension }
    }

    /// The file without its whole-line comments.
    private func code(of file: URL, commentPrefix: String) throws -> String {
        try String(contentsOf: file, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix(commentPrefix) }
            .joined(separator: "\n")
    }
}
