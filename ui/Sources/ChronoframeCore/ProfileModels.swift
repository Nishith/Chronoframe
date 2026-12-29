import Foundation

public struct Profile: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: String { name }
    public var name: String
    public var sourcePath: String
    public var destinationPath: String

    public init(name: String, sourcePath: String, destinationPath: String) {
        self.name = name
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
    }
}

public enum FolderRole: String, Codable, Sendable {
    case source
    case destination
}

public struct FolderBookmark: Codable, Equatable, Sendable {
    public var key: String
    public var path: String
    public var data: Data

    public init(key: String, path: String, data: Data) {
        self.key = key
        self.path = path
        self.data = data
    }
}

public enum RunHistoryEntryKind: String, Codable, CaseIterable, Sendable {
    case dryRunReport
    case auditReceipt
    case dedupeAuditReceipt
    case reorganizeAuditReceipt
    case runLog
    case queueDatabase
    case csvArtifact
    case jsonArtifact
    case runOutcome

    public var title: String {
        switch self {
        case .dryRunReport:
            return "Dry Run Report"
        case .auditReceipt:
            return "Audit Receipt"
        case .dedupeAuditReceipt:
            return "Dedupe Receipt"
        case .reorganizeAuditReceipt:
            return "Reorganize Receipt"
        case .runLog:
            return "Run Log"
        case .queueDatabase:
            return "Queue Database"
        case .csvArtifact:
            return "CSV Artifact"
        case .jsonArtifact:
            return "JSON Artifact"
        case .runOutcome:
            return "Copy Summary"
        }
    }

    public var systemImage: String {
        switch self {
        case .dryRunReport:
            return "doc.text.magnifyingglass"
        case .auditReceipt:
            return "checklist"
        case .dedupeAuditReceipt:
            return "rectangle.on.rectangle.angled"
        case .reorganizeAuditReceipt:
            return "arrow.triangle.swap"
        case .runLog:
            return "text.append"
        case .queueDatabase:
            return "internaldrive"
        case .csvArtifact:
            return "tablecells"
        case .jsonArtifact:
            return "curlybraces"
        case .runOutcome:
            return "list.bullet.rectangle"
        }
    }
}

public struct RunHistoryEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let kind: RunHistoryEntryKind
    public let title: String
    public let path: String
    public let relativePath: String
    public let fileSizeBytes: Int64?
    public let createdAt: Date
    public let recoveryState: MutationRecoveryState?
    /// When a Deduplicate cleanup's files were all put back. Nil while there is
    /// something left to restore.
    public let restoredAt: Date?

    public init(
        id: UUID = UUID(),
        kind: RunHistoryEntryKind,
        title: String,
        path: String,
        relativePath: String? = nil,
        fileSizeBytes: Int64? = nil,
        createdAt: Date,
        recoveryState: MutationRecoveryState? = nil,
        restoredAt: Date? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.path = path
        self.relativePath = relativePath ?? URL(fileURLWithPath: path).lastPathComponent
        self.fileSizeBytes = fileSizeBytes
        self.createdAt = createdAt
        self.recoveryState = recoveryState
        self.restoredAt = restoredAt
    }
}

public enum SidebarDestination: String, CaseIterable, Identifiable, Hashable, Sendable {
    case organize
    case photos
    case deduplicate
    case verify
    case guardian
    case profiles
    case nasLibrary

