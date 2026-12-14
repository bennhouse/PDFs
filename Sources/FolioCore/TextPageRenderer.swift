import AppKit
import CoreGraphics
import Foundation
import PDFKit

/// Renders rich `NSAttributedString` content into crisp, selectable multi-page vector `PDFDocument` pages
/// using AppKit's `NSLayoutManager` + `CGPDFContext`.
public enum TextPageRenderer {
    public enum PaperStyle: String, CaseIterable, Identifiable, Sendable {
        case white = "Bianco"
        case warmPaper = "Carta calda"
        case ruled = "A righe"
        case grid = "A quadretti"

        public var id: String { rawValue }

        public var fillColor: NSColor {
            switch self {
            case .white, .ruled, .grid: return .white
            case .warmPaper: return NSColor(calibratedRed: 0.980, green: 0.969, blue: 0.945, alpha: 1.0)
            }
        }
    }

    public enum MarginPreset: String, CaseIterable, Identifiable, Sendable {
        case narrow = "Stretti (12 mm)"
        case normal = "Normali (20 mm)"
        case wide = "Ampi (30 mm)"

        public var id: String { rawValue }

        public var points: CGFloat {
            switch self {
            case .narrow: return PageUnit.millimeters.toPoints(12)
            case .normal: return PageUnit.millimeters.toPoints(20)
            case .wide: return PageUnit.millimeters.toPoints(30)
            }
        }
    }

    public struct PageConfig: Equatable, Sendable {
        public var pageSize: CGSize
        public var marginPoints: CGFloat
        public var paperStyle: PaperStyle
        public var headerText: String
        public var showPageNumbers: Bool

        public init(
            pageSize: CGSize = PagePaperPreset.a4.sizeInPoints,
            marginPoints: CGFloat = MarginPreset.normal.points,
            paperStyle: PaperStyle = .white,
            headerText: String = "",
            showPageNumbers: Bool = false
        ) {
            self.pageSize = pageSize
            self.marginPoints = marginPoints
            self.paperStyle = paperStyle
            self.headerText = headerText
            self.showPageNumbers = showPageNumbers
        }
    }

    /// Computes how many pages the attributed text will span for the given configuration.
    @MainActor
    public static func estimatedPageCount(for attributedText: NSAttributedString, config: PageConfig) -> Int {
        let (storage, _, containers) = layoutText(attributedText, config: config)
        _ = storage
        return max(1, containers.count)
    }

    /// Renders `attributedText` into a multi-page vector PDFDocument (always at least 1 page, even when blank).
    @MainActor
    public static func renderPDFDocument(from attributedText: NSAttributedString, config: PageConfig) -> PDFDocument? {
        guard let data = renderPDFData(from: attributedText, config: config) else { return nil }
        return PDFDocument(data: data)
    }

    /// Renders `attributedText` into raw vector PDF data.
    @MainActor
    public static func renderPDFData(from attributedText: NSAttributedString, config: PageConfig) -> Data? {
        let (storage, layoutManager, containers) = layoutText(attributedText, config: config)
        let pageW = max(144, config.pageSize.width)
        let pageH = max(144, config.pageSize.height)
        let margin = min(config.marginPoints, min(pageW, pageH) * 0.35)
        let headerSpace: CGFloat = config.headerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 20
        let footerSpace: CGFloat = config.showPageNumbers ? 20 : 0

        let outData = NSMutableData()
        guard let consumer = CGDataConsumer(data: outData as CFMutableData) else { return nil }
        let info: [CFString: Any] = [kCGPDFContextCreator: "PDFs"]
        guard let pdfCtx = CGContext(consumer: consumer, mediaBox: nil, info as CFDictionary) else { return nil }

        let totalPages = max(1, containers.count)
        let trimmedHeader = config.headerText.trimmingCharacters(in: .whitespacesAndNewlines)

        for pageIndex in 0..<totalPages {
            var mediaBox = CGRect(x: 0, y: 0, width: pageW, height: pageH)
            pdfCtx.beginPage(mediaBox: &mediaBox)

            // 1. Background fill
            pdfCtx.saveGState()
            pdfCtx.setFillColor(config.paperStyle.fillColor.cgColor)
            pdfCtx.fill(mediaBox)

            // 2. Optional ruled / grid guide lines
            drawPaperPattern(in: pdfCtx, pageRect: mediaBox, margin: margin, style: config.paperStyle)
            pdfCtx.restoreGState()

            // 3. Flipped AppKit coordinate space for crisp NSLayoutManager glyph drawing
            pdfCtx.saveGState()
            pdfCtx.translateBy(x: 0, y: pageH)
            pdfCtx.scaleBy(x: 1, y: -1)

            let nsCtx = NSGraphicsContext(cgContext: pdfCtx, flipped: true)
            let previousCtx = NSGraphicsContext.current
            NSGraphicsContext.current = nsCtx

            // Optional header
            if !trimmedHeader.isEmpty {
                let headerAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 9.5, weight: .medium),
                    .foregroundColor: NSColor(white: 0.42, alpha: 1.0),
                ]
                let headerStr = NSAttributedString(string: trimmedHeader, attributes: headerAttrs)
                headerStr.draw(at: NSPoint(x: margin, y: max(12, margin - 14)))
            }

