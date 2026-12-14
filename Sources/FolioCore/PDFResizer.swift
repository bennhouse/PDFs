import CoreGraphics
import Foundation
import PDFKit

/// Vector-preserving PDF page resizer supporting standard presets, percentage scaling, custom dimensions,
/// Fit/Fill/Stretch/Canvas modes, margin padding, and proportional annotation remapping.
public enum PDFResizer {
    public enum ScaleMode: String, CaseIterable, Identifiable, Sendable {
        case fit = "Adatta (proporzionale)"
        case fill = "Riempi (ritaglia bordi)"
        case stretch = "Adatta allungando"
        case centerCanvas = "Cambia tela senza scalare"

        public var id: String { rawValue }
    }

    public struct Options: Equatable, Sendable {
        public var preset: PagePaperPreset
        public var customWidthPoints: CGFloat
        public var customHeightPoints: CGFloat
        public var scalePercent: Double
        public var orientation: PageOrientationOption
        public var scaleMode: ScaleMode
        public var marginPoints: CGFloat

        public init(
            preset: PagePaperPreset = .a4,
            customWidthPoints: CGFloat = PagePaperPreset.a4.sizeInPoints.width,
            customHeightPoints: CGFloat = PagePaperPreset.a4.sizeInPoints.height,
            scalePercent: Double = 100,
            orientation: PageOrientationOption = .keepOriginal,
            scaleMode: ScaleMode = .fit,
            marginPoints: CGFloat = 0
        ) {
            self.preset = preset
            self.customWidthPoints = customWidthPoints
            self.customHeightPoints = customHeightPoints
            self.scalePercent = scalePercent
            self.orientation = orientation
            self.scaleMode = scaleMode
            self.marginPoints = marginPoints
        }

        /// Computes the final target page size in points for a source page of `sourceSize`.
        public func targetSize(for sourceSize: CGSize) -> CGSize {
            var base: CGSize
            switch preset {
            case .percentage:
                let f = max(0.1, min(5.0, CGFloat(scalePercent / 100.0)))
                base = CGSize(width: sourceSize.width * f, height: sourceSize.height * f)
            case .custom:
                base = CGSize(width: max(36, customWidthPoints), height: max(36, customHeightPoints))
            default:
                base = preset.sizeInPoints
            }

            if preset != .percentage && preset != .custom {
                let shortSide = min(base.width, base.height)
                let longSide = max(base.width, base.height)
                switch orientation {
                case .keepOriginal:
                    let srcLandscape = sourceSize.width > sourceSize.height
                    base = srcLandscape
                        ? CGSize(width: longSide, height: shortSide)
                        : CGSize(width: shortSide, height: longSide)
                case .portrait:
                    base = CGSize(width: shortSide, height: longSide)
                case .landscape:
                    base = CGSize(width: longSide, height: shortSide)
                }
            } else {
                switch orientation {
                case .keepOriginal:
                    break
                case .portrait:
                    if base.width > base.height { base = CGSize(width: base.height, height: base.width) }
                case .landscape:
                    if base.height > base.width { base = CGSize(width: base.height, height: base.width) }
                }
            }
            return base
        }
    }

    public enum ResizeError: LocalizedError {
        case invalidDocument
        case renderFailed

        public var errorDescription: String? {
            switch self {
            case .invalidDocument: return "Documento PDF non valido."
            case .renderFailed: return "Errore durante il ridimensionamento delle pagine."
            }
        }
    }

