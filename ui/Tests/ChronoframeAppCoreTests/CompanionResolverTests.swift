import Foundation
import XCTest
@testable import ChronoframeCore

class CompanionResolverTests: XCTestCase {
    private var temporaryDirectoryURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("CompanionResolverTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
        temporaryDirectoryURL = URL(fileURLWithPath: realpath(temporaryDirectoryURL.path, nil).map { String(cString: $0) } ?? temporaryDirectoryURL.path, isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
        try super.tearDownWithError()
    }

    func testCompanionResolverMatchesExactlyOneOwner() {
        let resolution = CompanionResolver.resolve(
            companionPaths: [
                "/src/a/IMG_1.xmp",         // replaced-extension form
                "/src/a/IMG_2.jpg.xmp",     // appended form
                "/src/a/IMG_E3.AAE",        // iOS edit form
                "/src/a/IMG_4.AAE",         // plain .aae
            ],
            mediaPaths: [
                "/src/a/IMG_1.jpg", "/src/a/IMG_2.jpg", "/src/a/IMG_3.HEIC", "/src/a/IMG_4.mov",
            ]
        )

        XCTAssertEqual(resolution.ownersByCompanion, [
            "/src/a/IMG_1.xmp": "/src/a/IMG_1.jpg",
            "/src/a/IMG_2.jpg.xmp": "/src/a/IMG_2.jpg",
            "/src/a/IMG_E3.AAE": "/src/a/IMG_3.HEIC",
            "/src/a/IMG_4.AAE": "/src/a/IMG_4.mov",
        ])
        XCTAssertEqual(resolution.unresolved, [])
    }

    func testRAWPlusJPEGSharedXMPIsUnresolved() throws {
        let resolution = CompanionResolver.resolve(
            companionPaths: ["/src/photo.xmp"],
            mediaPaths: ["/src/photo.cr3", "/src/photo.jpg"]
        )
        XCTAssertEqual(resolution.ownersByCompanion, [:])
        XCTAssertEqual(resolution.unresolved, [UnresolvedCompanion(sourcePath: "/src/photo.xmp", reason: .multipleOwners)])

        // Unresolved companions never block planning: the photos still plan and
        // the companion is listed instead of copied.
        let sourceRoot = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationRoot = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        try Data("raw bytes".utf8).write(to: sourceRoot.appendingPathComponent("photo.cr3"))
        try Data("jpeg bytes".utf8).write(to: sourceRoot.appendingPathComponent("photo.jpg"))
        try Data("xmp bytes".utf8).write(to: sourceRoot.appendingPathComponent("photo.xmp"))

        let result = try planOnSelectedPath(DryRunPlanner(), sourceRoot: sourceRoot, destinationRoot: destinationRoot)

        XCTAssertEqual(result.discoveredSourceCount, 2)
        XCTAssertEqual(result.transfers.count, 2)
        XCTAssertEqual(
            result.copyPlan.unresolvedCompanions,
            [UnresolvedCompanion(sourcePath: sourceRoot.appendingPathComponent("photo.xmp").path, reason: .multipleOwners)]
        )
        XCTAssertEqual(result.companionOwners, [:])
    }

    func testOrphanXMPIsUnresolved() {
        let resolution = CompanionResolver.resolve(
            companionPaths: ["/src/orphan.xmp", "/src/IMG_E9999.AAE", "/src/control.xmp"],
            mediaPaths: ["/src/other.jpg", "/src/IMG_1234.jpg", "/src/control.jpg"]
        )
        // Control: a same-directory owner and companion still resolve.
        XCTAssertEqual(resolution.ownersByCompanion, ["/src/control.xmp": "/src/control.jpg"])
        XCTAssertEqual(resolution.unresolved, [
            UnresolvedCompanion(sourcePath: "/src/IMG_E9999.AAE", reason: .noOwner),
            UnresolvedCompanion(sourcePath: "/src/orphan.xmp", reason: .noOwner),
        ])
    }

    func testCrossDirectoryXMPIsNotMatched() {
        let resolution = CompanionResolver.resolve(
            companionPaths: ["/src/a/IMG_1.xmp", "/src/a/IMG_2.xmp"],
            mediaPaths: ["/src/b/IMG_1.jpg", "/src/a/sub/IMG_1.jpg", "/src/a/IMG_2.jpg"]
        )
        // Control: the same-directory pair resolves; the cross-directory one does not.
        XCTAssertEqual(resolution.ownersByCompanion, ["/src/a/IMG_2.xmp": "/src/a/IMG_2.jpg"])
        XCTAssertEqual(resolution.unresolved, [UnresolvedCompanion(sourcePath: "/src/a/IMG_1.xmp", reason: .noOwner)])
    }

    func testHiddenAndCaseVariantsHandled() throws {
        // Case-insensitive names and extensions.
        let resolution = CompanionResolver.resolve(
            companionPaths: ["/src/img_1.XMP", "/src/IMG_E0042.aae"],
            mediaPaths: ["/src/IMG_1.JPG", "/src/img_0042.heic"]
        )
        XCTAssertEqual(resolution.ownersByCompanion, [
            "/src/img_1.XMP": "/src/IMG_1.JPG",
            "/src/IMG_E0042.aae": "/src/img_0042.heic",
        ])

        // The IMG_E rule needs exact digits and only applies to .aae.
        let strict = CompanionResolver.resolve(
            companionPaths: ["/src/IMG_E1234.AAE", "/src/IMG_E1.xmp"],
            mediaPaths: ["/src/IMG_12345.jpg", "/src/IMG_1.jpg"]
        )
        XCTAssertEqual(strict.ownersByCompanion, [:])

        XCTAssertTrue(MediaLibraryRules.isCompanionFile(path: "/a/IMG_1.AAE"))
        XCTAssertTrue(MediaLibraryRules.isCompanionFile(path: "/a/IMG_1.Xmp"))
        XCTAssertFalse(MediaLibraryRules.isCompanionFile(path: "/a/IMG_1.jpg"))
        XCTAssertFalse(MediaLibraryRules.isSupportedMediaFile(path: "/a/IMG_1.xmp"))

        // Discovery: hidden companions are skipped, upper-case ones are found,
        // and companions never appear as media.
        let root = temporaryDirectoryURL.appendingPathComponent("discovery", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in ["IMG_1.JPG", "IMG_1.XMP", "IMG_E1.AAE", ".hidden.xmp", "._IMG_1.xmp"] {
            try Data(name.utf8).write(to: root.appendingPathComponent(name))
        }
        let found = try MediaDiscovery.discoverMediaAndCompanions(at: root)
        XCTAssertEqual(found.media.map { URL(fileURLWithPath: $0).lastPathComponent }, ["IMG_1.JPG"])
        XCTAssertEqual(
            found.companions.map { URL(fileURLWithPath: $0).lastPathComponent }.sorted(),
            ["IMG_1.XMP", "IMG_E1.AAE"]
        )
        XCTAssertEqual(
            try MediaDiscovery.discoverMediaFiles(at: root).map { URL(fileURLWithPath: $0).lastPathComponent },
            ["IMG_1.JPG"]
        )
    }
    // AGENTS-INVARIANT: 15
    func testSymlinkedCompanionIsNotDiscovered() throws {
        let root = temporaryDirectoryURL.appendingPathComponent("symlinks", isDirectory: true)
        let outside = temporaryDirectoryURL.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("photo".utf8).write(to: root.appendingPathComponent("IMG_1.jpg"))
        try Data("real".utf8).write(to: root.appendingPathComponent("IMG_1.xmp"))
        let target = outside.appendingPathComponent("elsewhere.xmp")
        try Data("outside".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("IMG_1.jpg.xmp"),
            withDestinationURL: target
        )
        let linkedFolder = outside.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: linkedFolder, withIntermediateDirectories: true)
        try Data("inside linked folder".utf8).write(to: linkedFolder.appendingPathComponent("IMG_9.xmp"))
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("linked"),
            withDestinationURL: linkedFolder
        )

        let found = try MediaDiscovery.discoverMediaAndCompanions(at: root)

        XCTAssertEqual(found.companions.map { URL(fileURLWithPath: $0).lastPathComponent }, ["IMG_1.xmp"])

        // The same holds for a symlink dropped explicitly through a manifest.
        let manifest: [String: Any] = ["items": [
            ["path": root.appendingPathComponent("IMG_1.jpg").path, "isDirectory": false],
            ["path": root.appendingPathComponent("IMG_1.jpg.xmp").path, "isDirectory": false],
        ]]
        try JSONSerialization.data(withJSONObject: manifest)
            .write(to: root.appendingPathComponent(".chronoframe_drop_manifest.json"))
        let viaManifest = try MediaDiscovery.discoverMediaAndCompanions(at: root)
        XCTAssertEqual(viaManifest.media.map { URL(fileURLWithPath: $0).lastPathComponent }, ["IMG_1.jpg"])
        XCTAssertEqual(viaManifest.companions, [])
    }

