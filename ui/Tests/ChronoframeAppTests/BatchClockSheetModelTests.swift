#if canImport(ChronoframeAppCore)
@testable import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
@testable import ChronoframeCore
#endif
import Foundation
import XCTest
@testable import ChronoframeApp

/// BCL WP-05: the sheet's selection, debounce and off-main preview state,
/// tested without SwiftUI. No UndoManager is created here (D-BCL-116).
@MainActor
final class BatchClockSheetModelTests: XCTestCase {
    /// 2024-06-15 12:00:00 UTC.
    private let noon = Date(timeIntervalSince1970: 1_718_452_800)

    private let context = BatchClockContext(
        sourceRoot: "/src",
        destinationRoot: "/dst",
        folderStructure: .yyyyMMDD
    )

    private func makeItem(
        _ number: Int,
        folder: String = "trip",
        hourOffset: Double = 0,
        camera: String? = "Canon EOS R5",
        status: PreviewReviewStatus = .ready,
        fileExtension: String = "JPG"
    ) -> PreviewReviewItem {
        PreviewReviewItem(
            sourcePath: "/src/\(folder)/IMG_\(String(format: "%04d", number)).\(fileExtension)",
            identityRawValue: "\(1_000 + number)_digest\(number)",
            resolvedDate: noon.addingTimeInterval(hourOffset * 3_600),
            dateSource: .photoMetadata,
            dateConfidence: .high,
            plannedDestinationPath: nil,
            status: status,
            issues: [],
            bucketTimeZoneOffsetSeconds: 0,
            cameraModel: camera
        )
    }

    private func makeBatchResult() -> BatchClockApplyResult {
        BatchClockApplyResult(
            batch: ReviewOverrideBatchRecord(
                id: UUID(), createdAt: Date(), kind: "shift", detail: "{}", itemCount: 1, undoneAt: nil
            ),
            applied: 1
        )
    }

    private func makeModel(
        _ items: [PreviewReviewItem],
        applier: BatchClockSheetModel.Applier? = nil,
        loadPartners: @escaping @Sendable ([String]) async -> [String: [String]] = { _ in [:] },
        computePreview: @escaping @Sendable (
            [PreviewReviewItem], BatchClockSelection, BatchClockCorrection, [String: [String]], BatchClockContext
        ) -> BatchClockPreview = { items, selection, correction, partners, context in
            BatchClockPlanner.preview(
                items: items, selection: selection, correction: correction, partners: partners, context: context
            )
        }
    ) -> BatchClockSheetModel {
        BatchClockSheetModel(
            items: items,
            context: context,
            applier: applier ?? BatchClockSheetModel.Applier(
                apply: { _, _ in nil },
                failureMessage: { nil }
            ),
            loadPartners: loadPartners,
            computePreview: computePreview,
            debounce: .milliseconds(5)
        )
    }

    // MARK: - Scope

    func testNoFilterMeansEverythingInThisPreview() async {
        let items = (0..<5).map { makeItem($0, folder: $0 < 3 ? "a" : "b") }
        let model = makeModel(items)
        await model.prepare()

        XCTAssertTrue(model.selection.isEmpty)
        XCTAssertTrue(model.isEverythingSelected)
        XCTAssertEqual(BatchClockCopy.everythingInThisPreview, "Everything in this preview")
        XCTAssertEqual(model.preview?.selectedCount, 5)

        model.selectedFolders = ["/src/a"]
        await model.waitUntilIdle()
        XCTAssertFalse(model.isEverythingSelected)
        XCTAssertEqual(model.preview?.selectedCount, 3)

        model.selectedFolders = []
        await model.waitUntilIdle()
        XCTAssertTrue(model.isEverythingSelected)
        XCTAssertEqual(model.preview?.selectedCount, 5)
    }

