#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import AppKit
import ImageIO
import SwiftUI

/// Right pane: large preview of the focused photo plus the cluster member
/// strip. Each strip thumbnail shows a Keep/Delete badge and exposes
/// keyboard-friendly toggles. The "Accept suggestion" button applies the
/// scanner's suggested keeper for the current cluster.
struct ClusterDetailPane: View {
    let cluster: DuplicateCluster?
    @Binding var focusedMemberPath: String?
    @ObservedObject var sessionStore: DeduplicateSessionStore
    @ObservedObject var thumbnailLoader: DedupeThumbnailLoader
    @Binding var showingComparisonOverlay: Bool
    var onAcceptAndAdvance: (() -> Void)? = nil
    var onPreview: ((String) -> Void)? = nil
    /// The folder being cleaned up; "Protect This Folder" is offered only below it.
    var rootPath: String = ""
    /// Protects a folder from the review (`AppState.addProtectedFolder`). Nil hides the shortcut.
    var onProtectFolder: ((URL) -> Void)? = nil
    @State private var thumbnailStripHeight = DeduplicateDetailPreviewLayout.defaultThumbnailStripHeight
    /// Measured: it has one or two rows, and a protected file adds another.
    @State private var decisionBarHeight: CGFloat = 0
    @State private var dragStartThumbnailStripHeight: CGFloat?
    @State private var showingReasonDetail = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        Group {
            if let cluster {
                VStack(spacing: 0) {
                    detailContent(for: cluster)
                }
                .background {
                    // Two separate buttons: stacking two
                    // `.keyboardShortcut` modifiers on one button silently
                    // drops one (see RapidTriageView).
                    Group {
                        Button { navigateMember(by: -1, in: cluster) } label: { EmptyView() }
                            .keyboardShortcut(.leftArrow, modifiers: [])
                        Button { navigateMember(by: 1, in: cluster) } label: { EmptyView() }
                            .keyboardShortcut(.rightArrow, modifiers: [])
                        Button { setFocusedDecision(.keep, in: cluster) } label: { EmptyView() }
                            .keyboardShortcut("k", modifiers: [])
                        Button { setFocusedDecision(.delete, in: cluster) } label: { EmptyView() }
                            .keyboardShortcut("d", modifiers: [])
                        Button { setFocusedDecision(.delete, in: cluster) } label: { EmptyView() }
                            .keyboardShortcut(.delete, modifiers: [])
                        Button {
                            if let path = focusedMemberPath { onPreview?(path) }
                        } label: { EmptyView() }
                            .keyboardShortcut(.space, modifiers: [])
                    }
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "rectangle.on.rectangle.angled")
                        .font(.system(size: 48))
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                        .accessibilityHidden(true)
                    Text("Select a group on the left")
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("No duplicate group selected")
            }
        }
        .layoutProbe(.deduplicateDetail)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityIdentifiers.dedupeReviewDetail)
    }

    @ViewBuilder
    private func detailContent(for cluster: DuplicateCluster) -> some View {
        let focused = focusedMember(in: cluster)
        // Asked of the store once per render of this group, then read by every member view below.
        let review = DeduplicateProtectedReview(cluster: cluster, store: sessionStore)

        GeometryReader { geometry in
            let sharedHeight = DeduplicateDetailPreviewLayout.heightSharedWithPreview(
                paneHeight: geometry.size.height,
                decisionBarHeight: focused == nil ? 0 : decisionBarHeight
            )
            let stripHeight = DeduplicateDetailPreviewLayout.clampedThumbnailStripHeight(
                thumbnailStripHeight,
                availableHeight: sharedHeight
            )
            // Decided from the whole pane's size. The room left for the preview depends on the
            // decision bar, whose own height depends on this choice.
            let isWideLayout = DeduplicateDetailPreviewLayout.showsSideBySide(paneSize: geometry.size)
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    if isWideLayout {
                        warningBanner(for: cluster)
                        detailContentWide(focused: focused, cluster: cluster, review: review)
                    } else {
                        // Compact: the banner rides inside the same scroll view as
                        // the preview/metadata stack (below) rather than sitting
                        // above it as a fixed-height sibling. A fixed sibling
                        // would eat into the ~100pt preview region on its own,
                        // and could squeeze the scroll view holding Keep/Delete
                        // down to nothing for a cluster with several warnings.
                        detailContentCompact(focused: focused, cluster: cluster, review: review)
                    }
                }
                // The preview takes what the bars below leave; they keep their own height.
                .frame(minHeight: 0, maxHeight: .infinity)
                // Never draw over the group list above or the bars below.
                .clipped()

                if let focused {
                    // Stacked, the file's details are below the preview and often off screen,
                    // so the bar names the file Keep and Delete act on.
                    decisionBar(for: focused, cluster: cluster, review: review, namesFile: !isWideLayout)
                        .layoutPriority(1)
                        .onGeometryChange(for: CGFloat.self, of: \.size.height) { decisionBarHeight = $0 }
                }

                PreviewResizeHandle(
                    dragChanged: { translation in
                        resizeThumbnailStrip(by: translation, availableHeight: sharedHeight)
                    },
                    dragEnded: { translation in
                        finishResizingThumbnailStrip(by: translation, availableHeight: sharedHeight)
                    },
                    adjust: { delta in
                        thumbnailStripHeight = DeduplicateDetailPreviewLayout.clampedThumbnailStripHeight(
                            stripHeight + delta,
                            availableHeight: sharedHeight
                        )
                    }
                )

                memberStripArea(cluster: cluster, height: stripHeight, review: review)
            }
            .background(DesignTokens.ColorSystem.imageStage)
        }
    }

    private func memberStripArea(cluster: DuplicateCluster, height: CGFloat, review: DeduplicateProtectedReview) -> some View {
        let thumbnailSize = DeduplicateDetailPreviewLayout.thumbnailSize(forStripHeight: height)
        // Accept & Next sits beside the thumbnails, which scroll. Stacked under them it
        // needed more height than the strip has and its bottom was cut off.
        return HStack(spacing: DesignTokens.Spacing.md) {
            memberThumbnailStrip(cluster: cluster, thumbnailSize: thumbnailSize, review: review)
                .frame(minWidth: 0, maxWidth: .infinity)
            acceptSuggestionButton(for: cluster)
                .layoutPriority(1)
        }
        .padding(.vertical, DesignTokens.Spacing.sm)
        .padding(.trailing, DesignTokens.Spacing.md)
        .frame(height: height)
        .background(.ultraThinMaterial)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityIdentifiers.dedupeMemberStrip)
    }

    private func memberThumbnailStrip(cluster: DuplicateCluster, thumbnailSize: CGFloat, review: DeduplicateProtectedReview) -> some View {
        ScrollView(.horizontal, showsIndicators: true) {
            HStack(spacing: 8) {
                ForEach(cluster.members) { member in
                    memberThumb(member: member, cluster: cluster, thumbnailSize: thumbnailSize, review: review)
                }
            }
            .padding(.horizontal, DesignTokens.Spacing.md)
        }
    }

    private func acceptSuggestionButton(for cluster: DuplicateCluster) -> some View {
        Button("Accept & Next") {
            sessionStore.approveCluster(cluster.id)
            onAcceptAndAdvance?()
        }
        .fixedSize()
        .keyboardShortcut(.return, modifiers: [])
        .accessibilityIdentifier(AccessibilityIdentifiers.dedupeAcceptClusterSuggestionButton)
        .accessibilityLabel("Confirm and move to next group")
        .accessibilityHint("Confirms keep and delete choices for this group, then selects the next group")
        .layoutProbe(.deduplicateAcceptAndNext)
    }

    private func detailContentCompact(focused: PhotoCandidate?, cluster: DuplicateCluster, review: DeduplicateProtectedReview) -> some View {
        GeometryReader { region in
            scrollableWhenConstrained {
                VStack(spacing: 0) {
                    // The banner carries its own gutters, so it sits outside the
                    // padded stack to stay aligned with the wide layout.
                    warningBanner(for: cluster)
                    VStack(spacing: DesignTokens.Spacing.md) {
                        preview(for: focused, cluster: cluster, review: review)
                            .frame(maxWidth: .infinity)
                            .frame(height: DeduplicateDetailPreviewLayout.compactPreviewHeight(
                                forRegionHeight: region.size.height
                            ))
                        if let focused {
                            metadataPanel(for: focused, cluster: cluster, review: review)
                        }
                    }
                    .padding(DesignTokens.Spacing.md)
                }
            }
        }
    }

    private func detailContentWide(focused: PhotoCandidate?, cluster: DuplicateCluster, review: DeduplicateProtectedReview) -> some View {
        HStack(alignment: .top, spacing: DesignTokens.Spacing.lg) {
            previewArea(for: focused, cluster: cluster, review: review)
                .frame(minWidth: 160, maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)
            if let focused {
                scrollableWhenConstrained {
                    metadataPanel(for: focused, cluster: cluster, review: review)
                }
                .frame(width: 200)
            }
        }
        .padding(DesignTokens.Spacing.lg)
    }

    /// Hosts `content` in a vertical scroll view that only scrolls when the
    /// content is taller than the height it is given, so decision controls
    /// stay reachable in a short window instead of overflowing their region.
    private func scrollableWhenConstrained<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView(.vertical) {
            content()
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    /// Default-mode preview area. When the cluster has 2+ members and the
    /// available width can comfortably host two panes, render the suggested
    /// keeper on the left and the currently-focused other member on the
    /// right — the "Compare" sheet remains available for slider/difference/
    /// flicker modes. Falls back to a single large preview otherwise.
    @ViewBuilder
    private func previewArea(for focused: PhotoCandidate?, cluster: DuplicateCluster, review: DeduplicateProtectedReview) -> some View {
        let pair = cluster.comparisonMembers(focusedPath: focused?.path, isSuggestedKeeper: review.isSuggestedKeeper)
        if let pair {
            GeometryReader { geometry in
                if geometry.size.width >= 480 {
                    HStack(spacing: DesignTokens.Spacing.md) {
                        comparisonPane(member: pair.left, role: .keeper, cluster: cluster, review: review)
                        comparisonPane(member: pair.right, role: .other, cluster: cluster, review: review)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    preview(for: focused, cluster: cluster, review: review)
                }
            }
        } else {
            preview(for: focused, cluster: cluster, review: review)
        }
    }

    private enum ComparisonRole {
        case keeper
        case other

        var label: String {
            switch self {
            case .keeper: return "Keeper"
            case .other: return "Compare"
            }
        }

        var systemImage: String {
            switch self {
            case .keeper: return "star.fill"
            case .other: return "rectangle.on.rectangle"
            }
        }

        var tint: Color {
            switch self {
            case .keeper: return DesignTokens.ColorSystem.accentWaypoint
            case .other: return DesignTokens.ColorSystem.inkSecondary
            }
        }
    }

    private func comparisonPane(member: PhotoCandidate, role: ComparisonRole, cluster: DuplicateCluster, review: DeduplicateProtectedReview) -> some View {
        let isFocused = member.path == focusedMemberPath
        let decision = review.effectiveDecision(for: member, in: cluster, decisions: sessionStore.decisions)
        return Button {
            focusedMemberPath = member.path
        } label: {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(0.34))
                LargePreviewImage(path: member.path)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                comparisonPaneBadge(role: role, decision: decision)
                    .padding(10)
            }
        }
        .buttonStyle(.plain)
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isFocused ? DesignTokens.ColorSystem.accentWaypoint : Color.white.opacity(0.08),
                    lineWidth: isFocused ? 2 : 0.5
                )
        }
        .contextMenu {
            Button("Quick Look") { onPreview?(member.path) }
            Button("Reveal in Finder") {
                NSWorkspace.shared.selectFile(member.path, inFileViewerRootedAtPath: "")
            }
            Button("Copy Path") {
                PathClipboard.copy(member.path, to: SystemPathPasteboard.shared)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(AppLocalization.string(role.label)): \(AccessibilityPathFormatter.formatFilename(URL(fileURLWithPath: member.path).lastPathComponent))")
        .accessibilityHint(DeduplicateAccessibilityText.selectsForKeyboardActionsHint(member))
        .accessibilityAddTraits(isFocused ? .isSelected : [])
    }

    private func comparisonPaneBadge(role: ComparisonRole, decision: DedupeDecision) -> some View {
        HStack(spacing: 6) {
            Image(systemName: role.systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(role.tint)
            Text(LocalizedStringKey(role.label), bundle: .module)
                .scaledFont(.label, weight: .semibold)
                .foregroundStyle(.white)
            if differentiateWithoutColor {
                Image(systemName: decision == .keep ? "checkmark" : "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(decision == .keep ? DesignTokens.ColorSystem.statusSuccess : DesignTokens.ColorSystem.statusDanger)
            } else {
                Circle()
                    .fill(decision == .keep ? DesignTokens.ColorSystem.statusSuccess : DesignTokens.ColorSystem.statusDanger)
                    .frame(width: 6, height: 6)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(.black.opacity(0.46), in: Capsule())
    }

    private func preview(for member: PhotoCandidate?, cluster: DuplicateCluster, review: DeduplicateProtectedReview) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.black.opacity(0.34))
            if let member {
                LargePreviewImage(path: member.path)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
                    .overlay(alignment: .bottomLeading) {
                        photoStageLabel(for: member)
                            .accessibilityHidden(true)
                    }
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 56))
                    // Placeholder sits on the dark photo-preview fill, so it must
                    // stay light in both appearances (not the dark ink token).
                    .foregroundStyle(DesignTokens.ColorSystem.textOnImageStage)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityHidden(member == nil)
        .accessibilityLabel(DeduplicateAccessibilityText.selectedPreviewLabel(cluster))
        .accessibilityAddTraits(.isImage)
        .accessibilityValue(member.map { selectedMember in
            DeduplicateAccessibilityText.photoPreviewDetail(
                member: selectedMember,
                decision: review.effectiveDecision(for: selectedMember, in: cluster, decisions: sessionStore.decisions),
                isSuggestedKeeper: review.isSuggestedKeeper(selectedMember),
                confidence: cluster.annotation?.confidence,
                keeperReason: cluster.annotation?.keeperReason
            )
        } ?? "")
    }

    private func metadataPanel(for member: PhotoCandidate, cluster: DuplicateCluster, review: DeduplicateProtectedReview) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(DesignTokens.ColorSystem.imageStage)

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(DeduplicateInspectorText.title(forCaptureDate: member.captureDate))
                        .scaledFont(.subtitle, weight: .semibold)
                        .lineLimit(2)

                    HStack(alignment: .firstTextBaseline) {
                        Text("File")
                            .scaledFont(.label)
                        Spacer()
                        Text(DeduplicateInspectorText.fileName(forPath: member.path))
                            .scaledFont(.mono)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(member.path)
                    }

                    metaRow("Size", value: DeduplicateByteCount.string(member.size))
                    if let width = member.pixelWidth, let height = member.pixelHeight {
                        metaRow("Dimensions", value: "\(width) × \(height)")
                    }

                    Divider().padding(.vertical, 2)

                    if member.mediaKind == .video {
                        if let rate = member.videoEstimatedDataRate, rate > 0 {
                            metaRow("Data rate", value: Self.formattedDataRate(rate))
                        }
                    } else {
                        qualityRow("Quality", score: member.qualityScore)
                        sharpnessRow("Sharpness", score: member.sharpness)
                        if let face = member.faceScore {
                            faceRow("Face", detected: face > 0.5)
                        }
                        if member.isRaw {
                            Label("RAW", systemImage: "camera.aperture")
                                .scaledFont(.label)
                        }
                    }
                    if let pairedPath = member.pairedPath {
                        Label("Paired with \(URL(fileURLWithPath: pairedPath).lastPathComponent)", systemImage: "link")
                            .scaledFont(.label)
                            .lineLimit(2)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(DeduplicateAccessibilityText.detailsLabel(member))
                .accessibilityValue(metadataAccessibilityValue(for: member, cluster: cluster))
                .accessibilityAddTraits(.isImage)

                if let annotation = cluster.annotation {
                    Divider().padding(.vertical, 2)
                    reasoningSection(annotation: annotation, cluster: cluster)
                }
            }
            .padding(DesignTokens.Spacing.md)
            .foregroundStyle(DesignTokens.ColorSystem.textOnImageStage)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(DesignTokens.ColorSystem.imageStageHairline, lineWidth: 0.5)
        }
    }

    private func metaRow(_ label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(LocalizedStringKey(label), bundle: .module)
                .scaledFont(.label)
                .foregroundStyle(DesignTokens.ColorSystem.textOnImageStage)
            Spacer()
            Text(value)
                .scaledFont(.mono)
                .monospacedDigit()
                .foregroundStyle(DesignTokens.ColorSystem.textOnImageStage)
        }
    }

    private func qualityRow(_ label: String, score: Double) -> some View {
        let (filled, text) = Self.qualityLabel(score)
        return HStack(alignment: .firstTextBaseline) {
            Text(LocalizedStringKey(label), bundle: .module)
                .scaledFont(.label)
                .foregroundStyle(DesignTokens.ColorSystem.textOnImageStage)
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                HStack(spacing: 3) {
                    ForEach(0..<5, id: \.self) { i in
                        Circle()
                            .fill(i < filled ? DesignTokens.ColorSystem.accentAction : DesignTokens.ColorSystem.hairline)
                            .frame(width: 5, height: 5)
                    }
                }
                Text(LocalizedStringKey(text), bundle: .module)
                    .scaledFont(.label)
                    .foregroundStyle(DesignTokens.ColorSystem.textOnImageStage)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .help(String(localized: "Match score: \(score.formatted(.number.precision(.fractionLength(2))))", bundle: .module))
    }

    private func sharpnessRow(_ label: String, score: Double) -> some View {
        let text = Self.sharpnessLabel(score)
        return HStack(alignment: .firstTextBaseline) {
            Text(LocalizedStringKey(label), bundle: .module)
                .scaledFont(.label)
                .foregroundStyle(DesignTokens.ColorSystem.textOnImageStage)
            Spacer()
            Text(LocalizedStringKey(text), bundle: .module)
                .scaledFont(.label)
                .foregroundStyle(DesignTokens.ColorSystem.textOnImageStage)
        }
        .help(String(localized: "Match score: \(score.formatted(.number.precision(.fractionLength(2))))", bundle: .module))
    }

    private func faceRow(_ label: String, detected: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(LocalizedStringKey(label), bundle: .module)
                .scaledFont(.label)
                .foregroundStyle(DesignTokens.ColorSystem.textOnImageStage)
            Spacer()
            Label(LocalizedStringKey(detected ? "Detected" : "None"), systemImage: detected ? "person.fill" : "person.slash")
                .scaledFont(.label)
                .foregroundStyle(DesignTokens.ColorSystem.textOnImageStage)
        }
    }

    static func qualityLabel(_ score: Double) -> (Int, String) {
        switch score {
        case 0.8...: return (5, "Excellent")
        case 0.6..<0.8: return (4, "Good")
        case 0.4..<0.6: return (3, "Fair")
        case 0.2..<0.4: return (2, "Poor")
        default: return (1, "Very poor")
        }
    }

    static func sharpnessLabel(_ score: Double) -> String {
        switch score {
        case 0.5...: return "Sharp"
        case 0.25..<0.5: return "Soft"
        default: return "Motion blur"
        }
    }

    static func formattedDataRate(_ bitsPerSecond: Double) -> String {
        String(format: "%.1f Mbps", bitsPerSecond / 1_000_000)
    }

    private func metadataAccessibilityValue(for member: PhotoCandidate, cluster: DuplicateCluster) -> String {
        var parts: [String] = [
            DeduplicateInspectorText.title(forCaptureDate: member.captureDate),
            String(localized: "File \(DeduplicateInspectorText.fileName(forPath: member.path))", bundle: .module),
            String(localized: "Size \(DeduplicateByteCount.string(member.size))", bundle: .module)
        ]
        if let width = member.pixelWidth, let height = member.pixelHeight {
            parts.append(String(localized: "Dimensions \(String(width)) by \(String(height))", bundle: .module))
        }
        if member.mediaKind == .video {
            if let rate = member.videoEstimatedDataRate, rate > 0 {
                parts.append(String(localized: "Data rate \(Self.formattedDataRate(rate))", bundle: .module))
            }
        } else {
            let quality = String(localized: String.LocalizationValue(Self.qualityLabel(member.qualityScore).1), bundle: .module)
            let sharpness = String(localized: String.LocalizationValue(Self.sharpnessLabel(member.sharpness)), bundle: .module)
            parts.append(String(localized: "Quality \(quality)", bundle: .module))
            parts.append(String(localized: "Sharpness \(sharpness)", bundle: .module))
            if let face = member.faceScore {
                parts.append(face > 0.5 ? String(localized: "Face detected", bundle: .module) : String(localized: "No face detected", bundle: .module))
            }
            if member.isRaw {
                parts.append("RAW")
            }
        }
        if let pairedPath = member.pairedPath {
            parts.append(String(localized: "Paired with \(URL(fileURLWithPath: pairedPath).lastPathComponent)", bundle: .module))
        }
        if let annotation = cluster.annotation {
            parts.append(MatchReasonFormatter.oneLiner(annotation))
        }
        return parts.joined(separator: ", ")
    }

    /// Keep / Delete and the other actions on the selected file. Pinned under the
    /// preview, so no window height scrolls them away.
    private func decisionBar(for member: PhotoCandidate, cluster: DuplicateCluster, review: DeduplicateProtectedReview, namesFile: Bool) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            protectionRow(for: member, review: review)

            if namesFile {
                HStack(spacing: DesignTokens.Spacing.sm) {
                    Text(verbatim: DeduplicateInspectorText.fileName(forPath: member.path))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: DeduplicateByteCount.string(member.size))
                        .fixedSize()
                }
                .scaledFont(.label)
                .accessibilityElement(children: .combine)
                .layoutProbe(.deduplicateSelectedFile)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: DesignTokens.Spacing.md) {
                    decisionControls(for: member, cluster: cluster, review: review)
                        .fixedSize()
                    Spacer(minLength: 0)
                    fileActions(for: member, cluster: cluster, review: review)
                }
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                    decisionControls(for: member, cluster: cluster, review: review)
                        .fixedSize()
                    fileActions(for: member, cluster: cluster, review: review)
                }
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.md)
        .padding(.vertical, DesignTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(DesignTokens.ColorSystem.textOnImageStage)
        .background(DesignTokens.ColorSystem.imageStage)
        // The stage is dark in both appearances; in light mode the segments drew
        // dark titles on it.
        .environment(\.colorScheme, .dark)
    }

    private func fileActions(for member: PhotoCandidate, cluster: DuplicateCluster, review: DeduplicateProtectedReview) -> some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            protectThisFolderButton(for: member, review: review)

            if cluster.members.count >= 2 {
                Button {
                    showingComparisonOverlay = true
                } label: {
                    Label("Compare", systemImage: "rectangle.on.rectangle")
                        .scaledFont(.label)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .keyboardShortcut("c", modifiers: [])
                .layoutProbe(.deduplicateCompare)
            }

            Button {
                onPreview?(member.path)
            } label: {
                Image(systemName: "eye")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Preview in Quick Look")
            .accessibilityLabel("Preview \(DeduplicateAccessibilityText.mediaNoun(member)) in Quick Look")
        }
        .fixedSize()
    }

    private func decisionControls(for member: PhotoCandidate, cluster: DuplicateCluster, review: DeduplicateProtectedReview) -> some View {
        let current = review.effectiveDecision(for: member, in: cluster, decisions: sessionStore.decisions)
        let allowsDelete = review.offersDelete(for: member)
        return Picker("Decision", selection: Binding<DedupeDecision>(
            get: { current },
            set: { newValue in
                // A protected member reads Keep and takes no other choice; the store ignores a Delete
                // for it as well, so this is the second of two guards.
                guard allowsDelete || newValue == .keep else { return }
                sessionStore.setDecision(newValue, forPath: member.path, inCluster: cluster.id)
            }
        )) {
            Label("Keep", systemImage: "tray.and.arrow.down")
                .tag(DedupeDecision.keep)
            Label("Delete", systemImage: "trash")
                .tag(DedupeDecision.delete)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        // A protected member's Delete choice is not available; the whole control rests on Keep.
        .disabled(!allowsDelete)
        .layoutProbe(.deduplicateDecision)
        .accessibilityIdentifier(AccessibilityIdentifiers.dedupeDecisionControl)
    }

    /// "Protected" with a lock, for a member inside a protected folder. Nothing for any other member.
    @ViewBuilder
    private func protectionRow(for member: PhotoCandidate, review: DeduplicateProtectedReview) -> some View {
        if review.isProtected(member) {
            let glyph = DedupeDecisionGlyph.protected
            Label(LocalizedStringKey(glyph.label), systemImage: glyph.symbolName)
                .scaledFont(.label, weight: .semibold)
                .accessibilityIdentifier(AccessibilityIdentifiers.dedupeProtectedBadge)
        }
    }

    /// "Protect This Folder": protects the folder the file sits in and updates the review at once.
    /// Hidden for a file directly in the cleaned-up folder, outside it, or already protected.
    @ViewBuilder
    private func protectThisFolderButton(for member: PhotoCandidate, review: DeduplicateProtectedReview) -> some View {
        if let folder = review.protectThisFolderTarget(for: member, root: rootPath), let onProtectFolder {
            Button {
                onProtectFolder(folder)
            } label: {
                Label("Protect This Folder", systemImage: "lock")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier(AccessibilityIdentifiers.dedupeProtectThisFolderButton)
            .layoutProbe(.deduplicateProtectFolder)
        }
    }

    private func memberThumb(member: PhotoCandidate, cluster: DuplicateCluster, thumbnailSize: CGFloat, review: DeduplicateProtectedReview) -> some View {
        let decision = review.effectiveDecision(for: member, in: cluster, decisions: sessionStore.decisions)
        let isProtected = review.isProtected(member)
        let isSuggestedKeeper = review.isSuggestedKeeper(member)
        let isFocused = member.path == focusedMemberPath
        return Button {
            focusedMemberPath = member.path
        } label: {
            ZStack(alignment: .bottomTrailing) {
                DedupeThumbnailView(
                    path: member.path,
                    size: CGSize(width: thumbnailSize, height: thumbnailSize),
                    loader: thumbnailLoader
                )
                .opacity(decision == .delete ? 0.55 : 1.0)
                .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(isFocused ? DesignTokens.ColorSystem.accentWaypoint : Color.white.opacity(0.16), lineWidth: isFocused ? 2 : 0.5)
                )
                .overlay(alignment: .topLeading) {
                    if isSuggestedKeeper {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(DesignTokens.ColorSystem.accentWaypoint)
                            .padding(4)
                            .background(.black.opacity(0.45), in: Circle())
                            .padding(4)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    // Decorative to the grid: VoiceOver reads the protection through the row label.
                    if isProtected {
                        Image(systemName: DedupeDecisionGlyph.protected.symbolName)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(4)
                            .background(.black.opacity(0.45), in: Circle())
                            .padding(4)
                            .accessibilityHidden(true)
                            .accessibilityIdentifier(AccessibilityIdentifiers.dedupeProtectedBadge)
                    }
                }

                Image(systemName: decision == .keep ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(decision == .keep ? DesignTokens.ColorSystem.statusSuccess : DesignTokens.ColorSystem.statusDanger, .black.opacity(0.42))
                    .padding(3)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Quick Look") { onPreview?(member.path) }
            Button("Reveal in Finder") {
                NSWorkspace.shared.selectFile(member.path, inFileViewerRootedAtPath: "")
            }
            Divider()
            ForEach(review.decisionChoices(for: member), id: \.self) { choice in
                switch choice {
                case .keep:
                    Button("Keep") { sessionStore.setDecision(.keep, forPath: member.path, inCluster: cluster.id) }
                case .delete:
                    Button("Delete", role: .destructive) { sessionStore.setDecision(.delete, forPath: member.path, inCluster: cluster.id) }
                }
            }
            if let folder = review.protectThisFolderTarget(for: member, root: rootPath), let onProtectFolder {
                Divider()
                Button("Protect This Folder") { onProtectFolder(folder) }
                    .accessibilityIdentifier(AccessibilityIdentifiers.dedupeProtectThisFolderButton)
            }
        }
        .help(URL(fileURLWithPath: member.path).lastPathComponent)
        // Collapse the decorative badge/star symbols into one spoken element
        // so VoiceOver announces the filename and Keep/Delete state instead of
        // raw SF Symbol names.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(DeduplicateAccessibilityText.memberLabel(
            member: member,
            isSuggestedKeeper: isSuggestedKeeper,
            keeperReason: cluster.annotation?.keeperReason,
            protectedFolderName: review.protectedFolderName(for: member)
        ))
        .accessibilityValue(DeduplicateAccessibilityText.memberValue(
            decision: decision,
            isFocused: member.path == focusedMemberPath,
            confidence: cluster.annotation?.confidence
        ))
        .accessibilityHint(DeduplicateAccessibilityText.selectsForComparisonHint(member))
        // `.accessibilityElement(children: .ignore)` on the button content drops
        // the inherited button role; re-add it so the tappable thumbnail isn't
        // reported as "Unknown role".
        .accessibilityAddTraits(isFocused ? [.isButton, .isSelected] : .isButton)
        // It drops the button's press too, so VoiceOver's VO-Space needs its own default action.
        .accessibilityAction { focusedMemberPath = member.path }
        .accessibilityAction(named: DeduplicateAccessibilityText.focusActionName(member)) {
            focusedMemberPath = member.path
        }
        .accessibilityAction(named: "Keep") {
            sessionStore.setDecision(.keep, forPath: member.path, inCluster: cluster.id)
        }
        .accessibilityActions {
            // A protected member has no Delete action.
            if review.offersDelete(for: member) {
                Button("Delete") { sessionStore.setDecision(.delete, forPath: member.path, inCluster: cluster.id) }
            }
        }
    }

    private func photoStageLabel(for member: PhotoCandidate) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(DesignTokens.ColorSystem.accentWaypoint)
                .frame(width: 6, height: 6)
            Text(URL(fileURLWithPath: member.path).lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .scaledFont(.label, weight: .semibold)
        .foregroundStyle(DesignTokens.ColorSystem.textOnImageStage)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.black.opacity(0.46), in: Capsule())
        .padding(10)
    }

    // MARK: - Warning Banner

    @ViewBuilder
    private func warningBanner(for cluster: DuplicateCluster) -> some View {
        if let annotation = cluster.annotation, !annotation.warnings.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    // The banner sits on the image stage, which is dark in
                    // both appearances; the default and ink colours turn dark
                    // in light mode and fail contrast there.
                    Text(DeduplicateAccessibilityText.intentionallyDifferentNote(cluster))
                        .scaledFont(.label, weight: .semibold)
                        .foregroundStyle(DesignTokens.ColorSystem.textOnImageStage)
                    ForEach(Array(annotation.warnings.enumerated()), id: \.offset) { _, warning in
                        Text(MatchReasonFormatter.warningSummary(warning))
                            .scaledFont(.label)
                            .foregroundStyle(DesignTokens.ColorSystem.textOnImageStage)
                    }
                }
                Spacer()
            }
            .padding(8)
            .background(Color.orange.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .layoutProbe(.deduplicateWarningBanner)
            .padding(.horizontal, DesignTokens.Spacing.lg)
            .padding(.top, DesignTokens.Spacing.sm)
        }
    }

    // MARK: - Reasoning Section

    @ViewBuilder
    private func reasoningSection(annotation: ClusterAnnotation, cluster: DuplicateCluster) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                Motion.withMotion(.easeInOut(duration: 0.2), reduceMotion: reduceMotion) {
                    showingReasonDetail.toggle()
                }
            } label: {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        Image(systemName: showingReasonDetail ? "chevron.down" : "chevron.right")
                            .font(.caption2)
                        Text("Why matched")
                            .scaledFont(.label, weight: .medium)
                            .fixedSize()
                        Spacer()
                        confidenceBadge(annotation.confidence)
                            .fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Image(systemName: showingReasonDetail ? "chevron.down" : "chevron.right")
                                .font(.caption2)
                            Text("Why matched")
                                .scaledFont(.label, weight: .medium)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        confidenceBadge(annotation.confidence)
                    }
                }
                .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showingReasonDetail {
                VStack(alignment: .leading, spacing: 4) {
                    Text(MatchReasonFormatter.summary(annotation, in: cluster))
                        .scaledFont(.label)
                        .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                    if let keeperReason = annotation.keeperReason {
                        Text(MatchReasonFormatter.keeperSummary(keeperReason))
                            .scaledFont(.label)
                            .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                    }
                }
            }
        }

    }

    private func confidenceBadge(_ level: ConfidenceLevel) -> some View {
        Text(MatchReasonFormatter.confidenceLabel(level))
            .scaledFont(.label, weight: .semibold)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(confidenceColor(level).opacity(0.15))
            .foregroundStyle(confidenceColor(level))
            .clipShape(Capsule())
    }

    private func confidenceColor(_ level: ConfidenceLevel) -> Color {
        switch level {
        case .high: return DesignTokens.ColorSystem.statusSuccess
        case .medium: return DesignTokens.ColorSystem.statusWarning
        case .low: return DesignTokens.ColorSystem.statusDanger
        }
    }

    private func focusedMember(in cluster: DuplicateCluster) -> PhotoCandidate? {
        if let path = focusedMemberPath, let match = cluster.members.first(where: { $0.path == path }) {
            return match
        }
        return cluster.members.first
    }

    private func navigateMember(by delta: Int, in cluster: DuplicateCluster) {
        focusedMemberPath = DeduplicateMemberNavigation.focusedPath(
            afterMoving: delta,
            from: focusedMemberPath,
            through: cluster.members
        )
    }

    private func setFocusedDecision(_ decision: DedupeDecision, in cluster: DuplicateCluster) {
        guard let member = focusedMember(in: cluster) else { return }
        sessionStore.setDecision(decision, forPath: member.path, inCluster: cluster.id)
    }

    private func resizeThumbnailStrip(by translation: CGFloat, availableHeight: CGFloat) {
        let currentHeight = DeduplicateDetailPreviewLayout.clampedThumbnailStripHeight(
            thumbnailStripHeight,
            availableHeight: availableHeight
        )
        let startHeight = dragStartThumbnailStripHeight ?? currentHeight
        dragStartThumbnailStripHeight = startHeight
        thumbnailStripHeight = DeduplicateDetailPreviewLayout.clampedThumbnailStripHeight(
            startHeight - translation,
            availableHeight: availableHeight
        )
    }

    private func finishResizingThumbnailStrip(by translation: CGFloat, availableHeight: CGFloat) {
        resizeThumbnailStrip(by: translation, availableHeight: availableHeight)
        dragStartThumbnailStripHeight = nil
    }
}

