#if canImport(CoreGraphics) && canImport(CoreImage) && canImport(CoreText) && canImport(ImageIO)
import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO

enum FixtureCase: String, CaseIterable {
    case coke
    case cokeOCR = "coke_ocr"
    case zeroSugar = "zero_sugar"
    case blurred
    case glare
    case rotation
    case noMatch = "no_match"
    case nonDrink = "non_drink"
    case duplicate

    var description: String {
        switch self {
        case .coke: "Coca-Cola 12 fl oz can + EAN-13 0049000008739"
        case .cokeOCR: "Coca-Cola 12 fl oz can front label (OCR only)"
        case .zeroSugar: "Coca-Cola Zero Sugar 7.5 fl oz can (OCR only)"
        case .blurred: "Gaussian-blurred Red Bull 8.4 fl oz can"
        case .glare: "Celsius 12 fl oz can with diagonal glare band"
        case .rotation: "Celsius 12 fl oz can rotated 90 deg CW (3200x2400)"
        case .noMatch: "Unknown Solaris Botanical 12 fl oz can"
        case .nonDrink: "Quarterly Budget Report desk sheet (non-drink)"
        case .duplicate: "Exact repeat of Coke fixture (warm dedup cache)"
        }
    }
}

struct GeneratedFixture {
    let fixture: FixtureCase
    let jpegData: Data
    let width: Int
    let height: Int
}

enum SyntheticFixtures {
    static let cokeGTIN = "0049000008739"

    static func generateAll() -> [GeneratedFixture] {
        var map: [FixtureCase: GeneratedFixture] = [:]
        for item in FixtureCase.allCases where item != .duplicate {
            map[item] = generate(item)
        }
        let coke = map[.coke]!
        map[.duplicate] = GeneratedFixture(
            fixture: .duplicate,
            jpegData: coke.jpegData,
            width: coke.width,
            height: coke.height
        )
        return FixtureCase.allCases.compactMap { map[$0] }
    }

    static func generate(_ fixture: FixtureCase) -> GeneratedFixture {
        switch fixture {
        case .coke, .duplicate:
            let img = drawCanScene(
                canColor: (0.80, 0.08, 0.11),
                stripeColor: (0.97, 0.96, 0.94),
                title: "Coca-Cola",
                titleColor: (1, 1, 1),
                subtitle: "ORIGINAL TASTE",
                subtitleColor: (0.98, 0.96, 0.92),
                sizeText: "12 FL OZ (355 mL)",
                barcode: cokeGTIN,
                glare: false
            )
            return encodeJPEG(img, fixture: fixture)

        case .cokeOCR:
            let img = drawCanScene(
                canColor: (0.80, 0.08, 0.11),
                stripeColor: (0.97, 0.96, 0.94),
                title: "Coca-Cola",
                titleColor: (1, 1, 1),
                subtitle: "ORIGINAL TASTE",
                subtitleColor: (0.98, 0.96, 0.92),
                sizeText: "12 FL OZ (355 mL)",
                barcode: nil,
                glare: false
            )
            return encodeJPEG(img, fixture: fixture)

        case .zeroSugar:
            let img = drawCanScene(
                canColor: (0.10, 0.10, 0.11),
                stripeColor: (0.84, 0.10, 0.14),
                title: "Coca-Cola",
                titleColor: (0.96, 0.16, 0.20),
                subtitle: "ZERO SUGAR",
                subtitleColor: (0.98, 0.98, 0.98),
                sizeText: "7.5 FL OZ (225 mL)",
                barcode: nil,
                glare: false
            )
            return encodeJPEG(img, fixture: fixture)

        case .blurred:
            let sharp = drawCanScene(
                canColor: (0.12, 0.24, 0.56),
                stripeColor: (0.86, 0.88, 0.92),
                title: "Red Bull",
                titleColor: (0.92, 0.16, 0.22),
                subtitle: "ENERGY DRINK",
                subtitleColor: (0.96, 0.96, 0.98),
                sizeText: "8.4 FL OZ (250 mL)",
                barcode: nil,
                glare: false
            )
            let blurred = applyGaussianBlur(sharp, radius: 30.0)
            return encodeJPEG(blurred, fixture: fixture)

        case .glare:
            let img = drawCanScene(
                canColor: (0.96, 0.96, 0.95),
                stripeColor: (0.12, 0.62, 0.54),
                title: "CELSIUS",
                titleColor: (0.08, 0.10, 0.14),
                subtitle: "SPARKLING",
                subtitleColor: (0.14, 0.36, 0.32),
                sizeText: "12 FL OZ (355 mL)",
                barcode: nil,
                glare: true
            )
            return encodeJPEG(img, fixture: fixture)

        case .rotation:
            let upright = drawCanScene(
                canColor: (0.96, 0.96, 0.95),
                stripeColor: (0.12, 0.62, 0.54),
                title: "CELSIUS",
                titleColor: (0.08, 0.10, 0.14),
                subtitle: "ENERGY DRINK",
                subtitleColor: (0.14, 0.36, 0.32),
                sizeText: "12 FL OZ (355 mL)",
                barcode: nil,
                glare: false
            )
            let rotated = rotate90Clockwise(upright)
            return encodeJPEG(rotated, fixture: fixture)

        case .noMatch:
            let img = drawCanScene(
                canColor: (0.18, 0.42, 0.38),
                stripeColor: (0.92, 0.88, 0.78),
                title: "SOLARIS BOTANICAL",
                titleColor: (0.98, 0.96, 0.90),
                subtitle: "SPARKLING TONIC",
                subtitleColor: (0.90, 0.94, 0.90),
                sizeText: "12 FL OZ (355 mL)",
                barcode: nil,
                glare: false
            )
            return encodeJPEG(img, fixture: fixture)

        case .nonDrink:
            let img = drawDocumentScene()
            return encodeJPEG(img, fixture: fixture)
        }
    }

