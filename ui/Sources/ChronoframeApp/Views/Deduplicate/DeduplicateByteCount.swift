import Foundation

/// Sizes shown across Deduplicate. Kilobytes are allowed so a group of small
/// files never reads "0 MB".
enum DeduplicateByteCount {
    /// Built per call: `ByteCountFormatter` is not `Sendable`.
    static func string(_ byteCount: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: byteCount)
    }
}