    /// Several chosen folders are staged, so no item lies under the source root
    /// (chronoframe-planning#113).
    func testFolderListShowsTheChosenFoldersOfAStagedSource() async {
        var staged = context
        staged.sourceRoot = "/caches/drop-1"
        staged.sourceFolders = ["/src/a", "/src/b"]
        let model = BatchClockSheetModel(
            items: [makeItem(1, folder: "a"), makeItem(2, folder: "a"), makeItem(3, folder: "b")],
            context: staged,
            applier: BatchClockSheetModel.Applier(apply: { _, _ in nil }, failureMessage: { nil }),
            loadPartners: { _ in [:] },
            debounce: .milliseconds(5)
        )
        await model.prepare()

        XCTAssertEqual(model.folderChoices.map(\.title), ["a", "b"])
        XCTAssertEqual(model.folderChoices.map(\.itemCount), [2, 1])
    }

    func testUnknownCameraChoiceIsTitledByTheAppAndSelectsItemsWithoutAModel() async {
        let items = [makeItem(1, camera: "Canon EOS R5"), makeItem(2, camera: nil), makeItem(3, camera: nil)]
        let model = makeModel(items)
        await model.prepare()

        XCTAssertEqual(model.cameraChoices.last?.id, BatchClockSelection.unknownCamera)
        let unknown = model.cameraChoices.first { $0.id == BatchClockSelection.unknownCamera }
        XCTAssertEqual(unknown?.title, BatchClockCopy.unknownCamera)
        XCTAssertEqual(unknown?.itemCount, 2)

        model.selectedCameras = [BatchClockSelection.unknownCamera]
        await model.waitUntilIdle()
        XCTAssertEqual(model.preview?.selectedCount, 2)
    }

    // MARK: - Off-main recompute

    func testChangingTheCorrectionRecomputesThePreviewOffMain() async throws {
        let threads = ThreadLog()
        let model = makeModel(
            [makeItem(1), makeItem(2)],
            computePreview: { items, selection, correction, partners, context in
                threads.record(isMain: Thread.isMainThread)
                return BatchClockPlanner.preview(
                    items: items, selection: selection, correction: correction, partners: partners, context: context
                )
            }
        )
        await model.prepare()
        let firstDate = try XCTUnwrap(model.preview?.rows.first?.newDate)

        model.hours = 2
        XCTAssertTrue(model.isComputing, "A change marks the preview as being recomputed straight away")
        await model.waitUntilIdle()

        XCTAssertFalse(model.isComputing)
        let secondDate = try XCTUnwrap(model.preview?.rows.first?.newDate)
        XCTAssertEqual(secondDate.timeIntervalSince(noon), 7_200, accuracy: 0.5)
        XCTAssertNotEqual(firstDate, secondDate)
        XCTAssertGreaterThanOrEqual(threads.count, 2)
        XCTAssertEqual(threads.mainCount, 0, "The preview is computed off the main actor")
    }

    func testRapidChangesAreDebouncedIntoOneRecompute() async {
        let threads = ThreadLog()
        let model = BatchClockSheetModel(
            items: [makeItem(1)],
            context: context,
            applier: BatchClockSheetModel.Applier(apply: { _, _ in nil }, failureMessage: { nil }),
            loadPartners: { _ in [:] },
            computePreview: { items, selection, correction, partners, context in
                threads.record(isMain: Thread.isMainThread)
                return BatchClockPlanner.preview(
                    items: items, selection: selection, correction: correction, partners: partners, context: context
                )
            },
            debounce: .milliseconds(150)
        )
        await model.prepare()
        let baseline = threads.count

        model.minutes = 1
        model.minutes = 2
        model.minutes = 3
        model.seconds = 4
        await model.waitUntilIdle()

        XCTAssertEqual(threads.count - baseline, 1)
        XCTAssertEqual(model.preview?.entries.count, 1)
    }

    // MARK: - Apply

    func testApplyIsDisabledWhenNothingWouldChange() async {
        let model = makeModel([makeItem(1), makeItem(2)])
        await model.prepare()

        // A zero shift changes nothing.
        XCTAssertEqual(model.preview?.changeCount, 0)
        XCTAssertFalse(model.canApply)

        model.hours = 1
        XCTAssertFalse(model.canApply, "Not while the new preview is still being computed")
        await model.waitUntilIdle()
        XCTAssertEqual(model.preview?.changeCount, 2)
        XCTAssertTrue(model.canApply)

        // Nothing selected by the filters is also nothing to apply.
        model.selectedFolders = ["/src/nowhere"]
        await model.waitUntilIdle()
        XCTAssertEqual(model.preview?.changeCount, 0)
        XCTAssertFalse(model.canApply)
    }