/// Pure text composition for the member metadata panel, kept testable in the
/// spirit of `DeduplicateAccessibilityText`.
///
/// People recognize photos by when they were taken, not by export filename, so
/// the panel leads with the capture date. The filename stays one row below —
/// in duplicate triage it carries real evidence (" copy" suffixes, export
/// numbering) and must remain visible, just not be the headline.
enum DeduplicateInspectorText {
    static func title(
        forCaptureDate captureDate: Date?,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        guard let captureDate else { return String(localized: "Capture date unknown", bundle: .module) }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: captureDate)
    }

    static func fileName(forPath path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }
}

enum DeduplicateMemberNavigation {
    static func focusedPath(
        afterMoving delta: Int,
        from focusedPath: String?,
        through members: [PhotoCandidate]
    ) -> String? {
        guard !members.isEmpty else { return focusedPath }
        let currentIndex = members.firstIndex(where: { $0.path == focusedPath }) ?? 0
        let nextIndex = (currentIndex + delta + members.count) % members.count
        return members[nextIndex].path
    }
}

enum DeduplicateDetailPreviewLayout {
    static let defaultThumbnailStripHeight: CGFloat = 126
    static let minimumThumbnailStripHeight: CGFloat = 112
    static let maximumThumbnailStripHeight: CGFloat = 320
    static let minimumPreviewHeight: CGFloat = 260
    static let resizeHandleHeight: CGFloat = 10
    static let minimumThumbnailSize: CGFloat = 88
    static let maximumThumbnailSize: CGFloat = 240
    static let minimumCompactPreviewHeight: CGFloat = 80
    static let minimumSideBySideWidth: CGFloat = 450
    /// Below this the preview region is shorter than the warning box and the side-by-side
    /// content under it, and both were cut off.
    static let minimumSideBySideHeight: CGFloat = 320

