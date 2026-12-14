import AVFoundation
import Foundation

public struct LivePhotoMetadataBatchResult: Sendable, Equatable {
    public var identifiersByPath: [String: String]
    public var unsupportedPaths: Set<String>

    public init(identifiersByPath: [String: String] = [:], unsupportedPaths: Set<String> = []) {
        self.identifiersByPath = identifiersByPath
        self.unsupportedPaths = unsupportedPaths
    }
}

public protocol LivePhotoMetadataLoading: Sendable {
    func loadIdentifiers(for movieURLs: [URL]) async -> LivePhotoMetadataBatchResult
    func cancelAll()
}

public final class BoundedLivePhotoMetadataLoader: LivePhotoMetadataLoading, @unchecked Sendable {
    public static let defaultWorkerCount = 4
    public static let defaultTimeoutSeconds: TimeInterval = 10
    public static let defaultCircuitBreakerTimeoutCount = 4

    private struct ActiveLoad {
        let task: Task<String?, Never>
        let asset: AssetBox
        let gate: OutcomeGate
    }

    private final class AssetBox: @unchecked Sendable {
        let value: AVURLAsset
        init(_ value: AVURLAsset) { self.value = value }
    }

    private enum Outcome: Sendable {
        case identifier(String?)
        case timedOut
        case cancelled
        case circuitOpen
    }

    private final class OutcomeGate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Outcome, Never>?
        private var pendingOutcome: Outcome?

        func install(_ continuation: CheckedContinuation<Outcome, Never>) {
            let pending: Outcome? = lock.synchronized {
                if let pendingOutcome { return pendingOutcome }
                self.continuation = continuation
                return nil
            }
            if let pending { continuation.resume(returning: pending) }
        }