    func testApplyPassesTheWholePreviewNotTheFirst250Rows() async throws {
        let items = (0..<600).map { makeItem($0, hourOffset: Double($0 % 5)) }
        let captured = PreviewLog()
        let result = makeBatchResult()
        let model = makeModel(
            items,
            applier: BatchClockSheetModel.Applier(
                apply: { preview, correction in
                    captured.record(preview, correction)
                    return result
                },
                failureMessage: { nil }
            )
        )
        await model.prepare()
        model.hours = 3
        await model.waitUntilIdle()

        XCTAssertEqual(model.visibleRows.count, 600)
        let applied = await model.apply()

        XCTAssertEqual(applied, result)
        let preview = try XCTUnwrap(captured.preview)
        XCTAssertEqual(preview.rows.count, 600)
        XCTAssertEqual(preview.entries.count, 600)
        XCTAssertEqual(captured.correction, .shift(seconds: 10_800))
        XCTAssertEqual(model.appliedResult, result)
    }

    func testApplyFailureLeavesTheSheetOpenWithAPlainMessage() async {
        let plain = "Chronoframe could not save the correction, so nothing was changed. Your original photos were not touched."
        let model = makeModel(
            [makeItem(1)],
            applier: BatchClockSheetModel.Applier(apply: { _, _ in nil }, failureMessage: { plain })
        )
        await model.prepare()
        model.hours = 1
        await model.waitUntilIdle()

        let result = await model.apply()

        XCTAssertNil(result)
        XCTAssertNil(model.appliedResult, "The sheet only closes on success")
        XCTAssertEqual(model.applyMessage, plain)
        XCTAssertFalse(model.isApplying)
        XCTAssertTrue(model.canApply, "The user can try again")

        let fallback = makeModel(
            [makeItem(1)],
            applier: BatchClockSheetModel.Applier(apply: { _, _ in nil }, failureMessage: { nil })
        )
        await fallback.prepare()
        fallback.hours = 1
        await fallback.waitUntilIdle()
        _ = await fallback.apply()
        XCTAssertEqual(fallback.applyMessage, BatchClockCopy.applyFailed)
    }

    // MARK: - Table

    func testOnlyItemsThatMoveToggleFiltersTheTable() async {
        // 18:00 UTC +12 h crosses midnight; 06:00 UTC +12 h stays on the same day.
        let items = [
            makeItem(1, hourOffset: 6),
            makeItem(2, hourOffset: -6),
            makeItem(3, hourOffset: 6),
        ]
        let model = makeModel(items)
        await model.prepare()
        model.hours = 12
        await model.waitUntilIdle()

        XCTAssertEqual(model.visibleRows.count, 3)
        model.onlyItemsThatMove = true
        XCTAssertEqual(model.visibleRows.count, 2)
        XCTAssertTrue(model.visibleRows.allSatisfy(\.movesToAnotherFolder))
        XCTAssertEqual(model.preview?.rows.count, 3, "The preview itself keeps every row")

        model.onlyItemsThatMove = false
        XCTAssertEqual(model.visibleRows.count, 3)
    }

