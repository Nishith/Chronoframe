import Darwin
import Foundation

/// Copies a file's metadata between two open descriptors, as `FileManager.copyItem`
/// would, so a Guardian copy (mirror or restore) is faithful beyond its bytes:
/// extended attributes (Finder tags), permission bits, and access, modification
/// and creation dates. Dates can be the only record of when a photo was taken.
/// Call it after the data is written, since writing updates the dates.
enum GuardianFileMetadata {
    /// Where the copy is going. A mirror keeps the primary's metadata exactly. A
    /// restore writes into the user's library from a volume Chronoframe does not
    /// control, so it trusts less of it: no ACL, no setuid/setgid/sticky bits, no
    /// group or other write, and the owner can always read and write the file.
    enum Destination {
        case mirror
        case library
    }

    static func copy(from source: Int32, to destination: Int32, into target: Destination) throws {
        var sourceStat = stat()
        guard fstat(source, &sourceStat) == 0 else { throw posixError() }

        let copyFlags = target == .mirror ? COPYFILE_ACL | COPYFILE_XATTR : COPYFILE_XATTR
        try step(into: target) { fcopyfile(source, destination, nil, copyfile_flags_t(copyFlags)) }

        let mode: mode_t?
        switch target {
        case .mirror:
            mode = sourceStat.st_mode & 0o7777
        case .library:
            mode = restoredMode(sourceMode: sourceStat.st_mode, sourceKeepsPermissions: keepsPermissions(source))
        }
        if let mode {
            try step(into: target) { fchmod(destination, mode) }
        }

        var times = [sourceStat.st_atimespec, sourceStat.st_mtimespec]
        try step(into: target) { futimens(destination, &times) }
        // Set last: an earlier modification date would otherwise pull it forward.
        // A volume that records no creation date reports 0; copying that would
        // date the file 1 January 1970, so leave the new file's own date instead.
        if sourceStat.st_birthtimespec.tv_sec > 0 {
            try step(into: target) { setCreationDate(sourceStat.st_birthtimespec, on: destination) }
        }
    }

    /// The permission bits a restored library file gets, or nil to keep the
    /// owner-only mode it was created with when the mirror's volume does not
    /// store real permissions (FAT and exFAT report 0o777 for every file).
    static func restoredMode(sourceMode: mode_t, sourceKeepsPermissions: Bool) -> mode_t? {
        guard sourceKeepsPermissions else { return nil }
        return (sourceMode & 0o755) | 0o600
    }

    static func fileSystemKeepsPermissions(_ typeName: String) -> Bool {
        !["msdos", "exfat", "ntfs"].contains(typeName)
    }

    /// A restore has already written and will verify the right bytes, so metadata
    /// the library's volume cannot store (a network share refusing a creation date
    /// or a permission change) is skipped rather than failing the restore. A
    /// mirror pass stays strict.
    static func tolerates(_ code: Int32, into target: Destination) -> Bool {
        guard target == .library else { return false }
        return [ENOTSUP, EOPNOTSUPP, EPERM, EACCES, EINVAL].contains(code)
    }

    private static func step(into target: Destination, _ call: () -> Int32) throws {
        guard call() != 0 else { return }
        let code = errno
        if tolerates(code, into: target) { return }
        throw posixError(code)
    }

    private static func keepsPermissions(_ descriptor: Int32) -> Bool {
        var fileSystem = statfs()
        guard fstatfs(descriptor, &fileSystem) == 0 else { return false }
        let typeName = withUnsafeBytes(of: fileSystem.f_fstypename) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return fileSystemKeepsPermissions(typeName)
    }

    private static func setCreationDate(_ date: timespec, on descriptor: Int32) -> Int32 {
        var attributes = attrlist()
        attributes.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        var value = date
        return withUnsafeMutablePointer(to: &attributes) { attributesPointer in
            withUnsafeMutablePointer(to: &value) { valuePointer in
                fsetattrlist(descriptor, attributesPointer, valuePointer, MemoryLayout<timespec>.size, 0)
            }
        }
    }

    private static func posixError(_ code: Int32 = errno) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(code))])
    }
}
