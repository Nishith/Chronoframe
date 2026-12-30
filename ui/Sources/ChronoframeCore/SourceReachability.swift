import Darwin
import Foundation

/// Why a transfer stopped, when the reason is one the app explains on its own
/// rather than through a failure count.
public enum RunStopReason: String, Codable, Sendable, Equatable {
    /// The source folder could no longer be reached during the copy: a NAS
    /// share disconnected or a drive was unplugged.
    case sourceUnreachable
    /// The run was refused before anything was copied: the destination is a
    /// network folder that can't guarantee a copy never replaces a file
    /// (`NASCopyDestinationRefusal`, INV-28).
    case destinationRefused
    /// An undo that never started: the drive or folder holding the copies, and
    /// the receipt, can't be reached (chronoframe-planning#93).
    case undoDestinationUnreachable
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

    /// What checking the folder of a source file found after a failed read.
    public enum FolderCheck: Equatable, Sendable {
        case present
        /// The folder is there; this account just can't look inside it.
        case accessDenied
        /// The folder isn't there. `volumeGone` when the nearest folder that
        /// still exists is `/Volumes` or `/`, the way a share or drive looks
        /// once it unmounts; otherwise it was deleted or renamed on a volume
        /// that is still mounted.
        case missing(volumeGone: Bool)
        /// The check itself failed (`errno`), for example a network folder that
        /// times out.
        case failed(Int32)
    }

    /// - Parameters:
    ///   - readErrorCode: the POSIX code of the failed read, when there is one.
    ///   - folder: what checking the file's folder found.
    ///   - volumeChanged: the folder is no longer on the volume it was on when
    ///     the run started (`SourceVolumes`).
    static func sourceIsUnreachable(readErrorCode: Int32?, folder: FolderCheck, volumeChanged: Bool = false) -> Bool {
        if volumeChanged {
            return true
        }
        if let readErrorCode, disconnectErrorCodes.contains(readErrorCode) {
            return true
        }
        switch folder {
        case .present, .accessDenied:
            return false
        case let .missing(volumeGone):
            return volumeGone
        case .failed:
            return true
        }
    }

    /// `lstat` of the folder that holds `path`.
    public static func checkFolder(ofFileAtPath path: String) -> FolderCheck {
        let folder = (path as NSString).deletingLastPathComponent
        let code = lstatErrno(folder)
        switch code {
        case 0:
            return .present
        case EACCES, EPERM:
            return .accessDenied
        case ENOENT, ENOTDIR:
            return .missing(volumeGone: nearestExistingAncestorIsAVolumeContainer(of: folder))
        default:
            return .failed(code)
        }
    }

    /// The volume holding the folder of `path`, or the nearest folder above it
    /// that still exists. Nil when that can't be read.
    public static func deviceHolding(fileAtPath path: String) -> dev_t? {
        var current = (path as NSString).deletingLastPathComponent
        while !current.isEmpty {
            var status = stat()
            if current.withCString({ stat($0, &status) }) == 0 {
                return status.st_dev
            }
            guard errno == ENOENT || errno == ENOTDIR, current != "/" else { return nil }
            current = (current as NSString).deletingLastPathComponent
        }
        return nil
    }

    static func nearestExistingAncestorIsAVolumeContainer(of folder: String) -> Bool {
        var current = (folder as NSString).standardizingPath
        while current != "/" {
            current = (current as NSString).deletingLastPathComponent
            if current.isEmpty { return false }
            if lstatErrno(current) == 0 {
                return current == "/Volumes" || current == "/"
            }
        }
        return true
    }

    private static func lstatErrno(_ path: String) -> Int32 {
        var status = stat()
        return path.withCString { lstat($0, &status) } == 0 ? 0 : errno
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

    static let stopMessageSuffix = ". Reconnect the NAS or drive, then preview again to copy the rest. Copies made so far are kept, and your originals were left untouched."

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

/// The volume each source folder was on when the run started. An ejected
/// drive's files vanish about 30 ms before macOS removes its `/Volumes` folder,
/// and a share mounted on a folder of the person's own leaves that folder
/// behind, so "the folder is still there" doesn't mean the drive is
/// (Nishith/chronoframe-planning#80).
struct SourceVolumes: Sendable {
    private var devices: [String: dev_t] = [:]

    /// Reads the device once per folder.
    mutating func note(fileAtPath path: String, device: (String) -> dev_t?) {
        let folder = (path as NSString).deletingLastPathComponent
        guard devices[folder] == nil else { return }
        devices[folder] = device(path)
    }

    /// False when either reading is unknown, which leaves the decision to
    /// `SourceReachability.checkFolder`.
    func hasChanged(fileAtPath path: String, device: dev_t?) -> Bool {
        guard let device, let atStart = devices[(path as NSString).deletingLastPathComponent] else {
            return false
        }
        return device != atStart
    }
}
