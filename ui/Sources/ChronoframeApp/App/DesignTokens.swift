import AppKit
import CoreGraphics
import SwiftUI

/// Semantic design tokens for Chronoframe's macOS surfaces.
///
/// "Darkroom" design language: dark-first dynamic palette, SF Pro (not Rounded),
/// hairline-and-vibrancy surfaces. The live app stays rooted in native macOS
/// materials; these tokens provide semantic hierarchy and brand consistency.
///
/// Backward-compatibility notes:
/// - The legacy token names (`Color.sky`, `.aqua`, `.amber`, `.amberWaypoint`,
///   `.mist`, `.cloud`, `.inkPrimary`, etc.) are preserved as aliases that
///   resolve to the new semantic palette, so existing call sites keep
///   compiling. They will be migrated out during later phases.
enum DesignTokens {

    // MARK: - Layout (unchanged)

    enum Layout {
        static let contentMaxWidth: CGFloat = 1_160
        static let setupMaxWidth: CGFloat = 1_180
        static let archiveMaxWidth: CGFloat = 1_120

        /// Wide-layout doctrine: text and form columns keep a fixed reading
        /// measure; media/evidence surfaces (thumbnails, timelines, grids) are
        /// the only elements that grow with the window. These tokens bound
        /// Setup's wide two-column tier — the form column stops growing at
        /// `setupFormColumnWidth` and the contact-sheet column absorbs the
        /// rest, up to `setupEvidenceMaxWidth`.
        static let setupFormColumnWidth: CGFloat = 680
        static let setupEvidenceMinWidth: CGFloat = 320
        static let setupEvidenceMaxWidth: CGFloat = 1_400
        static let setupWideMaxWidth: CGFloat = 2_160
        static let contentPadding: CGFloat = 28
        static let heroPadding: CGFloat = 24
        static let cardPadding: CGFloat = 20
        static let compactPadding: CGFloat = 14
        static let sectionSpacing: CGFloat = 20
        static let cardSpacing: CGFloat = 16
        static let inlineSpacing: CGFloat = 10
        static let consoleFontSize: CGFloat = 13
        static let consoleMinHeight: CGFloat = 220
        static let consoleIdealHeight: CGFloat = 320
        static let phaseIndicatorSize: CGFloat = 18
        static let phaseConnectorHeight: CGFloat = 4
        static let heroIconSize: CGFloat = 54
        static let metricMinWidth: CGFloat = 176
        static let narrowMetricMinWidth: CGFloat = 152
        static let pathLineLimit: Int = 3
    }

    enum Window {
        /// Fits the widest sidebar (`Sidebar.maxWidth`) beside the widest screen, which is
        /// Organize in German at 654pt. A narrower window pushes both edges out of view.
        static let mainMinWidth: CGFloat = 960
        static let mainIdealWidth: CGFloat = 1_180
        static let mainMinHeight: CGFloat = 700
        static let mainIdealHeight: CGFloat = 820

        static let settingsMinWidth: CGFloat = 460
        static let settingsIdealWidth: CGFloat = 520
        static let settingsMinHeight: CGFloat = 380
    }

    enum Sidebar {
        static let minWidth: CGFloat = 220
        static let idealWidth: CGFloat = 248
        static let maxWidth: CGFloat = 304
        /// Space above the first sidebar section.
        ///
        /// Before the macOS 26 SDK the sidebar ran full height behind the
        /// titlebar, so it paid the toolbar's height by hand. Built with the
        /// macOS 26 SDK or later and running on macOS 26 or later, the system
        /// already places the sidebar below the toolbar; the full clearance on
        /// top of that left an empty band above the first section
        /// (chronoframe-planning#71). The Design release replaces this
        /// hand-built sidebar (chronoframe-planning#3).
        static var titlebarClearance: CGFloat {
            titlebarClearance(sidebarSitsBelowToolbar: systemPlacesSidebarBelowToolbar)
        }

        static let fullHeightTitlebarClearance: CGFloat = 96
        static let belowToolbarClearance: CGFloat = 16

        static func titlebarClearance(sidebarSitsBelowToolbar: Bool) -> CGFloat {
            sidebarSitsBelowToolbar ? belowToolbarClearance : fullHeightTitlebarClearance
        }

