import AppKit
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

public struct ResolvedFolderBookmark: Equatable, Sendable {
    public let url: URL
    public let refreshedBookmark: FolderBookmark?

    public init(url: URL, refreshedBookmark: FolderBookmark? = nil) {
        self.url = url
        self.refreshedBookmark = refreshedBookmark
    }
}

public final class SecurityScopedFolderAccess: @unchecked Sendable {
    private let lock = NSLock()
    private let onClose: (([URL]) -> Void)?
    private var accessedURLs: [URL]
    private var isClosed = false

    public init(accessedURLs: [URL] = [], onClose: (([URL]) -> Void)? = nil) {
        self.accessedURLs = accessedURLs
        self.onClose = onClose
    }

    deinit {
        close()
    }

    public func close() {
        lock.lock()
        if isClosed {
            lock.unlock()
            return
        }
        isClosed = true
        let urls = accessedURLs
        accessedURLs = []
        lock.unlock()

        for url in urls {
            url.stopAccessingSecurityScopedResource()
        }
        onClose?(urls)
    }
}

public enum FolderValidationError: LocalizedError, Equatable, Sendable {
    case pathDoesNotExist(role: FolderRole, path: String)
    case notDirectory(role: FolderRole, path: String)
    case unreadable(role: FolderRole, path: String)
    case unwritable(role: FolderRole, path: String)

    public var errorDescription: String? {
        switch self {
        case let .pathDoesNotExist(role, path):
            return CoreL10n.text("The \(displayRole(role)) folder is no longer available. Reconnect the drive or choose the \(displayRole(role)) folder again. Path: \(path).")
        case let .notDirectory(role, path):
            return CoreL10n.text("The selected \(displayRole(role)) item is not a folder. Choose a folder instead. Path: \(path).")
        case let .unreadable(role, path):
            return CoreL10n.text("Chronoframe cannot read the \(displayRole(role)) folder. Choose it again to grant access, or pick a folder you have permission to open. Path: \(path).")
        case let .unwritable(role, path):
            return CoreL10n.text("Chronoframe cannot write to the \(displayRole(role)) folder. Choose it again to grant access, pick a writable folder, or check that the drive is not read-only. Path: \(path).")
        }
    }

    private func displayRole(_ role: FolderRole) -> String {
        switch role {
        case .source: CoreL10n.text("source")
        case .destination: CoreL10n.text("destination")
        }
    }
}

/// Result of a scoped-access request that reports, per bookmark key,
/// whether `startAccessingSecurityScopedResource()` actually succeeded.
/// `scopedAccess(for:)` silently drops bookmarks that fail to start;
/// callers that must distinguish "volume absent" from "access lost"
/// (watched sources) need the explicit report.
public struct ScopedAccessOutcome: Sendable {
    public let access: SecurityScopedFolderAccess
    /// Keys of the bookmarks whose security scope actually started.
    public let startedKeys: Set<String>

    public init(access: SecurityScopedFolderAccess, startedKeys: Set<String>) {
        self.access = access
        self.startedKeys = startedKeys
    }
}

/// Whether resolving a saved bookmark may mount the volume it points at.
public enum BookmarkMounting: Sendable, Equatable {
    /// A user-started action: an unmounted network share or drive is mounted
    /// when the system can do so without UI.
    case allowed
    /// Launch-time and background restores: never mount, so a disconnected
    /// share or ejected drive cannot stall them (CF-25).
    case never
}