            // Text glyphs for this page's container
            if pageIndex < containers.count {
                let container = containers[pageIndex]
                let glyphRange = layoutManager.glyphRange(for: container)
                if glyphRange.length > 0 {
                    let origin = NSPoint(x: margin, y: margin + headerSpace)
                    layoutManager.drawBackground(forGlyphRange: glyphRange, at: origin)
                    layoutManager.drawGlyphs(forGlyphRange: glyphRange, at: origin)
                }
            }

            // Optional page number footer
            if config.showPageNumbers {
                let numText = totalPages > 1 ? "\(pageIndex + 1) / \(totalPages)" : "1"
                let para = NSMutableParagraphStyle()
                para.alignment = .center
                let footerAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular),
                    .foregroundColor: NSColor(white: 0.45, alpha: 1.0),
                    .paragraphStyle: para,
                ]
                let footerRect = NSRect(
                    x: margin,
                    y: pageH - margin + max(4, footerSpace - 16),
                    width: pageW - margin * 2,
                    height: 16
                )
                NSAttributedString(string: numText, attributes: footerAttrs).draw(in: footerRect)
            }

            NSGraphicsContext.current = previousCtx
            pdfCtx.restoreGState()
            pdfCtx.endPage()
        }

        pdfCtx.closePDF()
        _ = storage
        return outData as Data
    }

    /// Generates an NSImage thumbnail of the first rendered page for live preview inside the editor.
    @MainActor
    public static func renderFirstPagePreview(from attributedText: NSAttributedString, config: PageConfig, maxSize: CGSize) -> NSImage? {
        guard let doc = renderPDFDocument(from: attributedText, config: config),
              let page = doc.page(at: 0)
        else { return nil }
        return page.thumbnail(of: maxSize, for: .mediaBox)
    }

    @MainActor
    private static func layoutText(_ attributedText: NSAttributedString, config: PageConfig) -> (NSTextStorage, NSLayoutManager, [NSTextContainer]) {
        let pageW = max(144, config.pageSize.width)
        let pageH = max(144, config.pageSize.height)
        let margin = min(config.marginPoints, min(pageW, pageH) * 0.35)
        let headerSpace: CGFloat = config.headerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 20
        let footerSpace: CGFloat = config.showPageNumbers ? 20 : 0

        let contentSize = NSSize(
            width: max(60, pageW - margin * 2),
            height: max(60, pageH - margin * 2 - headerSpace - footerSpace)
        )

        let storage = NSTextStorage(attributedString: attributedText)
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)

        var containers: [NSTextContainer] = []

        func appendContainer() -> NSTextContainer {
            let c = NSTextContainer(size: contentSize)
            c.lineFragmentPadding = 0
            layoutManager.addTextContainer(c)
            containers.append(c)
            return c
        }

        let first = appendContainer()
        layoutManager.ensureLayout(for: first)

        var lastGlyphIndex = NSMaxRange(layoutManager.glyphRange(for: first))
        let totalGlyphs = layoutManager.numberOfGlyphs

        // Paginate into additional containers as long as remaining glyphs exist (cap at 200 pages for safety).
        while lastGlyphIndex < totalGlyphs && containers.count < 200 {
            let next = appendContainer()
            layoutManager.ensureLayout(for: next)
            let range = layoutManager.glyphRange(for: next)
            if range.length == 0 {
                containers.removeLast()
                break
            }
            lastGlyphIndex = NSMaxRange(range)
        }

        return (storage, layoutManager, containers)
    }

    private static func drawPaperPattern(in ctx: CGContext, pageRect: CGRect, margin: CGFloat, style: PaperStyle) {
        switch style {
        case .white, .warmPaper:
            return
        case .ruled:
            ctx.setStrokeColor(CGColor(red: 0.78, green: 0.82, blue: 0.86, alpha: 0.55))
            ctx.setLineWidth(0.5)
            let step: CGFloat = 22
            var y = pageRect.height - margin - step
            while y >= margin {
                ctx.move(to: CGPoint(x: margin, y: y))
                ctx.addLine(to: CGPoint(x: pageRect.width - margin, y: y))
                y -= step
            }
            ctx.strokePath()
        case .grid:
            ctx.setStrokeColor(CGColor(red: 0.80, green: 0.83, blue: 0.87, alpha: 0.45))
            ctx.setLineWidth(0.45)
            let step: CGFloat = 18
            var x = margin
            while x <= pageRect.width - margin {
                ctx.move(to: CGPoint(x: x, y: margin))
                ctx.addLine(to: CGPoint(x: x, y: pageRect.height - margin))
                x += step
            }
            var y = margin
            while y <= pageRect.height - margin {
                ctx.move(to: CGPoint(x: margin, y: y))
                ctx.addLine(to: CGPoint(x: pageRect.width - margin, y: y))
                y += step
            }
            ctx.strokePath()
        }
    }
}
