import Foundation
import ImageIO

enum SampleLibraryError: Error, CustomStringConvertible, Equatable {
    case folderNotEmpty(String)
    case notAFolder(String)
    case notAnOrganizedLibrary(String)
    case noSampleFiles(String)
    case writeFailed(String)
    /// `damage` ran before: the file and offset it recorded.
    case alreadyDamaged(file: String, offset: Int)
    case nothingToRestore(String)
    case damageRecordUnreadable(String)
    /// The byte at the recorded offset is not the one `damage` wrote, so
    /// `restore` changed nothing.
    case restoreMismatch(file: String, offset: Int)
    /// The byte was changed (and is recorded), but a step after it failed.
    case damagedButUnfinished(file: String, offset: Int)
    /// The byte was put back, but a step after it failed.
    case restoredButUnfinished(file: String, offset: Int, recordPath: String)

    var description: String {
        switch self {
        case let .folderNotEmpty(path):
            return "\(path) already has files in it. Name a new or empty folder."
        case let .notAFolder(path):
            return "\(path) is not a folder."
        case let .notAnOrganizedLibrary(path):
            return "\(path) has no .organize_logs folder, so it is not a folder Chronoframe organized into, and nothing was changed. Name the folder you organized the sample library into."
        case let .noSampleFiles(path):
            return "\(path) holds no sample-library photo, so nothing was changed. Name the folder you organized the sample library into."
        case let .writeFailed(path):
            return "Could not change \(path)."
        case let .alreadyDamaged(file, offset):
            return "One byte of \(file) (offset \(offset)) is already changed, so nothing was changed. Run restore on this folder to put it back first."
        case let .nothingToRestore(path):
            return "\(path) has no changed byte on record, so nothing was changed. restore only undoes a change that damage made."
        case let .damageRecordUnreadable(path):
            return "Could not read the record of the changed byte at \(path), so nothing was changed. If the byte was already put back, delete that file."
        case let .restoreMismatch(file, offset):
            return "The byte at offset \(offset) of \(file) is not the one damage wrote, so nothing was changed. The file may already have been put back or changed since; if so, delete .organize_logs/\(SampleLibraryDamager.recordName) in that folder."
        case let .damagedButUnfinished(file, offset):
            return "One byte of \(file) was changed (offset \(offset)), but the tool could not finish putting the file's dates back. Run restore on this folder to put the byte back."
        case let .restoredButUnfinished(file, offset, recordPath):
            return "The byte at offset \(offset) of \(file) was put back, but a last step failed (the file's dates or the record at \(recordPath)). The photo's content is as it was; delete the record file by hand if it is still there."
        }
    }
}

enum SampleLibraryGenerator {
    /// Writes every entry of `SampleLibrarySpec` under `root`. `root` must be
    /// missing or empty: the generator never overwrites or deletes anything.
    ///
    /// Everything is written into a hidden sibling folder first and moved
    /// into place only when every file is done, so a failed run leaves
    /// `root` exactly as it was (missing, or empty) and a retry is not
    /// refused for the leftovers of the last attempt.
    @discardableResult
    static func generate(into root: URL, entries: [SampleEntry] = SampleLibrarySpec.entries) throws -> [URL] {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        let rootExists = fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory)
        if rootExists {
            guard isDirectory.boolValue else { throw SampleLibraryError.notAFolder(root.path) }
            let existing = try fileManager.contentsOfDirectory(atPath: root.path).filter { $0 != ".DS_Store" }
            guard existing.isEmpty else { throw SampleLibraryError.folderNotEmpty(root.path) }
        }