        /// The SDK decides the layout and the running OS decides whether the new
        /// one applies: an older SDK build runs in the compatible layout even on
        /// macOS 26, and a new SDK build on macOS 14 or 15 keeps the old one.
        static var systemPlacesSidebarBelowToolbar: Bool {
            #if compiler(>=6.2)
            if #available(macOS 26, *) { return true }
            #endif
            return false
        }
    }

    enum DeduplicateLayout {
        static let reviewWideBreakpoint: CGFloat = 700
        static let clusterListMinWidth: CGFloat = 260
        static let clusterListIdealWidth: CGFloat = 340
        static let clusterListMaxWidth: CGFloat = 420
        static let compactClusterListMinHeight: CGFloat = 180
        static let compactClusterListMaxHeight: CGFloat = 280
        static let compactPreviewMinHeight: CGFloat = 160
        /// Minimum height of the one-line lanes bar in the stacked layout. It
        /// grows with Dynamic Type; the review body is sized from what is left.
        static let compactLanesBarMinHeight: CGFloat = 26
        /// Review heights below this show the commit footer's safeguards as one
        /// line. The default 820pt window (about 768pt of review area) is below
        /// it: with the cards the group list was left about three rows tall.
        static let condensedTrustSummaryBelowHeight: CGFloat = 780
        /// Same rule in the compact (stacked) layout, where the group list also
        /// takes 32% of the height: with cards the preview stays under
        /// `compactPreviewMinHeight` until the review area is about 780pt tall.
        static let compactCondensedTrustSummaryBelowHeight: CGFloat = 800
        static let detailMinWidth: CGFloat = 420
    }

    enum Corner {
        static let hero: CGFloat = 20
        static let card: CGFloat = 10
        static let innerCard: CGFloat = 8
        static let badge: CGFloat = 999
    }

    enum Spacing {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    // MARK: - Color system (the new, dynamic, dark-first palette)

    /// Semantic color system. New code should use these.
    /// Legacy names under ``DesignTokens/Color`` resolve here for compatibility.
    enum ColorSystem {

        // Surfaces
        /// Window/canvas background. Warm paper in light, graphite in dark.
        static let canvas = dynamicColor(
            light: NSColor(srgbRed: 246.0 / 255, green: 245.0 / 255, blue: 242.0 / 255, alpha: 1),
            dark: NSColor(srgbRed: 14.0 / 255, green: 15.0 / 255, blue: 18.0 / 255, alpha: 1)
        )

        /// Content panel behind lists; sits above canvas with vibrancy optional.
        static let panel = dynamicColor(
            light: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
            dark: NSColor(srgbRed: 23.0 / 255, green: 24.0 / 255, blue: 28.0 / 255, alpha: 1)
        )

        /// Elevated surface — used sparingly for focus states / popovers.
        static let elevated = dynamicColor(
            light: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
            dark: NSColor(srgbRed: 32.0 / 255, green: 34.0 / 255, blue: 40.0 / 255, alpha: 1)
        )

        /// Neutral image stage behind previews and contact sheets.
        static let imageStage = dynamicColor(
            light: NSColor(srgbRed: 31.0 / 255, green: 33.0 / 255, blue: 38.0 / 255, alpha: 1),
            dark: NSColor(srgbRed: 8.0 / 255, green: 9.0 / 255, blue: 11.0 / 255, alpha: 1)
        )

        /// Subtle utility band for command/status strips.
        static let utilityBand = dynamicColor(
            light: NSColor(srgbRed: 238.0 / 255, green: 237.0 / 255, blue: 234.0 / 255, alpha: 1),
            dark: NSColor(srgbRed: 24.0 / 255, green: 25.0 / 255, blue: 29.0 / 255, alpha: 1)
        )

        /// Soft highlight used to make thumbnail edges read like image prints.
        static let photoEdgeHighlight = dynamicColor(
            light: NSColor.white.withAlphaComponent(0.34),
            dark: NSColor.white.withAlphaComponent(0.16)
        )

        /// Hairline over dark image stages.
        static let imageStageHairline = dynamicColor(
            light: NSColor.white.withAlphaComponent(0.18),
            dark: NSColor.white.withAlphaComponent(0.12)
        )