    func testCompanionPlanMarksCaseVariantClashAndUnreadable() {
        let owner = PlannedTransfer(
            sourcePath: "/src/IMG_1.jpg",
            destinationPath: "/dst/2026/04/19/2026-04-19_001.jpg",
            identity: FileIdentity(size: 1, digest: "owner"),
            dateBucket: "2026-04-19",
            isDuplicate: false
        )
        let second = PlannedTransfer(
            sourcePath: "/src/IMG_2.jpg",
            destinationPath: "/dst/2026/04/19/2026-04-19_002.jpg",
            identity: FileIdentity(size: 1, digest: "second"),
            dateBucket: "2026-04-19",
            isDuplicate: false
        )
        let resolution = CompanionResolver.resolve(
            companionPaths: ["/src/IMG_1.xmp", "/src/IMG_1.XMP", "/src/IMG_2.xmp"],
            mediaPaths: [owner.sourcePath, second.sourcePath]
        )
        XCTAssertEqual(resolution.ownersByCompanion.count, 3)

        let planned = CompanionResolver.plan(
            ownerTransfers: [owner, second],
            resolution: resolution,
            identity: { $0 == "/src/IMG_2.xmp" ? nil : FileIdentity(size: 2, digest: "sidecar") },
            fileExists: { _ in false }
        )

        // Spellings that differ only by case clash on a case-insensitive volume: both stay out.
        XCTAssertEqual(planned.transfers, [])
        XCTAssertEqual(planned.companionOwners, [:])
        XCTAssertEqual(planned.unresolved, [
            UnresolvedCompanion(sourcePath: "/src/IMG_1.XMP", reason: .nameTaken),
            UnresolvedCompanion(sourcePath: "/src/IMG_1.xmp", reason: .nameTaken),
            UnresolvedCompanion(sourcePath: "/src/IMG_2.xmp", reason: .unreadable),
        ])

        // Control: without the clash the unreadable one is the only one listed.
        let single = CompanionResolver.plan(
            ownerTransfers: [owner, second],
            resolution: CompanionResolver.resolve(
                companionPaths: ["/src/IMG_1.xmp", "/src/IMG_2.xmp"],
                mediaPaths: [owner.sourcePath, second.sourcePath]
            ),
            identity: { $0 == "/src/IMG_2.xmp" ? nil : FileIdentity(size: 2, digest: "sidecar") },
            fileExists: { _ in false }
        )
        XCTAssertEqual(single.transfers.map(\.destinationPath), ["/dst/2026/04/19/2026-04-19_001.xmp"])
        XCTAssertEqual(single.unresolved, [UnresolvedCompanion(sourcePath: "/src/IMG_2.xmp", reason: .unreadable)])
    }

