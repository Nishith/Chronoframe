import Foundation

public struct MediaDiscoveryEntry: Equatable, Sendable {
    public var path: String
    public var isDirectory: Bool

    public init(path: String, isDirectory: Bool) {
        self.path = path
        self.isDirectory = isDirectory
    }
}

/// Result of reading a staged source's drop manifest without enumerating it.
/// Declared at file scope because `MediaDiscovery` already has a private
/// nested type of this name.
public enum DropManifestLookup: Equatable, Sendable {
    case absent
    case items([String])
    case unreadable
}

/// File-scope spelling of the public lookup type, for use inside `MediaDiscovery`
/// where the private nested type shadows the name. A module-qualified name would
/// not compile in the single-target Xcode build.
public typealias StagedDropManifestLookup = DropManifestLookup

public enum MediaDiscovery {
    public struct DirectoryIssue: Equatable, Sendable {
        public var path: String
        public var message: String

        public init(path: String, message: String) {
            self.path = path
            self.message = message
        }
    }

    private struct DropManifest: Decodable {
        var items: [Item]
        var allowsExternalItems: Bool?

        struct Item: Decodable {
            var path: String
            var isDirectory: Bool
        }
    }

    private static let dropManifestFilename = ".chronoframe_drop_manifest.json"

    public static func discoverMediaFiles(
        at rootURL: URL,
        isCancelled: @Sendable () -> Bool = { false },
        onDirectoryIssue: (@Sendable (DirectoryIssue) -> Void)? = nil,
        onExcluded: ((RunExcludedItem) -> Void)? = nil
    ) throws -> [String] {
        var results: [String] = []
        try enumerateMediaFiles(
            at: rootURL,
            isCancelled: isCancelled,
            onDirectoryIssue: onDirectoryIssue,
            onExcluded: onExcluded,
            visitCompanionPath: nil
        ) { path in
            results.append(path)
        }
        return results
    }

    /// Discovers media files and, separately, `.xmp`/`.aae` companion files
    /// using the same traversal rules (hidden files, symlinks, packages and
    /// dataless files are skipped). Companions are never media entries.
    public static func discoverMediaAndCompanions(
        at rootURL: URL,
        isCancelled: @Sendable () -> Bool = { false },
        onDirectoryIssue: (@Sendable (DirectoryIssue) -> Void)? = nil,
        onExcluded: ((RunExcludedItem) -> Void)? = nil
    ) throws -> (media: [String], companions: [String]) {
        var media: [String] = []
        var companions: [String] = []
        try enumerateMediaFiles(
            at: rootURL,
            isCancelled: isCancelled,
            onDirectoryIssue: onDirectoryIssue,
            onExcluded: onExcluded,
            visitCompanionPath: { companions.append($0) }
        ) { path in
            media.append(path)
        }
        return (media, companions)
    }

    /// `discoverMediaAndCompanions` plus the `.json` files that may be Google
    /// Takeout sidecars. Each candidate is handed over instead of being
    /// reported as `unsupportedType`; the caller reports the ones it does not
    /// use. Hidden, skip-rule, dataless, symlink and package handling is shared.
    public static func discoverMediaCompanionsAndTakeoutCandidates(
        at rootURL: URL,
        isCancelled: @Sendable () -> Bool = { false },
        onDirectoryIssue: (@Sendable (DirectoryIssue) -> Void)? = nil,
        onExcluded: ((RunExcludedItem) -> Void)? = nil
    ) throws -> (media: [String], companions: [String], takeoutCandidates: [String]) {
        var media: [String] = []
        var companions: [String] = []
        var takeoutCandidates: [String] = []
        try enumerateMediaFiles(
            at: rootURL,
            isCancelled: isCancelled,
            onDirectoryIssue: onDirectoryIssue,
            onExcluded: onExcluded,
            visitCompanionPath: { companions.append($0) },
            visitTakeoutCandidatePath: { takeoutCandidates.append($0) }
        ) { path in
            media.append(path)
        }
        return (media, companions, takeoutCandidates)
    }

