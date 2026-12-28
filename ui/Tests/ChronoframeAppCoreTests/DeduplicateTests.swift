import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Vision
import XCTest
@testable import ChronoframeCore

final class DeduplicateTests: XCTestCase {
    // MARK: - PerceptualHash

    func testHammingDistance() {
        XCTAssertEqual(PerceptualHash.hammingDistance(0, 0), 0)
        XCTAssertEqual(PerceptualHash.hammingDistance(0, 0xFFFFFFFFFFFFFFFF), 64)
        XCTAssertEqual(PerceptualHash.hammingDistance(0b1010, 0b0101), 4)
        XCTAssertEqual(PerceptualHash.hammingDistance(0b1010, 0b1011), 1)
    }

    func testDhashDistinguishesSyntheticGradientsAndLoadsFromURL() throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DhashTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let ascending = makeGradientImage(reversed: false)
        let descending = makeGradientImage(reversed: true)
        let ascendingHash = try XCTUnwrap(PerceptualHash.dhash(from: ascending))
        let descendingHash = try XCTUnwrap(PerceptualHash.dhash(from: descending))

        XCTAssertGreaterThan(
            PerceptualHash.hammingDistance(ascendingHash, descendingHash),
            0,
            "Opposite gradients should not collapse to the same dHash"
        )

        let imageURL = temporaryDirectory.appendingPathComponent("gradient.png")
        try writePNG(ascending, to: imageURL)
        XCTAssertEqual(PerceptualHash.dhash(at: imageURL), ascendingHash)

        let invalidURL = temporaryDirectory.appendingPathComponent("not-an-image.jpg")
        try Data("nope".utf8).write(to: invalidURL)
        XCTAssertNil(PerceptualHash.dhash(at: invalidURL))

