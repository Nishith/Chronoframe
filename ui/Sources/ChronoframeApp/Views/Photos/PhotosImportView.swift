#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import AppKit
import SwiftUI

/// The Photos destination: authorize, browse albums, select photos and videos,
/// and Review & Import copies of the originals into the active organize
/// destination through the normal preview → consent → verified-transfer flow.
struct PhotosImportView: View {
    @ObservedObject var appState: AppState
    @ObservedObject private var store: PhotosImportStore
    @ObservedObject private var setupStore: SetupStore
    @StateObject private var thumbnailLoader = PhotosThumbnailLoader()
    @State private var isConfirmingSupersede = false
    private let onResume: () -> Void
    private let currentDestination: () -> PhotosImportStore.DestinationCapture?

    private let cellSize = CGSize(width: 118, height: 118)

    /// The window title this destination publishes.
    ///
    /// Every detail destination must publish one. On macOS the unified toolbar
    /// is what insets a `NavigationSplitView`'s detail column below the window
    /// titlebar — the sidebar deliberately runs full height behind that chrome,
    /// which is why it pays `DesignTokens.Sidebar.titlebarClearance` by hand. A
    /// destination that supplies neither a navigation title nor a toolbar item
    /// leaves the toolbar with nothing to draw, so the detail column starts at
    /// the very top of the window and the window title — inherited from the
    /// sidebar, so it reads "Chronoframe" — paints straight over this view's
    /// header. `script/check_detail_views_set_navigation_title.sh` guards it.
    static let navigationTitle = SidebarDestination.photos.title

