import XCTest

final class ChronoframeUITests: XCTestCase {
    private static let settingsWindowIdentifier = "com_apple_SwiftUI_Settings_window"

    private enum Scenario: String, CaseIterable {
        case setupIncompleteRun
        case setupReady
        case setupMultiFolder
        case runPreviewReview
        case runCopyComplete
        case previewDateConflict
        case healthDashboard
        case watchedSources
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
        case deduplicateReviewProtected
        case runPreviewOverAllowance
        case photosImport
        case guidedFirstRun
        case verifyFindings
        case fixCameraClock
        case cameraClockSheet
        case seeEveryFile
        case findAPhoto

        /// The app's name for the state to launch. The camera-clock sheet has none of its
        /// own: it is opened by hand from a preview that has rows to correct.
        var appScenarioName: String {
            self == .fixCameraClock ? "previewDateConflict" : rawValue
        }

        /// A development Mac may have finished onboarding already, which would hide the
        /// guided setup.
        var launchArguments: [String] {
            self == .guidedFirstRun ? ["-didOnboard", "NO"] : []
        }

        var opensSettingsOnLaunch: Bool {
            switch self {
            case .profilesPopulated, .settingsSections, .settingsLayout, .settingsPerformance, .settingsDeduplicate, .settingsLicense, .settingsDiagnostics:
                return true
            default:
                return false
            }
        }
    }

    private struct A11yBaselineEntry: Codable, Sendable {
        let scenario: String
        let auditType: String
        let role: String
        let identifier: String
        let label: String
        let value: String
        let compactDescription: String
        let detailedDescription: String
    }

    private struct A11yAuditFingerprint: Sendable {
        let auditType: String
        let role: String
        let identifier: String
        let label: String
        let value: String
        let compactDescription: String
        let detailedDescription: String
    }

    private enum A11yBaselineLoadError: Error, CustomStringConvertible {
        case missing(URL)
        case decoding(URL, Error)
        case reading(URL, Error)

        var description: String {
            switch self {
            case .missing(let url):
                return "A11yBaseline.json not found at \(url.path)"
            case .decoding(let url, let error):
                return "A11yBaseline.json at \(url.path) could not be decoded: \(error)"
            case .reading(let url, let error):
                return "A11yBaseline.json at \(url.path) could not be read: \(error)"
            }
        }
    }

