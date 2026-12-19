import CoreGraphics
import CoreImage
import ImageIO
import Vision

/// Analyzes face landmarks to detect eyes-open state, smile confidence,
/// subject-focused sharpness, and motion blur on the subject.
public enum FaceExpressionAnalyzer {
    public struct Result: Sendable, Equatable {
        public var eyesOpenConfidence: Double
        public var smileConfidence: Double
        public var subjectSharpness: Double
        public var subjectMotionBlur: Double

        public init(
            eyesOpenConfidence: Double = 0,
            smileConfidence: Double = 0,
            subjectSharpness: Double = 0,
            subjectMotionBlur: Double = 0
        ) {
            self.eyesOpenConfidence = eyesOpenConfidence
            self.smileConfidence = smileConfidence
            self.subjectSharpness = subjectSharpness
            self.subjectMotionBlur = subjectMotionBlur
        }
    }

    struct LandmarkMeasurement {
        var boundingBox: CGRect
        var leftEye: [CGPoint]?
        var rightEye: [CGPoint]?
        var outerLips: [CGPoint]?
    }

    /// Analyze expression traits from existing face observations.
    /// Returns `nil` if no faces have usable landmarks.
    public static func analyze(
        cgImage: CGImage,
        orientation: CGImagePropertyOrientation = .up,
        faceObservations: [VNFaceObservation]
    ) -> Result? {
        let measurements = faceObservations.compactMap { face -> LandmarkMeasurement? in
            guard let landmarks = face.landmarks else { return nil }
            return LandmarkMeasurement(
                boundingBox: face.boundingBox,
                leftEye: landmarks.leftEye?.normalizedPoints,
                rightEye: landmarks.rightEye?.normalizedPoints,
                outerLips: landmarks.outerLips?.normalizedPoints
            )
        }
        return analyze(cgImage: cgImage, orientation: orientation, measurements: measurements)
    }

    static func analyze(
        cgImage: CGImage,
        orientation: CGImagePropertyOrientation = .up,
        measurements: [LandmarkMeasurement]
    ) -> Result? {
        guard !measurements.isEmpty else { return nil }
        var totalEyesOpen = 0.0
        var totalSmile = 0.0
        var totalSubjectSharpness = 0.0
        var count = 0

        for measurement in measurements {
            count += 1

            if let leftEye = measurement.leftEye, let rightEye = measurement.rightEye {
                totalEyesOpen += eyesOpenScore(leftPoints: leftEye, rightPoints: rightEye)
            } else {
                totalEyesOpen += 0.5
            }
            if let outerLips = measurement.outerLips {
                totalSmile += smileScore(points: outerLips)
            }

            let faceSharpness = regionSharpness(
                cgImage: cgImage,
                orientation: orientation,
                normalizedRect: measurement.boundingBox
            )
            totalSubjectSharpness += faceSharpness
        }

        guard count > 0 else { return nil }

        let avgSubjectSharpness = totalSubjectSharpness / Double(count)
        let globalSharpness = globalImageSharpness(cgImage: cgImage)
        let motionBlur: Double = if globalSharpness > 0.01 {
            max(0, 1.0 - avgSubjectSharpness / globalSharpness) * 0.5
        } else {
            0
        }

        return Result(
            eyesOpenConfidence: totalEyesOpen / Double(count),
            smileConfidence: totalSmile / Double(count),
            subjectSharpness: avgSubjectSharpness,
            subjectMotionBlur: min(1.0, motionBlur)
        )
    }

    // MARK: - Eyes-open detection

    static func eyesOpenScore(leftPoints: [CGPoint], rightPoints: [CGPoint]) -> Double {
        let leftOpenness = eyeOpenness(points: leftPoints)
        let rightOpenness = eyeOpenness(points: rightPoints)
        return (leftOpenness + rightOpenness) / 2.0
    }

    static func eyeOpenness(points: [CGPoint]) -> Double {
        guard points.count >= 6 else { return 0.5 }

        let ys = points.map(\.y)
        guard let minY = ys.min(), let maxY = ys.max() else { return 0.5 }
        let height = maxY - minY

        let xs = points.map(\.x)
        guard let minX = xs.min(), let maxX = xs.max() else { return 0.5 }
        let width = maxX - minX

        guard width > 0.001 else { return 0.5 }
        let aspectRatio = height / width

        return min(1.0, max(0.0, aspectRatio / 0.5))
    }

    // MARK: - Smile detection

    static func smileScore(points: [CGPoint]) -> Double {
        guard points.count >= 6 else { return 0.0 }

        let xs = points.map(\.x)
        let ys = points.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(),
              let minY = ys.min(), let maxY = ys.max() else { return 0.0 }

        let mouthWidth = maxX - minX
        let mouthHeight = maxY - minY

        guard mouthHeight > 0.001 else { return 0.0 }
        let widthToHeight = mouthWidth / mouthHeight

        return min(1.0, max(0.0, (widthToHeight - 1.5) / 3.0))
    }

