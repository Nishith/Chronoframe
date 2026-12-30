import Darwin
import Foundation
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif

/// One folder (or loose file) the person chose to organize
/// (chronoframe-planning#127).
struct SavedSource: Equatable, Identifiable {
    enum State: Equatable {
        /// Part of the next preview or copy.
        case listed(URL, isFile: Bool)
        case unreachable
        case inTrash
        case overlapsDestination
        /// Inside a listed folder, where reading that folder never looks.
        case unread(inside: String)
    }

    var id = UUID()
    /// The saved path and its authorization; `data` is empty when none could
    /// be written.
    var bookmark: FolderBookmark
    var state: State
    /// Its folder was not on disk the last time its bookmark did not resolve.
    var wasMissing = false
    /// Where it was saved before a look found it moved; nil once that is saved.
    var followedFrom: String?

    var path: String { bookmark.path }

    var listedURL: URL? {
        if case let .listed(url, _) = state { return url }
        return nil
    }
}

/// The only reader and writer of the stored keys of the person's own source
/// folders, so those keys can't disagree. Older builds read what it writes:
/// one folder under `manual.source`, several under `manual.sourceItem.<n>`.
@MainActor
struct SavedSourceRecords {
    let preferencesStore: PreferencesStore
    let resolver: BookmarkPathResolver
    let folderAccessService: any FolderAccessServicing
    let isStagingPath: (String) -> Bool

    private var manualKey: String {
        resolver.bookmarkKey(for: .source, profileName: nil)
    }

    /// Every saved folder, in order. Nothing is resolved away or deleted here.
    func load(mounting: BookmarkMounting) -> [FolderBookmark] {
        let listKeys = resolver.sourceItemKeysInIndexOrder()
        let paths = preferencesStore.manualSourceItemPaths
        guard listKeys.isEmpty, paths.count <= 1 else {
            var stored = listKeys.compactMap { preferencesStore.bookmark(for: $0) }
            let storedPaths = Set(stored.map(\.path))
            let storedKeys = Set(listKeys)
            // A saved path with no key at its place: an older build could not
            // write its bookmark.
            for (index, path) in paths.enumerated() {
                let key = resolver.sourceItemBookmarkKey(index: index)
                if !storedPaths.contains(path), !storedKeys.contains(key) {
                    stored.append(FolderBookmark(key: key, path: path, data: Data()))
                }
            }
            var seen = Set<String>()
            return stored.filter { seen.insert($0.path).inserted }
        }
        return plainFolder(savedPaths: paths, mounting: mounting).map { [$0] } ?? []
    }

    /// One folder saved on its own.
    private func plainFolder(savedPaths: [String], mounting: BookmarkMounting) -> FolderBookmark? {
        let remembered = preferencesStore.lastManualSourcePath
        let manual = preferencesStore.bookmark(for: manualKey)
        let path = !remembered.isEmpty ? remembered : (savedPaths.first ?? manual?.path ?? "")
        guard !path.isEmpty, !isStagingPath(path) else { return nil }
        let unauthorized = FolderBookmark(key: manualKey, path: path, data: Data())
        guard let manual, !manual.data.isEmpty else { return unauthorized }
        if manual.path == path { return manual }
        // An older build could leave another folder's bookmark here. It is this
        // folder's only if resolving it leads to this same canonical path.
        func canonical(_ raw: String) -> String {
            URL(fileURLWithPath: raw).resolvingSymlinksInPath().standardizedFileURL.path
        }
        if let resolved = folderAccessService.resolveBookmark(manual, mounting: mounting)?.url.path,
           canonical(resolved) == canonical(path) {
            return manual
        }
        return unauthorized
    }

    /// Writes exactly `sources`, the listed ones first, and returns them in the
    /// order and under the keys they are now saved with.
    func save(_ sources: [SavedSource]) -> [SavedSource] {
        var saved = sources.filter { $0.listedURL != nil } + sources.filter { $0.listedURL == nil }
        let existingListKeys = resolver.sourceItemKeysInIndexOrder()
        // One folder is saved on its own; a loose file needs the list form,
        // which an unreachable entry keeps because its kind isn't known.
        let isPlain: Bool
        if saved.count == 1 {
            if case let .listed(_, isFile) = saved[0].state {
                isPlain = !isFile
            } else {
                isPlain = existingListKeys.isEmpty
            }
        } else {
            isPlain = false
        }

        var listKeys = Set<String>()
        if !isPlain {
            for index in saved.indices {
                saved[index].bookmark.key = resolver.sourceItemBookmarkKey(index: index)
                listKeys.insert(saved[index].bookmark.key)
                preferencesStore.storeBookmark(saved[index].bookmark)
            }
        } else {
            saved[0].bookmark.key = manualKey
        }
        for key in existingListKeys where !listKeys.contains(key) {
            preferencesStore.removeBookmark(for: key)
        }
        // `manual.source` and the remembered path always name the first entry,
        // never a folder that is no longer on the list.
        if let first = saved.first?.bookmark, !first.data.isEmpty {
            preferencesStore.storeBookmark(FolderBookmark(key: manualKey, path: first.path, data: first.data))
        } else {
            preferencesStore.removeBookmark(for: manualKey)
        }
        preferencesStore.lastManualSourcePath = saved.first?.path ?? ""
        preferencesStore.manualSourceItemPaths = saved.map(\.path)
        return saved
    }

