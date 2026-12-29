#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import AppKit
import SwiftUI
import TipKit

/// The emotional centerpiece of the Run view: a chronological histogram of
/// the transfers planned for this run. Each bar is one year-month; height
/// scales with the number of planned files for that month. It is a
/// distribution, not a progress meter — the engine reports copies for the run
/// as a whole, never per month, so aggregate progress is reported separately
/// in `progressCaption`.
///
/// Supports visual scrubbing and selection to inspect files planned for each month.
struct RunTimelineView: View {
    let model: RunWorkspaceModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedBucketKey: String? = nil
    @State private var isScrubbing = false
    /// Set once the ready preview has been given its starting selection, so a
    /// later deselection or choice by the person is never overridden.
    @State private var didApplyDefaultSelection = false

    private let chartHeight: CGFloat = 136
    private let minBarHeight: CGFloat = 3

    var body: some View {
        DarkroomPanel(variant: .panel) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                header

                if buckets.isEmpty {
                    emptyState
                } else {
                    InteractiveTimelineView(
                        buckets: buckets,
                        barFills: barFills,
                        selectedBucketKey: $selectedBucketKey,
                        isScrubbing: $isScrubbing,
                        customAccessibilityValue: accessibilityValue(selectedKey: selectedBucketKey)
                    )

                    if let selectedBucketKey, let bucket = buckets.first(where: { $0.key == selectedBucketKey }) {
                        selectionDrawer(for: bucket)
                            .transition(.asymmetric(
                                insertion: .opacity.combined(with: .move(edge: .top)),
                                removal: .opacity
                            ))
                    }
                }

                if let progressCaption {
                    Text(progressCaption)
                        .scaledFont(.label)
                        .foregroundStyle(DesignTokens.ColorSystem.captionText)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .accessibilityIdentifier("RunTimelineProgressCaption")
                }

                Text(LocalizedStringKey(subtitle), bundle: .module)
                    .scaledFont(.body)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { applyDefaultSelectionIfNeeded() }
        .onChange(of: model.context.status) { _, _ in applyDefaultSelectionIfNeeded() }
        .onChange(of: buckets) { _, _ in applyDefaultSelectionIfNeeded() }
    }

    // MARK: - Default selection

    /// The newest dated bucket, chosen once when the preview is ready and nothing
    /// is selected, so its photos are visible on arrival. Never `Unknown`.
    static func defaultSelectionKey(
        buckets: [DateHistogramBucket],
        status: RunStatus,
        selectedKey: String?
    ) -> String? {
        guard status == .dryRunFinished, selectedKey == nil else { return nil }
        return buckets.map(\.key).filter { $0 != "Unknown" }.max()
    }

    private func applyDefaultSelectionIfNeeded() {
        guard !didApplyDefaultSelection, model.context.status == .dryRunFinished, !buckets.isEmpty else { return }
        didApplyDefaultSelection = true
        selectedBucketKey = Self.defaultSelectionKey(
            buckets: buckets,
            status: model.context.status,
            selectedKey: selectedBucketKey
        ) ?? selectedBucketKey
    }

    /// `{Month Year}: {count} photos and videos`. The template is looked up first
    /// and filled in afterwards.
    static func selectedBucketTitle(key: String, count: Int) -> String {
        let monthYear = formatMonthYear(key)
        return count == 1
            ? AppLocalization.format("%@: 1 photo or video", monthYear)
            : String(
                format: AppLocalization.string("%@: %@ photos and videos"),
                monthYear, CountText.string(count)
            )
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Timeline")
                .scaledFont(.cardTitle)
                .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)

            Spacer()

