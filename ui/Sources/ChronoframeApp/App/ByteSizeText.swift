import Foundation

/// A file size the way Finder writes it. Deduplicate's rows and footer use
/// `DeduplicateByteCount`, which starts at kilobytes on purpose.
enum ByteSizeText {
    static func string(_ byteCount: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
    }
}
