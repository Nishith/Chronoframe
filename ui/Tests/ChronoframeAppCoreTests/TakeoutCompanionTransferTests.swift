import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// A matched Google Takeout `.json` copies, verifies, is receipted and is
/// undone as an ordinary companion job: the real planner, `TransferExecutor`
/// and `RevertExecutor` over temp folders (CONTRACTS C-07).
@MainActor
final class TakeoutCompanionTransferTests: XCTestCase {
    private var builders: [TakeoutFixtureBuilder] = []

    override func setUp() async throws {
        builders = []
    }

    override func tearDown() async throws {
        for builder in builders {
            builder.remove()
        }
        builders = []
    }

    // MARK: - Helpers

    private struct Fixture {
        var builder: TakeoutFixtureBuilder
        var destinationRoot: URL
        var photo: URL
        var sidecar: URL
        var plan: DryRunPlanningResult
        var photoDestination: URL
        var sidecarDestination: URL
    }

    private final class Box<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Value] = []
        func append(_ value: Value) { lock.lock(); stored.append(value); lock.unlock() }
        var values: [Value] { lock.lock(); defer { lock.unlock() }; return stored }
    }

    private func makeBuilder() throws -> TakeoutFixtureBuilder {
        let builder = try TakeoutFixtureBuilder()
        builders.append(builder)
        return builder
    }

    private func planner(for builder: TakeoutFixtureBuilder) -> DryRunPlanner {
        DryRunPlanner(
            dateResolver: FileDateResolver(
                metadataReader: builder.metadataReader,
                scanDateProvider: { TakeoutFixtureBuilder.scanDate }
            )
        )
    }

    private func makeFixture(existingDestinationName: Bool = false) throws -> Fixture {
        let builder = try makeBuilder()
        let destinationRoot = builder.containerURL.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        let files: TakeoutFixtureFiles
        if existingDestinationName {
            files = try builder.tf18ExistingDestination(destinationRoot: destinationRoot)
        } else {
            files = try builder.tf01Plain()
        }
        let photo = try XCTUnwrap(files.media.first)
        let sidecar = try XCTUnwrap(files.sidecars.first)
        let plan = try planner(for: builder).plan(sourceRoot: builder.takeoutURL, destinationRoot: destinationRoot)
        let photoJob = try XCTUnwrap(plan.transfers.first { $0.sourcePath == photo.path })
        let sidecarPath = photoJob.destinationPath + ".json"
        if !existingDestinationName {
            XCTAssertEqual(plan.transfers.count, 2)
            XCTAssertEqual(plan.transfers.first { $0.sourcePath == sidecar.path }?.destinationPath, sidecarPath)
        }
        return Fixture(
            builder: builder,
            destinationRoot: destinationRoot,
            photo: photo,
            sidecar: sidecar,
            plan: plan,
            photoDestination: URL(fileURLWithPath: photoJob.destinationPath),
            sidecarDestination: URL(fileURLWithPath: sidecarPath)
        )
    }

    private func loadAuditReceipt(in destinationRoot: URL) throws -> RevertReceipt {
        let logs = destinationRoot.appendingPathComponent(".organize_logs", isDirectory: true)
        let receiptURL = try XCTUnwrap(
            try FileManager.default.contentsOfDirectory(at: logs, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("audit_receipt_") && $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
                .last
        )
        return try RevertExecutor().loadReceipt(at: receiptURL)
    }

    /// Name, size and modification time of every item under `root`.
    private func snapshot(of root: URL) throws -> [String: String] {
        var entries: [String: String] = [:]
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys))
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: Set(keys))
            let relative = String(url.path.dropFirst(root.path.count))
            entries[relative] = "\(values.fileSize ?? -1)|\(values.contentModificationDate?.timeIntervalSince1970 ?? -1)"
        }
        return entries
    }

    // MARK: - Copy

    // AGENTS-INVARIANT: TKO-A
    // AGENTS-INVARIANT: 7
    // AGENTS-INVARIANT: 9
    func testSidecarCopyIsByteIdenticalVerifiedAndReceipted() throws {
        let fixture = try makeFixture()
        let logs = fixture.destinationRoot.appendingPathComponent(".organize_logs", isDirectory: true)
        let sidecarSource = fixture.sidecar.path
        let observations = Box<Bool>()

        // At the moment the sidecar's bytes are copied, a PENDING audit receipt
        // must already exist on disk (INV-09).
        @Sendable func pendingReceiptExists() -> Bool {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: logs.path)) ?? []
            return names.contains { name in
                guard name.hasPrefix("audit_receipt_"), name.hasSuffix(".json"),
                      let data = try? Data(contentsOf: logs.appendingPathComponent(name)),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    return false
                }
                return object["status"] as? String == "PENDING"
            }
        }
        let system = TransferFileCopyStrategy.system
        let strategy = TransferFileCopyStrategy(
            clone: { source, destination in
                if source == sidecarSource { observations.append(pendingReceiptExists()) }
                return system.clone(source, destination)
            },
            copyAll: { source, destination in
                if source == sidecarSource { observations.append(pendingReceiptExists()) }
                return system.copyAll(source, destination)
            },
            copyMetadata: system.copyMetadata
        )

        let result = try CompanionExecution.run(
            plan: fixture.plan,
            destinationRoot: fixture.destinationRoot,
            executor: TransferExecutor(fileCopyStrategy: strategy)
        )

        XCTAssertEqual(result.copiedCount, 2)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertFalse(observations.values.isEmpty)
        XCTAssertTrue(observations.values.allSatisfy { $0 })

        // Byte-identical to the source.
        XCTAssertEqual(try Data(contentsOf: fixture.sidecarDestination), try Data(contentsOf: fixture.sidecar))
        XCTAssertEqual(fixture.sidecarDestination.lastPathComponent, "2019-06-03_001.jpg.json")

        // Verified: the receipt hash is the source identity and re-hashing the
        // written file gives the same value (INV-07).
        let receipt = try loadAuditReceipt(in: fixture.destinationRoot)
        let entry = try XCTUnwrap(receipt.transfers.first { $0.source == sidecarSource })
        XCTAssertEqual(entry.dest, fixture.sidecarDestination.path)
        XCTAssertEqual(entry.hash, try FileIdentityHasher().hashIdentity(at: fixture.sidecar).rawValue)
        XCTAssertEqual(entry.hash, try FileIdentityHasher().hashIdentity(at: fixture.sidecarDestination).rawValue)
        XCTAssertEqual(receipt.status, "COMPLETED")
        XCTAssertEqual(
            Set(receipt.transfers.map(\.dest)),
            [fixture.photoDestination.path, fixture.sidecarDestination.path]
        )
    }

    // AGENTS-INVARIANT: 7
    func testSidecarCopyThatFailsVerificationIsRemoved() throws {
        let fixture = try makeFixture()
        let sidecarSource = fixture.sidecar.path
        let system = TransferFileCopyStrategy.system
        // Force a real copy of the sidecar, then damage the written file.
        let strategy = TransferFileCopyStrategy(
            clone: { source, destination in
                source == sidecarSource ? -1 : system.clone(source, destination)
            },
            copyAll: { source, destination in
                let status = system.copyAll(source, destination)
                if source == sidecarSource, status == 0, let handle = FileHandle(forWritingAtPath: destination) {
                    handle.seekToEndOfFile()
                    handle.write(Data("damaged".utf8))
                    try? handle.close()
                }
                return status
            },
            copyMetadata: system.copyMetadata
        )
        let sourceBytes = try Data(contentsOf: fixture.sidecar)

        let result = try CompanionExecution.run(
            plan: fixture.plan,
            destinationRoot: fixture.destinationRoot,
            executor: TransferExecutor(fileCopyStrategy: strategy)
        )

        XCTAssertEqual(result.copiedCount, 1)
        XCTAssertEqual(result.failedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.photoDestination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.sidecarDestination.path))
        XCTAssertEqual(try Data(contentsOf: fixture.sidecar), sourceBytes)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: fixture.photoDestination.deletingLastPathComponent().path)
        XCTAssertEqual(leftovers, [fixture.photoDestination.lastPathComponent])
    }

    // AGENTS-INVARIANT: 1
    func testSourceFolderIsUnchangedAfterTheCopy() throws {
        let fixture = try makeFixture()
        let before = try snapshot(of: fixture.builder.takeoutURL)
        let sidecarBefore = try Data(contentsOf: fixture.sidecar)

        try CompanionExecution.run(plan: fixture.plan, destinationRoot: fixture.destinationRoot)
        XCTAssertEqual(try snapshot(of: fixture.builder.takeoutURL), before)

        _ = RevertExecutor().revert(
            receipt: try loadAuditReceipt(in: fixture.destinationRoot),
            destinationBoundary: fixture.destinationRoot
        )
        XCTAssertEqual(try snapshot(of: fixture.builder.takeoutURL), before)
        XCTAssertEqual(try Data(contentsOf: fixture.sidecar), sidecarBefore)
        // Nothing is written beside the sources, hidden files included.
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: fixture.sidecar.deletingLastPathComponent().path).sorted(),
            ["IMG_20190603_153000.jpg", "IMG_20190603_153000.jpg.json"]
        )
    }

    // MARK: - Undo

    // AGENTS-INVARIANT: TKO-A
    // AGENTS-INVARIANT: 8
    func testUndoRemovesTheSidecarWithItsPhotoWhenTheHashMatches() throws {
        let fixture = try makeFixture()
        try CompanionExecution.run(plan: fixture.plan, destinationRoot: fixture.destinationRoot)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.sidecarDestination.path))

        let receipt = try loadAuditReceipt(in: fixture.destinationRoot)
        XCTAssertTrue(receipt.transfers.allSatisfy { !$0.hash.isEmpty })
        let result = RevertExecutor().revert(receipt: receipt, destinationBoundary: fixture.destinationRoot)

        XCTAssertEqual(result.revertedCount, 2)
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.photoDestination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.sidecarDestination.path))
    }

    // AGENTS-INVARIANT: TKO-A
    // AGENTS-INVARIANT: 8
    func testUndoLeavesAnAlteredSidecarInPlace() throws {
        let fixture = try makeFixture()
        try CompanionExecution.run(plan: fixture.plan, destinationRoot: fixture.destinationRoot)
        try Data("the user kept editing this sidecar".utf8).write(to: fixture.sidecarDestination)

        let result = RevertExecutor().revert(
            receipt: try loadAuditReceipt(in: fixture.destinationRoot),
            destinationBoundary: fixture.destinationRoot
        )

        XCTAssertEqual(result.revertedCount, 1)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.photoDestination.path))
        XCTAssertEqual(
            try String(contentsOf: fixture.sidecarDestination, encoding: .utf8),
            "the user kept editing this sidecar"
        )
    }

    // MARK: - Never overwrites

    // AGENTS-INVARIANT: 4
    func testSidecarCopyNeverOverwritesAnExistingFile() throws {
        // Planned around a name that is already taken: the sidecar is listed, not copied.
        let taken = try makeFixture(existingDestinationName: true)
        let takenSidecarDestination = taken.destinationRoot.appendingPathComponent("2019/06/03/2019-06-03_001.jpg.json")
        XCTAssertEqual(taken.plan.transfers.map(\.sourcePath), [taken.photo.path])
        XCTAssertEqual(
            taken.plan.copyPlan.unresolvedCompanions,
            [UnresolvedCompanion(sourcePath: taken.sidecar.path, reason: .nameTaken)]
        )
        try CompanionExecution.run(plan: taken.plan, destinationRoot: taken.destinationRoot)
        XCTAssertEqual(try String(contentsOf: takenSidecarDestination, encoding: .utf8), "already here\n")

        // A file that appears at the sidecar's name after planning is kept too.
        let late = try makeFixture()
        try FileManager.default.createDirectory(
            at: late.sidecarDestination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("arrived after the preview".utf8).write(to: late.sidecarDestination)
        try CompanionExecution.run(plan: late.plan, destinationRoot: late.destinationRoot)
        XCTAssertEqual(try String(contentsOf: late.sidecarDestination, encoding: .utf8), "arrived after the preview")
    }

    // MARK: - Engine sidecar count

    func testSidecarCountComesFromTheReceiptNotTheExtensionAlone() async throws {
        let builder = try makeBuilder()
        let files = try builder.tf01Plain()
        let photo = try XCTUnwrap(files.media.first)
        let sidecar = try XCTUnwrap(files.sidecars.first)
        let destination = builder.containerURL.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let engine = SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: TakeoutStubProfilesRepository(
                profilesFileURL: builder.containerURL.appendingPathComponent("profiles.yaml")
            )
        )
        var summary: RunSummary?
        for try await event in try engine.start(
            RunConfiguration(mode: .transfer, sourcePath: builder.takeoutURL.path, destinationPath: destination.path)
        ) {
            if case let .complete(final) = event { summary = final }
        }

        let finished = try XCTUnwrap(summary)
        XCTAssertEqual(finished.status, .finished)
        XCTAssertEqual(finished.metrics.copiedCount, 2)
        XCTAssertEqual(finished.metrics.plannedCompanionCount, 1)
        // The receipt names a destination ending `.json`; it counts as a sidecar.
        XCTAssertEqual(finished.metrics.copiedCompanionCount, 1)

        let record = try RunOutcomeRecordIO.read(
            at: URL(fileURLWithPath: try XCTUnwrap(finished.artifacts.outcomeRecordPath))
        )
        let item = try XCTUnwrap(record.items.first { $0.sourcePath == sidecar.path })
        XCTAssertEqual(item.role, .companion)
        XCTAssertEqual(item.ownerSourcePath, photo.path)
        XCTAssertEqual(item.outcome, .copiedVerified)
    }
}

private final class TakeoutStubProfilesRepository: ProfilesRepositorying {
    private let storedProfilesFileURL: URL

    init(profilesFileURL: URL) {
        self.storedProfilesFileURL = profilesFileURL
    }

    func profilesFileURL() -> URL { storedProfilesFileURL }
    func loadProfiles() throws -> [Profile] { [] }
    func save(profile: Profile) throws {}
    func deleteProfile(named name: String) throws {}
}
