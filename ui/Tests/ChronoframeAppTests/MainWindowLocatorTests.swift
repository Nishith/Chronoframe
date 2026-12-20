import AppKit
import XCTest
@testable import ChronoframeApp

@MainActor
final class MainWindowLocatorTests: XCTestCase {
    private func makeWindow(id: String?, title: String) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        window.identifier = id.map { NSUserInterfaceItemIdentifier($0) }
        window.title = title
        return window
    }

    /// chronoframe-planning#71: a Deduplicate review is titled "Deduplicate", so a lookup by the
    /// app's name brought Help or Settings to the front instead.
    func testFindsTheMainWindowWhateverItsTitleIs() {
        let help = makeWindow(id: "chronoframe-help", title: "Chronoframe Help")
        let main = makeWindow(id: "chronoframe-main", title: "Deduplicate")
        XCTAssertTrue(MainWindowLocator.mainWindow(in: [help, main]) === main)
    }

    func testFallsBackToAnotherWindowWhenTheMainOneIsGone() {
        let help = makeWindow(id: "chronoframe-help", title: "Chronoframe Help")
        XCTAssertTrue(MainWindowLocator.mainWindow(in: [help]) === help)
        XCTAssertNil(MainWindowLocator.mainWindow(in: []))
    }
}
