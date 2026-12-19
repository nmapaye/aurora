#if canImport(CoreGraphics) && canImport(Vision) && canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO
import Vision
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Input image payload accepted by the Apple CoreGraphics/ImageIO/Vision backend.
public enum DrinkPhotoRawInput: @unchecked Sendable {
    case cgImage(CGImage, orientation: CGImagePropertyOrientation = .up)
    case imageData(Data)
}

/// Normalized upright `CGImage` capped to the pipeline's `maxSide`.
public struct DrinkPhotoNormalizedImage: @unchecked Sendable {
    public let cgImage: CGImage

    public init(cgImage: CGImage) {
        self.cgImage = cgImage
    }
}

/// Apple CoreGraphics, ImageIO, CryptoKit, and Vision implementations for
/// `DrinkPhotoPipeline` and baseline comparison.
public enum DrinkPhotoVisionBackend {
    public enum BackendError: Error {
        case decodeFailed
    }

    // MARK: - Hashing

    public static func sha256Hex(_ data: Data) -> String {
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
        #else
        return "\(data.count)-\(data.hashValue)"
        #endif
    }

    public static func preDigest(_ input: DrinkPhotoRawInput) -> String? {
        switch input {
        case .imageData(let data):
            return "data:" + sha256Hex(data)
        case .cgImage(let image, let orientation):
            return cgImageDigest(image, orientation: orientation)
        }
    }

    public static func postDigest(_ normalized: DrinkPhotoNormalizedImage) -> String {
        if let d = cgImageDigest(normalized.cgImage, orientation: .up) {
            return d
        }
        return "dim:\(normalized.cgImage.width)x\(normalized.cgImage.height)"
    }

    private static func cgImageDigest(_ image: CGImage, orientation: CGImagePropertyOrientation) -> String? {
        guard let provider = image.dataProvider, let cfData = provider.data else { return nil }
        let bytes = cfData as Data
        #if canImport(CryptoKit)
        var hasher = SHA256()
        let header: [UInt64] = [
            UInt64(image.width),
            UInt64(image.height),
            UInt64(image.bytesPerRow),
            UInt64(image.bitsPerPixel),
            UInt64(orientation.rawValue),
        ]
        header.withUnsafeBytes { hasher.update(bufferPointer: $0) }
        hasher.update(data: bytes)
        return "cg:" + hasher.finalize().map { String(format: "%02x", $0) }.joined()
        #else
        return "cg:\(image.width)x\(image.height)-\(orientation.rawValue)-\(bytes.count)"
        #endif
    }

    // MARK: - Normalization

