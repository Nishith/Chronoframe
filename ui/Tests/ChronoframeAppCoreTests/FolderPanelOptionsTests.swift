import Foundation
import XCTest
@testable import ChronoframeAppCore

/// What each folder panel is opened with. The panel is stood in for, so none is shown.
/// chronoframe-planning#91: the destination picker had no New Folder button.
@MainActor
final class FolderPanelOptionsTests: XCTestCase {
    private final class Recorder {
        var requests: [FolderPanelRequest] = []
    }

    private let chosen = URL(fileURLWithPath: "/tmp/chosen", isDirectory: true)

    private func service(_ recorder: Recorder, returning urls: [URL]) -> FolderAccessService {
        FolderAccessService(present: { request in
            recorder.requests.append(request)
            return urls
        })
    }

    func testOnlyTheDestinationPanelCanMakeAFolderAndOnlyTheSeveralFoldersPanelTakesSeveral() throws {
        let recorder = Recorder()
        let service = service(recorder, returning: [chosen])
        let missing = URL(fileURLWithPath: "/tmp/not-there-\(UUID().uuidString)", isDirectory: true)

        _ = service.chooseFolder(startingAt: nil, prompt: "Choose Folder")
        _ = service.chooseFolder(startingAt: nil, prompt: "Choose Folder", allowNetworkStart: true)
        _ = service.chooseDestinationFolder(startingAt: nil, prompt: "Choose Folder")
        _ = service.chooseFolders(startingAt: nil, prompt: "Choose Folder")
        _ = service.chooseFolder(openingAt: missing, prompt: "Choose Folder")
        _ = service.chooseFolder(openingAt: missing, prompt: "Choose Folder", message: "Why")

        XCTAssertEqual(recorder.requests.map(\.canCreateDirectories), [false, false, true, false, false, false])
        XCTAssertEqual(recorder.requests.map(\.allowsMultipleSelection), [false, false, false, true, false, false])
        XCTAssertEqual(recorder.requests.map(\.message), ["", "", "", "", "", "Why"])
        XCTAssertEqual(Set(recorder.requests.map(\.prompt)), ["Choose Folder"])
        XCTAssertEqual(Set(recorder.requests.map(\.directoryURL)).count, 1, "with nowhere to start, all start at home")
    }

    func testAChoiceComesBackAndACancelledPanelChoosesNothing() {
        let second = URL(fileURLWithPath: "/tmp/second", isDirectory: true)
        let chooses = service(Recorder(), returning: [chosen, second])
        XCTAssertEqual(chooses.chooseDestinationFolder(startingAt: nil, prompt: "Choose Folder"), chosen)
        XCTAssertEqual(chooses.chooseFolders(startingAt: nil, prompt: "Choose Folder"), [chosen, second])

        let cancels = service(Recorder(), returning: [])
        XCTAssertNil(cancels.chooseDestinationFolder(startingAt: nil, prompt: "Choose Folder"))
        XCTAssertNil(cancels.chooseFolder(openingAt: chosen, prompt: "Choose Folder"))
        XCTAssertEqual(cancels.chooseFolders(startingAt: nil, prompt: "Choose Folder"), [])
    }
}