    // MARK: - Indexed resolution equivalence and scale

    /// The pre-index brute-force implementation, kept verbatim as the oracle
    /// for `testIndexedResolveMatchesBruteForceReference`.
    private enum ReferenceForm { case stem, appended }

    private static func referenceDirectory(of path: String) -> String {
        URL(fileURLWithPath: path).deletingLastPathComponent().path
    }

    private static func referenceNameForm(companion: String, owner: String) -> ReferenceForm? {
        let companionURL = URL(fileURLWithPath: companion)
        let ownerURL = URL(fileURLWithPath: owner)
        let companionBase = companionURL.deletingPathExtension().lastPathComponent.lowercased()
        let ownerStem = ownerURL.deletingPathExtension().lastPathComponent.lowercased()
        let ownerFullName = ownerURL.lastPathComponent.lowercased()

        if companionBase == ownerStem { return .stem }
        if companionBase == ownerFullName { return .appended }

        if MediaLibraryRules.normalizedExtension(for: companion) == ".aae",
           companionBase.hasPrefix("img_e"),
           ownerStem.hasPrefix("img_") {
            let companionDigits = companionBase.dropFirst(5)
            let ownerDigits = ownerStem.dropFirst(4)
            if !companionDigits.isEmpty,
               companionDigits == ownerDigits,
               companionDigits.allSatisfy({ $0.isASCII && $0.isNumber }) {
                return .stem
            }
        }
        return nil
    }