        func resolve(_ outcome: Outcome) {
            let continuation: CheckedContinuation<Outcome, Never>? = lock.synchronized {
                guard pendingOutcome == nil else { return nil }
                pendingOutcome = outcome
                let continuation = self.continuation
                self.continuation = nil
                return continuation
            }
            continuation?.resume(returning: outcome)
        }
    }

    private final class SlotGate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Bool, Never>?
        private var resolved: Bool?

        func install(_ continuation: CheckedContinuation<Bool, Never>) {
            let value: Bool? = lock.synchronized {
                if let resolved { return resolved }
                self.continuation = continuation
                return nil
            }
            if let value { continuation.resume(returning: value) }
        }

        /// Returns false when the gate was already resolved (the waiter timed out or was
        /// cancelled), so a slot hand-off can move on to the next waiter.
        @discardableResult
        func resolve(_ acquired: Bool) -> Bool {
            let (continuation, applied): (CheckedContinuation<Bool, Never>?, Bool) = lock.synchronized {
                guard resolved == nil else { return (nil, false) }
                resolved = acquired
                let continuation = self.continuation
                self.continuation = nil
                return (continuation, true)
            }
            continuation?.resume(returning: acquired)
            return applied
        }
    }

    private let lock = NSLock()
    private var active: [UUID: ActiveLoad] = [:]
    private var slotWaiters: [(id: UUID, gate: SlotGate)] = []
    private var generation: UInt64 = 0
    private var scanID: UInt64 = 0
    private var timeoutCount = 0
    private var circuitOpen = false
    private let workerCount: Int
    private let timeoutNanoseconds: UInt64
    private let circuitBreakerTimeoutCount: Int
    private let assetFactory: @Sendable (URL) -> AVURLAsset
    private let identifierLoader: @Sendable (AVURLAsset) async -> String?

    public init(
        workerCount: Int = defaultWorkerCount,
        timeoutSeconds: TimeInterval = defaultTimeoutSeconds,
        circuitBreakerTimeoutCount: Int = defaultCircuitBreakerTimeoutCount
    ) {
        self.workerCount = max(1, workerCount)
        self.timeoutNanoseconds = UInt64(max(0.001, timeoutSeconds) * 1_000_000_000)
        self.circuitBreakerTimeoutCount = max(1, circuitBreakerTimeoutCount)
        self.assetFactory = Self.makeMetadataAsset(url:)
        self.identifierLoader = Self.identifier(from:)
    }

    init(
        workerCount: Int,
        timeoutSeconds: TimeInterval,
        circuitBreakerTimeoutCount: Int,
        assetFactory: @escaping @Sendable (URL) -> AVURLAsset = BoundedLivePhotoMetadataLoader.makeMetadataAsset(url:),
        identifierLoader: @escaping @Sendable (AVURLAsset) async -> String?
    ) {
        self.workerCount = max(1, workerCount)
        self.timeoutNanoseconds = UInt64(max(0.001, timeoutSeconds) * 1_000_000_000)
        self.circuitBreakerTimeoutCount = max(1, circuitBreakerTimeoutCount)
        self.assetFactory = assetFactory
        self.identifierLoader = identifierLoader
    }

    public func loadIdentifiers(for movieURLs: [URL]) async -> LivePhotoMetadataBatchResult {
        let (loadGeneration, currentScanID) = lock.synchronized { () -> (UInt64, UInt64) in
            // Each scan gets a fresh circuit-breaker budget even if an earlier
            // scan's timed-out AVFoundation operation is still winding down in
            // `active` (CF-20). `active` still bounds total concurrent loads.
            scanID &+= 1
            timeoutCount = 0
            circuitOpen = false
            return (generation, scanID)
        }
        return await withTaskCancellationHandler {
            var result = LivePhotoMetadataBatchResult()
            var nextIndex = 0
            var inFlight = 0

            await withTaskGroup(of: (URL, Outcome).self) { group in
                func scheduleAvailable() {
                    // Dispatch at most as many loads as there are worker slots free right
                    // now (less the waiters already queued for them), so dispatched loads
                    // do not queue behind each other and burn the timeout waiting. When
                    // every slot is held by lingering timed-out operations and nothing in
                    // this group is in flight, dispatch one load so it can wait up to
                    // `timeoutNanoseconds` for a slot to open.
                    let freeSlots = lock.synchronized {
                        max(0, workerCount - active.count - slotWaiters.count)
                    }
                    var budget = (freeSlots == 0 && inFlight == 0) ? 1 : freeSlots
                    while nextIndex < movieURLs.count, budget > 0, inFlight < workerCount {
                        if Task.isCancelled || isCircuitOpen(for: loadGeneration, scanID: currentScanID) {
                            break
                        }
                        let url = movieURLs[nextIndex]
                        nextIndex += 1
                        inFlight += 1
                        budget -= 1
                        group.addTask { [self] in
                            (url, await loadOne(url: url, generation: loadGeneration, scanID: currentScanID))
                        }
                    }
                }

                scheduleAvailable()
                while let (url, outcome) = await group.next() {
                    inFlight -= 1
                    switch outcome {
                    case let .identifier(identifier):
                        if let identifier { result.identifiersByPath[url.path] = identifier }
                    case .timedOut, .cancelled, .circuitOpen:
                        result.unsupportedPaths.insert(url.path)
                    }
                    if isCircuitOpen(for: loadGeneration, scanID: currentScanID) || Task.isCancelled {
                        continue
                    }
                    scheduleAvailable()
                }
            }

            if isCircuitOpen(for: loadGeneration, scanID: currentScanID) && nextIndex < movieURLs.count {
                for url in movieURLs.dropFirst(nextIndex) {
                    result.unsupportedPaths.insert(url.path)
                }
            }
            return result
        } onCancel: {
            self.cancelAll()
        }
    }

    public func cancelAll() {
        let (loads, waiters): ([ActiveLoad], [SlotGate]) = lock.synchronized {
            generation &+= 1
            let loads = Array(active.values)
            active.removeAll()
            let waiters = slotWaiters.map(\.gate)
            slotWaiters.removeAll()
            return (loads, waiters)
        }
        for waiter in waiters {
            waiter.resolve(false)
        }
        for load in loads {
            load.task.cancel()
            load.asset.value.cancelLoading()
            load.gate.resolve(.cancelled)
        }
    }

    private func isCircuitOpen(for loadGeneration: UInt64, scanID currentScanID: UInt64) -> Bool {
        lock.synchronized { loadGeneration == generation && currentScanID == scanID && circuitOpen }
    }

    private func finishActiveLoad(id loadID: UUID) {
        _ = lock.synchronized { active.removeValue(forKey: loadID) }
        wakeNextSlotWaiter()
    }

    /// Hands a freed slot to the first waiter still waiting. A waiter whose gate already
    /// resolved (it timed out or was cancelled but has not yet left the queue) is skipped,
    /// so the wake-up is never spent on it while live waiters sleep.
    private func wakeNextSlotWaiter() {
        while let next = lock.synchronized({ () -> SlotGate? in
            slotWaiters.isEmpty ? nil : slotWaiters.removeFirst().gate
        }) {
            if next.resolve(true) { return }
        }
    }

    private func acquireSlot(
        loadID: UUID,
        operation: Task<String?, Never>,
        assetBox: AssetBox,
        gate: OutcomeGate,
        generation loadGeneration: UInt64,
        scanID currentScanID: UInt64
    ) async -> Outcome? {
        let deadline = DispatchTime.now().uptimeNanoseconds &+ timeoutNanoseconds
        // True after a freed slot was handed to this waiter and not yet taken.
        var holdsWake = false
        while true {
            if Task.isCancelled {
                // A slot handed to this waiter but not used goes to the next one.
                if holdsWake { wakeNextSlotWaiter() }
                return .cancelled
            }
            enum Attempt {
                case acquired
                case rejected(Outcome)
                case wait(UUID, SlotGate)
            }
            let wasWoken = holdsWake
            let attempt: Attempt = lock.synchronized {
                guard loadGeneration == generation else { return .rejected(.cancelled) }
                if currentScanID == scanID && circuitOpen { return .rejected(.circuitOpen) }
                if active.count < workerCount {
                    active[loadID] = ActiveLoad(task: operation, asset: assetBox, gate: gate)
                    return .acquired
                }
                let waiterID = UUID()
                let slotGate = SlotGate()
                // A woken waiter whose slot was taken first keeps its place at the
                // front of the line instead of going to the back.
                if wasWoken {
                    slotWaiters.insert((id: waiterID, gate: slotGate), at: 0)
                } else {
                    slotWaiters.append((id: waiterID, gate: slotGate))
                }
                return .wait(waiterID, slotGate)
            }
            holdsWake = false
            switch attempt {
            case .acquired:
                return nil
            case let .rejected(outcome):
                if wasWoken { wakeNextSlotWaiter() }
                return outcome
            case let .wait(waiterID, slotGate):
                let now = DispatchTime.now().uptimeNanoseconds
                if now >= deadline {
                    lock.synchronized {
                        slotWaiters.removeAll { $0.id == waiterID }
                    }
                    return .timedOut
                }
                let remaining = deadline - now
                let waitTimeout = Task.detached {
                    try? await Task.sleep(nanoseconds: remaining)
                    if !Task.isCancelled { slotGate.resolve(false) }
                }
                let woken = await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        slotGate.install(continuation)
                    }
                } onCancel: {
                    self.lock.synchronized {
                        self.slotWaiters.removeAll { $0.id == waiterID }
                    }
                    slotGate.resolve(false)
                }
                waitTimeout.cancel()
                if !woken {
                    lock.synchronized {
                        slotWaiters.removeAll { $0.id == waiterID }
                    }
                    return Task.isCancelled ? .cancelled : .timedOut
                }
                holdsWake = true
            }
        }
    }

    private func loadOne(url: URL, generation loadGeneration: UInt64, scanID currentScanID: UInt64) async -> Outcome {
        if Task.isCancelled { return .cancelled }
        let loadID = UUID()
        let asset = assetFactory(url)
        let assetBox = AssetBox(asset)
        let identifierLoader = self.identifierLoader
        let gate = OutcomeGate()

        // Wait for a free worker slot BEFORE starting the AVFoundation task so
        // concurrent operations stay strictly <= workerCount.
        let operationBox = lock.synchronized { () -> Outcome? in
            guard loadGeneration == generation else { return .cancelled }
            if currentScanID == scanID && circuitOpen { return .circuitOpen }
            return nil
        }
        if let earlyRejection = operationBox {
            return earlyRejection
        }

        let placeholderTask = Task<String?, Never> { nil }
        let slotRejection = await acquireSlot(
            loadID: loadID,
            operation: placeholderTask,
            assetBox: assetBox,
            gate: gate,
            generation: loadGeneration,
            scanID: currentScanID
        )
        if let slotRejection {
            if case .timedOut = slotRejection {
                lock.synchronized {
                    guard loadGeneration == generation, currentScanID == scanID else { return }
                    timeoutCount += 1
                    if timeoutCount >= circuitBreakerTimeoutCount { circuitOpen = true }
                }
            }
            return slotRejection
        }

        let operation = Task.detached(priority: .utility) {
            await identifierLoader(assetBox.value)
        }
        let stillActive: Bool = lock.synchronized {
            guard loadGeneration == generation, active[loadID] != nil else { return false }
            active[loadID] = ActiveLoad(task: operation, asset: assetBox, gate: gate)
            return true
        }
        guard stillActive else {
            operation.cancel()
            asset.cancelLoading()
            return .cancelled
        }

        // Cleanup follows the actual AVFoundation operation, not the caller's
        // deadline. A timed-out load therefore continues to consume one of the
        // worker slots until AVFoundation really terminates it, then wakes any
        // waiting caller.
        Task.detached { [weak self] in
            let identifier = await operation.value
            guard let self else { return }
            self.finishActiveLoad(id: loadID)
            gate.resolve(.identifier(identifier))
        }

        let timeoutTask = Task.detached { [timeoutNanoseconds] in
            try? await Task.sleep(nanoseconds: timeoutNanoseconds)
            if !Task.isCancelled { gate.resolve(.timedOut) }
        }
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                gate.install(continuation)
            }
        } onCancel: {
            operation.cancel()
            asset.cancelLoading()
            gate.resolve(.cancelled)
        }
        timeoutTask.cancel()

        switch outcome {
        case .timedOut:
            operation.cancel()
            asset.cancelLoading()
            lock.synchronized {
                guard loadGeneration == generation, currentScanID == scanID else { return }
                timeoutCount += 1
                if timeoutCount >= circuitBreakerTimeoutCount { circuitOpen = true }
            }
        case .cancelled:
            operation.cancel()
            asset.cancelLoading()
        case .identifier, .circuitOpen:
            break
        }
        return outcome
    }

    public static func makeMetadataAsset(url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: metadataAssetOptions)
    }

    static var metadataAssetOptions: [String: Any] {
        [
            AVURLAssetPreferPreciseDurationAndTimingKey: false,
            AVURLAssetReferenceRestrictionsKey: NSNumber(
                value: AVAssetReferenceRestrictions.forbidAll.rawValue
            ),
        ]
    }

    var outstandingLoadCount: Int { lock.synchronized { active.count } }
    var observedTimeoutCount: Int { lock.synchronized { timeoutCount } }
    var queuedSlotWaiterCount: Int { lock.synchronized { slotWaiters.count } }

    private static func identifier(from asset: AVURLAsset) async -> String? {
        guard !Task.isCancelled, let metadata = try? await asset.load(.metadata) else { return nil }
        for item in metadata {
            guard !Task.isCancelled,
                  item.identifier?.rawValue == "mdta/com.apple.quicktime.content.identifier"
            else { continue }
            if let value = try? await item.load(.stringValue) { return value }
        }
        return nil
    }
}

private extension NSLock {
    func synchronized<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
