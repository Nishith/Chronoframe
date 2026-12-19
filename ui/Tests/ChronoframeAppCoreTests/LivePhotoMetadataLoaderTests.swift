import AVFoundation
import Foundation
import XCTest
@testable import ChronoframeCore

final class LivePhotoMetadataLoaderTests: XCTestCase {
    private final class InvocationProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: Set<String> = []

        func record(_ path: String) {
            lock.lock()
            paths.insert(path)
            lock.unlock()
        }

        func contains(_ path: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return paths.contains(path)
        }
    }

    /// Holds a load until the test opens it, ignoring cancellation like a wedged
    /// AVFoundation call. Ordering comes from the test, not from wall-clock delays.
    private final class ReleaseGate: @unchecked Sendable {
        private let lock = NSLock()
        private var released = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            await withCheckedContinuation { continuation in
                lock.lock()
                if released {
                    lock.unlock()
                    continuation.resume()
                    return
                }
                waiters.append(continuation)
                lock.unlock()
            }
        }

        func open() {
            lock.lock()
            released = true
            let pending = waiters
            waiters = []
            lock.unlock()
            pending.forEach { $0.resume() }
        }
    }

    /// Polls `condition` for up to two seconds.
    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return condition()
    }

    private final class BlockingProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var active = 0
        private(set) var maximum = 0

        func block(for interval: TimeInterval) {
            lock.lock()
            active += 1
            maximum = max(maximum, active)
            lock.unlock()
            Thread.sleep(forTimeInterval: interval)
            lock.lock()
            active -= 1
            lock.unlock()
        }

        func maxActive() -> Int {
            lock.lock(); defer { lock.unlock() }
            return maximum
        }
    }

    private static func delayIgnoringTaskCancellation(for interval: TimeInterval) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline: .now() + interval) {
                continuation.resume()
            }
        }
    }

    func testTimeoutCircuitBreakerKeepsOutstandingWorkBounded() async {
        let probe = BlockingProbe()
        let loader = BoundedLivePhotoMetadataLoader(
            workerCount: 4,
            timeoutSeconds: 0.03,
            circuitBreakerTimeoutCount: 4,
            identifierLoader: { _ in
                probe.block(for: 0.3)
                return nil
            }
        )
        let urls = (0..<12).map { URL(fileURLWithPath: "/tmp/video-\($0).mov") }
        let result = await loader.loadIdentifiers(for: urls)

        XCTAssertEqual(result.unsupportedPaths.count, urls.count)
        XCTAssertLessThanOrEqual(probe.maxActive(), 4)
        XCTAssertEqual(loader.observedTimeoutCount, 4)
        XCTAssertLessThanOrEqual(loader.outstandingLoadCount, 4)
    }

    func testCancellationReturnsPromptlyAndCancelsOutstandingLoads() async {
        let loader = BoundedLivePhotoMetadataLoader(
            workerCount: 4,
            timeoutSeconds: 10,
            circuitBreakerTimeoutCount: 4,
            identifierLoader: { _ in
                await Self.delayIgnoringTaskCancellation(for: 2)
                return nil
            }
        )
        let started = Date()
        let task = Task {
            await loader.loadIdentifiers(for: (0..<4).map { URL(fileURLWithPath: "/tmp/cancel-\($0).mov") })
        }
        try? await Task.sleep(nanoseconds: 30_000_000)
        task.cancel()
        _ = await task.value
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
        XCTAssertEqual(loader.outstandingLoadCount, 0)
    }

    func testCancelledGenerationDoesNotBlockNextMetadataLoad() async {
        let probe = InvocationProbe()
        let firstURL = URL(fileURLWithPath: "/tmp/chronoframe-live-photo-stuck.mov")
        let secondURL = URL(fileURLWithPath: "/tmp/chronoframe-live-photo-next.mov")
        let loader = BoundedLivePhotoMetadataLoader(
            workerCount: 1,
            timeoutSeconds: 10,
            circuitBreakerTimeoutCount: 1,
            identifierLoader: { asset in
                probe.record(asset.url.path)
                if asset.url.path == firstURL.path {
                    await Self.delayIgnoringTaskCancellation(for: 0.5)
                    return nil
                }
                return "next-generation-identifier"
            }
        )

        let firstLoad = Task {
            await loader.loadIdentifiers(for: [firstURL])
        }

        for _ in 0..<100 where !probe.contains(firstURL.path) {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(probe.contains(firstURL.path))

        firstLoad.cancel()
        _ = await firstLoad.value
        XCTAssertEqual(loader.outstandingLoadCount, 0)

        let secondResult = await loader.loadIdentifiers(for: [secondURL])

        XCTAssertEqual(
            secondResult.identifiersByPath[secondURL.path],
            "next-generation-identifier"
        )
        XCTAssertFalse(secondResult.unsupportedPaths.contains(secondURL.path))
        XCTAssertTrue(probe.contains(secondURL.path))
    }

    func testMetadataAssetsForbidExternalReferencesAndDisablePreciseTiming() {
        let asset = BoundedLivePhotoMetadataLoader.makeMetadataAsset(
            url: URL(fileURLWithPath: "/tmp/metadata.mov")
        )
        XCTAssertEqual(asset.referenceRestrictions, .forbidAll)
        let preciseTiming = BoundedLivePhotoMetadataLoader.metadataAssetOptions[
            AVURLAssetPreferPreciseDurationAndTimingKey
        ] as? Bool
        XCTAssertEqual(preciseTiming, false)
    }

    func testSingleTimedOutLoadDoesNotTripCircuitBreakerForSubsequentHealthyMovies() async {
        let stuckURL = URL(fileURLWithPath: "/tmp/cf20-stuck-0.mov")
        let healthyURLs = (1...7).map { URL(fileURLWithPath: "/tmp/cf20-ok-\($0).mov") }
        // Generous margins: an 8 ms healthy load must never reach the timeout, even on a
        // slow coverage-instrumented CI runner, or the breaker trips and the test flakes.
        let loader = BoundedLivePhotoMetadataLoader(
            workerCount: 4,
            timeoutSeconds: 0.25,
            circuitBreakerTimeoutCount: 4,
            identifierLoader: { asset in
                if asset.url.path == stuckURL.path {
                    await Self.delayIgnoringTaskCancellation(for: 1.0)
                    return nil
                }
                await Self.delayIgnoringTaskCancellation(for: 0.008)
                return "id-\(asset.url.lastPathComponent)"
            }
        )

        let result = await loader.loadIdentifiers(for: [stuckURL] + healthyURLs)

        XCTAssertEqual(result.unsupportedPaths, [stuckURL.path], "Only the stuck movie should fail")
        for url in healthyURLs {
            XCTAssertEqual(
                result.identifiersByPath[url.path],
                "id-\(url.lastPathComponent)",
                "Healthy movie \(url.lastPathComponent) must not be rejected with circuitOpen after a single timeout"
            )
        }
        XCTAssertEqual(loader.observedTimeoutCount, 1)
    }

    func testSubsequentScanRecoversAfterPriorTimeoutsWhileOldLoadWindsDown() async {
        let stuck1 = URL(fileURLWithPath: "/tmp/cf20-scan1-stuck1.mov")
        let stuck2 = URL(fileURLWithPath: "/tmp/cf20-scan1-stuck2.mov")
        let healthy = URL(fileURLWithPath: "/tmp/cf20-scan2-ok.mov")
        let release1 = ReleaseGate()
        let release2 = ReleaseGate()
        defer {
            release1.open()
            release2.open()
        }
        let loader = BoundedLivePhotoMetadataLoader(
            workerCount: 2,
            timeoutSeconds: 0.3,
            circuitBreakerTimeoutCount: 2,
            identifierLoader: { asset in
                if asset.url.path == stuck1.path {
                    await release1.wait()
                    return nil
                }
                if asset.url.path == stuck2.path {
                    await release2.wait()
                    return nil
                }
                return "scan2-id"
            }
        )

        // Scan 1 trips the circuit breaker (2 timeouts >= 2).
        let first = await loader.loadIdentifiers(for: [stuck1, stuck2])
        XCTAssertEqual(first.unsupportedPaths, [stuck1.path, stuck2.path])
        XCTAssertEqual(loader.observedTimeoutCount, 2)

        // stuck1 finishes while stuck2 is STILL active (`active.isEmpty == false`).
        release1.open()
        let oneSlotFree = await eventually { loader.outstandingLoadCount == 1 }
        XCTAssertTrue(oneSlotFree)

        // Scan 2 must reset circuit state and succeed using the free worker slot.
        let second = await loader.loadIdentifiers(for: [healthy])
        XCTAssertEqual(second.identifiersByPath[healthy.path], "scan2-id")
        XCTAssertTrue(second.unsupportedPaths.isEmpty)
    }

    func testSlotWaiterWakesWhenWedgedSlotFreesBeforeTimeoutAndBoundsConcurrencyWhenStillWedged() async {
        // Positive: single worker slot occupied at start of Scan 2 frees up before Scan 2's timeout.
        let stuck1 = URL(fileURLWithPath: "/tmp/cf20-wake-stuck.mov")
        let healthy = URL(fileURLWithPath: "/tmp/cf20-wake-ok.mov")
        let releaseStuck = ReleaseGate()
        defer { releaseStuck.open() }
        let wakeLoader = BoundedLivePhotoMetadataLoader(
            workerCount: 1,
            timeoutSeconds: 0.3,
            circuitBreakerTimeoutCount: 2,
            identifierLoader: { asset in
                if asset.url.path == stuck1.path {
                    await releaseStuck.wait()
                    return nil
                }
                return "woken-id"
            }
        )
        let first = await wakeLoader.loadIdentifiers(for: [stuck1])
        XCTAssertEqual(first.unsupportedPaths, [stuck1.path])
        // stuck1 still holds the sole worker slot; Scan 2 queues for it and succeeds once it frees.
        let scan2 = Task { await wakeLoader.loadIdentifiers(for: [healthy]) }
        let queued = await eventually { wakeLoader.queuedSlotWaiterCount == 1 }
        XCTAssertTrue(queued, "Scan 2 waits for the wedged slot")
        releaseStuck.open()
        let second = await scan2.value
        XCTAssertEqual(second.identifiersByPath[healthy.path], "woken-id")
        XCTAssertTrue(second.unsupportedPaths.isEmpty)

        // Negative: single worker slot stays wedged past Scan 2's timeout -> trips circuit breaker
        // without exceeding workerCount (1) concurrent operations.
        let probe = BlockingProbe()
        let wedgedLoader = BoundedLivePhotoMetadataLoader(
            workerCount: 1,
            timeoutSeconds: 0.025,
            circuitBreakerTimeoutCount: 2,
            identifierLoader: { _ in
                probe.block(for: 0.35)
                return nil
            }
        )
        let wedgedURLs = (0..<4).map { URL(fileURLWithPath: "/tmp/cf20-wedged-\($0).mov") }
        let wedgedResult = await wedgedLoader.loadIdentifiers(for: wedgedURLs)
        XCTAssertEqual(wedgedResult.unsupportedPaths.count, wedgedURLs.count)
        XCTAssertLessThanOrEqual(probe.maxActive(), 1)
        XCTAssertEqual(wedgedLoader.observedTimeoutCount, 2)
    }
}