    private static func baselineURL() -> URL {
        let thisFile = URL(fileURLWithPath: #filePath)
        let uiTestsDir = thisFile.deletingLastPathComponent()
        return uiTestsDir.appendingPathComponent("A11yBaseline.json")
    }

    private static func loadA11yBaselineEntries() throws -> [A11yBaselineEntry] {
        try loadA11yBaselineEntries(from: baselineURL())
    }

    private static func loadA11yBaselineEntries(from baselineURL: URL) throws -> [A11yBaselineEntry] {
        guard FileManager.default.fileExists(atPath: baselineURL.path) else {
            throw A11yBaselineLoadError.missing(baselineURL)
        }

        let data: Data
        do {
            data = try Data(contentsOf: baselineURL)
        } catch {
            throw A11yBaselineLoadError.reading(baselineURL, error)
        }

        do {
            let entries = try JSONDecoder().decode([A11yBaselineEntry].self, from: data)
            NSLog("Successfully loaded %d entries from A11yBaseline.json", entries.count)
            return entries
        } catch let error as A11yBaselineLoadError {
            throw error
        } catch {
            throw A11yBaselineLoadError.decoding(baselineURL, error)
        }
    }

    private struct AccessibilityAuditAllowlistEntry {
        let scenario: Scenario
        let signature: String
    }

    /// The accessibility audit is a hard gate by default. Local exploratory runs
    /// can opt into warn-only mode with
    /// `CHRONOFRAME_A11Y_AUDIT_WARN_ONLY=1`.
    private static var auditFailsBuild: Bool {
        auditFailsBuild(environment: ProcessInfo.processInfo.environment)
    }

    /// Narrow home for unavoidable platform false positives. Keep empty unless a
    /// failure is manually verified as an Apple audit issue rather than app UI.
    /// While this is empty the audit runs as a discovery sweep; adding the first
    /// entry flips the CI path to hard-fail on every non-baselined issue.
    private static let accessibilityAuditAllowlist: [AccessibilityAuditAllowlistEntry] = []

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Runs Apple's built-in accessibility audit against every UI scenario,
    /// catching issues like insufficient contrast, undetectable elements,
    /// too-small hit regions, and missing element descriptions.
    ///
    /// Hard-fails by default; see `accessibilityAuditAllowlist` for verified
    /// platform false positives and `CHRONOFRAME_A11Y_AUDIT_WARN_ONLY` for local
    /// exploratory runs. A complete run also fails on a baseline entry that no
    /// finding matched, so `A11yBaseline.json` can only shrink.
    @available(macOS 14.0, *)
    func testAccessibilityAuditAcrossScenarios() async {
        // Report every finding in one run: stopping at the first hides the rest until
        // it is fixed.
        continueAfterFailure = true
        await MainActor.run {
            let auditFailsBuild = Self.auditFailsBuild
            let baselineEntries: [A11yBaselineEntry]
            do {
                baselineEntries = try Self.loadA11yBaselineEntries()
            } catch {
                let message = "Accessibility audit baseline is unavailable: \(error)"
                if auditFailsBuild {
                    XCTFail(message)
                    return
                }
                NSLog("%@ (continuing in warn-only mode)", message)
                baselineEntries = []
            }

            let auditTypes: XCUIAccessibilityAuditType = [
                .contrast,
                .elementDetection,
                .hitRegion,
                .sufficientElementDescription,
            ]

            var matchedBaselineEntries: Set<Int> = []
            var auditedScenarios: Set<Scenario> = []

            for scenario in Self.requestedAuditScenarios {
                let app = Self.launchApp(scenario)
                guard Self.waitForScenarioReady(scenario, in: app) else {
                    XCTFail("Scenario \(scenario.rawValue) did not reach its audit-ready state")
                    app.terminate()
                    continue
                }
                Self.parkPointerOnTitlebar(for: scenario, in: app)
                let screenCapture = Self.captureScreen()
                Self.logScreenGeometry(screenCapture, scenario: scenario)
                var unmatchedIssues: [String] = []
                var auditThrew = false
                do {
                    let auditWindowFrame = Self.auditWindow(for: scenario, in: app).frame
                    let sheetElementFrames = Self.sheetElementFrames(for: scenario, in: app)
                    try app.performAccessibilityAudit(for: auditTypes) { issue in
                        let logLine = Self.auditLogLine(for: issue, scenario: scenario)
                        NSLog("%@", logLine)
                        // Recorded before any skip below: a finding that is also
                        // clipped or re-measured still shows its entry is in use.
                        matchedBaselineEntries.formUnion(Self.baselineEntryIndices(
                            matching: Self.auditFingerprint(for: issue),
                            scenario: scenario,
                            in: baselineEntries
                        ))
                        // Pixels outside the window are never drawn, so the contrast
                        // audit has nothing to sample and reports a failure for
                        // text that has scrolled below the fold of a short window.
                        if issue.auditType.contains(.contrast),
                           let elementFrame = issue.element?.frame,
                           Self.isClippedByWindow(elementFrame: elementFrame, windowFrame: auditWindowFrame) {
                            NSLog("A11y audit skipped (element clipped by window %@): %@",
                                  NSStringFromRect(auditWindowFrame), logLine)
                            return true
                        }
                        // The audit also reads the window behind an open sheet. That text is
                        // dimmed or covered, and out of reach until the sheet closes.
                        if issue.auditType.contains(.contrast),
                           let elementFrame = issue.element?.frame,
                           Self.isBehindSheet(elementFrame: elementFrame, sheetElementFrames: sheetElementFrames) {
                            NSLog("A11y audit skipped (element is behind the open sheet): %@", logLine)
                            return true
                        }
                        if Self.isAllowedAccessibilityAuditIssue(
                            issue,
                            scenario: scenario,
                            baselineEntries: baselineEntries
                        ) {
                            return true
                        }
                        // Apple's contrast check samples the background itself and is
                        // noisy on some runners: it reported primary ink (about 17:1)
                        // as a failure on the macOS 15 runner. Re-measure the pixels
                        // actually on screen; only a failure that reproduces counts.
                        if issue.auditType.contains(.contrast),
                           let elementFrame = issue.element?.frame,
                           let capture = screenCapture,
                           var ratio = Self.measuredContrastRatio(of: elementFrame, in: capture) {
                            // The first screenshot was taken before the audit began.
                            // Something passing over the text then (a tooltip, a late
                            // redraw) also reads as low contrast, so look again before
                            // calling it a failure.
                            if ratio < Self.minimumTextContrastRatio,
                               let retake = Self.captureScreen(),
                               let second = Self.measuredContrastRatio(of: elementFrame, in: retake) {
                                NSLog("A11y audit measured %.2f:1, then %.2f:1 on a new screenshot: %@",
                                      ratio, second, logLine)
                                ratio = second
                            }
                            let measured = String(format: "%.2f", ratio)
                            if ratio >= Self.minimumTextContrastRatio {
                                NSLog("A11y audit skipped (measured %@:1 from the screen pixels): %@",
                                      measured, logLine)
                                return true
                            }
                            unmatchedIssues.append("\(logLine) | measured \(measured):1 from the screen pixels")
                            return !auditFailsBuild
                        }
                        unmatchedIssues.append(logLine)
                        return !auditFailsBuild
                    }
                } catch {
                    auditThrew = true
                    var message = "Accessibility audit threw for \(scenario.rawValue): \(error)"
                    if !unmatchedIssues.isEmpty {
                        message += "\nUnmatched issue(s):\n\(unmatchedIssues.joined(separator: "\n"))"
                    }
                    if auditFailsBuild {
                        XCTFail(message)
                    } else {
                        NSLog("%@ (suppressed in warn mode)", message)
                    }
                }
                if !auditThrew {
                    auditedScenarios.insert(scenario)
                }
                if !auditThrew, !unmatchedIssues.isEmpty {
                    let message = """
                    Accessibility audit found \(unmatchedIssues.count) unmatched issue(s) for \(scenario.rawValue):
                    \(unmatchedIssues.joined(separator: "\n"))
                    """
                    if auditFailsBuild {
                        XCTFail(message)
                    } else {
                        NSLog("%@ (suppressed in warn mode)", message)
                    }
                }
                app.terminate()
            }

            let staleEntries = Self.staleBaselineEntries(
                baselineEntries,
                matched: matchedBaselineEntries,
                auditedScenarios: auditedScenarios,
                environment: ProcessInfo.processInfo.environment
            )
            if !staleEntries.isEmpty {
                XCTFail(Self.staleBaselineMessage(staleEntries))
            }
        }
    }

    /// The baseline entries no finding matched, once every scenario has been
    /// audited as CI audits it. A partial run proves nothing about an entry, so
    /// it reports none: fewer scenarios, warn-only mode, or a changed
    /// appearance or visible size.
    private static func staleBaselineEntries(
        _ entries: [A11yBaselineEntry],
        matched: Set<Int>,
        auditedScenarios: Set<Scenario>,
        environment: [String: String]
    ) -> [A11yBaselineEntry] {
        guard auditedScenarios == Set(Scenario.allCases),
              auditFailsBuild(environment: environment),
              environment["CHRONOFRAME_UI_TEST_APPEARANCE"] == nil,
              environment["CHRONOFRAME_UI_TEST_VISIBLE_SIZE"] == nil else {
            return []
        }
        return entries.indices.filter { !matched.contains($0) }.map { entries[$0] }
    }

    private static func staleBaselineMessage(_ entries: [A11yBaselineEntry]) -> String {
        let lines = entries.map { entry in
            let target = [entry.identifier, entry.label, entry.value]
                .filter { !$0.isEmpty }
                .joined(separator: " / ")
            return "- [\(entry.scenario)] \(entry.auditType) \(entry.role) \"\(target)\": \(entry.detailedDescription)"
        }
        return """
        \(entries.count) A11yBaseline.json entry(ies) matched no finding in this complete run. Remove them:
        \(lines.joined(separator: "\n"))
        """
    }

    /// WCAG AA for normal-size text.
    private static let minimumTextContrastRatio = 4.5

    private struct ScreenCapture {
        let image: CGImage
        /// Pixels per point.
        let scale: CGFloat
    }

    @MainActor
    private static func captureScreen() -> ScreenCapture? {
        let screenshot = XCUIScreen.main.screenshot()
        guard let image = screenshot.image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let primary = NSScreen.screens.first else { return nil }
        return ScreenCapture(image: image, scale: CGFloat(image.width) / primary.frame.width)
    }

    @MainActor
    private static func logScreenGeometry(_ capture: ScreenCapture?, scenario: Scenario) {
        let screens = NSScreen.screens
            .map { "frame=\(NSStringFromRect($0.frame)) visible=\(NSStringFromRect($0.visibleFrame)) scale=\($0.backingScaleFactor)" }
            .joined(separator: "; ")
        let shot = capture.map { "\($0.image.width)x\($0.image.height)px @\($0.scale)x" } ?? "unavailable"
        NSLog("A11y audit [%@] screens: %@ | screenshot: %@", scenario.rawValue, screens, shot)
    }

    private static func measuredContrastRatio(of elementFrame: CGRect, in capture: ScreenCapture) -> Double? {
        measuredContrastRatio(
            in: capture.image,
            pixelRect: CGRect(
                x: elementFrame.minX * capture.scale, y: elementFrame.minY * capture.scale,
                width: elementFrame.width * capture.scale, height: elementFrame.height * capture.scale
            )
        )
    }

    /// WCAG contrast ratio of the text inside `pixelRect`: the most common colour is
    /// taken as the background, and the pixel that contrasts most with it as the ink.
    /// Anti-aliasing only ever pulls the ink towards the background, so this errs
    /// low, never high. Nil when the rectangle is too small to hold text.
    private static func measuredContrastRatio(in image: CGImage, pixelRect: CGRect) -> Double? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let rect = pixelRect.integral.intersection(bounds)
        guard rect.width >= 4, rect.height >= 4, let crop = image.cropping(to: rect),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let width = crop.width, height = crop.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        func channel(_ value: UInt8) -> Double {
            let c = Double(value) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        func luminance(at offset: Int) -> Double {
            0.2126 * channel(rgba[offset]) + 0.7152 * channel(rgba[offset + 1]) + 0.0722 * channel(rgba[offset + 2])
        }

        var counts: [Int: (count: Int, offset: Int)] = [:]
        for pixel in 0..<(width * height) {
            let offset = pixel * 4
            let key = Int(rgba[offset] >> 3) << 10 | Int(rgba[offset + 1] >> 3) << 5 | Int(rgba[offset + 2] >> 3)
            let entry = counts[key] ?? (0, offset)
            counts[key] = (entry.count + 1, entry.offset)
        }
        guard let background = counts.values.max(by: { $0.count < $1.count }) else { return nil }
        let backgroundLuminance = luminance(at: background.offset)

        var best = 1.0
        for pixel in 0..<(width * height) {
            let l = luminance(at: pixel * 4)
            let ratio = (max(l, backgroundLuminance) + 0.05) / (min(l, backgroundLuminance) + 0.05)
            best = max(best, ratio)
        }
        return best
    }

    private static func solidImage(width: Int, height: Int, paint: (Int, Int) -> (UInt8, UInt8, UInt8)) -> CGImage {
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = paint(x, y)
                let offset = (y * width + x) * 4
                rgba[offset] = r; rgba[offset + 1] = g; rgba[offset + 2] = b
            }
        }
        let provider = CGDataProvider(data: Data(rgba) as CFData)!
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
    }

    func testMeasuredContrastSeparatesReadableFromUnreadableText() throws {
        let whole = CGRect(x: 0, y: 0, width: 60, height: 20)
        // Dark ink on paper: the app's primary ink on its canvas, about 17:1.
        let readable = Self.solidImage(width: 60, height: 20) { x, y in
            (6...9).contains(y) && x > 10 && x < 50 ? (14, 17, 22) : (246, 245, 242)
        }
        XCTAssertGreaterThan(try XCTUnwrap(Self.measuredContrastRatio(in: readable, pixelRect: whole)), 15)

        // Light ink on dark works the same way round.
        let inverted = Self.solidImage(width: 60, height: 20) { x, y in
            (6...9).contains(y) && x > 10 && x < 50 ? (237, 238, 242) : (14, 15, 18)
        }
        XCTAssertGreaterThan(try XCTUnwrap(Self.measuredContrastRatio(in: inverted, pixelRect: whole)), 15)

        // #777 on white is the classic 4.48:1 near miss.
        let faint = Self.solidImage(width: 60, height: 20) { x, y in
            (6...9).contains(y) && x > 10 && x < 50 ? (0x77, 0x77, 0x77) : (255, 255, 255)
        }
        let faintRatio = try XCTUnwrap(Self.measuredContrastRatio(in: faint, pixelRect: whole))
        XCTAssertLessThan(faintRatio, Self.minimumTextContrastRatio)
        XCTAssertGreaterThan(faintRatio, 4.4)

        // A flat region has no text to measure.
        let flat = Self.solidImage(width: 60, height: 20) { _, _ in (246, 245, 242) }
        XCTAssertEqual(try XCTUnwrap(Self.measuredContrastRatio(in: flat, pixelRect: whole)), 1, accuracy: 0.001)

        // Rectangles that are off the image, or too small to hold text, are not measured.
        XCTAssertNil(Self.measuredContrastRatio(in: readable, pixelRect: CGRect(x: 100, y: 100, width: 40, height: 20)))
        XCTAssertNil(Self.measuredContrastRatio(in: readable, pixelRect: CGRect(x: 0, y: 0, width: 2, height: 2)))
    }

    /// Moves the pointer onto the empty titlebar so no card is hovered while the
    /// audit samples pixels. Setup's folder cards scale to 1.015x under the
    /// pointer, which resamples their text and makes the contrast check fail on
    /// whichever card the idle pointer happens to rest on: the Source card in a
    /// tall window, the Destination card in a short one.
    @MainActor
    private static func parkPointerOnTitlebar(for scenario: Scenario, in app: XCUIApplication) {
        let window = auditWindow(for: scenario, in: app)
        guard window.exists else { return }
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
            .withOffset(CGVector(dx: 0, dy: 10))
            .hover()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
    }

    @MainActor
    private static func auditWindow(for scenario: Scenario, in app: XCUIApplication) -> XCUIElement {
        scenario.opensSettingsOnLaunch ? app.windows[settingsWindowIdentifier] : app.windows.firstMatch
    }

    /// Where everything in the scenario's open sheet is; nil when it opens none, or when the
    /// sheet can't be read, so that nothing is skipped.
    @MainActor
    private static func sheetElementFrames(for scenario: Scenario, in app: XCUIApplication) -> [CGRect]? {
        let sheetElement: XCUIElement
        switch scenario {
        case .fixCameraClock, .cameraClockSheet:
            sheetElement = element(identifier: "batchClockSheet", in: app)
        case .seeEveryFile:
            sheetElement = app.sheets.firstMatch
        default:
            return nil
        }
        guard let sheet = try? sheetElement.snapshot() else { return nil }
        func frames(in element: XCUIElementSnapshot) -> [CGRect] {
            [element.frame] + element.children.flatMap(frames)
        }
        let found = frames(in: sheet)
        return found.count > 1 ? found : nil
    }

    /// True when a sheet is open and the element is not one of the sheet's own.
    private static func isBehindSheet(elementFrame: CGRect, sheetElementFrames: [CGRect]?) -> Bool {
        guard let sheetElementFrames else { return false }
        return !sheetElementFrames.contains { frame in
            abs(frame.minX - elementFrame.minX) <= 1 && abs(frame.minY - elementFrame.minY) <= 1
                && abs(frame.width - elementFrame.width) <= 1 && abs(frame.height - elementFrame.height) <= 1
        }
    }

    func testOnlyTextOutsideTheOpenSheetCountsAsBehindIt() {
        let sheet = [CGRect(x: 62, y: 77, width: 900, height: 703), CGRect(x: 367, y: 160, width: 29, height: 15)]
        XCTAssertFalse(Self.isBehindSheet(elementFrame: CGRect(x: 367, y: 160, width: 29, height: 15), sheetElementFrames: sheet))
        XCTAssertTrue(Self.isBehindSheet(elementFrame: CGRect(x: 625, y: 379, width: 51, height: 57), sheetElementFrames: sheet))
        XCTAssertFalse(Self.isBehindSheet(elementFrame: CGRect(x: 625, y: 379, width: 51, height: 57), sheetElementFrames: nil))
    }

    /// True when any part of the element lies outside the window, where nothing
    /// is rendered.
    private static func isClippedByWindow(elementFrame: CGRect, windowFrame: CGRect) -> Bool {
        !windowFrame.insetBy(dx: -1, dy: -1).contains(elementFrame)
    }

    func testClippedElementDetectionComparesAgainstTheWindowFrame() {
        let window = CGRect(x: 0, y: 30, width: 1024, height: 690)
        XCTAssertFalse(Self.isClippedByWindow(elementFrame: CGRect(x: 305, y: 600, width: 78, height: 24), windowFrame: window))
        XCTAssertTrue(Self.isClippedByWindow(elementFrame: CGRect(x: 305, y: 717, width: 78, height: 24), windowFrame: window))
        XCTAssertTrue(Self.isClippedByWindow(elementFrame: CGRect(x: -20, y: 100, width: 78, height: 24), windowFrame: window))
    }

    private static var requestedAuditScenarios: [Scenario] {
        let rawValue = ProcessInfo.processInfo.environment["CHRONOFRAME_A11Y_AUDIT_SCENARIOS"] ?? ""
        let names = rawValue
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !names.isEmpty else {
            return Array(Scenario.allCases)
        }
        let scenarios = names.compactMap(Scenario.init(rawValue:))
        return scenarios.isEmpty ? Array(Scenario.allCases) : scenarios
    }

    func testKeyboardTraversalReachesSetupAndDedupePrimaryActions() async {
        await MainActor.run {
            let setupApp = Self.launchApp(.setupReady)
            setupApp.typeKey(.tab, modifierFlags: [])
            setupApp.typeKey(.tab, modifierFlags: [])
            XCTAssertTrue(Self.hittableButton(identifier: "chooseSourceButton", in: setupApp).exists)
            XCTAssertTrue(Self.hittableButton(identifier: "chooseDestinationButton", in: setupApp).exists)
            XCTAssertTrue(Self.button(identifier: "previewButton", in: setupApp).exists)
            setupApp.terminate()

            let dedupeApp = Self.launchApp(.deduplicateReviewWide)
            XCTAssertTrue(Self.element(identifier: "dedupeReviewClusterList", in: dedupeApp).waitForExistence(timeout: 5))
            dedupeApp.typeKey(.downArrow, modifierFlags: [])
            dedupeApp.typeKey(.rightArrow, modifierFlags: [])
            dedupeApp.typeKey("k", modifierFlags: [])
            dedupeApp.typeKey("d", modifierFlags: [])
            XCTAssertTrue(Self.hittableButton(identifier: "dedupeAcceptClusterSuggestionButton", in: dedupeApp).exists)
            XCTAssertTrue(Self.button(identifier: "dedupeCommitButton", in: dedupeApp).exists)
            dedupeApp.terminate()
        }
    }

    func testAccessibilityAuditGateDefaultsToHardFailAndSupportsWarnOnlyEscapeHatch() {
        XCTAssertTrue(Self.auditFailsBuild(environment: [:]))
        XCTAssertTrue(Self.auditFailsBuild(
            environment: ["CHRONOFRAME_A11Y_AUDIT_WARN_ONLY": "0"]
        ))
        XCTAssertFalse(Self.auditFailsBuild(
            environment: ["CHRONOFRAME_A11Y_AUDIT_WARN_ONLY": "1"]
        ))
    }

    func testAccessibilityAuditBaselineLoadFailsForMissingAndMalformedFilesButAllowsEmptyArray() throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChronoframeA11yBaseline-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let missing = temporaryDirectory.appendingPathComponent("Missing.json")
        XCTAssertThrowsError(try Self.loadA11yBaselineEntries(from: missing))

        let malformed = temporaryDirectory.appendingPathComponent("Malformed.json")
        try Data("not json".utf8).write(to: malformed)
        XCTAssertThrowsError(try Self.loadA11yBaselineEntries(from: malformed))

        let empty = temporaryDirectory.appendingPathComponent("Empty.json")
        try Data("[]".utf8).write(to: empty)
        XCTAssertEqual(try Self.loadA11yBaselineEntries(from: empty).count, 0)
    }

    func testAccessibilityAuditBaselineRatchetNamesOnlyEntriesNoFindingMatched() {
        let used = A11yBaselineEntry(
            scenario: Scenario.setupReady.rawValue,
            auditType: "contrast",
            role: "staticText",
            identifier: "",
            label: "",
            value: "Next",
            compactDescription: "Contrast failed",
            detailedDescription: "Contrast failed for Next"
        )
        let fixed = A11yBaselineEntry(
            scenario: Scenario.healthDashboard.rawValue,
            auditType: "contrast",
            role: "staticText",
            identifier: "",
            label: "",
            value: "Fixed long ago",
            compactDescription: "Contrast failed",
            detailedDescription: "Contrast failed for Fixed long ago"
        )
        let entries = [used, fixed]
        let finding = A11yAuditFingerprint(
            auditType: "contrast",
            role: "staticText",
            identifier: "",
            label: "",
            value: "Next",
            compactDescription: "Contrast failed",
            detailedDescription: "Contrast failed for Next"
        )

        XCTAssertEqual(Self.baselineEntryIndices(matching: finding, scenario: .setupReady, in: entries), [0])
        XCTAssertEqual(Self.baselineEntryIndices(matching: finding, scenario: .historyPopulated, in: entries), [])

        let everyScenario = Set(Scenario.allCases)
        func stale(audited: Set<Scenario>, environment: [String: String]) -> [String] {
            Self.staleBaselineEntries(entries, matched: [0], auditedScenarios: audited, environment: environment)
                .map(\.value)
        }
        XCTAssertEqual(stale(audited: everyScenario, environment: [:]), ["Fixed long ago"])
        XCTAssertEqual(stale(audited: [.setupReady], environment: [:]), [])
        XCTAssertEqual(stale(audited: everyScenario.subtracting([.healthDashboard]), environment: [:]), [])
        XCTAssertEqual(stale(audited: everyScenario, environment: ["CHRONOFRAME_A11Y_AUDIT_WARN_ONLY": "1"]), [])
        XCTAssertEqual(stale(audited: everyScenario, environment: ["CHRONOFRAME_UI_TEST_APPEARANCE": "dark"]), [])
        XCTAssertEqual(stale(audited: everyScenario, environment: ["CHRONOFRAME_UI_TEST_VISIBLE_SIZE": "1024x720"]), [])
    }

    func testAccessibilityAuditBaselineRequiresExactScenarioAndSpecificFingerprint() {
        let entry = A11yBaselineEntry(
            scenario: Scenario.setupReady.rawValue,
            auditType: "contrast",
            role: "staticText",
            identifier: "runIdleOnboardingCard",
            label: "",
            value: "",
            compactDescription: "Contrast failed",
            detailedDescription: "Contrast failed for HOW IT WORKS"
        )
        let matching = A11yAuditFingerprint(
            auditType: "contrast",
            role: "staticText",
            identifier: "runIdleOnboardingCard",
            label: "",
            value: "",
            compactDescription: "Contrast failed",
            detailedDescription: "Contrast failed for HOW IT WORKS"
        )

        XCTAssertTrue(Self.isAllowedAccessibilityAuditIssue(
            matching,
            scenario: .setupReady,
            baselineEntries: [entry]
        ))

        let sameIdentifierDifferentIssue = A11yAuditFingerprint(
            auditType: "contrast",
            role: "staticText",
            identifier: "runIdleOnboardingCard",
            label: "",
            value: "",
            compactDescription: "Contrast failed",
            detailedDescription: "Contrast failed for A different label"
        )
        XCTAssertFalse(Self.isAllowedAccessibilityAuditIssue(
            sameIdentifierDifferentIssue,
            scenario: .setupReady,
            baselineEntries: [entry]
        ))

        XCTAssertFalse(Self.isAllowedAccessibilityAuditIssue(
            matching,
            scenario: .setupIncompleteRun,
            baselineEntries: [entry]
        ))
    }

    func testStaticTextContrastIsNotAutoAllowedWithoutMatchingBaseline() {
        let issue = A11yAuditFingerprint(
            auditType: "contrast",
            role: "staticText",
            identifier: "newLabel",
            label: "New label",
            value: "",
            compactDescription: "Contrast failed",
            detailedDescription: "Contrast failed for New label"
        )

        XCTAssertFalse(Self.isAllowedAccessibilityAuditIssue(
            issue,
            scenario: .setupReady,
            baselineEntries: []
        ))
    }

    func testAppOwnedStaticTextContrastFindingsAreNotBypassed() {
        let tickerIssue = A11yAuditFingerprint(
            auditType: "contrast",
            role: "staticText",
            identifier: "",
            label: "",
            value: "discovered: 72, planned: 42, copied: 0, already there: 29, duplicates: 7, issues: 1",
            compactDescription: "Contrast failed",
            detailedDescription: "Contrast failed for discovered: 72, planned: 42, copied: 0, already there: 29, duplicates: 7, issues: 1"
        )
        XCTAssertFalse(Self.isAllowedAccessibilityAuditIssue(
            tickerIssue,
            scenario: .runPreviewReview,
            baselineEntries: []
        ))
        XCTAssertFalse(Self.isAllowedAccessibilityAuditIssue(
            tickerIssue,
            scenario: .setupReady,
            baselineEntries: []
        ))

        let unrelatedStaticText = A11yAuditFingerprint(
            auditType: "contrast",
            role: "staticText",
            identifier: "",
            label: "",
            value: "ready: 1",
            compactDescription: "Contrast failed",
            detailedDescription: "Contrast failed for ready: 1"
        )
        XCTAssertFalse(Self.isAllowedAccessibilityAuditIssue(
            unrelatedStaticText,
            scenario: .runPreviewReview,
            baselineEntries: []
        ))

        let historyHeaderCount = A11yAuditFingerprint(
            auditType: "contrast",
            role: "staticText",
            identifier: "",
            label: "",
            value: "2 artifacts · 1 reusable sources.",
            compactDescription: "Contrast failed",
            detailedDescription: "Contrast failed for 2 artifacts · 1 reusable sources."
        )
        XCTAssertFalse(Self.isAllowedAccessibilityAuditIssue(
            historyHeaderCount,
            scenario: .historyPopulated,
            baselineEntries: []
        ))
        XCTAssertFalse(Self.isAllowedAccessibilityAuditIssue(
            historyHeaderCount,
            scenario: .setupReady,
            baselineEntries: []
        ))
    }

    func testBaselineMatchingNormalizesLocalizedTimestampSpacing() {
        let entry = A11yBaselineEntry(
            scenario: Scenario.historyPopulated.rawValue,
            auditType: "contrast",
            role: "staticText",
            identifier: "",
            label: "",
            value: "12:00 AM",
            compactDescription: "Contrast failed",
            detailedDescription: "Contrast failed for 12:00 AM"
        )
        let ciIssue = A11yAuditFingerprint(
            auditType: "contrast",
            role: "staticText",
            identifier: "",
            label: "",
            value: "12:00\u{202F}AM",
            compactDescription: "Contrast failed",
            detailedDescription: "Contrast failed for 12:00\u{202F}AM"
        )

        XCTAssertTrue(Self.isAllowedAccessibilityAuditIssue(
            ciIssue,
            scenario: .historyPopulated,
            baselineEntries: [entry]
        ))
        XCTAssertFalse(Self.isAllowedAccessibilityAuditIssue(
            ciIssue,
            scenario: .setupReady,
            baselineEntries: [entry]
        ))
    }

    func testSystemOwnedAccessibilityAuditFindingsAreBypassedNarrowly() {
        let touchBar = A11yAuditFingerprint(
            auditType: "sufficientElementDescription",
            role: "touchBar",
            identifier: "",
            label: "",
            value: "",
            compactDescription: "Element has no description",
            detailedDescription: "This element is missing useful accessibility information."
        )
        XCTAssertTrue(Self.isAllowedAccessibilityAuditIssue(
            touchBar,
            scenario: .setupReady,
            baselineEntries: []
        ))

        let emojiPicker = A11yAuditFingerprint(
            auditType: "sufficientElementDescription",
            role: "role_14",
            identifier: "",
            label: "emoji & symbols",
            value: "",
            compactDescription: "Element has no description",
            detailedDescription: "This element is missing useful accessibility information."
        )
        XCTAssertTrue(Self.isAllowedAccessibilityAuditIssue(
            emojiPicker,
            scenario: .profilesPopulated,
            baselineEntries: []
        ))

        let settingsTitlebarText = A11yAuditFingerprint(
            auditType: "contrast",
            role: "staticText",
            identifier: "",
            label: "",
            value: "Settings",
            compactDescription: "Contrast failed",
            detailedDescription: "Contrast failed for Settings"
        )
        XCTAssertTrue(Self.isAllowedAccessibilityAuditIssue(
            settingsTitlebarText,
            scenario: .settingsSections,
            baselineEntries: []
        ))

        let settingsTitlebarLabelText = A11yAuditFingerprint(
            auditType: "contrast",
            role: "staticText",
            identifier: "",
            label: "Settings",
            value: "",
            compactDescription: "Contrast failed",
            detailedDescription: "Contrast failed for Settings"
        )
        XCTAssertTrue(Self.isAllowedAccessibilityAuditIssue(
            settingsTitlebarLabelText,
            scenario: .settingsSections,
            baselineEntries: []
        ))
        XCTAssertFalse(Self.isAllowedAccessibilityAuditIssue(
            settingsTitlebarLabelText,
            scenario: .setupReady,
            baselineEntries: []
        ))

        let appTitlebarText = A11yAuditFingerprint(
            auditType: "contrast",
            role: "staticText",
            identifier: "",
            label: "",
            value: "Chronoframe",
            compactDescription: "Contrast failed",
            detailedDescription: "Contrast failed for Chronoframe"
        )
        XCTAssertTrue(Self.isAllowedAccessibilityAuditIssue(
            appTitlebarText,
            scenario: .deduplicateReviewWide,
            baselineEntries: []
        ))
        XCTAssertFalse(Self.isAllowedAccessibilityAuditIssue(
            appTitlebarText,
            scenario: .setupReady,
            baselineEntries: []
        ))

        let appMenu = A11yAuditFingerprint(
            auditType: "sufficientElementDescription",
            role: "role_14",
            identifier: "",
            label: "Actions for folder",
            value: "",
            compactDescription: "Element has no description",
            detailedDescription: "This element is missing useful accessibility information."
        )
        XCTAssertFalse(Self.isAllowedAccessibilityAuditIssue(
            appMenu,
            scenario: .historyPopulated,
            baselineEntries: []
        ))
    }

    // Regression coverage for BASH-06's review finding: a toolbar-title false
    // positive must be matched exactly, not by substring, so a genuine contrast
    // regression on unrelated app-authored text sharing a word (e.g. "Library
    // Health" / "Healthy" on healthDashboard) is never silently swallowed.
    func testToolbarTitleFalsePositivesAreMatchedExactlyNotBySubstring() {
        func toolbarTitleIssue(_ title: String) -> A11yAuditFingerprint {
            A11yAuditFingerprint(
                auditType: "contrast",
                role: "staticText",
                identifier: "",
                label: "",
                value: title,
                compactDescription: "Contrast failed",
                detailedDescription: "Contrast failed for \(title)"
            )
        }

        let expectations: [(Scenario, String)] = [
            (.setupIncompleteRun, "Preview & Copy"),
            (.runPreviewReview, "Preview & Copy"),
            (.runCopyComplete, "Preview & Copy"),
            (.setupReady, "Choose Folders"),
            (.setupMultiFolder, "Choose Folders"),
            (.healthDashboard, "Health"),
            (.watchedSources, "Watched Folders"),
            (.deduplicateReviewWide, "Deduplicate"),
            (.deduplicateReviewCompact, "Deduplicate"),
            (.historyPopulated, "History")
        ]
        for (scenario, title) in expectations {
            XCTAssertTrue(Self.isAllowedAccessibilityAuditIssue(
                toolbarTitleIssue(title),
                scenario: scenario,
                baselineEntries: []
            ), "\(title) toolbar title should be bypassed on \(scenario)")
        }

        // A different scenario's toolbar title must not leak across scenarios.
        XCTAssertFalse(Self.isAllowedAccessibilityAuditIssue(
            toolbarTitleIssue("Choose Folders"),
            scenario: .healthDashboard,
            baselineEntries: []
        ))

        // The healthDashboard scenario renders "Library Health" (card title) and
        // "Healthy" (legend) as real app-authored text alongside the "Health"
        // toolbar title. A substring match would incorrectly bypass contrast
        // regressions on these — they must still hard-fail.
        XCTAssertFalse(Self.isAllowedAccessibilityAuditIssue(
            toolbarTitleIssue("Library Health"),
            scenario: .healthDashboard,
            baselineEntries: []
        ))
        XCTAssertFalse(Self.isAllowedAccessibilityAuditIssue(
            toolbarTitleIssue("Healthy"),
            scenario: .healthDashboard,
            baselineEntries: []
        ))
    }

    // Regression coverage for a second BASH-06 review finding: the setupReady
    // scenario's DetailHeroCard renders a "Choose Folders" title (SetupSectionViews.swift)
    // that is textually identical to the window's ".navigationTitle(\"Choose Folders\")".
    // Matching by exact text alone (rather than substring) does not disambiguate
    // two elements with the *same* text, so the hero card title now carries a
    // non-empty accessibilityIdentifier (AccessibilityIdentifiers.setupHeroTitle
    // in the app target, "setupHeroTitle" here) specifically so its audit
    // fingerprint no longer satisfies the toolbar-title bypass's
    // `identifier.isEmpty` precondition — a genuine contrast regression on that
    // card title must still hard-fail.
    func testSetupHeroCardTitleIsNotBypassedAsToolbarTitleFalsePositive() {
        let heroCardTitleIssue = A11yAuditFingerprint(
            auditType: "contrast",
            role: "staticText",
            identifier: "setupHeroTitle",
            label: "",
            value: "Choose Folders",
            compactDescription: "Contrast failed",
            detailedDescription: "Contrast failed for Choose Folders"
        )
        XCTAssertFalse(Self.isAllowedAccessibilityAuditIssue(
            heroCardTitleIssue,
            scenario: .setupReady,
            baselineEntries: []
        ), "The hero card's \"Choose Folders\" title must not be bypassed by the toolbar-title exception now that it carries its own accessibility identifier")
    }

    // Same for the Watched Folders heading, which repeats the window's title.
    func testWatchedFoldersHeadingIsNotBypassedAsToolbarTitleFalsePositive() {
        XCTAssertFalse(Self.isAllowedAccessibilityAuditIssue(
            A11yAuditFingerprint(
                auditType: "contrast",
                role: "staticText",
                identifier: "watchedSourcesTitle",
                label: "",
                value: "Watched Folders",
                compactDescription: "Contrast failed",
                detailedDescription: "Contrast failed for Watched Folders"
            ),
            scenario: .watchedSources,
            baselineEntries: []
        ))
    }

    func testUnlabeledSwiftUILayoutWrapperFindingsAreBypassedNarrowly() {
        let layoutGroup = A11yAuditFingerprint(
            auditType: "sufficientElementDescription",
            role: "window",
            identifier: "",
            label: "",
            value: "",
            compactDescription: "Element has no description",
            detailedDescription: "This element is missing useful accessibility information."
        )
        XCTAssertTrue(Self.isAllowedAccessibilityAuditIssue(
            layoutGroup,
            scenario: .runPreviewReview,
            baselineEntries: []
        ))

        let layoutOther = A11yAuditFingerprint(
            auditType: "sufficientElementDescription",
            role: "application",
            identifier: "",
            label: "",
            value: "",
            compactDescription: "Element has no description",
            detailedDescription: "This element is missing useful accessibility information."
        )
        XCTAssertTrue(Self.isAllowedAccessibilityAuditIssue(
            layoutOther,
            scenario: .healthDashboard,
            baselineEntries: []
        ))

        let labeledWindow = A11yAuditFingerprint(
            auditType: "sufficientElementDescription",
            role: "window",
            identifier: "",
            label: "Preferences",
            value: "",
            compactDescription: "Element has no description",
            detailedDescription: "This element is missing useful accessibility information."
        )
        XCTAssertFalse(Self.isAllowedAccessibilityAuditIssue(
            labeledWindow,
            scenario: .runPreviewReview,
            baselineEntries: []
        ))

        let contrastIssue = A11yAuditFingerprint(
            auditType: "contrast",
            role: "window",
            identifier: "",
            label: "",
            value: "",
            compactDescription: "Contrast failed",
            detailedDescription: "Contrast failed for Choose Folders"
        )
        XCTAssertFalse(Self.isAllowedAccessibilityAuditIssue(
            contrastIssue,
            scenario: .setupReady,
            baselineEntries: []
        ))
    }

    func testAccessibilityAuditAllowlistMatchesScenarioAndSignatureOnly() {
        let allowlist = [
            AccessibilityAuditAllowlistEntry(
                scenario: .setupReady,
                signature: "known platform issue"
            )
        ]
        XCTAssertTrue(Self.isAllowedAccessibilityAuditIssue(
            "A known platform issue from XCTest",
            scenario: .setupReady,
            allowlist: allowlist
        ))
        XCTAssertFalse(Self.isAllowedAccessibilityAuditIssue(
            "A known platform issue from XCTest",
            scenario: .deduplicateReviewWide,
            allowlist: allowlist
        ))
        XCTAssertFalse(Self.isAllowedAccessibilityAuditIssue(
            "A missing label regression",
            scenario: .setupReady,
            allowlist: allowlist
        ))
    }

    func testSetupReadyScenarioRendersHeroReadinessAndPrimaryCta() async {
        await MainActor.run {
            let app = Self.launchApp(.setupReady)

            XCTAssertTrue(app.staticTexts["1. Folders to organize"].waitForExistence(timeout: 5))
            XCTAssertFalse(
                Self.element(identifier: "organizeNextActionBanner", in: app).exists,
                "Setup-ready top chrome must not show the next-action banner"
            )
            XCTAssertTrue(app.buttons["previewButton"].exists)
            XCTAssertTrue(app.staticTexts["2. Destination"].exists)
            // On a short screen (the hosted runner) the window is fitted to the visible area
            // and these sit below the fold, so bring each into view before checking it.
            for identifier in ["chooseSourceButton", "chooseDestinationButton"] {
                let button = Self.button(identifier: identifier, in: app)
                XCTAssertTrue(Self.scrollIntoView(button, in: app), "\(identifier) should scroll into view")
                XCTAssertTrue(Self.hittableButton(identifier: identifier, in: app).isHittable, "\(identifier) should be hittable")
            }
            XCTAssertTrue(app.staticTexts["3. Preview"].exists)
            // Profiles are earned complexity: the scenario seeds none, so the
            // saved-setup section must stay hidden for this first-run state.
            XCTAssertFalse(app.staticTexts["Profiles"].exists)
            // The trust details live behind a single collapsed disclosure.
            XCTAssertTrue(Self.element(identifier: "setupSafetyDetailsDisclosure", in: app).exists)
            let safetyTriangle = app.disclosureTriangles.firstMatch
            XCTAssertTrue(Self.scrollIntoView(safetyTriangle, in: app), "Safety details should be scrollable into view")
            XCTAssertTrue(Self.waitUntilFrameSettles(safetyTriangle), "Safety details should stop moving")
            let checklistTitle = app.staticTexts["Before you start"]
            XCTAssertFalse(checklistTitle.exists, "Safety details should start closed")
            // Only the triangle itself opens this one. Its element spans the whole
            // row and starts left of what is drawn, so take x from the heading,
            // which shares the triangle's leading edge.
            let headingFrame = app.staticTexts["3. Preview"].frame
            let rowFrame = safetyTriangle.frame
            safetyTriangle.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: headingFrame.minX + 4 - rowFrame.minX, dy: rowFrame.height / 2)).click()
            XCTAssertTrue(checklistTitle.waitForExistence(timeout: 5), "Safety details should open on one click")
        }
    }

    func testRunPreviewReviewScenarioShowsTransferArtifactsAndTabs() async {
        await MainActor.run {
            let app = Self.launchApp(.runPreviewReview)

            XCTAssertTrue(Self.button(identifier: "startTransferFromPreviewButton", in: app).waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["startTransferFromPreviewButton"].exists)
            // D-CLP-10/11: the hero carries the one action; the toolbar and Setup no longer start a copy.
            XCTAssertFalse(app.buttons["transferButton"].exists)
            XCTAssertFalse(app.toolbars.buttons["Transfer"].exists)
            XCTAssertFalse(app.toolbars.buttons["Preview"].exists)
            // FRX C-25: on a ready preview the report and log panels sit behind a collapsed Details disclosure.
            let details = Self.element(identifier: "runDetailsDisclosure", in: app)
            XCTAssertTrue(details.waitForExistence(timeout: 5))
            let detailsTriangle = details.disclosureTriangles.firstMatch
            XCTAssertTrue(detailsTriangle.waitForExistence(timeout: 5))
            // The disclosure sits under the photos and the folder picture, which
            // lay out after the window appears and can leave it below the fold or
            // still moving. Bring it on screen and let it settle before clicking.
            XCTAssertTrue(Self.scrollIntoView(detailsTriangle, in: app), "Details disclosure should be scrollable into view")
            XCTAssertTrue(Self.waitUntilFrameSettles(detailsTriangle), "Details disclosure should stop moving")
            let openDestination = Self.button(identifier: "openDestinationButton", in: app)
            XCTAssertTrue(
                Self.expandDisclosure(detailsTriangle, revealing: openDestination),
                "Details disclosure should open and show the destination button"
            )
            XCTAssertTrue(app.buttons["openDestinationButton"].exists)
            XCTAssertTrue(app.descendants(matching: .any)["runWorkspaceTabs"].exists)
            XCTAssertTrue(app.staticTexts["Reports and Logs"].exists)
        }
    }

    @MainActor
    func testPreviewDateConflictRowShowsAlternativeAndSavesScreenshot() {
        let app = Self.launchApp(.previewDateConflict)
        let reviewTab = app.radioButtons["Review (1)"]
        XCTAssertTrue(reviewTab.waitForExistence(timeout: 10))
        reviewTab.click()
        let runScrollView = app.scrollViews.firstMatch
        XCTAssertTrue(runScrollView.exists)
        runScrollView.scroll(byDeltaX: 0, deltaY: -700)
        let alternative = Self.element(identifier: "previewReviewUseAlternativeDate", in: app)
        XCTAssertTrue(alternative.waitForExistence(timeout: 10), app.debugDescription)
        let dateComparison = app.staticTexts.containing(
            NSPredicate(format: "value CONTAINS %@", "Chosen date Photo Metadata")
        ).firstMatch
        XCTAssertTrue(dateComparison.exists, app.debugDescription)
        let dateComparisonValue = dateComparison.value as? String ?? ""
        XCTAssertTrue(dateComparisonValue.contains("Jan 1, 2000"), "Date comparison value: \(dateComparisonValue)")
        XCTAssertTrue(dateComparisonValue.contains("Alternative date Filename, Jul 14, 2019"))
        XCTAssertTrue(alternative.label.contains("Filename"))
        XCTAssertTrue(alternative.label.contains("Jul 14, 2019"))
        let keep = Self.element(identifier: "previewReviewKeepDate", in: app)
        XCTAssertTrue(keep.exists, app.debugDescription)
        XCTAssertTrue(keep.label.contains("Keep Photo Metadata date"), "Keep label: \(keep.label)")
        XCTAssertTrue(keep.label.contains("Jan 1, 2000"), "Keep label: \(keep.label)")

        let screenshot = app.windows.firstMatch.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "Preview row with conflicting capture dates"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testHistoryScenarioShowsArchiveSearchAndArtifactActions() async {
        await MainActor.run {
            let app = Self.launchApp(.historyPopulated)

            XCTAssertTrue(app.staticTexts["Reusable Folders"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.searchFields.firstMatch.exists)
            XCTAssertTrue(app.descendants(matching: .any)["historyFilterControl"].exists)
            XCTAssertTrue(app.buttons["useHistoricalSourceButton"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["Reports and Logs"].exists)
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Open")).firstMatch.exists)
        }
    }

    @MainActor
    func testLargeReceiptRendersBoundedRowsAndRemainsDismissible() {
        let app = Self.launchApp(.historyPopulated, additionalEnvironment: ["CHRONOFRAME_UI_TEST_LARGE_RECEIPT": "1"])
        defer { app.terminate() }
        let open = app.buttons["Open Audit Receipt"]
        XCTAssertTrue(Self.scrollIntoView(open, in: app))
        open.click()
        let count = app.staticTexts["receiptFileCount"]
        XCTAssertTrue(count.waitForExistence(timeout: 10), "A 10,000-item receipt must load without stalling the window")
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "receiptRow-"))
        XCTAssertGreaterThan(rows.count, 0)
        XCTAssertLessThan(rows.count, 100, "Only a bounded visible portion of the receipt should be rendered")
        let close = app.buttons["receiptCloseButton"]
        XCTAssertTrue(close.isHittable)
        let proof = XCTAttachment(screenshot: app.screenshot())
        proof.name = "Large receipt renders visible rows"
        proof.lifetime = .keepAlways
        self.add(proof)
        close.click()
        XCTAssertTrue(open.waitForExistence(timeout: 5))
    }

    func testTimelineSelectionUpdatesPreview() async {
        await MainActor.run {
            let app = Self.launchApp(.runPreviewReview)

            let timeline = Self.element(identifier: "InteractiveTimeline", in: app)
            XCTAssertTrue(timeline.waitForExistence(timeout: 5), "Timeline should render in run preview")

            // A click lands on the timeline's centre, so it has to be on screen.
            XCTAssertTrue(Self.scrollIntoView(timeline, in: app), "Timeline should be scrollable into view")

            // The preview selects its newest month on arrival, so the first step is
            // to see that month, and the second to choose a different one.
            //
            // The selected month is read from the drawer under the timeline, which
            // is the preview a person sees. The timeline's own accessibility value
            // says the same, but SwiftUI publishes it as the element's value
            // description, which XCTest cannot read (`value` comes back empty).
            let newestMonth = Self.timelineSelectionTitle("April 2026: 24 photos and videos", in: app)
            let earlierMonth = Self.timelineSelectionTitle("March 2026: 18 photos and videos", in: app)
            XCTAssertTrue(
                newestMonth.waitForExistence(timeout: 5),
                "The newest month should be selected by default. \(app.debugDescription)"
            )
            XCTAssertFalse(earlierMonth.exists, "Only the newest month should be shown on arrival")

            Self.selectTimelineBucket(timeline, atNormalizedX: 0.25)
            XCTAssertTrue(
                earlierMonth.waitForExistence(timeout: 5),
                "Choosing the earlier month should show that month. \(app.debugDescription)"
            )
            XCTAssertFalse(newestMonth.exists, "The newest month should no longer be shown once another is chosen")

            let clearButton = Self.button(identifier: "ClearTimelineSelectionButton", in: app)
            XCTAssertTrue(clearButton.waitForExistence(timeout: 5), "Clear Selection button should be present while a month is selected")

            // The selection drawer opens below the timeline, which can sit at
            // the bottom of the window; scroll it into view as a user would.
            XCTAssertTrue(
                Self.scrollIntoView(clearButton, in: app),
                "Clear Selection button should be scrollable into view"
            )
            Self.coordinateClick(clearButton)
            XCTAssertFalse(clearButton.exists, "Clear Selection button should disappear after clearing selection")
            XCTAssertFalse(
                newestMonth.exists || earlierMonth.exists,
                "Clearing should leave no month selected"
            )

            app.terminate()
        }
    }

    func testHistoryTimelineSelectionFiltersEntries() async {
        await MainActor.run {
            let app = Self.launchApp(.historyPopulated)

            let timeline = Self.element(identifier: "InteractiveTimeline", in: app)
            XCTAssertTrue(timeline.waitForExistence(timeout: 5), "Timeline should render in run history")

            let clearFilterButton = Self.button(identifier: "ClearTimelineFilterButton", in: app)
            XCTAssertFalse(clearFilterButton.exists, "Clear Timeline Filter button should not be present initially")

            XCTAssertTrue(Self.scrollIntoView(timeline, in: app), "Timeline should be scrollable into view")
            Self.selectTimelineBucket(timeline, atNormalizedX: 0.8)

            XCTAssertTrue(clearFilterButton.waitForExistence(timeout: 5), "Clear Timeline Filter button should appear after selecting a bucket")

            XCTAssertTrue(
                Self.scrollIntoView(clearFilterButton, in: app),
                "Clear Timeline Filter button should be scrollable into view"
            )
            Self.coordinateClick(clearFilterButton)
            XCTAssertFalse(clearFilterButton.exists, "Clear Timeline Filter button should disappear after clearing filter")

            app.terminate()
        }
    }

    func testProfilesScenarioShowsActiveProfileAndUseAction() async {
        await MainActor.run {
            let app = Self.launchApp(.profilesPopulated)

            XCTAssertTrue(app.windows[Self.settingsWindowIdentifier].waitForExistence(timeout: 5))
            XCTAssertTrue(app.descendants(matching: .any)["profileName-Meridian Travel"].exists)
            XCTAssertTrue(app.descendants(matching: .any)["activeProfileBadge"].exists)
            XCTAssertTrue(app.buttons["Open in Choose Folders"].exists)
            XCTAssertTrue(app.staticTexts["Saved Profiles"].exists)
            XCTAssertTrue(app.buttons["Save"].exists)
        }
    }

    func testSettingsScenarioOpensSectionedSettingsWindow() async {
        await MainActor.run {
            let app = Self.launchApp(.settingsSections)

            XCTAssertTrue(app.windows[Self.settingsWindowIdentifier].waitForExistence(timeout: 5))
            Self.selectSettingsTab(named: "Performance", in: app)
            XCTAssertTrue(app.staticTexts["Safety"].waitForExistence(timeout: 5))
            Self.selectSettingsTab(named: "Diagnostics", in: app)
            XCTAssertTrue(app.staticTexts["Log Buffer"].waitForExistence(timeout: 5))
        }
    }

    func testLicenseOffersPurchaseBeforeAllowanceRunsOut() async throws {
        try await MainActor.run {
            let app = Self.launchApp(.settingsLicense)
            defer { app.terminate() }
            XCTAssertTrue(app.staticTexts["380 of 500 left"].waitForExistence(timeout: 5))
            let unlock = Self.button(identifier: "license.unlock", in: app)
            XCTAssertTrue(unlock.waitForExistence(timeout: 5))
            unlock.click()
            let buy = Self.button(identifier: "unlockSheet.buy", in: app)
            XCTAssertTrue(buy.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(buy.label.contains("£14.99"), buy.label)
            XCTAssertTrue(Self.button(identifier: "unlockSheet.restore", in: app).exists)
            XCTAssertFalse(app.staticTexts["Reorganize is available once Chronoframe is unlocked. Nothing was changed."].exists)
            let attachment = XCTAttachment(screenshot: app.windows[Self.settingsWindowIdentifier].screenshot())
            attachment.name = "License voluntary purchase with localized price"
            attachment.lifetime = .keepAlways
            XCTContext.runActivity(named: "License voluntary purchase") { $0.add(attachment) }
            try app.performAccessibilityAudit(for: [.contrast, .elementDetection, .sufficientElementDescription]) { issue in
                NSLog("%@", Self.auditLogLine(for: issue, scenario: .settingsLicense))
                // Audit the active purchase sheet. macOS also reports the
                // dimmed License page and native hosting groups behind it;
                // that page has its own settingsLicense scenario audit.
                // Unidentified issues and every issue inside the sheet fail.
                if let element = issue.element,
                   !app.sheets.firstMatch.frame.contains(element.frame) {
                    return true
                }
                // The sheet's native NSHostingView wrapper also has no label;
                // its labeled SwiftUI container and controls are its children.
                if issue.auditType == .sufficientElementDescription,
                   let element = issue.element, element.elementType == .group,
                   element.identifier.isEmpty, element.label.isEmpty,
                   element.frame == app.sheets.firstMatch.frame {
                    return true
                }
                return false
            }
            buy.click()
            XCTAssertTrue(app.staticTexts["Unlocked"].waitForExistence(timeout: 5))
            XCTAssertFalse(Self.button(identifier: "license.unlock", in: app).exists)
        }
    }

    func testLicensePurchaseCancellationAndRestore() async {
        await MainActor.run {
            let app = Self.launchApp(.settingsLicense, additionalEnvironment: ["CHRONOFRAME_UI_TEST_CANCEL_PURCHASE": "1"])
            defer { app.terminate() }
            let unlock = Self.button(identifier: "license.unlock", in: app)
            XCTAssertTrue(unlock.waitForExistence(timeout: 5))
            unlock.click()
            let buy = Self.button(identifier: "unlockSheet.buy", in: app)
            XCTAssertTrue(buy.waitForExistence(timeout: 5))
            buy.click()
            XCTAssertTrue(Self.button(identifier: "unlockSheet.dismiss", in: app).exists)
            Self.button(identifier: "unlockSheet.dismiss", in: app).click()
            XCTAssertTrue(app.staticTexts["380 of 500 left"].waitForExistence(timeout: 5))
            Self.button(identifier: "license.restore", in: app).click()
            XCTAssertTrue(app.staticTexts["Unlocked"].waitForExistence(timeout: 5))
        }
    }

    func testLicenseUnavailableProductOffersRetryAndRestore() async {
        await MainActor.run {
            let app = Self.launchApp(.settingsLicense, additionalEnvironment: ["CHRONOFRAME_UI_TEST_MISSING_PRODUCT": "1"])
            defer { app.terminate() }
            let unlock = Self.button(identifier: "license.unlock", in: app)
            XCTAssertTrue(unlock.waitForExistence(timeout: 5))
            unlock.click()
            XCTAssertTrue(Self.button(identifier: "unlockSheet.retry", in: app).waitForExistence(timeout: 5))
            XCTAssertTrue(Self.button(identifier: "unlockSheet.restore", in: app).exists)
            XCTAssertFalse(Self.button(identifier: "unlockSheet.buy", in: app).exists)
        }
    }

    func testDeduplicateAllowanceRefusalPresentsUnlockAndPreservesReview() async {
        await MainActor.run {
            let app = Self.launchApp(.deduplicateReviewWide, additionalEnvironment: [
                "CHRONOFRAME_UI_TEST_DEDUPE_REFUSAL": "1"
            ])
            defer { app.terminate() }
            let accept = Self.hittableButton(identifier: "dedupeAcceptClusterSuggestionButton", in: app)
            XCTAssertTrue(accept.waitForExistence(timeout: 5))
            Self.coordinateClick(accept)
            let commit = Self.button(identifier: "dedupeCommitButton", in: app)
            XCTAssertTrue(Self.waitUntilEnabled(commit))
            let reviewedCommitLabel = commit.label
            commit.click()
            let confirmations = app.buttons.matching(identifier: "Move to Trash")
            XCTAssertTrue(confirmations.firstMatch.waitForExistence(timeout: 5))
            // macOS also exposes a Touch Bar copy of this button. Use the
            // on-screen dialog control, as the owner did in the signed test.
            guard let confirm = confirmations.allElementsBoundByIndex.first(where: {
                $0.isHittable && app.windows.firstMatch.frame.contains($0.frame)
            }) else {
                XCTFail("No on-screen cleanup confirmation: \(app.debugDescription)")
                return
            }
            Self.coordinateClick(confirm)

            let buy = Self.button(identifier: "unlockSheet.buy", in: app)
            XCTAssertTrue(buy.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(Self.button(identifier: "unlockSheet.restore", in: app).exists)
            let dismiss = Self.button(identifier: "unlockSheet.dismiss", in: app)
            XCTAssertTrue(dismiss.exists)
            guard dismiss.exists else { return }
            dismiss.click()
            let returnToScan = Self.hittableButton(identifier: "dedupeResumePausedScanButton", in: app)
            XCTAssertTrue(returnToScan.exists, app.debugDescription)
            returnToScan.click()
            let retainedCommit = Self.button(identifier: "dedupeCommitButton", in: app)
            XCTAssertTrue(retainedCommit.waitForExistence(timeout: 5))
            XCTAssertTrue(retainedCommit.isEnabled)
            XCTAssertEqual(retainedCommit.label, reviewedCommitLabel)
            XCTAssertTrue(Self.element(identifier: "trialIndicator.dedupe", in: app).label.contains("0 of 100 duplicates left"))
        }
    }

    func testMeteredTrialScenariosExposeLicenseAndWorkspaceIndicators() async {
        await MainActor.run {
            let licenseApp = Self.launchApp(.settingsLicense)
            XCTAssertTrue(Self.element(identifier: "settings.license", in: licenseApp).waitForExistence(timeout: 5))
            XCTAssertTrue(Self.button(identifier: "license.restore", in: licenseApp).waitForExistence(timeout: 5))
            XCTAssertTrue(licenseApp.staticTexts["380 of 500 left"].exists)
            XCTAssertTrue(licenseApp.staticTexts["96 of 100 left"].exists)
            licenseApp.terminate()

            let runApp = Self.launchApp(.runPreviewReview)
            XCTAssertTrue(Self.element(identifier: "trialIndicator.organize", in: runApp).waitForExistence(timeout: 5))
            XCTAssertTrue(runApp.staticTexts["380 of 500 files left"].exists)
            runApp.terminate()

            let dedupeApp = Self.launchApp(.deduplicateReviewWide)
            XCTAssertTrue(Self.element(identifier: "trialIndicator.dedupe", in: dedupeApp).waitForExistence(timeout: 10))
            XCTAssertTrue(dedupeApp.staticTexts["96 of 100 duplicates left"].exists)
            dedupeApp.terminate()
        }
    }

    func testReviewRejectionScreensAvoidKnownOverlapStates() async {
        await MainActor.run {
            let runApp = Self.launchApp(.setupIncompleteRun)
            // "Choose Folders" is both the hero's button and the first Organize
            // tab, so wait on the idle card and match the label by predicate.
            XCTAssertTrue(Self.element(identifier: "runIdleOnboardingCard", in: runApp).waitForExistence(timeout: 5))
            XCTAssertFalse(runApp.buttons["Go to Setup"].exists, "Incomplete Run should not show the top next-action banner")
            XCTAssertTrue(runApp.buttons.matching(NSPredicate(format: "label == %@", "Choose Folders")).firstMatch.exists)

            let window = runApp.windows.firstMatch
            let organizeRow = Self.element(identifier: "sidebarDestination-organize", in: runApp)
            XCTAssertTrue(organizeRow.exists)
            XCTAssertGreaterThanOrEqual(
                organizeRow.frame.minY,
                window.frame.minY + 72,
                "Selected sidebar item must stay below the titlebar traffic-light controls"
            )
            runApp.terminate()

            let healthApp = Self.launchApp(.healthDashboard)
            XCTAssertTrue(healthApp.staticTexts["Library Health"].waitForExistence(timeout: 5))
            let refreshButton = Self.button(identifier: "refreshLibraryHealthButton", in: healthApp)
            XCTAssertTrue(refreshButton.waitForExistence(timeout: 5))
            Self.assertFrame(
                refreshButton.frame,
                named: "health refresh button",
                isInside: healthApp.windows.firstMatch.frame,
                scenario: Scenario.healthDashboard.rawValue
            )
            healthApp.terminate()
        }
    }

    /// Regression guard for the Photos workspace overlapping the titlebar.
    /// Selecting Photos used to lay the whole split view out at roughly 3000pt
    /// tall and centre the overflow, which threw both the sidebar rows and the
    /// workspace header up above the titlebar — the sidebar looked empty and
    /// its rows collided with the traffic-light controls. See the zero
    /// minimums on `PhotosImportView`'s root frame.
    func testPhotosWorkspaceKeepsSidebarAndHeaderBelowTheTitlebar() async {
        await MainActor.run {
            let app = Self.launchApp(.setupReady)
            let photosRow = Self.element(identifier: "sidebarDestination-photos", in: app)
            XCTAssertTrue(photosRow.waitForExistence(timeout: 10))
            photosRow.click()

            let header = app.staticTexts["Import from Photos"]
            XCTAssertTrue(header.waitForExistence(timeout: 10), "Photos workspace did not appear")

            let window = app.windows.firstMatch
            // Clears the traffic-light controls, matching the Organize
            // assertion in testReviewRejectionScreensAvoidKnownOverlapStates.
            let titlebarFloor = window.frame.minY + 72

            for identifier in [
                "sidebarDestination-organize",
                "sidebarDestination-photos",
                "sidebarDestination-deduplicate",
            ] {
                let row = Self.element(identifier: identifier, in: app)
                XCTAssertTrue(row.exists, "\(identifier) disappeared while Photos was selected")
                XCTAssertGreaterThanOrEqual(
                    row.frame.minY,
                    titlebarFloor,
                    "\(identifier) must stay below the titlebar while Photos is selected"
                )
            }

            // Smaller than titlebarFloor above on purpose: the sidebar rows sit
            // behind the traffic-light controls and must clear them by that
            // much, but the detail column (this header) is inset by the
            // toolbar itself, which — once it has something to draw — starts
            // well above the traffic lights. This floor only needs to clear
            // the titlebar's own height, not the full traffic-light band.
            XCTAssertGreaterThanOrEqual(
                header.frame.minY,
                window.frame.minY + 22,
                "The Photos workspace header must stay below the titlebar"
            )
            Self.assertFrame(
                header.frame,
                named: "Photos workspace header",
                isInside: window.frame,
                scenario: Scenario.setupReady.rawValue
            )
            app.terminate()
        }
    }

    func testOrganizeTopChromeNeverShowsNextActionBannerAcrossScreens() async {
        await MainActor.run {
            for scenario in [
                Scenario.setupIncompleteRun,
                .setupReady,
                .runPreviewReview,
                .healthDashboard,
                .historyPopulated,
            ] {
                let app = Self.launchApp(scenario)
                XCTAssertTrue(
                    Self.waitForScenarioReady(scenario, in: app),
                    "\(scenario.rawValue) did not reach ready state"
                )
                XCTAssertFalse(
                    Self.element(identifier: "organizeNextActionBanner", in: app).exists,
                    "Organize top chrome must not show the next-action banner for \(scenario.rawValue)"
                )
                if let anchorLabel = Self.contentAnchorLabel(for: scenario) {
                    let contentAnchor = app.staticTexts[anchorLabel]
                    XCTAssertTrue(contentAnchor.waitForExistence(timeout: 5), "Content anchor should render for \(scenario.rawValue)")

                    let activeTab = Self.element(identifier: Self.organizeTabIdentifier(for: scenario), in: app)
                    XCTAssertTrue(activeTab.waitForExistence(timeout: 5), "Active organize tab should render for \(scenario.rawValue)")
                    XCTAssertLessThanOrEqual(
                        activeTab.frame.maxY,
                        contentAnchor.frame.minY,
                        "Organize top chrome must stay above the content header for \(scenario.rawValue)"
                    )
                }
                app.terminate()
            }
        }
    }

    /// #302: the footer's Accept Identical Copies is enabled while an identical
    /// group waits, and disabled once there is none left to accept.
    @MainActor
    func testDeduplicateAcceptIdenticalCopiesIsEnabledOnlyWhileIdenticalGroupsWait() {
        // Six identical groups, two of them already accepted.
        let app = Self.launchApp(scenarioNamed: "deduplicateReviewLanes")
        defer { app.terminate() }

        let footer = Self.element(identifier: "dedupeCommitFooter", in: app)
        XCTAssertTrue(footer.waitForExistence(timeout: 10), "Commit footer should render")
        let acceptIdentical = Self.button(identifier: "dedupeAcceptAllSuggestionsButton", in: app)
        XCTAssertTrue(acceptIdentical.waitForExistence(timeout: 5), "Accept Identical Copies should be in the footer")
        XCTAssertTrue(
            Self.waitUntilEnabled(acceptIdentical),
            "Accept Identical Copies should be enabled while identical groups wait. \(app.debugDescription)"
        )

        Self.coordinateClick(acceptIdentical)
        XCTAssertTrue(
            Self.waitUntilDisabled(acceptIdentical),
            "Accept Identical Copies should be disabled once every identical group is accepted. \(app.debugDescription)"
        )
    }

    func testDeduplicateReviewKeepsActionsVisibleAtWideAndCompactSizes() async {
        await MainActor.run {
            for scenario in ["deduplicateReviewWide", "deduplicateReviewCompact", "deduplicateReviewSmallestWindow"] {
                let app = Self.launchApp(scenarioNamed: scenario)

                let clusterList = Self.element(identifier: "dedupeReviewClusterList", in: app)
                XCTAssertTrue(clusterList.waitForExistence(timeout: 5), "Cluster list should render for \(scenario)")

                let footer = Self.element(identifier: "dedupeCommitFooter", in: app)
                XCTAssertTrue(footer.waitForExistence(timeout: 10), "Commit footer should render for \(scenario)")

                let acceptCluster = Self.hittableButton(identifier: "dedupeAcceptClusterSuggestionButton", in: app)
                let acceptAll = Self.button(identifier: "dedupeAcceptAllSuggestionsButton", in: app)
                let commit = Self.button(identifier: "dedupeCommitButton", in: app)

                XCTAssertTrue(acceptCluster.isHittable, "Accept Suggestion should stay hittable for \(scenario)")
                Self.coordinateClick(acceptCluster)
                XCTAssertTrue(acceptAll.waitForExistence(timeout: 5), "Accept Identical Copies should stay visible for \(scenario)")
                // These fixtures hold near-duplicate and burst groups only, so no
                // identical group waits and the button has nothing to do (#302).
                // testDeduplicateAcceptIdenticalCopiesIsEnabledOnlyWhileIdenticalGroupsWait
                // covers a library that has some.
                XCTAssertFalse(acceptAll.isEnabled, "Accept Identical Copies should be disabled with no identical group waiting for \(scenario)")
                XCTAssertTrue(commit.waitForExistence(timeout: 5), "Commit should stay visible for \(scenario)")
                XCTAssertTrue(Self.waitUntilEnabled(commit), "Commit should become enabled after accepting a suggestion for \(scenario)")

                let window = app.windows.firstMatch
                XCTAssertTrue(window.exists)
                let framedElements = [
                    ("cluster list", clusterList),
                    ("commit footer", footer),
                    ("accept cluster", acceptCluster),
                    ("accept all", acceptAll),
                    ("commit", commit),
                ]
                for (name, element) in framedElements {
                    Self.assertFrame(
                        element.frame,
                        named: name,
                        isInside: window.frame,
                        scenario: scenario,
                        tolerance: 5
                    )
                }
                XCTAssertLessThanOrEqual(
                    acceptCluster.frame.maxY,
                    footer.frame.minY + 1,
                    "Review actions must not overlap the commit footer for \(scenario)"
                )
                // The frame check above allows 5pt of slack; Accept & Next sat
                // flush against the window edge with its corner cut off while
                // passing it. Require the button to clear the edge.
                XCTAssertLessThanOrEqual(
                    acceptCluster.frame.maxX,
                    window.frame.maxX - 4,
                    "Accept & Next \(acceptCluster.frame) must clear the window edge \(window.frame) for \(scenario)"
                )

                // BASH-08: the Keep/Delete choice must be reachable in its own
                // region — not drawn over the group list or hidden behind the
                // member strip. Existence alone missed this, since the
                // clipped control stayed in the accessibility tree. The cluster
                // now focused (index 2 in sampleDeduplicateClusters) carries
                // safety warnings, so this also exercises the warning banner:
                // it must not squeeze the scroll view holding Keep/Delete down
                // to nothing at the compact size.
                let decision = Self.element(identifier: "dedupeDecisionControl", in: app)
                let strip = Self.element(identifier: "dedupeMemberStrip", in: app)
                XCTAssertTrue(decision.waitForExistence(timeout: 5), "Keep/Delete should render for \(scenario)")
                XCTAssertTrue(strip.exists, "Member strip should render for \(scenario)")
                Self.scrollDetailControlIntoView(decision, above: strip, below: clusterList, in: app)
                XCTAssertGreaterThanOrEqual(
                    decision.frame.minY,
                    clusterList.frame.maxY - 1,
                    "Keep/Delete must not overlap the group list for \(scenario)"
                )
                XCTAssertLessThanOrEqual(
                    decision.frame.maxY,
                    strip.frame.minY + 1,
                    "Keep/Delete must not be hidden behind the member strip for \(scenario)"
                )

                // The free-trial counter must sit clear of the commit actions,
                // not be drawn on top of them.
                let trialCounter = Self.element(identifier: "trialIndicator.dedupe", in: app)
                XCTAssertTrue(trialCounter.waitForExistence(timeout: 5), "Trial counter should render for \(scenario)")
                Self.assertFrame(
                    trialCounter.frame,
                    named: "trial counter",
                    isInside: window.frame,
                    scenario: scenario,
                    tolerance: 5
                )
                for (name, element) in [("accept all", acceptAll), ("commit", commit)] {
                    XCTAssertFalse(
                        trialCounter.frame.intersects(element.frame),
                        "Trial counter \(trialCounter.frame) must not overlap \(name) \(element.frame) for \(scenario)"
                    )
                }

                // The preview region above the member strip must leave room to
                // actually inspect a photo, not a sliver that only scrolls.
                let detail = Self.element(identifier: "dedupeReviewDetail", in: app)
                XCTAssertTrue(detail.exists, "Review detail should render for \(scenario)")
                let previewRegionHeight = strip.frame.minY - detail.frame.minY
                XCTAssertGreaterThanOrEqual(
                    previewRegionHeight,
                    160,
                    "Preview region is only \(previewRegionHeight)pt tall for \(scenario)"
                )

                app.terminate()
            }
        }
    }

    @MainActor
    private static func launchApp(_ scenario: Scenario, additionalEnvironment: [String: String] = [:]) -> XCUIApplication {
        let app = launchApp(
            scenarioNamed: scenario.appScenarioName,
            additionalEnvironment: additionalEnvironment,
            additionalArguments: scenario.launchArguments
        )
        if scenario.opensSettingsOnLaunch {
            ensureSettingsWindowExists(in: app)
        }
        return app
    }

    /// Launches a scenario by the app's own name for it.
    @MainActor
    private static func launchApp(
        scenarioNamed scenarioName: String,
        additionalEnvironment: [String: String] = [:],
        additionalArguments: [String] = []
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["CHRONOFRAME_UI_TEST_SCENARIO"] = scenarioName
        app.launchEnvironment["CHRONOFRAME_UI_TEST_DISABLE_NOTIFICATIONS"] = "1"
        app.launchEnvironment["TZ"] = "UTC"
        // Lets a large development display reproduce a small runner's visible area:
        // `TEST_RUNNER_CHRONOFRAME_UI_TEST_VISIBLE_SIZE=1024x720 xcodebuild test ...`
        if let visibleSize = ProcessInfo.processInfo.environment["CHRONOFRAME_UI_TEST_VISIBLE_SIZE"] {
            app.launchEnvironment["CHRONOFRAME_UI_TEST_VISIBLE_SIZE"] = visibleSize
        }
        if let appearance = ProcessInfo.processInfo.environment["CHRONOFRAME_UI_TEST_APPEARANCE"] {
            app.launchEnvironment["CHRONOFRAME_UI_TEST_APPEARANCE"] = appearance
        }
        app.launchEnvironment.merge(additionalEnvironment) { _, new in new }
        app.launchArguments += ["--chronoframe-ui-test-scenario", scenarioName, "-AppleTimeZone", "UTC", "-TZ", "UTC", "-ApplePersistenceIgnoreState", "YES"]
        app.launchArguments += additionalArguments
        app.launch()
        app.activate()
        ensurePrimaryWindowExists(in: app)
        return app
    }

    @MainActor
    private static func waitForScenarioReady(_ scenario: Scenario, in app: XCUIApplication) -> Bool {
        switch scenario {
        case .setupIncompleteRun:
            return element(identifier: "runIdleOnboardingCard", in: app).waitForExistence(timeout: 5)
        case .setupReady:
            return button(identifier: "previewButton", in: app).waitForExistence(timeout: 5)
                && button(identifier: "chooseSourceButton", in: app).waitForExistence(timeout: 5)
                && button(identifier: "chooseDestinationButton", in: app).waitForExistence(timeout: 5)
        case .setupMultiFolder:
            return element(identifier: "setup.sourceItems", in: app).waitForExistence(timeout: 5)
                && button(identifier: "previewButton", in: app).waitForExistence(timeout: 5)
        case .runPreviewReview:
            return button(identifier: "startTransferFromPreviewButton", in: app).waitForExistence(timeout: 5)
        case .runCopyComplete:
            return element(identifier: "run.nextStep.card", in: app).waitForExistence(timeout: 10)
        case .previewDateConflict:
            // The run workspace opens on Overview; the review panel only exists on the Review tab.
            let reviewTab = app.radioButtons["Review (1)"]
            guard reviewTab.waitForExistence(timeout: 10) else { return false }
            reviewTab.click()
            let alternative = element(identifier: "previewReviewUseAlternativeDate", in: app)
            if alternative.waitForExistence(timeout: 5) { return true }
            app.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -700)
            return alternative.waitForExistence(timeout: 10)
        case .healthDashboard:
            return app.staticTexts["Library Health"].waitForExistence(timeout: 5)
                && button(identifier: "refreshLibraryHealthButton", in: app).waitForExistence(timeout: 5)
        case .watchedSources:
            return app.staticTexts["Watched Folders"].waitForExistence(timeout: 5)
                && button(identifier: "watchedSourcesAddButton", in: app).waitForExistence(timeout: 5)
        case .historyPopulated:
            return button(identifier: "useHistoricalSourceButton", in: app).waitForExistence(timeout: 5)
        case .profilesPopulated:
            return app.windows[settingsWindowIdentifier].waitForExistence(timeout: 5)
                && element(identifier: "profileName-Meridian Travel", in: app).waitForExistence(timeout: 5)
        case .settingsSections, .settingsLayout, .settingsPerformance, .settingsDeduplicate, .settingsLicense, .settingsDiagnostics:
            return app.windows[settingsWindowIdentifier].waitForExistence(timeout: 5)
        case .deduplicateReviewWide, .deduplicateReviewCompact, .deduplicateReviewSmallestWindow:
            return element(identifier: "dedupeReviewClusterList", in: app).waitForExistence(timeout: 5)
                && element(identifier: "dedupeCommitFooter", in: app).waitForExistence(timeout: 10)
        case .deduplicateReviewLanes:
            // The unlock button appears once the two accepted groups outrun the free removals.
            return element(identifier: "dedupe.lanes", in: app).waitForExistence(timeout: 10)
                && button(identifier: "dedupe.unlockAll", in: app).waitForExistence(timeout: 10)
        case .deduplicateReviewProtected:
            return element(identifier: "dedupeCommitFooter", in: app).waitForExistence(timeout: 10)
                && element(identifier: "dedupeProtectedBadge", in: app).waitForExistence(timeout: 10)
        case .runPreviewOverAllowance:
            return button(identifier: "runFreeMonthCopy", in: app).waitForExistence(timeout: 10)
                && button(identifier: "runUnlockEverything", in: app).waitForExistence(timeout: 5)
        case .photosImport:
            return element(identifier: "photosAssetCell-sample-asset-0", in: app).waitForExistence(timeout: 10)
                && button(identifier: "photosImportButton", in: app).waitForExistence(timeout: 5)
        case .guidedFirstRun:
            return element(identifier: "guided.source.pictures", in: app).waitForExistence(timeout: 5)
                && element(identifier: "guided.useFullSetup", in: app).waitForExistence(timeout: 5)
        case .verifyFindings:
            return element(identifier: "verify.findingsTable", in: app).waitForExistence(timeout: 10)
        case .fixCameraClock:
            let reviewTab = app.radioButtons["Review (1)"]
            guard reviewTab.waitForExistence(timeout: 10) else { return false }
            reviewTab.click()
            let fixClock = button(identifier: "previewReviewFixClock", in: app)
            // The review panel starts below the fold on a 768-point screen, where its
            // buttons are not in the accessibility tree yet.
            guard scrollIntoView(fixClock, in: app), waitUntilEnabled(fixClock) else { return false }
            fixClock.click()
            return element(identifier: "batchClockSheet", in: app).waitForExistence(timeout: 5)
                && button(identifier: "batchClockApply", in: app).waitForExistence(timeout: 5)
        case .cameraClockSheet:
            // Nothing in this preview needs attention, so the tab carries no count.
            let reviewTab = app.radioButtons.matching(NSPredicate(format: "label BEGINSWITH %@", "Review")).firstMatch
            guard reviewTab.waitForExistence(timeout: 15) else { return false }
            reviewTab.click()
            let fixClock = button(identifier: "previewReviewFixClock", in: app)
            // The rows may still be loading.
            _ = fixClock.waitForExistence(timeout: 10)
            guard scrollIntoView(fixClock, in: app), waitUntilEnabled(fixClock) else { return false }
            fixClock.click()
            return element(identifier: "batchClockSheet", in: app).waitForExistence(timeout: 5)
                && button(identifier: "batchClockApply", in: app).waitForExistence(timeout: 5)
        case .seeEveryFile:
            let seeEveryFile = button(identifier: "run.outcome.seeEveryFile", in: app)
            guard seeEveryFile.waitForExistence(timeout: 15) else { return false }
            // The button is the last thing in the scroll view and can sit on the window's
            // bottom edge, where a click lands on the resize border instead.
            let frameBeforeScroll = seeEveryFile.frame
            largestScrollView(in: app).scroll(byDeltaX: 0, deltaY: -300)
            _ = waitForFrameChange(seeEveryFile, from: frameBeforeScroll)
            seeEveryFile.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).click()
            return element(identifier: "run.outcome.detail.list", in: app).waitForExistence(timeout: 10)
        case .findAPhoto:
            let findTab = app.radioButtons["Find a Photo"]
            guard findTab.waitForExistence(timeout: 15) else { return false }
            findTab.click()
            return element(identifier: "history.find.row", in: app).waitForExistence(timeout: 10)
        }
    }

    private static func isAllowedAccessibilityAuditIssue(_ description: String, scenario: Scenario) -> Bool {
        isAllowedAccessibilityAuditIssue(
            description,
            scenario: scenario,
            allowlist: accessibilityAuditAllowlist
        )
    }

    @available(macOS 14.0, *)
    @MainActor
    private static func isAllowedAccessibilityAuditIssue(
        _ issue: XCUIAccessibilityAuditIssue,
        scenario: Scenario,
        baselineEntries: [A11yBaselineEntry]
    ) -> Bool {
        let fingerprint = auditFingerprint(for: issue)
        let matched = isAllowedAccessibilityAuditIssue(
            fingerprint,
            scenario: scenario,
            baselineEntries: baselineEntries
        )

        if !matched {
            NSLog("A11y audit mismatch: scenario=%@, auditType=%@, id=%@, label=%@, role=%@, value=%@, desc=%@, compactDesc=%@",
                  scenario.rawValue,
                  fingerprint.auditType,
                  fingerprint.identifier,
                  fingerprint.label,
                  fingerprint.role,
                  fingerprint.value,
                  fingerprint.detailedDescription,
                  fingerprint.compactDescription)
        }

        return matched
    }

    @available(macOS 14.0, *)
    @MainActor
    private static func auditFingerprint(for issue: XCUIAccessibilityAuditIssue) -> A11yAuditFingerprint {
        let auditTypeString: String
        if issue.auditType.contains(.contrast) {
            auditTypeString = "contrast"
        } else if issue.auditType.contains(.elementDetection) {
            auditTypeString = "elementDetection"
        } else if issue.auditType.contains(.hitRegion) {
            auditTypeString = "hitRegion"
        } else if issue.auditType.contains(.sufficientElementDescription) {
            auditTypeString = "sufficientElementDescription"
        } else {
            auditTypeString = "unknown"
        }

        let elementId = issue.element?.identifier ?? ""
        let elementLabel = issue.element?.label ?? ""

        let roleVal = issue.element?.elementType.rawValue ?? 0
        let elementRole: String
        switch roleVal {
        case 1: elementRole = "application"
        case 3: elementRole = "window"
        case 9: elementRole = "button"
        case 12: elementRole = "menuButton"
        case 14: elementRole = "role_14"
        case 48: elementRole = "staticText"
        case 70: elementRole = "tab"
        case 81: elementRole = "touchBar"
        default: elementRole = roleVal == 0 ? "" : "role_\(roleVal)"
        }

        var elementValue = ""
        if let val = issue.element?.value {
            elementValue = String(describing: val)
        }

        return A11yAuditFingerprint(
            auditType: auditTypeString,
            role: elementRole,
            identifier: elementId,
            label: elementLabel,
            value: elementValue,
            compactDescription: issue.compactDescription,
            detailedDescription: issue.detailedDescription
        )
    }

    private static func isAllowedAccessibilityAuditIssue(
        _ issue: A11yAuditFingerprint,
        scenario: Scenario,
        baselineEntries: [A11yBaselineEntry]
    ) -> Bool {
        if isSystemOwnedAccessibilityAuditIssue(issue, scenario: scenario) {
            return true
        }

        if isUnlabeledSwiftUILayoutWrapperIssue(issue) {
            return true
        }

        return !baselineEntryIndices(matching: issue, scenario: scenario, in: baselineEntries).isEmpty
    }

    private static func baselineEntryIndices(
        matching issue: A11yAuditFingerprint,
        scenario: Scenario,
        in entries: [A11yBaselineEntry]
    ) -> [Int] {
        entries.indices.filter { baselineEntry(entries[$0], matches: issue, scenario: scenario) }
    }

    private static func baselineEntry(
        _ entry: A11yBaselineEntry,
        matches issue: A11yAuditFingerprint,
        scenario: Scenario
    ) -> Bool {
        guard entry.scenario == scenario.rawValue,
              entry.auditType == issue.auditType,
              roleMatches(entry.role, issue.role) else {
            return false
        }

        if !entry.identifier.isEmpty || !issue.identifier.isEmpty {
            guard entry.identifier == issue.identifier else {
                return false
            }
            return hasStableTextualFingerprint(entry: entry, issue: issue)
        }

        return labelMatches(entry.label, issue.label) &&
               valueMatches(entry.value, issue.value) &&
               descriptionMatches(entry: entry, issue: issue)
    }

    private static func isSystemOwnedAccessibilityAuditIssue(
        _ issue: A11yAuditFingerprint,
        scenario: Scenario
    ) -> Bool {
        if issue.role == "touchBar" || issue.role == "81" || issue.role == "role_81" {
            return true
        }
        if issue.identifier == "InteractiveTimeline",
           issue.compactDescription == "Unknown role" {
            return true
        }
        if isUnidentifiedStaticTextContrastFailure(issue) {
            let target = contrastTarget(for: issue)
            if scenario.opensSettingsOnLaunch, target == "settings" || target == "chronoframe" {
                return true
            }
            if scenario == .deduplicateReviewWide || scenario == .deduplicateReviewCompact || scenario == .historyPopulated,
               target == "chronoframe" {
                return true
            }
            if let expectedToolbarTitle = toolbarTitleFalsePositives[scenario], target == expectedToolbarTitle {
                return true
            }
        }
        return issue.role == "role_14" &&
               issue.label.localizedCaseInsensitiveCompare("emoji & symbols") == .orderedSame &&
               issue.auditType == "sufficientElementDescription"
    }

    /// A contrast-audit failure on an app-rendered label with no accessibility
    /// identifier — the common shape every system-chrome contrast false
    /// positive takes (the Settings/Chronoframe window title, the toolbar
    /// titles). Extracted because these four checks previously repeated
    /// verbatim across three separate bypass rules below.
    private static func isUnidentifiedStaticTextContrastFailure(_ issue: A11yAuditFingerprint) -> Bool {
        issue.auditType == "contrast" &&
            issue.role == "staticText" &&
            issue.identifier.isEmpty &&
            issue.compactDescription == "Contrast failed"
    }

    /// Window toolbar titles the system draws from `.navigationTitle(...)` on
    /// each scenario's primary destination (BASH-06). Matched by *exact*
    /// lowercased target rather than the baseline file's substring matching,
    /// because several of these titles ("Health", "History") are short phrases
    /// that are also substrings of unrelated app-authored text on the same
    /// screen (e.g. healthDashboard's "Library Health" title and "Healthy"
    /// legend) — a substring baseline entry would silently swallow a real
    /// contrast regression on that unrelated text.
    private static let toolbarTitleFalsePositives: [Scenario: String] = [
        .setupIncompleteRun: "preview & copy",
        .runPreviewReview: "preview & copy",
        .runCopyComplete: "preview & copy",
        .setupReady: "choose folders",
        .setupMultiFolder: "choose folders",
        .healthDashboard: "health",
        .watchedSources: "watched folders",
        // Only on the macOS 26 SDK and later; older systems show no title during a review.
        .deduplicateReviewWide: "deduplicate",
        .deduplicateReviewCompact: "deduplicate",
        .historyPopulated: "history"
    ]

    private static func isUnlabeledSwiftUILayoutWrapperIssue(_ issue: A11yAuditFingerprint) -> Bool {
        // XCTest reports SwiftUI layout scaffolding as Window/Application
        // elements even when the debug line identifies the node as Group/Other.
        // These empty wrappers do not represent app-authored focus stops. Keep
        // this filter narrow so app menus, controls, and all contrast findings
        // still hard-fail.
        guard issue.auditType == "sufficientElementDescription",
              issue.identifier.isEmpty,
              issue.label.isEmpty,
              issue.value.isEmpty,
              issue.compactDescription == "Element has no description" else {
            return false
        }
        if issue.role.isEmpty {
            return true
        }
        return issue.role == "window" || issue.role == "application" || issue.role == "group" || issue.role == "3" || issue.role == "role_3"
    }

    private static func hasStableTextualFingerprint(
        entry: A11yBaselineEntry,
        issue: A11yAuditFingerprint
    ) -> Bool {
        if !entry.detailedDescription.isEmpty {
            return detailedDescriptionMatches(entry.detailedDescription, issue.detailedDescription)
        }
        return (!entry.label.isEmpty && labelMatches(entry.label, issue.label)) ||
               (!entry.value.isEmpty && valueMatches(entry.value, issue.value)) ||
               (!entry.compactDescription.isEmpty && compactDescriptionMatches(entry.compactDescription, issue.compactDescription))
    }

    private static func roleMatches(_ entryRole: String, _ issueRole: String) -> Bool {
        entryRole.isEmpty ||
        issueRole.localizedCaseInsensitiveContains(entryRole) ||
        entryRole.localizedCaseInsensitiveContains(issueRole)
    }

    private static func labelMatches(_ entryLabel: String, _ issueLabel: String) -> Bool {
        guard !entryLabel.isEmpty else { return true }
        return normalizedTextContains(issueLabel, entryLabel)
    }

    private static func valueMatches(_ entryValue: String, _ issueValue: String) -> Bool {
        guard !entryValue.isEmpty else { return true }
        return normalizedTextContains(issueValue, entryValue)
    }

    private static func compactDescriptionMatches(_ entryDescription: String, _ issueDescription: String) -> Bool {
        guard !entryDescription.isEmpty else { return true }
        return normalizedTextContains(issueDescription, entryDescription)
    }

    private static func detailedDescriptionMatches(_ entryDescription: String, _ issueDescription: String) -> Bool {
        guard !entryDescription.isEmpty else { return true }
        let entryTarget = Self.extractContrastTarget(entryDescription)
        let issueTarget = Self.extractContrastTarget(issueDescription)
        let entryNorm = Self.normalizeDescription(entryTarget)
        let issueNorm = Self.normalizeDescription(issueTarget)
        guard !entryNorm.isEmpty else {
            return true
        }
        return issueNorm.contains(entryNorm) || entryNorm.contains(issueNorm)
    }

    private static func descriptionMatches(
        entry: A11yBaselineEntry,
        issue: A11yAuditFingerprint
    ) -> Bool {
        if !entry.detailedDescription.isEmpty {
            return detailedDescriptionMatches(entry.detailedDescription, issue.detailedDescription)
        }
        if !entry.compactDescription.isEmpty {
            return compactDescriptionMatches(entry.compactDescription, issue.compactDescription)
        }
        return true
    }

    private static func extractContrastTarget(_ desc: String) -> String {
        var target = desc
        if target.hasPrefix("Contrast failed for ") {
            target = String(target.dropFirst("Contrast failed for ".count))
        } else if target.hasPrefix("Contrast is not high enough for ") {
            target = String(target.dropFirst("Contrast is not high enough for ".count))
            if target.hasSuffix(" unless font size is larger.") {
                target = String(target.dropLast(" unless font size is larger.".count))
            }
        }
        return target
    }

    private static func normalizedTextContains(_ issueText: String, _ entryText: String) -> Bool {
        let issueNorm = normalizeDescription(issueText)
        let entryNorm = normalizeDescription(entryText)
        guard !entryNorm.isEmpty else {
            return true
        }
        guard !issueNorm.isEmpty else {
            return false
        }
        return issueNorm.contains(entryNorm) || entryNorm.contains(issueNorm)
    }

    private static func contrastTarget(for issue: A11yAuditFingerprint) -> String {
        for candidate in [issue.value, issue.label, extractContrastTarget(issue.detailedDescription)] where !candidate.isEmpty {
            return candidate.lowercased()
        }
        return ""
    }

    private static func normalizeDescription(_ desc: String) -> String {
        var result = desc.lowercased()

        let months = [
            "january", "february", "march", "april", "may", "june",
            "july", "august", "september", "october", "november", "december",
            "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "oct", "nov", "dec"
        ]
        for month in months {
            result = result.replacingOccurrences(of: month, with: "[month]")
        }

        result = result.replacingOccurrences(of: "am", with: "[ampm]")
        result = result.replacingOccurrences(of: "pm", with: "[ampm]")
        result = result.replacingOccurrences(of: "at", with: "")

        var normalizedWithNums = ""
        var inDigitSequence = false
        for char in result {
            if char.isNumber {
                if !inDigitSequence {
                    normalizedWithNums += "[num]"
                    inDigitSequence = true
                }
            } else {
                normalizedWithNums.append(char)
                inDigitSequence = false
            }
        }
        result = normalizedWithNums

        result = result
            .replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")

        let charsToRemove: Set<Character> = [",", ":", ";", ".", "·"]
        result = String(result.filter { !charsToRemove.contains($0) })

        result = result.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        return result
    }

    /// Builds one grep-friendly log line per audit issue carrying the offending
    /// element's identity — identifier, label, role, frame — and Apple's
    /// `detailedDescription`, not just the generic `compactDescription`. This
    /// makes the CI log alone enough to locate and fix each finding (which view,
    /// which control), so the backlog can be cleared without a local GUI audit
    /// run. Newlines in the detail are flattened to keep it a single line.
    @available(macOS 14.0, *)
    @MainActor
    private static func auditLogLine(for issue: XCUIAccessibilityAuditIssue, scenario: Scenario) -> String {
        let elementInfo: String
        if let element = issue.element {
            let frame = element.frame
            let frameDesc = "{\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height))}"
            elementInfo = "id=\"\(element.identifier)\" label=\"\(element.label)\" role=\(element.elementType.rawValue) frame=\(frameDesc)"
        } else {
            elementInfo = "element=nil"
        }
        let detail = issue.detailedDescription.replacingOccurrences(of: "\n", with: " ")
        return "A11y audit [\(scenario.rawValue)]: \(issue.compactDescription) | \(elementInfo) | \(detail)"
    }

    private static func auditFailsBuild(environment: [String: String]) -> Bool {
        environment["CHRONOFRAME_A11Y_AUDIT_WARN_ONLY"] != "1"
    }

    private static func isAllowedAccessibilityAuditIssue(
        _ description: String,
        scenario: Scenario,
        allowlist: [AccessibilityAuditAllowlistEntry]
    ) -> Bool {
        allowlist.contains { entry in
            entry.scenario == scenario && description.localizedCaseInsensitiveContains(entry.signature)
        }
    }

    @MainActor
    private static func ensurePrimaryWindowExists(in app: XCUIApplication) {
        if app.windows.firstMatch.waitForExistence(timeout: 10) {
            return
        }

        app.typeKey("n", modifierFlags: .command)
        _ = app.windows.firstMatch.waitForExistence(timeout: 10)
    }

    @MainActor
    private static func ensureSettingsWindowExists(in app: XCUIApplication) {
        let settingsWindow = app.windows[settingsWindowIdentifier]
        if settingsWindow.waitForExistence(timeout: 10) {
            return
        }

        app.typeKey(",", modifierFlags: .command)
        _ = settingsWindow.waitForExistence(timeout: 10)
    }

    @MainActor
    private static func selectSettingsTab(named title: String, in app: XCUIApplication) {
        let tab = matchingElement(named: title, in: app, type: .tab)
        if tab.waitForExistence(timeout: 1) {
            click(tab)
            return
        }

        let radioButton = matchingElement(named: title, in: app, type: .radioButton)
        if radioButton.waitForExistence(timeout: 1) {
            click(radioButton)
            return
        }

        let button = matchingElement(named: title, in: app, type: .button)
        if button.waitForExistence(timeout: 1) {
            click(button)
            return
        }

        let staticText = matchingElement(named: title, in: app, type: .staticText)
        if staticText.waitForExistence(timeout: 1) {
            click(staticText)
            return
        }

        XCTFail("Could not find settings tab named \(title)")
    }

    @MainActor
    private static func matchingElement(
        named title: String,
        in root: XCUIElement,
        type: XCUIElement.ElementType
    ) -> XCUIElement {
        let predicate = NSPredicate(format: "label == %@", title)
        return root.descendants(matching: type).matching(predicate).firstMatch
    }

    @MainActor
    private static func click(_ element: XCUIElement) {
        if element.isHittable {
            element.click()
        } else {
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        }
    }

    /// The title of the drawer under the run timeline, which names the selected
    /// month and its count ("April 2026: 24 photos and videos").
    @MainActor
    private static func timelineSelectionTitle(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label == %@ OR value == %@", title, title)).firstMatch
    }

    /// Selects the timeline bucket under a point with a click. The timeline's
    /// `DragGesture(minimumDistance: 0)` selects on press, so a click drives
    /// the same selection path as a scrub. XCTest's synthesized
    /// `press(forDuration:thenDragTo:)` never reaches that gesture on
    /// macOS 27 (clicks do, and a real mouse drag selects correctly), so the
    /// tests click rather than drag.
    @MainActor
    private static func selectTimelineBucket(_ timeline: XCUIElement, atNormalizedX x: CGFloat) {
        timeline.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).click()
    }

    /// Scrolls the scroll view containing the button until the button lies
    /// entirely inside the window. `isHittable` is not enough: a button
    /// clipped by the window edge still reports hittable while its centre,
    /// where `coordinateClick` lands, is outside the window.
    @MainActor
    private static func scrollIntoView(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        let window = app.windows.firstMatch
        // Lazy stacks publish no accessibility element for a row that has not
        // scrolled near the viewport, so the element itself may not exist yet.
        if !element.exists, !scrollUntilExists(element, in: app) { return false }
        let containing = app.scrollViews.containing(.any, identifier: element.identifier).firstMatch
        let scrollView = containing.exists ? containing : largestScrollView(in: app)
        func isFullyVisible() -> Bool { window.frame.contains(element.frame) }
        // An element that has just appeared (a button that slides in, a list
        // that reflows after a filter) reports a transient frame; scrolling
        // against it picks the wrong direction. Let it settle first.
        _ = waitUntilFrameSettles(element, timeout: 2)
        if isFullyVisible() { return true }
        guard scrollView.exists else { return false }

        // Re-derive the direction from the element's current frame on every
        // pass instead of committing to one guess: a negative delta reveals
        // content below the fold, a positive delta reveals content above it.
        // Scroll and layout updates land asynchronously, so a single
        // unchanged frame does not mean the scroll view is at its limit;
        // wait for each scroll to land, and give up only after several
        // consecutive passes that move nothing.
        var stalledPasses = 0
        for _ in 0..<40 {
            if isFullyVisible() { return true }
            let frame = element.frame
            let windowFrame = window.frame
            if frame.minY < windowFrame.minY {
                scrollView.scroll(byDeltaX: 0, deltaY: 120)
            } else if frame.maxY > windowFrame.maxY {
                scrollView.scroll(byDeltaX: 0, deltaY: -120)
            }
            // Otherwise the element is outside the window horizontally (still
            // animating in); scrolling cannot help, so just let it settle.
            stalledPasses = waitForFrameChange(element, from: frame) ? 0 : stalledPasses + 1
            if stalledPasses >= 3 { break }
        }
        return isFullyVisible()
    }

    /// Whether the element moved from `frame` within `timeout`. A frame read
    /// straight after a scroll can still be the old one (chronoframe-planning#64).
    @MainActor
    private static func waitForFrameChange(
        _ element: XCUIElement,
        from frame: CGRect,
        timeout: TimeInterval = 1
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.frame != frame { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return element.frame != frame
    }

    /// The scroll view with the most area, which on every workspace is the
    /// content column rather than the sidebar.
    @MainActor
    private static func largestScrollView(in app: XCUIApplication) -> XCUIElement {
        app.scrollViews.allElementsBoundByIndex
            .filter(\.exists)
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
            ?? app.scrollViews.firstMatch
    }

    /// Scrolls the content column down, a notch at a time, until `element`
    /// exists. Returns whether it appeared.
    @MainActor
    private static func scrollUntilExists(_ element: XCUIElement, in app: XCUIApplication, maxScrolls: Int = 40) -> Bool {
        let scrollView = largestScrollView(in: app)
        guard scrollView.exists else { return false }
        for _ in 0..<maxScrolls {
            if element.exists { return true }
            scrollView.scroll(byDeltaX: 0, deltaY: -120)
        }
        // The row the last scroll brought in may not be published yet.
        return element.waitForExistence(timeout: 1)
    }

    /// Scrolls the scroll view holding a review-detail control until the
    /// control sits between the group list and the member strip, as a user
    /// would scroll the detail column. Does nothing if nothing scrolls it.
    @MainActor
    private static func scrollDetailControlIntoView(
        _ control: XCUIElement,
        above strip: XCUIElement,
        below list: XCUIElement,
        in app: XCUIApplication
    ) {
        func isVisible() -> Bool {
            control.frame.minY >= list.frame.maxY - 1 && control.frame.maxY <= strip.frame.minY + 1
        }
        let scrollView = app.scrollViews.containing(.any, identifier: "dedupeDecisionControl").firstMatch
        guard scrollView.exists else { return }
        for deltaY: CGFloat in [-60, 60] {
            var stalledPasses = 0
            for _ in 0..<10 {
                if isVisible() { return }
                let frame = control.frame
                scrollView.scroll(byDeltaX: 0, deltaY: deltaY)
                stalledPasses = waitForFrameChange(control, from: frame) ? 0 : stalledPasses + 1
                if stalledPasses >= 3 { break }
            }
        }
    }

    @MainActor
    private static func coordinateClick(_ element: XCUIElement) {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }

    @MainActor
    private static func element(identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private static func hittableButton(identifier: String, in app: XCUIApplication) -> XCUIElement {
        let query = app.buttons.matching(identifier: identifier)
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let hittable = query.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) {
                return hittable
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return query.firstMatch
    }

    @MainActor
    private static func button(identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(identifier: identifier).firstMatch
    }

    @MainActor
    private static func waitUntilDisabled(_ element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists && !element.isEnabled {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return element.exists && !element.isEnabled
    }

    @MainActor
    private static func waitUntilEnabled(_ element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists && element.isEnabled {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return element.exists && element.isEnabled
    }

    /// Clicks a disclosure triangle once and waits for `content` to appear.
    ///
    /// One click only. A click that shows nothing is a bug in the app: in the
    /// macOS 15 failures traced on 2026-12-25 every click arrived and changed the
    /// state, and the view did not redraw (see `RunWorkspaceShell`). A second
    /// click would only close it again.
    @MainActor
    private static func expandDisclosure(
        _ triangle: XCUIElement,
        revealing content: XCUIElement,
        timeout: TimeInterval = 5
    ) -> Bool {
        triangle.click()
        if content.waitForExistence(timeout: timeout) { return true }
        let app = XCUIApplication()
        print(
            "expandDisclosure: content never appeared; triangle value is \(String(describing: triangle.value)),",
            "frame \(triangle.frame), hittable \(triangle.isHittable),",
            "windows \(app.windows.allElementsBoundByIndex.map(\.frame)), app state \(app.state.rawValue)"
        )
        return false
    }

    /// True once the element's frame is the same across three samples 0.2s apart.
    @MainActor
    private static func waitUntilFrameSettles(_ element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var last = element.frame
        var stableSamples = 0
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            let frame = element.frame
            stableSamples = (frame == last && !frame.isEmpty) ? stableSamples + 1 : 0
            if stableSamples >= 2 { return true }
            last = frame
        }
        return false
    }

    private static func contentAnchorLabel(for scenario: Scenario) -> String? {
        switch scenario {
        case .setupIncompleteRun:
            return nil
        case .setupReady, .setupMultiFolder:
            return "Privacy"
        case .runPreviewReview, .runCopyComplete, .previewDateConflict:
            return nil
        case .healthDashboard:
            return "Library Health"
        case .watchedSources:
            return "Watched Folders"
        case .historyPopulated:
            return nil
        case .deduplicateReviewSmallestWindow, .deduplicateReviewLanes, .deduplicateReviewProtected,
             .runPreviewOverAllowance, .photosImport, .guidedFirstRun, .verifyFindings, .fixCameraClock:
            return nil
        case .profilesPopulated,
             .settingsSections,
             .settingsLayout,
             .settingsPerformance,
             .settingsDeduplicate,
             .settingsLicense,
             .settingsDiagnostics,
             .deduplicateReviewWide,
             .deduplicateReviewCompact,
             .cameraClockSheet,
             .seeEveryFile,
             .findAPhoto:
            return nil
        }
    }

    private static func organizeTabIdentifier(for scenario: Scenario) -> String {
        switch scenario {
        case .setupReady, .setupMultiFolder, .guidedFirstRun:
            return "organizeTab.setup"
        case .setupIncompleteRun, .runPreviewReview, .runCopyComplete, .previewDateConflict,
             .runPreviewOverAllowance, .fixCameraClock, .cameraClockSheet, .seeEveryFile:
            return "organizeTab.run"
        case .findAPhoto:
            return "organizeTab.history"
        case .healthDashboard:
            return "organizeTab.health"
        case .watchedSources:
            return "organizeTab.sources"
        case .historyPopulated:
            return "organizeTab.history"
        case .profilesPopulated,
             .settingsSections,
             .settingsLayout,
             .settingsPerformance,
             .settingsDeduplicate,
             .settingsLicense,
             .settingsDiagnostics,
             .deduplicateReviewWide,
             .deduplicateReviewCompact,
             .deduplicateReviewSmallestWindow,
             .deduplicateReviewLanes,
             .deduplicateReviewProtected,
             .photosImport,
             .verifyFindings:
            return "organizeTab.setup"
        }
    }

    private static func assertFrame(
        _ frame: CGRect,
        named name: String,
        isInside windowFrame: CGRect,
        scenario: String,
        tolerance: CGFloat = 1,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertGreaterThanOrEqual(frame.minX, windowFrame.minX - tolerance, "\(name) should not clip left in \(scenario)", file: file, line: line)
        XCTAssertGreaterThanOrEqual(frame.minY, windowFrame.minY - tolerance, "\(name) should not clip above the window in \(scenario)", file: file, line: line)
        XCTAssertLessThanOrEqual(frame.maxX, windowFrame.maxX + tolerance, "\(name) should not clip right in \(scenario)", file: file, line: line)
        XCTAssertLessThanOrEqual(frame.maxY, windowFrame.maxY + tolerance, "\(name) should not clip below the window in \(scenario)", file: file, line: line)
    }
}