public protocol FolderAccessServicing: AnyObject, Sendable {
    @MainActor func chooseFolder(startingAt path: String?, prompt: String) -> URL?
    /// Like `chooseFolder(startingAt:prompt:)`, but a caller that has already checked the
    /// start path (the NAS reconnect probe) can ask for the panel to open on a network
    /// volume instead of falling back to home.
    @MainActor func chooseFolder(startingAt path: String?, prompt: String, allowNetworkStart: Bool) -> URL?
    /// Like `chooseFolder(startingAt:prompt:)`, with a New Folder button: a new library often
    /// has no folder yet, while a source always exists already (chronoframe-planning#91).
    @MainActor func chooseDestinationFolder(startingAt path: String?, prompt: String) -> URL?
    /// One panel, several folders. Returns an empty array when the user cancels.
    @MainActor func chooseFolders(startingAt path: String?, prompt: String) -> [URL]
    /// Opens the panel inside `directory` itself (not at its parent). Falls back to the usual
    /// start place when `directory` does not exist on a local volume.
    @MainActor func chooseFolder(openingAt directory: URL, prompt: String) -> URL?
    /// The same panel with a sentence saying why the app is asking.
    @MainActor func chooseFolder(openingAt directory: URL, prompt: String, message: String) -> URL?
    func makeBookmark(for url: URL, key: String) throws -> FolderBookmark
    /// Resolves for a user-started action (`mounting: .allowed`).
    @MainActor func resolveBookmark(_ bookmark: FolderBookmark) -> ResolvedFolderBookmark?
    @MainActor func resolveBookmark(_ bookmark: FolderBookmark, mounting: BookmarkMounting) -> ResolvedFolderBookmark?
    @MainActor func scopedAccess(for bookmarks: [FolderBookmark]) -> SecurityScopedFolderAccess
    @MainActor func scopedAccess(for bookmarks: [FolderBookmark], mounting: BookmarkMounting) -> SecurityScopedFolderAccess
    /// Resolve on a worker when probing an existing preview. A slow volume
    /// must not block the main actor while the sheet waits for access.
    func openWithoutMounting(_ bookmarks: [FolderBookmark]) async -> ScopedAccessOutcome
    /// Like `scopedAccess(for:)`, but reports per bookmark key whether
    /// `startAccessingSecurityScopedResource()` actually succeeded. A
    /// protocol requirement (not an extension default) so `any`-typed
    /// callers dispatch to the real implementation.
    @MainActor func verifiedScopedAccess(for bookmarks: [FolderBookmark]) -> ScopedAccessOutcome
    @MainActor func verifiedScopedAccess(for bookmarks: [FolderBookmark], mounting: BookmarkMounting) -> ScopedAccessOutcome
    func validateFolder(_ url: URL, role: FolderRole) throws
}

public extension FolderAccessServicing {
    func openWithoutMounting(_ bookmarks: [FolderBookmark]) async -> ScopedAccessOutcome {
        await verifiedScopedAccess(for: bookmarks, mounting: .never)
    }

    @MainActor func chooseFolder(startingAt path: String?, prompt: String, allowNetworkStart: Bool) -> URL? {
        chooseFolder(startingAt: path, prompt: prompt)
    }

    @MainActor func chooseDestinationFolder(startingAt path: String?, prompt: String) -> URL? {
        chooseFolder(startingAt: path, prompt: prompt)
    }

    @MainActor func chooseFolder(openingAt directory: URL, prompt: String) -> URL? {
        chooseFolder(startingAt: directory.path, prompt: prompt)
    }

    @MainActor func chooseFolder(openingAt directory: URL, prompt: String, message: String) -> URL? {
        chooseFolder(openingAt: directory, prompt: prompt)
    }

    @MainActor func resolveBookmark(_ bookmark: FolderBookmark, mounting: BookmarkMounting) -> ResolvedFolderBookmark? {
        resolveBookmark(bookmark)
    }

    @MainActor func scopedAccess(for bookmarks: [FolderBookmark], mounting: BookmarkMounting) -> SecurityScopedFolderAccess {
        scopedAccess(for: bookmarks)
    }

    @MainActor func verifiedScopedAccess(for bookmarks: [FolderBookmark], mounting: BookmarkMounting) -> ScopedAccessOutcome {
        verifiedScopedAccess(for: bookmarks)
    }
}

/// Everything one folder panel is opened with.
struct FolderPanelRequest: Equatable {
    var canCreateDirectories = false
    var allowsMultipleSelection = false
    var message = ""
    var prompt: String
    var directoryURL: URL
}

@MainActor
public final class FolderAccessService: FolderAccessServicing {
    /// Shows the panel and returns what was chosen; empty when cancelled. Tests stand in for it to
    /// see what each choice asks for without showing one.
    private let present: @MainActor (FolderPanelRequest) -> [URL]

    public init() {
        present = Self.runOpenPanel
    }

    init(present: @escaping @MainActor (FolderPanelRequest) -> [URL]) {
        self.present = present
    }

    private static func runOpenPanel(_ request: FolderPanelRequest) -> [URL] {
        let panel = NSOpenPanel()
        panel.message = request.message
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = request.canCreateDirectories
        panel.allowsMultipleSelection = request.allowsMultipleSelection
        panel.prompt = request.prompt
        panel.directoryURL = request.directoryURL

        guard panel.runModal() == .OK else { return [] }
        if request.allowsMultipleSelection { return panel.urls }
        return panel.url.map { [$0] } ?? []
    }

    public func chooseFolder(startingAt path: String? = nil, prompt: String = "Choose Folder") -> URL? {
        chooseFolder(startingAt: path, prompt: prompt, allowNetworkStart: false)
    }

