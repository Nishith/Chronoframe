#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import SwiftUI

struct SidebarView: View {
    @ObservedObject var appState: AppState
    @ObservedObject private var setupStore: SetupStore
    @ObservedObject private var historyStore: HistoryStore
    @ObservedObject private var runSessionStore: RunSessionStore
    @ObservedObject private var deduplicateSessionStore: DeduplicateSessionStore
    @ObservedObject private var watchedSourcesStore: WatchedSourcesStore
    @ObservedObject private var nasWorkspaceStore: NASWorkspaceStore
    @ObservedObject private var verifyStore: GuardianVerifyStore
    @AppStorage("lastSeenHistoryCount") private var lastSeenHistoryCount: Int = 0
    @AppStorage("lastSeenDeduplicateAttentionToken") private var lastSeenDeduplicateAttentionToken: String = ""
    @AppStorage("lastSeenWatchedSourcesToken") private var lastSeenWatchedSourcesToken: String = ""

    init(appState: AppState) {
        self.appState = appState
        self._setupStore = ObservedObject(wrappedValue: appState.setupStore)
        self._historyStore = ObservedObject(wrappedValue: appState.historyStore)
        self._runSessionStore = ObservedObject(wrappedValue: appState.runSessionStore)
        self._deduplicateSessionStore = ObservedObject(wrappedValue: appState.deduplicateSessionStore)
        self._watchedSourcesStore = ObservedObject(wrappedValue: appState.watchedSourcesStore)
        self._nasWorkspaceStore = ObservedObject(wrappedValue: appState.nasWorkspaceStore)
        self._verifyStore = ObservedObject(wrappedValue: appState.verifyStore)
    }

