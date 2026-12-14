import Darwin
import Foundation

/// Copies a file's metadata between two open descriptors, as `FileManager.copyItem`
/// would, so a Guardian copy (mirror or restore) is faithful beyond its bytes:
/// extended attributes (Finder tags) and ACL, permission bits, and access,
/// modification and creation dates. Dates can be the only record of when a photo
/// was taken. Call it after the data is written, since writing updates the dates.
enum GuardianFileMetadata {
    static func copy(from source: Int32, to destination: Int32) throws {
        var sourceStat = stat()
        guard fstat(source, &sourceStat) == 0 else { throw posixError() }
        guard fcopyfile(source, destination, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR)) == 0 else {
            throw posixError()
        }
        guard fchmod(destination, sourceStat.st_mode & 0o7777) == 0 else { throw posixError() }
        var times = [sourceStat.st_atimespec, sourceStat.st_mtimespec]
        guard futimens(destination, &times) == 0 else { throw posixError() }
        // Set last: an earlier modification date would otherwise pull it forward.
        try setCreationDate(sourceStat.st_birthtimespec, on: destination)
    }

    private static func setCreationDate(_ date: timespec, on descriptor: Int32) throws {
        var attributes = attrlist()
        attributes.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        var value = date
        let result = withUnsafeMutablePointer(to: &attributes) { attributesPointer in
            withUnsafeMutablePointer(to: &value) { valuePointer in
                fsetattrlist(descriptor, attributesPointer, valuePointer, MemoryLayout<timespec>.size, 0)
            }
        }
        guard result == 0 else { throw posixError() }
    }

    private static func posixError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(errno))])
    }
}
