#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import Foundation
import SwiftUI

/// What the Protected Folders card offers for one state of the list and the session (C-09). Plain
/// values in, plain values out, so the card's rules are tested without rendering SwiftUI.
struct ProtectedFoldersCardModel: Equatable {
    struct Row: Equatable, Identifiable {
        /// The folder as stored: relative to the Deduplicate folder.
        let relativePath: String
        /// Set only when the folder has a problem.
        let statusLine: String?

        var id: String { relativePath }
    }

    let rows: [Row]
    /// The list exists but cannot be read.
    let isUnreadable: Bool
    /// The Deduplicate folder cannot be reached, so its list cannot be read. No rows, no Add
    /// Folder and no Start a New List: only plugging the drive in or choosing the folder again helps.
    let isRootUnreachable: Bool
    let status: DeduplicateSessionStore.Status

    init(rules: ResolvedDeduplicateFolderRules, rootPath: String, status: DeduplicateSessionStore.Status) {
        let root = URL(fileURLWithPath: rootPath).standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        var statusLines: [String: String] = [:]
        for problem in rules.problems {
            switch problem {
            case .protectedFolderMissing(let relativePath), .protectedFolderUnavailable(let relativePath):
                if statusLines[relativePath] == nil {
                    statusLines[relativePath] = ProtectedFoldersCopy.statusLine(for: problem)
                }
            case .unreadable, .rootUnreachable:
                break
            }
        }
        self.rows = rules.protectedFolders.map { absolute in
            let relative = absolute.hasPrefix(prefix) ? String(absolute.dropFirst(prefix.count)) : absolute
            return Row(relativePath: relative, statusLine: statusLines[relative])
        }
        self.isUnreadable = rules.problems.contains(.unreadable)
        self.isRootUnreachable = rules.problems.contains(.rootUnreachable)
        self.status = status
    }

    /// A scan, a commit or a restore is running: the card is disabled.
    var isBusy: Bool {
        switch status {
        case .scanning, .committing, .reverting: return true
        default: return false
        }
    }

    var showsRows: Bool { !isUnreadable && !isRootUnreachable }

    /// An unreadable list gets "Start a New List" instead of rows, and no Add Folder: a new
    /// folder is never written over a list that could not be read.
    var showsStartNewList: Bool { isUnreadable }

    var showsAddFolder: Bool { !isUnreadable && !isRootUnreachable }

    var canAdd: Bool { showsAddFolder && !isBusy }

    /// Removing, like starting a new list, is for the idle screen only (D-PRF-26).
    var canRemove: Bool { showsRows && status == .idle }

    var canStartNewList: Bool { showsStartNewList && status == .idle }
}

/// The Protected Folders card on the idle Deduplicate screen, below the folder selection.
struct ProtectedFoldersCard: View {
    @ObservedObject var appState: AppState
    @ObservedObject var sessionStore: DeduplicateSessionStore
    @State private var confirmingStartNewList = false

    private var model: ProtectedFoldersCardModel {
        ProtectedFoldersCardModel(
            rules: appState.deduplicateFolderRules,
            rootPath: appState.deduplicateFolderRulesRootPath,
            status: sessionStore.status
        )
    }

    var body: some View {
        let model = model
        MeridianSurfaceCard(style: .inner) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: ProtectedFoldersCopy.title)
                        .font(.headline)
                    Text(verbatim: ProtectedFoldersCopy.subtitle)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                }

                if model.showsRows {
                    ForEach(model.rows) { row in
                        folderRow(row, canRemove: model.canRemove)
                    }
                }

                if model.isRootUnreachable {
                    Text(verbatim: ProtectedFoldersCopy.rootUnreachable)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.ColorSystem.statusWarning)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    if model.showsAddFolder {
                        Button(ProtectedFoldersCopy.addFolder) {
                            appState.chooseProtectedFolder()
                        }
                        .disabled(!model.canAdd)
                        .accessibilityLabel(ProtectedFoldersCopy.addFolder)
                        .accessibilityIdentifier(AccessibilityIdentifiers.dedupeAddProtectedFolderButton)
                    }
                    if model.showsStartNewList {
                        Button(ProtectedFoldersCopy.startNewList) {
                            confirmingStartNewList = true
                        }
                        .disabled(!model.canStartNewList)
                        .accessibilityLabel(ProtectedFoldersCopy.startNewList)
                        .accessibilityIdentifier(AccessibilityIdentifiers.dedupeStartNewProtectedListButton)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityIdentifiers.dedupeProtectedFoldersCard)
        .confirmationDialog(
            ProtectedFoldersCopy.startNewListTitle,
            isPresented: $confirmingStartNewList,
            titleVisibility: .visible
        ) {
            Button(ProtectedFoldersCopy.startNewList, role: .destructive) {
                appState.resetProtectedFolders()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(verbatim: ProtectedFoldersCopy.startNewListMessage)
        }
    }

    private func folderRow(_ row: ProtectedFoldersCardModel.Row, canRemove: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "lock.fill")
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.relativePath)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let statusLine = row.statusLine {
                    Text(verbatim: statusLine)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.ColorSystem.statusWarning)
                }
            }
            Spacer(minLength: 8)
            Button(ProtectedFoldersCopy.remove) {
                appState.removeProtectedFolder(relativePath: row.relativePath)
            }
            .disabled(!canRemove)
            .accessibilityLabel(ProtectedFoldersCopy.removeLabel(relativePath: row.relativePath))
            .accessibilityIdentifier(AccessibilityIdentifiers.dedupeRemoveProtectedFolderButton)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityIdentifiers.dedupeProtectedFolderRow)
    }
}