    public static func enumerateMediaFiles(
        at rootURL: URL,
        useDropManifest: Bool = true,
        isCancelled: @Sendable () -> Bool = { false },
        onDirectoryIssue: (@Sendable (DirectoryIssue) -> Void)? = nil,
        onExcluded: ((RunExcludedItem) -> Void)? = nil,
        _ body: (String) throws -> Void
    ) throws {
        try enumerateMediaFiles(
            at: rootURL,
            useDropManifest: useDropManifest,
            isCancelled: isCancelled,
            onDirectoryIssue: onDirectoryIssue,
            onExcluded: onExcluded,
            visitCompanionPath: nil,
            body
        )
    }

    private static func enumerateMediaFiles(
        at rootURL: URL,
        useDropManifest: Bool = true,
        isCancelled: @Sendable () -> Bool,
        onDirectoryIssue: (@Sendable (DirectoryIssue) -> Void)?,
        onExcluded: ((RunExcludedItem) -> Void)?,
        visitCompanionPath: ((String) throws -> Void)?,
        visitTakeoutCandidatePath: ((String) throws -> Void)? = nil,
        _ body: (String) throws -> Void
    ) throws {
        switch useDropManifest ? readDropManifest(at: rootURL) : .absent {
        case let .present(manifest):
            try enumerateManifest(manifest, rootURL: rootURL, isCancelled: isCancelled, onDirectoryIssue: onDirectoryIssue, onExcluded: onExcluded, visitFilePath: body, visitCompanionPath: visitCompanionPath, visitTakeoutCandidatePath: visitTakeoutCandidatePath)
            return
        case let .corrupt(manifestURL, error):
            // The staging directory only contains the manifest; falling
            // through to `walk()` would silently report "0 files to
            // organize". Surface a DirectoryIssue instead so the caller
            // can show the user something actionable.
            onDirectoryIssue?(DirectoryIssue(
                path: manifestURL.path,
                message: "Drop manifest could not be read: \(error.localizedDescription)"
            ))
            return
        case .absent:
            break
        }
        try walk(directoryURL: rootURL, isCancelled: isCancelled, onDirectoryIssue: onDirectoryIssue, onExcluded: onExcluded, visitFilePath: body, visitCompanionPath: visitCompanionPath, visitTakeoutCandidatePath: visitTakeoutCandidatePath)
    }

    private enum DropManifestLookup {
        case present(DropManifest)
        case corrupt(URL, Error)
        case absent
    }