        let parent = root.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(".\(root.lastPathComponent).partial-\(UUID().uuidString)", isDirectory: true)
        var movedIntoRoot: [URL] = []
        do {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
            try write(entries, into: staging)
            if rootExists {
                for name in try fileManager.contentsOfDirectory(atPath: staging.path) {
                    let destination = root.appendingPathComponent(name)
                    try fileManager.moveItem(at: staging.appendingPathComponent(name), to: destination)
                    movedIntoRoot.append(destination)
                }
                try fileManager.removeItem(at: staging)
            } else {
                try fileManager.moveItem(at: staging, to: root)
            }
        } catch {
            for moved in movedIntoRoot { try? fileManager.removeItem(at: moved) }
            try? fileManager.removeItem(at: staging)
            throw error
        }
        return entries.map { root.appendingPathComponent($0.path) }
    }

    private static func write(_ entries: [SampleEntry], into root: URL) throws {
        let fileManager = FileManager.default
        var dateByPath: [String: Date] = [:]
        for entry in entries {
            let url = root.appendingPathComponent(entry.path)
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let fileDate: Date?
            switch entry.content {
            case let .picture(picture):
                try SampleImageRenderer.write(picture, to: url)
                fileDate = entry.fileDate ?? picture.captured?.date
            case let .copy(of: original):
                try fileManager.copyItem(at: root.appendingPathComponent(original), to: url)
                fileDate = entry.fileDate ?? dateByPath[original]
            case let .text(text):
                try Data(text.utf8).write(to: url, options: .withoutOverwriting)
                fileDate = entry.fileDate ?? companionDate(for: entry.path, in: dateByPath)
            }
            if let fileDate {
                try fileManager.setAttributes([.creationDate: fileDate, .modificationDate: fileDate], ofItemAtPath: url.path)
                dateByPath[entry.path] = fileDate
            }
        }
    }

    /// A companion gets its photo's date, as a camera or Photos would write it.
    /// `name.ext.xmp` belongs to the exact `name.ext` (the owner
    /// `CompanionResolver` picks); `name.xmp` and `name.AAE` fall back to
    /// the same-stem photo that sorts first by path, so the answer never
    /// depends on dictionary order.
    static func companionDate(for path: String, in dateByPath: [String: Date]) -> Date? {
        let directory = (path as NSString).deletingLastPathComponent
        var stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        if let exactOwner = dateByPath[(directory as NSString).appendingPathComponent(stem)],
           (stem as NSString).pathExtension.isEmpty == false {
            return exactOwner
        }
        if (stem as NSString).pathExtension.isEmpty == false {
            stem = (stem as NSString).deletingPathExtension
        }
        let match = dateByPath.keys.sorted().first { key in
            (key as NSString).deletingLastPathComponent == directory
                && (((key as NSString).lastPathComponent as NSString).deletingPathExtension) == stem
        }
        return match.flatMap { dateByPath[$0] }
    }
}

/// What `damage` writes next to the library's logs so `restore` can put the
/// byte back: the file (relative to the folder), the offset, and both bytes.
struct SampleDamageRecord: Codable, Equatable {
    var version = 1
    var file: String
    var offset: Int
    var originalByte: UInt8
    var damagedByte: UInt8
}

/// Step two: change one byte of one organized sample photo, so Verify my
/// archive has something to find; `restore` puts it back.
///
/// The record lives at `<folder>/.organize_logs/.chronoframe-sample-damage.json`.
/// `.organize_logs` is hidden and is where Organize keeps its own files, and
/// Organize, Deduplicate and Verify all skip hidden items, so the record is
/// never counted as a photo or a file in the library.
enum SampleLibraryDamager {
    struct Result: Equatable {
        var file: URL
        var offset: Int
        var oldByte: UInt8
        var newByte: UInt8
    }

    typealias SetAttributes = (_ attributes: [FileAttributeKey: Any], _ path: String) throws -> Void

    static let recordName = ".chronoframe-sample-damage.json"

    static func recordURL(in root: URL) -> URL {
        root.appendingPathComponent(".organize_logs").appendingPathComponent(recordName)
    }