    public func chooseFolder(startingAt path: String?, prompt: String, allowNetworkStart: Bool) -> URL? {
        chooseFolder(startingAt: path, prompt: prompt, allowNetworkStart: allowNetworkStart, canCreateDirectories: false)
    }

    public func chooseDestinationFolder(startingAt path: String?, prompt: String) -> URL? {
        chooseFolder(startingAt: path, prompt: prompt, allowNetworkStart: false, canCreateDirectories: true)
    }

    private func chooseFolder(
        startingAt path: String?,
        prompt: String,
        allowNetworkStart: Bool,
        canCreateDirectories: Bool
    ) -> URL? {
        present(FolderPanelRequest(
            canCreateDirectories: canCreateDirectories,
            prompt: CoreL10n.text(String.LocalizationValue(prompt)),
            directoryURL: Self.initialPanelDirectoryURL(startingAt: path, allowNetworkStart: allowNetworkStart)
        )).first
    }

    public func chooseFolder(openingAt directory: URL, prompt: String) -> URL? {
        chooseFolder(openingAt: directory, prompt: prompt, message: "")
    }

    public func chooseFolder(openingAt directory: URL, prompt: String, message: String) -> URL? {
        present(FolderPanelRequest(
            message: message,
            prompt: CoreL10n.text(String.LocalizationValue(prompt)),
            directoryURL: Self.panelDirectoryURL(openingAt: directory)
        )).first
    }

    /// `directory` itself when it is an existing folder on a local volume, otherwise the place
    /// `initialPanelDirectoryURL` uses when it is given no path. Like `initialPanelDirectoryURL`, it
    /// never opens inside a protected media library (Music, Movies), and checks that before touching disk.
    static func panelDirectoryURL(openingAt directory: URL) -> URL {
        var isDirectory: ObjCBool = false
        if !isProtectedMediaLibraryPath(directory.standardizedFileURL),
           FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
           isDirectory.boolValue,
           let values = try? directory.resourceValues(forKeys: [.volumeIsLocalKey]),
           values.volumeIsLocal == true {
            return directory
        }
        return initialPanelDirectoryURL(startingAt: nil)
    }

    /// The person's real home folder from the password database. In a sandboxed build
    /// `FileManager.homeDirectoryForCurrentUser` is the app's container, which is never
    /// where the person keeps Pictures, Desktop or Downloads.
    public nonisolated static func realHomeDirectoryURL() -> URL {
        if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: directory), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    public func chooseFolders(startingAt path: String?, prompt: String) -> [URL] {
        present(FolderPanelRequest(
            allowsMultipleSelection: true,
            prompt: CoreL10n.text(String.LocalizationValue(prompt)),
            directoryURL: Self.initialPanelDirectoryURL(startingAt: path, allowNetworkStart: false)
        ))
    }

    /// Options used when resolving persisted security-scoped bookmarks.
    /// `.never` adds `.withoutMounting` so launch-time and background
    /// restoration never stalls trying to mount a disconnected network share
    /// or ejected drive; a user-started action may still mount it.
    nonisolated static func bookmarkResolutionOptions(for mounting: BookmarkMounting) -> URL.BookmarkResolutionOptions {
        switch mounting {
        case .allowed: [.withSecurityScope, .withoutUI]
        case .never: [.withSecurityScope, .withoutUI, .withoutMounting]
        }
    }

    public static func initialPanelDirectoryURL(startingAt path: String?, allowNetworkStart: Bool = false) -> URL {
        initialPanelDirectoryURL(
            startingAt: path,
            allowNetworkStart: allowNetworkStart,
            homeDirectory: Self.realHomeDirectoryURL()
        )
    }