    private static func referenceResolve(
        companionPaths: [String],
        mediaPaths: [String]
    ) -> CompanionResolver.Resolution {
        var mediaByDirectory: [String: [String]] = [:]
        for path in mediaPaths {
            mediaByDirectory[referenceDirectory(of: path), default: []].append(path)
        }

        var owners: [String: String] = [:]
        var unresolved: [UnresolvedCompanion] = []
        var seen = Set<String>()

        for companion in companionPaths where seen.insert(companion).inserted {
            let eligible = Set((mediaByDirectory[referenceDirectory(of: companion)] ?? []).filter {
                referenceNameForm(companion: companion, owner: $0) != nil
            })
            if eligible.count == 1, let owner = eligible.first {
                owners[companion] = owner
            } else {
                unresolved.append(UnresolvedCompanion(
                    sourcePath: companion,
                    reason: eligible.isEmpty ? .noOwner : .multipleOwners
                ))
            }
        }

        return CompanionResolver.Resolution(
            ownersByCompanion: owners,
            unresolved: unresolved.sorted { $0.sourcePath < $1.sourcePath }
        )
    }

    private struct SplitMix64: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private static func randomCase(_ text: String, using rng: inout SplitMix64) -> String {
        switch Int.random(in: 0..<4, using: &rng) {
        case 0: return text
        case 1: return text.uppercased()
        case 2: return text.lowercased()
        default:
            return String(text.map { Bool.random(using: &rng) ? Character($0.uppercased()) : Character($0.lowercased()) })
        }
    }