    init(
        appState: AppState,
        onResume: @escaping () -> Void = {},
        currentDestination: @escaping () -> PhotosImportStore.DestinationCapture? = { nil }
    ) {
        self.appState = appState
        self.onResume = onResume
        self.currentDestination = currentDestination
        self._store = ObservedObject(wrappedValue: appState.photosImportStore)
        self._setupStore = ObservedObject(wrappedValue: appState.setupStore)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            content
        }
        // The explicit zero minimums are load-bearing, not decoration. This is
        // the one detail destination whose states (the header, the
        // authorization gate) are plain stacks rather than scrolling content,
        // and its wrapping text makes its height demand explode when it is
        // measured against a very narrow width — 3882pt when proposed 1pt of
        // width, against a window some 800pt tall. Without these minimums,
        // selecting Photos lays the whole split view out at roughly that
        // height and centres the overflow, throwing the sidebar and this
        // header up above the titlebar; the navigation title below does not
        // prevent that on its own. Verified by hand in the running app, and
        // guarded by `testPhotosWorkspaceKeepsSidebarAndHeaderBelowTheTitlebar`.
        // The demand only misbehaves inside the split view: an `NSHostingView`
        // of this view alone measures identically either way, which is why the
        // guard is a UI test rather than a SwiftPM one.
        .frame(
            minWidth: 0,
            maxWidth: .infinity,
            minHeight: 0,
            maxHeight: .infinity,
            alignment: .topLeading
        )
        .navigationTitle(Text(LocalizedStringKey(Self.navigationTitle), bundle: .module))
        .onAppear {
            appState.preparePhotosWorkspace()
            store.refreshResumableImport(destination: currentDestination())
        }
        .onDisappear { thumbnailLoader.purgeCache() }
    }

    /// The caption under the header follows the "Include edited versions" toggle.
    static func headerCaption(for store: PhotosImportStore) -> String {
        PhotosImportEditsCaption.text(includeEditedVersions: store.includeEditedVersions)
    }

    private var includeEditedVersionsBinding: Binding<Bool> {
        Binding(
            get: { store.includeEditedVersions },
            set: { store.includeEditedVersions = $0 }
        )
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: DesignTokens.Layout.inlineSpacing) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Import from Photos", bundle: .module)
                    .scaledFont(.cardTitle)
                    .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                Text("Copy photos and videos from your Photos library into your organized library. Your Photos library is never changed.", bundle: .module)
                    .scaledFont(.label)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(Self.headerCaption(for: store))
                    .scaledFont(.label)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle(isOn: includeEditedVersionsBinding) {
                    Text("Include edited versions", bundle: .module)
                }
                .toggleStyle(.checkbox)
                .scaledFont(.label)
                .disabled(store.isPreparingImport || store.resumable != nil)
                .padding(.top, 2)
            }
            Spacer()
        }
        .padding(.horizontal, DesignTokens.Layout.contentPadding)
        .padding(.vertical, DesignTokens.Layout.compactPadding)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if store.authorization.allowsReading {
            browser
        } else {
            authorizationGate
        }
    }

    // MARK: - Authorization gate

    private var authorizationGate: some View {
        VStack(spacing: DesignTokens.Layout.inlineSpacing) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                .accessibilityHidden(true)
            Text(gateMessageKey, bundle: .module)
                .scaledFont(.body)
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
                .fixedSize(horizontal: false, vertical: true)

            if store.authorization.canPromptForAccess {
                Button {
                    Task { await appState.requestPhotosAccess() }
                } label: {
                    Text("Allow Access…", bundle: .module)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier(AccessibilityIdentifiers.photosRequestAccessButton)
                .accessibilityLabel(Text("Allow Chronoframe to read your Photos library", bundle: .module))
            } else {
                Button {
                    openPhotosPrivacySettings()
                } label: {
                    Text("Open System Settings", bundle: .module)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier(AccessibilityIdentifiers.photosOpenSettingsButton)
                .accessibilityLabel(Text("Open Photos privacy settings in System Settings", bundle: .module))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(DesignTokens.Layout.contentPadding)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(PhotosImportAccessibilityText.authorizationGateLabel(store.authorization))
    }

    private var gateMessageKey: LocalizedStringKey {
        switch store.authorization {
        case .notDetermined:
            return "Chronoframe needs permission to read your Photos library so it can import copies. It only ever reads — it never changes your Photos library."
        case .denied:
            return "Photos access is turned off. Turn it on for Chronoframe in System Settings › Privacy & Security › Photos to import."
        case .restricted:
            return "Photos access is restricted on this Mac and can't be changed here."
        case .authorized, .limited:
            return ""
        }
    }

    // MARK: - Browser

    private var browser: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let resumable = store.resumable, store.preparation == nil {
                PhotosResumeCard(
                    resumable: resumable,
                    onResume: onResume,
                    onDiscard: { store.discardResumableImport() }
                )
                .padding(.horizontal, DesignTokens.Layout.contentPadding)
                .padding(.vertical, DesignTokens.Layout.inlineSpacing)
            }
            albumBar
            Divider()
            if store.assets.isEmpty {
                emptyAlbum
            } else {
                assetGrid
            }
            Divider()
            footer
        }
    }

    private var albumBar: some View {
        HStack(spacing: DesignTokens.Layout.inlineSpacing) {
            if store.authorization == .limited {
                Label {
                    Text("Showing your selected photos", bundle: .module)
                } icon: {
                    Image(systemName: "checkmark.circle")
                }
                .scaledFont(.label)
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
            }
            Picker(selection: albumSelectionBinding) {
                ForEach(store.albums) { album in
                    Text(album.title).tag(album.id)
                }
            } label: {
                Text("Album", bundle: .module)
            }
            .labelsHidden()
            .frame(maxWidth: 280)
            .accessibilityIdentifier(AccessibilityIdentifiers.photosAlbumPicker)
            .accessibilityLabel(Text("Choose an album", bundle: .module))

            Spacer()

            if store.selectedCount > 0 {
                Button {
                    store.clearSelection()
                } label: {
                    Text("Clear Selection", bundle: .module)
                }
                .buttonStyle(.link)
                .accessibilityLabel(Text("Clear the current selection", bundle: .module))
            }
        }
        .padding(.horizontal, DesignTokens.Layout.contentPadding)
        .padding(.vertical, DesignTokens.Layout.inlineSpacing)
    }

    private var albumSelectionBinding: Binding<String> {
        Binding(
            get: { store.selectedAlbumID ?? "" },
            set: { store.selectAlbum(id: $0) }
        )
    }

    private var emptyAlbum: some View {
        VStack(spacing: DesignTokens.Layout.inlineSpacing) {
            Image(systemName: "photo.stack")
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                .accessibilityHidden(true)
            Text("This album has no photos or videos to import.", bundle: .module)
                .scaledFont(.body)
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(DesignTokens.Layout.contentPadding)
    }

    private var assetGrid: some View {
        ScrollView {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: cellSize.width, maximum: cellSize.width), spacing: 8)],
                spacing: 8
            ) {
                ForEach(store.assets) { asset in
                    assetButton(asset)
                }
            }
            .padding(DesignTokens.Layout.contentPadding)
        }
    }

    private func assetButton(_ asset: PhotosAssetSummary) -> some View {
        let selected = store.isSelected(asset.id)
        return Button {
            store.toggleSelection(asset.id)
        } label: {
            PhotosAssetCell(asset: asset, isSelected: selected, size: cellSize, loader: thumbnailLoader)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(AccessibilityIdentifiers.photosAssetCell(asset.id))
        .accessibilityLabel(PhotosImportAccessibilityText.assetLabel(asset, isSelected: selected))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .onAppear {
            if asset.id == store.assets.last?.id {
                store.loadMoreAssets()
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(alignment: .center, spacing: DesignTokens.Layout.inlineSpacing) {
            VStack(alignment: .leading, spacing: 2) {
                if let status = store.statusMessage {
                    Text(status)
                        .scaledFont(.label)
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if destinationPath.isEmpty {
                    Text("Set an organize destination in Organize › Choose Folders first — imports go there.", bundle: .module)
                        .scaledFont(.label)
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                } else {
                    Text(selectionSummaryKey, bundle: .module)
                        .scaledFont(.label)
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                }
                if let previewLine = editedPreviewLine {
                    Text(verbatim: previewLine)
                        .scaledFont(.label)
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                }
                ForEach(editedSummaryLines, id: \.self) { line in
                    Text(verbatim: line)
                        .scaledFont(.label)
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer()

            if let progress = store.preparation {
                PhotosPreparationPanel(progress: progress, onStop: { store.cancelPreparation() })
            }

            Button {
                if store.resumable != nil {
                    isConfirmingSupersede = true
                } else {
                    Task { await appState.reviewAndImportSelectedPhotos() }
                }
            } label: {
                Text(importButtonTitleKey, bundle: .module)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!store.canImport || destinationPath.isEmpty)
            .accessibilityIdentifier(AccessibilityIdentifiers.photosImportButton)
            .accessibilityLabel(Text(PhotosImportAccessibilityText.importButtonLabel(selectedCount: store.selectedCount)))
        }
        .padding(.horizontal, DesignTokens.Layout.contentPadding)
        .padding(.vertical, DesignTokens.Layout.compactPadding)
        .background(DesignTokens.ColorSystem.utilityBand)
        .confirmationDialog(
            Text("Start a new import?", bundle: .module),
            isPresented: $isConfirmingSupersede,
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                Task { await appState.reviewAndImportSelectedPhotos() }
            } label: {
                Text("Start New Import", bundle: .module)
            }
            Button(role: .cancel) {
            } label: {
                Text("Keep Interrupted Import", bundle: .module)
            }
        } message: {
            Text(verbatim: PhotosPreparationText.supersedeMessage(readyCount: store.resumable?.readyCount ?? 0))
        }
    }

    private var importButtonTitleKey: LocalizedStringKey {
        store.selectedCount > 0 ? "Review & Import (\(store.selectedCount))" : "Review & Import"
    }

    private var selectionSummaryKey: LocalizedStringKey {
        switch store.selectedCount {
        case 0: return "Select photos or videos to import."
        case 1: return "1 item selected."
        default: return "\(store.selectedCount) items selected."
        }
    }

    /// Before the transfer, while the prepared import is waiting for review.
    private var editedPreviewLine: String? {
        guard appState.hasActivePhotosImport else { return nil }
        return PhotosImportEditsSummaryText.previewLine(for: store.editedVersionCounts)
    }

    /// Counts of the prepared import, only while it is still pending; the Run
    /// view shows the finished summary.
    private var editedSummaryLines: [String] {
        Self.editedSummaryLines(counts: store.editedVersionCounts, hasActiveImport: appState.hasActivePhotosImport)
    }

    static func editedSummaryLines(counts: PhotosImportEditedVersionCounts?, hasActiveImport: Bool) -> [String] {
        hasActiveImport ? PhotosImportEditsSummaryText.lines(for: counts) : []
    }

    private var destinationPath: String {
        setupStore.destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func openPhotosPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
            NSWorkspace.shared.open(url)
        }
    }
}
