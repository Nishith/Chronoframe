import Foundation
import XCTest
@testable import ChronoframeCore

/// INV-31 through Organize: an edited variant is planned beside its original
/// as `<original destination stem>-edited.<ext>`, so Deduplicate still
/// recognises it in the organized library.
final class EditedVariantDestinationsTests: CompanionFixtureTestCase {
    // AGENTS-INVARIANT: 31
    func testOrganizeKeepsEditedVariantBesideItsOriginal() async throws {
        let original = try write("original bytes", to: sourceRoot, "IMG_20260419_120000.heic")
        let variant = try write("edited bytes", to: sourceRoot, "IMG_20260419_120000-edited.jpg")
        let other = try write("other bytes", to: sourceRoot, "IMG_20260419_130000.jpg")

        let result = try await DryRunPlanner().planAsync(sourceRoot: sourceRoot, destinationRoot: destinationRoot)
        let synchronous = try DryRunPlanner().plan(sourceRoot: sourceRoot, destinationRoot: destinationRoot)

        for transfers in [result.transfers, synchronous.transfers] {
            let bySource = Dictionary(uniqueKeysWithValues: transfers.map { ($0.sourcePath, $0) })
            let originalDestination = try XCTUnwrap(bySource[original.path]).destinationPath
            let variantDestination = try XCTUnwrap(bySource[variant.path]).destinationPath
            let otherDestination = try XCTUnwrap(bySource[other.path]).destinationPath

            let originalURL = URL(fileURLWithPath: originalDestination)
            XCTAssertEqual(
                variantDestination,
                originalURL.deletingLastPathComponent()
                    .appendingPathComponent(originalURL.deletingPathExtension().lastPathComponent + "-edited.jpg")
                    .path
            )
            XCTAssertEqual(Set(transfers.map { $0.destinationPath.lowercased() }).count, transfers.count)

            // Deduplicate links the organized names again.
            let detected = DeduplicatePairDetector.detectEditedVariants(
                in: [originalDestination, variantDestination, otherDestination]
            )
            XCTAssertEqual(detected, [variantDestination: originalDestination])
        }

        let review = try XCTUnwrap(result.previewReviewItems.first { $0.sourcePath == variant.path })
        XCTAssertEqual(review.plannedDestinationPath, result.transfers.first { $0.sourcePath == variant.path }?.destinationPath)
    }

    // AGENTS-INVARIANT: 31
    func testVariantOfAnOriginalAlreadyInDestinationLandsBesideIt() async throws {
        let existing = try write("original bytes", to: destinationRoot, "2026/04/19/2026-04-19_004.heic")
        try write("original bytes", to: sourceRoot, "IMG_20260419_120000.heic")
        let variant = try write("edited bytes", to: sourceRoot, "IMG_20260419_120000-edited.jpg")

        let result = try await DryRunPlanner().planAsync(sourceRoot: sourceRoot, destinationRoot: destinationRoot)

        let transfer = try XCTUnwrap(result.transfers.first { $0.sourcePath == variant.path })
        XCTAssertEqual(
            transfer.destinationPath,
            existing.deletingLastPathComponent().appendingPathComponent("2026-04-19_004-edited.jpg").path
        )
    }

    // AGENTS-INVARIANT: 4
    // AGENTS-INVARIANT: 31
    func testRelinkKeepsPlannedNameWhenLinkedNameIsTaken() {
        let identity = FileIdentity(size: 1, digest: "a")
        let transfers = [
            PlannedTransfer(sourcePath: "/s/x.heic", destinationPath: "/d/2026-04-19_001.heic", identity: identity, dateBucket: "2026-04-19", isDuplicate: false),
            PlannedTransfer(sourcePath: "/s/x-edited.jpg", destinationPath: "/d/2026-04-19_002.jpg", identity: identity, dateBucket: "2026-04-19", isDuplicate: false),
        ]

        let onDisk = EditedVariantDestinations.relink(transfers, fileExists: { $0 == "/d/2026-04-19_001-edited.jpg" })
        XCTAssertEqual(onDisk, transfers)

        let free = EditedVariantDestinations.relink(transfers, fileExists: { _ in false })
        XCTAssertEqual(free[1].destinationPath, "/d/2026-04-19_001-edited.jpg")
        XCTAssertEqual(free[0], transfers[0])
    }