            Text(rangeCaption)
                .scaledFont(.label)
                .foregroundStyle(DesignTokens.ColorSystem.captionText)
                .monospacedDigit()
                .contentTransition(.numericText())
        }
    }

    // MARK: - Selection Drawer

    private func selectionDrawer(for bucket: DateHistogramBucket) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.selectedBucketTitle(key: bucket.key, count: bucket.plannedCount))
                        .scaledFont(.subtitle, weight: .bold)
                        .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                }

                Spacer()

                Button(action: {
                    Motion.withMotion(Motion.mechanical, reduceMotion: reduceMotion) {
                        selectedBucketKey = nil
                    }
                }) {
                    Text("Clear Selection")
                        .scaledFont(.label)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("ClearTimelineSelectionButton")
            }

            if !bucket.samplePaths.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(bucket.samplePaths, id: \.self) { path in
                            TimelinePeekThumbnail(path: path)
                                .help(URL(fileURLWithPath: path).lastPathComponent)
                        }
                    }
                }
                .frame(height: 56)

                Text(AppLocalization.string("A sample from this month."))
                    .scaledFont(.label)
                    .foregroundStyle(DesignTokens.ColorSystem.captionText)
            }
        }
        .padding(DesignTokens.Spacing.md)
        .background(DesignTokens.ColorSystem.imageStage.opacity(0.4), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    static func formatMonthYear(_ key: String) -> String {
        guard key != "Unknown", key.count >= 7 else {
            return key == "Unknown" ? "Unknown Date" : key
        }
        let yearPart = key.prefix(4)
        let monthPart = key.dropFirst(5).prefix(2)
        guard let month = Int(monthPart), (1...12).contains(month) else {
            return key
        }
        let monthName = DateFormatter().monthSymbols[month - 1]
        return "\(monthName) \(yearPart)"
    }

    // MARK: - Empty state

    private var emptyState: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(DesignTokens.ColorSystem.imageStage)

            GhostTimelineBars()
                .padding(DesignTokens.Spacing.md)

            Text(emptyStateMessage)
                .scaledFont(.label)
                .foregroundStyle(DesignTokens.ColorSystem.textOnImageStage)
                .multilineTextAlignment(.center)
                .padding(.horizontal, DesignTokens.Spacing.md)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(DesignTokens.ColorSystem.imageStage.opacity(0.65))
                )
        }
        .frame(height: chartHeight)
    }

    var emptyStateMessage: String {
        switch model.context.status {
        case .idle:
            return String(localized: "Preview the plan to see the timeline of your folders.", bundle: .module)
        case .preflighting, .running:
            return String(localized: "Scanning your folders — bars will appear as files are dated.", bundle: .module)
        // A plan with nothing in it is not a folder without dates (#90).
        case .dryRunFinished where model.foundFilesButPlansNoCopy,
             .nothingToCopy where model.foundFilesButPlansNoCopy:
            return String(localized: "Nothing new to copy.", bundle: .module)
        default:
            return String(localized: "No dated files found in these folders.", bundle: .module)
        }
    }

    // MARK: - Data mapping

    private var buckets: [DateHistogramBucket] {
        model.context.metrics.dateHistogram
    }

    /// No bar claims completion. `copiedCount` is a run-wide total that says
    /// nothing about which months those files came from, so draining it across
    /// buckets — or saturating every bar on `.finished` — would assert a
    /// per-month outcome the engine never reported. Aggregate progress is
    /// shown as text in `progressCaption` instead.
    var barFills: [Double] {
        Array(repeating: 0, count: buckets.count)
    }

    /// Run-wide copy progress, stated as a total rather than drawn onto the
    /// distribution. `nil` wherever no copying has been attempted yet.
    var progressCaption: String? {
        let planned = model.context.metrics.plannedCount
        guard planned > 0 else { return nil }
        let copied = model.context.metrics.copiedCount
        switch model.context.status {
        case .running where model.context.currentPhase == .copy:
            return String(localized: "\(CountText.string(copied)) \(TimelinePlurals.ofPlannedFiles(planned)) copied so far", bundle: .module)
        case .finished:
            return String(localized: "\(CountText.string(copied)) \(TimelinePlurals.ofPlannedFiles(planned)) copied", bundle: .module)
        case .failed, .cancelled:
            return String(localized: "\(CountText.string(copied)) \(TimelinePlurals.ofPlannedFiles(planned)) copied before the run stopped", bundle: .module)
        default:
            return nil
        }
    }

    var rangeCaption: String {
        let dated = buckets.filter { $0.key != "Unknown" }
        guard let first = dated.first, let last = dated.last else {
            let total = buckets.reduce(0) { $0 + $1.plannedCount }
            return total > 0 ? TimelinePlurals.plannedFiles(total) : "—"
        }
        let firstYear = String(first.key.prefix(4))
        let lastYear = String(last.key.prefix(4))
        let total = buckets.reduce(0) { $0 + $1.plannedCount }
        if firstYear == lastYear {
            return "\(firstYear) · \(TimelinePlurals.plannedFiles(total))"
        }
        return "\(firstYear)–\(lastYear) · \(TimelinePlurals.plannedFiles(total))"
    }

    var subtitle: String {
        switch model.context.status {
        case .running:
            if model.context.currentPhase == .copy {
                return String(localized: "Each bar is one month of files this plan is copying.", bundle: .module)
            }
            return String(localized: "Reading dates from your folders.", bundle: .module)
        case .dryRunFinished:
            return String(localized: "Each bar is one month of files this plan will copy.", bundle: .module)
        case .finished where model.hasOutcomeIssues:
            return String(localized: "Finished, but some files were not copied. See Problems for details.", bundle: .module)
        case .finished:
            return String(localized: "Every frame is home.", bundle: .module)
        case .nothingToCopy where model.hasOutcomeIssues || model.context.usedFreeTestBatch:
            return String(localized: "Nothing was copied. See Problems for why.", bundle: .module)
        case .nothingToCopy where model.nothingToCopyIsNotUpToDate:
            return String(localized: "No files to copy were found in these folders.", bundle: .module)
        case .nothingToCopy:
            return String(localized: "Your organized library already has everything it needs.", bundle: .module)
        case .failed:
            return String(localized: "Chronoframe stopped early. Your originals were not changed. See Problems to continue.", bundle: .module)
        case .cancelled:
            return String(localized: "Stopped. Your originals were not changed. Preview again when ready.", bundle: .module)
        case .preflighting:
            return String(localized: "Getting ready.", bundle: .module)
        case .idle:
            return String(localized: "Preview the plan to see the timeline of your folders.", bundle: .module)
        case .reverted where model.outcomeMetrics.unavailableCount > 0:
            return String(localized: "Some copies could not be checked, so they were left where they are.", bundle: .module)
        case .reverted where model.undoProblem == .alreadyGone:
            return String(localized: "Nothing to undo", bundle: .module)
        case .reverted where model.undoProblem != nil:
            return String(localized: "Nothing was removed", bundle: .module)
        case .reverted:
            return String(localized: "Files restored to their original state.", bundle: .module)
        case .revertEmpty:
            return String(localized: "That receipt lists no copies.", bundle: .module)
        case .reorganized:
            return String(localized: "Layout updated in place.", bundle: .module)
        case .nothingToReorganize:
            return String(localized: "The library already matches this layout.", bundle: .module)
        }
    }

    /// Spoken summary of the chart. The progress clause follows the same status
    /// switch as `progressCaption`: a preview has copied nothing, so it says
    /// nothing about copies, and a finished or stopped run is not "so far".
    /// The selected month is spoken the way the visible title shows it.
    func accessibilityValue(selectedKey: String?) -> String {
        let total = buckets.reduce(0) { $0 + $1.plannedCount }
        let copied = model.context.metrics.copiedCount
        var sentences: [String] = []
        if let selected = selectedKey {
            sentences.append(String(localized: "Selected month: \(Self.formatMonthYear(selected)).", bundle: .module))
        }
        sentences.append("\(TimelinePlurals.plannedFiles(total)) \(TimelinePlurals.acrossMonths(buckets.count)).")
        if model.context.metrics.plannedCount > 0 {
            switch model.context.status {
            case .running where model.context.currentPhase == .copy:
                sentences.append(String(localized: "\(copied) copied so far for the run as a whole.", bundle: .module))
            case .finished:
                sentences.append(String(localized: "\(copied) copied for the run as a whole.", bundle: .module))
            case .failed, .cancelled:
                sentences.append(String(localized: "\(copied) copied before the run stopped.", bundle: .module))
            default:
                break
            }
        }
        if selectedKey == nil {
            sentences.append(String(localized: "Unselected.", bundle: .module))
        }
        return sentences.joined(separator: " ")
    }
}

