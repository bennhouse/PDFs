import AppKit
import CoreGraphics
import CoreText
import Foundation
import PDFKit

/// An editable text block detected on a PDF page with its exact box, font, point size, line leading,
/// alignment, and longest reference line (used for on-demand optical font/weight calibration).
public struct PDFTextBlock: Identifiable {
    public let id: String
    public let bounds: CGRect
    public let text: String
    public let font: CTFont
    public let displayFontName: String
    public let fontSize: CGFloat
    public let lineHeight: CGFloat
    public let textColor: NSColor
    public let alignment: NSTextAlignment
    public let lineCount: Int

    /// Reference line used for on-demand optical weight/width calibration when the block is clicked.
    public let sampleLineBounds: CGRect
    public let sampleLineText: String
    /// Whether `font` is already an exact local PostScript match or a verified embedded PDF font.
    public let isExactFontMatch: Bool
    /// Internal PDF font resource key (if scanned).
    internal let resourceKey: String?
    internal let selectionFont: NSFont?

    public init(
        id: String,
        bounds: CGRect,
        text: String,
        font: CTFont,
        displayFontName: String,
        fontSize: CGFloat,
        lineHeight: CGFloat,
        textColor: NSColor,
        alignment: NSTextAlignment = .left,
        lineCount: Int = 1,
        sampleLineBounds: CGRect? = nil,
        sampleLineText: String? = nil,
        isExactFontMatch: Bool = false,
        resourceKey: String? = nil,
        selectionFont: NSFont? = nil
    ) {
        self.id = id
        self.bounds = bounds
        self.text = text
        self.font = font
        self.displayFontName = displayFontName
        self.fontSize = fontSize
        self.lineHeight = lineHeight
        self.textColor = textColor
        self.alignment = alignment
        self.lineCount = lineCount
        self.sampleLineBounds = sampleLineBounds ?? bounds
        self.sampleLineText = sampleLineText ?? text
        self.isExactFontMatch = isExactFontMatch
        self.resourceKey = resourceKey
        self.selectionFont = selectionFont
    }
}

/// High-precision PDF text editing engine:
/// 1. Extracts embedded `CGFont` streams (with `/ToUnicode` TrueType `cmap` synthesis) via `PDFFontMatcher`.
/// 2. Scans the page content stream (including Form XObjects) via `CGPDFScanner` weighted by character count.
/// 3. Calibrates fallback/cascade fonts optically against the actual rendered PDF line pixels (stroke weight + width).
/// 4. Rewrites only the edited page in pure vector CoreGraphics (`eoClip` + `CTFrameDraw`) preserving exact font, box, size, leading, and alignment.
public enum PDFTextEditEngine {

    private struct ScannedTextRun {
        let position: CGPoint
        let fontKey: String
        let fontSize: CGFloat
        let fillColor: NSColor
        let charWeight: Int
    }

    private struct ExtractedLine {
        let bounds: CGRect
        let text: String
        let selectionFont: NSFont?
        let selectionColor: NSColor?
    }

    // MARK: - Public Discovery API