    // AGENTS-INVARIANT: 31
    func testRelinkLeavesTwoVariantsClaimingOneNameAlone() {
        let identity = FileIdentity(size: 1, digest: "a")
        let transfers = [
            PlannedTransfer(sourcePath: "/s/x.heic", destinationPath: "/d/2026-04-19_001.heic", identity: identity, dateBucket: "2026-04-19", isDuplicate: false),
            PlannedTransfer(sourcePath: "/s/x-edited.jpg", destinationPath: "/d/2026-04-19_002.jpg", identity: identity, dateBucket: "2026-04-19", isDuplicate: false),
            PlannedTransfer(sourcePath: "/s/X-EDITED.jpg", destinationPath: "/d/2026-04-19_003.jpg", identity: identity, dateBucket: "2026-04-19", isDuplicate: false),
        ]

        XCTAssertEqual(EditedVariantDestinations.relink(transfers, fileExists: { _ in false }), transfers)
    }

    // AGENTS-INVARIANT: 31
    func testRelinkOntoAlreadyInDestinationOwnerUpdatesDateBucketAndHistogram() async throws {
        // Existing original lives in 2023-07-04, while the edited variant carries a 2026-04-19 filename date.
        let existing = try write("original bytes", to: destinationRoot, "2023/07/04/2023-07-04_004.heic")
        try write("original bytes", to: sourceRoot, "IMG_20260419_120000.heic")
        let variant = try write("edited bytes", to: sourceRoot, "IMG_20260419_120000-edited.jpg")

        for result in [
            try DryRunPlanner().plan(sourceRoot: sourceRoot, destinationRoot: destinationRoot),
            try await DryRunPlanner().planAsync(sourceRoot: sourceRoot, destinationRoot: destinationRoot),
        ] {
            let transfer = try XCTUnwrap(result.transfers.first { $0.sourcePath == variant.path })
            XCTAssertEqual(
                transfer.destinationPath,
                existing.deletingLastPathComponent().appendingPathComponent("2023-07-04_004-edited.jpg").path
            )
            XCTAssertEqual(transfer.dateBucket, "2023-07-04")
            XCTAssertEqual(result.dateHistogram.map(\.key), ["2023-07"])
            XCTAssertEqual(result.dateHistogram.map(\.plannedCount), [1])
        }
    }

    // AGENTS-INVARIANT: 31
    func testUniqueVariantRelinkedBesideDuplicateOriginalStaysNewNotExactCopy() async throws {
        // Folder A holds the primary copy of the original; Folder B holds a duplicate original
        // plus a unique -edited variant beside that duplicate.
        try write("same original bytes", to: sourceRoot, "A/IMG_20260419_120000.heic")
        try write("same original bytes", to: sourceRoot, "B/IMG_20260419_120000.heic")
        let variant = try write("unique edited bytes", to: sourceRoot, "B/IMG_20260419_120000-edited.jpg")

        for result in [
            try DryRunPlanner().plan(sourceRoot: sourceRoot, destinationRoot: destinationRoot),
            try await DryRunPlanner().planAsync(sourceRoot: sourceRoot, destinationRoot: destinationRoot),
        ] {
            let variantTransfer = try XCTUnwrap(result.transfers.first { $0.sourcePath == variant.path })
            // It borrows the original's folder, but its own bytes are unique:
            // never label or count it as an exact copy.
            XCTAssertFalse(variantTransfer.isDuplicate, "A unique edit must not be marked an exact copy")
            XCTAssertTrue(variantTransfer.destinationPath.contains("/Duplicate/"))

            let actualDuplicateTransfers = result.transfers.filter(\.isDuplicate).count
            let actualNewTransfers = result.transfers.filter { !$0.isDuplicate }.count
            XCTAssertEqual(result.counts.duplicateCount, actualDuplicateTransfers)
            XCTAssertEqual(result.counts.newCount, actualNewTransfers)

            let variantReview = try XCTUnwrap(result.previewReviewItems.first { $0.sourcePath == variant.path })
            XCTAssertEqual(variantReview.status, .ready)
            XCTAssertFalse(variantReview.issues.contains(.duplicate))
            XCTAssertEqual(variantReview.plannedDestinationPath, variantTransfer.destinationPath)
        }
    }