    func testPartnersAreResolvedBeforeThePreview() async throws {
        let jpeg = makeItem(1, camera: "Canon EOS R5", fileExtension: "JPG")
        var raw = makeItem(2, camera: "Canon EOS R5 RAW", fileExtension: "CR3")
        raw.sourcePath = "/src/trip/IMG_0001.CR3"
        let log = SequenceLog()
        let partnerMap = [jpeg.sourcePath: [raw.sourcePath], raw.sourcePath: [jpeg.sourcePath]]
        let model = makeModel(
            [jpeg, raw],
            loadPartners: { paths in
                log.append("partners:\(paths.count)")
                return partnerMap
            },
            computePreview: { items, selection, correction, partners, context in
                log.append(partners.isEmpty ? "preview:no-partners" : "preview:partners")
                return BatchClockPlanner.preview(
                    items: items, selection: selection, correction: correction, partners: partners, context: context
                )
            }
        )
        await model.prepare()
        model.selectedCameras = ["Canon EOS R5"]
        model.hours = 1
        await model.waitUntilIdle()

        let entries = log.entries
        XCTAssertEqual(entries.first, "partners:2")
        XCTAssertFalse(entries.contains("preview:no-partners"))
        XCTAssertEqual(entries.filter { $0.hasPrefix("partners") }.count, 1, "Partners are looked up once, not per edit")

        let preview = try XCTUnwrap(model.preview)
        XCTAssertEqual(preview.selectedCount, 1)
        XCTAssertEqual(preview.partnerCount, 1)
        let partnerRow = try XCTUnwrap(preview.rows.first { $0.sourcePath == raw.sourcePath })
        XCTAssertEqual(partnerRow.pairedWith, jpeg.sourcePath)
        XCTAssertEqual(model.partnerLabel(for: partnerRow), "With IMG_0001.JPG")
    }

    // MARK: - Correction

    func testShiftIsClampedToTenYearsAndSaysSo() async {
        let model = makeModel([makeItem(1)])
        await model.prepare()

        model.days = 9_999
        XCTAssertTrue(model.shiftWasClamped)
        XCTAssertEqual(model.correction, .shift(seconds: BatchClockCorrection.maxShiftSeconds))
        XCTAssertEqual(model.days * 86_400 + model.hours * 3_600 + model.minutes * 60 + model.seconds,
                       BatchClockCorrection.maxShiftSeconds)

        model.days = 1
        model.hours = 0
        XCTAssertFalse(model.shiftWasClamped)

        model.direction = .earlier
        model.days = 0
        model.hours = 2
        XCTAssertEqual(model.correction, .shift(seconds: -7_200))

        model.days = -4
        XCTAssertEqual(model.days, 0, "A negative field is not meaningful and becomes 0")
        await model.waitUntilIdle()
    }

    func testRowAccessibilityLabelNamesThePartnerAndTheMove() async throws {
        let jpeg = makeItem(1, camera: "Canon EOS R5", fileExtension: "JPG")
        var raw = makeItem(2, camera: nil, fileExtension: "CR3")
        raw.sourcePath = "/src/trip/IMG_0001.CR3"
        let partnerMap = [jpeg.sourcePath: [raw.sourcePath], raw.sourcePath: [jpeg.sourcePath]]
        let model = makeModel([jpeg, raw], loadPartners: { _ in partnerMap })
        await model.prepare()
        model.selectedCameras = ["Canon EOS R5"]
        model.direction = .later
        model.days = 1
        await model.waitUntilIdle()

        let rawRow = try XCTUnwrap(model.preview?.rows.first { $0.sourcePath == raw.sourcePath })
        let label = model.accessibilityLabel(for: rawRow, locale: Locale(identifier: "en_US"))

        XCTAssertTrue(label.hasPrefix("IMG_0001.CR3, now "), label)
        XCTAssertTrue(label.hasSuffix(", belongs with IMG_0001.JPG, moves to another folder"), label)
    }

    func testPartnerLookupRunsInsideTheSourceScope() async {
        // Sandboxed builds can only read the source's pair metadata while its scope is open.
        let log = ScopeLog()
        let model = BatchClockSheetModel(
            items: [makeItem(1)],
            context: context,
            applier: BatchClockSheetModel.Applier(apply: { _, _ in nil }, failureMessage: { nil }),
            loadPartners: { _ in
                log.recordLookup()
                return [:]
            },
            openSourceScope: {
                log.recordOpen()
                return .opened(SecurityScopedFolderAccess(onClose: { _ in log.recordClose() }))
            },
            debounce: .milliseconds(5)
        )

        await model.prepare()

        XCTAssertEqual(log.events, ["open", "lookup", "close"])
    }

