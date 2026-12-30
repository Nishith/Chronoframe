#if canImport(ChronoframeAppCore)
@testable import ChronoframeAppCore
#endif
import Foundation
import XCTest
@testable import ChronoframeApp

/// Random walks over an import that is waiting to be copied, while the person previews, rebuilds the
/// preview, changes Setup and copies. It lives with the App tests because the pending import is held
/// by `AppState`'s run coordinator. The seeds are fixed, and a failure names the seed and the steps.
@MainActor
final class PendingImportWalkTests: XCTestCase {
    private enum Step: CaseIterable {
        case importPhotos, importWatched, preview, rebuildStalePreview, previewSetup
        case changeSource, changeDestination, cancelPicker, changeLayout, copy, cancelCopy
    }

    private enum Pending: Equatable {
        case none
        case photos(staging: URL, destination: String)
        case watched(destination: String)
    }

    // AGENTS-INVARIANT: 22
    func testAPendingImportKeepsItsOwnFoldersThroughPreviewsRebuildsAndSetupChanges() async throws {
        var reached: [String: Int] = [:]
        for seed: UInt64 in [1, 2, 3, 5, 8, 13] {
            var random = SplitMix(state: seed)
            let watchedFolder = try folder("Watched")
            let sources = [try folder("SourceOne"), try folder("SourceTwo")]
            let destinations = [try folder("LibraryOne"), try folder("LibraryTwo")]

            let harness = AppStateHarness()
            let watchedStore = WatchedSourcesStore()
            let watched = WatchedSource(path: watchedFolder.path, label: "watched")
            watchedStore.insert(watched)
            watchedStore.setAvailability(id: watched.id, .available)
            harness.preferencesStore.storeBookmark(FolderBookmark(
                key: SourceWatchCoordinator.bookmarkKey(for: watched.id), path: watchedFolder.path,
                data: Data(watchedFolder.path.utf8)
            ))
            harness.setupStore.sourcePath = sources[0].path
            harness.setupStore.destinationPath = destinations[0].path
            let state = harness.makeAppState(
                watchedSourcesStore: watchedStore, performInitialBootstrap: false, restoreBookmarksDuringBootstrap: false
            )
            let engine = harness.engine
            let run = harness.runSessionStore
            let previewed = engine.startMode
            let previewPreflight = engine.preflightResult
            func preflight(_ mode: RunMode) -> RunPreflight {
                RunPreflight(
                    configuration: RunConfiguration(mode: mode, sourcePath: "/tmp/source", destinationPath: "/tmp/destination"),
                    resolvedSourcePath: "/tmp/source", resolvedDestinationPath: "/tmp/destination"
                )
            }
            let copied: MockOrganizerEngine.StreamMode = .events([.complete(RunSummary(
                status: .finished, title: "Copy complete", metrics: RunMetrics(copiedCount: 1),
                artifacts: RunArtifactPaths(destinationRoot: destinations[0].path)
            ))])

            var pending = Pending.none
            var imports = 0
            var steps: [String] = []
            var problems: [String] = []

            func settle() async -> Bool {
                await waitForCondition(timeoutNanoseconds: 30_000_000_000) {
                    run.prompt != nil || (run.status != .preflighting && run.status != .running)
                }
            }

            for _ in 0..<20 where problems.isEmpty {
                var step = Step.allCases[random.below(Step.allCases.count)]
                // Copying is offered only from a finished preview, as the button is.
                if step == .copy || step == .cancelCopy, run.status != .dryRunFinished { step = .preview }
                steps.append("\(step)")
                let asked = engine.preflightConfigurations.count
                let stale = state.previewReviewStore.isStale

                switch step {
                case .importPhotos:
                    imports += 1
                    let staging = try seedStoppedImport(
                        in: harness.photosStagingParent, asset: "asset-\(imports)",
                        destination: harness.setupStore.destinationPath
                    )
                    state.photosImportStore.refreshResumableImport(destination: state.currentDestinationCapture())
                    await state.resumeInterruptedPhotosImport()
                    pending = .photos(staging: staging, destination: harness.setupStore.destinationPath)
                    reached["Photos import", default: 0] += 1
                case .importWatched:
                    await state.reviewAndImportWatchedSource(id: watched.id)
                    pending = .watched(destination: harness.setupStore.destinationPath)
                    reached["watched import", default: 0] += 1
                case .preview:
                    await state.startPreview()
                    if pending != .none { reached["preview with an import pending", default: 0] += 1 }
                case .rebuildStalePreview:
                    state.previewReviewStore.markStale()
                    await state.startPreview()
                    if pending != .none { reached["rebuild with an import pending", default: 0] += 1 }
                case .previewSetup:
                    await state.startPreview(fromSetup: true)
                    if pending != .none { reached["Setup preview replaces an import", default: 0] += 1 }
                    pending = .none
                case .changeSource, .changeDestination:
                    if step == .changeSource {
                        await state.selectSourceFolder(sources[harness.setupStore.sourcePath == sources[0].path ? 1 : 0])
                    } else {
                        await state.selectDestinationFolder(
                            destinations[harness.setupStore.destinationPath == destinations[0].path ? 1 : 0]
                        )
                    }
                    if pending != .none { reached["Setup change drops an import", default: 0] += 1 }
                    pending = .none
                    if run.status == .dryRunFinished { problems.append("a preview of the old folders is still offered") }
                case .cancelPicker:
                    harness.folderAccessService.nextChosenFolder = nil
                    if random.below(2) == 0 { await state.chooseSourceFolder() } else { await state.chooseDestinationFolder() }
                case .changeLayout:
                    harness.preferencesStore.folderStructure = harness.preferencesStore.folderStructure == .yyyyMM ? .yyyyMMDD : .yyyyMM
                    if run.status == .dryRunFinished, !state.previewReviewStore.isStale {
                        problems.append("the layout changed and the old preview may still be copied")
                    }
                case .copy, .cancelCopy:
                    // The mock answers preflight with a fixed configuration, whose mode decides what
                    // the finished run is recorded as.
                    engine.preflightResult = .success(preflight(.transfer))
                    await state.startTransfer()
                    let settled = await settle()
                    XCTAssertTrue(settled)
                    if stale {
                        reached["stale copy refused", default: 0] += 1
                        if run.prompt != nil { problems.append("a stale preview was offered for copying") }
                    } else if run.prompt == nil {
                        problems.append("the copy was not offered")
                    } else if step == .cancelCopy {
                        state.dismissRunPrompt()
                        reached["copy cancelled", default: 0] += 1
                    } else {
                        engine.startMode = copied
                        state.confirmRunPrompt()
                        let consumed = await waitForCondition(timeoutNanoseconds: 30_000_000_000) {
                            run.status == .finished && !state.hasActivePhotosImport && !state.hasActiveWatchedImport
                        }
                        engine.startMode = previewed
                        engine.preflightResult = previewPreflight
                        if !consumed { problems.append("the copy did not finish and use up the import") }
                        if pending != .none { reached["import copied", default: 0] += 1 }
                    }
                }
                engine.preflightResult = previewPreflight
                let settled = await settle()
                XCTAssertTrue(settled, "seed \(seed), steps: \(steps)")

                // Everything this step asked the engine to do was about the right folders. A copy is judged
                // against the import it was started from, which it then uses up.
                for configuration in engine.preflightConfigurations.dropFirst(asked) {
                    let expected: (source: String, destination: String)
                    switch pending {
                    case .none:
                        expected = (harness.setupStore.sourcePath, harness.setupStore.destinationPath)
                    case let .photos(staging, destination):
                        expected = (staging.path, destination)
                    case let .watched(destination):
                        expected = (watchedFolder.path, destination)
                    }
                    if canonical(configuration.sourcePath) != canonical(expected.source)
                        || canonical(configuration.destinationPath) != canonical(expected.destination) {
                        problems.append("asked for \(configuration.sourcePath) → \(configuration.destinationPath), expected \(expected)")
                    }
                }
                if step == .copy, !stale { pending = .none }

                // The import on screen is the one the model holds, and only its staging folder is kept.
                let isPhotos: Bool
                let isWatched: Bool
                var staged: [String] = []
                switch pending {
                case .none: (isPhotos, isWatched) = (false, false)
                case .watched: (isPhotos, isWatched) = (false, true)
                case let .photos(staging, _):
                    (isPhotos, isWatched) = (true, false)
                    staged = [staging.lastPathComponent]
                }
                if state.hasActivePhotosImport != isPhotos || state.hasActiveWatchedImport != isWatched {
                    problems.append("pending Photos \(state.hasActivePhotosImport), watched \(state.hasActiveWatchedImport); expected \(pending)")
                }
                let kept = (try? FileManager.default.contentsOfDirectory(atPath: harness.photosStagingParent.path)) ?? []
                if kept.sorted() != staged {
                    problems.append("staging folders \(kept.sorted()), expected \(staged)")
                }
            }
            XCTAssertEqual(problems, [], "seed \(seed), steps: \(steps)")
        }
        for what in [
            "Photos import", "watched import", "preview with an import pending", "rebuild with an import pending",
            "Setup preview replaces an import", "Setup change drops an import", "stale copy refused",
            "copy cancelled", "import copied",
        ] {
            XCTAssertGreaterThan(reached[what] ?? 0, 0, "no walk reached \"\(what)\", so it proves nothing there")
        }
    }

