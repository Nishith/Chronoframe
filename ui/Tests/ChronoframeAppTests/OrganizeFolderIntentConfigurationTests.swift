import Foundation
import XCTest
@testable import ChronoframeApp
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// The Organize Folder Shortcut must write the layout the person's library
/// already uses, not a second one. It reads it through `PreferencesStore`, which
/// owns the rules for existing users, new users and unrecognized stored values.
@MainActor
final class OrganizeFolderIntentConfigurationTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    // No `super` call: on Swift 6.0.3 it sends the non-Sendable test case off the main actor.
    override func setUp() async throws {
        suiteName = "OrganizeFolderIntentConfigurationTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
    }

    private func configuration() -> RunConfiguration {
        OrganizeFolderIntent.makeConfiguration(
            sourcePath: "/Volumes/Card",
            destinationPath: "/Volumes/Archive",
            preferences: PreferencesStore(defaults: defaults)
        )
    }

    func testStoredYearMonthLayoutIsUsed() {
        defaults.set(FolderStructure.yyyyMM.rawValue, forKey: "folderStructure")

        XCTAssertEqual(configuration().folderStructure, .yyyyMM)
    }

    func testStoredYearMonthDayLayoutIsUsed() {
        defaults.set(FolderStructure.yyyyMMDD.rawValue, forKey: "folderStructure")

        XCTAssertEqual(configuration().folderStructure, .yyyyMMDD)
    }

    func testNewUserGetsTheAppsNewUserLayout() {
        XCTAssertEqual(configuration().folderStructure, .yyyyMM)
    }

    func testExistingUserWithoutAStoredLayoutKeepsYearMonthDay() {
        defaults.set("/Volumes/Archive", forKey: "lastManualDestinationPath")

        XCTAssertEqual(configuration().folderStructure, .yyyyMMDD)
    }

    func testUnknownStoredLayoutKeepsYearMonthDay() {
        defaults.set("not-a-layout", forKey: "folderStructure")

        XCTAssertEqual(configuration().folderStructure, .yyyyMMDD)
    }

    /// Everything but the layout is what the intent shipped with.
    func testTheRestOfTheConfigurationIsUnchanged() {
        let config = configuration()

        XCTAssertEqual(config.mode, .transfer)
        XCTAssertEqual(config.sourcePath, "/Volumes/Card")
        XCTAssertEqual(config.destinationPath, "/Volumes/Archive")
        XCTAssertNil(config.profileName)
        XCTAssertTrue(config.verifyCopies)
        XCTAssertTrue(config.parallelTransferEnabled)
        XCTAssertEqual(config.workerCount, 8)
    }
}