    func testIndexedResolveMatchesBruteForceReference() {
        let directories = ["/src/a", "/src/A", "/src/b/c", "/src", "/src/a/", "/src/d e"]
        // Small pools so stems, digits and extensions collide often.
        let stems = [
            "IMG_1234", "img_1234", "IMG_1235", "IMG_12", "IMG_012", "IMG_", "IMG_E1234", "IMG_E",
            "IMG_12a", "IMG_\u{0661}", "photo", "Photo", "PHOTO", "a.b.c", "a.b", "trip.v2", "x", "", ".hidden",
            "IMG_1234.jpg", "photo.jpg",
        ]
        let mediaExtensions = ["jpg", "JPG", "jpeg", "heic", "HEIC", "cr3", "mov", "png", "", "xmp", "aae"]
        let companionExtensions = ["xmp", "XMP", "aae", "AAE", "Aae", ""]

        var rng = SplitMix64(state: 0xC0DE_F00D)
        var totalResolved = 0
        var totalMultiple = 0
        var totalNoOwner = 0

        for _ in 0..<400 {
            let mediaCount = Int.random(in: 0...14, using: &rng)
            var media: [String] = []
            for _ in 0..<mediaCount {
                let dir = directories.randomElement(using: &rng)!
                let stem = Self.randomCase(stems.randomElement(using: &rng)!, using: &rng)
                let ext = mediaExtensions.randomElement(using: &rng)!
                media.append(ext.isEmpty ? "\(dir)/\(stem)" : "\(dir)/\(stem).\(Self.randomCase(ext, using: &rng))")
                if Int.random(in: 0..<10, using: &rng) == 0 { media.append(media.last!) } // duplicate media path
            }

            var companions: [String] = []
            let companionCount = Int.random(in: 0...16, using: &rng)
            for _ in 0..<companionCount {
                let ext = companionExtensions.randomElement(using: &rng)!
                let suffix = ext.isEmpty ? "" : ".\(Self.randomCase(ext, using: &rng))"
                if !media.isEmpty, Int.random(in: 0..<5, using: &rng) != 0 {
                    let owner = media.randomElement(using: &rng)!
                    let dir = Self.referenceDirectory(of: owner)
                    let ownerURL = URL(fileURLWithPath: owner)
                    switch Int.random(in: 0..<4, using: &rng) {
                    case 0: // stem form
                        companions.append("\(dir)/\(Self.randomCase(ownerURL.deletingPathExtension().lastPathComponent, using: &rng))\(suffix)")
                    case 1: // appended form
                        companions.append("\(dir)/\(Self.randomCase(ownerURL.lastPathComponent, using: &rng))\(suffix)")
                    case 2: // iOS edit form from the owner's digits
                        let stem = ownerURL.deletingPathExtension().lastPathComponent
                        let digits = stem.lowercased().hasPrefix("img_") ? String(stem.dropFirst(4)) : "1234"
                        companions.append("\(dir)/\(Self.randomCase("IMG_E\(digits)", using: &rng)).\(Self.randomCase("aae", using: &rng))")
                    default: // another directory, same name
                        let other = directories.randomElement(using: &rng)!
                        companions.append("\(other)/\(Self.randomCase(ownerURL.deletingPathExtension().lastPathComponent, using: &rng))\(suffix)")
                    }
                } else {
                    let dir = directories.randomElement(using: &rng)!
                    let stem = Self.randomCase(stems.randomElement(using: &rng)!, using: &rng)
                    let orphanStem = ["IMG_E1234", "IMG_E1235", "IMG_E", "IMG_E12a", "orphan", stem].randomElement(using: &rng)!
                    companions.append("\(dir)/\(orphanStem)\(suffix)")
                }
                if Int.random(in: 0..<8, using: &rng) == 0 { companions.append(companions.last!) } // duplicate companion path
            }
            companions.shuffle(using: &rng)
            media.shuffle(using: &rng)

            let expected = Self.referenceResolve(companionPaths: companions, mediaPaths: media)
            let actual = CompanionResolver.resolve(companionPaths: companions, mediaPaths: media)
            XCTAssertEqual(actual, expected, "companions: \(companions)\nmedia: \(media)")

            totalResolved += expected.ownersByCompanion.count
            totalMultiple += expected.unresolved.filter { $0.reason == .multipleOwners }.count
            totalNoOwner += expected.unresolved.filter { $0.reason == .noOwner }.count
        }

        // The generator must actually exercise every outcome.
        XCTAssertGreaterThan(totalResolved, 200)
        XCTAssertGreaterThan(totalMultiple, 20)
        XCTAssertGreaterThan(totalNoOwner, 200)
    }

    func testIndexedResolveMatchesReferenceOnHandPickedEdgeCases() {
        let media = [
            "/src/IMG_1234.jpg", "/src/IMG_1234.HEIC", // two media sharing a stem
            "/src/IMG_1235.mov", "/src/img_1235.MOV",
            "/src/photo.cr3", "/src/photo.jpg", "/src/Photo.JPG.dup",
            "/src/a.b.c.jpg", "/src/noext", "/src/IMG_77.jpg", "/src/IMG_77.jpg",
        ]
        let companions = [
            "/src/IMG_E1234.AAE", "/src/IMG_E1235.aae", "/src/IMG_E1235.xmp", "/src/IMG_E77.aae", "/src/IMG_E77.aae",
            "/src/photo.xmp", "/src/PHOTO.JPG.XMP", "/src/a.b.c.xmp", "/src/a.b.c.jpg.xmp", "/src/a.b.xmp",
            "/src/noext.xmp", "/src/noext.jpg.xmp", "/other/IMG_77.xmp", "/src/IMG_E.aae", "/src/IMG_E12x.aae",
        ]
        XCTAssertEqual(
            CompanionResolver.resolve(companionPaths: companions, mediaPaths: media),
            Self.referenceResolve(companionPaths: companions, mediaPaths: media)
        )
    }