    /// A saved authorization for this very folder, from any source key.
    func storedBookmark(forPath path: String, preferring keys: [String] = []) -> FolderBookmark? {
        let profileKeys = preferencesStore.bookmarkKeys(withPrefix: "profile.")
            .filter { $0.hasSuffix(".\(FolderRole.source.rawValue)") }
        return (keys + resolver.sourceItemKeysInIndexOrder() + [manualKey] + profileKeys)
            .lazy
            .compactMap { preferencesStore.bookmark(for: $0) }
            .first { $0.path == path && !$0.data.isEmpty }
    }

    /// A new bookmark for `url`, or nil when one can't be written.
    func makeBookmark(for url: URL) async -> FolderBookmark? {
        let service = folderAccessService
        let key = manualKey
        return await Task.detached(priority: .userInitiated) {
            try? service.makeBookmark(for: url, key: key)
        }.value
    }
}

enum SavedSourceDisk {
    /// Whether the app can open what is at `path`. Used for an entry that has
    /// no bookmark: in the sandbox it is then usable only if it opens.
    static func canRead(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return false }
        if isDirectory.boolValue {
            guard let directory = opendir(path) else { return false }
            closedir(directory)
            return true
        }
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        try? handle.close()
        return true
    }

    static func isFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    /// Whether reading `folder` reaches `inner`: `MediaDiscovery` never walks
    /// into hidden items, packages or links.
    static func reading(_ folder: URL, reaches inner: URL) -> Bool {
        var url = inner
        while url.path.count > folder.path.count {
            if url.lastPathComponent.hasPrefix(".") { return false }
            let values = try? url.resourceValues(forKeys: [.isPackageKey, .isSymbolicLinkKey])
            if values?.isPackage == true || values?.isSymbolicLink == true { return false }
            url = url.deletingLastPathComponent()
        }
        return true
    }
}

/// Asks the disk whether paths are there, or can be opened, off the main actor
/// and off the cooperative pool. A path whose server never answers holds one
/// thread for each question, not one for every check.
final class SourcePresenceCheck: @unchecked Sendable {
    static let shared = SourcePresenceCheck()

    private enum Question: Hashable {
        case exists(String)
        case canOpen(String)
    }

    private let lock = NSLock()
    private var waiting: [Question: [CheckedContinuation<Bool, Never>]] = [:]

    func exists(_ path: String) async -> Bool {
        await ask(.exists(path)) { FileManager.default.fileExists(atPath: path) }
    }

    /// `SavedSourceDisk.canRead`.
    func canOpen(_ path: String) async -> Bool {
        await ask(.canOpen(path)) { SavedSourceDisk.canRead(path) }
    }

    private func ask(_ question: Question, _ look: @escaping @Sendable () -> Bool) async -> Bool {
        await withCheckedContinuation { continuation in
            let isFirst = lock.withLock {
                waiting[question, default: []].append(continuation)
                return waiting[question]?.count == 1
            }
            guard isFirst else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let answer = look()
                let waiters = self.lock.withLock { self.waiting.removeValue(forKey: question) ?? [] }
                for waiter in waiters {
                    waiter.resume(returning: answer)
                }
            }
        }
    }

    /// The answer of `operation`, or nil when none arrives within `limit`. A
    /// late operation is left to finish by itself.
    static func answer<Value: Sendable>(
        within limit: Duration, _ operation: @escaping @Sendable () async -> Value
    ) async -> Value? {
        let (stream, continuation) = AsyncStream<Value?>.makeStream(bufferingPolicy: .bufferingOldest(1))
        Task.detached(priority: .userInitiated) {
            continuation.yield(await operation())
            continuation.finish()
        }
        let timer = Task.detached {
            try? await Task.sleep(for: limit)
            continuation.yield(nil)
            continuation.finish()
        }
        defer { timer.cancel() }
        for await value in stream {
            return value
        }
        return nil
    }
}