/// Placeholder row of low-opacity bars for the timeline empty state.
private struct GhostTimelineBars: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let heights: [CGFloat] = {
        var rng = SeededTimelineRNG(seed: 0x4368726F6E6F31)
        return (0..<36).map { _ in CGFloat.random(in: 0.18...0.95, using: &rng) }
    }()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let pulse = (sin(t * .pi / 2) + 1) / 2 // 4-second cycle, 0..1
            let opacity = 0.10 + pulse * 0.06

            GeometryReader { geo in
                let spacing: CGFloat = 3
                let count = Self.heights.count
                let barWidth = (geo.size.width - spacing * CGFloat(count - 1)) / CGFloat(count)

                HStack(alignment: .bottom, spacing: spacing) {
                    ForEach(0..<count, id: \.self) { i in
                        let h = Self.heights[i]
                        let height = max(2, h * geo.size.height)
                        RoundedRectangle(cornerRadius: min(barWidth, height) / 2, style: .continuous)
                            .fill(Color.white.opacity(opacity))
                            .frame(width: barWidth, height: height)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Tiny splitmix-style RNG so the ghost-bar silhouette is stable across redraws.
private struct SeededTimelineRNG: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z &>> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z &>> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z &>> 31)
    }
}

/// A slim 4pt capsule replacing the old five-dot phase timeline.
struct RunPhaseStrip: View {
    let model: RunWorkspaceModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var landedScale: CGFloat = 1.0