        // Non-existent URL covers kCGImageSourceCreateWithURL failure branch.
        XCTAssertNil(PerceptualHash.dhash(at: URL(fileURLWithPath: "/no/such/file.jpg")))
    }

    func testPhotoQualityScorerFallsBackForUndecodableImage() throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("QualityFallback-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let invalidURL = temporaryDirectory.appendingPathComponent("not-an-image.jpg")
        try Data("not image data".utf8).write(to: invalidURL)

        let score = PhotoQualityScorer.score(at: invalidURL, sizeBytes: 0, pixelWidth: nil, pixelHeight: nil)

        XCTAssertEqual(score.sharpness, 0.05, accuracy: 0.0001)
        XCTAssertNil(score.faceScore)
        XCTAssertEqual(score.composite, 0.1125, accuracy: 0.0001)
    }

    func testPhotoQualityScorerScoresSyntheticImageWithinExpectedBounds() throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("QualitySynthetic-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let imageURL = temporaryDirectory.appendingPathComponent("checker.png")
        try writePNG(makeCheckerboardImage(), to: imageURL)

        let sharpness = try XCTUnwrap(PhotoQualityScorer.sharpnessLaplacian(at: imageURL))
        let score = PhotoQualityScorer.score(
            at: imageURL,
            sizeBytes: 16_384,
            pixelWidth: 32,
            pixelHeight: 32
        )

        XCTAssertGreaterThanOrEqual(sharpness, 0)
        XCTAssertLessThanOrEqual(sharpness, 1)
        XCTAssertEqual(score.sharpness, sharpness, accuracy: 0.0001)
        XCTAssertGreaterThanOrEqual(score.composite, 0)
        XCTAssertLessThanOrEqual(score.composite, 1)
    }

    func testPhotoQualityScorerScoresNoFaceAndInjectedFaceCases() throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("QualityNoFace-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let imageURL = temporaryDirectory.appendingPathComponent("checker.png")
        try writePNG(makeCheckerboardImage(), to: imageURL)
        let context = CIContext(options: [.useSoftwareRenderer: true])

        let noFace = PhotoQualityScorer.score(
            at: imageURL,
            sizeBytes: 16_384,
            pixelWidth: 32,
            pixelHeight: 32,
            ciContext: context,
            faceScore: nil
        )
        let withFace = PhotoQualityScorer.score(
            at: imageURL,
            sizeBytes: 16_384,
            pixelWidth: 32,
            pixelHeight: 32,
            ciContext: context,
            faceScore: 1.0
        )

        XCTAssertNil(noFace.faceScore)
        XCTAssertEqual(withFace.faceScore, 1.0)
        XCTAssertGreaterThan(withFace.composite, noFace.composite)
        XCTAssertNil(PhotoQualityScorer.detectFaceScore(at: imageURL))
    }

    func testPhotoQualityScorerFaceScoreHandlesEmptyAndDetectedFaces() throws {
        XCTAssertNil(PhotoQualityScorer.faceScore(from: nil))
        XCTAssertNil(PhotoQualityScorer.faceScore(from: []))

        let face = VNFaceObservation(boundingBox: CGRect(x: 0, y: 0, width: 0.5, height: 0.5))
        let score = PhotoQualityScorer.faceScore(from: [face])

        XCTAssertNotNil(score)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(score), 0)
        XCTAssertLessThanOrEqual(try XCTUnwrap(score), 1)
    }

    func testPhotoQualityScorerExpressionAwareScoreRewardsOpenEyesAndPenalizesBlur() {
        let baseline = PhotoQualityScorer.expressionAwareScore(
            sharpness: 0.45,
            faceScore: 0.6,
            eyesOpenScore: nil,
            smileScore: nil,
            subjectMotionBlur: nil,
            sizeBytes: 32_000,
            pixelWidth: 1200,
            pixelHeight: 800
        )
        let expressive = PhotoQualityScorer.expressionAwareScore(
            sharpness: 0.45,
            faceScore: 0.6,
            eyesOpenScore: 0.95,
            smileScore: 0.8,
            subjectMotionBlur: 0,
            sizeBytes: 32_000,
            pixelWidth: 1200,
            pixelHeight: 800
        )
        let blurryClosedEyes = PhotoQualityScorer.expressionAwareScore(
            sharpness: 0.45,
            faceScore: 0.6,
            eyesOpenScore: 0.1,
            smileScore: 0.1,
            subjectMotionBlur: 0.8,
            sizeBytes: 32_000,
            pixelWidth: 1200,
            pixelHeight: 800
        )

        XCTAssertGreaterThan(expressive.composite, baseline.composite)
        XCTAssertLessThan(blurryClosedEyes.composite, expressive.composite)
        XCTAssertEqual(expressive.sharpness, 0.45)
        XCTAssertEqual(expressive.faceScore, 0.6)

        let noFaceExpression = PhotoQualityScorer.expressionAwareScore(
            sharpness: 0.8,
            faceScore: nil,
            eyesOpenScore: 0.8,
            smileScore: nil,
            subjectMotionBlur: nil,
            sizeBytes: 0,
            pixelWidth: nil,
            pixelHeight: nil
        )
        XCTAssertNil(noFaceExpression.faceScore)
        XCTAssertGreaterThan(noFaceExpression.composite, 0.5)
    }

    func testFaceExpressionAnalyzerGeometryAndSharpnessHelpers() {
        let openEye = FaceExpressionAnalyzer.eyeOpenness(points: [
            CGPoint(x: 0.0, y: 0.1),
            CGPoint(x: 0.2, y: 0.0),
            CGPoint(x: 0.4, y: 0.1),
            CGPoint(x: 0.4, y: 0.4),
            CGPoint(x: 0.2, y: 0.5),
            CGPoint(x: 0.0, y: 0.4),
        ])
        let closedEye = FaceExpressionAnalyzer.eyeOpenness(points: [
            CGPoint(x: 0.0, y: 0.10),
            CGPoint(x: 0.2, y: 0.09),
            CGPoint(x: 0.4, y: 0.10),
            CGPoint(x: 0.4, y: 0.12),
            CGPoint(x: 0.2, y: 0.13),
            CGPoint(x: 0.0, y: 0.12),
        ])

        XCTAssertGreaterThan(openEye, closedEye)
        XCTAssertEqual(FaceExpressionAnalyzer.eyeOpenness(points: []), 0.5)

        let flatPixels = [UInt8](repeating: 128, count: 25)
        let checkerPixels: [UInt8] = [
            0, 255, 0, 255, 0,
            255, 0, 255, 0, 255,
            0, 255, 0, 255, 0,
            255, 0, 255, 0, 255,
            0, 255, 0, 255, 0,
        ]
        XCTAssertEqual(
            FaceExpressionAnalyzer.laplacianVarianceFromGray(pixels: flatPixels, width: 5, height: 5),
            0
        )
        XCTAssertGreaterThan(
            FaceExpressionAnalyzer.laplacianVarianceFromGray(pixels: checkerPixels, width: 5, height: 5),
            0
        )

        let image = makeCheckerboardImage()
        XCTAssertGreaterThan(FaceExpressionAnalyzer.globalImageSharpness(cgImage: image), 0)
        XCTAssertGreaterThan(
            FaceExpressionAnalyzer.regionSharpness(
                cgImage: image,
                normalizedRect: CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
            ),
            0
        )
        XCTAssertEqual(
            FaceExpressionAnalyzer.regionSharpness(
                cgImage: image,
                normalizedRect: CGRect(x: 2.0, y: 2.0, width: 0.01, height: 0.01)
            ),
            0
        )
    }

    // MARK: - DuplicateClusterer

    func testClustersBurstWithinTimeWindow() {
        let baseDate = Date(timeIntervalSinceReferenceDate: 0)
        let print1 = Data([1, 2, 3])
        let print2 = Data([4, 5, 6])
        let print3 = Data([7, 8, 9])

        let candidates = [
            candidate(path: "/dest/a.jpg", captureDate: baseDate, dhash: 0xAAAA, featurePrintData: print1, qualityScore: 0.9),
            candidate(path: "/dest/b.jpg", captureDate: baseDate.addingTimeInterval(2), dhash: 0xAAAA, featurePrintData: print2, qualityScore: 0.4),
            candidate(path: "/dest/c.jpg", captureDate: baseDate.addingTimeInterval(5), dhash: 0xAAAB, featurePrintData: print3, qualityScore: 0.5),
            candidate(path: "/dest/distant.jpg", captureDate: baseDate.addingTimeInterval(3600), dhash: 0xAAAA, featurePrintData: print1, qualityScore: 0.8),
        ]
        let config = DeduplicateConfiguration(
            destinationPath: "/dest",
            timeWindowSeconds: 30,
            similarityThreshold: 1.0,
            dhashHammingThreshold: 5
        )

        let clusters = DuplicateClusterer.cluster(
            candidates: candidates,
            configuration: config,
            burstWindowSeconds: 10,
            featurePrintDistance: { _, _ in 0.1 }
        )

        XCTAssertEqual(clusters.count, 1, "Distant photo should not cluster with the burst")
        XCTAssertEqual(clusters.first?.kind, .burst)
        XCTAssertEqual(clusters.first?.members.count, 3)
        // Highest qualityScore is /dest/a.jpg, so it should be the suggested keeper.
        XCTAssertEqual(clusters.first?.suggestedKeeperIDs, ["/dest/a.jpg"])
        // bytesIfPruned excludes the keeper.
        XCTAssertEqual(clusters.first?.bytesIfPruned, 200)
    }

    func testClustersNearDuplicateWhenOutsideBurstWindow() {
        let baseDate = Date(timeIntervalSinceReferenceDate: 0)
        let candidates = [
            candidate(path: "/dest/a.jpg", captureDate: baseDate, dhash: 0xAAAA, featurePrintData: Data([1]), qualityScore: 0.5),
            candidate(path: "/dest/b.jpg", captureDate: baseDate.addingTimeInterval(25), dhash: 0xAAAA, featurePrintData: Data([2]), qualityScore: 0.4),
        ]
        let config = DeduplicateConfiguration(destinationPath: "/dest", timeWindowSeconds: 30, dhashHammingThreshold: 5)

        let clusters = DuplicateClusterer.cluster(
            candidates: candidates,
            configuration: config,
            burstWindowSeconds: 10,
            featurePrintDistance: { _, _ in 0.1 }
        )

        XCTAssertEqual(clusters.first?.kind, .nearDuplicate)
    }

    func testLowercaseHeicLivePhotosWithExcludedMovPartnersStillClusterInNearAndBurst() {
        let baseDate = Date(timeIntervalSinceReferenceDate: 0)
        // Live Photo `.MOV` partners are excluded from `candidates` by `DeduplicateScanner`.
        // ASCII `'h' > 'M'` makes `IMG_1.heic > IMG_1.MOV`; the still must still be clustered (CF-19).
        let candidates = [
            candidate(
                path: "/dest/IMG_0001.heic",
                captureDate: baseDate,
                dhash: 0xAAAA,
                featurePrintData: Data([1]),
                qualityScore: 0.8,
                pairedPath: "/dest/IMG_0001.MOV",
                isLivePhotoStill: true
            ),
            candidate(
                path: "/dest/IMG_0001_2.HEIC",
                captureDate: baseDate.addingTimeInterval(2),
                dhash: 0xAAAA,
                featurePrintData: Data([2]),
                qualityScore: 0.5,
                pairedPath: "/dest/IMG_0001.MOV",
                isLivePhotoStill: true
            ),
        ]
        let config = DeduplicateConfiguration(destinationPath: "/dest", timeWindowSeconds: 30, dhashHammingThreshold: 5)

        let clusters = DuplicateClusterer.cluster(
            candidates: candidates,
            configuration: config,
            burstWindowSeconds: 10,
            featurePrintDistance: { _, _ in 0.1 }
        )

        XCTAssertEqual(clusters.count, 1, "Live Photo stills whose .MOV partners are absent from candidates must cluster")
        XCTAssertEqual(clusters.first?.kind, .burst)
        XCTAssertEqual(
            Set(clusters.first?.members.map(\.path) ?? []),
            ["/dest/IMG_0001.heic", "/dest/IMG_0001_2.HEIC"]
        )

        // Negative: visually dissimilar Live Photo stills with absent .MOV partners must still not cluster.
        let dissimilar = DuplicateClusterer.cluster(
            candidates: candidates,
            configuration: config,
            burstWindowSeconds: 10,
            featurePrintDistance: { _, _ in 0.99 }
        )
        XCTAssertTrue(dissimilar.isEmpty)

        // Positive regression guard: when BOTH halves of RAW+JPEG pairs ARE in `candidates`,
        // each partner is attached back once without duplicating members.
        let pairedCandidates = [
            candidate(path: "/dest/IMG_0001.CR2", captureDate: baseDate, dhash: 0xAAAA, featurePrintData: Data([1]), pairedPath: "/dest/IMG_0001.JPG", isRaw: true),
            candidate(path: "/dest/IMG_0001.JPG", captureDate: baseDate, dhash: 0xAAAA, featurePrintData: Data([1]), pairedPath: "/dest/IMG_0001.CR2"),
            candidate(path: "/dest/IMG_0002.CR2", captureDate: baseDate.addingTimeInterval(2), dhash: 0xAAAA, featurePrintData: Data([2]), pairedPath: "/dest/IMG_0002.JPG", isRaw: true),
            candidate(path: "/dest/IMG_0002.JPG", captureDate: baseDate.addingTimeInterval(2), dhash: 0xAAAA, featurePrintData: Data([2]), pairedPath: "/dest/IMG_0002.CR2"),
        ]
        let pairedClusters = DuplicateClusterer.cluster(
            candidates: pairedCandidates,
            configuration: config,
            burstWindowSeconds: 10,
            featurePrintDistance: { _, _ in 0.1 }
        )
        XCTAssertEqual(pairedClusters.count, 1)
        XCTAssertEqual(pairedClusters.first?.members.count, 4)
        XCTAssertEqual(Set(pairedClusters.first?.members.map(\.path) ?? []).count, 4)
    }

    // AGENTS-INVARIANT: 14
    func testExactDuplicatePhotoKeeperHonorsFolderPriorityOverAlphabeticalPath() {
        let secondary = candidate(
            path: "/a_secondary/IMG_0001.jpg",
            qualityScore: 0.7,
            sharpness: 0.5,
            size: 500,
            folderRoot: "/a_secondary"
        )
        let primary = candidate(
            path: "/z_primary/IMG_0001.jpg",
            qualityScore: 0.7,
            sharpness: 0.5,
            size: 500,
            folderRoot: "/z_primary"
        )
        let identity = FileIdentity(size: 500, digest: "same-photo")
        let clusters = DuplicateClusterer.exactDuplicateClusters(
            candidatesByIdentity: [identity: [secondary, primary]],
            folderPriority: ["/z_primary": 0, "/a_secondary": 1]
        )

        XCTAssertEqual(clusters.count, 1)
        XCTAssertEqual(
            clusters.first?.suggestedKeeperIDs,
            [primary.id],
            "Exact-duplicate photos must honor folderPriority before alphabetical path tie-breaking (CF-42)"
        )

        // Negative / INV-14 precedence: a paired copy in a lower-priority folder must still beat
        // an unpaired copy in a higher-priority folder so the pair partner is never stranded.
        let pairedSecondary = candidate(
            path: "/a_secondary/IMG_0002.jpg",
            qualityScore: 0.7,
            sharpness: 0.5,
            size: 500,
            pairedPath: "/a_secondary/IMG_0002.CR2",
            folderRoot: "/a_secondary"
        )
        let lonePrimary = candidate(
            path: "/z_primary/IMG_0002.jpg",
            qualityScore: 0.7,
            sharpness: 0.5,
            size: 500,
            folderRoot: "/z_primary"
        )
        let pairedClusters = DuplicateClusterer.exactDuplicateClusters(
            candidatesByIdentity: [identity: [pairedSecondary, lonePrimary]],
            folderPriority: ["/z_primary": 0, "/a_secondary": 1]
        )
        XCTAssertEqual(pairedClusters.first?.suggestedKeeperIDs, [pairedSecondary.id])

        // Positive: near-duplicate tied photos also honor folderPriority.
        let baseDate = Date(timeIntervalSinceReferenceDate: 0)
        let nearClusters = DuplicateClusterer.cluster(
            candidates: [
                candidate(path: "/a_secondary/near.jpg", captureDate: baseDate, dhash: 0xAAAA, featurePrintData: Data([1]), qualityScore: 0.7, sharpness: 0.5, size: 500, folderRoot: "/a_secondary"),
                candidate(path: "/z_primary/near.jpg", captureDate: baseDate.addingTimeInterval(2), dhash: 0xAAAA, featurePrintData: Data([2]), qualityScore: 0.7, sharpness: 0.5, size: 500, folderRoot: "/z_primary"),
            ],
            configuration: DeduplicateConfiguration(destinationPath: "/z_primary", timeWindowSeconds: 30, dhashHammingThreshold: 5),
            folderPriority: ["/z_primary": 0, "/a_secondary": 1],
            featurePrintDistance: { _, _ in 0.1 }
        )
        XCTAssertEqual(nearClusters.first?.suggestedKeeperIDs, ["/z_primary/near.jpg"])
    }

    func testClustererDoesNotCreateMutableClusterFromDhashOnlyMatch() {
        let baseDate = Date(timeIntervalSinceReferenceDate: 0)
        let candidates = [
            candidate(path: "/dest/a.jpg", captureDate: baseDate, dhash: 0xAAAA, qualityScore: 0.5),
            candidate(path: "/dest/b.jpg", captureDate: baseDate.addingTimeInterval(2), dhash: 0xAAAA, qualityScore: 0.4),
        ]
        let config = DeduplicateConfiguration(destinationPath: "/dest", timeWindowSeconds: 30, dhashHammingThreshold: 5)

        let clusters = DuplicateClusterer.cluster(
            candidates: candidates,
            configuration: config,
            featurePrintDistance: { _, _ in 0.0 }
        )

        XCTAssertTrue(clusters.isEmpty, "dHash-only matches must stay review-safe and never become auto-mutable clusters")
    }

    func testRejectsPairsThatExceedDhashThreshold() {
        let baseDate = Date(timeIntervalSinceReferenceDate: 0)
        let candidates = [
            candidate(path: "/dest/a.jpg", captureDate: baseDate, dhash: 0x0000),
            candidate(path: "/dest/b.jpg", captureDate: baseDate.addingTimeInterval(2), dhash: 0xFFFF),
        ]
        let config = DeduplicateConfiguration(destinationPath: "/dest", timeWindowSeconds: 30, dhashHammingThreshold: 4)

        let clusters = DuplicateClusterer.cluster(
            candidates: candidates,
            configuration: config,
            featurePrintDistance: { _, _ in 0.0 }
        )
        XCTAssertTrue(clusters.isEmpty)
    }

    func testClustererDoesNotRequestLazyFeaturePrintsForRejectedPairs() {
        let baseDate = Date(timeIntervalSinceReferenceDate: 0)
        let requests = FeaturePrintRequestLog()
        let candidates = [
            candidate(path: "/dest/a.jpg", captureDate: baseDate, dhash: 0x0000),
            candidate(path: "/dest/b.jpg", captureDate: baseDate.addingTimeInterval(2), dhash: 0xFFFF),
            candidate(path: "/dest/c.jpg", captureDate: baseDate.addingTimeInterval(3_600), dhash: 0x0000),
        ]
        let config = DeduplicateConfiguration(destinationPath: "/dest", timeWindowSeconds: 30, dhashHammingThreshold: 4)

        let clusters = DuplicateClusterer.cluster(
            candidates: candidates,
            configuration: config,
            featurePrintDistance: { _, _ in 0.0 },
            featurePrintDataProvider: { path in
                requests.record(path)
                return Data(path.utf8)
            }
        )

        XCTAssertTrue(clusters.isEmpty)
        XCTAssertTrue(requests.paths.isEmpty, "Cheap filters should run before lazy feature blob loads")
    }

    func testClustererCachesLazyFeaturePrintRequestsAcrossDenseBurst() {
        let baseDate = Date(timeIntervalSinceReferenceDate: 0)
        let requests = FeaturePrintRequestLog()
        let candidates = [
            candidate(path: "/dest/a.jpg", captureDate: baseDate, dhash: 0xAAAA, qualityScore: 0.9),
            candidate(path: "/dest/b.jpg", captureDate: baseDate.addingTimeInterval(1), dhash: 0xAAAA, qualityScore: 0.7),
            candidate(path: "/dest/c.jpg", captureDate: baseDate.addingTimeInterval(2), dhash: 0xAAAA, qualityScore: 0.6),
        ]
        let config = DeduplicateConfiguration(
            destinationPath: "/dest",
            timeWindowSeconds: 30,
            similarityThreshold: 1.0,
            dhashHammingThreshold: 5
        )

        let clusters = DuplicateClusterer.cluster(
            candidates: candidates,
            configuration: config,
            featurePrintDistance: { _, _ in 0.1 },
            featurePrintDataProvider: { path in
                requests.record(path)
                return Data(path.utf8)
            }
        )

        XCTAssertEqual(clusters.count, 1)
        XCTAssertEqual(requests.countsByPath, ["/dest/a.jpg": 1, "/dest/b.jpg": 1, "/dest/c.jpg": 1])
    }

    func testBurstModeOffClustersFarApartVisuallySimilarPairs() {
        let baseDate = Date(timeIntervalSinceReferenceDate: 0)
        let print1 = Data([1, 2, 3])
        let print2 = Data([4, 5, 6])
        let candidates = [
            candidate(path: "/dest/a.jpg", captureDate: baseDate, dhash: 0xAAAA, featurePrintData: print1, qualityScore: 0.6),
            candidate(path: "/dest/b.jpg", captureDate: baseDate.addingTimeInterval(36_000), dhash: 0xAAAA, featurePrintData: print2, qualityScore: 0.5),
        ]
        let configBurstOn = DeduplicateConfiguration(
            destinationPath: "/dest",
            timeWindowSeconds: 30,
            burstModeEnabled: true,
            similarityThreshold: 1.0,
            dhashHammingThreshold: 5
        )
        let configBurstOff = DeduplicateConfiguration(
            destinationPath: "/dest",
            timeWindowSeconds: 30,
            burstModeEnabled: false,
            similarityThreshold: 1.0,
            dhashHammingThreshold: 5
        )

        let burstOn = DuplicateClusterer.cluster(
            candidates: candidates,
            configuration: configBurstOn,
            featurePrintDistance: { _, _ in 0.1 }
        )
        XCTAssertTrue(burstOn.isEmpty, "Far-apart pair must not cluster while burst mode is on")

        let burstOff = DuplicateClusterer.cluster(
            candidates: candidates,
            configuration: configBurstOff,
            featurePrintDistance: { _, _ in 0.1 }
        )
        XCTAssertEqual(burstOff.count, 1)
        XCTAssertEqual(burstOff.first?.kind, .nearDuplicate)
        XCTAssertEqual(burstOff.first?.members.count, 2)
    }

    func testBurstModeOffStillRespectsDhashThreshold() {
        let baseDate = Date(timeIntervalSinceReferenceDate: 0)
        let candidates = [
            candidate(path: "/dest/a.jpg", captureDate: baseDate, dhash: 0x0000),
            candidate(path: "/dest/b.jpg", captureDate: baseDate.addingTimeInterval(36_000), dhash: 0xFFFF),
        ]
        let config = DeduplicateConfiguration(
            destinationPath: "/dest",
            timeWindowSeconds: 30,
            burstModeEnabled: false,
            dhashHammingThreshold: 4
        )

        let clusters = DuplicateClusterer.cluster(
            candidates: candidates,
            configuration: config,
            featurePrintDistance: { _, _ in 0.0 }
        )
        XCTAssertTrue(clusters.isEmpty, "dHash pre-filter must still reject visually-distant pairs in burst-off mode")
    }

    func testBurstModeOffIncludesUndatedCandidates() {
        let baseDate = Date(timeIntervalSinceReferenceDate: 0)
        let candidates = [
            candidate(
                path: "/dest/undated.jpg",
                captureDate: nil,
                dhash: 0xAAAA,
                featurePrintData: Data("undated".utf8),
                qualityScore: 0.6
            ),
            candidate(
                path: "/dest/dated.jpg",
                captureDate: baseDate,
                dhash: 0xAAAA,
                featurePrintData: Data("dated".utf8),
                qualityScore: 0.5
            ),
        ]
        let config = DeduplicateConfiguration(
            destinationPath: "/dest",
            timeWindowSeconds: 30,
            burstModeEnabled: false,
            dhashHammingThreshold: 5
        )

        let clusters = DuplicateClusterer.cluster(
            candidates: candidates,
            configuration: config,
            featurePrintDistance: { _, _ in 0.0 }
        )
        XCTAssertEqual(clusters.count, 1, "Undated candidates must participate in burst-off scans")
        XCTAssertEqual(Set(clusters.first?.members.map(\.path) ?? []), ["/dest/undated.jpg", "/dest/dated.jpg"])
    }

    func testExactDuplicateClusterEmits() {
        let identity = FileIdentity(size: 100, digest: "deadbeef")
        let candidates = [
            candidate(path: "/dest/a.jpg", captureDate: nil, qualityScore: 0.9),
            candidate(path: "/dest/b.jpg", captureDate: nil, qualityScore: 0.4),
        ]
        let clusters = DuplicateClusterer.exactDuplicateClusters(candidatesByIdentity: [identity: candidates])
        XCTAssertEqual(clusters.count, 1)
        XCTAssertEqual(clusters.first?.kind, .exactDuplicate)
        XCTAssertEqual(clusters.first?.suggestedKeeperIDs, ["/dest/a.jpg"])
    }

    /// chronoframe-planning#102: the groups come from a dictionary, whose order
    /// changes between launches. The list must not.
    func testExactDuplicateGroupsAreOrderedByCaptureDateThenPath() {
        let base = Date(timeIntervalSinceReferenceDate: 0)
        var byIdentity: [FileIdentity: [PhotoCandidate]] = [:]
        var expected: [String] = []
        for index in 0..<50 {
            // Two groups share each date, so the path decides between them.
            let date = base.addingTimeInterval(TimeInterval(index / 2))
            let first = String(format: "/dest/%03d.jpg", index)
            byIdentity[FileIdentity(size: 100, digest: "digest-\(index)")] = [
                candidate(path: first + ".copy.jpg", captureDate: date),
                candidate(path: first, captureDate: date),
            ]
            expected.append(first)
        }

        let clusters = DuplicateClusterer.exactDuplicateClusters(candidatesByIdentity: byIdentity)

        XCTAssertEqual(clusters.map { $0.members[0].path }, expected)
    }

    func testNearDuplicateGroupsWithOneDateKeepTheSameOrderForAnyInputOrder() {
        let date = Date(timeIntervalSinceReferenceDate: 0)
        let candidates = (0..<12).flatMap { group -> [PhotoCandidate] in
            // Hashes far enough apart that only the two of a pair match.
            let hash = UInt64(0xFF) << UInt64((group % 8) * 8) ^ (group >= 8 ? UInt64.max : 0)
            return ["a", "b"].map {
                candidate(
                    path: String(format: "/dest/%02d-%@.jpg", group, $0),
                    captureDate: date,
                    dhash: hash,
                    featurePrintData: Data([UInt8(group)])
                )
            }
        }
        let config = DeduplicateConfiguration(destinationPath: "/dest", timeWindowSeconds: 30, dhashHammingThreshold: 2)

        func order(_ input: [PhotoCandidate]) -> [[String]] {
            DuplicateClusterer.cluster(
                candidates: input,
                configuration: config,
                featurePrintDistance: { lhs, rhs in lhs == rhs ? 0.01 : 100 }
            ).map { $0.members.map(\.path) }
        }

        let forward = order(candidates)
        XCTAssertEqual(forward.count, 12)
        XCTAssertEqual(order(candidates.reversed()), forward)
    }

    func testKeeperSuggestionReturnsOnlyOneKeeperForNearTie() {
        let members = [
            candidate(path: "/dest/a.jpg", qualityScore: 0.90),
            candidate(path: "/dest/b.jpg", qualityScore: 0.89),
            candidate(path: "/dest/c.jpg", qualityScore: 0.88),
        ]

        let suggested = DuplicateClusterer.suggestKeeperIDs(for: members)

        XCTAssertEqual(suggested, ["/dest/a.jpg"])
    }

    func testKeeperRankingKeepsQualityAheadOfOtherSignals() {
        let members = [
            candidate(path: "/dest/bigger-sharper.jpg", qualityScore: 0.80, sharpness: 1.0, size: 10_000),
            candidate(path: "/dest/better-quality.jpg", qualityScore: 0.81, sharpness: 0.1, size: 100),
        ]

        let suggested = DuplicateClusterer.suggestKeeperIDs(for: members)

        XCTAssertEqual(suggested, ["/dest/better-quality.jpg"])
    }

    func testKeeperRankingUsesSharpnessBeforeFileSize() {
        let members = [
            candidate(path: "/dest/large-blurry.jpg", qualityScore: 0.8, sharpness: 0.4, size: 20_000),
            candidate(path: "/dest/small-sharp.jpg", qualityScore: 0.8, sharpness: 0.7, size: 100),
        ]

        let suggested = DuplicateClusterer.suggestKeeperIDs(for: members)

        XCTAssertEqual(suggested, ["/dest/small-sharp.jpg"])
    }

    func testKeeperRankingUsesFileSizeBeforeResolutionAndFaces() {
        let members = [
            candidate(
                path: "/dest/big-file.jpg",
                qualityScore: 0.8,
                sharpness: 0.7,
                size: 20_000,
                pixelWidth: 800,
                pixelHeight: 600,
                faceScore: 0.2
            ),
            candidate(
                path: "/dest/high-res-face.jpg",
                qualityScore: 0.8,
                sharpness: 0.7,
                size: 10_000,
                pixelWidth: 4000,
                pixelHeight: 3000,
                faceScore: 1.0
            ),
        ]

        let suggested = DuplicateClusterer.suggestKeeperIDs(for: members)

        XCTAssertEqual(suggested, ["/dest/big-file.jpg"])
    }

    func testKeeperRankingUsesResolutionFaceRawAndPathTieBreaks() {
        XCTAssertEqual(
            DuplicateClusterer.suggestKeeperIDs(for: [
                candidate(path: "/dest/low-res.jpg", qualityScore: 0.8, sharpness: 0.7, size: 10_000, pixelWidth: 800, pixelHeight: 600),
                candidate(path: "/dest/high-res.jpg", qualityScore: 0.8, sharpness: 0.7, size: 10_000, pixelWidth: 4000, pixelHeight: 3000),
            ]),
            ["/dest/high-res.jpg"]
        )

        XCTAssertEqual(
            DuplicateClusterer.suggestKeeperIDs(for: [
                candidate(path: "/dest/lower-face.jpg", qualityScore: 0.8, sharpness: 0.7, size: 10_000, pixelWidth: 1000, pixelHeight: 1000, faceScore: 0.4),
                candidate(path: "/dest/higher-face.jpg", qualityScore: 0.8, sharpness: 0.7, size: 10_000, pixelWidth: 1000, pixelHeight: 1000, faceScore: 0.8),
            ]),
            ["/dest/higher-face.jpg"]
        )

        XCTAssertEqual(
            DuplicateClusterer.suggestKeeperIDs(for: [
                candidate(path: "/dest/jpeg.jpg", qualityScore: 0.8, sharpness: 0.7, size: 10_000, pixelWidth: 1000, pixelHeight: 1000, faceScore: 0.8),
                candidate(path: "/dest/raw.cr3", qualityScore: 0.8, sharpness: 0.7, size: 10_000, pixelWidth: 1000, pixelHeight: 1000, faceScore: 0.8, isRaw: true),
            ]),
            ["/dest/raw.cr3"]
        )

        XCTAssertEqual(
            DuplicateClusterer.suggestKeeperIDs(for: [
                candidate(path: "/dest/b.jpg", qualityScore: 0.8, sharpness: 0.7, size: 10_000, pixelWidth: 1000, pixelHeight: 1000, faceScore: 0.8),
                candidate(path: "/dest/a.jpg", qualityScore: 0.8, sharpness: 0.7, size: 10_000, pixelWidth: 1000, pixelHeight: 1000, faceScore: 0.8),
            ]),
            ["/dest/a.jpg"]
        )
    }

    func testExactDuplicateClusterAlsoReturnsSingleKeeperForNearTie() {
        let identity = FileIdentity(size: 100, digest: "deadbeef")
        let candidates = [
            candidate(path: "/dest/a.jpg", qualityScore: 0.90, size: 100),
            candidate(path: "/dest/b.jpg", qualityScore: 0.89, size: 120),
        ]

        let clusters = DuplicateClusterer.exactDuplicateClusters(candidatesByIdentity: [identity: candidates])

        XCTAssertEqual(clusters.first?.suggestedKeeperIDs, ["/dest/a.jpg"])
        XCTAssertEqual(clusters.first?.bytesIfPruned, 120)
    }

    func testKeeperRankingUsesExpressionTieBreakers() {
        XCTAssertEqual(
            DuplicateClusterer.suggestKeeperIDs(for: [
                candidate(path: "/dest/closed-eyes.jpg", qualityScore: 0.8, sharpness: 0.7, size: 10_000, pixelWidth: 1000, pixelHeight: 1000, faceScore: 0.8, eyesOpenScore: 0.2, smileScore: 0.9),
                candidate(path: "/dest/open-eyes.jpg", qualityScore: 0.8, sharpness: 0.7, size: 10_000, pixelWidth: 1000, pixelHeight: 1000, faceScore: 0.8, eyesOpenScore: 0.9, smileScore: 0.1),
            ]),
            ["/dest/open-eyes.jpg"]
        )

        XCTAssertEqual(
            DuplicateClusterer.suggestKeeperIDs(for: [
                candidate(path: "/dest/neutral.jpg", qualityScore: 0.8, sharpness: 0.7, size: 10_000, pixelWidth: 1000, pixelHeight: 1000, faceScore: 0.8, eyesOpenScore: 0.9, smileScore: 0.2),
                candidate(path: "/dest/smile.jpg", qualityScore: 0.8, sharpness: 0.7, size: 10_000, pixelWidth: 1000, pixelHeight: 1000, faceScore: 0.8, eyesOpenScore: 0.9, smileScore: 0.8),
            ]),
            ["/dest/smile.jpg"]
        )
    }

    func testClusterAnnotatorBuildsConfidenceMatchAndKeeperReasoning() throws {
        let baseDate = Date(timeIntervalSinceReferenceDate: 0)
        let keeper = candidate(
            path: "/dest/keeper.cr3",
            captureDate: baseDate,
            qualityScore: 0.9,
            sharpness: 0.8,
            size: 420_000,
            pixelWidth: 2400,
            pixelHeight: 1800,
            faceScore: 0.7,
            isRaw: true,
            eyesOpenScore: 0.9,
            smileScore: 0.8
        )
        let runnerUp = candidate(
            path: "/dest/runner.jpg",
            captureDate: baseDate.addingTimeInterval(2),
            qualityScore: 0.6,
            sharpness: 0.5,
            size: 110_000,
            pixelWidth: 2000,
            pixelHeight: 1500,
            faceScore: 0.6,
            eyesOpenScore: 0.2,
            smileScore: 0.3
        )
        let cluster = DuplicateCluster(
            kind: .burst,
            members: [keeper, runnerUp],
            suggestedKeeperIDs: [keeper.path],
            bytesIfPruned: runnerUp.size
        )

        let annotation = ClusterAnnotator.annotate(
            cluster: cluster,
            pairwiseMatches: [
                PairwiseMatch(
                    lhsPath: keeper.path,
                    rhsPath: runnerUp.path,
                    visionDistance: 0.08,
                    dhashDistance: 2,
                    timeDeltaSeconds: 2
                ),
            ],
            configuration: DeduplicateConfiguration(destinationPath: "/dest")
        )

        XCTAssertEqual(annotation.confidence, .high)
        XCTAssertEqual(annotation.matchReason.kind, .burst)
        XCTAssertEqual(try XCTUnwrap(annotation.matchReason.timeDeltaSeconds), 2, accuracy: 0.0001)
        XCTAssertEqual(annotation.matchReason.averageVisionDistance, 0.08)
        XCTAssertEqual(annotation.matchReason.minVisionDistance, 0.08)
        XCTAssertEqual(annotation.matchReason.averageDhashDistance, 2)
        XCTAssertTrue(annotation.warnings.isEmpty)

        let factors = try XCTUnwrap(annotation.keeperReason?.factors)
        XCTAssertTrue(factors.contains(.eyesOpen))
        XCTAssertTrue(factors.contains(.isRaw))
        XCTAssertTrue(factors.contains { factor in
            if case .betterOverallQuality(let delta) = factor { return delta > 0.29 }
            return false
        })
        XCTAssertTrue(factors.contains { factor in
            if case .betterSharpness(let delta) = factor { return delta > 0.29 }
            return false
        })
        XCTAssertTrue(factors.contains { factor in
            if case .sharperFaces(let delta) = factor { return delta > 0.09 }
            return false
        })
        XCTAssertTrue(factors.contains { factor in
            if case .betterExpression(let delta) = factor { return delta > 0.49 }
            return false
        })
        XCTAssertTrue(factors.contains { factor in
            if case .higherResolution(let scale) = factor { return scale > 1.4 }
            return false
        })
        XCTAssertTrue(factors.contains { factor in
            if case .largerFile(let delta) = factor { return delta == 310_000 }
            return false
        })
    }

    func testClusterConfidenceScorerCoversThresholdsWarningsAndEditedVariants() {
        let exactCluster = DuplicateCluster(kind: .exactDuplicate, members: [], suggestedKeeperIDs: [], bytesIfPruned: 0)
        XCTAssertEqual(
            ClusterConfidenceScorer.score(
                cluster: exactCluster,
                matchReason: MatchReason(kind: .exactDuplicate),
                warnings: []
            ),
            .high
        )

        let nearCluster = DuplicateCluster(kind: .nearDuplicate, members: [], suggestedKeeperIDs: [], bytesIfPruned: 0)
        XCTAssertEqual(
            ClusterConfidenceScorer.score(
                cluster: nearCluster,
                matchReason: MatchReason(timeDeltaSeconds: 2, averageVisionDistance: 0.05, kind: .nearDuplicate),
                warnings: []
            ),
            .high
        )
        XCTAssertEqual(
            ClusterConfidenceScorer.score(
                cluster: nearCluster,
                matchReason: MatchReason(averageVisionDistance: 0.31, kind: .nearDuplicate),
                warnings: []
            ),
            .low
        )
        XCTAssertEqual(
            ClusterConfidenceScorer.score(
                cluster: nearCluster,
                matchReason: MatchReason(timeDeltaSeconds: 20, averageVisionDistance: 0.2, kind: .nearDuplicate),
                warnings: []
            ),
            .medium
        )
        XCTAssertEqual(
            ClusterConfidenceScorer.score(
                cluster: nearCluster,
                matchReason: MatchReason(timeDeltaSeconds: 2, averageVisionDistance: 0.05, kind: .nearDuplicate),
                warnings: [.textOverlayDetected]
            ),
            .low
        )

        let editedCluster = DuplicateCluster(kind: .editedVariant, members: [], suggestedKeeperIDs: [], bytesIfPruned: 0)
        XCTAssertEqual(
            ClusterConfidenceScorer.score(
                cluster: editedCluster,
                matchReason: MatchReason(timeDeltaSeconds: 2, averageVisionDistance: 0.2, kind: .editedVariant),
                warnings: []
            ),
            .low
        )
    }

    func testSafetyWarningDetectorFlagsRiskyNonExactClusters() {
        let baseDate = Date(timeIntervalSinceReferenceDate: 0)
        let cluster = DuplicateCluster(
            kind: .nearDuplicate,
            members: [
                candidate(
                    path: "/dest/a.jpg",
                    captureDate: baseDate,
                    qualityScore: 0.8,
                    sharpness: 0.8,
                    pixelWidth: 4000,
                    pixelHeight: 3000,
                    faceScore: 0.9
                ),
                candidate(
                    path: "/dest/b.jpg",
                    captureDate: baseDate.addingTimeInterval(600),
                    qualityScore: 0.7,
                    sharpness: 0.2,
                    pixelWidth: 3000,
                    pixelHeight: 4000,
                    faceScore: 0.1
                ),
            ],
            suggestedKeeperIDs: ["/dest/a.jpg"],
            bytesIfPruned: 100
        )

        let warnings = SafetyWarningDetector.detect(cluster: cluster, pairwiseMatches: [])
        XCTAssertTrue(warnings.contains { warning in
            if case .differentPeople(let delta) = warning { return delta == 2 }
            return false
        })
        XCTAssertTrue(warnings.contains { warning in
            if case .differentFraming(let delta) = warning { return delta > 0.1 }
            return false
        })
        XCTAssertTrue(warnings.contains { warning in
            if case .largeTimeGap(let seconds) = warning { return seconds == 600 }
            return false
        })
        XCTAssertTrue(warnings.contains(.significantExposureDifference))

        let exact = DuplicateCluster(
            kind: .exactDuplicate,
            members: cluster.members,
            suggestedKeeperIDs: cluster.suggestedKeeperIDs,
            bytesIfPruned: cluster.bytesIfPruned
        )
        XCTAssertTrue(SafetyWarningDetector.detect(cluster: exact, pairwiseMatches: []).isEmpty)
    }


    // MARK: - DeduplicationPlanner

    /// Verifies step 5 of the planner — a RAW half of a RAW+JPEG pair
    /// sitting outside any duplicate cluster has no identical copy in the
    /// scan, so deleting its JPEG counterpart inside the cluster must NOT
    /// fan it into the plan, even with the RAW pairing toggle on (INV-14).
    /// Mirrors the "partner outside cluster" pattern used by
    /// `testPlannerHonorsPairTogglesIndependently`.
    // AGENTS-INVARIANT: 14
    func testPlannerLeavesUniqueRawPartnerWhenToggleEnabled() {
        let jpeg = candidate(path: "/dest/IMG.JPG", pairedPath: "/dest/IMG.CR2")
        let other = candidate(path: "/dest/OTHER.JPG")

        let cluster = DuplicateCluster(
            kind: .nearDuplicate,
            members: [jpeg, other],
            suggestedKeeperIDs: ["/dest/OTHER.JPG"],
            bytesIfPruned: 200
        )
        let decisions = DedupeDecisions(byPath: [
            "/dest/IMG.JPG": .delete,
            "/dest/OTHER.JPG": .keep,
        ])
        let config = DeduplicateConfiguration(destinationPath: "/dest", treatRawJpegPairsAsUnit: true)

        let plan = DeduplicationPlanner.plan(decisions: decisions, clusters: [cluster], configuration: config, snapshot: testScanSnapshot(for: [cluster]))
        let paths = Set(plan.pathsToDelete)
        XCTAssertTrue(paths.contains("/dest/IMG.JPG"))
        XCTAssertFalse(paths.contains("/dest/IMG.CR2"), "A RAW partner outside every cluster is unique content and must stay")
        XCTAssertFalse(paths.contains("/dest/OTHER.JPG"))
    }

    /// Regression for Finding #1: with `treatRawJpegPairsAsUnit = true`
    /// and the RAW and JPEG both inside a low/medium-confidence cluster
    /// (no auto-suggested deletes), marking ONLY the JPEG Delete must
    /// NOT delete the RAW. Both halves are visually "Keep" in the UI
    /// before the user's action; pair-fanout silently deleting the
    /// unmarked partner is the data-loss surface the fix closes.
    func testPlannerDoesNotFanOutDefaultKeepPartnerWithinSameCluster() {
        let raw = candidate(path: "/dest/IMG.CR2", pairedPath: "/dest/IMG.JPG")
        let jpeg = candidate(path: "/dest/IMG.JPG", pairedPath: "/dest/IMG.CR2")
        let cluster = DuplicateCluster(
            kind: .nearDuplicate,
            members: [raw, jpeg],
            suggestedKeeperIDs: ["/dest/IMG.CR2"],
            bytesIfPruned: 100
        )
        // No annotation → confidence defaults to medium → canAutoSelectDeletes
        // is false → both members start at defaultKeep. User explicitly
        // marks only the JPEG Delete.
        let decisions = DedupeDecisions(byPath: [
            "/dest/IMG.JPG": .delete,
        ])
        let config = DeduplicateConfiguration(destinationPath: "/dest", treatRawJpegPairsAsUnit: true)

        let plan = DeduplicationPlanner.plan(decisions: decisions, clusters: [cluster], configuration: config, snapshot: testScanSnapshot(for: [cluster]))
        let paths = Set(plan.pathsToDelete)
        XCTAssertFalse(paths.contains("/dest/IMG.CR2"),
            "Finding #1: defaultKeep RAW partner must NOT be fanned into the plan")
        // Step 2 rescued the JPEG via Keep-wins, so plan is empty.
        XCTAssertTrue(paths.isEmpty,
            "Pair Keep-wins should rescue the marked-Delete half, leaving the cluster intact")
    }

    // MARK: - Sidecar fanout (PR D) — extends pair-as-unit Keep-wins to sidecars

    /// A sidecar is trashed with its parent when every photo that references it
    /// is also being deleted.
    // AGENTS-INVARIANT: 14
    func testPlannerTrashesSidecarWhenEveryOwnerIsDeleted() {
        let keeper = candidate(path: "/dest/KEEP.JPG")
        let dupe = candidate(path: "/dest/DUPE.JPG", sidecarPaths: ["/dest/DUPE.xmp"])
        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: [keeper, dupe],
            suggestedKeeperIDs: ["/dest/KEEP.JPG"],
            bytesIfPruned: 100
        )
        let decisions = DedupeDecisions(byPath: [
            "/dest/KEEP.JPG": .keep,
            "/dest/DUPE.JPG": .delete,
        ])
        let config = DeduplicateConfiguration(destinationPath: "/dest")

        let plan = DeduplicationPlanner.plan(decisions: decisions, clusters: [cluster], configuration: config, snapshot: testScanSnapshot(for: [cluster]))
        let paths = Set(plan.pathsToDelete)
        XCTAssertTrue(paths.contains("/dest/DUPE.JPG"))
        XCTAssertTrue(paths.contains("/dest/DUPE.xmp"), "Sidecar must travel with its deleted parent")
        XCTAssertEqual(
            plan.items.first { $0.path == "/dest/DUPE.xmp" }?.pairOrigin, .sidecar
        )
        // Receipt exhaustiveness: the sidecar carries owning-cluster metadata.
        XCTAssertEqual(
            plan.items.first { $0.path == "/dest/DUPE.xmp" }?.owningClusterID, cluster.id
        )
    }

    /// A sidecar shared across a basename unit survives when ANY owner is kept —
    /// Keep-wins. Deleting the JPEG must not delete a sidecar the kept RAW
    /// (or another kept owner) still depends on.
    // AGENTS-INVARIANT: 14
    func testPlannerKeepsSidecarSharedWithASurvivingOwner() {
        // RAW and JPEG share IMG.xmp; both are cluster members; only JPEG deleted.
        let raw = candidate(path: "/dest/IMG.CR2", pairedPath: "/dest/IMG.JPG", sidecarPaths: ["/dest/IMG.xmp"])
        let jpeg = candidate(path: "/dest/IMG.JPG", pairedPath: "/dest/IMG.CR2", sidecarPaths: ["/dest/IMG.xmp"])
        let other = candidate(path: "/dest/OTHER.JPG")
        // Disable pairing so the JPEG deletion is NOT rescued by pair Keep-wins —
        // isolating the sidecar guard itself.
        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: [raw, jpeg, other],
            suggestedKeeperIDs: ["/dest/IMG.CR2"],
            bytesIfPruned: 100
        )
        let decisions = DedupeDecisions(byPath: [
            "/dest/IMG.CR2": .keep,
            "/dest/IMG.JPG": .delete,
            "/dest/OTHER.JPG": .keep,
        ])
        let config = DeduplicateConfiguration(destinationPath: "/dest", treatRawJpegPairsAsUnit: false)

        let plan = DeduplicationPlanner.plan(decisions: decisions, clusters: [cluster], configuration: config, snapshot: testScanSnapshot(for: [cluster]))
        let paths = Set(plan.pathsToDelete)
        XCTAssertTrue(paths.contains("/dest/IMG.JPG"))
        XCTAssertFalse(
            paths.contains("/dest/IMG.xmp"),
            "Sidecar shared with the surviving RAW must NOT be deleted (Keep-wins)"
        )
    }

    /// A copied Takeout `.json` follows its photo to the Trash, and the kept
    /// photo's own `.json` stays (Keep-wins, one owner each).
    // AGENTS-INVARIANT: 14
    func testPlannerTrashesTheTakeoutJSONOfADeletedPhotoAndKeepsTheKeepersOwn() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeduplicateTakeoutJSONTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        for name in ["KEEP.jpg", "KEEP.jpg.json", "DUPE.jpg", "DUPE.jpg.supplemental-metadata.json"] {
            XCTAssertTrue(FileManager.default.createFile(atPath: directory.appendingPathComponent(name).path, contents: Data(name.utf8)))
        }
        let keep = directory.appendingPathComponent("KEEP.jpg").path
        let dupe = directory.appendingPathComponent("DUPE.jpg").path
        let keepJSON = directory.appendingPathComponent("KEEP.jpg.json").path
        let dupeJSON = directory.appendingPathComponent("DUPE.jpg.supplemental-metadata.json").path
        let sidecars = DeduplicatePairDetector.detectSidecars(for: [keep, dupe])
        XCTAssertEqual(sidecars[keep], [keepJSON])
        XCTAssertEqual(sidecars[dupe], [dupeJSON])

        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: [
                candidate(path: keep, sidecarPaths: sidecars[keep] ?? []),
                candidate(path: dupe, sidecarPaths: sidecars[dupe] ?? []),
            ],
            suggestedKeeperIDs: [keep],
            bytesIfPruned: 100
        )
        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: [keep: .keep, dupe: .delete]),
            clusters: [cluster],
            configuration: DeduplicateConfiguration(destinationPath: directory.path),
            snapshot: testScanSnapshot(for: [cluster])
        )

        let paths = Set(plan.pathsToDelete)
        XCTAssertTrue(paths.contains(dupe))
        XCTAssertTrue(paths.contains(dupeJSON), "the json travels with its deleted photo")
        XCTAssertEqual(plan.items.first { $0.path == dupeJSON }?.pairOrigin, .sidecar)
        XCTAssertFalse(paths.contains(keepJSON), "the kept photo's json stays")
        XCTAssertFalse(paths.contains(keep))
    }

    /// Builds a real directory with `IMG_1234.HEIC` and `IMG_1234.JPG`, which
    /// both own the iPhone edit sidecar `IMG_E1234.AAE`, and returns the
    /// detected sidecar paths (so the cases fail until `.aae` is a sidecar).
    private func makeSharedAAEFixture() throws -> (heic: String, jpg: String, other: String, sidecar: String, sidecarPaths: [String: [String]]) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeduplicateAAETests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let names = ["IMG_1234.HEIC", "IMG_1234.JPG", "OTHER.JPG", "IMG_E1234.AAE"]
        for name in names {
            XCTAssertTrue(FileManager.default.createFile(
                atPath: directory.appendingPathComponent(name).path,
                contents: Data(name.utf8)
            ))
        }
        let heic = directory.appendingPathComponent("IMG_1234.HEIC").path
        let jpg = directory.appendingPathComponent("IMG_1234.JPG").path
        let other = directory.appendingPathComponent("OTHER.JPG").path
        let sidecar = directory.appendingPathComponent("IMG_E1234.AAE").path
        return (heic, jpg, other, sidecar, DeduplicatePairDetector.detectSidecars(for: [heic, jpg, other]))
    }

    /// An `.aae` edit sidecar shared by two photos survives while either owner is kept.
    // AGENTS-INVARIANT: 14
    func testAAEOwnedByTwoPhotosSurvivesWhenEitherIsKept() throws {
        let fixture = try makeSharedAAEFixture()
        XCTAssertEqual(fixture.sidecarPaths[fixture.heic], [fixture.sidecar])
        XCTAssertEqual(fixture.sidecarPaths[fixture.jpg], [fixture.sidecar])

        for (kept, deleted) in [(fixture.heic, fixture.jpg), (fixture.jpg, fixture.heic)] {
            let keptCandidate = candidate(path: kept, sidecarPaths: fixture.sidecarPaths[kept] ?? [])
            let deletedCandidate = candidate(path: deleted, sidecarPaths: fixture.sidecarPaths[deleted] ?? [])
            let cluster = DuplicateCluster(
                kind: .exactDuplicate,
                members: [keptCandidate, deletedCandidate],
                suggestedKeeperIDs: [kept],
                bytesIfPruned: 100
            )
            let decisions = DedupeDecisions(byPath: [kept: .keep, deleted: .delete])
            let config = DeduplicateConfiguration(
                destinationPath: (fixture.heic as NSString).deletingLastPathComponent,
                treatRawJpegPairsAsUnit: false
            )

            let plan = DeduplicationPlanner.plan(
                decisions: decisions,
                clusters: [cluster],
                configuration: config,
                snapshot: testScanSnapshot(for: [cluster])
            )
            let paths = Set(plan.pathsToDelete)
            XCTAssertTrue(paths.contains(deleted))
            XCTAssertFalse(paths.contains(fixture.sidecar), "Shared .aae must survive while \(kept) is kept")
        }
    }

    /// The shared `.aae` is trashed only when every owner is trashed.
    // AGENTS-INVARIANT: 14
    func testAAETrashedOnlyWhenEveryOwnerIsTrashed() throws {
        let fixture = try makeSharedAAEFixture()
        XCTAssertEqual(fixture.sidecarPaths[fixture.heic], [fixture.sidecar])
        XCTAssertEqual(fixture.sidecarPaths[fixture.jpg], [fixture.sidecar])

        let heic = candidate(path: fixture.heic, sidecarPaths: fixture.sidecarPaths[fixture.heic] ?? [])
        let jpg = candidate(path: fixture.jpg, sidecarPaths: fixture.sidecarPaths[fixture.jpg] ?? [])
        let other = candidate(path: fixture.other)
        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: [heic, jpg, other],
            suggestedKeeperIDs: [fixture.other],
            bytesIfPruned: 100
        )
        let decisions = DedupeDecisions(byPath: [
            fixture.heic: .delete,
            fixture.jpg: .delete,
            fixture.other: .keep,
        ])
        let config = DeduplicateConfiguration(
            destinationPath: (fixture.heic as NSString).deletingLastPathComponent,
            treatRawJpegPairsAsUnit: false
        )

        let plan = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [cluster],
            configuration: config,
            snapshot: testScanSnapshot(for: [cluster])
        )
        let paths = Set(plan.pathsToDelete)
        XCTAssertTrue(paths.contains(fixture.sidecar), "Every owner is trashed, so the shared .aae goes with them")
        XCTAssertEqual(plan.items.first { $0.path == fixture.sidecar }?.pairOrigin, .sidecar)
    }

    /// Finding #2: a sidecar shared with an owner that is **not** a
    /// duplicate-cluster member (a surviving singleton, e.g. `A.heic` next to
    /// a clustered `A.jpg`) must survive. The planner only ever saw the
    /// clustered owner, so without the scanner's complete reverse
    /// sidecar-ownership map it concluded "every owner is deleted" and trashed
    /// the sidecar a surviving photo still depends on.
    // AGENTS-INVARIANT: 14
    func testPlannerKeepsSidecarSharedWithSurvivingSingletonOwner() {
        // A.jpg is clustered and deleted; A.heic is a singleton outside any
        // cluster; both reference A.xmp. Only A.jpg reaches the planner.
        let jpeg = candidate(path: "/dest/A.jpg", sidecarPaths: ["/dest/A.xmp"])
        let twin = candidate(path: "/dest/A2.jpg")
        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: [jpeg, twin],
            suggestedKeeperIDs: ["/dest/A2.jpg"],
            bytesIfPruned: 100
        )
        let decisions = DedupeDecisions(byPath: [
            "/dest/A.jpg": .delete,
            "/dest/A2.jpg": .keep,
        ])
        let config = DeduplicateConfiguration(destinationPath: "/dest")

        // Without the complete owner map the gate is blind to A.heic and the
        // sidecar is (wrongly) deleted — the pre-fix behavior this guards.
        let blindPlan = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [cluster],
            configuration: config,
            snapshot: testScanSnapshot(for: [cluster])
        )
        XCTAssertTrue(
            Set(blindPlan.pathsToDelete).contains("/dest/A.xmp"),
            "Sanity: with no owner map the planner can't see the singleton owner"
        )

        // With the scanner's complete map, A.heic is a visible surviving owner
        // and the sidecar must be kept (Keep-wins).
        let fullPlan = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [cluster],
            configuration: config,
            snapshot: testScanSnapshot(
                for: [cluster],
                sidecarOwners: ["/dest/A.xmp": ["/dest/A.jpg", "/dest/A.heic"]]
            )
        )
        let fullPaths = Set(fullPlan.pathsToDelete)
        XCTAssertTrue(fullPaths.contains("/dest/A.jpg"))
        XCTAssertFalse(
            fullPaths.contains("/dest/A.xmp"),
            "Sidecar shared with surviving singleton A.heic must NOT be deleted (Finding #2)"
        )
    }

    /// The companion to the singleton-owner guard: when the complete owner map
    /// shows EVERY owner of a sidecar is being deleted, the sidecar is deleted
    /// with them.
    // AGENTS-INVARIANT: 14
    func testPlannerDeletesSidecarWhenEveryKnownOwnerIsDeleted() {
        let jpeg = candidate(path: "/dest/A.jpg", sidecarPaths: ["/dest/A.xmp"])
        let twin = candidate(path: "/dest/A2.jpg")
        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: [jpeg, twin],
            suggestedKeeperIDs: ["/dest/A2.jpg"],
            bytesIfPruned: 100
        )
        let decisions = DedupeDecisions(byPath: [
            "/dest/A.jpg": .delete,
            "/dest/A2.jpg": .keep,
        ])
        let config = DeduplicateConfiguration(destinationPath: "/dest")

        let plan = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [cluster],
            configuration: config,
            snapshot: testScanSnapshot(
                for: [cluster],
                sidecarOwners: ["/dest/A.xmp": ["/dest/A.jpg"]]
            )
        )
        let paths = Set(plan.pathsToDelete)
        XCTAssertTrue(paths.contains("/dest/A.jpg"))
        XCTAssertTrue(
            paths.contains("/dest/A.xmp"),
            "Sidecar whose every owner is deleted must travel with them"
        )
    }

    /// Conservative guard: even when a sidecar's only listed owner is deleted,
    /// a surviving pair partner that shares the basename keeps it. (The partner
    /// shares the sidecar on disk even if the planner only sees it via pairing.)
    // AGENTS-INVARIANT: 14
    func testPlannerKeepsSidecarWhenOwnersPairPartnerSurvives() {
        // Only the JPEG lists the sidecar; its RAW partner survives outside the
        // cluster (added via pair fanout would delete it — but here pairing is
        // off so the RAW is simply not deleted).
        let jpeg = candidate(path: "/dest/IMG.JPG", pairedPath: "/dest/IMG.CR2", sidecarPaths: ["/dest/IMG.xmp"])
        let twin = candidate(path: "/dest/IMG2.JPG")
        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: [jpeg, twin],
            suggestedKeeperIDs: ["/dest/IMG2.JPG"],
            bytesIfPruned: 100
        )
        let decisions = DedupeDecisions(byPath: [
            "/dest/IMG.JPG": .delete,
            "/dest/IMG2.JPG": .keep,
        ])
        // Pairing disabled → RAW partner is not fanned into the plan → survives.
        let config = DeduplicateConfiguration(destinationPath: "/dest", treatRawJpegPairsAsUnit: false)

        let plan = DeduplicationPlanner.plan(decisions: decisions, clusters: [cluster], configuration: config, snapshot: testScanSnapshot(for: [cluster]))
        let paths = Set(plan.pathsToDelete)
        XCTAssertTrue(paths.contains("/dest/IMG.JPG"))
        XCTAssertFalse(
            paths.contains("/dest/IMG.xmp"),
            "Surviving pair partner sharing the basename must keep the sidecar"
        )
    }

    func testPlannerRefusesAllDelete() {
        let a = candidate(path: "/dest/a.jpg")
        let b = candidate(path: "/dest/b.jpg")
        let cluster = DuplicateCluster(
            kind: .burst,
            members: [a, b],
            suggestedKeeperIDs: [],
            bytesIfPruned: 200
        )
        let decisions = DedupeDecisions(byPath: [
            "/dest/a.jpg": .delete,
            "/dest/b.jpg": .delete,
        ])
        let plan = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [cluster],
            configuration: DeduplicateConfiguration(destinationPath: "/dest"),
            snapshot: testScanSnapshot(for: [cluster])
        )
        XCTAssertTrue(plan.items.isEmpty, "Safety rail: never delete every member of a cluster")
    }

    func testPlannerFailsClosedWhenMutationIdentityIsMissing() {
        let keep = candidate(path: "/dest/keep.jpg")
        let delete = candidate(path: "/dest/delete.jpg")
        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: [keep, delete],
            suggestedKeeperIDs: [keep.id],
            bytesIfPruned: delete.size
        )
        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: [keep.path: .keep, delete.path: .delete]),
            clusters: [cluster],
            configuration: DeduplicateConfiguration(destinationPath: "/dest"),
            snapshot: DeduplicateScanSnapshot()
        )
        XCTAssertTrue(plan.items.isEmpty)
    }

    /// Regression: previously the executor collapsed both pair toggles
    /// into a single `pairs` boolean, so disabling RAW pairing while
    /// Live Photo pairing remained enabled still deleted RAW partners.
    /// With the planner each toggle is honored independently.
    ///
    /// To isolate the toggle's effect on *pair expansion* (the partner
    /// is otherwise outside the cluster), this test uses a setup where
    /// only the JPEG is a cluster member; the RAW is referenced via
    /// `pairedPath` only.
    func testPlannerHonorsPairTogglesIndependently() {
        let jpeg = candidate(path: "/dest/IMG.JPG", pairedPath: "/dest/IMG.CR2")
        let other = candidate(path: "/dest/OTHER.JPG", qualityScore: 0.9)
        let cluster = DuplicateCluster(
            kind: .nearDuplicate,
            members: [jpeg, other],
            suggestedKeeperIDs: ["/dest/OTHER.JPG"],
            bytesIfPruned: 100
        )
        let decisions = DedupeDecisions(byPath: [
            "/dest/IMG.JPG": .delete,
            "/dest/OTHER.JPG": .keep,
        ])

        // RAW pairing OFF; Live Photo ON. RAW partner must stay.
        let configRawOff = DeduplicateConfiguration(
            destinationPath: "/dest",
            treatRawJpegPairsAsUnit: false,
            treatLivePhotoPairsAsUnit: true
        )
        let planRawOff = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [cluster],
            configuration: configRawOff,
            snapshot: testScanSnapshot(for: [cluster])
        )
        XCTAssertTrue(Set(planRawOff.pathsToDelete).contains("/dest/IMG.JPG"))
        XCTAssertFalse(
            Set(planRawOff.pathsToDelete).contains("/dest/IMG.CR2"),
            "RAW partner must NOT be expanded when RAW pairing is off"
        )

        // RAW pairing ON: partner is expanded.
        let configRawOn = DeduplicateConfiguration(
            destinationPath: "/dest",
            treatRawJpegPairsAsUnit: true,
            treatLivePhotoPairsAsUnit: true
        )
        let planRawOn = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [cluster],
            configuration: configRawOn,
            snapshot: testScanSnapshot(for: [cluster])
        )
        // INV-14: the RAW sits outside every cluster, so it is unique and
        // stays whichever way the toggle is set.
        XCTAssertFalse(Set(planRawOn.pathsToDelete).contains("/dest/IMG.CR2"))
    }

    /// Live Photo pairing toggle is honored independently of the
    /// RAW+JPEG toggle: with Live Photo OFF and RAW ON, a deleted HEIC
    /// must not pull the MOV partner into the plan via expansion.
    func testPlannerHonorsLivePhotoToggleIndependently() {
        let heic = candidate(
            path: "/dest/IMG.HEIC",
            pairedPath: "/dest/IMG.MOV",
            isLivePhotoStill: true
        )
        let other = candidate(path: "/dest/OTHER.HEIC", qualityScore: 0.9)
        let cluster = DuplicateCluster(
            kind: .burst,
            members: [heic, other],
            suggestedKeeperIDs: ["/dest/OTHER.HEIC"],
            bytesIfPruned: 100
        )
        let decisions = DedupeDecisions(byPath: [
            "/dest/IMG.HEIC": .delete,
            "/dest/OTHER.HEIC": .keep,
        ])

        let configLivePhotoOff = DeduplicateConfiguration(
            destinationPath: "/dest",
            treatRawJpegPairsAsUnit: true,
            treatLivePhotoPairsAsUnit: false
        )
        let plan = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [cluster],
            configuration: configLivePhotoOff,
            snapshot: testScanSnapshot(for: [cluster])
        )
        XCTAssertTrue(Set(plan.pathsToDelete).contains("/dest/IMG.HEIC"))
        XCTAssertFalse(
            Set(plan.pathsToDelete).contains("/dest/IMG.MOV"),
            "MOV partner must not be expanded when Live Photo pairing is off"
        )
    }

    /// `pairKeepOverrides` lets the user preserve a singleton pair partner
    /// (the common case is a Live Photo MOV that is not itself a cluster
    /// member). Without the override, deleting the paired HEIC would
    /// expand into a MOV delete via step 5; with the override, the MOV is
    /// preserved while the HEIC still goes.
    func testPlannerHonorsPairKeepOverridesForSingletonPartner() {
        let heic = candidate(
            path: "/dest/IMG.HEIC",
            pairedPath: "/dest/IMG.MOV",
            isLivePhotoStill: true
        )
        let other = candidate(
            path: "/dest/OTHER.HEIC",
            qualityScore: 0.9,
            pairedPath: "/dest/OTHER.MOV",
            isLivePhotoStill: true
        )
        let cluster = DuplicateCluster(
            kind: .burst,
            members: [heic, other],
            suggestedKeeperIDs: ["/dest/OTHER.HEIC"],
            bytesIfPruned: 100
        )
        let config = DeduplicateConfiguration(
            destinationPath: "/dest",
            treatRawJpegPairsAsUnit: true,
            treatLivePhotoPairsAsUnit: true
        )

        // Baseline: no override, the MOV partner is expanded into the plan.
        let baselineDecisions = DedupeDecisions(byPath: [
            "/dest/IMG.HEIC": .delete,
            "/dest/OTHER.HEIC": .keep,
        ])
        let baselinePlan = DeduplicationPlanner.plan(
            decisions: baselineDecisions,
            clusters: [cluster],
            configuration: config,
            snapshot: testScanSnapshot(for: [cluster])
        )
        XCTAssertTrue(
            Set(baselinePlan.pathsToDelete).contains("/dest/IMG.MOV"),
            "Without override, MOV must be expanded — guards the regression direction"
        )

        // With the override on the singleton MOV partner, only the HEIC is
        // deleted; the user's explicit Keep on the MOV wins.
        let overrideDecisions = DedupeDecisions(
            byPath: [
                "/dest/IMG.HEIC": .delete,
                "/dest/OTHER.HEIC": .keep,
            ],
            pairKeepOverrides: ["/dest/IMG.MOV"]
        )
        let overridePlan = DeduplicationPlanner.plan(
            decisions: overrideDecisions,
            clusters: [cluster],
            configuration: config,
            snapshot: testScanSnapshot(for: [cluster])
        )
        let overridePaths = Set(overridePlan.pathsToDelete)
        XCTAssertTrue(overridePaths.contains("/dest/IMG.HEIC"))
        XCTAssertFalse(
            overridePaths.contains("/dest/IMG.MOV"),
            "pairKeepOverrides must prevent MOV partner expansion"
        )
    }

    /// Both pair toggles off: pairs are completely independent, no
    /// expansion of any kind. Whatever the user (or the suggestion
    /// engine) decided per path is what happens.
    func testPlannerHonorsBothPairTogglesOff() {
        let jpeg = candidate(path: "/dest/IMG.JPG", pairedPath: "/dest/IMG.CR2")
        let heic = candidate(
            path: "/dest/LIVE.HEIC",
            pairedPath: "/dest/LIVE.MOV",
            isLivePhotoStill: true
        )
        let other = candidate(path: "/dest/OTHER.JPG", qualityScore: 0.9)
        let cluster = DuplicateCluster(
            kind: .nearDuplicate,
            members: [jpeg, heic, other],
            suggestedKeeperIDs: ["/dest/OTHER.JPG"],
            bytesIfPruned: 200
        )
        let decisions = DedupeDecisions(byPath: [
            "/dest/IMG.JPG": .delete,
            "/dest/LIVE.HEIC": .delete,
            "/dest/OTHER.JPG": .keep,
        ])

        let configBothOff = DeduplicateConfiguration(
            destinationPath: "/dest",
            treatRawJpegPairsAsUnit: false,
            treatLivePhotoPairsAsUnit: false
        )
        let plan = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [cluster],
            configuration: configBothOff,
            snapshot: testScanSnapshot(for: [cluster])
        )
        let paths = Set(plan.pathsToDelete)
        XCTAssertTrue(paths.contains("/dest/IMG.JPG"))
        XCTAssertTrue(paths.contains("/dest/LIVE.HEIC"))
        XCTAssertFalse(paths.contains("/dest/IMG.CR2"), "RAW partner must not be expanded")
        XCTAssertFalse(paths.contains("/dest/LIVE.MOV"), "MOV partner must not be expanded")
    }

    /// Symmetric to `testPlannerKeepWinsOverDeleteOnPairConflict`: this
    /// time the JPEG is the explicit Keep and the RAW is the explicit
    /// Delete. Pair Keep-wins must protect the RAW too.
    func testPlannerJpegKeepProtectsRawPartner() {
        let raw = candidate(path: "/dest/IMG.CR2", pairedPath: "/dest/IMG.JPG", isRaw: true)
        let jpeg = candidate(path: "/dest/IMG.JPG", pairedPath: "/dest/IMG.CR2")
        let other = candidate(path: "/dest/OTHER.JPG", qualityScore: 0.9)
        let cluster = DuplicateCluster(
            kind: .nearDuplicate,
            members: [raw, jpeg, other],
            suggestedKeeperIDs: ["/dest/OTHER.JPG"],
            bytesIfPruned: 200
        )
        let decisions = DedupeDecisions(byPath: [
            "/dest/IMG.CR2": .delete,
            "/dest/IMG.JPG": .keep,
            "/dest/OTHER.JPG": .keep,
        ])
        let config = DeduplicateConfiguration(destinationPath: "/dest", treatRawJpegPairsAsUnit: true)

        let plan = DeduplicationPlanner.plan(decisions: decisions, clusters: [cluster], configuration: config, snapshot: testScanSnapshot(for: [cluster]))
        let paths = Set(plan.pathsToDelete)
        XCTAssertFalse(paths.contains("/dest/IMG.JPG"), "Explicit Keep must never be deleted")
        XCTAssertFalse(paths.contains("/dest/IMG.CR2"), "Pair Keep-wins must protect the RAW partner")
    }

    /// Regression: the executor previously inserted any partner into
    /// `toDelete` after the safety check, so an explicit Keep on one
    /// half of a pair could be silently flipped to Delete by the other
    /// half's decision. Keep wins.
    func testPlannerKeepWinsOverDeleteOnPairConflict() {
        let raw = candidate(path: "/dest/IMG.CR2", pairedPath: "/dest/IMG.JPG", isRaw: true)
        let jpeg = candidate(path: "/dest/IMG.JPG", pairedPath: "/dest/IMG.CR2")
        let other = candidate(path: "/dest/OTHER.JPG", qualityScore: 0.9)
        let cluster = DuplicateCluster(
            kind: .nearDuplicate,
            members: [raw, jpeg, other],
            suggestedKeeperIDs: ["/dest/OTHER.JPG"],
            bytesIfPruned: 200
        )
        let decisions = DedupeDecisions(byPath: [
            "/dest/IMG.CR2": .keep,    // user explicitly kept the RAW
            "/dest/IMG.JPG": .delete,  // and (perhaps accidentally) marked the JPEG for deletion
            "/dest/OTHER.JPG": .keep,
        ])
        let config = DeduplicateConfiguration(destinationPath: "/dest", treatRawJpegPairsAsUnit: true)

        let plan = DeduplicationPlanner.plan(decisions: decisions, clusters: [cluster], configuration: config, snapshot: testScanSnapshot(for: [cluster]))
        let paths = Set(plan.pathsToDelete)
        XCTAssertFalse(paths.contains("/dest/IMG.CR2"), "Explicit Keep must never be deleted")
        XCTAssertFalse(paths.contains("/dest/IMG.JPG"), "Pair Keep-wins must protect the partner too")
        XCTAssertFalse(paths.contains("/dest/OTHER.JPG"))
    }

    /// Regression: receipt entries were only written for paths that
    /// were cluster members. Live Photo MOV halves aren't candidates
    /// (the scanner only enumerates image paths), so they could be
    /// trashed without a receipt entry — and Run History would then be
    /// unable to revert them. The plan now carries owning-cluster
    /// metadata for every mutation.
    func testPlannerCarriesOwningClusterForLivePhotoSidecar() {
        let heic = candidate(
            path: "/dest/IMG.HEIC",
            pairedPath: "/dest/IMG.MOV",
            isLivePhotoStill: true
        )
        let other = candidate(
            path: "/dest/OTHER.HEIC",
            qualityScore: 0.9,
            pairedPath: "/dest/OTHER.MOV",
            isLivePhotoStill: true
        )
        let cluster = DuplicateCluster(
            kind: .burst,
            members: [heic, other],
            suggestedKeeperIDs: ["/dest/OTHER.HEIC"],
            bytesIfPruned: 100
        )
        let decisions = DedupeDecisions(byPath: [
            "/dest/IMG.HEIC": .delete,
            "/dest/OTHER.HEIC": .keep,
        ])
        let config = DeduplicateConfiguration(destinationPath: "/dest", treatLivePhotoPairsAsUnit: true)

        let plan = DeduplicationPlanner.plan(decisions: decisions, clusters: [cluster], configuration: config, snapshot: testScanSnapshot(for: [cluster]))
        let movItem = plan.items.first { $0.path == "/dest/IMG.MOV" }
        XCTAssertNotNil(movItem, "Live Photo MOV partner must be in the plan")
        XCTAssertEqual(movItem?.owningClusterID, cluster.id, "MOV partner must inherit cluster ownership for receipt")
        XCTAssertEqual(movItem?.owningClusterKind, .burst)
        XCTAssertEqual(movItem?.pairOrigin, .livePhoto)
    }

    /// Pair-expanded partners may be outside `cluster.members`; Live Photo
    /// MOV halves are the common case. The planner must still account for
    /// their real filesystem size so the footer's recoverable-bytes value
    /// matches the executor's receipt summary.
    func testPlannerUsesFilesystemSizeForExternalLivePhotoSidecar() throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let heicURL = temporaryDirectory.appendingPathComponent("IMG.HEIC")
        let movURL = temporaryDirectory.appendingPathComponent("IMG.MOV")
        try Data(repeating: 0xAA, count: 32).write(to: heicURL)
        try Data(repeating: 0xBB, count: 64).write(to: movURL)

        let heic = candidate(
            path: heicURL.path,
            size: 32,
            pairedPath: movURL.path,
            isLivePhotoStill: true
        )
        let other = candidate(
            path: temporaryDirectory.appendingPathComponent("OTHER.HEIC").path,
            qualityScore: 0.9,
            size: 50,
            pairedPath: temporaryDirectory.appendingPathComponent("OTHER.MOV").path,
            isLivePhotoStill: true
        )
        let cluster = DuplicateCluster(
            kind: .burst,
            members: [heic, other],
            suggestedKeeperIDs: [other.path],
            bytesIfPruned: 32
        )
        let decisions = DedupeDecisions(byPath: [
            heic.path: .delete,
            other.path: .keep,
        ])

        let plan = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [cluster],
            configuration: DeduplicateConfiguration(destinationPath: temporaryDirectory.path, treatLivePhotoPairsAsUnit: true),
            snapshot: testScanSnapshot(
                for: [cluster],
                additionalIdentities: [movURL.path: testFileIdentity(at: movURL)]
            )
        )
        let movItem = try XCTUnwrap(plan.items.first { $0.path == movURL.path })
        XCTAssertEqual(movItem.sizeBytes, 64)
        XCTAssertEqual(plan.totalBytes, 96)
    }

    // MARK: - Executor preflight

    /// Regression: a receipt-write failure used to be a non-fatal issue
    /// reported AFTER deletion had completed. The executor now
    /// preflights the receipt directory; an unwritable destination
    /// aborts the commit before any file is touched.
    // AGENTS-INVARIANT: 13
    func testCommitAbortsBeforeMutationWhenReceiptDirectoryIsUnwritable() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let fileURL = temporaryDirectory.appendingPathComponent("victim.jpg")
        try Data(repeating: 0xAB, count: 16).write(to: fileURL)

        // Block the receipt directory: create `.organize_logs` as a FILE,
        // so `createDirectory` and `write` both fail.
        let blockingFileURL = temporaryDirectory.appendingPathComponent(".organize_logs")
        try Data().write(to: blockingFileURL)

        let plan = DeduplicationPlan(items: [
            DeduplicationPlan.Item(
                path: fileURL.path,
                sizeBytes: 16,
                owningClusterID: UUID(),
                owningClusterKind: .burst,
                pairOrigin: nil,
                expectedIdentity: testFileIdentity(at: fileURL)
            )
        ])

        let executor = DeduplicateExecutor()
        let stream = executor.commit(
            plan: plan,
            destinationRoot: temporaryDirectory.path,
            hardDelete: false,
            runID: UUID()
        )

        var sawError = false
        do {
            for try await _ in stream {
                XCTFail("Stream should not yield any events when preflight fails")
            }
        } catch is ReceiptPreflightError {
            sawError = true
        } catch {
            XCTFail("Expected ReceiptPreflightError, got \(error)")
        }
        XCTAssertTrue(sawError, "Commit must fail with ReceiptPreflightError")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: fileURL.path),
            "Victim file must be untouched when preflight aborts the commit"
        )
    }

    /// End-to-end: a deleted Live Photo HEIC carries its MOV partner
    /// through commit + receipt + revert. Verifies that
    ///   1. both files leave their original location,
    ///   2. the audit receipt records both items with cluster ownership,
    ///   3. revert restores both files from the Trash.
    /// Uses an injected Trash stand-in so the test is deterministic in
    /// sandboxed and headless environments where Finder Trash can fail.
    func testCommitAndRevertLivePhotoPair() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeLivePhotoE2E-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)

        let heicURL = temporaryDirectory.appendingPathComponent("IMG.HEIC")
        let movURL = temporaryDirectory.appendingPathComponent("IMG.MOV")
        try Data(repeating: 0xAA, count: 32).write(to: heicURL)
        try Data(repeating: 0xBB, count: 64).write(to: movURL)

        let clusterID = UUID()
        let mutationUnitID = UUID()
        let plan = DeduplicationPlan(items: [
            DeduplicationPlan.Item(
                path: heicURL.path,
                sizeBytes: 32,
                owningClusterID: clusterID,
                owningClusterKind: .burst,
                pairOrigin: nil,
                expectedIdentity: testFileIdentity(at: heicURL),
                mutationUnitID: mutationUnitID
            ),
            DeduplicationPlan.Item(
                path: movURL.path,
                sizeBytes: 64,
                owningClusterID: clusterID,
                owningClusterKind: .burst,
                pairOrigin: .livePhoto,
                expectedIdentity: testFileIdentity(at: movURL),
                mutationUnitID: mutationUnitID
            ),
        ])

        let fakeTrashRoot = temporaryDirectory.appendingPathComponent("FakeTrash", isDirectory: true)
        let executor = DeduplicateExecutor(
            fileOperations: MockDeduplicateFileOperations(trashRoot: fakeTrashRoot)
        )
        let trashed = TrashedURLBag()
        var commitSummary: DeduplicateCommitSummary?

        let commitStream = executor.commit(
            plan: plan,
            destinationRoot: temporaryDirectory.path,
            hardDelete: false,
            runID: UUID()
        )
        for try await event in commitStream {
            switch event {
            case let .itemTrashed(originalPath, trashURL, _):
                if let trashURL { trashed.add(originalPath: originalPath, trashURL: trashURL) }
            case let .complete(summary):
                commitSummary = summary
            default:
                break
            }
        }

        // Cleanup hook in case revert doesn't run — trashed items must
        // not pile up in the user's Trash across test runs.
        let cleanupDirectory = temporaryDirectory
        addTeardownBlock {
            for url in trashed.snapshot().values {
                try? FileManager.default.removeItem(at: url)
            }
            try? FileManager.default.removeItem(at: cleanupDirectory)
        }

        XCTAssertEqual(commitSummary?.deletedCount, 2)
        XCTAssertEqual(commitSummary?.failedCount, 0)
        XCTAssertEqual(commitSummary?.bytesReclaimed, 96)
        XCTAssertFalse(FileManager.default.fileExists(atPath: heicURL.path), "HEIC must leave its original path")
        XCTAssertFalse(FileManager.default.fileExists(atPath: movURL.path), "MOV partner must leave its original path")

        let receiptPath = try XCTUnwrap(commitSummary?.receiptPath, "Receipt must be written for both items")
        let receiptData = try Data(contentsOf: URL(fileURLWithPath: receiptPath))
        let receipt = try JSONDecoder.dedupe.decode(DeduplicateAuditReceipt.self, from: receiptData)
        let receiptPaths = Set(receipt.items.map(\.originalPath))
        XCTAssertTrue(receiptPaths.contains(heicURL.path))
        XCTAssertTrue(receiptPaths.contains(movURL.path), "MOV partner must have a receipt entry, otherwise Run History cannot revert it")
        for item in receipt.items {
            XCTAssertEqual(item.method, .trash)
            XCTAssertEqual(item.clusterID, clusterID)
            XCTAssertEqual(item.clusterKind, .burst)
            XCTAssertNotNil(item.trashURL, "Trash URL must be captured for revert")
        }

        // Revert and verify both files come back.
        let revertStream = executor.revert(receiptURL: URL(fileURLWithPath: receiptPath))
        for try await _ in revertStream {}

        XCTAssertTrue(FileManager.default.fileExists(atPath: heicURL.path), "Revert must restore HEIC")
        XCTAssertTrue(FileManager.default.fileExists(atPath: movURL.path), "Revert must restore MOV partner")
        // Restored files came back, so the trashURLs no longer point at
        // anything to clean up.
        trashed.clear()
    }

    func testCommitIgnoresHardDeleteRequestAndUsesTrashReceipt() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeTrashOnly-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let fileURL = temporaryDirectory.appendingPathComponent("victim.jpg")
        try Data(repeating: 0xA1, count: 24).write(to: fileURL)
        let plan = DeduplicationPlan(items: [
            DeduplicationPlan.Item(
                path: fileURL.path,
                sizeBytes: 24,
                owningClusterID: UUID(),
                owningClusterKind: .exactDuplicate,
                pairOrigin: nil,
                expectedIdentity: testFileIdentity(at: fileURL)
            ),
        ])

        let fakeTrashRoot = temporaryDirectory.appendingPathComponent("FakeTrash", isDirectory: true)
        let executor = DeduplicateExecutor(fileOperations: MockDeduplicateFileOperations(trashRoot: fakeTrashRoot))
        var commitSummary: DeduplicateCommitSummary?
        for try await event in executor.commit(plan: plan, destinationRoot: temporaryDirectory.path, hardDelete: true, runID: UUID()) {
            if case let .complete(summary) = event {
                commitSummary = summary
            }
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(commitSummary?.deletedCount, 1)
        XCTAssertEqual(commitSummary?.failedCount, 0)
        XCTAssertEqual(commitSummary?.hardDelete, false)
        let receiptURL = URL(fileURLWithPath: try XCTUnwrap(commitSummary?.receiptPath))
        let receipt = try JSONDecoder.dedupe.decode(DeduplicateAuditReceipt.self, from: Data(contentsOf: receiptURL))
        XCTAssertEqual(receipt.items.first?.method, .trash)
        XCTAssertNotNil(receipt.items.first?.trashURL)

        var revertSummary: DeduplicateCommitSummary?
        for try await event in executor.revert(receiptURL: receiptURL) {
            switch event {
            case let .complete(summary):
                revertSummary = summary
            default:
                break
            }
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(revertSummary?.deletedCount, 1)
        XCTAssertEqual(revertSummary?.failedCount, 0)
        XCTAssertEqual(revertSummary?.receiptPath, receiptURL.path)
    }

    /// A duplicate moved to the Trash must keep its own name there, so the
    /// user can find it in Finder. It used to land under the
    /// hidden `.chronoframe-quarantine-<UUID>-<name>` it was verified under.
    // AGENTS-INVARIANT: 12
    // AGENTS-INVARIANT: 18
    func testTrashedDuplicateKeepsItsOriginalNameInTheTrash() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeTrashName-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let fileURL = temporaryDirectory.appendingPathComponent("IMG_4021.jpg")
        try Data(repeating: 0xC3, count: 40).write(to: fileURL)
        let fakeTrashRoot = temporaryDirectory.appendingPathComponent("FakeTrash", isDirectory: true)

        let (trashURL, receiptURL, executor) = try await commitSingleItem(at: fileURL, trashRoot: fakeTrashRoot)

        XCTAssertEqual(trashURL.lastPathComponent, "IMG_4021.jpg")
        XCTAssertEqual(try Data(contentsOf: trashURL), Data(repeating: 0xC3, count: 40))
        let trashNames = try FileManager.default.contentsOfDirectory(atPath: trashURL.deletingLastPathComponent().path)
        XCTAssertFalse(trashNames.contains { $0.hasPrefix(".") }, "nothing hidden may be left in the Trash: \(trashNames)")
        let receipt = try JSONDecoder.dedupe.decode(DeduplicateAuditReceipt.self, from: Data(contentsOf: receiptURL))
        XCTAssertEqual(receipt.items.first?.trashURL.flatMap(URL.init(string:))?.standardizedFileURL, trashURL.standardizedFileURL)

        for try await _ in executor.revert(receiptURL: receiptURL) {}
        XCTAssertEqual(try Data(contentsOf: fileURL), Data(repeating: 0xC3, count: 40), "Revert must restore from the visible name")
    }

    /// When the Trash already holds a file of that name, the duplicate takes
    /// a numbered name beside it; the file already in the Trash is untouched.
    // AGENTS-INVARIANT: 12
    func testTrashNameCollisionGetsANumberedNameAndNeverOverwrites() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeTrashName-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let fileURL = temporaryDirectory.appendingPathComponent("IMG_4021.jpg")
        try Data(repeating: 0xC3, count: 40).write(to: fileURL)
        let fakeTrashRoot = temporaryDirectory.appendingPathComponent("FakeTrash", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeTrashRoot, withIntermediateDirectories: true)
        let alreadyTrashed = fakeTrashRoot.appendingPathComponent("IMG_4021.jpg")
        try Data("trashed earlier".utf8).write(to: alreadyTrashed)

        let (trashURL, _, _) = try await commitSingleItem(at: fileURL, trashRoot: fakeTrashRoot)

        XCTAssertEqual(trashURL.lastPathComponent, "IMG_4021 2.jpg")
        XCTAssertEqual(try Data(contentsOf: trashURL), Data(repeating: 0xC3, count: 40))
        XCTAssertEqual(try String(contentsOf: alreadyTrashed, encoding: .utf8), "trashed earlier")
    }

    private func commitSingleItem(
        at fileURL: URL,
        trashRoot: URL
    ) async throws -> (trashURL: URL, receiptURL: URL, executor: DeduplicateExecutor) {
        let plan = DeduplicationPlan(items: [
            DeduplicationPlan.Item(
                path: fileURL.path,
                sizeBytes: Int64((try? Data(contentsOf: fileURL).count) ?? 0),
                owningClusterID: UUID(),
                owningClusterKind: .exactDuplicate,
                pairOrigin: nil,
                expectedIdentity: testFileIdentity(at: fileURL)
            ),
        ])
        let executor = DeduplicateExecutor(fileOperations: MockDeduplicateFileOperations(trashRoot: trashRoot))
        var trashURL: URL?
        var summary: DeduplicateCommitSummary?
        for try await event in executor.commit(
            plan: plan,
            destinationRoot: fileURL.deletingLastPathComponent().path,
            hardDelete: false,
            runID: UUID()
        ) {
            if case let .itemTrashed(_, url, _) = event { trashURL = url }
            if case let .complete(completed) = event { summary = completed }
        }
        return (
            try XCTUnwrap(trashURL),
            URL(fileURLWithPath: try XCTUnwrap(summary?.receiptPath)),
            executor
        )
    }

    func testCommitCancellationWritesAbortedReceiptAndLeavesRemainingFile() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeCancel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let firstURL = temporaryDirectory.appendingPathComponent("first.jpg")
        let secondURL = temporaryDirectory.appendingPathComponent("second.jpg")
        try Data([0x01]).write(to: firstURL)
        try Data([0x02]).write(to: secondURL)

        let executorBox = DeduplicateExecutorBox()
        let fileOperations = MockDeduplicateFileOperations(
            trashRoot: temporaryDirectory.appendingPathComponent("FakeTrash", isDirectory: true),
            afterTrash: { _ in executorBox.cancel() }
        )
        let executor = DeduplicateExecutor(fileOperations: fileOperations)
        executorBox.set(executor)
        let plan = DeduplicationPlan(items: [
            DeduplicationPlan.Item(
                path: firstURL.path,
                sizeBytes: 1,
                owningClusterID: UUID(),
                owningClusterKind: .exactDuplicate,
                pairOrigin: nil,
                expectedIdentity: testFileIdentity(at: firstURL)
            ),
            DeduplicationPlan.Item(
                path: secondURL.path,
                sizeBytes: 1,
                owningClusterID: UUID(),
                owningClusterKind: .exactDuplicate,
                pairOrigin: nil,
                expectedIdentity: testFileIdentity(at: secondURL)
            ),
        ])

        var summary: DeduplicateCommitSummary?
        for try await event in executor.commit(plan: plan, destinationRoot: temporaryDirectory.path, hardDelete: false, runID: UUID()) {
            if case let .complete(commitSummary) = event {
                summary = commitSummary
            }
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: firstURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondURL.path))
        let receiptURL = URL(fileURLWithPath: try XCTUnwrap(summary?.receiptPath))
        let receipt = try JSONDecoder.dedupe.decode(DeduplicateAuditReceipt.self, from: Data(contentsOf: receiptURL))
        XCTAssertEqual(receipt.status, "ABORTED")
        XCTAssertNotNil(receipt.abortReason)
        XCTAssertEqual(receipt.bytesReclaimed, 1)
        XCTAssertEqual(receipt.items.compactMap(\.trashURL).count, 1)
    }

    func testImmutablePlanCommitUsesTrashOnly() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeConvenienceCommit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let deleteURL = temporaryDirectory.appendingPathComponent("delete.jpg")
        let keepURL = temporaryDirectory.appendingPathComponent("keep.jpg")
        try Data([0xDD]).write(to: deleteURL)
        try Data([0xAA]).write(to: keepURL)
        // The convenience commit path builds the plan from candidate metadata,
        // and the executor revalidates each file's live identity before Trash
        // (Finding #1). Pin the on-disk mtime to a fixed value and give the
        // candidates the same size/mtime a real scan would record, so the
        // identity matches and the file is trashed rather than preserved.
        let scanDate = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: scanDate], ofItemAtPath: deleteURL.path)
        try FileManager.default.setAttributes([.modificationDate: scanDate], ofItemAtPath: keepURL.path)
        let cluster = DuplicateCluster(
            kind: .exactDuplicate,
            members: [
                candidate(path: deleteURL.path, size: 1, modificationTime: scanDate.timeIntervalSince1970),
                candidate(path: keepURL.path, size: 1, modificationTime: scanDate.timeIntervalSince1970),
            ],
            suggestedKeeperIDs: [keepURL.path],
            bytesIfPruned: 1
        )
        let decisions = DedupeDecisions(
            byPath: [
                deleteURL.path: .delete,
                keepURL.path: .keep,
            ],
            hardDelete: true
        )
        let executor = DeduplicateExecutor(fileOperations: MockDeduplicateFileOperations(
            trashRoot: temporaryDirectory.appendingPathComponent("FakeTrash", isDirectory: true)
        ))

        var summary: DeduplicateCommitSummary?
        let plan = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: [cluster],
            configuration: DeduplicateConfiguration(destinationPath: temporaryDirectory.path),
            snapshot: DeduplicateScanSnapshot(identitiesByPath: [
                deleteURL.path: testFileIdentity(at: deleteURL),
                keepURL.path: testFileIdentity(at: keepURL),
            ])
        )
        for try await event in executor.commit(
            plan: plan,
            destinationRoot: temporaryDirectory.path,
            hardDelete: false,
            runID: UUID()
        ) {
            if case let .complete(commitSummary) = event {
                summary = commitSummary
            }
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: deleteURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: keepURL.path))
        XCTAssertEqual(summary?.deletedCount, 1)
        XCTAssertEqual(summary?.hardDelete, false)
    }

    func testCommitContinuesAfterTrashFailureAndReportsFailedItem() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupePartialFailure-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let failingURL = temporaryDirectory.appendingPathComponent("locked.jpg")
        let okURL = temporaryDirectory.appendingPathComponent("ok.jpg")
        try Data([0x01]).write(to: failingURL)
        try Data([0x02, 0x03]).write(to: okURL)

        let fileOperations = MockDeduplicateFileOperations(
            trashErrors: [failingURL.path: TestDedupeFileError("permission denied")]
        )
        let executor = DeduplicateExecutor(fileOperations: fileOperations)
        let plan = DeduplicationPlan(items: [
            DeduplicationPlan.Item(
                path: failingURL.path,
                sizeBytes: 1,
                owningClusterID: UUID(),
                owningClusterKind: .exactDuplicate,
                pairOrigin: nil,
                expectedIdentity: testFileIdentity(at: failingURL)
            ),
            DeduplicationPlan.Item(
                path: okURL.path,
                sizeBytes: 2,
                owningClusterID: UUID(),
                owningClusterKind: .exactDuplicate,
                pairOrigin: nil,
                expectedIdentity: testFileIdentity(at: okURL)
            ),
        ])

        var failedMessages: [String] = []
        var summary: DeduplicateCommitSummary?
        for try await event in executor.commit(plan: plan, destinationRoot: temporaryDirectory.path, hardDelete: true, runID: UUID()) {
            switch event {
            case let .itemFailed(path, message):
                failedMessages.append("\(URL(fileURLWithPath: path).lastPathComponent): \(message)")
            case let .complete(commitSummary):
                summary = commitSummary
            default:
                break
            }
        }

        XCTAssertEqual(failedMessages, ["locked.jpg: permission denied"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: failingURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: okURL.path))
        XCTAssertEqual(summary?.deletedCount, 1)
        XCTAssertEqual(summary?.failedCount, 1)
        XCTAssertEqual(summary?.bytesReclaimed, 2)
        XCTAssertNotNil(summary?.receiptPath, "Successful mutations should still get a receipt")
    }

    func testRevertReportsMissingTrashURLAndMoveFailures() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeRevertFailures-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let missingTrashOriginal = temporaryDirectory.appendingPathComponent("missing-trash.jpg")
        let moveFailureOriginal = temporaryDirectory.appendingPathComponent("move-failure.jpg")
        let fakeTrashURL = temporaryDirectory.appendingPathComponent("fake-trash.jpg")
        try Data([0xAA]).write(to: fakeTrashURL)
        // Legacy (schema ≤5) receipt: these items carry no recorded identity, so
        // the integrity gate is skipped and the move-failure path is exercised.
        let receipt = DeduplicateAuditReceipt(
            schemaVersion: 5,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            destinationRoot: temporaryDirectory.path,
            items: [
                DeduplicateAuditReceipt.Item(
                    originalPath: missingTrashOriginal.path,
                    sizeBytes: 1,
                    trashURL: nil,
                    method: .trash,
                    clusterID: UUID(),
                    clusterKind: .burst
                ),
                DeduplicateAuditReceipt.Item(
                    originalPath: moveFailureOriginal.path,
                    sizeBytes: 2,
                    trashURL: fakeTrashURL.absoluteString,
                    method: .trash,
                    clusterID: UUID(),
                    clusterKind: .burst
                ),
            ],
            bytesReclaimed: 3
        )
        let receiptURL = temporaryDirectory.appendingPathComponent("dedupe_audit_receipt.json")
        try JSONEncoder.dedupe.encode(receipt).write(to: receiptURL)

        let executor = DeduplicateExecutor(
            fileOperations: MockDeduplicateFileOperations(
                moveErrors: [fakeTrashURL.path: TestDedupeFileError("cannot restore")]
            )
        )
        var failures: [String] = []
        var summary: DeduplicateCommitSummary?
        for try await event in executor.revert(receiptURL: receiptURL) {
            switch event {
            case let .itemFailed(path, message):
                failures.append("\(URL(fileURLWithPath: path).lastPathComponent): \(message)")
            case let .complete(revertSummary):
                summary = revertSummary
            default:
                break
            }
        }

        XCTAssertEqual(failures, [
            "missing-trash.jpg: Receipt is missing the Trash URL for this item.",
            "move-failure.jpg: cannot restore",
        ])
        XCTAssertEqual(summary?.deletedCount, 0)
        XCTAssertEqual(summary?.failedCount, 2)
        XCTAssertEqual(summary?.bytesReclaimed, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fakeTrashURL.path))
    }

    func testRevertRejectsWrongReceiptKind() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeWrongReceipt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        var receipt = DeduplicateAuditReceipt(
            operation: "organize",
            status: "COMPLETED",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            destinationRoot: temporaryDirectory.path,
            items: [],
            bytesReclaimed: 0
        )
        receipt.kind = "transfer"
        let receiptURL = temporaryDirectory.appendingPathComponent("not-dedupe.json")
        try JSONEncoder.dedupe.encode(receipt).write(to: receiptURL)

        do {
            for try await _ in DeduplicateExecutor().revert(receiptURL: receiptURL) {}
            XCTFail("Wrong receipt kind should fail before restoring")
        } catch {
            XCTAssertEqual(error as? DeduplicateReceiptValidationError, .invalidKind)
        }
    }

    func testRevertRejectsUnknownReceiptStatus() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeBadStatus-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let receipt = DeduplicateAuditReceipt(
            status: "MAYBE_DONE",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            destinationRoot: temporaryDirectory.path,
            items: [],
            bytesReclaimed: 0
        )
        let receiptURL = temporaryDirectory.appendingPathComponent("bad-status.json")
        try JSONEncoder.dedupe.encode(receipt).write(to: receiptURL)

        do {
            for try await _ in DeduplicateExecutor().revert(receiptURL: receiptURL) {}
            XCTFail("Unknown receipt status should fail before restoring")
        } catch {
            XCTAssertEqual(error as? DeduplicateReceiptValidationError, .invalidStatus("MAYBE_DONE"))
        }
    }

    func testRevertRefusesOriginalPathOutsideDestinationRoot() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeOutsideOriginal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let outsideOriginal = temporaryDirectory.deletingLastPathComponent()
            .appendingPathComponent("outside-dedupe-\(UUID().uuidString).jpg")
        let fakeTrashURL = temporaryDirectory.appendingPathComponent("fake-trash.jpg")
        try Data([0xAB]).write(to: fakeTrashURL)
        let receipt = DeduplicateAuditReceipt(
            status: "COMPLETED",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            destinationRoot: temporaryDirectory.path,
            items: [
                DeduplicateAuditReceipt.Item(
                    originalPath: outsideOriginal.path,
                    sizeBytes: 1,
                    trashURL: fakeTrashURL.absoluteString,
                    method: .trash,
                    clusterID: UUID(),
                    clusterKind: .burst
                ),
            ],
            bytesReclaimed: 1
        )
        let receiptURL = temporaryDirectory.appendingPathComponent("outside-original.json")
        try JSONEncoder.dedupe.encode(receipt).write(to: receiptURL)

        var failures: [String] = []
        var summary: DeduplicateCommitSummary?
        for try await event in DeduplicateExecutor().revert(receiptURL: receiptURL) {
            switch event {
            case let .itemFailed(path, message):
                failures.append("\(URL(fileURLWithPath: path).lastPathComponent): \(message)")
            case let .complete(revertSummary):
                summary = revertSummary
            default:
                break
            }
        }

        XCTAssertEqual(failures, [
            "\(outsideOriginal.lastPathComponent): Receipt path is outside the dedupe destination.",
        ])
        XCTAssertEqual(summary?.failedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fakeTrashURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outsideOriginal.path))
    }

    // AGENTS-INVARIANT: 18
    // AGENTS-INVARIANT: 20
    /// Dedupe revert must not restore a Trash item whose bytes were altered
    /// after deletion. The receipt records the identity captured at Trash time;
    /// revert re-hashes the item through an O_NOFOLLOW descriptor and refuses to
    /// move a mismatched item back into the library.
    func testRevertRefusesToRestoreTamperedTrashItem() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeRestoreTamper-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let original = temporaryDirectory.appendingPathComponent("photo.jpg")
        let trashFile = temporaryDirectory.appendingPathComponent("trashed-photo.jpg")
        try Data("the original trashed bytes".utf8).write(to: trashFile)
        let expected = try FileIdentityHasher().hashIdentity(at: trashFile)

        // Tamper: replace the Trash item's contents after deletion.
        try Data("totally different bytes now, and longer".utf8).write(to: trashFile)

        let receiptURL = try writeRestoreReceipt(
            in: temporaryDirectory,
            original: original,
            trashFile: trashFile,
            sizeBytes: expected.size,
            expectedIdentity: expected
        )

        let outcome = try await drainRevert(receiptURL: receiptURL, boundary: temporaryDirectory)

        XCTAssertEqual(outcome.failedCount, 1)
        XCTAssertEqual(outcome.deletedCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path), "tampered item must not be restored")
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashFile.path), "tampered item stays in Trash")
    }

    // AGENTS-INVARIANT: 18
    // AGENTS-INVARIANT: 20
    /// The happy path: an untouched Trash item that still matches the recorded
    /// identity is restored to its original location.
    func testRevertRestoresTrashItemMatchingRecordedIdentity() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeRestoreMatch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let original = temporaryDirectory.appendingPathComponent("photo.jpg")
        let trashFile = temporaryDirectory.appendingPathComponent("trashed-photo.jpg")
        try Data("untouched trashed bytes".utf8).write(to: trashFile)
        let expected = try FileIdentityHasher().hashIdentity(at: trashFile)

        let receiptURL = try writeRestoreReceipt(
            in: temporaryDirectory,
            original: original,
            trashFile: trashFile,
            sizeBytes: expected.size,
            expectedIdentity: expected
        )

        let outcome = try await drainRevert(receiptURL: receiptURL, boundary: temporaryDirectory)

        XCTAssertEqual(outcome.deletedCount, 1)
        XCTAssertEqual(outcome.failedCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path), "matching item must be restored")
        XCTAssertFalse(FileManager.default.fileExists(atPath: trashFile.path), "restored item moved out of Trash")
    }

    // AGENTS-INVARIANT: 20
    /// Legacy receipts (schema ≤5) carry no recorded identity. They must keep
    /// restoring unconditionally so old Run History entries stay revertable.
    func testRevertRestoresLegacyReceiptItemWithoutRecordedIdentity() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeRestoreLegacy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let original = temporaryDirectory.appendingPathComponent("photo.jpg")
        let trashFile = temporaryDirectory.appendingPathComponent("trashed-photo.jpg")
        try Data("legacy trashed bytes that were later edited".utf8).write(to: trashFile)

        // A genuine legacy receipt is schema ≤5 with no recorded identity; the
        // bytes differ from anything the receipt could have captured — it must
        // still restore unconditionally for backward compatibility.
        let receiptURL = try writeRestoreReceipt(
            in: temporaryDirectory,
            original: original,
            trashFile: trashFile,
            sizeBytes: 1,
            expectedIdentity: nil,
            schemaVersion: 5
        )

        let outcome = try await drainRevert(receiptURL: receiptURL, boundary: temporaryDirectory)

        XCTAssertEqual(outcome.deletedCount, 1)
        XCTAssertEqual(outcome.failedCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path), "legacy item must restore unconditionally")
    }

    // AGENTS-INVARIANT: 20
    /// A current-schema (v6+) receipt whose item is missing its recorded
    /// identity is corrupt or hand-edited. It must fail closed — the legacy
    /// unconditional-restore exception applies only to schema ≤5.
    func testRevertFailsSchemaV6ItemMissingRecordedIdentity() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeRestoreV6Missing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let original = temporaryDirectory.appendingPathComponent("photo.jpg")
        let trashFile = temporaryDirectory.appendingPathComponent("trashed-photo.jpg")
        try Data("v6 receipt but identity field was stripped".utf8).write(to: trashFile)

        let receiptURL = try writeRestoreReceipt(
            in: temporaryDirectory,
            original: original,
            trashFile: trashFile,
            sizeBytes: 1,
            expectedIdentity: nil,
            schemaVersion: 6
        )

        let outcome = try await drainRevert(receiptURL: receiptURL, boundary: temporaryDirectory)

        XCTAssertEqual(outcome.deletedCount, 0)
        XCTAssertEqual(outcome.failedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path), "v6 item without identity must not be restored")
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashFile.path), "the unverifiable item stays in Trash")
    }

    private func writeRestoreReceipt(
        in directory: URL,
        original: URL,
        trashFile: URL,
        sizeBytes: Int64,
        expectedIdentity: FileIdentity?,
        schemaVersion: Int = 6
    ) throws -> URL {
        let receipt = DeduplicateAuditReceipt(
            schemaVersion: schemaVersion,
            status: "COMPLETED",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            destinationRoot: directory.path,
            items: [
                DeduplicateAuditReceipt.Item(
                    originalPath: original.path,
                    sizeBytes: sizeBytes,
                    trashURL: trashFile.absoluteString,
                    method: .trash,
                    clusterID: UUID(),
                    clusterKind: .burst,
                    expectedIdentity: expectedIdentity
                ),
            ],
            bytesReclaimed: sizeBytes
        )
        let receiptURL = directory.appendingPathComponent("restore-receipt.json")
        try JSONEncoder.dedupe.encode(receipt).write(to: receiptURL)
        return receiptURL
    }

    private func drainRevert(
        receiptURL: URL,
        boundary: URL
    ) async throws -> (deletedCount: Int, failedCount: Int) {
        var summary: DeduplicateCommitSummary?
        for try await event in DeduplicateExecutor().revert(receiptURL: receiptURL, destinationBoundary: boundary) {
            if case let .complete(value) = event { summary = value }
        }
        return (summary?.deletedCount ?? 0, summary?.failedCount ?? 0)
    }

    /// Codex P1 review: a tampered receipt can specify
    /// `additionalSourceRoots: ["/"]` (or `/etc`, `/System`, …) to make
    /// the revert containment check pass for arbitrary `originalPath`
    /// values and exfiltrate Trash items into system locations. The
    /// reader now validates each entry against a trusted-parents
    /// allowlist before honoring it.
    func testRevertRejectsAdditionalSourceRootsPointingAtSystemPaths() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeRootInjection-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        // The attacker's target: a path the legitimate destination
        // would never accept (the destination's grandparent's
        // parent — outside the trusted neighborhood).
        let outsideOriginal = URL(fileURLWithPath: "/etc/chronoframe-injected-\(UUID().uuidString).jpg")
        let fakeTrashURL = temporaryDirectory.appendingPathComponent("fake-trash.jpg")
        try Data([0xCC]).write(to: fakeTrashURL)

        // Forged receipt: claims `/` as an additional source root so
        // every `originalPath` would "match" containment.
        let receipt = DeduplicateAuditReceipt(
            status: "COMPLETED",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            destinationRoot: temporaryDirectory.path,
            additionalSourceRoots: ["/", "/etc"],
            items: [
                DeduplicateAuditReceipt.Item(
                    originalPath: outsideOriginal.path,
                    sizeBytes: 1,
                    trashURL: fakeTrashURL.absoluteString,
                    method: .trash,
                    clusterID: UUID(),
                    clusterKind: .burst
                )
            ],
            bytesReclaimed: 1
        )
        let receiptURL = temporaryDirectory.appendingPathComponent("forged.json")
        try JSONEncoder.dedupe.encode(receipt).write(to: receiptURL)

        var failures: [(path: String, message: String)] = []
        var summary: DeduplicateCommitSummary?
        for try await event in DeduplicateExecutor().revert(receiptURL: receiptURL) {
            switch event {
            case let .itemFailed(path, message):
                failures.append((path, message))
            case let .complete(revertSummary):
                summary = revertSummary
            default:
                break
            }
        }

        // Both injected roots must be reported as unsafe BEFORE any
        // item is processed.
        XCTAssertTrue(failures.contains { $0.path == "/" })
        XCTAssertTrue(failures.contains { $0.path == "/etc" })
        // The actual revert item must fail with the standard
        // out-of-boundary error since neither injected root made it
        // into `allBoundaries`.
        XCTAssertTrue(
            failures.contains {
                $0.path == outsideOriginal.path
                    && $0.message.contains("outside the dedupe destination")
            },
            "Revert must refuse to restore into a system path even when the receipt names that path's parent as a source root."
        )
        // The trash URL must remain untouched and the system path
        // must not exist (the attack was blocked).
        XCTAssertTrue(FileManager.default.fileExists(atPath: fakeTrashURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outsideOriginal.path))
        XCTAssertEqual(summary?.deletedCount, 0)
    }

    /// Sibling-folder dedupe (e.g., destination at
    /// `/Users/x/Photos/Library`, additional source at
    /// `/Users/x/Photos/Archive`) is the legitimate use case the
    /// `additionalSourceRoots` field exists for, so the allowlist
    /// must NOT reject paths that share the destination's parent.
    func testRevertAcceptsAdditionalSourceRootThatLivesNextToDestination() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeSibling-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let destination = temporaryDirectory.appendingPathComponent("dest", isDirectory: true)
        let siblingSource = temporaryDirectory.appendingPathComponent("sibling", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: siblingSource, withIntermediateDirectories: true)
        // The candidate root must EXIST — the validator rejects
        // missing roots.
        XCTAssertTrue(DeduplicateExecutor.isPlausibleSourceRoot(
            siblingSource.path,
            near: destination
        ))

        // And blocklisted paths are always refused, even when they
        // appear to be in the same neighborhood.
        XCTAssertFalse(DeduplicateExecutor.isPlausibleSourceRoot("/", near: destination))
        XCTAssertFalse(DeduplicateExecutor.isPlausibleSourceRoot("/etc", near: destination))
        XCTAssertFalse(DeduplicateExecutor.isPlausibleSourceRoot("/System", near: destination))
        XCTAssertFalse(DeduplicateExecutor.isPlausibleSourceRoot("/Volumes", near: destination))
    }

    func testRevertUsesCallerBoundaryInsteadOfReceiptDestinationRoot() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeCallerBoundary-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let outsideOriginal = temporaryDirectory.deletingLastPathComponent()
            .appendingPathComponent("forged-dedupe-\(UUID().uuidString).jpg")
        let fakeTrashURL = temporaryDirectory.appendingPathComponent("fake-trash.jpg")
        try Data([0xCD]).write(to: fakeTrashURL)
        let receipt = DeduplicateAuditReceipt(
            status: "COMPLETED",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            destinationRoot: "/",
            items: [
                DeduplicateAuditReceipt.Item(
                    originalPath: outsideOriginal.path,
                    sizeBytes: 1,
                    trashURL: fakeTrashURL.absoluteString,
                    method: .trash,
                    clusterID: UUID(),
                    clusterKind: .burst
                ),
            ],
            bytesReclaimed: 1
        )
        let receiptURL = temporaryDirectory.appendingPathComponent("forged-root.json")
        try JSONEncoder.dedupe.encode(receipt).write(to: receiptURL)

        var failures: [String] = []
        var summary: DeduplicateCommitSummary?
        for try await event in DeduplicateExecutor().revert(
            receiptURL: receiptURL,
            destinationBoundary: temporaryDirectory
        ) {
            switch event {
            case let .itemFailed(path, message):
                failures.append("\(URL(fileURLWithPath: path).lastPathComponent): \(message)")
            case let .complete(revertSummary):
                summary = revertSummary
            default:
                break
            }
        }

        XCTAssertEqual(failures, [
            "\(outsideOriginal.lastPathComponent): Receipt path is outside the dedupe destination.",
        ])
        XCTAssertEqual(summary?.deletedCount, 0)
        XCTAssertEqual(summary?.failedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fakeTrashURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outsideOriginal.path))
    }

    func testRevertInfersBoundaryFromReceiptLocationBeforeReceiptJSON() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeReceiptLocationBoundary-\(UUID().uuidString)")
        let logsDirectory = temporaryDirectory.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let outsideOriginal = temporaryDirectory.deletingLastPathComponent()
            .appendingPathComponent("forged-dedupe-location-\(UUID().uuidString).jpg")
        let fakeTrashURL = temporaryDirectory.appendingPathComponent("fake-trash.jpg")
        try Data([0xEF]).write(to: fakeTrashURL)
        let receipt = DeduplicateAuditReceipt(
            status: "COMPLETED",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            destinationRoot: "/",
            items: [
                DeduplicateAuditReceipt.Item(
                    originalPath: outsideOriginal.path,
                    sizeBytes: 1,
                    trashURL: fakeTrashURL.absoluteString,
                    method: .trash,
                    clusterID: UUID(),
                    clusterKind: .burst
                ),
            ],
            bytesReclaimed: 1
        )
        let receiptURL = logsDirectory.appendingPathComponent("dedupe_audit_receipt_forged.json")
        try JSONEncoder.dedupe.encode(receipt).write(to: receiptURL)

        var summary: DeduplicateCommitSummary?
        for try await event in DeduplicateExecutor().revert(receiptURL: receiptURL) {
            if case let .complete(revertSummary) = event {
                summary = revertSummary
            }
        }

        XCTAssertEqual(summary?.deletedCount, 0)
        XCTAssertEqual(summary?.failedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fakeTrashURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outsideOriginal.path))
    }

    func testRevertRefusesExistingOriginalPath() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeExistingOriginal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let original = temporaryDirectory.appendingPathComponent("photo.jpg")
        let fakeTrashURL = temporaryDirectory.appendingPathComponent("fake-trash.jpg")
        try Data([0x01]).write(to: original)
        try Data([0x02]).write(to: fakeTrashURL)
        let receipt = DeduplicateAuditReceipt(
            status: "COMPLETED",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            destinationRoot: temporaryDirectory.path,
            items: [
                DeduplicateAuditReceipt.Item(
                    originalPath: original.path,
                    sizeBytes: 1,
                    trashURL: fakeTrashURL.absoluteString,
                    method: .trash,
                    clusterID: UUID(),
                    clusterKind: .burst
                ),
            ],
            bytesReclaimed: 1
        )
        let receiptURL = temporaryDirectory.appendingPathComponent("existing-original.json")
        try JSONEncoder.dedupe.encode(receipt).write(to: receiptURL)

        var failures: [String] = []
        var summary: DeduplicateCommitSummary?
        for try await event in DeduplicateExecutor().revert(receiptURL: receiptURL) {
            switch event {
            case let .itemFailed(path, message):
                failures.append("\(URL(fileURLWithPath: path).lastPathComponent): \(message)")
            case let .complete(revertSummary):
                summary = revertSummary
            default:
                break
            }
        }

        XCTAssertEqual(failures, ["photo.jpg: Original path already exists. Chronoframe left it untouched."])
        XCTAssertEqual(summary?.failedCount, 1)
        XCTAssertEqual(try Data(contentsOf: original), Data([0x01]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fakeTrashURL.path))
    }

    func testRevertReportsHardDeletedItemsCannotBeRestored() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeHardDeleteReceipt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let originalURL = temporaryDirectory.appendingPathComponent("gone.jpg")
        let receipt = DeduplicateAuditReceipt(
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            destinationRoot: temporaryDirectory.path,
            items: [
                DeduplicateAuditReceipt.Item(
                    originalPath: originalURL.path,
                    sizeBytes: 4,
                    trashURL: nil,
                    method: .hardDelete,
                    clusterID: UUID(),
                    clusterKind: .exactDuplicate
                ),
            ],
            bytesReclaimed: 4
        )
        let receiptURL = temporaryDirectory.appendingPathComponent("hard-delete-receipt.json")
        try JSONEncoder.dedupe.encode(receipt).write(to: receiptURL)

        var failures: [String] = []
        var summary: DeduplicateCommitSummary?
        for try await event in DeduplicateExecutor(
            fileOperations: MockDeduplicateFileOperations()
        ).revert(receiptURL: receiptURL) {
            switch event {
            case let .itemFailed(path, message):
                failures.append("\(URL(fileURLWithPath: path).lastPathComponent): \(message)")
            case let .complete(revertSummary):
                summary = revertSummary
            default:
                break
            }
        }

        XCTAssertEqual(failures, ["gone.jpg: Hard-deleted items cannot be restored."])
        XCTAssertEqual(summary?.deletedCount, 0)
        XCTAssertEqual(summary?.failedCount, 1)
    }

    /// Regression for review rec #5: receipt filenames used only
    /// second-precision timestamps, so two commits within the same
    /// second produced identical paths. With `data.write(.atomic)`
    /// the second receipt would silently destroy the first, losing
    /// the Run History/revert trail. The UUID suffix added in the
    /// fix must guarantee distinct paths even when both calls happen
    /// in the same second.
    func testWriteReceiptProducesUniqueFilenamesForBackToBackCommits() throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeReceiptCollision-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let logsDirectory = try DeduplicateExecutor.preflightReceiptDirectory(destinationRoot: temporaryDirectory.path)

        let item = DeduplicateAuditReceipt.Item(
            originalPath: temporaryDirectory.appendingPathComponent("a.jpg").path,
            sizeBytes: 1,
            trashURL: nil,
            method: .trash,
            clusterID: UUID(),
            clusterKind: .burst
        )

        var paths: [String] = []
        let createdAt = Date()
        for _ in 0..<2 {
            let runID = UUID()
            let receiptURL = try DeduplicateExecutor.makeReceiptURL(
                logsDirectory: logsDirectory,
                runID: runID,
                createdAt: createdAt
            )
            try DeduplicateExecutor.writeReceipt(
                receiptURL: receiptURL,
                runID: runID,
                status: "COMPLETED",
                createdAt: createdAt,
                finishedAt: createdAt,
                destinationRoot: temporaryDirectory.path,
                items: [item],
                bytesReclaimed: 1,
                abortReason: nil
            )
            paths.append(receiptURL.path)
        }

        XCTAssertEqual(Set(paths).count, 2, "Two same-second writes must produce distinct receipt filenames")
        for path in paths {
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: path),
                "Both receipts must remain on disk; second write must not have replaced the first"
            )
        }

        let logsContents = try FileManager.default.contentsOfDirectory(atPath: logsDirectory.path)
            .filter { $0.hasPrefix("dedupe_audit_receipt_") && $0.hasSuffix(".json") }
        XCTAssertEqual(logsContents.count, 2, "Logs directory must contain exactly two dedupe receipts")
    }

    // MARK: - Fingerprint index and import duplicate checks

    func testFingerprintIndexRoundTripLookupDigestsAndRemoval() throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("FingerprintIndex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let db = try OrganizerDatabase(url: temporaryDirectory.appendingPathComponent(".organize_cache.db"))
        defer { db.close() }
        try db.ensureFingerprintIndexSchema()

        let first = FingerprintIndexRecord(
            digest: "digest-a",
            size: 12,
            path: temporaryDirectory.appendingPathComponent("a.jpg").path,
            folderRoot: "/library/A",
            modificationTime: 10
        )
        let second = FingerprintIndexRecord(
            digest: "digest-b",
            size: 34,
            path: temporaryDirectory.appendingPathComponent("b.jpg").path,
            folderRoot: "/library/B",
            modificationTime: 20
        )
        try db.saveFingerprintIndexRecords([first, second])

        XCTAssertEqual(try db.fingerprintLookup(digest: "digest-a", size: 12), [first])
        XCTAssertEqual(try db.allFingerprintDigests(forFolder: "/library/A"), ["digest-a"])
        XCTAssertEqual(try db.allFingerprintDigests(forFolder: "/library/B"), ["digest-b"])

        try db.removeFingerprintIndexRecords(forFolder: "/library/A")
        XCTAssertTrue(try db.fingerprintLookup(digest: "digest-a", size: 12).isEmpty)
        XCTAssertEqual(try db.fingerprintLookup(digest: "digest-b", size: 34), [second])
    }

    func testFingerprintIndexEmptySaveAndRemovalAreNoOps() throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("FingerprintIndexEmpty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let db = try OrganizerDatabase(url: temporaryDirectory.appendingPathComponent(".organize_cache.db"))
        defer { db.close() }
        try db.ensureFingerprintIndexSchema()

        try db.saveFingerprintIndexRecords([])
        try db.removeFingerprintIndexRecords(forFolder: "/missing")

        XCTAssertEqual(try db.fingerprintLookup(digest: "digest-a", size: 12), [])
        XCTAssertEqual(try db.allFingerprintDigests(forFolder: "/missing"), [])
    }


    // MARK: - DedupeFeatureCache round-trip

    func testDedupeFeatureCacheRoundTrip() throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let dbURL = temporaryDirectory.appendingPathComponent(".organize_cache.db")
        let db = try OrganizerDatabase(url: dbURL)
        defer { db.close() }
        try db.ensureDedupeFeaturesSchema()

        let fixturePath = temporaryDirectory.appendingPathComponent("a.jpg").path
        let record = DedupeFeatureRecord(
            path: fixturePath,
            size: 1234,
            modificationTime: 100.5,
            dhash: 0xDEADBEEFCAFEBABE,
            featurePrintData: Data([1, 2, 3, 4]),
            sharpness: 0.8,
            faceScore: 0.6,
            pixelWidth: 4032,
            pixelHeight: 3024,
            captureDate: Date(timeIntervalSince1970: 1_700_000_000),
            pairedPath: "/dest/a.cr2",
            eyesOpenScore: 0.92,
            smileScore: 0.74,
            subjectSharpness: 0.66,
            subjectMotionBlur: 0.12,
            folderRoot: temporaryDirectory.path
        )
        try db.saveDedupeFeatureRecords([record])

        let loaded = try db.loadDedupeFeatureRecords()
        XCTAssertEqual(loaded.count, 1)
        let restored = try XCTUnwrap(loaded[fixturePath])
        XCTAssertEqual(restored.size, 1234)
        XCTAssertEqual(restored.dhash, 0xDEADBEEFCAFEBABE)
        XCTAssertEqual(restored.featurePrintData, Data([1, 2, 3, 4]))
        XCTAssertEqual(restored.sharpness, 0.8, accuracy: 0.0001)
        XCTAssertEqual(restored.faceScore, 0.6)
        XCTAssertEqual(restored.pixelWidth, 4032)
        XCTAssertEqual(restored.pixelHeight, 3024)
        XCTAssertEqual(try XCTUnwrap(restored.captureDate?.timeIntervalSince1970), 1_700_000_000, accuracy: 0.0001)
        XCTAssertEqual(restored.pairedPath, "/dest/a.cr2")
        XCTAssertEqual(restored.eyesOpenScore, 0.92)
        XCTAssertEqual(restored.smileScore, 0.74)
        XCTAssertEqual(restored.subjectSharpness, 0.66)
        XCTAssertEqual(restored.subjectMotionBlur, 0.12)
        XCTAssertEqual(restored.folderRoot, temporaryDirectory.path)

        let metadataOnly = try db.loadDedupeFeatureMetadataRecords()
        let metadataRecord = try XCTUnwrap(metadataOnly[fixturePath])
        XCTAssertNil(metadataRecord.featurePrintData)
        XCTAssertEqual(metadataRecord.dhash, 0xDEADBEEFCAFEBABE)
        XCTAssertEqual(metadataRecord.eyesOpenScore, 0.92)
        XCTAssertEqual(metadataRecord.smileScore, 0.74)
        XCTAssertEqual(metadataRecord.subjectSharpness, 0.66)
        XCTAssertEqual(metadataRecord.subjectMotionBlur, 0.12)
        XCTAssertEqual(metadataRecord.folderRoot, temporaryDirectory.path)
        XCTAssertEqual(
            try db.loadDedupeFeaturePrintData(for: [fixturePath, "/missing.jpg"])[fixturePath],
            Data([1, 2, 3, 4])
        )

        // Pruning removes paths absent from the fresh set.
        try db.pruneDedupeFeatureRecords(notIn: [])
        XCTAssertTrue(try db.loadDedupeFeatureRecords().isEmpty)
    }

    // MARK: - DedupeSimilarityPreset

    func testSimilarityPresetsAreOrdered() {
        XCTAssertLessThan(
            DedupeSimilarityPreset.strict.similarityThreshold,
            DedupeSimilarityPreset.balanced.similarityThreshold
        )
        XCTAssertLessThan(
            DedupeSimilarityPreset.balanced.similarityThreshold,
            DedupeSimilarityPreset.loose.similarityThreshold
        )
        XCTAssertLessThan(
            DedupeSimilarityPreset.strict.dhashHammingThreshold,
            DedupeSimilarityPreset.loose.dhashHammingThreshold
        )
        for preset in DedupeSimilarityPreset.allCases {
            XCTAssertFalse(preset.title.isEmpty)
            XCTAssertFalse(preset.subtitle.isEmpty)
        }
    }

    // MARK: - Edited variants (edit preservation WP-08, INV-31)

    private func editedVariantCluster(
        members: [PhotoCandidate],
        keeper: String,
        high: Bool = true
    ) -> DuplicateCluster {
        DuplicateCluster(
            kind: .exactDuplicate,
            members: members,
            suggestedKeeperIDs: [keeper],
            bytesIfPruned: 100,
            annotation: high
                ? ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .exactDuplicate))
                : nil
        )
    }

    // AGENTS-INVARIANT: 31
    func testHighConfidenceClusterNeverAutoSelectsEditedVariant() {
        let keeper = candidate(path: "/dest/OTHER.jpg")
        let original = candidate(path: "/dest/x.jpg")
        let variant = candidate(path: "/dest/x-edited.jpg", isProtectedEditedVariant: true)
        let cluster = editedVariantCluster(members: [keeper, original, variant], keeper: "/dest/OTHER.jpg")
        let config = DeduplicateConfiguration(destinationPath: "/dest")
        let snapshot = testScanSnapshot(for: [cluster])

        // Implicit defaults: the cluster is high confidence, so the original
        // is auto-selected for Delete, but the variant never is.
        let defaultPlan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(), clusters: [cluster], configuration: config, snapshot: snapshot
        )
        XCTAssertEqual(defaultPlan.pathsToDelete, ["/dest/x.jpg"])

        // The suggestion helpers the review UI stores as decisions never mark it Delete.
        let suggested = DeduplicationPlanner.suggestedDecisions(for: [cluster], configuration: config)
        XCTAssertEqual(suggested.byPath["/dest/x-edited.jpg"], .keep)
        XCTAssertEqual(suggested.byPath["/dest/x.jpg"], .delete)
        let automatic = DeduplicationPlanner.automaticDecisions(for: [cluster], configuration: config)
        XCTAssertEqual(automatic.byPath["/dest/x-edited.jpg"], .keep)

        let suggestedPlan = DeduplicationPlanner.plan(
            decisions: suggested, clusters: [cluster], configuration: config, snapshot: snapshot
        )
        XCTAssertEqual(suggestedPlan.pathsToDelete, ["/dest/x.jpg"])
    }

    // AGENTS-INVARIANT: 31
    func testDeletingOriginalDoesNotFanOutToEditedVariant() {
        // The variant is a singleton outside every cluster, and its identity is
        // in the snapshot, so only the rules (not a missing identity) keep it.
        let original = candidate(path: "/dest/x.jpg", sidecarPaths: ["/dest/x.xmp"])
        let twin = candidate(path: "/dest/x2.jpg")
        let cluster = editedVariantCluster(members: [original, twin], keeper: "/dest/x2.jpg", high: false)
        let config = DeduplicateConfiguration(destinationPath: "/dest")
        let variantIdentity = FileIdentity(size: 100, digest: "variant")
        let snapshot = testScanSnapshot(
            for: [cluster],
            sidecarOwners: ["/dest/x.xmp": ["/dest/x.jpg", "/dest/x-edited.jpg"]],
            additionalIdentities: ["/dest/x-edited.jpg": variantIdentity]
        )

        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: ["/dest/x.jpg": .delete, "/dest/x2.jpg": .keep]),
            clusters: [cluster],
            configuration: config,
            snapshot: snapshot
        )

        XCTAssertEqual(plan.pathsToDelete, ["/dest/x.jpg"], "A shared sidecar and the variant both survive")

        // Pair fanout: an edited-named RAW+JPEG partner outside every cluster
        // is never pulled in when the other half is explicitly deleted.
        let raw = candidate(path: "/dest/y-edited.dng", pairedPath: "/dest/y-edited.jpg", isRaw: true)
        let rawTwin = candidate(path: "/dest/y2.dng")
        let pairCluster = editedVariantCluster(members: [raw, rawTwin], keeper: "/dest/y2.dng", high: false)
        let pairPlan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: ["/dest/y-edited.dng": .delete, "/dest/y2.dng": .keep]),
            clusters: [pairCluster],
            configuration: config,
            snapshot: testScanSnapshot(for: [pairCluster])
        )
        XCTAssertEqual(pairPlan.pathsToDelete, ["/dest/y-edited.dng"])
    }

    // AGENTS-INVARIANT: 31
    func testExplicitUserDeleteOfVariantIsHonored() {
        let original = candidate(path: "/dest/x.jpg")
        let variant = candidate(path: "/dest/x-edited.jpg", isProtectedEditedVariant: true)
        let cluster = editedVariantCluster(members: [original, variant], keeper: "/dest/x.jpg", high: false)
        let config = DeduplicateConfiguration(destinationPath: "/dest")

        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: ["/dest/x.jpg": .keep, "/dest/x-edited.jpg": .delete]),
            clusters: [cluster],
            configuration: config,
            snapshot: testScanSnapshot(for: [cluster])
        )

        XCTAssertEqual(plan.pathsToDelete, ["/dest/x-edited.jpg"])
        XCTAssertEqual(plan.editedVariantsKeptCount, 0, "A variant the user deleted is not counted as kept")
    }

    // AGENTS-INVARIANT: 31
    func testVariantKeptWhenOriginalDeletedAndFooterCountsIt() {
        let original = candidate(path: "/dest/x.jpg")
        let variant = candidate(path: "/dest/x-edited.jpg", isProtectedEditedVariant: true)
        let other = candidate(path: "/dest/z.jpg")
        let cluster = editedVariantCluster(members: [original, variant, other], keeper: "/dest/z.jpg", high: false)
        let config = DeduplicateConfiguration(destinationPath: "/dest")
        let snapshot = testScanSnapshot(for: [cluster])

        // The variant's Keep (implicit here) does not block deleting its original.
        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: ["/dest/x.jpg": .delete, "/dest/z.jpg": .keep]),
            clusters: [cluster],
            configuration: config,
            snapshot: snapshot
        )
        XCTAssertEqual(plan.pathsToDelete, ["/dest/x.jpg"])
        XCTAssertEqual(plan.editedVariantsKeptCount, 1)

        // Original kept: nothing to count.
        let keptPlan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: ["/dest/x.jpg": .keep, "/dest/z.jpg": .delete]),
            clusters: [cluster],
            configuration: config,
            snapshot: snapshot
        )
        XCTAssertEqual(keptPlan.pathsToDelete, ["/dest/z.jpg"])
        XCTAssertEqual(keptPlan.editedVariantsKeptCount, 0)
    }

    // AGENTS-INVARIANT: 31
    // AGENTS-INVARIANT: 17
    func testPlanIntegrityExpectedIdentityStillRequiredForVariant() {
        let original = candidate(path: "/dest/x.jpg")
        let variant = candidate(path: "/dest/x-edited.jpg", isProtectedEditedVariant: true)
        let cluster = editedVariantCluster(members: [original, variant], keeper: "/dest/x.jpg", high: false)
        let config = DeduplicateConfiguration(destinationPath: "/dest")
        var identities = testScanSnapshot(for: [cluster]).identitiesByPath
        identities["/dest/x-edited.jpg"] = nil
        let snapshot = DeduplicateScanSnapshot(identitiesByPath: identities)

        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(byPath: ["/dest/x.jpg": .keep, "/dest/x-edited.jpg": .delete]),
            clusters: [cluster],
            configuration: config,
            snapshot: snapshot
        )

        XCTAssertTrue(plan.items.isEmpty, "An explicit Delete without a captured identity still fails closed")
    }

    // AGENTS-INVARIANT: 31
    func testFalsePositiveUserNamedEditedFileIsStillProtected() async {
        // D-EPR-06: a user's own `holiday-edited.jpg` beside `holiday.jpg` is
        // treated as an edited variant; the rule fails closed.
        let detection = await DeduplicatePairDetector.detectPairResult(
            in: ["/dest/holiday.jpg", "/dest/holiday-edited.jpg"],
            includeLivePhotos: false
        )
        XCTAssertEqual(detection.editedVariantOriginals, ["/dest/holiday-edited.jpg": "/dest/holiday.jpg"])

        let original = candidate(path: "/dest/holiday.jpg")
        let named = candidate(path: "/dest/holiday-edited.jpg", isProtectedEditedVariant: true)
        let cluster = editedVariantCluster(members: [original, named], keeper: "/dest/holiday.jpg")
        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(),
            clusters: [cluster],
            configuration: DeduplicateConfiguration(destinationPath: "/dest"),
            snapshot: testScanSnapshot(for: [cluster])
        )
        XCTAssertFalse(plan.pathsToDelete.contains("/dest/holiday-edited.jpg"))
    }

    // AGENTS-INVARIANT: 31
    func testScannerFlagsEditedVariantAndDefaultPlanNeverTrashesIt() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ScannerEditedVariant-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let original = temporaryDirectory.appendingPathComponent("IMG_0001.jpg")
        let variant = temporaryDirectory.appendingPathComponent("IMG_0001-edited.jpg")
        try Data(repeating: 0x22, count: 100).write(to: original)
        try Data(repeating: 0x22, count: 100).write(to: variant)

        let config = DeduplicateConfiguration(
            destinationPath: temporaryDirectory.path,
            timeWindowSeconds: 30,
            similarityThreshold: 1.0,
            dhashHammingThreshold: 5,
            treatRawJpegPairsAsUnit: true,
            treatLivePhotoPairsAsUnit: true
        )

        var clusters: [DuplicateCluster] = []
        var finalSummary: DeduplicateSummary?
        for try await event in DeduplicateScanner().scan(configuration: config) {
            switch event {
            case let .clusterDiscovered(cluster): clusters.append(cluster)
            case let .complete(summary): finalSummary = summary
            default: break
            }
        }

        let summary = try XCTUnwrap(finalSummary)
        let members = clusters.flatMap(\.members)
        let variantMember = try XCTUnwrap(members.first { $0.path.hasSuffix("IMG_0001-edited.jpg") })
        let originalMember = try XCTUnwrap(members.first { $0.path.hasSuffix("IMG_0001.jpg") })
        XCTAssertTrue(variantMember.isProtectedEditedVariant)
        XCTAssertFalse(originalMember.isProtectedEditedVariant)

        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(),
            clusters: clusters,
            configuration: config,
            snapshot: summary.scanSnapshot
        )
        XCTAssertFalse(plan.pathsToDelete.contains { $0.hasSuffix("IMG_0001-edited.jpg") })
    }

    // AGENTS-INVARIANT: 31
    func testScannerKeepsEditedVariantProtectedAfterItsOriginalIsGone() async throws {
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ScannerOrphanVariant-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        // The original `IMG_0001.jpg` was deleted earlier; only the variant and
        // an exact copy of it remain.
        let variant = temporaryDirectory.appendingPathComponent("IMG_0001-edited.jpg")
        let copy = temporaryDirectory.appendingPathComponent("IMG_0002.jpg")
        try Data(repeating: 0x33, count: 100).write(to: variant)
        try Data(repeating: 0x33, count: 100).write(to: copy)

        let config = DeduplicateConfiguration(
            destinationPath: temporaryDirectory.path,
            timeWindowSeconds: 30,
            similarityThreshold: 1.0,
            dhashHammingThreshold: 5,
            treatRawJpegPairsAsUnit: true,
            treatLivePhotoPairsAsUnit: true
        )

        var clusters: [DuplicateCluster] = []
        var finalSummary: DeduplicateSummary?
        for try await event in DeduplicateScanner().scan(configuration: config) {
            switch event {
            case let .clusterDiscovered(cluster): clusters.append(cluster)
            case let .complete(summary): finalSummary = summary
            default: break
            }
        }

        let summary = try XCTUnwrap(finalSummary)
        let variantMember = try XCTUnwrap(clusters.flatMap(\.members).first { $0.path.hasSuffix("IMG_0001-edited.jpg") })
        XCTAssertTrue(variantMember.isProtectedEditedVariant)

        let plan = DeduplicationPlanner.plan(
            decisions: DedupeDecisions(),
            clusters: clusters,
            configuration: config,
            snapshot: summary.scanSnapshot
        )
        XCTAssertFalse(plan.pathsToDelete.contains { $0.hasSuffix("IMG_0001-edited.jpg") })
    }

    // MARK: - Helpers

    private func candidate(
        path: String,
        captureDate: Date? = nil,
        dhash: UInt64? = nil,
        featurePrintData: Data? = nil,
        qualityScore: Double = 0.5,
        sharpness: Double = 0,
        size: Int64 = 100,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil,
        faceScore: Double? = nil,
        pairedPath: String? = nil,
        isRaw: Bool = false,
        isLivePhotoStill: Bool = false,
        eyesOpenScore: Double? = nil,
        smileScore: Double? = nil,
        subjectSharpness: Double? = nil,
        subjectMotionBlur: Double? = nil,
        folderRoot: String? = nil,
        sidecarPaths: [String] = [],
        modificationTime: TimeInterval = 0,
        isProtectedEditedVariant: Bool = false
    ) -> PhotoCandidate {
        var built = PhotoCandidate(
            path: path,
            size: size,
            modificationTime: modificationTime,
            captureDate: captureDate,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            dhash: dhash,
            featurePrintData: featurePrintData,
            qualityScore: qualityScore,
            sharpness: sharpness,
            faceScore: faceScore,
            isRaw: isRaw,
            isLivePhotoStill: isLivePhotoStill,
            pairedPath: pairedPath,
            eyesOpenScore: eyesOpenScore,
            smileScore: smileScore,
            subjectSharpness: subjectSharpness,
            subjectMotionBlur: subjectMotionBlur,
            folderRoot: folderRoot,
            sidecarPaths: sidecarPaths
        )
        built.isProtectedEditedVariant = isProtectedEditedVariant
        return built
    }

    private func makeGradientImage(reversed: Bool) -> CGImage {
        makeImage(width: 18, height: 16) { x, _, width, _ in
            let value = UInt8((Double(reversed ? width - 1 - x : x) / Double(width - 1)) * 255.0)
            return (value, value, value, 255)
        }
    }

    private func makeCheckerboardImage() -> CGImage {
        makeImage(width: 32, height: 32) { x, y, _, _ in
            let value: UInt8 = ((x / 4 + y / 4).isMultiple(of: 2)) ? 255 : 0
            return (value, value, value, 255)
        }
    }

    private func makeImage(
        width: Int,
        height: Int,
        pixel: (Int, Int, Int, Int) -> (UInt8, UInt8, UInt8, UInt8)
    ) -> CGImage {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let (r, g, b, a) = pixel(x, y, width, height)
                bytes[offset] = r
                bytes[offset + 1] = g
                bytes[offset + 2] = b
                bytes[offset + 3] = a
            }
        }

        let data = Data(bytes) as CFData
        let provider = CGDataProvider(data: data)!
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
    }

    private func writePNG(
        _ image: CGImage,
        to url: URL,
        typeIdentifier: String = UTType.png.identifier,
        properties: [CFString: Any]? = nil
    ) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            typeIdentifier as CFString,
            1,
            nil
        ) else {
            throw TestFailure.expectedFailure("Could not create image destination")
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary?)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }
}