    public static func normalize(_ input: DrinkPhotoRawInput, maxSide: Int) throws -> DrinkPhotoNormalizedImage {
        try Task.checkCancellation()
        switch input {
        case .imageData(let data):
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
                throw BackendError.decodeFailed
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, maxSide),
            ]
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw BackendError.decodeFailed
            }
            return DrinkPhotoNormalizedImage(cgImage: thumb)

        case .cgImage(let image, let orientation):
            let currentMax = max(image.width, image.height)
            if orientation == .up && currentMax <= maxSide {
                return DrinkPhotoNormalizedImage(cgImage: image)
            }
            guard let rendered = renderUpright(image, orientation: orientation, maxSide: maxSide) else {
                throw BackendError.decodeFailed
            }
            return DrinkPhotoNormalizedImage(cgImage: rendered)
        }
    }

    public static func downscale(_ image: CGImage, maxSide: Int) -> CGImage {
        if max(image.width, image.height) <= maxSide {
            return image
        }
        return renderUpright(image, orientation: .up, maxSide: maxSide) ?? image
    }

    private static func renderUpright(
        _ image: CGImage,
        orientation: CGImagePropertyOrientation,
        maxSide: Int
    ) -> CGImage? {
        let srcW = CGFloat(image.width)
        let srcH = CGFloat(image.height)
        guard srcW > 0, srcH > 0 else { return nil }
        let swapsAxes = [.left, .leftMirrored, .right, .rightMirrored].contains(orientation)
        let orientedW = swapsAxes ? srcH : srcW
        let orientedH = swapsAxes ? srcW : srcH
        let scale = min(1.0, CGFloat(max(1, maxSide)) / max(orientedW, orientedH))
        let dstW = max(1, Int((orientedW * scale).rounded()))
        let dstH = max(1, Int((orientedH * scale).rounded()))

        let colorSpace = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.interpolationQuality = .medium
        let fw = CGFloat(dstW)
        let fh = CGFloat(dstH)
        var transform = CGAffineTransform.identity
        switch orientation {
        case .up:
            break
        case .upMirrored:
            transform = CGAffineTransform(translationX: fw, y: 0).scaledBy(x: -1, y: 1)
        case .down:
            transform = CGAffineTransform(translationX: fw, y: fh).rotated(by: .pi)
        case .downMirrored:
            transform = CGAffineTransform(translationX: 0, y: fh).scaledBy(x: 1, y: -1)
        case .leftMirrored:
            transform = CGAffineTransform(translationX: fh, y: fw).rotated(by: .pi / 2).scaledBy(x: -1, y: 1)
        case .right:
            transform = CGAffineTransform(translationX: fw, y: 0).rotated(by: .pi / 2)
        case .rightMirrored:
            transform = CGAffineTransform(scaleX: -1, y: 1).rotated(by: -.pi / 2)
        case .left:
            transform = CGAffineTransform(translationX: 0, y: fh).rotated(by: -.pi / 2)
        @unknown default:
            break
        }
        ctx.concatenate(transform)
        let drawRect = swapsAxes
            ? CGRect(x: 0, y: 0, width: fh, height: fw)
            : CGRect(x: 0, y: 0, width: fw, height: fh)
        ctx.draw(image, in: drawRect)
        return ctx.makeImage()
    }

    // MARK: - Vision Stages

    public static func detectBarcodes(_ image: CGImage) throws -> [String] {
        try Task.checkCancellation()
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.ean13, .ean8, .upce, .itf14]
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        try handler.perform([request])
        try Task.checkCancellation()
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }

    public static func recognizeText(
        _ image: CGImage,
        level: VNRequestTextRecognitionLevel,
        languageCorrection: Bool
    ) throws -> [DrinkPhotoTextLine] {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = languageCorrection
        request.recognitionLanguages = ["en-US"]
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        try handler.perform([request])
        try Task.checkCancellation()
        return (request.results ?? []).compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            return DrinkPhotoTextLine(text: top.string, confidence: top.confidence)
        }
    }

    public static func classifyImage(_ image: CGImage) throws -> DrinkPhotoClassificationResult {
        try Task.checkCancellation()
        let request = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        try handler.perform([request])
        try Task.checkCancellation()
        var labels: [String: Double] = [:]
        var hasDrinkCue = false
        var topNonDrink = 0.0
        for result in request.results ?? [] {
            let conf = Double(result.confidence)
            let id = result.identifier.lowercased()
            if conf >= 0.3 {
                labels[result.identifier] = conf
            }
            if DrinkPhotoClassificationResult.drinkOrContainerIdentifiers.contains(id) {
                if conf >= 0.15 {
                    hasDrinkCue = true
                }
            } else if conf > topNonDrink {
                topNonDrink = conf
            }
        }
        return DrinkPhotoClassificationResult(
            labels: labels,
            hasDrinkOrContainerCue: hasDrinkCue,
            topNonDrinkConfidence: topNonDrink
        )
    }

    /// Monolithic Vision baseline matching the original `DrinkPhotoAnalyzer.vision(_:)`.
    public static func visionBaselineMonolithic(_ image: CGImage) throws -> DrinkPhotoObservation {
        try Task.checkCancellation()
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .accurate
        text.usesLanguageCorrection = true
        text.recognitionLanguages = ["en-US"]
        let barcodes = VNDetectBarcodesRequest()
        barcodes.symbologies = [.ean13, .ean8, .upce, .itf14]
        let classify = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        try handler.perform([text, barcodes, classify])
        let lines = (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        let codes = (barcodes.results ?? []).compactMap(\.payloadStringValue)
        var labels: [String: Double] = [:]
        for result in (classify.results ?? []) where result.confidence >= 0.3 {
            labels[result.identifier] = Double(result.confidence)
        }
        return DrinkPhotoObservation(recognizedText: lines, barcodes: codes, labels: labels)
    }

    // MARK: - Backend Factory

    public static func makeBackends(
        modelWords: @escaping @Sendable (CGImage, Int) async -> (drink: String, brand: String)? = { _, _ in nil }
    ) -> DrinkPhotoBackends<DrinkPhotoRawInput, DrinkPhotoNormalizedImage> {
        DrinkPhotoBackends(
            preDigest: { input in preDigest(input) },
            normalize: { input, maxSide in
                try await Task.detached(priority: .userInitiated) {
                    try normalize(input, maxSide: maxSide)
                }.value
            },
            postDigest: { normalized in postDigest(normalized) },
            detectBarcodes: { normalized in
                try await Task.detached(priority: .userInitiated) {
                    try detectBarcodes(normalized.cgImage)
                }.value
            },
            recognizeTextFast: { normalized in
                try await Task.detached(priority: .userInitiated) {
                    try recognizeText(normalized.cgImage, level: .fast, languageCorrection: false)
                }.value
            },
            recognizeTextAccurate: { normalized in
                try await Task.detached(priority: .userInitiated) {
                    try recognizeText(normalized.cgImage, level: .accurate, languageCorrection: true)
                }.value
            },
            classifyImage: { normalized in
                try await Task.detached(priority: .userInitiated) {
                    try classifyImage(normalized.cgImage)
                }.value
            },
            modelWords: { normalized, maxSide in
                let resized = downscale(normalized.cgImage, maxSide: maxSide)
                return await modelWords(resized, maxSide)
            }
        )
    }
}
#endif