    // AGENTS-INVARIANT: 36
    func testNoAccessToThePreviewsSourceBlocksTheBatchInsteadOfGuessingPairs() async {
        // Without the source open, pair metadata cannot be read and a RAW+JPEG pair would be split silently.
        let log = ScopeLog()
        let model = BatchClockSheetModel(
            items: [makeItem(1)],
            context: context,
            applier: BatchClockSheetModel.Applier(apply: { _, _ in nil }, failureMessage: { nil }),
            loadPartners: { _ in
                log.recordLookup()
                return [:]
            },
            openSourceScope: { .unavailable },
            debounce: .milliseconds(5)
        )

        await model.prepare()

        XCTAssertEqual(log.events, [])
        XCTAssertEqual(model.blockedMessage, BatchClockCopy.sourceUnavailable)
        XCTAssertFalse(model.canApply)
        XCTAssertNil(model.preview)
        XCTAssertFalse(model.isPreparing)
        XCTAssertFalse(model.isComputing)
        let applied = await model.apply()
        XCTAssertNil(applied)
    }

    func testDayFilterDefaultsAreTheDaysFilesAreFiledUnder() async {
        // On a Mac at UTC+9, a photo at 23:00 UTC with no offset is filed under its UTC day,
        // which is the day before the Mac's local day. The default first day must still include it.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 9 * 3_600) ?? .gmt
        var late = makeItem(1, hourOffset: 11)   // 2024-06-15 23:00 UTC
        late.bucketTimeZoneOffsetSeconds = nil
        var next = makeItem(2, hourOffset: 36)   // 2024-06-17 00:00 UTC
        next.bucketTimeZoneOffsetSeconds = nil
        let model = BatchClockSheetModel(
            items: [late, next],
            context: context,
            applier: BatchClockSheetModel.Applier(apply: { _, _ in nil }, failureMessage: { nil }),
            calendar: calendar,
            debounce: .milliseconds(5)
        )
        await model.prepare()
        let bounds = model.dayBounds
        XCTAssertNotNil(bounds)

        model.firstDay = bounds?.lowerBound
        model.lastDay = bounds?.upperBound
        await model.waitUntilIdle()

        XCTAssertEqual(bounds.map { calendar.component(.day, from: $0.lowerBound) }, 15)
        XCTAssertEqual(bounds.map { calendar.component(.day, from: $0.upperBound) }, 17)
        XCTAssertEqual(model.preview?.selectedCount, 2, "both ends of the range stay selected")
    }

    func testSetDateUsesThePickedCalendarDay() async {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let model = BatchClockSheetModel(
            items: [makeItem(1)],
            context: context,
            applier: BatchClockSheetModel.Applier(apply: { _, _ in nil }, failureMessage: { nil }),
            calendar: calendar,
            debounce: .milliseconds(5)
        )
        await model.prepare()
        model.mode = .setDate
        model.setDate = noon.addingTimeInterval(3 * 86_400)
        await model.waitUntilIdle()

        XCTAssertEqual(model.correction, .assignDay(year: 2024, month: 6, day: 18))
        XCTAssertEqual(model.preview?.rows.first?.newDayBucket, "2024-06-18")
    }
}

private final class ScopeLog: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    func recordOpen() { append("open") }
    func recordLookup() { append("lookup") }
    func recordClose() { append("close") }
    private func append(_ event: String) { lock.lock(); log.append(event); lock.unlock() }
    var events: [String] { lock.lock(); defer { lock.unlock() }; return log }
}

private final class ThreadLog: @unchecked Sendable {
    private let lock = NSLock()
    private var flags: [Bool] = []
    func record(isMain: Bool) { lock.lock(); flags.append(isMain); lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return flags.count }
    var mainCount: Int { lock.lock(); defer { lock.unlock() }; return flags.filter { $0 }.count }
}

private final class SequenceLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func append(_ value: String) { lock.lock(); values.append(value); lock.unlock() }
    var entries: [String] { lock.lock(); defer { lock.unlock() }; return values }
}

@MainActor
private final class PreviewLog {
    private(set) var preview: BatchClockPreview?
    private(set) var correction: BatchClockCorrection?
    func record(_ preview: BatchClockPreview, _ correction: BatchClockCorrection) {
        self.preview = preview
        self.correction = correction
    }
}