    /// The sidebar shows progress for Verify only while a check runs.
    static func showsVerifyProgress(phase: GuardianVerifyStore.Phase) -> Bool {
        phase == .checking
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(visibleSections) { section in
                VStack(alignment: .leading, spacing: 4) {
                    Text(LocalizedStringKey(section.title), bundle: .module)
                        .scaledFont(.label, weight: .semibold)
                        .tracking(0.8)
                        .textCase(.uppercase)
                        .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 2)

                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(destinations(in: section)) { destination in
                            destinationButton(destination)
                        }
                    }
                }
            }

            Spacer()

            LibraryAtAGlanceFooter(
                destinationRoot: historyStore.destinationRoot,
                runCount: Self.runCount(in: historyStore.entries),
                totalArchived: historyStore.transferredSources.reduce(0) { $0 + $1.totalCopiedCount }
            )
        }
        .padding(.horizontal, 8)
        .padding(.top, DesignTokens.Sidebar.titlebarClearance)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("Chronoframe")
        .onChange(of: appState.organizeSubSelection) { _, sub in
            if appState.selection == .organize && sub == .history {
                lastSeenHistoryCount = historyStore.entries.count
            }
            if appState.selection == .organize && sub == .sources {
                markCurrentWatchedSourcesSeen()
            }
        }
        .onChange(of: appState.selection) { _, selection in
            if selection == .organize && appState.organizeSubSelection == .history {
                lastSeenHistoryCount = historyStore.entries.count
            }
            if selection == .organize && appState.organizeSubSelection == .sources {
                markCurrentWatchedSourcesSeen()
            }
            if selection == .deduplicate {
                markCurrentDeduplicateStatusSeen()
            }
        }
        .onChange(of: deduplicateSessionStore.status) { refreshDeduplicateAttentionMarker() }
        .onAppear {
            refreshDeduplicateAttentionMarker()
        }
    }

    private var visibleSections: [SidebarSection] {
        let active = Set(SidebarDestination.primaryNavigationCases.map { $0.section })
        return SidebarSection.allCases.filter { active.contains($0) }
    }

    private func destinations(in section: SidebarSection) -> [SidebarDestination] {
        SidebarDestination.primaryNavigationCases.filter { $0.section == section }
    }

    @ViewBuilder
    private func destinationButton(_ destination: SidebarDestination) -> some View {
        let isSelected = appState.selection == destination
        Button {
            appState.selection = destination
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: destination.systemImage)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isSelected ? DesignTokens.ColorSystem.accentAction : iconTint(for: destination))
                    .frame(width: 20, height: 22)
                    .overlay(alignment: .bottomTrailing) {
                        if isSelected {
                            Circle()
                                .fill(DesignTokens.ColorSystem.accentWaypoint)
                                .frame(width: 5, height: 5)
                                .offset(x: 3, y: 1)
                        }
                    }

                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey(destination.title), bundle: .module)
                        .scaledFont(.body, weight: .semibold)
                        .foregroundStyle(isSelected ? DesignTokens.ColorSystem.accentAction : DesignTokens.ColorSystem.inkPrimary)
                        .lineLimit(1)

                    Text(LocalizedStringKey(destination.subtitle), bundle: .module)
                        .scaledFont(.label)
                        .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                if showsProgress(for: destination) {
                    // Hidden, or the button turns into the spinner for
                    // accessibility and leaves the sidebar while it works.
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                } else if showsStatusDot(for: destination) {
                    Circle()
                        .fill(statusDotTint(for: destination))
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                Capsule(style: .continuous)
                    .fill(isSelected ? DesignTokens.ColorSystem.accentAction.opacity(0.10) : Color.clear)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(isSelected ? DesignTokens.ColorSystem.accentAction.opacity(0.18) : Color.clear, lineWidth: 0.5)
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(AccessibilityLabels.sidebarDestination(destination, isWorking: showsProgress(for: destination)))
        .accessibilityIdentifier(AccessibilityIdentifiers.sidebarDestination(destination.rawValue))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .tag(destination)
    }

    private func iconTint(for destination: SidebarDestination) -> SwiftUI.Color {
        switch destination {
        case .organize:
            if runSessionStore.isRunning {
                return DesignTokens.ColorSystem.accentAction
            }
            if runSessionStore.status == .failed {
                return DesignTokens.ColorSystem.statusDanger
            }
            if appState.canStartRun {
                return DesignTokens.ColorSystem.statusSuccess
            }
            return DesignTokens.ColorSystem.inkSecondary
        case .photos:
            return DesignTokens.ColorSystem.inkSecondary
        case .deduplicate:
            if deduplicateSessionStore.isWorking {
                return DesignTokens.ColorSystem.accentAction
            }
            return DesignTokens.ColorSystem.inkSecondary
        case .verify:
            return DesignTokens.ColorSystem.inkSecondary
        case .guardian:
            return DesignTokens.ColorSystem.inkSecondary
        case .profiles:
            return DesignTokens.ColorSystem.inkSecondary
        case .nasLibrary:
            return DesignTokens.ColorSystem.inkSecondary
        }
    }

    private func showsProgress(for destination: SidebarDestination) -> Bool {
        switch destination {
        case .organize: return runSessionStore.isRunning
        case .photos: return false
        case .deduplicate: return deduplicateSessionStore.isWorking
        case .verify: return Self.showsVerifyProgress(phase: verifyStore.phase)
        case .guardian: return false
        case .profiles: return false
        case .nasLibrary:
            switch nasWorkspaceStore.state {
            case .assessing, .stopping: return true
            default: return false
            }
        }
    }

    private func showsStatusDot(for destination: SidebarDestination) -> Bool {
        switch destination {
        case .organize:
            return runSessionStore.status == .failed
                || runSessionStore.status == .dryRunFinished
                || historyStore.entries.count > lastSeenHistoryCount
                || Self.shouldShowWatchedSourcesDot(
                    token: watchedSourcesStore.attentionToken,
                    lastSeenToken: lastSeenWatchedSourcesToken
                )
                || appState.canStartRun
        case .photos:
            return false
        case .deduplicate:
            return Self.shouldShowDeduplicateStatusDot(
                status: deduplicateSessionStore.status,
                lastSeenToken: lastSeenDeduplicateAttentionToken
            )
        case .verify:
            return false
        case .guardian:
            return false
        case .profiles:
            return setupStore.usingProfile
        case .nasLibrary:
            return false
        }
    }

    private func statusDotTint(for destination: SidebarDestination) -> SwiftUI.Color {
        switch destination {
        case .photos:
            return DesignTokens.ColorSystem.inkSecondary
        case .organize:
            if runSessionStore.status == .failed {
                return DesignTokens.ColorSystem.statusDanger
            }
            if runSessionStore.status == .dryRunFinished {
                return DesignTokens.ColorSystem.accentAction
            }
            if historyStore.entries.count > lastSeenHistoryCount {
                return DesignTokens.ColorSystem.statusActive
            }
            if Self.shouldShowWatchedSourcesDot(
                token: watchedSourcesStore.attentionToken,
                lastSeenToken: lastSeenWatchedSourcesToken
            ) {
                return DesignTokens.ColorSystem.statusActive
            }
            return DesignTokens.ColorSystem.statusSuccess
        case .deduplicate:
            switch deduplicateSessionStore.status {
            case .failed:
                return DesignTokens.ColorSystem.statusDanger
            case .completed, .reverted:
                return DesignTokens.ColorSystem.statusSuccess
            case .readyToReview:
                return DesignTokens.ColorSystem.accentAction
            default:
                return DesignTokens.ColorSystem.inkSecondary
            }
        case .verify:
            return DesignTokens.ColorSystem.inkSecondary
        case .guardian:
            return DesignTokens.ColorSystem.inkSecondary
        case .profiles:
            return DesignTokens.ColorSystem.accentWaypoint
        case .nasLibrary:
            return DesignTokens.ColorSystem.inkSecondary
        }
    }

    private func markCurrentDeduplicateStatusSeen() {
        if let token = Self.deduplicateAttentionToken(for: deduplicateSessionStore.status) {
            lastSeenDeduplicateAttentionToken = token
        }
    }

    private func markCurrentWatchedSourcesSeen() {
        lastSeenWatchedSourcesToken = watchedSourcesStore.attentionToken
    }

    private func refreshDeduplicateAttentionMarker() {
        lastSeenDeduplicateAttentionToken = Self.nextDeduplicateLastSeenToken(
            status: deduplicateSessionStore.status,
            isSelected: appState.selection == .deduplicate,
            currentToken: lastSeenDeduplicateAttentionToken
        )
    }
}