        // Ink (text)
        /// Primary text — headings, metric values.
        static let inkPrimary = dynamicColor(
            light: NSColor(srgbRed: 14.0 / 255, green: 17.0 / 255, blue: 22.0 / 255, alpha: 1),
            dark: NSColor(srgbRed: 237.0 / 255, green: 238.0 / 255, blue: 242.0 / 255, alpha: 1)
        )
        /// Secondary text — body copy, labels.
        static let inkSecondary = dynamicColor(
            light: NSColor(srgbRed: 55.0 / 255, green: 62.0 / 255, blue: 78.0 / 255, alpha: 1),
            dark: NSColor(srgbRed: 169.0 / 255, green: 175.0 / 255, blue: 188.0 / 255, alpha: 1)
        )
        /// Muted text — helper captions, eyebrow labels, and the idle status
        /// tone. Threaded to clear WCAG AA on both the surfaces it lands on:
        /// normal-size text on the light `canvas` (~4.7:1 light / ~5.0:1 dark)
        /// *and* a non-text icon on the dark `imageStage` tile (~3.1:1, the idle
        /// fallback-symbol case). The light value is constrained from both ends —
        /// dark enough for the near-white canvas, light enough for the near-black
        /// image stage — so it stays the least prominent ink tier without
        /// dropping below readable on either. See `ColorContrastTests`.
        static let inkMuted = dynamicColor(
            light: NSColor(srgbRed: 97.0 / 255, green: 108.0 / 255, blue: 118.0 / 255, alpha: 1),
            dark: NSColor(srgbRed: 124.0 / 255, green: 130.0 / 255, blue: 144.0 / 255, alpha: 1)
        )

        /// Caption text on deterministic app surfaces. Use this instead of
        /// applying opacity to another ink token; alpha-blended text is hard to
        /// reason about and has produced runtime audit contrast failures over
        /// materials.
        static let captionText = dynamicColor(
            light: NSColor(srgbRed: 55.0 / 255, green: 62.0 / 255, blue: 78.0 / 255, alpha: 1),
            dark: NSColor(srgbRed: 210.0 / 255, green: 214.0 / 255, blue: 224.0 / 255, alpha: 1)
        )

        /// Dense metadata such as dates, paths, counts, and file sizes.
        static let metadataText = captionText

        /// Visible punctuation/separator text where a real glyph is needed.
        /// Prefer hidden visual separators for decorative dots.
        static let separatorText = dynamicColor(
            light: NSColor(srgbRed: 85.0 / 255, green: 93.0 / 255, blue: 104.0 / 255, alpha: 1),
            dark: NSColor(srgbRed: 181.0 / 255, green: 187.0 / 255, blue: 199.0 / 255, alpha: 1)
        )

        /// Text and symbols rendered directly on the dark image stage.
        static let textOnImageStage = dynamicColor(
            light: NSColor(srgbRed: 244.0 / 255, green: 246.0 / 255, blue: 250.0 / 255, alpha: 1),
            dark: NSColor(srgbRed: 244.0 / 255, green: 246.0 / 255, blue: 250.0 / 255, alpha: 1)
        )

        // Lines
        /// 0.5pt hairline separators.
        static let hairline = dynamicColor(
            light: NSColor.black.withAlphaComponent(0.08),
            dark: NSColor.white.withAlphaComponent(0.10)
        )

        // Accents
        /// The waypoint amber — brand, the "moment a memory finds its place".
        static let accentWaypoint = dynamicColor(
            light: NSColor(srgbRed: 232.0 / 255, green: 163.0 / 255, blue: 23.0 / 255, alpha: 1),
            dark: NSColor(srgbRed: 246.0 / 255, green: 185.0 / 255, blue: 74.0 / 255, alpha: 1)
        )
        /// Action indigo — primary buttons, progress fill.
        static let accentAction = dynamicColor(
            light: NSColor(srgbRed: 62.0 / 255, green: 91.0 / 255, blue: 255.0 / 255, alpha: 1),
            dark: NSColor(srgbRed: 123.0 / 255, green: 142.0 / 255, blue: 255.0 / 255, alpha: 1)
        )

