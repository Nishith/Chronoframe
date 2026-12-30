import Foundation

/// What the run log says when a copy waits for room on the destination and when
/// it goes on. Built here and recognized by `UserFacingErrorMessage`, which
/// shows a translated version in the app (Nishith/chronoframe-planning#84).
public enum DiskSpaceMessage {
    private static let pausedPrefix = "Paused: Insufficient disk space on destination ("
    private static let pausedMiddle = " MB free, "
    private static let pausedSuffix = " MB needed). Free up space to resume automatically."

    public static let resumed = "Disk space check passed. Resuming run."

    public static func paused(megabytesFree: Int64, megabytesNeeded: Int64) -> String {
        "\(pausedPrefix)\(megabytesFree)\(pausedMiddle)\(megabytesNeeded)\(pausedSuffix)"
    }

    /// The amounts in a `paused` message, or nil for any other text.
    public static func pausedAmounts(in message: String) -> (free: Int64, needed: Int64)? {
        guard message.hasPrefix(pausedPrefix), message.hasSuffix(pausedSuffix) else { return nil }
        let amounts = message.dropFirst(pausedPrefix.count).dropLast(pausedSuffix.count)
        let parts = String(amounts).components(separatedBy: pausedMiddle)
        guard parts.count == 2, let free = Int64(parts[0]), let needed = Int64(parts[1]) else { return nil }
        return (free, needed)
    }
}
