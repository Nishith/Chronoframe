import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

final class GuardianVerifySchedulePersistenceTests: XCTestCase {
    private var directory: URL!
    private let identity = GuardianLibraryIdentity(libraryUUID: "verify-schedule-test")
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GuardianVerifySchedulePersistenceTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        directory = nil
        try super.tearDownWithError()
    }

    private func makeVerify() -> GuardianVerifyFileSchedulePersistence {
        let directory = self.directory!
        return GuardianVerifyFileSchedulePersistence(stateDirectory: { _ in directory })
    }

    private var sharedURL: URL { directory.appendingPathComponent("schedule.json") }
    private var ownURL: URL { directory.appendingPathComponent("verify_schedule.json") }

    /// What the hidden Guardian workspace writes to `schedule.json` (same encoding).
    private func writeGuardianSchedule(_ state: GuardianScheduleState) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(state).write(to: sharedURL)
    }

    func testVerifyAndGuardianKeepSeparateSchedules() throws {
        let verify = makeVerify()
        let verifyState = GuardianScheduleState(nextRunAt: t0.addingTimeInterval(604_800), lastAttemptedAt: t0, lastSucceededAt: t0)
        verify.save(verifyState, for: identity)

        // The hidden Guardian workspace writes its own file for the same identity.
        let guardianState = GuardianScheduleState(nextRunAt: t0.addingTimeInterval(1), lastAttemptedAt: nil, lastSucceededAt: nil)
        try writeGuardianSchedule(guardianState)

        XCTAssertEqual(verify.load(for: identity), verifyState, "Guardian's write must not replace Verify's dates")
        XCTAssertTrue(FileManager.default.fileExists(atPath: ownURL.path))

        // And Verify's later save leaves Guardian's file as Guardian wrote it.
        let before = try Data(contentsOf: sharedURL)
        verify.save(GuardianScheduleState(nextRunAt: t0.addingTimeInterval(9), lastAttemptedAt: t0, lastSucceededAt: t0), for: identity)
        XCTAssertEqual(try Data(contentsOf: sharedURL), before)
    }

    func testFirstLoadReadsTheOldSharedFileOnceAndNextSaveMovesItOver() throws {
        let legacy = GuardianScheduleState(nextRunAt: t0.addingTimeInterval(100), lastAttemptedAt: t0, lastSucceededAt: t0)
        try writeGuardianSchedule(legacy)
        let verify = makeVerify()

        XCTAssertEqual(verify.load(for: identity), legacy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ownURL.path), "loading writes nothing")

        let advanced = GuardianScheduleState(nextRunAt: t0.addingTimeInterval(700), lastAttemptedAt: t0.addingTimeInterval(600), lastSucceededAt: t0.addingTimeInterval(600))
        verify.save(advanced, for: identity)
        XCTAssertEqual(verify.load(for: identity), advanced)

        // Once Verify has its own file, the shared one is no longer consulted.
        try writeGuardianSchedule(GuardianScheduleState(nextRunAt: t0, lastAttemptedAt: nil, lastSucceededAt: nil))
        XCTAssertEqual(verify.load(for: identity), advanced)
    }

    func testMissingOrCorruptFilesReadAsFresh() throws {
        let verify = makeVerify()
        XCTAssertEqual(verify.load(for: identity), GuardianScheduleState())

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: ownURL)
        try writeGuardianSchedule(GuardianScheduleState(nextRunAt: t0, lastAttemptedAt: t0, lastSucceededAt: t0))
        XCTAssertEqual(verify.load(for: identity), GuardianScheduleState(), "a corrupt own file is not papered over with the shared one")
    }

    func testDefaultFileLivesBesideTheManifest() {
        XCTAssertEqual(GuardianVerifyFileSchedulePersistence.fileName, "verify_schedule.json")
        XCTAssertEqual(
            GuardianPaths.verifyScheduleURL(for: identity).deletingLastPathComponent(),
            GuardianPaths.manifestURL(for: identity).deletingLastPathComponent()
        )
        XCTAssertEqual(GuardianPaths.verifyScheduleURL(for: identity).lastPathComponent, "verify_schedule.json")
    }
}