private final class TrashedURLBag: @unchecked Sendable {
    private let lock = NSLock()
    private var urlsByOriginalPath: [String: URL] = [:]

    func add(originalPath: String, trashURL: URL) {
        lock.lock()
        defer { lock.unlock() }
        urlsByOriginalPath[originalPath] = trashURL
    }

    func snapshot() -> [String: URL] {
        lock.lock()
        defer { lock.unlock() }
        return urlsByOriginalPath
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        urlsByOriginalPath.removeAll()
    }
}

private final class DeduplicateExecutorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var executor: DeduplicateExecutor?

    func set(_ executor: DeduplicateExecutor) {
        lock.lock()
        defer { lock.unlock() }
        self.executor = executor
    }

    func cancel() {
        lock.lock()
        let executor = self.executor
        lock.unlock()
        executor?.cancel()
    }
}

private struct TestDedupeFileError: Error, LocalizedError, Equatable {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}

private final class FeaturePrintRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var paths: [String] {
        lock.lock()
        let paths = storage
        lock.unlock()
        return paths
    }

    var countsByPath: [String: Int] {
        lock.lock()
        let counts = storage.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        lock.unlock()
        return counts
    }

    func record(_ path: String) {
        lock.lock()
        storage.append(path)
        lock.unlock()
    }
}