    /// Flips the lowest bit of the byte halfway through the first sample
    /// JPEG under `root` (sorted by path), records what it did, and puts the
    /// file's dates back so only the content differs. Refuses when a record
    /// already exists (run `restore` first), and when no file under `root`
    /// carries the sample marker, so it can never change a real photo.
    static func damage(
        in root: URL,
        setAttributes: SetAttributes = { try FileManager.default.setAttributes($0, ofItemAtPath: $1) }
    ) throws -> Result {
        let fileManager = FileManager.default
        try requireFolder(root)
        // Cheap check first: Organize always writes `.organize_logs`, so a
        // folder without one is refused before any photo is opened.
        var logsIsDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: root.appendingPathComponent(".organize_logs").path, isDirectory: &logsIsDirectory),
              logsIsDirectory.boolValue
        else {
            throw SampleLibraryError.notAnOrganizedLibrary(root.path)
        }
        let record = recordURL(in: root)
        if fileManager.fileExists(atPath: record.path) {
            guard let existing = try? readRecord(record) else {
                throw SampleLibraryError.damageRecordUnreadable(record.path)
            }
            throw SampleLibraryError.alreadyDamaged(file: existing.file, offset: existing.offset)
        }
        guard let target = firstSampleJPEG(in: root) else {
            throw SampleLibraryError.noSampleFiles(root.path)
        }

        let attributes = try fileManager.attributesOfItem(atPath: target.path)
        guard let handle = try? FileHandle(forUpdating: target) else {
            throw SampleLibraryError.writeFailed(target.path)
        }
        defer { try? handle.close() }
        let size = Int((attributes[.size] as? NSNumber)?.int64Value ?? 0)
        let offset = size / 2
        let old: UInt8
        do {
            try handle.seek(toOffset: UInt64(offset))
            guard let byte = try handle.read(upToCount: 1)?.first else {
                throw SampleLibraryError.writeFailed(target.path)
            }
            old = byte
        } catch {
            throw SampleLibraryError.writeFailed(target.path)
        }
        let new = old ^ 0x01
        let relative = SampleLibraryTool.relativePath(of: target, in: root)

