import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Quartz
import UniformTypeIdentifiers

/// Native macOS PDF compressor offering both vector-preserving Quartz image recompression
/// and aggressive DPI/JPEG rasterization with optional grayscale conversion.
public enum PDFCompressor {
    public enum Preset: String, CaseIterable, Identifiable, Sendable {
        case vectorBalanced = "Vettoriale bilanciata"
        case web = "Schermo e Web"
        case email = "Compatta per email"
        case minimum = "Dimensione minima"
        case custom = "Personalizzata"

        public var id: String { rawValue }

        public var summary: String {
            switch self {
            case .vectorBalanced:
                return "Mantiene testo e vettori nitidi, ricomprime solo le immagini (150 dpi)"
            case .web:
                return "Ottimo equilibrio per lettura a schermo (150 dpi, qualità 72%)"
            case .email:
                return "Riduce sensibilmente il peso per invii rapidi (110 dpi, qualità 55%)"
            case .minimum:
                return "Massima riduzione del peso del file (85 dpi, qualità 38%)"
            case .custom:
                return "Scegli metodo, risoluzione DPI, qualità JPEG e colore"
            }
        }

        public var defaultOptions: Options {
            switch self {
            case .vectorBalanced:
                return Options(mode: .preserveVector, dpi: 150, jpegQuality: 0.68, grayscale: false, stripMetadata: false)
            case .web:
                return Options(mode: .preserveVector, dpi: 150, jpegQuality: 0.72, grayscale: false, stripMetadata: false)
            case .email:
                return Options(mode: .rasterizePages, dpi: 110, jpegQuality: 0.55, grayscale: false, stripMetadata: true)
            case .minimum:
                return Options(mode: .rasterizePages, dpi: 85, jpegQuality: 0.38, grayscale: false, stripMetadata: true)
            case .custom:
                return Options(mode: .preserveVector, dpi: 130, jpegQuality: 0.62, grayscale: false, stripMetadata: false)
            }
        }
    }

    public enum CompressionMode: String, CaseIterable, Identifiable, Sendable {
        case preserveVector = "Mantieni testo vettoriale"
        case rasterizePages = "Rasterizza pagine (massima)"

        public var id: String { rawValue }
    }

    public struct Options: Equatable, Sendable {
        public var mode: CompressionMode
        public var dpi: Double
        public var jpegQuality: Double
        public var grayscale: Bool
        public var stripMetadata: Bool

        public init(
            mode: CompressionMode = .preserveVector,
            dpi: Double = 150,
            jpegQuality: Double = 0.68,
            grayscale: Bool = false,
            stripMetadata: Bool = false
        ) {
            self.mode = mode
            self.dpi = dpi
            self.jpegQuality = jpegQuality
            self.grayscale = grayscale
            self.stripMetadata = stripMetadata
        }
    }

    public struct Result: Sendable {
        public let data: Data
        public let originalBytes: Int
        public let compressedBytes: Int

        public var savedBytes: Int { max(0, originalBytes - compressedBytes) }
        public var savingsPercent: Double {
            guard originalBytes > 0 else { return 0 }
            return Double(originalBytes - compressedBytes) / Double(originalBytes) * 100.0
        }
    }

    public enum CompressionError: LocalizedError {
        case invalidDocument
        case renderFailed

        public var errorDescription: String? {
            switch self {
            case .invalidDocument: return "Impossibile leggere il documento PDF."
            case .renderFailed: return "Errore durante la compressione del PDF."
            }
        }
    }

    /// Compresses raw PDF data according to `options`. Safe to call on a background thread.
    public static func compress(pdfData: Data, options: Options) throws -> Result {
        guard let doc = PDFDocument(data: pdfData), doc.pageCount > 0 else {
            throw CompressionError.invalidDocument
        }

        let outputData: Data
        switch options.mode {
        case .preserveVector:
            outputData = try compressWithQuartzFilter(document: doc, options: options)
        case .rasterizePages:
            outputData = try compressByRasterizing(document: doc, options: options)
        }

        return Result(
            data: outputData,
            originalBytes: pdfData.count,
            compressedBytes: outputData.count
        )
    }

    /// Uses macOS QuartzFilter to downsample & JPEG-compress embedded images while keeping vector text & annotations intact.
    private static func compressWithQuartzFilter(document: PDFDocument, options: Options) throws -> Data {
        let clampedQuality = min(max(options.jpegQuality, 0.1), 0.98)
        let clampedDPI = min(max(Int(options.dpi.rounded()), 50), 300)

        var filterData: [String: Any] = [
            "ImageSettings": [
                "CompressionQuality": clampedQuality,
                "ImageCompression": "ImageJPEG",
                "ImageScaleSettings": [
                    "ImageResolution": clampedDPI,
                    "ImageScaleFactor": 0.0,
                    "ImageScaleInterpolate": 3,
                ],
            ]
        ]

        if options.grayscale {
            filterData["ColorSettings"] = [
                "DocumentColorSettings": [
                    "CustomLHSRenderingIntent": 0,
                    "TargetProfile": "Generic Gray Gamma 2.2 Profile",
                ]
            ]
        }

        let props: [String: Any] = [
            "Domains": [
                "Applications": true,
                "Printing": true,
            ],
            "FilterData": filterData,
            "FilterType": 1,
            "Name": "FolioOptimize",
        ]

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("folio-compress-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        if options.stripMetadata {
            document.documentAttributes = [:]
        }

        var writeOptions: [PDFDocumentWriteOption: Any] = [:]
        if let filter = QuartzFilter(properties: props) {
            writeOptions[PDFDocumentWriteOption(rawValue: "QuartzFilter")] = filter
        }

        guard document.write(to: tempURL, withOptions: writeOptions),
              let data = try? Data(contentsOf: tempURL), !data.isEmpty
        else {
            // Fallback to clean rewrite
            if let fallback = document.dataRepresentation() {
                return fallback
            }
            throw CompressionError.renderFailed
        }
        return data
    }

