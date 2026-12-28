import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

final class GuardianContextsTests: XCTestCase {
    private let identity = GuardianLibraryIdentity(libraryUUID: "lib")
    private let bookmark = FolderBookmark(key: "k", path: "/p", data: Data())

    func testMirrorContextEquatablePinsBothRoots() {
        let a = GuardianMirrorContext(
            libraryIdentity: identity,
            libraryURL: URL(fileURLWithPath: "/lib"), libraryBookmark: bookmark,
            mirrorURL: URL(fileURLWithPath: "/mir"), mirrorBookmark: bookmark
        )
        let b = GuardianMirrorContext(
            libraryIdentity: identity,
            libraryURL: URL(fileURLWithPath: "/lib"), libraryBookmark: bookmark,
            mirrorURL: URL(fileURLWithPath: "/other-mirror"), mirrorBookmark: bookmark
        )
        XCTAssertEqual(a, a)
        XCTAssertNotEqual(a, b, "a different mirror root is a different pinned action")
    }
}