    func testResolveScalesNearLinearlyInOneFlatFolder() {
        let count = 20_000
        var media: [String] = []
        var companions: [String] = []
        media.reserveCapacity(count)
        companions.reserveCapacity(count)
        for index in 0..<count {
            media.append("/src/flat/IMG_\(index).jpg")
            switch index % 3 {
            case 0: companions.append("/src/flat/IMG_\(index).xmp")
            case 1: companions.append("/src/flat/IMG_\(index).jpg.xmp")
            default: companions.append("/src/flat/IMG_E\(index).AAE")
            }
        }

        let start = Date()
        let resolution = CompanionResolver.resolve(companionPaths: companions, mediaPaths: media)
        let elapsed = Date().timeIntervalSince(start)
        print("CompanionResolver scale: \(count) media + \(count) companions resolved in \(elapsed)s")

        XCTAssertEqual(resolution.ownersByCompanion.count, count)
        XCTAssertEqual(resolution.unresolved, [])
        XCTAssertEqual(resolution.ownersByCompanion["/src/flat/IMG_E19997.AAE"], "/src/flat/IMG_19997.jpg")
        XCTAssertLessThan(elapsed, 5.0)
    }

    // MARK: - Takeout sidecars (TKO WP-03)

    private func takeoutMatch(
        _ json: String,
        _ media: String,
        form: TakeoutSidecarForm = .fullName,
        suffix: String = ".json"
    ) -> TakeoutSidecarMatch {
        TakeoutSidecarMatch(
            jsonPath: json,
            mediaPath: media,
            form: form,
            destinationSuffix: suffix,
            photoTaken: nil
        )
    }

    private func ownerTransfer(_ source: String, _ destination: String, duplicate: Bool = false) -> PlannedTransfer {
        PlannedTransfer(
            sourcePath: source,
            destinationPath: destination,
            identity: FileIdentity(size: 5, digest: "owner"),
            dateBucket: "2019-06-03",
            isDuplicate: duplicate
        )
    }

    func testMergingAddsTakeoutMatchesSuffixesAndAmbiguousSidecars() {
        let base = CompanionResolver.resolve(
            companionPaths: ["/src/a/IMG_1.xmp", "/src/a/lonely.xmp"],
            mediaPaths: ["/src/a/IMG_1.jpg", "/src/a/IMG_2.jpg"]
        )
        var takeout = TakeoutResolution()
        takeout.matches = [
            takeoutMatch("/src/a/IMG_1.jpg.json", "/src/a/IMG_1.jpg"),
            takeoutMatch(
                "/src/a/IMG_2.jpg.supplemental-metadata.json", "/src/a/IMG_2.jpg",
                form: .supplementalName, suffix: ".supplemental-metadata.json"
            ),
        ]
        takeout.ambiguous = [UnresolvedCompanion(sourcePath: "/src/a/Dup.jpg.json", reason: .multipleOwners)]

        let merged = CompanionResolver.merging(base, takeout: takeout)

        XCTAssertEqual(merged.ownersByCompanion, [
            "/src/a/IMG_1.xmp": "/src/a/IMG_1.jpg",
            "/src/a/IMG_1.jpg.json": "/src/a/IMG_1.jpg",
            "/src/a/IMG_2.jpg.supplemental-metadata.json": "/src/a/IMG_2.jpg",
        ])
        XCTAssertEqual(merged.takeoutSuffixByCompanion, [
            "/src/a/IMG_1.jpg.json": ".json",
            "/src/a/IMG_2.jpg.supplemental-metadata.json": ".supplemental-metadata.json",
        ])
        XCTAssertEqual(merged.unresolved, [
            UnresolvedCompanion(sourcePath: "/src/a/Dup.jpg.json", reason: .multipleOwners),
            UnresolvedCompanion(sourcePath: "/src/a/lonely.xmp", reason: .noOwner),
        ])
        // The input is a value; resolve's own output is untouched.
        XCTAssertEqual(base.takeoutSuffixByCompanion, [:])
        XCTAssertEqual(CompanionResolver.merging(base, takeout: TakeoutResolution()), base)
    }