    /// Re-renders each page as a clean JPEG-backed PDF page at target DPI and quality for maximum file-size reduction.
    private static func compressByRasterizing(document: PDFDocument, options: Options) throws -> Data {
        let scale = CGFloat(min(max(options.dpi, 50), 300) / 72.0)
        let quality = min(max(options.jpegQuality, 0.1), 0.98)

        let outData = NSMutableData()
        guard let consumer = CGDataConsumer(data: outData as CFMutableData) else {
            throw CompressionError.renderFailed
        }

        var info: [CFString: Any] = [:]
        if !options.stripMetadata, let attrs = document.documentAttributes {
            if let t = attrs[PDFDocumentAttribute.titleAttribute] as? String { info[kCGPDFContextTitle] = t }
            if let a = attrs[PDFDocumentAttribute.authorAttribute] as? String { info[kCGPDFContextAuthor] = a }
            if let s = attrs[PDFDocumentAttribute.subjectAttribute] as? String { info[kCGPDFContextSubject] = s }
        }
        info[kCGPDFContextCreator] = "PDFs"

        guard let pdfContext = CGContext(consumer: consumer, mediaBox: nil, info as CFDictionary) else {
            throw CompressionError.renderFailed
        }

        let colorSpace: CGColorSpace = options.grayscale
            ? CGColorSpaceCreateDeviceGray()
            : (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
        let bitmapInfo: UInt32 = options.grayscale
            ? CGImageAlphaInfo.none.rawValue
            : CGImageAlphaInfo.noneSkipLast.rawValue

        for index in 0..<document.pageCount {
            autoreleasepool {
                guard let page = document.page(at: index) else { return }
                let pageBounds = page.bounds(for: .cropBox)
                let rotation = ((page.rotation % 360) + 360) % 360
                let displaySize: CGSize = (rotation == 90 || rotation == 270)
                    ? CGSize(width: pageBounds.height, height: pageBounds.width)
                    : pageBounds.size

                let pixelW = max(1, Int((displaySize.width * scale).rounded()))
                let pixelH = max(1, Int((displaySize.height * scale).rounded()))

                guard let bmpCtx = CGContext(
                    data: nil,
                    width: pixelW,
                    height: pixelH,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                ) else { return }

                bmpCtx.interpolationQuality = .high
                bmpCtx.setFillColor(options.grayscale ? CGColor(gray: 1, alpha: 1) : CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                bmpCtx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))

                bmpCtx.saveGState()
                bmpCtx.scaleBy(x: CGFloat(pixelW) / displaySize.width, y: CGFloat(pixelH) / displaySize.height)
                if rotation == 90 {
                    bmpCtx.translateBy(x: 0, y: displaySize.height)
                    bmpCtx.rotate(by: -.pi / 2)
                } else if rotation == 180 {
                    bmpCtx.translateBy(x: displaySize.width, y: displaySize.height)
                    bmpCtx.rotate(by: .pi)
                } else if rotation == 270 {
                    bmpCtx.translateBy(x: displaySize.width, y: 0)
                    bmpCtx.rotate(by: .pi / 2)
                }
                bmpCtx.translateBy(x: -pageBounds.origin.x, y: -pageBounds.origin.y)
                page.draw(with: .cropBox, to: bmpCtx)
                bmpCtx.restoreGState()

                guard let renderedImage = bmpCtx.makeImage() else { return }

                // Encode as JPEG in memory and decode via CGImageSource so CGPDFContext embeds the compressed JPEG stream directly!
                let jpegData = NSMutableData()
                guard let dest = CGImageDestinationCreateWithData(jpegData as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return }
                let destOpts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
                CGImageDestinationAddImage(dest, renderedImage, destOpts as CFDictionary)
                guard CGImageDestinationFinalize(dest),
                      let provider = CGDataProvider(data: jpegData as CFData),
                      let jpegImage = CGImage(
                        jpegDataProviderSource: provider,
                        decode: nil,
                        shouldInterpolate: true,
                        intent: .defaultIntent
                      )
                else { return }

                var mediaBox = CGRect(origin: .zero, size: displaySize)
                pdfContext.beginPage(mediaBox: &mediaBox)
                pdfContext.draw(jpegImage, in: mediaBox)
                pdfContext.endPage()
            }
        }

        pdfContext.closePDF()
        guard outData.length > 0 else { throw CompressionError.renderFailed }
        return outData as Data
    }
}