        // Status
        static let statusReady = accentAction
        static let statusActive = dynamicColor(
            light: NSColor(srgbRed: 25.0 / 255, green: 115.0 / 255, blue: 100.0 / 255, alpha: 1),
            dark: NSColor(srgbRed: 75.0 / 255, green: 208.0 / 255, blue: 182.0 / 255, alpha: 1)
        )
        static let statusSuccess = dynamicColor(
            light: NSColor(srgbRed: 30.0 / 255, green: 105.0 / 255, blue: 63.0 / 255, alpha: 1),
            dark: NSColor(srgbRed: 88.0 / 255, green: 201.0 / 255, blue: 140.0 / 255, alpha: 1)
        )
        static let statusWarning = dynamicColor(
            light: NSColor(srgbRed: 145.0 / 255, green: 90.0 / 255, blue: 5.0 / 255, alpha: 1),
            dark: NSColor(srgbRed: 240.0 / 255, green: 180.0 / 255, blue: 89.0 / 255, alpha: 1)
        )
        static let statusDanger = dynamicColor(
            light: NSColor(srgbRed: 175.0 / 255, green: 45.0 / 255, blue: 35.0 / 255, alpha: 1),
            dark: NSColor(srgbRed: 244.0 / 255, green: 113.0 / 255, blue: 102.0 / 255, alpha: 1)
        )
        static let statusIdle = captionText

        // Deep shadow (modals/popovers only)
        static let shadow = dynamicColor(
            light: NSColor.black.withAlphaComponent(0.10),
            dark: NSColor.black.withAlphaComponent(0.42)
        )

        // Divider emphasis (visible over images in comparisons)
        static let dividerEmphasis = dynamicColor(
            light: NSColor.white,
            dark: NSColor.white
        )
    }

    // MARK: - Legacy Color namespace (backward-compatible aliases)

    /// Legacy token namespace. These resolve to ``ColorSystem`` equivalents.
    /// New code should prefer ``ColorSystem``.
    enum Color {
        static let inkPrimary = ColorSystem.inkPrimary
        static let inkSecondary = ColorSystem.inkSecondary
        static let inkMuted = ColorSystem.inkMuted

        /// Was "bright blue"; now action indigo (primary actions, ready state).
        static let sky = ColorSystem.accentAction
        /// Was "light cyan"; now status.active teal.
        static let aqua = ColorSystem.statusActive
        /// Was "soft gold"; now the waypoint amber itself.
        static let amber = ColorSystem.accentWaypoint
        /// Was "deep gold"; identical to ``amber`` in the new system.
        static let amberWaypoint = ColorSystem.accentWaypoint

        static let success = ColorSystem.statusSuccess
        static let warning = ColorSystem.statusWarning
        static let danger = ColorSystem.statusDanger

        /// Legacy overlay token, still white-on-tint for compatibility.
        /// Prefer ``ColorSystem/panel`` or ``ColorSystem/elevated``.
        static let mist = SwiftUI.Color.white.opacity(0.54)
        static let cloud = SwiftUI.Color.white.opacity(0.24)
        static let hairline = ColorSystem.hairline
        static let shadow = ColorSystem.shadow
    }

    enum Status {
        static let ready = ColorSystem.statusReady
        static let active = ColorSystem.statusActive
        static let success = ColorSystem.statusSuccess
        static let warning = ColorSystem.statusWarning
        static let danger = ColorSystem.statusDanger
        static let idle = ColorSystem.statusIdle
    }

    // MARK: - Typography (SF Pro, not SF Rounded)

    /// Semantic typography system. SF Pro (`.default` design) replaces the
    /// previous SF Rounded scale. Sizes and weights are tuned for a pro tool
    /// feel (think Final Cut / Darkroom), not a consumer/health app feel.
    enum Typography {
        /// Large display — run-hero status ("Transferring 248 frames").
        static let display = Font.system(size: 40, weight: .semibold, design: .default)
        /// Section/title headings.
        static let title = Font.system(size: 22, weight: .semibold, design: .default)
        /// Card/panel titles.
        static let cardTitle = Font.system(size: 20, weight: .semibold, design: .default)
        /// Subtitle paragraph copy.
        static let subtitle = Font.system(size: 15, weight: .regular, design: .default)
        /// Default body text.
        static let body = Font.system(size: 13, weight: .regular, design: .default)
        /// Uppercase eyebrow labels.
        static let label = Font.system(size: 12, weight: .medium, design: .default)
        /// Large metric numbers — use with `.monospacedDigit()`.
        static let metric = Font.system(size: 32, weight: .light, design: .default)
        /// Monospaced paths, hashes, console output.
        static let mono = Font.system(size: 12, weight: .regular, design: .monospaced)