    // MARK: - Scene Renderers

    private static func makeContext(width: Int, height: Int) -> CGContext {
        let cs = CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: info)!
    }

    private static func drawCanScene(
        canColor: (CGFloat, CGFloat, CGFloat),
        stripeColor: (CGFloat, CGFloat, CGFloat),
        title: String,
        titleColor: (CGFloat, CGFloat, CGFloat),
        subtitle: String,
        subtitleColor: (CGFloat, CGFloat, CGFloat),
        sizeText: String,
        barcode: String?,
        glare: Bool
    ) -> CGImage {
        let w = 2400, h = 3200
        let ctx = makeContext(width: w, height: h)

        // Neutral tabletop background.
        ctx.setFillColor(red: 0.92, green: 0.90, blue: 0.86, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(red: 0.84, green: 0.80, blue: 0.75, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: 480))

        // Metallic can body.
        let canRect = CGRect(x: 420, y: 340, width: 1560, height: 2520)
        let bodyPath = CGPath(roundedRect: canRect, cornerWidth: 110, cornerHeight: 110, transform: nil)
        ctx.saveGState()
        ctx.addPath(bodyPath)
        ctx.clip()
        ctx.setFillColor(red: canColor.0, green: canColor.1, blue: canColor.2, alpha: 1)
        ctx.fill(canRect)

        // Silver rim top & bottom.
        ctx.setFillColor(red: 0.80, green: 0.82, blue: 0.84, alpha: 1)
        ctx.fill(CGRect(x: canRect.minX, y: canRect.maxY - 120, width: canRect.width, height: 120))
        ctx.fill(CGRect(x: canRect.minX, y: canRect.minY, width: canRect.width, height: 90))

        // Accent band.
        ctx.setFillColor(red: stripeColor.0, green: stripeColor.1, blue: stripeColor.2, alpha: 0.92)
        ctx.fill(CGRect(x: canRect.minX, y: 1750, width: canRect.width, height: 110))

        // Label typography.
        drawCenteredText(ctx, text: title, fontSize: 175, bold: true, color: titleColor, centerX: 1200, baselineY: 2120)
        drawCenteredText(ctx, text: subtitle, fontSize: 105, bold: true, color: subtitleColor, centerX: 1200, baselineY: 1480)
        drawCenteredText(ctx, text: sizeText, fontSize: 78, bold: false, color: subtitleColor, centerX: 1200, baselineY: 1260)

        if let barcode {
            let box = CGRect(x: 680, y: 620, width: 1040, height: 460)
            drawEAN13(ctx, digits: barcode, in: box)
        }

        if glare {
            ctx.saveGState()
            ctx.translateBy(x: 1200, y: 1600)
            ctx.rotate(by: .pi / 5)
            let cs = CGColorSpaceCreateDeviceRGB()
            let colors = [
                CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
                CGColor(red: 1, green: 1, blue: 1, alpha: 0.88),
                CGColor(red: 1, green: 1, blue: 1, alpha: 0.88),
                CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
            ] as CFArray
            let locations: [CGFloat] = [0.0, 0.35, 0.65, 1.0]
            if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: locations) {
                ctx.drawLinearGradient(
                    grad,
                    start: CGPoint(x: -480, y: 0),
                    end: CGPoint(x: 480, y: 0),
                    options: []
                )
            }
            ctx.restoreGState()
        }

        ctx.restoreGState()
        return ctx.makeImage()!
    }

    private static func drawDocumentScene() -> CGImage {
        let w = 2400, h = 3200
        let ctx = makeContext(width: w, height: h)
        ctx.setFillColor(red: 0.86, green: 0.84, blue: 0.80, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let page = CGRect(x: 240, y: 240, width: 1920, height: 2720)
        ctx.setFillColor(red: 0.99, green: 0.99, blue: 0.98, alpha: 1)
        ctx.fill(page)

        drawCenteredText(ctx, text: "QUARTERLY BUDGET REPORT", fontSize: 104, bold: true, color: (0.12, 0.14, 0.18), centerX: 1200, baselineY: 2620)
        drawCenteredText(ctx, text: "Q4 OPERATING SUMMARY", fontSize: 64, bold: false, color: (0.30, 0.33, 0.38), centerX: 1200, baselineY: 2480)

        // Spreadsheet grid & bars.
        ctx.setStrokeColor(red: 0.72, green: 0.74, blue: 0.78, alpha: 1)
        ctx.setLineWidth(4)
        for row in 0...7 {
            let y = CGFloat(620 + row * 210)
            ctx.move(to: CGPoint(x: 380, y: y))
            ctx.addLine(to: CGPoint(x: 2020, y: y))
        }
        for col in 0...4 {
            let x = CGFloat(380 + col * 410)
            ctx.move(to: CGPoint(x: x, y: 620))
            ctx.addLine(to: CGPoint(x: x, y: 2090))
        }
        ctx.strokePath()
        return ctx.makeImage()!
    }

    private static func drawCenteredText(
        _ ctx: CGContext,
        text: String,
        fontSize: CGFloat,
        bold: Bool,
        color: (CGFloat, CGFloat, CGFloat),
        centerX: CGFloat,
        baselineY: CGFloat
    ) {
        let fontName = (bold ? "Helvetica-Bold" : "Helvetica") as CFString
        let font = CTFontCreateWithName(fontName, fontSize, nil)
        let cgColor = CGColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: cgColor,
        ]
        let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: centerX - width / 2, y: baselineY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    // MARK: - EAN-13 Barcode Renderer

    private static func drawEAN13(_ ctx: CGContext, digits: String, in rect: CGRect) {
        let nums = digits.compactMap { Int(String($0)) }
        guard nums.count == 13 else { return }

        let lCodes = [
            "0001101", "0011001", "0010011", "0111101", "0100011",
            "0110001", "0101111", "0111011", "0110111", "0001011",
        ]
        let gCodes = [
            "0100111", "0110011", "0011011", "0100001", "0011101",
            "0111001", "0000101", "0010001", "0001001", "0010111",
        ]
        let rCodes = [
            "1110010", "1100110", "1101100", "1000010", "1011100",
            "1001110", "1010000", "1000100", "1001000", "1110100",
        ]
        let parities = [
            "LLLLLL", "LLGLGG", "LLGGLG", "LLGGGL", "LGLLGG",
            "LGGLLG", "LGGGLL", "LGLGLG", "LGLGGL", "LGGLGL",
        ]

        var bits = "101"
        let parity = Array(parities[nums[0]])
        for i in 1...6 {
            bits += (parity[i - 1] == "L") ? lCodes[nums[i]] : gCodes[nums[i]]
        }
        bits += "01010"
        for i in 7...12 {
            bits += rCodes[nums[i]]
        }
        bits += "101"

        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(rect)

        let quiet = rect.width * 0.10
        let barAreaWidth = rect.width - quiet * 2
        let moduleW = barAreaWidth / CGFloat(bits.count)
        let barBottom = rect.minY + rect.height * 0.12
        let barHeight = rect.height * 0.76

        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        for (idx, bit) in bits.enumerated() where bit == "1" {
            let x = rect.minX + quiet + CGFloat(idx) * moduleW
            ctx.fill(CGRect(x: x, y: barBottom, width: moduleW, height: barHeight))
        }
    }

    // MARK: - Image Transforms & Encoding

    private static func applyGaussianBlur(_ image: CGImage, radius: Double) -> CGImage {
        let factor = max(8.0, radius)
        let smallW = max(16, Int((Double(image.width) / factor).rounded()))
        let smallH = max(16, Int((Double(image.height) / factor).rounded()))
        let smallCtx = makeContext(width: smallW, height: smallH)
        smallCtx.interpolationQuality = .high
        smallCtx.draw(image, in: CGRect(x: 0, y: 0, width: smallW, height: smallH))
        guard let smallImg = smallCtx.makeImage() else { return image }

        let bigCtx = makeContext(width: image.width, height: image.height)
        bigCtx.interpolationQuality = .high
        bigCtx.draw(smallImg, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return bigCtx.makeImage() ?? image
    }

    private static func rotate90Clockwise(_ image: CGImage) -> CGImage {
        let dstW = image.height
        let dstH = image.width
        let ctx = makeContext(width: dstW, height: dstH)
        ctx.translateBy(x: CGFloat(dstW), y: 0)
        ctx.rotate(by: .pi / 2)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()!
    }

    private static func encodeJPEG(_ image: CGImage, fixture: FixtureCase) -> GeneratedFixture {
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
        let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.90]
        CGImageDestinationAddImage(dest, image, opts as CFDictionary)
        CGImageDestinationFinalize(dest)
        return GeneratedFixture(
            fixture: fixture,
            jpegData: data as Data,
            width: image.width,
            height: image.height
        )
    }
}
#endif
