import Darwin
import Foundation

/// Why a transfer stopped, when the reason is one the app explains on its own
/// rather than through a failure count.
public enum RunStopReason: String, Codable, Sendable, Equatable {
    /// The source folder could no longer be reached during the copy: a NAS
    /// share disconnected or a drive was unplugged.
    case sourceUnreachable
}

/// Decides whether a failed read of one source file means the whole source has
/// gone away (Nishith/chronoframe-planning#80). Organize used to skip every
/// remaining file as "Source unreadable" when a NAS share disconnected; a source
/// that can't be reached now stops the run, and a single unreadable file on a
/// source that is still there is skipped as before.
public enum SourceReachability {
    /// Read errors that mean the device or the network behind the file is
    /// gone, whatever state its folder appears to be in.
    static let disconnectErrorCodes: Set<Int32> = [
        ENXIO, ETIMEDOUT, ENOTCONN, ENETDOWN, ENETUNREACH, EHOSTDOWN, EHOSTUNREACH,
    ]

    /// Folder-check errors that are about access, not reachability: the folder
    /// is there, this account just can't look inside it.
    static let accessErrorCodes: Set<Int32> = [EACCES, EPERM]

    /// - Parameters:
    ///   - readErrorCode: the POSIX code of the failed read, when there is one.
    ///   - folderStatus: 0 when the file's folder could be checked, otherwise
    ///     the `errno` of that check.
    static func sourceIsUnreachable(readErrorCode: Int32?, folderStatus: Int32) -> Bool {
        if let readErrorCode, disconnectErrorCodes.contains(readErrorCode) {
            return true
        }
        if folderStatus == 0 || accessErrorCodes.contains(folderStatus) {
            return false
        }
        return true
    }

    /// `lstat` of the folder that holds `path`: 0 when it succeeds, otherwise
    /// `errno`.
    static func folderStatus(ofFileAtPath path: String) -> Int32 {
        let folder = (path as NSString).deletingLastPathComponent
        var status = stat()
        return folder.withCString { lstat($0, &status) } == 0 ? 0 : errno
    }

    static func posixCode(of error: Error) -> Int32? {
        if let error = error as? POSIXError {
            return error.code.rawValue
        }
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain {
            return Int32(nsError.code)
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSPOSIXErrorDomain {
            return Int32(underlying.code)
        }
        return nil
    }

    /// The prefix `UserFacingErrorMessage.runIssueMessage` recognizes.
    public static let stopMessagePrefix = "Chronoframe can't reach the source folder any more, so it stopped copying:"

    static let stopMessageSuffix = ". Reconnect the NAS or drive, then copy again to finish. Copies made so far are verified, and your originals were left untouched."

    /// What the run log, the receipt's `abortReason` and the CLI show. Plain
    /// English with no system error text; the app shows a translated version.
    public static func stopMessage(folderPath: String) -> String {
        "\(stopMessagePrefix) \(folderPath)\(stopMessageSuffix)"
    }

    /// The folder named in a `stopMessage`, or nil for any other text.
    public static func folderPath(fromStopMessage message: String) -> String? {
        guard message.hasPrefix(stopMessagePrefix), message.hasSuffix(stopMessageSuffix) else {
            return nil
        }
        let folder = message
            .dropFirst(stopMessagePrefix.count)
            .dropLast(stopMessageSuffix.count)
            .trimmingCharacters(in: .whitespaces)
        return folder.isEmpty ? nil : folder
    }
}