    static func initialPanelDirectoryURL(
        startingAt path: String?,
        allowNetworkStart: Bool = false,
        homeDirectory: URL
    ) -> URL {
        let resolvedHome = homeDirectory.standardizedFileURL
        guard let path = path?.trimmingCharacters(in: .whitespacesAndNewlines),
              !path.isEmpty
        else {
            return resolvedHome
        }

        let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        if isProtectedMediaLibraryPath(url, homeDirectory: resolvedHome) {
            return resolvedHome
        }

        if FileManager.default.fileExists(atPath: url.path) {
            // Path exists — ask the OS whether the volume is local. Non-local
            // volumes (SMB, NFS, AFP, WebDAV) can be slow or unresponsive, so
            // drop back to home rather than hanging the open panel.
            if !allowNetworkStart,
               let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey]),
               values.volumeIsLocal == false {
                return resolvedHome
            }
        } else if url.path.hasPrefix("/Volumes/") {
            // Path no longer exists but looks like an external/network mount
            // (stale bookmark, ejected drive). Avoid it.
            return resolvedHome
        }

        let parent = url.deletingLastPathComponent()
        guard parent.path != url.path, !parent.path.isEmpty else {
            return url
        }
        return parent
    }

    static func isProtectedMediaLibraryPath(
        _ url: URL,
        homeDirectory: URL = FolderAccessService.realHomeDirectoryURL()
    ) -> Bool {
        let homePath = homeDirectory.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path == homePath || path.hasPrefix(homePath + "/") else {
            return false
        }

        let relativePath = String(path.dropFirst(homePath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let firstComponent = relativePath.split(separator: "/").first else {
            return false
        }
        return firstComponent == "Music" || firstComponent == "Movies"
    }

    public nonisolated func makeBookmark(for url: URL, key: String) throws -> FolderBookmark {
        let data = try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        return FolderBookmark(key: key, path: url.path, data: data)
    }

    public func resolveBookmark(_ bookmark: FolderBookmark) -> ResolvedFolderBookmark? {
        resolveBookmark(bookmark, mounting: .allowed)
    }

    public func resolveBookmark(_ bookmark: FolderBookmark, mounting: BookmarkMounting) -> ResolvedFolderBookmark? {
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: bookmark.data,
            options: Self.bookmarkResolutionOptions(for: mounting),
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            // Phase 1 finding #5: returning a fabricated `URL(fileURLWithPath:
            // bookmark.path)` here used to silently degrade to a plain path
            // that never had `startAccessingSecurityScopedResource` called
            // on it. Sandboxed runs then hit `EPERM` deep in file enumeration
            // and reported a generic permission error. Returning nil lets
            // callers explicitly handle the "bookmark no longer resolves"
            // case — drop it from preferences and prompt the user to re-pick.
            return nil
        }

        let refreshedBookmark = isStale ? try? makeBookmark(for: url, key: bookmark.key) : nil
        return ResolvedFolderBookmark(url: url, refreshedBookmark: refreshedBookmark)
    }

    public func scopedAccess(for bookmarks: [FolderBookmark]) -> SecurityScopedFolderAccess {
        verifiedScopedAccess(for: bookmarks).access
    }

    public func scopedAccess(for bookmarks: [FolderBookmark], mounting: BookmarkMounting) -> SecurityScopedFolderAccess {
        verifiedScopedAccess(for: bookmarks, mounting: mounting).access
    }

    /// Per-bookmark scope outcome: a key appears in `startedKeys` only
    /// when its bookmark resolved AND `startAccessingSecurityScopedResource`
    /// returned true. Watched sources use this to distinguish an ejected
    /// volume from permanently lost access.
    public func verifiedScopedAccess(for bookmarks: [FolderBookmark]) -> ScopedAccessOutcome {
        verifiedScopedAccess(for: bookmarks, mounting: .allowed)
    }

    public nonisolated func openWithoutMounting(_ bookmarks: [FolderBookmark]) async -> ScopedAccessOutcome {
        verifiedScopedAccess(for: bookmarks, mounting: .never)
    }

    public nonisolated func verifiedScopedAccess(for bookmarks: [FolderBookmark], mounting: BookmarkMounting) -> ScopedAccessOutcome {
        var accessedURLs: [URL] = []
        var startedKeys: Set<String> = []
        for bookmark in bookmarks {
            var isStale = false
            guard let url = try? URL(
                resolvingBookmarkData: bookmark.data,
                options: Self.bookmarkResolutionOptions(for: mounting),
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) else {
                continue
            }
            if url.startAccessingSecurityScopedResource() {
                accessedURLs.append(url)
                startedKeys.insert(bookmark.key)
            }
        }
        return ScopedAccessOutcome(
            access: SecurityScopedFolderAccess(accessedURLs: accessedURLs),
            startedKeys: startedKeys
        )
    }

    public nonisolated func validateFolder(_ url: URL, role: FolderRole) throws {
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw FolderValidationError.pathDoesNotExist(role: role, path: url.path)
        }
        guard isDirectory.boolValue else {
            throw FolderValidationError.notDirectory(role: role, path: url.path)
        }
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            throw FolderValidationError.unreadable(role: role, path: url.path)
        }
        if role == .destination && !FileManager.default.isWritableFile(atPath: url.path) {
            throw FolderValidationError.unwritable(role: role, path: url.path)
        }
    }
}