        // The record goes down before the byte changes, so a crash between
        // the two leaves a record `restore` can refuse cleanly rather than a
        // changed byte nobody wrote down.
        let entry = SampleDamageRecord(file: relative, offset: offset, originalByte: old, damagedByte: new)
        do {
            try writeRecord(entry, to: record)
        } catch {
            throw SampleLibraryError.writeFailed(record.path)
        }
        do {
            try handle.seek(toOffset: UInt64(offset))
            try handle.write(contentsOf: Data([new]))
        } catch {
            try? fileManager.removeItem(at: record)
            throw SampleLibraryError.writeFailed(target.path)
        }
        // From here the byte is changed and recorded: any failure says so.
        do {
            try handle.synchronize()
            try handle.close()
            try setAttributes(keptDates(from: attributes), target.path)
        } catch {
            throw SampleLibraryError.damagedButUnfinished(file: relative, offset: offset)
        }
        return Result(file: target, offset: offset, oldByte: old, newByte: new)
    }

    /// Puts back the byte `damage` changed, once the byte at the recorded
    /// offset is still the one `damage` wrote, then deletes the record.
    static func restore(
        in root: URL,
        setAttributes: SetAttributes = { try FileManager.default.setAttributes($0, ofItemAtPath: $1) }
    ) throws -> Result {
        let fileManager = FileManager.default
        try requireFolder(root)
        let recordPath = recordURL(in: root)
        guard fileManager.fileExists(atPath: recordPath.path) else {
            throw SampleLibraryError.nothingToRestore(root.path)
        }
        guard let entry = try? readRecord(recordPath), entry.offset >= 0 else {
            throw SampleLibraryError.damageRecordUnreadable(recordPath.path)
        }
        // The record is a file on disk: never follow it out of the folder.
        let components = entry.file.split(separator: "/", omittingEmptySubsequences: false)
        guard !entry.file.hasPrefix("/"), !components.contains(".."), !entry.file.isEmpty else {
            throw SampleLibraryError.damageRecordUnreadable(recordPath.path)
        }
        let target = root.appendingPathComponent(entry.file)

        guard let attributes = try? fileManager.attributesOfItem(atPath: target.path),
              let handle = try? FileHandle(forUpdating: target)
        else {
            throw SampleLibraryError.restoreMismatch(file: entry.file, offset: entry.offset)
        }
        defer { try? handle.close() }
        let current: UInt8?
        do {
            try handle.seek(toOffset: UInt64(entry.offset))
            current = try handle.read(upToCount: 1)?.first
        } catch {
            throw SampleLibraryError.writeFailed(target.path)
        }
        guard current == entry.damagedByte else {
            throw SampleLibraryError.restoreMismatch(file: entry.file, offset: entry.offset)
        }
        do {
            try handle.seek(toOffset: UInt64(entry.offset))
            try handle.write(contentsOf: Data([entry.originalByte]))
        } catch {
            throw SampleLibraryError.writeFailed(target.path)
        }
        // The byte is back: finish, and say so if a later step fails.
        var unfinished = false
        do {
            try handle.synchronize()
            try handle.close()
        } catch {
            unfinished = true
        }
        do { try setAttributes(keptDates(from: attributes), target.path) } catch { unfinished = true }
        do { try fileManager.removeItem(at: recordPath) } catch { unfinished = true }
        if unfinished {
            throw SampleLibraryError.restoredButUnfinished(
                file: entry.file, offset: entry.offset, recordPath: recordPath.path
            )
        }
        return Result(file: target, offset: entry.offset, oldByte: entry.damagedByte, newByte: entry.originalByte)
    }

    private static func requireFolder(_ root: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw SampleLibraryError.notAFolder(root.path)
        }
    }

    private static func keptDates(from attributes: [FileAttributeKey: Any]) -> [FileAttributeKey: Any] {
        var kept: [FileAttributeKey: Any] = [:]
        if let modified = attributes[.modificationDate] { kept[.modificationDate] = modified }
        if let created = attributes[.creationDate] { kept[.creationDate] = created }
        return kept
    }

    private static func writeRecord(_ record: SampleDamageRecord, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(record).write(to: url, options: .withoutOverwriting)
    }

    private static func readRecord(_ url: URL) throws -> SampleDamageRecord {
        try JSONDecoder().decode(SampleDamageRecord.self, from: Data(contentsOf: url))
    }

    /// How many JPEG headers `firstSampleJPEG` opens, and how many directory
    /// entries it lists, before giving up. A sample library holds about 30
    /// files, so a folder that goes past these is not one.
    static let maxPicturesToOpen = 200
    static let maxEntriesToList = 5_000

    /// The first JPEG under `root`, in path order, whose TIFF description is
    /// the sample marker. Hidden folders (`.organize_logs`) are skipped. Looks
    /// at no more than `maxEntriesToList` entries and opens no more than
    /// `maxPicturesToOpen` headers, so a large folder of real photos is
    /// refused quickly.
    static func firstSampleJPEG(in root: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return nil
        }
        var candidates: [URL] = []
        var listed = 0
        while let url = enumerator.nextObject() as? URL, listed < maxEntriesToList {
            listed += 1
            let ext = url.pathExtension.lowercased()
            guard ext == "jpg" || ext == "jpeg" else { continue }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values?.isRegularFile == true && values?.isSymbolicLink != true { candidates.append(url) }
        }
        return candidates.sorted { $0.path < $1.path }.prefix(maxPicturesToOpen).first(where: isSamplePicture)
    }

    static func isSamplePicture(_ url: URL) -> Bool {
        guard
            let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        else {
            return false
        }
        return tiff[kCGImagePropertyTIFFImageDescription] as? String == SampleLibrarySpec.marker
    }
}