    /// True once every phase has completed — the waypoint dot stops travelling
    /// and settles on the finish line.
    private var isComplete: Bool {
        let phases = model.phaseEntries
        return !phases.isEmpty && phases.allSatisfy { $0.state == .complete }
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let phases = model.phaseEntries
            let segmentWidth = width / CGFloat(max(phases.count, 1))

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(DesignTokens.ColorSystem.hairline.opacity(0.6))

                HStack(spacing: 0) {
                    ForEach(Array(phases.enumerated()), id: \.element.id) { _, entry in
                        Capsule()
                            .fill(color(for: entry.state))
                            .frame(width: segmentWidth)
                            .motion(Motion.mechanical, value: entry.state)
                    }
                }
                .mask(Capsule())

                if isComplete {
                    // Run finished: the waypoint dot lands on the completion line
                    // with a brief settle. Honors Reduce Motion (no pop).
                    Circle()
                        .fill(DesignTokens.ColorSystem.accentWaypoint)
                        .frame(width: 8, height: 8)
                        .shadow(color: DesignTokens.ColorSystem.accentWaypoint.opacity(0.42), radius: 5)
                        .scaleEffect(landedScale)
                        .offset(x: max(0, width - 8))
                        .onAppear {
                            guard !reduceMotion else { return }
                            landedScale = 1.6
                            Motion.withMotion(.spring(response: 0.45, dampingFraction: 0.55), reduceMotion: reduceMotion) {
                                landedScale = 1.0
                            }
                        }
                } else if let currentIndex {
                    Circle()
                        .fill(DesignTokens.ColorSystem.accentWaypoint)
                        .frame(width: 8, height: 8)
                        .shadow(color: DesignTokens.ColorSystem.accentWaypoint.opacity(0.42), radius: 5)
                        .offset(x: min(max(0, CGFloat(currentIndex) * segmentWidth + segmentWidth - 4), max(0, width - 8)))
                        .motion(Motion.mechanical, value: currentIndex)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Phase progress")
            .accessibilityValue(model.phaseStripAccessibilityValue)
            .accessibilityAddTraits(.isImage)
        }
        .frame(height: 4)
        .help(model.phaseStripTooltip)
        .popoverTip(TimelineScrubbingTip(), arrowEdge: .top)
    }

    private func color(for state: RunPhaseTimelineEntry.State) -> Color {
        switch state {
        case .complete:
            return DesignTokens.ColorSystem.statusSuccess
        case .current:
            return DesignTokens.ColorSystem.accentWaypoint
        case .pending:
            return Color.clear
        }
    }

    private var currentIndex: Int? {
        model.phaseEntries.firstIndex { $0.state == .current }
    }
}

struct TimelinePeekThumbnail: View {
    let path: String
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(DesignTokens.ColorSystem.imageStage)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(DesignTokens.ColorSystem.photoEdgeHighlight, lineWidth: 0.5)
        }
        .task(id: path) {
            let url = URL(fileURLWithPath: path)
            let cg = await ThumbnailRenderer.cgImage(
                for: url,
                size: CGSize(width: 112, height: 112),
                scale: 2.0
            )
            guard !Task.isCancelled, let cg = cg else { return }
            image = NSImage(cgImage: cg, size: NSSize(width: 56, height: 56))
        }
    }
}