    /// Preview beside the details, or everything stacked in one scroll view.
    static func showsSideBySide(paneSize: CGSize) -> Bool {
        paneSize.width >= minimumSideBySideWidth && paneSize.height >= minimumSideBySideHeight
    }

    /// The narrow pane's preview: the whole image in a short region, and in a tall one
    /// most of it, leaving the file's details showing below.
    static func compactPreviewHeight(forRegionHeight height: CGFloat) -> CGFloat {
        let inset = 2 * DesignTokens.Spacing.md
        return max(minimumCompactPreviewHeight, min(height - inset, max(200, height * 0.6)))
    }
    private static let thumbnailVerticalChrome: CGFloat = 38

    /// What the preview and the thumbnail strip share once the decision bar has its height.
    static func heightSharedWithPreview(paneHeight: CGFloat, decisionBarHeight: CGFloat) -> CGFloat {
        max(0, paneHeight - decisionBarHeight)
    }

    static func thumbnailStripHeightBounds(forAvailableHeight availableHeight: CGFloat) -> ClosedRange<CGFloat> {
        let usableHeight = max(0, availableHeight - resizeHandleHeight)
        let lowerBound = min(minimumThumbnailStripHeight, usableHeight)
        let previewMinimum = min(minimumPreviewHeight, max(0, usableHeight - lowerBound))
        let upperBound = max(lowerBound, min(maximumThumbnailStripHeight, usableHeight - previewMinimum))
        return lowerBound...upperBound
    }