        // Legacy aliases
        static let heroTitle = Font.system(size: 34, weight: .semibold, design: .default)
        static let sectionTitle = title
        static let statusValue = Font.system(size: 40, weight: .semibold, design: .default)
        static let metricValue = Font.system(size: 28, weight: .semibold, design: .default)
        static let eyebrow = label
    }

    // MARK: - Surface (legacy; retained for transition)

    enum Surface {
        static let heroGradientStart = Color.mist
        static let heroGradientEnd = Color.cloud
        static let stroke = ColorSystem.hairline
        static let shadowColor = ColorSystem.shadow
    }
}

// MARK: - Dynamic color helper

/// Returns a SwiftUI.Color that resolves differently in light vs dark
/// appearance, without requiring macOS 14's `Color(light:dark:)` initializer.
private func dynamicColor(light: NSColor, dark: NSColor) -> SwiftUI.Color {
    let resolved = NSColor(name: nil) { appearance in
        let match = appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight])
        switch match {
        case .darkAqua, .vibrantDark:
            return dark
        default:
            return light
        }
    }
    return SwiftUI.Color(nsColor: resolved)
}

// MARK: - Darkroom view modifier

extension View {
    /// Applies the canvas background + default ink color that the Darkroom
    /// design language assumes. Use on top-level workspace views.
    func darkroom() -> some View {
        self
            .background {
                DarkroomCanvasBackground()
                    .ignoresSafeArea()
                    // Purely decorative canvas (vignette/texture/grain). Without
                    // this it surfaces as undescribed accessibility groups behind
                    // every workspace — the recurring role=3 "Element has no
                    // description" audit findings.
                    .accessibilityHidden(true)
            }
            .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
    }
}

private struct DarkroomCanvasBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            DesignTokens.ColorSystem.canvas
            ArchiveCanvasVignette(colorScheme: colorScheme)
            ArchiveCanvasTexture(colorScheme: colorScheme)
            if colorScheme == .dark {
                ArchiveCanvasGrain()
            }
        }
    }
}

private struct ArchiveCanvasVignette: View {
    let colorScheme: ColorScheme

    var body: some View {
        GeometryReader { geo in
            let edgeOpacity: Double = colorScheme == .dark ? 0.12 : 0.04
            let maxDimension = max(geo.size.width, geo.size.height)
            RadialGradient(
                colors: [.black.opacity(0), .black.opacity(edgeOpacity)],
                center: .center,
                startRadius: maxDimension * 0.20,
                endRadius: maxDimension * 0.75
            )
        }
        .allowsHitTesting(false)
    }
}

private struct ArchiveCanvasTexture: View {
    let colorScheme: ColorScheme

    var body: some View {
        Canvas { context, size in
            var path = Path()
            let step: CGFloat = 42
            var y: CGFloat = 0
            while y <= size.height {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
                y += step
            }
            let opacity: Double = colorScheme == .dark ? 0.04 : 0.018
            context.stroke(path, with: .color(.white.opacity(opacity)), lineWidth: 0.5)
        }
        .allowsHitTesting(false)
    }
}

/// Sparse, deterministic noise grain rendered only in dark mode.
/// Points are seeded from a fixed RNG so the texture stays stable across redraws.
private struct ArchiveCanvasGrain: View {
    var body: some View {
        Canvas { context, size in
            let points = Self.grainPoints
            for point in points {
                let x = point.x * size.width
                let y = point.y * size.height
                let dot = Path(ellipseIn: CGRect(x: x, y: y, width: 1, height: 1))
                context.fill(dot, with: .color(.white.opacity(0.02)))
            }
        }
        .allowsHitTesting(false)
    }

    /// 1,400 deterministic points in unit space, generated once at first access.
    private static let grainPoints: [CGPoint] = {
        var rng = SeededRandomNumberGenerator(seed: 0x436872_6F6E_6F00) // "Chrono"
        return (0..<1_400).map { _ in
            CGPoint(
                x: CGFloat.random(in: 0..<1, using: &rng),
                y: CGFloat.random(in: 0..<1, using: &rng)
            )
        }
    }()
}

/// Splitmix64-based deterministic RNG — small, dependency-free, good enough
/// for static grain placement.
private struct SeededRandomNumberGenerator: RandomNumberGenerator {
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