/// Pinned footer below the destination list. Shows the active destination
/// root and at-a-glance counters so the sidebar carries identity even when
/// the workspace is empty. Hidden when there is no destination configured
/// yet — the rest of the UI guides setup in that case.
private struct LibraryAtAGlanceFooter: View {
    let destinationRoot: String
    let runCount: Int
    let totalArchived: Int

    var body: some View {
        if destinationRoot.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("Library at a glance", bundle: .module)
                    .scaledFont(.label, weight: .semibold)
                    .tracking(0.8)
                    .textCase(.uppercase)
                    .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)

                HStack(spacing: 8) {
                    Image(systemName: "externaldrive")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.ColorSystem.accentWaypoint)
                    Text(URL(fileURLWithPath: destinationRoot).lastPathComponent)
                        .scaledFont(.label, weight: .medium)
                        .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                HStack(spacing: 12) {
                    metric(value: "\(totalArchived.formatted(.number))", label: "archived")
                    metric(value: "\(runCount.formatted(.number))", label: SidebarView.runsLabel(runCount))
                }
                // `metric` localizes its label via the module bundle below.
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(DesignTokens.ColorSystem.utilityBand)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(DesignTokens.ColorSystem.hairline, lineWidth: 0.5)
            )
            .padding(.horizontal, 6)
        }
    }

    private func metric(value: String, label: String) -> some View {
        HStack(spacing: 4) {
            Text(value)
                .scaledFont(.label, weight: .semibold)
                .monospacedDigit()
                .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
            Text(LocalizedStringKey(label), bundle: .module)
                .scaledFont(.label)
                .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
        }
    }
}

extension SidebarView {
    /// Watched-sources attention: the token is a join of per-source
    /// persisted change generations, so a count that returns to a
    /// previously-seen value (1 → 0 → 1) still differs from the stored
    /// last-seen token. An empty token means nothing is pending.
    static func shouldShowWatchedSourcesDot(token: String, lastSeenToken: String) -> Bool {
        !token.isEmpty && token != lastSeenToken
    }

    /// A run is one copy, cleanup or layout change, so only its receipt counts.
    /// Reports, logs and the database are not runs.
    static func runCount(in entries: [RunHistoryEntry]) -> Int {
        entries.filter {
            $0.kind == .auditReceipt || $0.kind == .dedupeAuditReceipt || $0.kind == .reorganizeAuditReceipt
        }.count
    }

    /// The catalog key under a run count.
    static func runsLabel(_ count: Int) -> String {
        count == 1 ? "run" : "runs"
    }

    static func shouldShowDeduplicateStatusDot(
        status: DeduplicateSessionStore.Status,
        lastSeenToken: String
    ) -> Bool {
        guard let token = deduplicateAttentionToken(for: status) else {
            return false
        }
        return token != lastSeenToken
    }

    static func deduplicateAttentionToken(for status: DeduplicateSessionStore.Status) -> String? {
        switch status {
        case .readyToReview:
            return "readyToReview"
        case .completed:
            return "completed"
        case .reverted:
            return "reverted"
        case .failed:
            return "failed"
        case .idle, .scanning, .committing, .reverting:
            return nil
        }
    }

    static func nextDeduplicateLastSeenToken(
        status: DeduplicateSessionStore.Status,
        isSelected: Bool,
        currentToken: String
    ) -> String {
        guard let token = deduplicateAttentionToken(for: status) else {
            return ""
        }
        return isSelected ? token : currentToken
    }
}