    // AGENTS-INVARIANT: 31
    func testExactCopyVariantRelinkedBesidePrimaryOriginalStaysExactCopy() async throws {
        // Folder A holds an edited file that is hashed first (primary); Folder B holds a primary
        // original plus an identical copy of the edited bytes as IMG_20260419_120000-edited.jpg.
        try write("shared edited bytes", to: sourceRoot, "A/IMG_20260419_110000.jpg")
        try write("primary original bytes", to: sourceRoot, "B/IMG_20260419_120000.heic")
        let variant = try write("shared edited bytes", to: sourceRoot, "B/IMG_20260419_120000-edited.jpg")

        for result in [
            try DryRunPlanner().plan(sourceRoot: sourceRoot, destinationRoot: destinationRoot),
            try await DryRunPlanner().planAsync(sourceRoot: sourceRoot, destinationRoot: destinationRoot),
        ] {
            let variantTransfer = try XCTUnwrap(result.transfers.first { $0.sourcePath == variant.path })
            // It moves beside its original, but its bytes are still a copy.
            XCTAssertTrue(variantTransfer.isDuplicate, "An exact-copy variant stays an exact copy after relinking")
            XCTAssertFalse(variantTransfer.destinationPath.contains("/Duplicate/"))

            let actualDuplicateTransfers = result.transfers.filter(\.isDuplicate).count
            let actualNewTransfers = result.transfers.filter { !$0.isDuplicate }.count
            XCTAssertEqual(result.counts.duplicateCount, actualDuplicateTransfers)
            XCTAssertEqual(result.counts.newCount, actualNewTransfers)

            let variantReview = try XCTUnwrap(result.previewReviewItems.first { $0.sourcePath == variant.path })
            XCTAssertEqual(variantReview.status, .duplicate)
            XCTAssertEqual(variantReview.plannedDestinationPath, variantTransfer.destinationPath)
        }
    }

    // AGENTS-INVARIANT: 31
    func testRelinkHandlesUnknownExistingOwnerDuplicateOnlyOwnerAndFailClosedCollision() async throws {
        // 1. Existing owner in Unknown_Date: dated variant adopts Unknown_Date bucket.
        let existingUnknown = try write("unknown original", to: destinationRoot, "Unknown_Date/Unknown_002.heic")
        try write("unknown original", to: sourceRoot, "IMG_20260419_120000.heic")
        let unknownVariant = try write("unknown edited", to: sourceRoot, "IMG_20260419_120000-edited.jpg")

        // 2. Existing owner ONLY in Duplicate/: variant adopts owner's folder and bucket, but stays new.
        let existingDupOnly = try write("duponly original", to: destinationRoot, "Duplicate/2023/07/04/2023-07-04_001.heic")
        try write("duponly original", to: sourceRoot, "IMG_20260420_120000.heic")
        let dupOnlyVariant = try write("duponly edited", to: sourceRoot, "IMG_20260420_120000-edited.jpg")

        // 3. Negative fail-closed case: linked name already exists on disk -> variant keeps its own bucket & status.
        try write("blocked original", to: destinationRoot, "2022/01/02/2022-01-02_001.heic")
        try write("pre-existing edited", to: destinationRoot, "2022/01/02/2022-01-02_001-edited.jpg")
        try write("blocked original", to: sourceRoot, "IMG_20260421_120000.heic")
        let blockedVariant = try write("blocked edited new", to: sourceRoot, "IMG_20260421_120000-edited.jpg")

        let result = try await DryRunPlanner().planAsync(sourceRoot: sourceRoot, destinationRoot: destinationRoot)

        let tUnknown = try XCTUnwrap(result.transfers.first { $0.sourcePath == unknownVariant.path })
        XCTAssertEqual(tUnknown.destinationPath, existingUnknown.deletingLastPathComponent().appendingPathComponent("Unknown_002-edited.jpg").path)
        XCTAssertEqual(tUnknown.dateBucket, "Unknown_Date")
        XCTAssertFalse(tUnknown.isDuplicate)

        let tDupOnly = try XCTUnwrap(result.transfers.first { $0.sourcePath == dupOnlyVariant.path })
        XCTAssertEqual(tDupOnly.destinationPath, existingDupOnly.deletingLastPathComponent().appendingPathComponent("2023-07-04_001-edited.jpg").path)
        XCTAssertEqual(tDupOnly.dateBucket, "2023-07-04")
        XCTAssertFalse(tDupOnly.isDuplicate)

        let tBlocked = try XCTUnwrap(result.transfers.first { $0.sourcePath == blockedVariant.path })
        XCTAssertEqual(tBlocked.dateBucket, "2026-04-21")
        XCTAssertFalse(tBlocked.isDuplicate)
        XCTAssertTrue(tBlocked.destinationPath.contains("/2026/04/21/"))

        XCTAssertEqual(result.counts.newCount, 3)
        XCTAssertEqual(result.counts.duplicateCount, 0)
    }
}
