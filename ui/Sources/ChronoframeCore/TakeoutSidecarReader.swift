import Darwin
import Foundation

/// Why a candidate `.json` could not be read as a Takeout sidecar. A bare
/// case: it carries no path, system or parser text, and the file is simply
/// left unmatched.
public enum TakeoutSidecarRejection: String, Error, Sendable {
    case notRegularFile, tooLarge, unreadable, notJSON, notGoogleShaped
}

public struct TakeoutSidecarInfo: Equatable, Sendable {
    public let title: String?
    public let photoTaken: Date?         // nil when absent or rejected
    public let dateRejected: Bool        // a timestamp was present but unusable
}

public protocol TakeoutSidecarReading: Sendable {
    func read(path: String, scanDate: Date) -> Result<TakeoutSidecarInfo, TakeoutSidecarRejection>
}

/// Reads one Takeout `.json` file: bounded in size, regular files only, never
/// through a link, and the descriptor is read once. Only `title` and
/// `photoTakenTime.timestamp` are looked at. The file is never written to.
public struct FileTakeoutSidecarReader: TakeoutSidecarReading {
    /// Larger files are refused before any byte is read.
    static let maximumByteCount = 1_048_576
    /// A date later than the scan date by more than this is not believed.
    static let futureAllowance: TimeInterval = 86_400
    /// Timestamp text and numbers are at most this many digits.
    private static let maximumTimestampDigits = 12

    public init() {}

    public func read(path: String, scanDate: Date) -> Result<TakeoutSidecarInfo, TakeoutSidecarRejection> {
        // O_NONBLOCK keeps a pipe planted at `path` from blocking the open;
        // O_NOFOLLOW refuses a link. Everything after this uses the descriptor.
        let descriptor = path.withCString {
            Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard descriptor >= 0 else {
            switch errno {
            case ELOOP, EISDIR, ENXIO, EOPNOTSUPP:
                return .failure(.notRegularFile)
            default:
                return .failure(.unreadable)
            }
        }
        defer { _ = Darwin.close(descriptor) }

        var status = stat()
        guard fstat(descriptor, &status) == 0 else {
            return .failure(.unreadable)
        }
        guard (status.st_mode & S_IFMT) == S_IFREG else {
            return .failure(.notRegularFile)
        }
        guard status.st_size <= off_t(Self.maximumByteCount) else {
            return .failure(.tooLarge)
        }

        let data: Data
        switch Self.readAll(from: descriptor) {
        case let .success(bytes): data = bytes
        case let .failure(rejection): return .failure(rejection)
        }
        return Self.parse(data, scanDate: scanDate)
    }

    /// Reads to the end, but never more than the cap (the file may have grown
    /// since `fstat`).
    private static func readAll(from descriptor: Int32) -> Result<Data, TakeoutSidecarRejection> {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                return .failure(.unreadable)
            }
            if count == 0 { break }
            data.append(contentsOf: buffer[0..<count])
            if data.count > maximumByteCount {
                return .failure(.tooLarge)
            }
        }
        return .success(data)
    }

    private static func parse(_ data: Data, scanDate: Date) -> Result<TakeoutSidecarInfo, TakeoutSidecarRejection> {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else {
            return .failure(.notJSON)
        }
        let title = dictionary["title"] as? String
        let taken = dictionary["photoTakenTime"] as? [String: Any]
        guard title != nil || taken != nil else {
            return .failure(.notGoogleShaped)
        }

        var photoTaken: Date?
        var dateRejected = false
        if let taken {
            switch taken["timestamp"] {
            case nil, is NSNull:
                break
            case let value?:
                if let date = usableDate(from: value, scanDate: scanDate) {
                    photoTaken = date
                } else {
                    dateRejected = true
                }
            }
        } else if let present = dictionary["photoTakenTime"], !(present is NSNull) {
            // A title is there but `photoTakenTime` is not an object.
            dateRejected = true
        }
        return .success(TakeoutSidecarInfo(title: title, photoTaken: photoTaken, dateRejected: dateRejected))
    }

    private static func usableDate(from value: Any, scanDate: Date) -> Date? {
        guard let seconds = unixSeconds(from: value), seconds != 0 else { return nil }
        let date = Date(timeIntervalSince1970: TimeInterval(seconds))
        guard !DateClassification.isUnknown(date),
              date <= scanDate.addingTimeInterval(futureAllowance) else {
            return nil
        }
        return date
    }

    /// A string of `^-?[0-9]{1,12}$`, or a JSON number that is integral.
    private static func unixSeconds(from value: Any) -> Int64? {
        if let text = value as? String {
            let digits = text.hasPrefix("-") ? text.dropFirst() : Substring(text)
            guard (1...maximumTimestampDigits).contains(digits.utf8.count),
                  digits.utf8.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }) else {
                return nil
            }
            return Int64(text)
        }
        if let number = value as? NSNumber {
            let reference = number as CFNumber
            guard CFGetTypeID(number) != CFBooleanGetTypeID(),
                  !CFNumberIsFloatType(reference) else {
                return nil
            }
            let seconds = number.int64Value
            guard seconds.magnitude < 1_000_000_000_000 else { return nil }
            return seconds
        }
        return nil
    }
}