    func testTakeoutSidecarDestinationIsTheOwnersFullFinalNamePlusTheSuffix() {
        let first = ownerTransfer("/src/a/IMG_1.jpg", "/dst/2019/06/03/2019-06-03_002.jpg")
        let copy = ownerTransfer("/src/b/IMG_1.jpg", "/dst/Duplicate/2019/06/03/2019-06-03_001.jpg", duplicate: true)
        var takeout = TakeoutResolution()
        takeout.matches = [
            takeoutMatch("/src/a/IMG_1.jpg.json", "/src/a/IMG_1.jpg"),
            takeoutMatch(
                "/src/b/IMG_1.jpg.supplemental-metadata.json", "/src/b/IMG_1.jpg",
                form: .supplementalName, suffix: ".supplemental-metadata.json"
            ),
        ]
        let merged = CompanionResolver.merging(CompanionResolver.resolve(companionPaths: [], mediaPaths: []), takeout: takeout)

        let planned = CompanionResolver.plan(
            ownerTransfers: [first, copy],
            resolution: merged,
            identity: { _ in FileIdentity(size: 9, digest: "json") },
            fileExists: { _ in false }
        )

        XCTAssertEqual(planned.transfers.map(\.destinationPath), [
            "/dst/2019/06/03/2019-06-03_002.jpg.json",
            "/dst/Duplicate/2019/06/03/2019-06-03_001.jpg.supplemental-metadata.json",
        ])
        XCTAssertEqual(planned.transfers.map(\.isDuplicate), [false, true])
        XCTAssertEqual(planned.transfers.map(\.dateBucket), ["2019-06-03", "2019-06-03"])
        XCTAssertEqual(planned.companionOwners, [
            "/src/a/IMG_1.jpg.json": "/src/a/IMG_1.jpg",
            "/src/b/IMG_1.jpg.supplemental-metadata.json": "/src/b/IMG_1.jpg",
        ])
        XCTAssertEqual(planned.unresolved, [])
    }

    func testTakeoutSidecarKeepsTheExistingNameTakenUnreadableAndOwnerSkippedRules() {
        let owner = ownerTransfer("/src/a/IMG_1.jpg", "/dst/2019/06/03/2019-06-03_001.jpg")
        var takeout = TakeoutResolution()
        takeout.matches = [
            takeoutMatch("/src/a/IMG_1.jpg.json", "/src/a/IMG_1.jpg"),
            takeoutMatch("/src/a/Skipped.jpg.json", "/src/a/Skipped.jpg"),
        ]
        let merged = CompanionResolver.merging(CompanionResolver.resolve(companionPaths: [], mediaPaths: []), takeout: takeout)

        // The destination name exists, compared case-insensitively against a planned file.
        let taken = CompanionResolver.plan(
            ownerTransfers: [owner],
            resolution: merged,
            identity: { _ in FileIdentity(size: 9, digest: "json") },
            fileExists: { $0 == "/dst/2019/06/03/2019-06-03_001.jpg.json" }
        )
        XCTAssertEqual(taken.transfers, [])
        XCTAssertEqual(taken.unresolved, [
            UnresolvedCompanion(sourcePath: "/src/a/IMG_1.jpg.json", reason: .nameTaken),
            UnresolvedCompanion(sourcePath: "/src/a/Skipped.jpg.json", reason: .ownerNotCopied),
        ])

        let clash = CompanionResolver.plan(
            ownerTransfers: [owner, ownerTransfer("/src/z/Other.jpg", "/dst/2019/06/03/2019-06-03_001.JPG.JSON")],
            resolution: merged,
            identity: { _ in FileIdentity(size: 9, digest: "json") },
            fileExists: { _ in false }
        )
        XCTAssertEqual(clash.unresolved, [
            UnresolvedCompanion(sourcePath: "/src/a/IMG_1.jpg.json", reason: .nameTaken),
            UnresolvedCompanion(sourcePath: "/src/a/Skipped.jpg.json", reason: .ownerNotCopied),
        ])

        // Unreadable. The second sidecar's photo is not planned at all in any
        // of these: it is listed as not copied, never dropped (INV-30).
        let unreadable = CompanionResolver.plan(
            ownerTransfers: [owner],
            resolution: merged,
            identity: { _ in nil },
            fileExists: { _ in false }
        )
        XCTAssertEqual(unreadable.transfers, [])
        XCTAssertEqual(unreadable.unresolved, [
            UnresolvedCompanion(sourcePath: "/src/a/IMG_1.jpg.json", reason: .unreadable),
            UnresolvedCompanion(sourcePath: "/src/a/Skipped.jpg.json", reason: .ownerNotCopied),
        ])
        XCTAssertEqual(unreadable.companionOwners, [:])
    }
}

/// The same tests through the entry points the app uses (LivePathSupport.swift).
final class CompanionResolverLivePathTests: CompanionResolverTests {}
