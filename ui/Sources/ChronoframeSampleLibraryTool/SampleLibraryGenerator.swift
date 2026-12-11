import Foundation
import ImageIO

enum SampleLibraryError: Error, CustomStringConvertible, Equatable {
    case folderNotEmpty(String)
    case notAFolder(String)
    case notAnOrganizedLibrary(String)
    case noSampleFiles(String)
    case writeFailed(String)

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

/// Step two: change one byte of one organized sample photo, so Verify my
/// archive has something to find.
enum SampleLibraryDamager {
    struct Result: Equatable {
        var file: URL
        var offset: Int
        var oldByte: UInt8
        var newByte: UInt8
    }

    /// Flips the lowest bit of the byte halfway through the first sample
    /// JPEG under `root` (sorted by path), and puts the file's dates back so
    /// only the content differs. Running it again flips the same bit back.
    /// Refuses when no file under `root` carries the sample marker, so it can
    /// never change a real photo.
    static func damage(in root: URL) throws -> Result {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw SampleLibraryError.notAFolder(root.path)
        }
        // Cheap check first: Organize always writes `.organize_logs`, so a
        // folder without one is refused before any photo is opened.
        var logsIsDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: root.appendingPathComponent(".organize_logs").path, isDirectory: &logsIsDirectory),
              logsIsDirectory.boolValue
        else {
            throw SampleLibraryError.notAnOrganizedLibrary(root.path)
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
        try handle.seek(toOffset: UInt64(offset))
        guard let old = try handle.read(upToCount: 1)?.first else {
            throw SampleLibraryError.writeFailed(target.path)
        }
        let new = old ^ 0x01
        try handle.seek(toOffset: UInt64(offset))
        try handle.write(contentsOf: Data([new]))
        try handle.synchronize()
        try handle.close()

        var restored: [FileAttributeKey: Any] = [:]
        if let modified = attributes[.modificationDate] { restored[.modificationDate] = modified }
        if let created = attributes[.creationDate] { restored[.creationDate] = created }
        try fileManager.setAttributes(restored, ofItemAtPath: target.path)
        return Result(file: target, offset: offset, oldByte: old, newByte: new)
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
