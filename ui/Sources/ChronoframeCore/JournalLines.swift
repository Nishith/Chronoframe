import Foundation

/// Line-level decoding for Chronoframe's append-only recovery journals (the
/// organize transfer spool and the dedupe journal).
enum JournalLines {
    /// The journal's newline-separated lines that are valid UTF-8, each without
    /// its newline. A process killed mid-append can cut the last line inside a
    /// multi-byte character; decoding the whole file strictly would then throw
    /// away every complete record before it. Each line is decoded strictly and
    /// an undecodable one is dropped, never repaired, so no surviving record's
    /// path is altered.
    static func validUTF8(in data: Data) -> [String] {
        data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
            .compactMap { String(data: Data($0), encoding: .utf8) }
    }
}