    static func clampedThumbnailStripHeight(_ height: CGFloat, availableHeight: CGFloat) -> CGFloat {
        let bounds = thumbnailStripHeightBounds(forAvailableHeight: availableHeight)
        return min(max(height, bounds.lowerBound), bounds.upperBound)
    }

    static func thumbnailSize(forStripHeight stripHeight: CGFloat) -> CGFloat {
        min(
            max(stripHeight - thumbnailVerticalChrome, minimumThumbnailSize),
            maximumThumbnailSize
        )
    }
}

private struct PreviewResizeHandle: View {
    let dragChanged: (CGFloat) -> Void
    let dragEnded: (CGFloat) -> Void
    let adjust: (CGFloat) -> Void
    @State private var isHovering = false

    var body: some View {
        ZStack {
            Rectangle()
                .fill(DesignTokens.ColorSystem.hairline)
                .frame(height: 1)

            Capsule(style: .continuous)
                .fill(isHovering ? DesignTokens.ColorSystem.accentAction : DesignTokens.ColorSystem.hairline.opacity(0.6))
                .frame(width: 44, height: isHovering ? 4 : 3)
        }
        .frame(height: DeduplicateDetailPreviewLayout.resizeHandleHeight)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    dragChanged(value.translation.height)
                }
                .onEnded { value in
                    dragEnded(value.translation.height)
                }
        )
        .onHover { isHovering = $0 }
        .help("Drag to resize the preview and duplicate thumbnails")
        .accessibilityLabel("Resize preview and duplicate thumbnails")
        .accessibilityHint("Drag up to make thumbnails larger, or down to make the preview larger")
        // Give the adjustable resize handle a concrete role so it isn't reported
        // as "Unknown role"; it stays operable via the adjustable action below.
        .accessibilityAddTraits(.isButton)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                adjust(24)
            case .decrement:
                adjust(-24)
            @unknown default:
                break
            }
        }
    }
}