private final class MockDeduplicateFileOperations: DeduplicateFileOperations, @unchecked Sendable {
    private let trashRoot: URL?
    private let removeErrors: [String: TestDedupeFileError]
    private let trashErrors: [String: TestDedupeFileError]
    private let moveErrors: [String: TestDedupeFileError]
    private let afterTrash: @Sendable (URL) -> Void

    init(
        trashRoot: URL? = nil,
        removeErrors: [String: TestDedupeFileError] = [:],
        trashErrors: [String: TestDedupeFileError] = [:],
        moveErrors: [String: TestDedupeFileError] = [:],
        afterTrash: @escaping @Sendable (URL) -> Void = { _ in }
    ) {
        self.trashRoot = trashRoot
        self.removeErrors = removeErrors
        self.trashErrors = trashErrors
        self.moveErrors = moveErrors
        self.afterTrash = afterTrash
    }

    func removeItem(at url: URL) throws {
        if let error = removeErrors[url.path] {
            throw error
        }
        try FileManager.default.removeItem(at: url)
    }

    func trashItem(at url: URL) throws -> URL? {
        let matchingError = trashErrors.first { originalPath, _ in
            url.lastPathComponent.hasSuffix(URL(fileURLWithPath: originalPath).lastPathComponent)
        }?.value
        if let error = matchingError {
            throw error
        }
        let root = trashRoot ?? URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("MockDedupeTrash-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let trashURL = root.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
        try FileManager.default.moveItem(at: url, to: trashURL)
        afterTrash(url)
        return trashURL
    }

    func moveItem(at sourceURL: URL, to destinationURL: URL) throws {
        if let error = moveErrors[sourceURL.path] {
            throw error
        }
        try FileManager.default.moveItem(at: sourceURL, to: destinationURL)
    }

    func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: createIntermediates)
    }
}