    public static func walkEntries(
        at rootURL: URL,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> [MediaDiscoveryEntry] {
        var entries: [MediaDiscoveryEntry] = []
        try walkEntries(directoryURL: rootURL, isCancelled: isCancelled, entries: &entries)
        return entries
    }

    private static func walk(
        directoryURL: URL,
        isCancelled: @Sendable () -> Bool,
        onDirectoryIssue: (@Sendable (DirectoryIssue) -> Void)?,
        onExcluded: ((RunExcludedItem) -> Void)?,
        visitFilePath: (String) throws -> Void,
        visitCompanionPath: ((String) throws -> Void)? = nil,
        visitTakeoutCandidatePath: ((String) throws -> Void)? = nil
    ) throws {
        try throwIfCancelled(isCancelled)
        let partition = try partitionedChildren(of: directoryURL, onDirectoryIssue: onDirectoryIssue, onExcluded: onExcluded)

        for child in partition.files {
            try throwIfCancelled(isCancelled)
            // Drain Foundation autoreleased temporaries (URL/NSString/NSDictionary bridges,
            // FileHandle, NSRegularExpression results) per-iteration. Without this, the
            // pool only drains when plan()/executeQueuedJobs() returns, which on large
            // trees (10k+ files) can pin hundreds of MB of otherwise-dead NSObjects.
            try autoreleasepool {
                let name = child.lastPathComponent
                if name.hasPrefix(".") {
                    onExcluded?(RunExcludedItem(path: child.path, reason: .hidden))
                    return
                }

                if MediaLibraryRules.shouldSkipDiscoveredFile(named: name) {
                    onExcluded?(RunExcludedItem(path: child.path, reason: .skipRule))
                    return
                }

                if MediaLibraryRules.isSupportedMediaFile(path: child.path) {
                    try visitFilePath(child.path)
                } else if let visitCompanionPath,
                          MediaLibraryRules.isCompanionFile(path: child.path) {
                    try visitCompanionPath(child.path)
                } else if let visitTakeoutCandidatePath,
                          MediaLibraryRules.isTakeoutSidecarCandidate(path: child.path) {
                    try visitTakeoutCandidatePath(child.path)
                } else {
                    onExcluded?(RunExcludedItem(path: child.path, reason: .unsupportedType))
                }
            }
        }

        for child in partition.directories {
            try throwIfCancelled(isCancelled)
            try walk(directoryURL: child, isCancelled: isCancelled, onDirectoryIssue: onDirectoryIssue, onExcluded: onExcluded, visitFilePath: visitFilePath, visitCompanionPath: visitCompanionPath, visitTakeoutCandidatePath: visitTakeoutCandidatePath)
        }
    }

    private static func walkEntries(
        directoryURL: URL,
        isCancelled: @Sendable () -> Bool,
        entries: inout [MediaDiscoveryEntry]
    ) throws {
        try throwIfCancelled(isCancelled)
        let children = try sortedChildren(of: directoryURL, onDirectoryIssue: nil)
        for child in children {
            try throwIfCancelled(isCancelled)
            let name = child.lastPathComponent
            if name.hasPrefix(".") {
                continue
            }

            let resourceValues = try child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey])
            if resourceValues.isSymbolicLink == true || resourceValues.isPackage == true {
                continue
            }
            let isDirectory = resourceValues.isDirectory == true
            entries.append(MediaDiscoveryEntry(path: child.path, isDirectory: isDirectory))

            if isDirectory {
                try walkEntries(directoryURL: child, isCancelled: isCancelled, entries: &entries)
            }
        }
    }

    private static func throwIfCancelled(_ isCancelled: @Sendable () -> Bool) throws {
        if isCancelled() {
            throw CancellationError()
        }
    }

    private static func partitionedChildren(
        of directoryURL: URL,
        onDirectoryIssue: (@Sendable (DirectoryIssue) -> Void)?,
        onExcluded: ((RunExcludedItem) -> Void)? = nil
    ) throws -> (directories: [URL], files: [URL]) {
        let children: [URL]
        do {
            children = try FileManager.default.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey, .ubiquitousItemDownloadingStatusKey],
                options: []
            )
        } catch {
            onDirectoryIssue?(
                DirectoryIssue(
                    path: directoryURL.path,
                    message: "Chronoframe could not read this folder, so it was skipped: \(directoryURL.path)"
                )
            )
            return ([], [])
        }

        var directories: [URL] = []
        var files: [URL] = []

        for child in children {
            let name = child.lastPathComponent
            if name.hasPrefix(".") {
                onExcluded?(RunExcludedItem(path: child.path, reason: .hidden))
                continue
            }

            let isDirectory: Bool
            do {
                let resourceValues = try child.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey, .ubiquitousItemDownloadingStatusKey])
                if resourceValues.isSymbolicLink == true || resourceValues.isPackage == true {
                    onExcluded?(RunExcludedItem(path: child.path, reason: .symlinkOrPackage))
                    continue
                }
                #if DEBUG
                let isDataless = isICloudDatalessProvider(child)
                #else
                let isDataless = resourceValues.ubiquitousItemDownloadingStatus == .notDownloaded
                #endif
                if isDataless {
                    onExcluded?(RunExcludedItem(path: child.path, reason: .cloudDataless))
                    continue
                }
                isDirectory = resourceValues.isDirectory == true
                if !isDirectory, resourceValues.isRegularFile != true {
                    onExcluded?(RunExcludedItem(path: child.path, reason: resourceValues.isRegularFile == nil ? .attributesUnreadable : .unsupportedType))
                    continue
                }
            } catch {
                onExcluded?(RunExcludedItem(path: child.path, reason: .attributesUnreadable))
                continue
            }

            if isDirectory {
                directories.append(child)
            } else {
                files.append(child)
            }
        }

        let sorter: (URL, URL) -> Bool = {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        return (directories.sorted(by: sorter), files.sorted(by: sorter))
    }

    private static func sortedChildren(
        of directoryURL: URL,
        onDirectoryIssue: (@Sendable (DirectoryIssue) -> Void)?
    ) throws -> [URL] {
        let partition = try partitionedChildren(of: directoryURL, onDirectoryIssue: onDirectoryIssue)
        return partition.directories + partition.files
    }

    /// Returns true when `url` should NOT participate in drop-manifest
    /// traversal: it's a symbolic link, an app bundle, a package, or
    /// otherwise outside what the filesystem walk would accept as a
    /// child. Mirrors the children-filter in `partitionedChildren` so
    /// the drop-intake path enforces the same documented invariant.
    private static func isManifestEntryFiltered(url: URL) -> Bool {
        let resourceValues = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isPackageKey])
        if resourceValues?.isSymbolicLink == true { return true }
        if resourceValues?.isPackage == true { return true }
        return false
    }

    private static func readDropManifest(at rootURL: URL) -> DropManifestLookup {
        let manifestURL = rootURL.appendingPathComponent(dropManifestFilename)
        // Distinguish "manifest is absent" (no `.chronoframe_drop_manifest.json`
        // → fall back to filesystem walk) from "manifest is present but
        // unreadable / undecodable" (surface a DirectoryIssue so the
        // user gets a real diagnosis instead of a silent empty result).
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            return .absent
        }
        do {
            let data = try Data(contentsOf: manifestURL)
            let manifest = try JSONDecoder().decode(DropManifest.self, from: data)
            return .present(manifest)
        } catch {
            return .corrupt(manifestURL, error)
        }
    }

    /// Read-only: reports the item paths of a staged source's drop manifest,
    /// using the same decoding as `enumerateMediaFiles`. Never writes.
    public static func dropManifestLookup(inSourceRoot sourceRoot: String) -> StagedDropManifestLookup {
        switch readDropManifest(at: URL(fileURLWithPath: sourceRoot, isDirectory: true)) {
        case let .present(manifest):
            return .items(manifest.items.map(\.path))
        case .corrupt:
            return .unreadable
        case .absent:
            return .absent
        }
    }

    #if DEBUG
    nonisolated(unsafe) public static var isICloudDatalessProvider: @Sendable (URL) -> Bool = { url in
        do {
            let values = try url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
            if let status = values.ubiquitousItemDownloadingStatus {
                return status == .notDownloaded
            }
        } catch {}
        return false
    }
    #endif

    private static func isICloudDataless(_ url: URL) -> Bool {
        #if DEBUG
        return isICloudDatalessProvider(url)
        #else
        do {
            let values = try url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
            if let status = values.ubiquitousItemDownloadingStatus {
                return status == .notDownloaded
            }
        } catch {}
        return false
        #endif
    }

    private static func enumerateManifest(
        _ manifest: DropManifest,
        rootURL: URL,
        isCancelled: @Sendable () -> Bool,
        onDirectoryIssue: (@Sendable (DirectoryIssue) -> Void)?,
        onExcluded: ((RunExcludedItem) -> Void)?,
        visitFilePath: (String) throws -> Void,
        visitCompanionPath: ((String) throws -> Void)? = nil,
        visitTakeoutCandidatePath: ((String) throws -> Void)? = nil
    ) throws {
        var seen = Set<String>()
        var seenFiles = Set<String>()
        var seenCompanions = Set<String>()
        var seenTakeoutCandidates = Set<String>()

        func canonicalKey(for path: String) -> String {
            URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        }

        func dedupedVisitFile(_ path: String) throws {
            if seenFiles.insert(canonicalKey(for: path)).inserted {
                try visitFilePath(path)
            }
        }
        func dedupedVisitCompanion(_ path: String) throws {
            guard let visitCompanionPath else { return }
            if seenCompanions.insert(canonicalKey(for: path)).inserted {
                try visitCompanionPath(path)
            }
        }
        func dedupedVisitTakeout(_ path: String) throws {
            guard let visitTakeoutCandidatePath else { return }
            if seenTakeoutCandidates.insert(canonicalKey(for: path)).inserted {
                try visitTakeoutCandidatePath(path)
            }
        }

        for item in manifest.items {
            try throwIfCancelled(isCancelled)
            let url = URL(fileURLWithPath: item.path).standardizedFileURL
            guard seen.insert(url.path).inserted else { continue }
            if manifest.allowsExternalItems != true,
               !SafePathContainment.isContained(url, in: rootURL) {
                onDirectoryIssue?(DirectoryIssue(
                    path: url.path,
                    message: "Skipped: manifest entry outside source root, package, symlink, or photo library."
                ))
                onExcluded?(RunExcludedItem(path: url.path, reason: .outsideRoot))
                continue
            }

            // Phase 1 finding #9: apply the same filter the
            // filesystem walk applies to its children. `walk()` only
            // filters CHILDREN — not the root it was given — so
            // without an explicit check here, a manifest entry like
            // `~/Pictures/Photos Library.photoslibrary` (a package /
            // photo library) is descended into and library-internal
            // masters get queued as source files. The documented
            // invariant in AGENTS.md is that traversal must not
            // follow packages or photo libraries.
            if isManifestEntryFiltered(url: url) {
                onDirectoryIssue?(DirectoryIssue(
                    path: url.path,
                    message: "Skipped: drop targets cannot be symlinks, app bundles, packages, or photo libraries."
                ))
                onExcluded?(RunExcludedItem(path: url.path, reason: .symlinkOrPackage))
                continue
            }

            if !item.isDirectory {
                let regular = try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile
                guard regular == true else {
                    onExcluded?(RunExcludedItem(path: url.path, reason: regular == nil ? .attributesUnreadable : .unsupportedType))
                    continue
                }
            }
            if item.isDirectory {
                try walk(
                    directoryURL: url,
                    isCancelled: isCancelled,
                    onDirectoryIssue: onDirectoryIssue,
                    onExcluded: onExcluded,
                    visitFilePath: dedupedVisitFile,
                    visitCompanionPath: visitCompanionPath != nil ? dedupedVisitCompanion : nil,
                    visitTakeoutCandidatePath: visitTakeoutCandidatePath != nil ? dedupedVisitTakeout : nil
                )
            } else if !url.lastPathComponent.hasPrefix("."),
                      MediaLibraryRules.isSupportedMediaFile(path: url.path) {
                if isICloudDataless(url) {
                    onExcluded?(RunExcludedItem(path: url.path, reason: .cloudDataless))
                    continue
                }
                try dedupedVisitFile(url.path)
            } else if visitCompanionPath != nil,
                      !url.lastPathComponent.hasPrefix("."),
                      !MediaLibraryRules.shouldSkipDiscoveredFile(named: url.lastPathComponent),
                      MediaLibraryRules.isCompanionFile(path: url.path) {
                if isICloudDataless(url) {
                    onExcluded?(RunExcludedItem(path: url.path, reason: .cloudDataless))
                    continue
                }
                try dedupedVisitCompanion(url.path)
            } else if visitTakeoutCandidatePath != nil,
                      !url.lastPathComponent.hasPrefix("."),
                      !MediaLibraryRules.shouldSkipDiscoveredFile(named: url.lastPathComponent),
                      MediaLibraryRules.isTakeoutSidecarCandidate(path: url.path) {
                if isICloudDataless(url) {
                    onExcluded?(RunExcludedItem(path: url.path, reason: .cloudDataless))
                    continue
                }
                try dedupedVisitTakeout(url.path)
            } else if url.lastPathComponent.hasPrefix(".") {
                onExcluded?(RunExcludedItem(path: url.path, reason: .hidden))
            } else if MediaLibraryRules.shouldSkipDiscoveredFile(named: url.lastPathComponent) {
                onExcluded?(RunExcludedItem(path: url.path, reason: .skipRule))
            } else {
                onExcluded?(RunExcludedItem(path: url.path, reason: .unsupportedType))
            }
        }
    }
}