    // MARK: - Region sharpness (Laplacian)

    /// Maps a Vision normalized bounding box (bottom-left origin, in EXIF-oriented
    /// display space) into the raw `CGImage`'s top-left pixel space so rotated
    /// portraits crop the actual face pixels rather than background (CF-42).
    static func rawPixelRect(
        fromVisionNormalizedRect normalizedRect: CGRect,
        rawWidth: CGFloat,
        rawHeight: CGFloat,
        orientation: CGImagePropertyOrientation
    ) -> CGRect {
        // Displayed top-left normalized coordinates: x_d in [0, 1], y_d in [0, 1].
        let xd0 = normalizedRect.minX
        let xd1 = normalizedRect.maxX
        let yd0 = 1.0 - normalizedRect.maxY
        let yd1 = 1.0 - normalizedRect.minY

        func toRaw(_ xd: CGFloat, _ yd: CGFloat) -> CGPoint {
            switch orientation {
            case .up:
                return CGPoint(x: xd, y: yd)
            case .upMirrored:
                return CGPoint(x: 1.0 - xd, y: yd)
            case .down:
                return CGPoint(x: 1.0 - xd, y: 1.0 - yd)
            case .downMirrored:
                return CGPoint(x: xd, y: 1.0 - yd)
            case .leftMirrored:
                return CGPoint(x: yd, y: xd)
            case .right:
                return CGPoint(x: yd, y: 1.0 - xd)
            case .rightMirrored:
                return CGPoint(x: 1.0 - yd, y: 1.0 - xd)
            case .left:
                return CGPoint(x: 1.0 - yd, y: xd)
            }
        }

        let p0 = toRaw(xd0, yd0)
        let p1 = toRaw(xd1, yd1)
        let minU = min(p0.x, p1.x)
        let maxU = max(p0.x, p1.x)
        let minV = min(p0.y, p1.y)
        let maxV = max(p0.y, p1.y)
        return CGRect(
            x: minU * rawWidth,
            y: minV * rawHeight,
            width: (maxU - minU) * rawWidth,
            height: (maxV - minV) * rawHeight
        )
    }

    static func regionSharpness(
        cgImage: CGImage,
        orientation: CGImagePropertyOrientation = .up,
        normalizedRect: CGRect
    ) -> Double {
        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        let pixelRect = rawPixelRect(
            fromVisionNormalizedRect: normalizedRect,
            rawWidth: imgW,
            rawHeight: imgH,
            orientation: orientation
        )
        .insetBy(dx: -10, dy: -10)
        .intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH))

        guard pixelRect.width > 8, pixelRect.height > 8,
              let cropped = cgImage.cropping(to: pixelRect) else {
            return 0
        }

        return laplacianVariance(cgImage: cropped)
    }

    static func globalImageSharpness(cgImage: CGImage) -> Double {
        let maxDim = 128
        let scale = min(1.0, Double(maxDim) / Double(max(cgImage.width, cgImage.height)))
        let w = max(8, Int(Double(cgImage.width) * scale))
        let h = max(8, Int(Double(cgImage.height) * scale))

        var pixels = [UInt8](repeating: 0, count: w * h)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &pixels, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: w,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return 0 }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        return laplacianVarianceFromGray(pixels: pixels, width: w, height: h)
    }

    // MARK: - Laplacian variance

    static func laplacianVariance(cgImage: CGImage) -> Double {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 2, h > 2 else { return 0 }

        var pixels = [UInt8](repeating: 0, count: w * h)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &pixels, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: w,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return 0 }
        ctx.interpolationQuality = .none
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        return laplacianVarianceFromGray(pixels: pixels, width: w, height: h)
    }

    static func laplacianVarianceFromGray(pixels: [UInt8], width w: Int, height h: Int) -> Double {
        guard w > 2, h > 2 else { return 0 }
        var sum = 0.0
        var sumSq = 0.0
        var count = 0.0

        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let center = Double(pixels[y * w + x])
                let top = Double(pixels[(y - 1) * w + x])
                let bottom = Double(pixels[(y + 1) * w + x])
                let left = Double(pixels[y * w + (x - 1)])
                let right = Double(pixels[y * w + (x + 1)])
                let lap = top + bottom + left + right - 4.0 * center
                sum += lap
                sumSq += lap * lap
                count += 1.0
            }
        }

        guard count > 0 else { return 0 }
        let mean = sum / count
        let variance = sumSq / count - mean * mean
        return Foundation.log10(1.0 + max(0, variance) * 20.0) / Foundation.log10(21.0)
    }
}
