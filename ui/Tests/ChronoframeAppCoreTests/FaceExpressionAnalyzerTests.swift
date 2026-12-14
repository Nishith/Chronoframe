import XCTest
import Vision
@testable import ChronoframeCore

final class FaceExpressionAnalyzerTests: XCTestCase {
    func testEyeOpenness() {
        // Open eye (approx 0.4 aspect ratio)
        let openPoints = [
            CGPoint(x: 0, y: 5), CGPoint(x: 5, y: 10), CGPoint(x: 10, y: 5),
            CGPoint(x: 10, y: 5), CGPoint(x: 5, y: 0), CGPoint(x: 0, y: 5)
        ]
        let openScore = FaceExpressionAnalyzer.eyeOpenness(points: openPoints)
        XCTAssertGreaterThan(openScore, 0.8)
        
        // Closed eye (approx 0.05 aspect ratio)
        let closedPoints = [
            CGPoint(x: 0, y: 1), CGPoint(x: 5, y: 1.5), CGPoint(x: 10, y: 1),
            CGPoint(x: 10, y: 1), CGPoint(x: 5, y: 0.5), CGPoint(x: 0, y: 1)
        ]
        let closedScore = FaceExpressionAnalyzer.eyeOpenness(points: closedPoints)
        XCTAssertLessThan(closedScore, 0.3)
    }
    
    func testLaplacianVarianceFromGray() {
        // Flat gray image - zero variance
        let flatPixels: [UInt8] = Array(repeating: 128, count: 100)
        let flatVar = FaceExpressionAnalyzer.laplacianVarianceFromGray(pixels: flatPixels, width: 10, height: 10)
        XCTAssertEqual(flatVar, 0.0)
        
        // High contrast checkerboard
        var checkerboard = [UInt8](repeating: 0, count: 100)
        for i in 0..<100 {
            checkerboard[i] = (i % 2 == 0) ? 255 : 0
        }
        let highVar = FaceExpressionAnalyzer.laplacianVarianceFromGray(pixels: checkerboard, width: 10, height: 10)
        XCTAssertGreaterThan(highVar, 0.5)
    }
    
    func testGlobalImageSharpness() {
        let width = 64
        let height = 64
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<pixels.count {
            pixels[i] = (i % 8 == 0) ? 255 : 0
        }
        
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let cgImage = context.makeImage()!
        
        let sharpness = FaceExpressionAnalyzer.globalImageSharpness(cgImage: cgImage)
        XCTAssertGreaterThanOrEqual(sharpness, 0.0)
    }
    
    func testLaplacianVariance() {
        let width = 32
        let height = 32
        var pixels = [UInt8](repeating: 128, count: width * height * 4)
        
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let cgImage = context.makeImage()!
        
        let flatVar = FaceExpressionAnalyzer.laplacianVariance(cgImage: cgImage)
        XCTAssertEqual(flatVar, 0.0)
    }

    func testLaplacianVarianceZeroSize() {
        let width = 0
        let height = 0
        let pixels: [UInt8] = []
        let val = FaceExpressionAnalyzer.laplacianVarianceFromGray(pixels: pixels, width: width, height: height)
        XCTAssertEqual(val, 0.0)
    }