    /// The destinations shown in the primary sidebar, in order. Library Guardian
    /// is appended only when its capability flag is enabled, so it stays hidden
    /// (and its whole workspace merges dark) until every phase lands.
    public static var primaryNavigationCases: [SidebarDestination] {
        var cases: [SidebarDestination] = [.organize, .photos, .deduplicate]
        if GuardianVerifyCapability.isEnabled {
            cases.append(.verify)
        }
        if NASCapability.isEnabled {
            cases.append(.nasLibrary)
        }
        if GuardianCapability.isEnabled {
            cases.append(.guardian)
        }
        return cases
    }

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .organize:
            return "Organize"
        case .photos:
            return "Photos"
        case .deduplicate:
            return "Deduplicate"
        case .verify:
            return "Verify"
        case .guardian:
            return "Guardian"
        case .profiles:
            return "Profiles"
        case .nasLibrary:
            return "NAS Library"
        }
    }

    public var subtitle: String {
        switch self {
        case .organize:
            return "Sort into dated folders"
        case .photos:
            return "Copy from Apple Photos"
        case .deduplicate:
            return "Remove extra copies"
        case .verify:
            return "Check your archive for changed or missing files"
        case .guardian:
            return "Detect bit rot, mirror, and restore"
        case .profiles:
            return "Reusable saved setups"
        case .nasLibrary:
            return "Assess a library on your NAS"
        }
    }

    public var systemImage: String {
        switch self {
        case .organize:
            return "square.stack.3d.up"
        case .photos:
            return "photo.on.rectangle.angled"
        case .deduplicate:
            return "rectangle.on.rectangle.angled"
        case .verify:
            return "checkmark.shield"
        case .guardian:
            return "checkmark.shield"
        case .profiles:
            return "person.crop.rectangle.stack"
        case .nasLibrary:
            return "externaldrive.connected.to.line.below"
        }
    }

    /// Sidebar section a destination belongs to. The sidebar groups
    /// destinations under named headers so it has room to grow without
    /// becoming a flat list.
    public var section: SidebarSection {
        switch self {
        case .organize, .photos, .deduplicate, .verify, .guardian, .nasLibrary:
            return .library
        case .profiles:
            return .preferences
        }
    }
}

/// Named groupings that the sidebar uses to lay out destinations. Currently
/// only two sections exist, but the enum is the seam new workspaces hook
/// into — adding "Tools" or "Insights" later is a one-line change here.
public enum SidebarSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case library
    case preferences

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .library:
            return "Library"
        case .preferences:
            return "Preferences"
        }
    }
}

/// Sub-sections nested inside the Organize sidebar destination. The original
/// Setup / Run / Run History flows live here; Sources leads the strip
/// because it is where new work arrives (incoming → configure → run →
/// verify → history).
public enum OrganizeSubSection: String, CaseIterable, Identifiable, Hashable, Sendable, Codable {
    case sources
    case setup
    case run
    case health
    case history

    public var id: String { rawValue }

    public static let primaryFlow: [OrganizeSubSection] = [.setup, .run, .history]
    public static let secondary: [OrganizeSubSection] = [.sources, .health]
    public static var displayOrder: [OrganizeSubSection] { primaryFlow + secondary }

    public var title: String {
        switch self {
        case .sources:
            return "Watched Folders"
        case .setup:
            return "Choose Folders"
        case .run:
            return "Preview & Copy"
        case .health:
            return "Health"
        case .history:
            return "History"
        }
    }

    public var subtitle: String {
        switch self {
        case .sources:
            return "Get told when new photos arrive"
        case .setup:
            return "What to organize and where it goes"
        case .run:
            return "Check the plan, then copy"
        case .health:
            return "Checks on your organized library"
        case .history:
            return "Past copies, reports and undo"
        }
    }

    public var systemImage: String {
        switch self {
        case .sources:
            return "tray.and.arrow.down"
        case .setup:
            return "slider.horizontal.3"
        case .run:
            return "bolt.horizontal.circle"
        case .health:
            return "heart.text.square"
        case .history:
            return "clock.arrow.circlepath"
        }
    }
}

/// Two-axis routing target. Combines the top-level sidebar destination with
/// the optional Organize sub-section so coordinators can navigate to a
/// specific tab+sub-tab in one call.
public enum AppRoute: Hashable, Sendable {
    case organize(OrganizeSubSection)
    case photos
    case deduplicate
    case guardian
    case profiles

    public var sidebar: SidebarDestination {
        switch self {
        case .organize: return .organize
        case .photos: return .photos
        case .deduplicate: return .deduplicate
        case .guardian: return .guardian
        case .profiles: return .profiles
        }
    }

    public var organizeSubSection: OrganizeSubSection? {
        if case let .organize(sub) = self { return sub }
        return nil
    }
}
