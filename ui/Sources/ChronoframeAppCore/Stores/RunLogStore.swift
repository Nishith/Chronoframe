#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation
import Combine

public struct RunLogEntry: Identifiable, Equatable {
    public let id: Int
    public let text: String

    fileprivate let byteCount: Int
    fileprivate let severity: Severity

    fileprivate enum Severity {
        case info
        case warning
        case error
    }
}

@MainActor
public final class RunLogStore: ObservableObject {
    public static let minimumBufferedBytes = 256 * 1024
    public static let estimatedBytesPerConfiguredLine = 512
    private static let compactionThreshold = 512

    /// Announced at most this often: every change redraws the Run screen, and a
    /// run can report thousands of warnings in a burst (chronoframe-planning#95).
    /// Lines and counts are always current; only the announcement waits.
    private static let announceInterval: Duration = .milliseconds(100)
    private var lastAnnouncement: ContinuousClock.Instant?
    private var announcementTask: Task<Void, Never>?

    @Published private var revision = 0
    @Published public var capacity: Int {
        didSet {
            let clamped = max(PreferencesStore.minimumLogCapacity, min(PreferencesStore.maximumLogCapacity, capacity))
            if clamped != capacity {
                capacity = clamped
                return
            }

            trimIfNeeded()
            announceNow()
        }
    }

    private var storage: [RunLogEntry] = []
    private var headIndex = 0
    private var nextIdentifier = 0
    private var bufferedByteCount = 0
    /// Totals for the run, not for the lines kept: a long run drops its oldest
    /// lines, and Problems must still count them (chronoframe-planning#101).
    private var warningCountValue = 0
    private var errorCountValue = 0
    private var keptInfoCount = 0

    public init(capacity: Int = 2_000) {
        self.capacity = max(PreferencesStore.minimumLogCapacity, min(PreferencesStore.maximumLogCapacity, capacity))
    }

    public var entries: ArraySlice<RunLogEntry> {
        storage[headIndex...]
    }

    public var lines: [String] {
        entries.map(\.text)
    }

    public var warningCount: Int {
        warningCountValue
    }

    public var errorCount: Int {
        errorCountValue
    }

    public var infoCount: Int {
        keptInfoCount
    }

    public func clear() {
        guard visibleCount > 0 else {
            return
        }

        storage.removeAll(keepingCapacity: true)
        headIndex = 0
        bufferedByteCount = 0
        warningCountValue = 0
        errorCountValue = 0
        keptInfoCount = 0
        announcementTask?.cancel()
        announcementTask = nil
        lastAnnouncement = nil
        revision &+= 1
    }

    public func append(_ line: String) {
        append(line, severity: Self.classifySeverity(for: line))
    }

    public func append(issue: RunIssue) {
        let friendlyIssue = RunIssue(
            id: issue.id,
            severity: issue.severity,
            message: UserFacingErrorMessage.runIssueMessage(issue.message, severity: issue.severity)
        )
        append(friendlyIssue.renderedLine, severity: Self.classifySeverity(for: friendlyIssue.severity))
    }

    private var visibleCount: Int {
        storage.count - headIndex
    }

    private var maximumBufferedByteCount: Int {
        max(Self.minimumBufferedBytes, capacity * Self.estimatedBytesPerConfiguredLine)
    }

    private func append(_ line: String, severity: RunLogEntry.Severity) {
        let byteCount = line.lengthOfBytes(using: .utf8)
        storage.append(
            RunLogEntry(
                id: nextIdentifier,
                text: line,
                byteCount: byteCount,
                severity: severity
            )
        )
        nextIdentifier &+= 1
        bufferedByteCount += byteCount

        switch severity {
        case .info:
            keptInfoCount += 1
        case .warning:
            warningCountValue += 1
        case .error:
            errorCountValue += 1
        }

        trimIfNeeded()
        announceSoon()
    }

    private func announceSoon() {
        guard announcementTask == nil else { return }
        guard let lastAnnouncement else {
            announceNow()
            return
        }
        let next = lastAnnouncement + Self.announceInterval
        guard next > .now else {
            announceNow()
            return
        }
        announcementTask = Task { @MainActor [weak self] in
            try? await Task.sleep(until: next, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.announceNow()
        }
    }

    private func announceNow() {
        announcementTask?.cancel()
        announcementTask = nil
        lastAnnouncement = .now
        revision &+= 1
    }

    private func trimIfNeeded() {
        while visibleCount > capacity || bufferedByteCount > maximumBufferedByteCount {
            guard headIndex < storage.count else {
                break
            }

            let removedEntry = storage[headIndex]
            bufferedByteCount -= removedEntry.byteCount

            if case .info = removedEntry.severity {
                keptInfoCount = max(0, keptInfoCount - 1)
            }

            headIndex += 1
        }

        compactIfNeeded()
    }

    private func compactIfNeeded() {
        guard
            headIndex > 0,
            headIndex >= Self.compactionThreshold,
            headIndex * 2 >= storage.count
        else {
            return
        }

        storage.removeFirst(headIndex)
        headIndex = 0
    }

    private static func classifySeverity(for line: String) -> RunLogEntry.Severity {
        if line.hasPrefix("ERROR:") {
            return .error
        }
        if line.hasPrefix("WARNING:") || line.hasPrefix("⚠") {
            return .warning
        }
        return .info
    }

    private static func classifySeverity(for severity: RunSeverity) -> RunLogEntry.Severity {
        switch severity {
        case .info:
            return .info
        case .warning:
            return .warning
        case .error:
            return .error
        }
    }
}
