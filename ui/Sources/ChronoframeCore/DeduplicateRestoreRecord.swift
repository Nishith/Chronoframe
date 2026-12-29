import Foundation

/// What restoring has already put back for one Deduplicate receipt. It sits
/// beside the receipt, which is never rewritten, so History can stop offering
/// Restore. It never decides what revert restores: a file that is missing from
/// its path is restored (and verified) as if there were no record.
public struct DeduplicateRestoreRecord: Codable, Sendable, Equatable {
    public static let filenamePrefix = "dedupe_restore_record_"

    public var restoredPaths: [String]
    public var restoredAt: Date
    /// Every item in the receipt is back, so there is nothing left to offer.
    public var isComplete: Bool

    public init(restoredPaths: [String], restoredAt: Date, isComplete: Bool) {
        self.restoredPaths = restoredPaths
        self.restoredAt = restoredAt
        self.isComplete = isComplete
    }

    public static func url(for receiptURL: URL) -> URL {
        receiptURL.deletingLastPathComponent()
            .appendingPathComponent(filenamePrefix + receiptURL.lastPathComponent)
    }

    public static func load(for receiptURL: URL) -> DeduplicateRestoreRecord? {
        guard let data = try? DestinationMetadataFile.readContents(at: url(for: receiptURL)) else { return nil }
        return try? JSONDecoder.dedupe.decode(DeduplicateRestoreRecord.self, from: data)
    }

    public func write(for receiptURL: URL) throws {
        try ReceiptDurability.durablyWrite(
            data: try JSONEncoder.dedupe.encode(self),
            to: Self.url(for: receiptURL)
        )
    }
}