    /// Fast discovery pass for all editable text blocks on `page` (safe to call on hover).
    public static func extractTextBlocks(on page: PDFPage) -> [PDFTextBlock] {
        let pageBounds = page.bounds(for: .cropBox)
        guard let fullSelection = page.selection(for: pageBounds) else { return [] }

        let catalog: [String: PDFPageFontEntry]
        let scannedRuns: [ScannedTextRun]
        if let cgPage = page.pageRef {
            catalog = PDFFontMatcher.extractFontCatalog(from: cgPage)
            scannedRuns = scanTextRuns(from: cgPage)
        } else {
            catalog = [:]
            scannedRuns = []
        }

        var lines: [ExtractedLine] = []
        for lineSel in fullSelection.selectionsByLine() {
            guard let raw = lineSel.string else { continue }
            let cleaned = raw
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }

            let rect = lineSel.bounds(for: page)
            guard !rect.isEmpty, rect.width > 1, rect.height > 1 else { continue }

            var selFont: NSFont?
            var selColor: NSColor?
            if let attr = lineSel.attributedString, attr.length > 0 {
                let sampleIdx = min(attr.length - 1, attr.length / 2)
                selFont = (attr.attribute(.font, at: sampleIdx, effectiveRange: nil) as? NSFont)
                    ?? (attr.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
                selColor = (attr.attribute(.foregroundColor, at: sampleIdx, effectiveRange: nil) as? NSColor)
                    ?? (attr.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
            }
            lines.append(ExtractedLine(bounds: rect, text: cleaned, selectionFont: selFont, selectionColor: selColor))
        }

        let groups = groupLinesIntoParagraphs(lines)
        var blocks: [PDFTextBlock] = []
        blocks.reserveCapacity(groups.count)

        for (idx, group) in groups.enumerated() {
            guard let first = group.first else { continue }
            var unionRect = first.bounds
            for l in group.dropFirst() { unionRect = unionRect.union(l.bounds) }

            // Pick the longest representative line in the paragraph for accurate optical width & ink-weight matching.
            let sampleLine = group.max(by: { $0.text.count < $1.text.count }) ?? first
            let joinedText = joinParagraphLines(group.map(\.text))
            let medianLineHeight = computeMedianLineBoxHeight(group)
            let measuredLeading = computeLineLeading(group, fallbackHeight: medianLineHeight)
            let detectedAlignment = detectAlignment(group, blockBounds: unionRect)

            // Match scanned CGPDF runs inside this block (or nearest within 12 pt if baseline sits right on the edge).
            var matchingRuns = scannedRuns.filter { unionRect.insetBy(dx: -5, dy: -5).contains($0.position) }
            if matchingRuns.isEmpty {
                if let nearest = nearestRun(to: unionRect, in: scannedRuns, maxDistance: 12) {
                    matchingRuns = [nearest]
                }
            }

            let dominantFontKey = dominantFontKeyWeighted(in: matchingRuns)
            let scannedSize = weightedMedianFontSize(in: matchingRuns)
            let scannedColor = dominantColorWeighted(in: matchingRuns)

            // Exact PDF point size: prefer CGPDFScanner Tf*Tm when consistent with rendered line height.
            let rawSelectionSize = sampleLine.selectionFont?.pointSize ?? 0
            let visualEstimate = min(max((medianLineHeight * 0.78 * 2).rounded() / 2, 5.5), 72.0)
            let exactFontSize: CGFloat
            if let ss = scannedSize, ss >= 4.5, ss <= 96, ss >= medianLineHeight * 0.45, ss <= medianLineHeight * 1.25 {
                exactFontSize = (ss * 2).rounded() / 2
            } else if rawSelectionSize >= medianLineHeight * 0.55 && rawSelectionSize <= medianLineHeight * 1.15 {
                exactFontSize = (rawSelectionSize * 2).rounded() / 2
            } else {
                exactFontSize = visualEstimate
            }

            let entry = resolveCatalogEntry(
                dominantKey: dominantFontKey,
                selectionFont: sampleLine.selectionFont,
                catalog: catalog
            )
            let resolved = resolveInitialFont(
                entry: entry,
                selectionFont: sampleLine.selectionFont,
                size: exactFontSize,
                sampleText: joinedText
            )

            let inkColor = (scannedColor ?? sampleLine.selectionColor ?? NSColor(calibratedWhite: 0.1, alpha: 1))
                .usingColorSpace(.sRGB) ?? NSColor(calibratedWhite: 0.1, alpha: 1)

            blocks.append(PDFTextBlock(
                id: "pdf-\(idx)-\(Int(unionRect.minX))-\(Int(unionRect.minY))",
                bounds: unionRect,
                text: joinedText,
                font: resolved.font,
                displayFontName: resolved.displayName,
                fontSize: exactFontSize,
                lineHeight: measuredLeading,
                textColor: inkColor,
                alignment: detectedAlignment,
                lineCount: group.count,
                sampleLineBounds: sampleLine.bounds,
                sampleLineText: sampleLine.text,
                isExactFontMatch: resolved.isExact,
                resourceKey: entry?.resourceKey ?? dominantFontKey,
                selectionFont: sampleLine.selectionFont
            ))
        }

        return blocks
    }

    /// On-demand precision typography calibration called right when the user clicks a block to edit it!
    /// - If the block's exact PostScript font is installed locally, keeps it immediately.
    /// - If the block uses an embedded PDF `CGFont`, keeps the LITERAL embedded `CGFont` as primary and attaches an
    ///   optically weight- and width-matched cascade fallback for any newly typed characters outside the subset.
    /// - If the PDF font is non-embeddable (e.g. raw Type1C/PFB), runs pixel-level optical stroke-weight and width
    ///   matching against the actual rendered line on `page` so the family and weight match accurately!
    public static func calibrateTypography(for block: PDFTextBlock, on page: PDFPage) -> PDFTextBlock {
        guard let cgPage = page.pageRef else { return block }
        let catalog = PDFFontMatcher.extractFontCatalog(from: cgPage)
        let entry = resolveCatalogEntry(
            dominantKey: block.resourceKey,
            selectionFont: block.selectionFont,
            catalog: catalog
        )

        // Priority 1: Exact local PostScript match on `entry.cleanName` (already 100% exact & full Unicode!).
        if let clean = entry?.cleanName, !clean.isEmpty, !clean.hasPrefix("."),
           let exactLocal = NSFont(name: clean, size: block.fontSize) {
            return PDFTextBlock(
                id: block.id,
                bounds: block.bounds,
                text: block.text,
                font: exactLocal as CTFont,
                displayFontName: exactLocal.displayName ?? clean,
                fontSize: block.fontSize,
                lineHeight: block.lineHeight,
                textColor: block.textColor,
                alignment: block.alignment,
                lineCount: block.lineCount,
                sampleLineBounds: block.sampleLineBounds,
                sampleLineText: block.sampleLineText,
                isExactFontMatch: true,
                resourceKey: block.resourceKey,
                selectionFont: block.selectionFont
            )
        }

        // Compute the optically matched local font (measuring actual PDF line pixels for exact weight & width!).
        let opticalMatch = PDFFontMatcher.matchOpticalFont(
            on: page,
            sampleLineBounds: block.sampleLineBounds,
            sampleLineText: block.sampleLineText,
            size: block.fontSize,
            entry: entry,
            selectionFont: block.selectionFont
        )

        // Priority 2: Literal embedded PDF CGFont (with ToUnicode-synthesized cmap if needed) + optical cascade fallback!
        if let entry, let cgf = entry.embeddedCGFont, entry.hasUnicodeCmap {
            let embeddedPrimary = CTFontCreateWithGraphicsFont(cgf, block.fontSize, nil, nil)
            let chars = Array(block.sampleLineText.prefix(64).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: chars.count)
            _ = CTFontGetGlyphsForCharacters(embeddedPrimary, chars, &glyphs, chars.count)
            let covered = glyphs.filter { $0 != 0 }.count
            if chars.isEmpty || Double(covered) / Double(chars.count) >= 0.40 {
                let fallbackDesc = CTFontDescriptorCreateWithNameAndSize(opticalMatch.fontName as CFString, block.fontSize)
                let cascadeAttrs: [CFString: Any] = [kCTFontCascadeListAttribute: [fallbackDesc]]
                let cascadeDesc = CTFontDescriptorCreateWithAttributes(cascadeAttrs as CFDictionary)
                let withCascade = CTFontCreateCopyWithAttributes(embeddedPrimary, block.fontSize, nil, cascadeDesc)
                let label = entry.familyName ?? entry.cleanName
                return PDFTextBlock(
                    id: block.id,
                    bounds: block.bounds,
                    text: block.text,
                    font: withCascade,
                    displayFontName: label,
                    fontSize: block.fontSize,
                    lineHeight: block.lineHeight,
                    textColor: block.textColor,
                    alignment: block.alignment,
                    lineCount: block.lineCount,
                    sampleLineBounds: block.sampleLineBounds,
                    sampleLineText: block.sampleLineText,
                    isExactFontMatch: true,
                    resourceKey: block.resourceKey,
                    selectionFont: block.selectionFont
                )
            }
        }

        // Priority 3: Optically weight- and width-matched macOS font!
        let display = opticalMatch.displayName ?? opticalMatch.fontName
        return PDFTextBlock(
            id: block.id,
            bounds: block.bounds,
            text: block.text,
            font: opticalMatch as CTFont,
            displayFontName: display,
            fontSize: block.fontSize,
            lineHeight: block.lineHeight,
            textColor: block.textColor,
            alignment: block.alignment,
            lineCount: block.lineCount,
            sampleLineBounds: block.sampleLineBounds,
            sampleLineText: block.sampleLineText,
            isExactFontMatch: false,
            resourceKey: block.resourceKey,
            selectionFont: block.selectionFont
        )
    }

    public static func block(at pagePoint: CGPoint, in blocks: [PDFTextBlock], hitSlop: CGFloat = 4) -> PDFTextBlock? {
        blocks.first(where: { $0.bounds.insetBy(dx: -hitSlop, dy: -hitSlop).contains(pagePoint) })
    }

    /// Creates a resized/styled copy of `font` while preserving its embedded CGFont and cascade fallback list.
    public static func deriveFont(
        from baseFont: CTFont,
        size: CGFloat,
        toggleBold: Bool = false,
        toggleItalic: Bool = false
    ) -> CTFont {
        var font = CTFontCreateCopyWithAttributes(baseFont, size, nil, nil)
        if toggleBold {
            let traits = CTFontGetSymbolicTraits(font)
            let wantBold = !traits.contains(.traitBold)
            if let updated = CTFontCreateCopyWithSymbolicTraits(font, size, nil, wantBold ? .traitBold : [], .traitBold) {
                font = updated
            } else {
                let ns = font as NSFont
                let fm = NSFontManager.shared
                font = (wantBold ? fm.convert(ns, toHaveTrait: .boldFontMask) : fm.convert(ns, toNotHaveTrait: .boldFontMask)) as CTFont
            }
        }
        if toggleItalic {
            let traits = CTFontGetSymbolicTraits(font)
            let wantItalic = !traits.contains(.traitItalic)
            if let updated = CTFontCreateCopyWithSymbolicTraits(font, size, nil, wantItalic ? .traitItalic : [], .traitItalic) {
                font = updated
            } else {
                let ns = font as NSFont
                let fm = NSFontManager.shared
                font = (wantItalic ? fm.convert(ns, toHaveTrait: .italicFontMask) : fm.convert(ns, toNotHaveTrait: .italicFontMask)) as CTFont
            }
        }
        return font
    }

    // MARK: - Pure Vector Page Rewrite (CGPDFContext + eoClip + CoreText CTFrameDraw)

    /// Rewrites `page` in pure vector CoreGraphics: clips out `originalBounds` using even-odd clipping,
    /// fills with the exact sampled background color, and draws `newText` with CoreText using the EXACT
    /// font, size, line spacing, alignment, and box width.
    public static func rewritePageWithTextEdit(
        page: PDFPage,
        originalBounds: CGRect,
        newText: String,
        font: CTFont,
        lineHeight: CGFloat,
        textColor: NSColor,
        backgroundColor: NSColor,
        alignment: NSTextAlignment
    ) -> (page: PDFPage, data: Data)? {
        guard let cgPage = page.pageRef else { return nil }

        let mediaBox = page.bounds(for: .mediaBox)
        let cropBox = page.bounds(for: .cropBox)
        let rotation = page.rotation

        let outData = NSMutableData()
        guard let consumer = CGDataConsumer(data: outData as CFMutableData) else { return nil }
        let info: [CFString: Any] = [kCGPDFContextCreator: "PDFs"]
        guard let ctx = CGContext(consumer: consumer, mediaBox: nil, info as CFDictionary) else { return nil }

        var mutableMediaBox = mediaBox
        ctx.beginPage(mediaBox: &mutableMediaBox)

        let maskRect = originalBounds.insetBy(dx: -1.4, dy: -1.4).intersection(mediaBox)

        // 1. Draw entire original vector page EXCEPT inside maskRect (even-odd clip cleanly removes original glyphs).
        ctx.saveGState()
        let clipPath = CGMutablePath()
        clipPath.addRect(mediaBox)
        if !maskRect.isEmpty { clipPath.addRect(maskRect) }
        ctx.addPath(clipPath)
        ctx.clip(using: .evenOdd)
        ctx.drawPDFPage(cgPage)
        ctx.restoreGState()

        // 2. Fill the clipped opening with the exact sampled paper background color.
        if !maskRect.isEmpty {
            ctx.saveGState()
            ctx.setFillColor(backgroundColor.cgColor)
            ctx.fill(maskRect)
            ctx.restoreGState()
        }

        // 3. Draw replacement text in pure vector CoreText inside the exact same box!
        let trimmedForEmpty = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedForEmpty.isEmpty {
            let para = NSMutableParagraphStyle()
            para.alignment = alignment
            if lineHeight > 0 {
                para.minimumLineHeight = lineHeight
                para.maximumLineHeight = lineHeight
            }
            para.lineBreakMode = .byWordWrapping

            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: textColor,
                .paragraphStyle: para,
            ]
            let attrString = NSAttributedString(string: newText, attributes: attrs)
            let framesetter = CTFramesetterCreateWithAttributedString(attrString)

            let targetWidth = max(originalBounds.width + 1.5, 24)
            let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
                framesetter,
                CFRange(location: 0, length: attrString.length),
                nil,
                CGSize(width: targetWidth, height: 4000),
                nil
            )

            let ascent = CTFontGetAscent(font)
            let descent = CTFontGetDescent(font)
            let leadingPad = max(0, (lineHeight - (ascent + descent)) * 0.5)
            let topY = min(cropBox.maxY - 2, originalBounds.maxY + leadingPad + 1.2)
            let neededHeight = max(originalBounds.height + leadingPad + 3.0, ceil(suggested.height) + 4.0)
            let bottomY = max(cropBox.minY + 2, topY - neededHeight)

            if bottomY < maskRect.minY {
                let extraMask = CGRect(
                    x: maskRect.minX,
                    y: bottomY - 1,
                    width: max(maskRect.width, targetWidth + 2),
                    height: maskRect.minY - bottomY + 2
                )
                ctx.saveGState()
                ctx.setFillColor(backgroundColor.cgColor)
                ctx.fill(extraMask)
                ctx.restoreGState()
            }

            let drawRect = CGRect(
                x: originalBounds.minX,
                y: bottomY,
                width: targetWidth,
                height: max(10, topY - bottomY)
            )
            let framePath = CGPath(rect: drawRect, transform: nil)
            let ctFrame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), framePath, nil)

            ctx.saveGState()
            ctx.textMatrix = .identity
            CTFrameDraw(ctFrame, ctx)
            ctx.restoreGState()
        }

        ctx.endPage()
        ctx.closePDF()

        let pdfData = outData as Data
        guard let newDoc = PDFDocument(data: pdfData), let newPage = newDoc.page(at: 0) else {
            return nil
        }

        newPage.setBounds(cropBox, for: .cropBox)
        newPage.rotation = rotation
        for ann in page.annotations {
            if let copy = ann.copy() as? PDFAnnotation {
                newPage.addAnnotation(copy)
            }
        }
        return (newPage, pdfData)
    }

    /// Samples the PDF page's background color around `rect`.
    public static func sampleBackgroundColor(on page: PDFPage, around rect: CGRect) -> NSColor {
        let crop = page.bounds(for: .cropBox)
        let probe = rect.insetBy(dx: -5, dy: -5).intersection(crop)
        guard !probe.isEmpty else { return .white }

        let w = min(max(Int(probe.width.rounded()), 12), 80)
        let h = min(max(Int(probe.height.rounded()), 12), 80)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return .white }

        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: CGFloat(w) / probe.width, y: CGFloat(h) / probe.height)
        ctx.translateBy(x: -probe.minX, y: -probe.minY)
        page.draw(with: .cropBox, to: ctx)

        guard let ptr = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return .white }
        var rs: [Int] = [], gs: [Int] = [], bs: [Int] = []
        func samplePixel(x: Int, y: Int) {
            let cx = min(max(0, x), w - 1)
            let cy = min(max(0, y), h - 1)
            let off = (cy * w + cx) * 4
            rs.append(Int(ptr[off]))
            gs.append(Int(ptr[off + 1]))
            bs.append(Int(ptr[off + 2]))
        }
        for x in stride(from: 0, to: w, by: max(1, w / 10)) {
            samplePixel(x: x, y: 1); samplePixel(x: x, y: h - 2)
        }
        for y in stride(from: 0, to: h, by: max(1, h / 10)) {
            samplePixel(x: 1, y: y); samplePixel(x: w - 2, y: y)
        }
        guard !rs.isEmpty else { return .white }
        rs.sort(); gs.sort(); bs.sort()
        let mid = rs.count / 2
        return NSColor(
            calibratedRed: CGFloat(rs[mid]) / 255.0,
            green: CGFloat(gs[mid]) / 255.0,
            blue: CGFloat(bs[mid]) / 255.0,
            alpha: 1.0
        )
    }

    // MARK: - CGPDFScanner (Weighted by Character Count + Form XObject Recursion)

    private final class ScanState {
        var resourcesStack: [CGPDFDictionaryRef] = []
        var ctmStack: [CGAffineTransform] = [.identity]
        var ctm: CGAffineTransform = .identity
        var textMatrix: CGAffineTransform = .identity
        var lineMatrix: CGAffineTransform = .identity
        var fontKey: String = ""
        var fontSize: CGFloat = 12
        var leading: CGFloat = 0
        var fillColor: NSColor = NSColor(calibratedWhite: 0.1, alpha: 1)
        var runs: [ScannedTextRun] = []
        var depth: Int = 0

        func recordRun(charCount: Int) {
            guard !fontKey.isEmpty, charCount > 0 else { return }
            let combined = textMatrix.concatenating(ctm)
            let scaleY = hypot(combined.c, combined.d)
            let scaleX = hypot(combined.a, combined.b)
            let effectiveSize = abs(fontSize) * max(scaleY, scaleX)
            guard effectiveSize >= 3.5 && effectiveSize <= 144 else { return }
            let pt = CGPoint(x: combined.tx, y: combined.ty)
            runs.append(ScannedTextRun(
                position: pt,
                fontKey: fontKey,
                fontSize: effectiveSize,
                fillColor: fillColor,
                charWeight: charCount
            ))
        }
    }

    private static func scanTextRuns(from cgPage: CGPDFPage) -> [ScannedTextRun] {
        let state = ScanState()
        if let pd = cgPage.dictionary {
            var res: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(pd, "Resources", &res), let res {
                state.resourcesStack.append(res)
            }
        }
        guard let table = makeScannerOperatorTable() else { return [] }
        let stream = CGPDFContentStreamCreateWithPage(cgPage)
        let unmanaged = Unmanaged.passUnretained(state)
        let scanner = CGPDFScannerCreate(stream, table, unmanaged.toOpaque())
        CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
        CGPDFContentStreamRelease(stream)
        return state.runs
    }

    private static func makeScannerOperatorTable() -> CGPDFOperatorTableRef? {
        guard let table = CGPDFOperatorTableCreate() else { return nil }

        func popNumber(_ s: CGPDFScannerRef) -> CGFloat {
            var v: CGPDFReal = 0
            CGPDFScannerPopNumber(s, &v)
            return CGFloat(v)
        }

        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            st.ctmStack.append(st.ctm)
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            if st.ctmStack.count > 1 { st.ctm = st.ctmStack.removeLast() }
        }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            let ty = popNumber(scanner), tx = popNumber(scanner)
            let d = popNumber(scanner), c = popNumber(scanner)
            let b = popNumber(scanner), a = popNumber(scanner)
            st.ctm = CGAffineTransform(a: a, b: b, c: c, d: d, tx: tx, ty: ty).concatenating(st.ctm)
        }
        CGPDFOperatorTableSetCallback(table, "BT") { _, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            st.textMatrix = .identity
            st.lineMatrix = .identity
        }
        CGPDFOperatorTableSetCallback(table, "Tf") { scanner, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            let sz = popNumber(scanner)
            var namePtr: UnsafePointer<CChar>?
            if CGPDFScannerPopName(scanner, &namePtr), let namePtr {
                st.fontKey = String(cString: namePtr)
                st.fontSize = sz
            }
        }
        CGPDFOperatorTableSetCallback(table, "Tm") { scanner, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            let ty = popNumber(scanner), tx = popNumber(scanner)
            let d = popNumber(scanner), c = popNumber(scanner)
            let b = popNumber(scanner), a = popNumber(scanner)
            let m = CGAffineTransform(a: a, b: b, c: c, d: d, tx: tx, ty: ty)
            st.textMatrix = m
            st.lineMatrix = m
        }
        CGPDFOperatorTableSetCallback(table, "Td") { scanner, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            let ty = popNumber(scanner), tx = popNumber(scanner)
            st.lineMatrix = CGAffineTransform(translationX: tx, y: ty).concatenating(st.lineMatrix)
            st.textMatrix = st.lineMatrix
        }
        CGPDFOperatorTableSetCallback(table, "TD") { scanner, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            let ty = popNumber(scanner), tx = popNumber(scanner)
            st.leading = -ty
            st.lineMatrix = CGAffineTransform(translationX: tx, y: ty).concatenating(st.lineMatrix)
            st.textMatrix = st.lineMatrix
        }
        CGPDFOperatorTableSetCallback(table, "TL") { scanner, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            st.leading = popNumber(scanner)
        }
        CGPDFOperatorTableSetCallback(table, "T*") { _, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            st.lineMatrix = CGAffineTransform(translationX: 0, y: -st.leading).concatenating(st.lineMatrix)
            st.textMatrix = st.lineMatrix
        }
        CGPDFOperatorTableSetCallback(table, "g") { scanner, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            let g = popNumber(scanner)
            st.fillColor = NSColor(calibratedWhite: g, alpha: 1)
        }
        CGPDFOperatorTableSetCallback(table, "rg") { scanner, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            let b = popNumber(scanner), g = popNumber(scanner), r = popNumber(scanner)
            st.fillColor = NSColor(calibratedRed: r, green: g, blue: b, alpha: 1)
        }
        CGPDFOperatorTableSetCallback(table, "k") { scanner, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            let k = popNumber(scanner), y = popNumber(scanner), m = popNumber(scanner), c = popNumber(scanner)
            st.fillColor = NSColor(calibratedRed: (1 - c) * (1 - k), green: (1 - m) * (1 - k), blue: (1 - y) * (1 - k), alpha: 1)
        }
        CGPDFOperatorTableSetCallback(table, "Tj") { scanner, info in
            guard let info else { return }
            var str: CGPDFStringRef?
            let ok = CGPDFScannerPopString(scanner, &str)
            let len = (ok && str != nil) ? max(1, CGPDFStringGetLength(str!)) : 1
            Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue().recordRun(charCount: len)
        }
        CGPDFOperatorTableSetCallback(table, "TJ") { scanner, info in
            guard let info else { return }
            var arr: CGPDFArrayRef?
            var total = 0
            if CGPDFScannerPopArray(scanner, &arr), let arr {
                let count = CGPDFArrayGetCount(arr)
                for i in 0..<count {
                    var str: CGPDFStringRef?
                    if CGPDFArrayGetString(arr, i, &str), let str {
                        total += CGPDFStringGetLength(str)
                    }
                }
            }
            Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue().recordRun(charCount: max(1, total))
        }
        CGPDFOperatorTableSetCallback(table, "'") { scanner, info in
            guard let info else { return }
            var str: CGPDFStringRef?
            let ok = CGPDFScannerPopString(scanner, &str)
            let len = (ok && str != nil) ? max(1, CGPDFStringGetLength(str!)) : 1
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            st.lineMatrix = CGAffineTransform(translationX: 0, y: -st.leading).concatenating(st.lineMatrix)
            st.textMatrix = st.lineMatrix
            st.recordRun(charCount: len)
        }
        CGPDFOperatorTableSetCallback(table, "\"") { scanner, info in
            guard let info else { return }
            var str: CGPDFStringRef?
            let ok = CGPDFScannerPopString(scanner, &str)
            _ = popNumber(scanner) // ac
            _ = popNumber(scanner) // aw
            let len = (ok && str != nil) ? max(1, CGPDFStringGetLength(str!)) : 1
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            st.lineMatrix = CGAffineTransform(translationX: 0, y: -st.leading).concatenating(st.lineMatrix)
            st.textMatrix = st.lineMatrix
            st.recordRun(charCount: len)
        }
        // Recurse into Form XObjects (/Do) so PDFs that draw text inside XObjects are scanned accurately.
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            guard let info else { return }
            let st = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            guard st.depth < 3, let curRes = st.resourcesStack.last else { return }
            var namePtr: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &namePtr), let namePtr else { return }
            var xobjs: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(curRes, "XObject", &xobjs), let xobjs else { return }
            var formStream: CGPDFStreamRef?
            guard CGPDFDictionaryGetStream(xobjs, namePtr, &formStream), let formStream,
                  let xDict = CGPDFStreamGetDictionary(formStream) else { return }
            var subtype: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(xDict, "Subtype", &subtype),
                  let subtype, String(cString: subtype) == "Form" else { return }

            let savedCTM = st.ctm
            var matrixArr: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(xDict, "Matrix", &matrixArr), let m = matrixArr, CGPDFArrayGetCount(m) == 6 {
                var vals = [CGPDFReal](repeating: 0, count: 6)
                for i in 0..<6 { CGPDFArrayGetNumber(m, i, &vals[i]) }
                let fm = CGAffineTransform(a: CGFloat(vals[0]), b: CGFloat(vals[1]), c: CGFloat(vals[2]), d: CGFloat(vals[3]), tx: CGFloat(vals[4]), ty: CGFloat(vals[5]))
                st.ctm = fm.concatenating(st.ctm)
            }

            var subRes: CGPDFDictionaryRef?
            let pushedRes = CGPDFDictionaryGetDictionary(xDict, "Resources", &subRes) && subRes != nil
            if let subRes { st.resourcesStack.append(subRes) }
            st.depth += 1

            let parentStream = CGPDFScannerGetContentStream(scanner)
            let childStream = CGPDFContentStreamCreateWithStream(formStream, subRes ?? curRes, parentStream)
            if let subTable = PDFTextEditEngine.makeScannerOperatorTable() {
                let childScanner = CGPDFScannerCreate(childStream, subTable, info)
                CGPDFScannerScan(childScanner)
                CGPDFScannerRelease(childScanner)
            }
            CGPDFContentStreamRelease(childStream)

            st.depth -= 1
            if pushedRes { _ = st.resourcesStack.popLast() }
            st.ctm = savedCTM
        }

        return table
    }

    // MARK: - Initial Fast Font Resolution (Exact Local PostScript -> Embedded CGFont -> Descriptor Hint)

    private static func resolveCatalogEntry(
        dominantKey: String?,
        selectionFont: NSFont?,
        catalog: [String: PDFPageFontEntry]
    ) -> PDFPageFontEntry? {
        if let key = dominantKey, let exact = catalog[key] {
            return exact
        }
        if let sf = selectionFont {
            let target = PDFFontMatcher.stripSubsetPrefix(sf.fontName).lowercased()
            if let hit = catalog.values.first(where: { $0.cleanName.lowercased() == target || $0.rawBaseFont.lowercased() == sf.fontName.lowercased() }) {
                return hit
            }
        }
        return nil
    }

    /// Fast non-optical initial font resolution (NEVER falls into PDFKit's generic `selectionFont` before trying embedded CGFont!).
    private static func resolveInitialFont(
        entry: PDFPageFontEntry?,
        selectionFont: NSFont?,
        size: CGFloat,
        sampleText: String
    ) -> (font: CTFont, displayName: String, isExact: Bool) {
        let clampedSize = min(max(size, 5.0), 96.0)

        // Priority 1: ONLY exact local PostScript match on `entry.cleanName` (preserves exact weight & style!).
        if let clean = entry?.cleanName, !clean.isEmpty, !clean.hasPrefix("."),
           let exactLocal = NSFont(name: clean, size: clampedSize) {
            return (exactLocal as CTFont, exactLocal.displayName ?? clean, true)
        }

        // Priority 2: Literal embedded PDF CGFont (with ToUnicode cmap injection already applied!).
        if let entry, let cgf = entry.embeddedCGFont, entry.hasUnicodeCmap {
            let embedded = CTFontCreateWithGraphicsFont(cgf, clampedSize, nil, nil)
            let label = entry.familyName ?? entry.cleanName
            return (embedded, label, true)
        }

        // Priority 3: Quick placeholder until `calibrateTypography` runs optical matching on click.
        let quick = quickFallback(entry: entry, selectionFont: selectionFont, size: clampedSize)
        return (quick as CTFont, entry?.familyName ?? quick.displayName ?? quick.fontName, false)
    }

    private static func quickFallback(entry: PDFPageFontEntry?, selectionFont: NSFont?, size: CGFloat) -> NSFont {
        let isMono = entry?.isMono ?? false
        let isSerif = entry?.isSerif ?? true
        let isBold = entry?.isBoldHint ?? (selectionFont.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } ?? false)
        let isItalic = entry?.isItalic ?? (selectionFont.map { NSFontManager.shared.traits(of: $0).contains(.italicFontMask) } ?? false)
        var f: NSFont
        if isMono {
            f = NSFont(name: isBold ? "CourierNewPS-BoldMT" : "CourierNewPSMT", size: size) ?? NSFont.monospacedSystemFont(ofSize: size, weight: isBold ? .bold : .regular)
        } else if isSerif {
            f = NSFont(name: isBold ? "TimesNewRomanPS-BoldMT" : "TimesNewRomanPSMT", size: size) ?? NSFont.systemFont(ofSize: size)
        } else {
            f = NSFont(name: isBold ? "HelveticaNeue-Bold" : "HelveticaNeue", size: size) ?? NSFont.systemFont(ofSize: size, weight: isBold ? .bold : .regular)
        }
        if isItalic {
            f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask)
        }
        return f
    }

    // MARK: - Paragraph Grouping, Leading & Alignment Helpers

    private static func groupLinesIntoParagraphs(_ lines: [ExtractedLine]) -> [[ExtractedLine]] {
        guard !lines.isEmpty else { return [] }
        var paragraphs: [[ExtractedLine]] = []
        var current: [ExtractedLine] = [lines[0]]

        for line in lines.dropFirst() {
            guard let prev = current.last else { current = [line]; continue }

            let verticalGap = prev.bounds.minY - line.bounds.maxY
            let maxAllowedGap = max(prev.bounds.height * 0.72, 6.5)
            let verticallyAdjacent = verticalGap >= -4.0 && verticalGap <= maxAllowedGap

            let overlapLeft = max(prev.bounds.minX, line.bounds.minX)
            let overlapRight = min(prev.bounds.maxX, line.bounds.maxX)
            let hasOverlap = (overlapRight - overlapLeft) > 0
            let leftDelta = abs(prev.bounds.minX - line.bounds.minX)
            let alignedLeft = leftDelta <= max(24.0, prev.bounds.height * 2.2)

            let prevH = max(prev.bounds.height, 1.0)
            let heightRatio = abs(prevH - line.bounds.height) / prevH
            let sameScale = heightRatio <= 0.24

            if verticallyAdjacent && hasOverlap && alignedLeft && sameScale {
                current.append(line)
            } else {
                paragraphs.append(current)
                current = [line]
            }
        }
        if !current.isEmpty { paragraphs.append(current) }
        return paragraphs
    }

    private static func computeMedianLineBoxHeight(_ lines: [ExtractedLine]) -> CGFloat {
        let hs = lines.map(\.bounds.height).sorted()
        guard !hs.isEmpty else { return 12 }
        return hs[hs.count / 2]
    }

    private static func computeLineLeading(_ lines: [ExtractedLine], fallbackHeight: CGFloat) -> CGFloat {
        guard lines.count >= 2 else { return (fallbackHeight * 1.12 * 2).rounded() / 2 }
        var diffs: [CGFloat] = []
        for i in 0..<(lines.count - 1) {
            let d = lines[i].bounds.midY - lines[i + 1].bounds.midY
            if d > 4 && d < fallbackHeight * 2.4 { diffs.append(d) }
        }
        guard !diffs.isEmpty else { return (fallbackHeight * 1.15 * 2).rounded() / 2 }
        diffs.sort()
        return (diffs[diffs.count / 2] * 2).rounded() / 2
    }

    private static func detectAlignment(_ lines: [ExtractedLine], blockBounds: CGRect) -> NSTextAlignment {
        guard lines.count >= 2, blockBounds.width > 40 else { return .left }
        let bodyLines = lines.dropLast()
        let fullWidthCount = bodyLines.filter {
            abs($0.bounds.minX - blockBounds.minX) <= 14 && abs($0.bounds.maxX - blockBounds.maxX) <= 6
        }.count
        if bodyLines.count >= 2 && Double(fullWidthCount) / Double(bodyLines.count) >= 0.70 {
            return .justified
        }
        let centeredCount = lines.filter { abs($0.bounds.midX - blockBounds.midX) <= 4 }.count
        if centeredCount == lines.count { return .center }
        let rightCount = lines.filter { abs($0.bounds.maxX - blockBounds.maxX) <= 4 && abs($0.bounds.minX - blockBounds.minX) > 8 }.count
        if rightCount >= max(2, lines.count - 1) { return .right }
        return .left
    }

    private static func nearestRun(to rect: CGRect, in runs: [ScannedTextRun], maxDistance: CGFloat) -> ScannedTextRun? {
        var best: ScannedTextRun?
        var bestDist = maxDistance
        for r in runs {
            let dx = max(rect.minX - r.position.x, 0, r.position.x - rect.maxX)
            let dy = max(rect.minY - r.position.y, 0, r.position.y - rect.maxY)
            let d = hypot(dx, dy)
            if d < bestDist {
                bestDist = d
                best = r
            }
        }
        return best
    }

    private static func dominantFontKeyWeighted(in runs: [ScannedTextRun]) -> String? {
        guard !runs.isEmpty else { return nil }
        var weights: [String: Int] = [:]
        for r in runs { weights[r.fontKey, default: 0] += r.charWeight }
        return weights.max(by: { $0.value < $1.value })?.key
    }

    private static func weightedMedianFontSize(in runs: [ScannedTextRun]) -> CGFloat? {
        guard !runs.isEmpty else { return nil }
        let sorted = runs.sorted { $0.fontSize < $1.fontSize }
        let total = sorted.reduce(0) { $0 + $1.charWeight }
        var acc = 0
        for r in sorted {
            acc += r.charWeight
            if acc * 2 >= total { return r.fontSize }
        }
        return sorted.last?.fontSize
    }

    private static func dominantColorWeighted(in runs: [ScannedTextRun]) -> NSColor? {
        guard !runs.isEmpty else { return nil }
        return runs.max(by: { $0.charWeight < $1.charWeight })?.fillColor
    }

    private static func joinParagraphLines(_ lines: [String]) -> String {
        var result = ""
        for (i, line) in lines.enumerated() {
            if i == 0 {
                result = line
            } else if result.hasSuffix("-") && !result.hasSuffix(" -") {
                result.removeLast()
                result += line
            } else {
                result += " " + line
            }
        }
        return result
    }
}