    /// The same folder as /var or /private/var, whether or not it is still there.
    private func canonical(_ path: String) -> String {
        path.hasPrefix("/private/var/") ? String(path.dropFirst("/private".count)) : path
    }

    private func folder(_ name: String) throws -> URL {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("PendingImportWalk-\(UUID().uuidString)", isDirectory: true)
        let folder = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: parent) }
        return URL(fileURLWithPath: folder.path, isDirectory: true)
    }

    /// A stopped Photos export of one asset, which Resume turns into a pending import.
    private func seedStoppedImport(in parent: URL, asset: String, destination: String) throws -> URL {
        let directory = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        var checkpoint = PhotosImportCheckpoint(
            importID: UUID(), createdAt: date, destinationPath: destination,
            destinationBookmarkKeys: ["manual.destination"],
            plan: PhotosExportPlan(entries: [PhotosAssetExportEntry(assetID: asset, mediaKind: .photo, stagingStem: asset)])
        )
        let data = Data("bytes-\(asset)".utf8)
        let file = directory.appendingPathComponent("\(asset).jpg")
        try data.write(to: file)
        checkpoint.recordCompleted(
            PhotosCompletedAssetRecord(
                assetID: asset,
                files: [PhotosExportedFile(assetID: asset, stagingStem: asset, path: file.path)],
                sourceDateHints: [SourceDateHint.pathKey(for: file.path): SourceDateHint(
                    identity: FileIdentity(size: Int64(data.count), digest: "digest-\(asset)"), resolvedDate: .unknown
                )]
            ),
            at: date
        )
        checkpoint.setState(.stopped, at: date)
        try PhotosImportFileCheckpointStore().save(checkpoint, in: directory)
        return directory
    }
}

/// The same generator as the Core walks; test targets cannot share a file.
private struct SplitMix {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func below(_ count: Int) -> Int { Int(next() % UInt64(count)) }
}
