import AppKit
import Foundation

enum UITestScenario: String, CaseIterable {
    case setupIncompleteRun
    case setupReady
    case setupMultiFolder
    case runPreviewReview
    case runPreviewOverAllowance
    case runCopyComplete
    case previewDateConflict
    case healthDashboard
    case watchedSources
    case photosImport
    case historyPopulated
    case profilesPopulated
    case settingsSections
    case settingsLayout
    case settingsPerformance
    case settingsDeduplicate
    case settingsLicense
    case settingsDiagnostics
    case deduplicateReviewWide
    case deduplicateReviewCompact
    case deduplicateReviewSmallestWindow
    case deduplicateReviewLanes
    case guidedFirstRun
    case verifyFindings

    static func current(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> UITestScenario? {
        let rawValue = environment["CHRONOFRAME_UI_TEST_SCENARIO"]
            ?? argumentValue(after: "--chronoframe-ui-test-scenario", in: arguments)
        guard let rawValue else { return nil }
        return UITestScenario(rawValue: rawValue)
    }

    static func isRunningScenario(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> Bool {
        current(environment: environment, arguments: arguments) != nil
    }

    private static func argumentValue(after option: String, in arguments: [String]) -> String? {
        guard let optionIndex = arguments.firstIndex(of: option) else { return nil }
        let valueIndex = arguments.index(after: optionIndex)
        guard valueIndex < arguments.endIndex else { return nil }
        return arguments[valueIndex]
    }

    var opensSettingsOnLaunch: Bool {
        switch self {
        case .profilesPopulated, .settingsSections, .settingsLayout, .settingsPerformance, .settingsDeduplicate, .settingsLicense, .settingsDiagnostics:
            return true
        default:
            return false
        }
    }

    /// Scenarios that exercise the Mac App Store-only allowance presentation.
    /// Their entitlement and ledger are injected by `UITestAppStateFactory`, so
    /// the audit never depends on StoreKit, signing, or a test account.
    var usesMeteredTrialUI: Bool {
        switch self {
        case .runPreviewReview, .runPreviewOverAllowance, .settingsLicense, .deduplicateReviewWide, .deduplicateReviewCompact, .deduplicateReviewSmallestWindow, .deduplicateReviewLanes:
            return true
        default:
            return false
        }
    }

    var preferredMainWindowSize: NSSize {
        switch self {
        case .historyPopulated:
            return NSSize(width: 1360, height: 1200)
        case .setupIncompleteRun, .setupReady, .setupMultiFolder, .runPreviewReview, .runPreviewOverAllowance, .runCopyComplete, .previewDateConflict, .healthDashboard, .watchedSources, .photosImport, .profilesPopulated:
            return NSSize(width: 1360, height: 920)
        case .settingsSections, .settingsLayout, .settingsPerformance, .settingsDeduplicate, .settingsLicense, .settingsDiagnostics:
            return NSSize(width: 1360, height: 920)
        case .deduplicateReviewWide, .deduplicateReviewLanes, .guidedFirstRun, .verifyFindings:
            return NSSize(width: 1180, height: 820)
        case .deduplicateReviewCompact:
            return NSSize(width: Self.mainWindowMinWidth, height: 700)
        case .deduplicateReviewSmallestWindow:
            // What people get at the shipping minimum: side by side, with no room to spare.
            return NSSize(width: DesignTokens.Window.mainMinWidth, height: DesignTokens.Window.mainMinHeight)
        }
    }

    private var preferredSettingsWindowSize: NSSize {
        NSSize(width: 760, height: 900)
    }

    /// Content-height floor for the main window while a scenario runs.
    ///
    /// The shipping floor (`DesignTokens.Window.mainMinHeight`, 700pt) plus the
    /// titlebar and toolbar is taller than the visible area of a small runner
    /// display (the macOS 15 runners), which left the bottom of the window
    /// under the Dock where nothing is hittable. Scenarios lower it so the window can shrink to fit;
    /// every scenario's content scrolls, so nothing is lost.
    static let mainWindowMinHeight: CGFloat = 520

    /// Content-width floor for the main window while a scenario runs.
    ///
    /// Below the shipping floor (`DesignTokens.Window.mainMinWidth`) so that
    /// `deduplicateReviewCompact` still gets the stacked review layout. At the shipping
    /// floor that layout needs a sidebar wider than its default, which a scenario can't set.
    static let mainWindowMinWidth: CGFloat = 900

    /// Overrides the display's visible area, as `WIDTHxHEIGHT` in points, so a
    /// large development display can reproduce a small CI runner's geometry.
    static let visibleSizeOverrideKey = "CHRONOFRAME_UI_TEST_VISIBLE_SIZE"

    /// Forces the app to `light` or `dark` regardless of the machine's appearance, so a
    /// development Mac in dark mode can reproduce a runner's light-mode audit.
    static let appearanceOverrideKey = "CHRONOFRAME_UI_TEST_APPEARANCE"

    /// The content size to ask the window for: the scenario's preferred size,
    /// reduced to whatever fits inside `visible` once the window chrome is
    /// counted. Never below `minimum`, because the hosted view cannot lay out
    /// smaller; an unavoidable overflow is left to the caller.
    static func fittedContentSize(
        preferred: NSSize,
        chrome: NSSize,
        visible: NSSize,
        minimum: NSSize
    ) -> NSSize {
        NSSize(
            width: max(minimum.width, min(preferred.width, visible.width - chrome.width)),
            height: max(minimum.height, min(preferred.height, visible.height - chrome.height))
        )
    }

    /// Moves `frame` the least distance that puts it inside `visible`; a frame
    /// larger than `visible` is pinned to its top-left corner.
    static func frame(_ frame: NSRect, clampedTo visible: NSRect) -> NSRect {
        var origin = frame.origin
        origin.x = max(visible.minX, min(origin.x, visible.maxX - frame.width))
        origin.y = min(visible.maxY - frame.height, max(origin.y, visible.minY))
        return NSRect(origin: origin, size: frame.size)
    }

    static func visibleSizeOverride(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> NSSize? {
        guard let raw = environment[visibleSizeOverrideKey] else { return nil }
        let parts = raw.split(separator: "x").compactMap { Double($0) }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { return nil }
        return NSSize(width: parts[0], height: parts[1])
    }

    static func appearanceOverride(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> NSAppearance.Name? {
        switch environment[appearanceOverrideKey]?.lowercased() {
        case "light": return .aqua
        case "dark": return .darkAqua
        default: return nil
        }
    }

    @MainActor
    static func configureCurrentWindow(for scenario: UITestScenario?, isSettings: Bool = false) {
        guard let scenario else { return }
        DetailsFlakeDiagnosis.install()

        DispatchQueue.main.async {
            if let name = appearanceOverride() {
                NSApp.appearance = NSAppearance(named: name)
            }
            guard let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.last else { return }
            let preferred = isSettings ? scenario.preferredSettingsWindowSize : scenario.preferredMainWindowSize

            // The preferred sizes assume a desktop-class display. On a smaller
            // one (the macOS 15 runners, whose window was placed at x = -168) a fixed-size
            // window spills past the screen edge and under the Dock, and the
            // controls there stop being hittable. Fit it to the visible area.
            let screenVisible = (window.screen ?? NSScreen.main)?.visibleFrame
            let visible: NSRect? = screenVisible.map { area in
                guard let override = visibleSizeOverride() else { return area }
                return NSRect(
                    x: area.minX, y: area.maxY - override.height,
                    width: override.width, height: override.height
                )
            }
            var size = preferred
            if let visible {
                let chrome = NSSize(
                    width: window.frame.width - window.contentRect(forFrameRect: window.frame).width,
                    height: window.frame.height - window.contentRect(forFrameRect: window.frame).height
                )
                size = fittedContentSize(
                    preferred: preferred,
                    chrome: chrome,
                    visible: visible.size,
                    minimum: window.contentMinSize
                )
            }
            window.setContentSize(size)
            window.center()
            if let visible {
                window.setFrame(frame(window.frame, clampedTo: visible), display: true)
            }
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

/// TEMPORARY (removed before review): logs what each click hits in a UI-test run.
@MainActor
enum DetailsFlakeDiagnosis {
    private static var installed = false
    static let variant = ProcessInfo.processInfo.environment["CHRONOFRAME_DIAG_VARIANT"] ?? "group"
    static func note(_ line: String) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("details-diag.log")
        let data = Data("\(Date().timeIntervalSince1970) pid=\(ProcessInfo.processInfo.processIdentifier) \(line)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile(); handle.write(data); try? handle.close()
        } else { try? data.write(to: url) }
    }
    static func install() {
        guard !installed else { return }
        installed = true
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .scrollWheel]) { incoming in
            nonisolated(unsafe) let event = incoming
            MainActor.assumeIsolated {
                guard let window = event.window, let root = window.contentView?.superview ?? window.contentView else {
                    note("\(event.type.rawValue) no window"); return
                }
                let hit = root.hitTest(event.locationInWindow)
                var chain: [String] = []
                var view = hit
                while let current = view, chain.count < 14 {
                    var item = "\(type(of: current))"
                    if item.count > 60 { item = String(item.prefix(60)) }
                    if let clip = current as? NSClipView { item += "[clip origin=\(clip.bounds.origin.y) h=\(clip.bounds.height) doc=\(clip.documentView?.frame.height ?? -1)]" }
                    chain.append(item); view = current.superview
                }
                let dy = event.type == .scrollWheel ? "dy=\(event.scrollingDeltaY) phase=\(event.phase.rawValue)/\(event.momentumPhase.rawValue)" : "click=\(event.clickCount)"
                note("type=\(event.type.rawValue) at=\(event.locationInWindow) key=\(window.isKeyWindow) \(dy) chain=\(chain.joined(separator: " < "))")
            }
            return incoming
        }
    }
}