private struct LargePreviewImage: View {
    let path: String
    @State private var image: NSImage?
    @State private var failed = false

    private var isVideo: Bool { MediaLibraryRules.isVideoFile(path: path) }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else if failed {
                // A video whose format QuickLook can't decode (some .mkv/.avi/
                // .wmv) shows a film placeholder rather than a misleading photo
                // icon, so the user understands why no frame is visible before
                // deciding to move the file to Trash.
                Image(systemName: isVideo ? "film" : "photo")
                    .font(.system(size: 56))
                    // Placeholder sits on the dark photo-preview fill, so it must
                    // stay light in both appearances (not the dark ink token).
                    .foregroundStyle(DesignTokens.ColorSystem.textOnImageStage)
                    .accessibilityLabel(
                        isVideo
                            ? "Video preview unavailable for this format"
                            : "Preview unavailable"
                    )
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: path) {
            image = nil
            failed = false
            let scale = NSScreen.main?.backingScaleFactor ?? 2.0
            let cgImage = await Self.loadPreviewCGImage(at: path, scale: scale, isVideo: isVideo)
            guard !Task.isCancelled else { return }
            guard let cgImage else {
                failed = true
                return
            }
            let pixelSize = CGSize(width: cgImage.width, height: cgImage.height)
            image = NSImage(cgImage: cgImage, size: pixelSize)
        }
    }

    private nonisolated static func loadPreviewCGImage(
        at path: String,
        scale: CGFloat,
        isVideo: Bool
    ) async -> CGImage? {
        let url = URL(fileURLWithPath: path)
        // Videos have no CGImageSource; render a QuickLook poster frame so the
        // user can visually confirm the clip before deleting it. QuickLook is
        // also a reliable fallback for any still format ImageIO can't open.
        if isVideo {
            return await ThumbnailRenderer.cgImage(
                for: url,
                size: CGSize(width: 1200, height: 1200),
                scale: scale
            )
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let maxPixelSize = Int(1200 * scale)
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

// MARK: - Protected folders in the review (C-09)

/// What one group's members look like when folders are protected: which members hold the lock, what
/// each reads as, which choices it offers and where the keeper star sits. Built once per render of a
/// group, so the store is asked once per member instead of once per member per use. Pure data after
/// the build, so the rules are unit-tested without a window.
struct DeduplicateProtectedReview {
    private let protectedPaths: Set<String>
    private let keeperIDs: Set<String>
    /// Member path to the protected folder that covers it; absent for a member kept only because its
    /// partner or sidecar is protected.
    private let coveringFolders: [String: String]

    init(
        cluster: DuplicateCluster,
        isProtected: (String) -> Bool,
        isSuggestedKeeper: (PhotoCandidate) -> Bool,
        coveringFolder: (String) -> String? = { _ in nil }
    ) {
        protectedPaths = Set(cluster.members.map(\.path).filter(isProtected))
        keeperIDs = Set(cluster.members.filter(isSuggestedKeeper).map(\.id))
        var folders: [String: String] = [:]
        for path in protectedPaths {
            if let folder = coveringFolder(path) { folders[path] = folder }
        }
        coveringFolders = folders
    }

    @MainActor
    init(cluster: DuplicateCluster, store: DeduplicateSessionStore) {
        self.init(
            cluster: cluster,
            isProtected: { store.isKeptByProtection(path: $0) },
            isSuggestedKeeper: { store.isSuggestedKeeper($0, in: cluster) },
            coveringFolder: { store.protectedFolder(containing: $0) }
        )
    }

    /// What VoiceOver says after a protected member's name: the covering folder's name, empty (the
    /// plain phrase) for a member kept because its partner or sidecar is protected, nil when the
    /// member is not protected at all.
    func protectedFolderName(for member: PhotoCandidate) -> String? {
        guard isProtected(member) else { return nil }
        return DeduplicateAccessibilityText.protectedFolderName(matchedFolder: coveringFolders[member.path])
    }

    func isProtected(_ member: PhotoCandidate) -> Bool {
        protectedPaths.contains(member.path)
    }

    /// The star: the store's answer (C-06 item 3), read once at build time.
    func isSuggestedKeeper(_ member: PhotoCandidate) -> Bool {
        keeperIDs.contains(member.id)
    }

    /// A protected member always reads Keep, whatever a saved or stale decision map says.
    func effectiveDecision(for member: PhotoCandidate, in cluster: DuplicateCluster, decisions: DedupeDecisions) -> DedupeDecision {
        isProtected(member) ? .keep : decisions.effectiveDecision(for: member, in: cluster)
    }

    func glyph(for member: PhotoCandidate, decision: DedupeDecision) -> DedupeDecisionGlyph {
        if isProtected(member) { return .protected }
        return decision == .keep ? .keep : .delete
    }

    /// False for a protected member: its Delete choice is disabled.
    func offersDelete(for member: PhotoCandidate) -> Bool {
        !isProtected(member)
    }

    /// The choices a member's menu lists, in order.
    func decisionChoices(for member: PhotoCandidate) -> [DedupeDecision] {
        offersDelete(for: member) ? [.keep, .delete] : [.keep]
    }

    /// The folder "Protect This Folder" would protect for a file: its own folder, when that lies
    /// inside `root` and is not `root` itself; nil otherwise. Compared the way protection compares
    /// (standardized, NFC, case-insensitive, whole components).
    static func protectThisFolderTarget(forFile path: String, root: String) -> URL? {
        let trimmedRoot = root.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRoot.isEmpty else { return nil }
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL
        let folderKey = DeduplicationProtection.comparisonKey(folder.path)
        let rootKey = DeduplicationProtection.comparisonKey(trimmedRoot)
        let rootPrefix = rootKey.hasSuffix("/") ? rootKey : rootKey + "/"
        guard folderKey != rootKey, folderKey.hasPrefix(rootPrefix) else { return nil }
        return folder
    }

    /// As `protectThisFolderTarget(forFile:root:)`, and nil for a member that is already protected.
    func protectThisFolderTarget(for member: PhotoCandidate, root: String) -> URL? {
        guard !isProtected(member) else { return nil }
        return Self.protectThisFolderTarget(forFile: member.path, root: root)
    }
}