    func testAnalyzeWithNoFaces() {
        let width = 64
        let height = 64
        var pixels = [UInt8](repeating: 128, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let cgImage = context.makeImage()!
        
        let result = FaceExpressionAnalyzer.analyze(cgImage: cgImage, faceObservations: [])
        XCTAssertNil(result)
    }

    func testAnalyzeWithInvalidObservation() {
        let width = 10
        let height = 10
        var pixels = [UInt8](repeating: 128, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let cgImage = context.makeImage()!
        
        let observation = VNFaceObservation(boundingBox: CGRect(x: 0, y: 0, width: 1, height: 1))
        let result = FaceExpressionAnalyzer.analyze(cgImage: cgImage, faceObservations: [observation])
        XCTAssertNil(result)
    }

    func testAnalyzeCombinesLandmarkMeasurements() throws {
        let width = 32
        let height = 32
        var pixels = (0..<(width * height * 4)).map { UInt8($0 % 255) }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let cgImage = try XCTUnwrap(context.makeImage())
        let openEye = [
            CGPoint(x: 0, y: 0.2), CGPoint(x: 0.25, y: 0.4), CGPoint(x: 0.5, y: 0.2),
            CGPoint(x: 0.5, y: 0.2), CGPoint(x: 0.25, y: 0.0), CGPoint(x: 0, y: 0.2)
        ]
        let smilingMouth = [
            CGPoint(x: 0, y: 0.5), CGPoint(x: 0.5, y: 0.56), CGPoint(x: 1, y: 0.5),
            CGPoint(x: 1, y: 0.5), CGPoint(x: 0.5, y: 0.44), CGPoint(x: 0, y: 0.5)
        ]
        let measurements = [
            FaceExpressionAnalyzer.LandmarkMeasurement(
                boundingBox: CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5),
                leftEye: openEye,
                rightEye: openEye,
                outerLips: smilingMouth
            ),
            FaceExpressionAnalyzer.LandmarkMeasurement(
                boundingBox: CGRect(x: 0.1, y: 0.1, width: 0.01, height: 0.01),
                leftEye: nil,
                rightEye: nil,
                outerLips: nil
            )
        ]

        let result = try XCTUnwrap(FaceExpressionAnalyzer.analyze(cgImage: cgImage, measurements: measurements))

        XCTAssertGreaterThan(result.eyesOpenConfidence, 0.6)
        XCTAssertLessThan(result.eyesOpenConfidence, 0.8)
        XCTAssertGreaterThan(result.smileConfidence, 0)
        XCTAssertGreaterThanOrEqual(result.subjectSharpness, 0)
        XCTAssertGreaterThanOrEqual(result.subjectMotionBlur, 0)
        XCTAssertLessThanOrEqual(result.subjectMotionBlur, 1)
        XCTAssertNil(FaceExpressionAnalyzer.analyze(cgImage: cgImage, measurements: []))
    }

    func testRegionSharpness() {
        let width = 128
        let height = 128
        var pixels = [UInt8](repeating: 128, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let cgImage = context.makeImage()!
        
        let sharpness = FaceExpressionAnalyzer.regionSharpness(cgImage: cgImage, normalizedRect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        XCTAssertEqual(sharpness, 0.0)
    }

    func testRegionSharpnessRespectsExifOrientationOnRotatedPortrait() throws {
        // Raw landscape buffer (160x80) representing an EXIF `.right` (orientation 6, 90° CW)
        // portrait photo. Paint a sharp checkerboard ONLY in the raw bottom-left quadrant
        // (u in [0, 0.25], v in [0.65, 1.0]), which rotates 90° CW to displayed top-left
        // (x_d in [0.0, 0.35], y_d in [0.0, 0.25] -> Vision bottom-left y in [0.75, 1.0]).
        let width = 160
        let height = 80
        var pixels = [UInt8](repeating: 128, count: width * height)
        for y in 52..<height {
            for x in 0..<40 {
                pixels[y * width + x] = ((x + y) % 2 == 0) ? 255 : 0
            }
        }
        let ctx = try XCTUnwrap(CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        let cgImage = try XCTUnwrap(ctx.makeImage())
        // Vision bounding box at displayed top-left of the oriented portrait.
        let visionFaceRect = CGRect(x: 0.02, y: 0.77, width: 0.28, height: 0.20)

        let unoriented = FaceExpressionAnalyzer.regionSharpness(
            cgImage: cgImage,
            orientation: .up,
            normalizedRect: visionFaceRect
        )
        let oriented = FaceExpressionAnalyzer.regionSharpness(
            cgImage: cgImage,
            orientation: .right,
            normalizedRect: visionFaceRect
        )

        XCTAssertEqual(unoriented, 0.0, "Unoriented crop misses the rotated face and reads flat gray")
        XCTAssertGreaterThan(oriented, 0.5, "EXIF .right-oriented crop must read the sharp face pixels (CF-42)")

        // Verify all 8 EXIF orientations map a displayed top-left Vision rect (x_d in [0, 0.25],
        // y_d in [0, 0.25]) onto the exact expected raw corner of a 100x200 raw buffer.
        let visionTopLeft = CGRect(x: 0.0, y: 0.75, width: 0.25, height: 0.25)
        let expectedRawCorners: [(CGImagePropertyOrientation, CGRect)] = [
            (.up, CGRect(x: 0, y: 0, width: 25, height: 50)),
            (.upMirrored, CGRect(x: 75, y: 0, width: 25, height: 50)),
            (.down, CGRect(x: 75, y: 150, width: 25, height: 50)),
            (.downMirrored, CGRect(x: 0, y: 150, width: 25, height: 50)),
            (.leftMirrored, CGRect(x: 0, y: 0, width: 25, height: 50)),
            (.right, CGRect(x: 0, y: 150, width: 25, height: 50)),
            (.rightMirrored, CGRect(x: 75, y: 150, width: 25, height: 50)),
            (.left, CGRect(x: 75, y: 0, width: 25, height: 50)),
        ]
        for (orientation, expected) in expectedRawCorners {
            let actual = FaceExpressionAnalyzer.rawPixelRect(
                fromVisionNormalizedRect: visionTopLeft,
                rawWidth: 100,
                rawHeight: 200,
                orientation: orientation
            )
            XCTAssertEqual(actual.minX, expected.minX, accuracy: 0.001, "orientation \(orientation.rawValue) minX")
            XCTAssertEqual(actual.minY, expected.minY, accuracy: 0.001, "orientation \(orientation.rawValue) minY")
            XCTAssertEqual(actual.width, expected.width, accuracy: 0.001, "orientation \(orientation.rawValue) width")
            XCTAssertEqual(actual.height, expected.height, accuracy: 0.001, "orientation \(orientation.rawValue) height")
        }
    }

    func testSmileScore() {
        // Wide mouth (smile)
        let smilePoints = [
            CGPoint(x: 0, y: 5), CGPoint(x: 5, y: 6), CGPoint(x: 10, y: 5),
            CGPoint(x: 10, y: 5), CGPoint(x: 5, y: 4), CGPoint(x: 0, y: 5)
        ]
        let smileScore = FaceExpressionAnalyzer.smileScore(points: smilePoints)
        XCTAssertGreaterThan(smileScore, 0.1)
        
        // Narrow mouth (no smile)
        let neutralPoints = [
            CGPoint(x: 0, y: 5), CGPoint(x: 5, y: 10), CGPoint(x: 10, y: 5),
            CGPoint(x: 10, y: 5), CGPoint(x: 5, y: 0), CGPoint(x: 0, y: 5)
        ]
        let neutralScore = FaceExpressionAnalyzer.smileScore(points: neutralPoints)
        XCTAssertEqual(neutralScore, 0.0)
    }
    
    func testEyesOpenScore() {
        let leftPoints = [
            CGPoint(x: 0, y: 5), CGPoint(x: 5, y: 10), CGPoint(x: 10, y: 5),
            CGPoint(x: 10, y: 5), CGPoint(x: 5, y: 0), CGPoint(x: 0, y: 5)
        ]
        let rightPoints = leftPoints
        let score = FaceExpressionAnalyzer.eyesOpenScore(leftPoints: leftPoints, rightPoints: rightPoints)
        XCTAssertGreaterThan(score, 0.8)
    }

    func testEyeOpennessFewerThanSixPoints() {
        let score = FaceExpressionAnalyzer.eyeOpenness(points: [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1)])
        XCTAssertEqual(score, 0.5)
    }

    func testEyeOpennessZeroWidth() {
        // All points share the same x — width collapses to 0, guard fires
        let zeroWidthPoints = (0..<6).map { CGPoint(x: 5, y: Double($0)) }
        let score = FaceExpressionAnalyzer.eyeOpenness(points: zeroWidthPoints)
        XCTAssertEqual(score, 0.5)
    }

    func testSmileScoreFewerThanSixPoints() {
        let score = FaceExpressionAnalyzer.smileScore(points: [CGPoint(x: 0, y: 0)])
        XCTAssertEqual(score, 0.0)
    }

    func testSmileScoreZeroHeight() {
        // All points at the same y — mouthHeight is 0, guard fires
        let flatPoints = (0..<6).map { CGPoint(x: Double($0), y: 5.0) }
        let score = FaceExpressionAnalyzer.smileScore(points: flatPoints)
        XCTAssertEqual(score, 0.0)
    }

    func testLaplacianVarianceTinyImage() {
        // 2×2 image triggers the `guard w > 2, h > 2` early return
        let w = 2, h = 2
        var pixels = [UInt8](repeating: 128, count: w * h)
        let ctx = CGContext(
            data: &pixels, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        )!
        let result = FaceExpressionAnalyzer.laplacianVariance(cgImage: ctx.makeImage()!)
        XCTAssertEqual(result, 0.0)
    }

    func testResultDefaultInit() {
        let r = FaceExpressionAnalyzer.Result()
        XCTAssertEqual(r.eyesOpenConfidence, 0)
        XCTAssertEqual(r.smileConfidence, 0)
        XCTAssertEqual(r.subjectSharpness, 0)
        XCTAssertEqual(r.subjectMotionBlur, 0)
    }

    func testResultEquality() {
        let a = FaceExpressionAnalyzer.Result(eyesOpenConfidence: 0.9, smileConfidence: 0.5,
                                               subjectSharpness: 0.8, subjectMotionBlur: 0.1)
        let b = FaceExpressionAnalyzer.Result(eyesOpenConfidence: 0.9, smileConfidence: 0.5,
                                               subjectSharpness: 0.8, subjectMotionBlur: 0.1)
        XCTAssertEqual(a, b)
    }

    func testAnalyzeWithFlatImageHasZeroMotionBlur() throws {
        let width = 32
        let height = 32
        var pixels = [UInt8](repeating: 128, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let cgImage = try XCTUnwrap(context.makeImage())
        let measurements = [
            FaceExpressionAnalyzer.LandmarkMeasurement(
                boundingBox: CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5),
                leftEye: nil,
                rightEye: nil,
                outerLips: nil
            )
        ]

        let result = try XCTUnwrap(FaceExpressionAnalyzer.analyze(cgImage: cgImage, measurements: measurements))
        XCTAssertEqual(result.subjectMotionBlur, 0.0)
    }
}
