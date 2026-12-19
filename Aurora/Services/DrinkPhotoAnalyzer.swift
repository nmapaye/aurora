import AuroraCore
import Foundation
import ImageIO
import UIKit
import Vision
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Reads one drink photo with Apple's on-device frameworks only:
/// - Vision barcode detection (exact UPC/EAN database lookup, early exit),
/// - Vision text recognition (fast pass with high-confidence early exit, accurate fallback),
/// - Vision image classification (drink kind and non-drink early exit),
/// - on iOS 27, Apple's on-device Foundation Model looking at a downscaled
///   image with a bounded timeout (drink and brand words only; `SystemLanguageModel.default`).
/// The model path compiles only with the iOS 27 SDK (Swift 6.4); older
/// toolchains build Vision-only. No network request, no cloud or Private
/// Cloud Compute model, no third-party model. The image stays in memory and is
/// dropped when the sheet closes; the dedup cache stores only SHA-256 digests
/// and text/barcode observations, never pixels or files.
/// Nothing here produces a caffeine amount: that comes from the bundled
/// database after the person confirms.
enum DrinkPhotoAnalyzer {
    static let dedupCache = DrinkPhotoDedupCache(capacity: DrinkPhotoPipelinePolicy.default.dedupCacheCapacity)

    static func clearCache() async {
        await dedupCache.clear()
    }

    static func analyze(_ image: UIImage) async -> DrinkPhotoObservation {
        await analyze(image, db: CaffeineDatabase.bundled)
    }

    static func analyze(_ image: UIImage, db: CaffeineDatabase?) async -> DrinkPhotoObservation {
        if let cgImage = image.cgImage {
            return await run(
                input: .cgImage(cgImage, orientation: cgOrientation(image.imageOrientation)),
                db: db
            )
        }
        guard let cgImage = upright(image) else { return .init() }
        return await run(input: .cgImage(cgImage, orientation: .up), db: db)
    }

    static func analyze(imageData: Data, db: CaffeineDatabase?) async -> DrinkPhotoObservation {
        await run(input: .imageData(imageData), db: db)
    }

    private static func run(input: DrinkPhotoRawInput, db: CaffeineDatabase?) async -> DrinkPhotoObservation {
        guard let db else { return .init() }
        let backends = DrinkPhotoVisionBackend.makeBackends { cgImage, _ in
            await modelWords(cgImage)
        }
        let outcome = await DrinkPhotoPipeline.analyze(
            input,
            db: db,
            policy: .default,
            cache: dedupCache,
            backends: backends
        )
        return outcome.observation
    }

    private static func cgOrientation(_ orientation: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch orientation {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }

    /// Drink and brand words from Apple's on-device model, or nil when the
    /// model isn't ready, the SDK predates image input, or the read fails.
    /// Words are search evidence only; numbers are never asked for or used.
    static func modelWords(_ image: CGImage) async -> (String, String)? {
        #if canImport(FoundationModels) && compiler(>=6.4)
        if #available(iOS 27.0, *) {
            guard case .ready = AppleOnDeviceFeatures.readiness() else { return nil }
            do {
                // No `model:` argument: on iOS 27 that also matches the generic
                // `some LanguageModel` overloads. The default is
                // `SystemLanguageModel.default`, Apple's on-device model.
                let session = LanguageModelSession {
                    """
                    You look at one photo of a drink. Name the drink in the cup, glass, can or bottle by what it looks like \
                    (color, foam, ice, container) and any brand printed on its own label. Ignore stickers, books, screens \
                    and other text that is not on the drink. Leave brand empty if none is printed on the drink. \
                    Never estimate caffeine, sizes or numbers.
                    """
                }
                let response = try await session.respond(generating: PhotoDrinkWords.self,
                                                         options: GenerationOptions(temperature: 0, maximumResponseTokens: 60)) {
                    "What drink is in this photo, and what brand is printed on it?"
                    Attachment(image)
                }
                try Task.checkCancellation()
                let drink = String(response.content.drink.prefix(60)).trimmingCharacters(in: .whitespacesAndNewlines)
                let brand = String(response.content.brand.prefix(40)).trimmingCharacters(in: .whitespacesAndNewlines)
                return drink.isEmpty && brand.isEmpty ? nil : (drink, brand)
            } catch {
                return nil
            }
        }
        #endif
        return nil
    }

    /// Redraws in .up orientation so Vision sees what the
    /// person saw, and caps the size so analysis stays quick.
    static func upright(_ image: UIImage, maxSide: CGFloat = CGFloat(DrinkPhotoPipelinePolicy.default.maxNormalizationSide)) -> CGImage? {
        let scale = min(1, maxSide / max(image.size.width, image.size.height, 1))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.cgImage
    }

    nonisolated static func vision(_ image: CGImage) -> DrinkPhotoObservation {
        (try? DrinkPhotoVisionBackend.visionBaselineMonolithic(image)) ?? DrinkPhotoObservation()
    }
}

#if canImport(FoundationModels) && compiler(>=6.4)
@available(iOS 27.0, *)
@Generable
private struct PhotoDrinkWords {
    @Guide(description: "Drink type in a few lowercase words, such as matcha latte, cold brew coffee, energy drink, green tea, cola")
    var drink: String
    @Guide(description: "Brand name exactly as printed on the drink's own label, or empty string")
    var brand: String
}
#endif