    /// Resizes the pages at `pageIndices` (0-based), leaving other pages untouched, and returns a new PDF data buffer.
    public static func resize(
        pdfData: Data,
        pageIndices: Set<Int>,
        options: Options
    ) throws -> Data {
        guard let sourceDoc = PDFDocument(data: pdfData),
              let cgProvider = CGDataProvider(data: pdfData as CFData),
              let cgDoc = CGPDFDocument(cgProvider),
              sourceDoc.pageCount > 0
        else {
            throw ResizeError.invalidDocument
        }

        let outData = NSMutableData()
        guard let consumer = CGDataConsumer(data: outData as CFMutableData) else {
            throw ResizeError.renderFailed
        }

        var info: [CFString: Any] = [kCGPDFContextCreator: "PDFs"]
        if let attrs = sourceDoc.documentAttributes {
            if let t = attrs[PDFDocumentAttribute.titleAttribute] as? String { info[kCGPDFContextTitle] = t }
            if let a = attrs[PDFDocumentAttribute.authorAttribute] as? String { info[kCGPDFContextAuthor] = a }
            if let s = attrs[PDFDocumentAttribute.subjectAttribute] as? String { info[kCGPDFContextSubject] = s }
        }

        guard let pdfContext = CGContext(consumer: consumer, mediaBox: nil, info as CFDictionary) else {
            throw ResizeError.renderFailed
        }

        for index in 0..<sourceDoc.pageCount {
            guard let cgPage = cgDoc.page(at: index + 1),
                  let pdfPage = sourceDoc.page(at: index)
            else { continue }

            let srcBox = pdfPage.bounds(for: .cropBox)
            let rotation = ((pdfPage.rotation % 360) + 360) % 360
            let visualSourceSize = (rotation == 90 || rotation == 270)
                ? CGSize(width: srcBox.height, height: srcBox.width)
                : srcBox.size

            if !pageIndices.contains(index) {
                var mediaBox = CGRect(origin: .zero, size: visualSourceSize)
                pdfContext.beginPage(mediaBox: &mediaBox)
                let t = cgPage.getDrawingTransform(.cropBox, rect: mediaBox, rotate: 0, preserveAspectRatio: true)
                pdfContext.saveGState()
                pdfContext.concatenate(t)
                pdfContext.drawPDFPage(cgPage)
                pdfContext.restoreGState()
                pdfContext.endPage()
                continue
            }

            let targetSize = options.targetSize(for: visualSourceSize)
            var mediaBox = CGRect(origin: .zero, size: targetSize)
            pdfContext.beginPage(mediaBox: &mediaBox)

            // White page ground so padding margins stay clean.
            pdfContext.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            pdfContext.fill(mediaBox)

            let inset = min(options.marginPoints, min(targetSize.width, targetSize.height) * 0.4)
            let contentRect = mediaBox.insetBy(dx: inset, dy: inset)

            let drawRect = computeDrawRect(
                sourceSize: visualSourceSize,
                into: contentRect,
                mode: options.scaleMode
            )

            pdfContext.saveGState()
            pdfContext.clip(to: contentRect)

            // Draw the CGPDFPage with exact vector fidelity into drawRect.
            let scaleX = drawRect.width / max(visualSourceSize.width, 1)
            let scaleY = drawRect.height / max(visualSourceSize.height, 1)

            pdfContext.translateBy(x: drawRect.minX, y: drawRect.minY)
            pdfContext.scaleBy(x: scaleX, y: scaleY)

            // Account for source page rotation and cropBox origin
            if rotation == 90 {
                pdfContext.translateBy(x: 0, y: visualSourceSize.height)
                pdfContext.rotate(by: -.pi / 2)
            } else if rotation == 180 {
                pdfContext.translateBy(x: visualSourceSize.width, y: visualSourceSize.height)
                pdfContext.rotate(by: .pi)
            } else if rotation == 270 {
                pdfContext.translateBy(x: visualSourceSize.width, y: 0)
                pdfContext.rotate(by: .pi / 2)
            }
            pdfContext.translateBy(x: -srcBox.origin.x, y: -srcBox.origin.y)
            pdfContext.drawPDFPage(cgPage)
            pdfContext.restoreGState()

            pdfContext.endPage()
        }

        pdfContext.closePDF()
        guard outData.length > 0 else { throw ResizeError.renderFailed }

        // Re-attach editable annotations transformed onto the new page coordinates.
        guard let resultDoc = PDFDocument(data: outData as Data) else {
            return outData as Data
        }

        for index in 0..<min(sourceDoc.pageCount, resultDoc.pageCount) {
            guard let srcPage = sourceDoc.page(at: index),
                  let dstPage = resultDoc.page(at: index),
                  !srcPage.annotations.isEmpty
            else { continue }

            let srcBox = srcPage.bounds(for: .cropBox)
            let dstBox = dstPage.bounds(for: .mediaBox)
            let isResized = pageIndices.contains(index)

            let targetContentRect: CGRect
            if isResized {
                let inset = min(options.marginPoints, min(dstBox.width, dstBox.height) * 0.4)
                let contentRect = dstBox.insetBy(dx: inset, dy: inset)
                targetContentRect = computeDrawRect(sourceSize: srcBox.size, into: contentRect, mode: options.scaleMode)
            } else {
                targetContentRect = dstBox
            }

            let sx = targetContentRect.width / max(srcBox.width, 1)
            let sy = targetContentRect.height / max(srcBox.height, 1)

            for ann in srcPage.annotations {
                guard let copy = ann.copy() as? PDFAnnotation else { continue }
                let b = ann.bounds
                let mapped = CGRect(
                    x: targetContentRect.minX + (b.minX - srcBox.minX) * sx,
                    y: targetContentRect.minY + (b.minY - srcBox.minY) * sy,
                    width: b.width * sx,
                    height: b.height * sy
                )
                copy.bounds = mapped
                if let quads = ann.quadrilateralPoints, !quads.isEmpty {
                    copy.quadrilateralPoints = quads.map { val in
                        let pt = val.pointValue
                        let local = CGPoint(x: pt.x * sx, y: pt.y * sy)
                        return NSValue(point: local)
                    }
                }
                dstPage.addAnnotation(copy)
            }
        }

        return resultDoc.dataRepresentation() ?? (outData as Data)
    }

    public static func computeDrawRect(sourceSize: CGSize, into targetRect: CGRect, mode: ScaleMode) -> CGRect {
        let sw = max(sourceSize.width, 1)
        let sh = max(sourceSize.height, 1)
        switch mode {
        case .fit:
            let scale = min(targetRect.width / sw, targetRect.height / sh)
            let w = sw * scale
            let h = sh * scale
            return CGRect(
                x: targetRect.midX - w / 2,
                y: targetRect.midY - h / 2,
                width: w,
                height: h
            )
        case .fill:
            let scale = max(targetRect.width / sw, targetRect.height / sh)
            let w = sw * scale
            let h = sh * scale
            return CGRect(
                x: targetRect.midX - w / 2,
                y: targetRect.midY - h / 2,
                width: w,
                height: h
            )
        case .stretch:
            return targetRect
        case .centerCanvas:
            return CGRect(
                x: targetRect.midX - sw / 2,
                y: targetRect.midY - sh / 2,
                width: sw,
                height: sh
            )
        }
    }
}
