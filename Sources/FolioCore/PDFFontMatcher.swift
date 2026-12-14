import AppKit
import CoreGraphics
import CoreText
import Foundation
import PDFKit

/// Parsed font entry extracted from a PDF page's `/Resources /Font` (including Type0/CIDFont descendants and Form XObjects).
struct PDFPageFontEntry {
    let resourceKey: String
    let rawBaseFont: String
    let cleanName: String
    let familyName: String?
    let isSerif: Bool?
    let isMono: Bool
    let isBoldHint: Bool?
    let isItalic: Bool
    let fontWeight: CGFloat?
    let embeddedCGFont: CGFont?
    let hasUnicodeCmap: Bool
}

/// Extracts embedded PDF fonts (including synthesizing a Unicode BMP `cmap` Format 4 table from `/ToUnicode`
/// for `Identity-H` / subset TrueType fonts) and optically matches font family + stroke weight against the
/// actual rendered pixels of the PDF page when a font is non-embeddable or needs cascade fallback.
enum PDFFontMatcher {

    // MARK: - Extract Font Catalog from CGPDFPage (including Form XObjects)

    private final class FontCollector {
        var entries: [String: PDFPageFontEntry] = [:]
    }

    static func extractFontCatalog(from cgPage: CGPDFPage) -> [String: PDFPageFontEntry] {
        let collector = FontCollector()
        guard let pageDict = cgPage.dictionary else { return [:] }
        var resDict: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(pageDict, "Resources", &resDict), let res = resDict {
            collectFonts(fromResources: res, into: collector, depth: 0)
        }
        return collector.entries
    }

    private static func collectFonts(
        fromResources res: CGPDFDictionaryRef,
        into collector: FontCollector,
        depth: Int
    ) {
        guard depth < 4 else { return }

        var fontDict: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(res, "Font", &fontDict), let fonts = fontDict {
            CGPDFDictionaryApplyBlock(fonts, { keyPtr, obj, _ in
                let resKey = String(cString: keyPtr)
                guard collector.entries[resKey] == nil else { return true }
                var fd: CGPDFDictionaryRef?
                guard CGPDFObjectGetValue(obj, .dictionary, &fd), let fd else { return true }
                if let entry = parseFontDictionary(resourceKey: resKey, dict: fd) {
                    collector.entries[resKey] = entry
                }
                return true
            }, nil)
        }

        // Also recurse into Form XObjects (/Resources /XObject) where many PDF generators declare text fonts.
        var xobjDict: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(res, "XObject", &xobjDict), let xobjs = xobjDict {
            CGPDFDictionaryApplyBlock(xobjs, { _, obj, _ in
                var stream: CGPDFStreamRef?
                guard CGPDFObjectGetValue(obj, .stream, &stream), let stream,
                      let xDict = CGPDFStreamGetDictionary(stream)
                else { return true }
                var subtype: UnsafePointer<CChar>?
                guard CGPDFDictionaryGetName(xDict, "Subtype", &subtype),
                      let subtype, String(cString: subtype) == "Form"
                else { return true }
                var subRes: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(xDict, "Resources", &subRes), let subRes {
                    collectFonts(fromResources: subRes, into: collector, depth: depth + 1)
                }
                return true
            }, nil)
        }
    }

    private static func parseFontDictionary(resourceKey: String, dict: CGPDFDictionaryRef) -> PDFPageFontEntry? {
        var baseFontPtr: UnsafePointer<CChar>?
        CGPDFDictionaryGetName(dict, "BaseFont", &baseFontPtr)
        var rawBaseFont = baseFontPtr.map { String(cString: $0) } ?? resourceKey

        // Parse optional /ToUnicode CMap stream (maps character codes / CIDs -> Unicode scalars).
        var toUnicodeStream: CGPDFStreamRef?
        var unicodeToCode: [UInt16: UInt16] = [:]
        if CGPDFDictionaryGetStream(dict, "ToUnicode", &toUnicodeStream), let tu = toUnicodeStream {
            var fmt: CGPDFDataFormat = .raw
            if let data = CGPDFStreamCopyData(tu, &fmt) as Data?,
               let cmapStr = String(data: data, encoding: .isoLatin1) {
                unicodeToCode = parseToUnicodeCMap(cmapStr)
            }
        }

        // Look up FontDescriptor directly OR inside DescendantFonts[0] (Type0 / CIDFonts).
        var descriptor: CGPDFDictionaryRef?
        var cidToGID: [UInt16]?
        if !CGPDFDictionaryGetDictionary(dict, "FontDescriptor", &descriptor) {
            var descendants: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(dict, "DescendantFonts", &descendants),
               let arr = descendants, CGPDFArrayGetCount(arr) > 0 {
                var firstDesc: CGPDFDictionaryRef?
                if CGPDFArrayGetDictionary(arr, 0, &firstDesc), let cidDict = firstDesc {
                    CGPDFDictionaryGetDictionary(cidDict, "FontDescriptor", &descriptor)
                    if baseFontPtr == nil {
                        var cidBase: UnsafePointer<CChar>?
                        if CGPDFDictionaryGetName(cidDict, "BaseFont", &cidBase), let cidBase {
                            rawBaseFont = String(cString: cidBase)
                        }
                    }
                    // Optional explicit CIDToGIDMap stream (big-endian UInt16 array).
                    var mapStream: CGPDFStreamRef?
                    if CGPDFDictionaryGetStream(cidDict, "CIDToGIDMap", &mapStream), let ms = mapStream {
                        var fmt: CGPDFDataFormat = .raw
                        if let mapData = CGPDFStreamCopyData(ms, &fmt) as Data?, mapData.count >= 2 {
                            var table: [UInt16] = []
                            table.reserveCapacity(mapData.count / 2)
                            mapData.withUnsafeBytes { raw in
                                let bytes = raw.bindMemory(to: UInt8.self)
                                var i = 0
                                while i + 1 < bytes.count {
                                    table.append((UInt16(bytes[i]) << 8) | UInt16(bytes[i + 1]))
                                    i += 2
                                }
                            }
                            cidToGID = table
                        }
                    }
                }
            }
        }

        let cleanName = stripSubsetPrefix(rawBaseFont)
        var familyName: String?
        var flags: CGPDFInteger = 0
        var hasFlags = false
        var fontWeightNum: CGPDFReal = 0
        var hasFontWeight = false
        var italicAngle: CGPDFReal = 0
        var embeddedCGFont: CGFont?
        var hasUnicodeCmap = false

        if let desc = descriptor {
            var famStr: CGPDFStringRef?
            if CGPDFDictionaryGetString(desc, "FontFamily", &famStr), let famStr,
               let cf = CGPDFStringCopyTextString(famStr) {
                familyName = cf as String
            }
            hasFlags = CGPDFDictionaryGetInteger(desc, "Flags", &flags)
            hasFontWeight = CGPDFDictionaryGetNumber(desc, "FontWeight", &fontWeightNum)
            CGPDFDictionaryGetNumber(desc, "ItalicAngle", &italicAngle)

            // Try loading embedded font bytes (FontFile2 = TrueType, FontFile3 = OpenType/CFF, FontFile = Type1).
            for streamKey in ["FontFile2", "FontFile3", "FontFile"] {
                var stream: CGPDFStreamRef?
                if CGPDFDictionaryGetStream(desc, streamKey, &stream), let stream {
                    var fmt: CGPDFDataFormat = .raw
                    if let rawData = CGPDFStreamCopyData(stream, &fmt) as Data? {
                        let loaded = loadEmbeddedCGFont(
                            data: rawData,
                            unicodeToCode: unicodeToCode,
                            cidToGID: cidToGID
                        )
                        if let cgFont = loaded.font {
                            embeddedCGFont = cgFont
                            hasUnicodeCmap = loaded.hasUnicodeCmap
                            break
                        }
                    }
                }
            }
        }

        let lower = cleanName.lowercased()
        let isMono = (hasFlags && (flags & 1) != 0)
            || lower.contains("courier") || lower.contains("mono")
            || lower.contains("consolas") || lower.contains("menlo")

        var isSerif: Bool? = nil
        if isMono {
            isSerif = false
        } else if hasFlags && (flags & 2) != 0 {
            isSerif = true
        } else if lower.contains("times") || lower.contains("georgia") || lower.contains("serif")
            || lower.contains("minion") || lower.contains("gulliver") || lower.contains("garamond")
            || lower.contains("palatino") || lower.contains("stix") || lower.contains("cambria")
            || lower.contains("baskerville") || lower.contains("caslon") || lower.contains("roman")
            || lower.contains("charter") || lower.contains("cmr") || lower.contains("nimbusrom") {
            isSerif = true
        } else if lower.contains("helvetica") || lower.contains("arial") || lower.contains("sans")
            || lower.contains("calibri") || lower.contains("avenir") || lower.contains("futura")
            || lower.contains("myriad") || lower.contains("frutiger") || lower.contains("gill")
            || lower.contains("verdana") || lower.contains("tahoma") || lower.contains("inter")
            || lower.contains("roboto") || lower.contains("sfpro") || lower.contains("cmss") {
            isSerif = false
        }

        var isBoldHint: Bool? = nil
        if hasFontWeight && fontWeightNum > 0 {
            isBoldHint = fontWeightNum >= 600
        } else if lower.contains("bold") || lower.contains("semibold") || lower.contains("demi")
            || lower.contains("black") || lower.contains("heavy") || lower.hasSuffix(".b")
            || lower.hasSuffix("-b") || lower.hasSuffix("_b") || lower.contains("bx") {
            isBoldHint = true
        } else if lower.contains("regular") || lower.contains("roman") || lower.contains("book")
            || lower.contains("light") || lower.contains("thin") || lower.hasSuffix("-r") {
            isBoldHint = false
        }

        let isItalic = (hasFlags && (flags & 64) != 0)
            || abs(italicAngle) > 1.0
            || lower.contains("italic") || lower.contains("oblique") || lower.contains("slant")
            || lower.hasSuffix(".i") || lower.hasSuffix("-i") || lower.hasSuffix("it")

        return PDFPageFontEntry(
            resourceKey: resourceKey,
            rawBaseFont: rawBaseFont,
            cleanName: cleanName,
            familyName: familyName,
            isSerif: isSerif,
            isMono: isMono,
            isBoldHint: isBoldHint,
            isItalic: isItalic,
            fontWeight: hasFontWeight && fontWeightNum > 0 ? CGFloat(fontWeightNum) : nil,
            embeddedCGFont: embeddedCGFont,
            hasUnicodeCmap: hasUnicodeCmap
        )
    }

    static func stripSubsetPrefix(_ name: String) -> String {
        if name.count > 7 {
            let plusIdx = name.index(name.startIndex, offsetBy: 6)
            if name[plusIdx] == "+" {
                let prefix = name[..<plusIdx]
                if prefix.allSatisfy({ $0 >= "A" && $0 <= "Z" }) {
                    return String(name[name.index(after: plusIdx)...])
                }
            }
        }
        return name
    }

    // MARK: - Embedded Font Loading + TrueType Unicode cmap Format 4 Synthesis

    private static func loadEmbeddedCGFont(
        data: Data,
        unicodeToCode: [UInt16: UInt16],
        cidToGID: [UInt16]?
    ) -> (font: CGFont?, hasUnicodeCmap: Bool) {
        // 1. Try direct CGFont load first.
        var directFont: CGFont?
        if let dp = CGDataProvider(data: data as CFData), let cgf = CGFont(dp) {
            directFont = cgf
        } else if let descs = CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor],
                  let first = descs.first {
            let ct = CTFontCreateWithFontDescriptor(first, 12, nil)
            directFont = CTFontCopyGraphicsFont(ct, nil)
        }

        if let cgf = directFont, testUnicodeCmap(cgf) {
            return (cgf, true)
        }

        // 2. If direct CGFont lacked a Unicode cmap (very common in Identity-H / subset TrueType PDFs),
        //    synthesize a valid Platform-3 Encoding-1 Format-4 Unicode cmap table from PDF /ToUnicode!
        if !unicodeToCode.isEmpty, isTrueTypeSFNT(data) {
            var unicodeToGID: [UInt16: UInt16] = [:]
            let maxGlyphs = directFont?.numberOfGlyphs ?? 65535
            for (unicode, code) in unicodeToCode {
                let gid: UInt16
                if let map = cidToGID, Int(code) < map.count {
                    gid = map[Int(code)]
                } else {
                    gid = code
                }
                if gid > 0 && Int(gid) < maxGlyphs {
                    unicodeToGID[unicode] = gid
                }
            }

            if unicodeToGID.count >= 4,
               let patched = TrueTypeCmapInjector.injectUnicodeCmap(into: data, unicodeToGID: unicodeToGID),
               let dp = CGDataProvider(data: patched as CFData),
               let patchedFont = CGFont(dp),
               testUnicodeCmap(patchedFont) {
                return (patchedFont, true)
            }
        }

        return (directFont, false)
    }

    private static func testUnicodeCmap(_ cgFont: CGFont) -> Bool {
        let probe = CTFontCreateWithGraphicsFont(cgFont, 12, nil, nil)
        let sampleChars: [UniChar] = Array("etaoinshrdlucmfwyp".utf16)
        var glyphs = [CGGlyph](repeating: 0, count: sampleChars.count)
        _ = CTFontGetGlyphsForCharacters(probe, sampleChars, &glyphs, sampleChars.count)
        return glyphs.filter { $0 != 0 }.count >= 5
    }

    private static func isTrueTypeSFNT(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        let b2 = data[data.startIndex + 2]
        let b3 = data[data.startIndex + 3]
        // 0x00010000 or 'true'
        return (b0 == 0x00 && b1 == 0x01 && b2 == 0x00 && b3 == 0x00)
            || (b0 == 0x74 && b1 == 0x72 && b2 == 0x75 && b3 == 0x65)
    }

    /// Parses PDF `/ToUnicode` CMap (`beginbfchar` / `beginbfrange`) into `Unicode BMP -> character code/CID`.
    private static func parseToUnicodeCMap(_ cmap: String) -> [UInt16: UInt16] {
        var result: [UInt16: UInt16] = [:]
        let lines = cmap.components(separatedBy: .newlines)
        enum Section { case none, bfchar, bfrange }
        var section: Section = .none

        func extractHexTokens(_ line: String) -> [UInt32] {
            var tokens: [UInt32] = []
            var i = line.startIndex
            while i < line.endIndex {
                if line[i] == "<" {
                    let start = line.index(after: i)
                    if let end = line[start...].firstIndex(of: ">") {
                        let hex = String(line[start..<end]).trimmingCharacters(in: .whitespaces)
                        if !hex.isEmpty && hex.count <= 8, let val = UInt32(hex, radix: 16) {
                            tokens.append(val)
                        }
                        i = line.index(after: end)
                        continue
                    }
                }
                i = line.index(after: i)
            }
            return tokens
        }

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.contains("beginbfchar") { section = .bfchar; continue }
            if line.contains("endbfchar") { section = .none; continue }
            if line.contains("beginbfrange") { section = .bfrange; continue }
            if line.contains("endbfrange") { section = .none; continue }

            switch section {
            case .bfchar:
                let hexes = extractHexTokens(line)
                var idx = 0
                while idx + 1 < hexes.count {
                    let code = hexes[idx]
                    let uni = hexes[idx + 1]
                    if code <= 0xFFFF && uni > 0 && uni <= 0xFFFF {
                        result[UInt16(uni)] = UInt16(code)
                    }
                    idx += 2
                }
            case .bfrange:
                let hexes = extractHexTokens(line)
                if line.contains("["), hexes.count >= 3 {
                    let startCode = hexes[0]
                    let endCode = hexes[1]
                    var code = startCode
                    for k in 2..<hexes.count where code <= endCode {
                        let uni = hexes[k]
                        if code <= 0xFFFF && uni > 0 && uni <= 0xFFFF {
                            result[UInt16(uni)] = UInt16(code)
                        }
                        code += 1
                    }
                } else if hexes.count >= 3 {
                    let startCode = hexes[0]
                    let endCode = hexes[1]
                    var uni = hexes[2]
                    if endCode >= startCode && (endCode - startCode) <= 4096 {
                        for code in startCode...endCode {
                            if code <= 0xFFFF && uni > 0 && uni <= 0xFFFF {
                                result[UInt16(uni)] = UInt16(code)
                            }
                            uni += 1
                        }
                    }
                }
            case .none:
                break
            }
        }
        return result
    }

    // MARK: - Optical Stroke-Weight & Line-Width Font Matcher (Measures Actual Rendered PDF Pixels!)

    /// Matches the closest macOS font family AND exact weight (Light / Regular / Medium / Semibold / Bold / Heavy)
    /// by comparing the actual rendered ink density and horizontal width of `sampleLineText` on `page` against
    /// a curated pool of macOS fonts!
    static func matchOpticalFont(
        on page: PDFPage,
        sampleLineBounds: CGRect,
        sampleLineText: String,
        size: CGFloat,
        entry: PDFPageFontEntry?,
        selectionFont: NSFont?
    ) -> NSFont {
        let clampedSize = min(max(size, 5.5), 96.0)
        let isMono = entry?.isMono ?? false
        let isItalic = entry?.isItalic ?? (selectionFont.map { NSFontManager.shared.traits(of: $0).contains(.italicFontMask) } ?? false)

        // Build candidate families spanning Serif, Sans, or Mono across all optical weights.
        let candidates: [(psName: String, isBold: Bool, familyWeight: CGFloat)] = candidatePool(
            isMono: isMono,
            isSerif: entry?.isSerif,
            isItalic: isItalic
        )

        // Measure the REAL rendered PDF line's ink density (stroke weight) and horizontal width directly from the page!
        let targetWidth = sampleLineBounds.width
        let targetInk = measurePDFLineInkDensity(on: page, lineBounds: sampleLineBounds)

        // Trim sample text to avoid trailing punctuation noise.
        let probeText = String(sampleLineText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        guard !probeText.isEmpty, targetWidth > 8 else {
            return defaultFallback(isMono: isMono, isSerif: entry?.isSerif ?? true, isBold: entry?.isBoldHint ?? false, isItalic: isItalic, size: clampedSize)
        }

        var bestFont: NSFont?
        var bestScore = Double.greatestFiniteMagnitude

        for cand in candidates {
            guard let font = NSFont(name: cand.psName, size: clampedSize) else { continue }
            let measured = measureCandidateMetrics(text: probeText, font: font)
            guard measured.width > 4 else { continue }

            let widthErr = abs(Double(measured.width - targetWidth)) / max(Double(targetWidth), 1.0)
            var score = widthErr * 1.45

            if let targetInk, targetInk > 0.015 {
                let inkErr = abs(measured.inkDensity - targetInk) / max(targetInk, 0.05)
                // Ink density directly measures stroke thickness -> strong weight so Regular vs Medium vs Bold is exact!
                score += inkErr * 2.40
            }

            // Gentle bonus when PDF FontDescriptor explicitly gives Bold/Regular or numeric FontWeight.
            if let boldHint = entry?.isBoldHint {
                if boldHint && !cand.isBold { score += 0.28 }
                if !boldHint && cand.isBold { score += 0.28 }
            }
            if let fw = entry?.fontWeight {
                let wErr = abs(Double(cand.familyWeight - fw)) / 400.0
                score += wErr * 0.35
            }

            if score < bestScore {
                bestScore = score
                bestFont = font
            }
        }

        return bestFont ?? defaultFallback(
            isMono: isMono,
            isSerif: entry?.isSerif ?? true,
            isBold: entry?.isBoldHint ?? false,
            isItalic: isItalic,
            size: clampedSize
        )
    }

    private static func candidatePool(
        isMono: Bool,
        isSerif: Bool?,
        isItalic: Bool
    ) -> [(psName: String, isBold: Bool, familyWeight: CGFloat)] {
        if isMono {
            return isItalic
                ? [("CourierNewPS-ItalicMT", false, 400), ("CourierNewPS-BoldItalicMT", true, 700), ("Menlo-Italic", false, 400), ("Menlo-BoldItalic", true, 700)]
                : [("CourierNewPSMT", false, 400), ("CourierNewPS-BoldMT", true, 700), ("Menlo-Regular", false, 400), ("Menlo-Bold", true, 700)]
        }

        let serifList: [(String, Bool, CGFloat)] = isItalic ? [
            ("TimesNewRomanPS-ItalicMT", false, 400),
            ("TimesNewRomanPS-BoldItalicMT", true, 700),
            ("Georgia-Italic", false, 400),
            ("Georgia-BoldItalic", true, 700),
            ("Palatino-Italic", false, 400),
            ("Palatino-BoldItalic", true, 700),
            ("Charter-Italic", false, 400),
            ("Charter-BoldItalic", true, 700),
            ("Baskerville-Italic", false, 400),
            ("Baskerville-SemiBoldItalic", true, 600),
            ("Baskerville-BoldItalic", true, 700),
            ("STIXTwoText-Italic", false, 400),
            ("STIXTwoText-Italic_Medium-Italic", false, 500),
            ("STIXTwoText-Italic_SemiBold-Italic", true, 600),
        ] : [
            ("TimesNewRomanPSMT", false, 400),
            ("TimesNewRomanPS-BoldMT", true, 700),
            ("Georgia", false, 400),
            ("Georgia-Bold", true, 700),
            ("Palatino-Roman", false, 400),
            ("Palatino-Bold", true, 700),
            ("Charter-Roman", false, 400),
            ("Charter-Bold", true, 700),
            ("Charter-Black", true, 850),
            ("Baskerville", false, 400),
            ("Baskerville-SemiBold", true, 600),
            ("Baskerville-Bold", true, 700),
            ("STIXTwoText", false, 400),
            ("STIXTwoText_Medium", false, 500),
            ("STIXTwoText_SemiBold", true, 600),
            ("HoeflerText-Regular", false, 400),
            ("HoeflerText-Black", true, 800),
        ]

        let sansList: [(String, Bool, CGFloat)] = isItalic ? [
            ("HelveticaNeue-LightItalic", false, 300),
            ("HelveticaNeue-Italic", false, 400),
            ("HelveticaNeue-MediumItalic", false, 500),
            ("HelveticaNeue-BoldItalic", true, 700),
            ("Arial-ItalicMT", false, 400),
            ("Arial-BoldItalicMT", true, 700),
            ("AvenirNext-Italic", false, 400),
            ("AvenirNext-MediumItalic", false, 500),
            ("AvenirNext-DemiBoldItalic", true, 600),
            ("AvenirNext-BoldItalic", true, 700),
            ("GillSans-Italic", false, 400),
            ("GillSans-SemiBoldItalic", true, 600),
            ("Optima-Italic", false, 400),
            ("Optima-BoldItalic", true, 700),
        ] : [
            ("HelveticaNeue-Light", false, 300),
            ("HelveticaNeue", false, 400),
            ("HelveticaNeue-Medium", false, 500),
            ("HelveticaNeue-Bold", true, 700),
            ("ArialMT", false, 400),
            ("Arial-BoldMT", true, 700),
            ("AvenirNext-Regular", false, 400),
            ("AvenirNext-Medium", false, 500),
            ("AvenirNext-DemiBold", true, 600),
            ("AvenirNext-Bold", true, 700),
            ("GillSans-Light", false, 300),
            ("GillSans", false, 400),
            ("GillSans-SemiBold", true, 600),
            ("Optima-Regular", false, 400),
            ("Optima-Bold", true, 700),
        ]

        if let isSerif {
            return isSerif ? serifList : sansList
        }
        // When PDF omits /Flags Serif bit and uses an opaque name (e.g. AdvOT...), compare both pools!
        return serifList + sansList
    }

    private static func measurePDFLineInkDensity(on page: PDFPage, lineBounds: CGRect) -> Double? {
        let crop = page.bounds(for: .cropBox)
        let clipped = lineBounds.intersection(crop)
        guard clipped.width > 6, clipped.height > 4 else { return nil }

        let scale: CGFloat = 3.0
        let pw = min(max(Int(ceil(clipped.width * scale)), 16), 900)
        let ph = min(max(Int(ceil(clipped.height * scale)), 12), 180)
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw, space: cs, bitmapInfo: 0)
        else { return nil }

        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: pw, height: ph))
        ctx.scaleBy(x: CGFloat(pw) / clipped.width, y: CGFloat(ph) / clipped.height)
        ctx.translateBy(x: -clipped.minX, y: -clipped.minY)
        page.draw(with: .cropBox, to: ctx)

        guard let ptr = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        // Measure average darkness relative to background luminance (robust even on lightly tinted paper!).
        var hist = [Int](repeating: 0, count: 256)
        let total = pw * ph
        for i in 0..<total { hist[Int(ptr[i])] += 1 }
        // Background luminance ~ 95th percentile brightest pixel
        var accum = 0
        var bgLuma = 255
        for v in stride(from: 255, through: 0, by: -1) {
            accum += hist[v]
            if accum >= max(1, total / 20) {
                bgLuma = max(40, v)
                break
            }
        }
        var darkness: Double = 0
        for i in 0..<total {
            let px = Int(ptr[i])
            if px < bgLuma {
                darkness += Double(bgLuma - px) / Double(bgLuma)
            }
        }
        return darkness / Double(total)
    }

    private static func measureCandidateMetrics(text: String, font: NSFont) -> (width: CGFloat, inkDensity: Double) {
        let attr = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black])
        let line = CTLineCreateWithAttributedString(attr)
        var asc: CGFloat = 0, desc: CGFloat = 0, lead: CGFloat = 0
        let w = CGFloat(CTLineGetTypographicBounds(line, &asc, &desc, &lead))
        let h = max(4, asc + desc)
        let scale: CGFloat = 3.0
        let pw = min(max(Int(ceil(w * scale)), 16), 900)
        let ph = min(max(Int(ceil(h * scale)), 12), 180)
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw, space: cs, bitmapInfo: 0)
        else { return (w, 0.18) }

        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: pw, height: ph))
        ctx.scaleBy(x: CGFloat(pw) / max(w, 1), y: CGFloat(ph) / max(h, 1))
        ctx.textPosition = CGPoint(x: 0, y: desc)
        CTLineDraw(line, ctx)

        guard let ptr = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return (w, 0.18) }
        var darkness: Double = 0
        let total = pw * ph
        for i in 0..<total { darkness += Double(255 - Int(ptr[i])) / 255.0 }
        return (w, darkness / Double(total))
    }

    private static func defaultFallback(isMono: Bool, isSerif: Bool, isBold: Bool, isItalic: Bool, size: CGFloat) -> NSFont {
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
}

// MARK: - TrueType SFNT Unicode BMP cmap (Format 4) Synthesizer

/// Rebuilds an embedded TrueType SFNT binary with a valid Windows Unicode BMP `cmap` (Platform 3, Encoding 1, Format 4)
/// derived from the PDF font's `/ToUnicode` table, so CoreText & NSTextView can render the LITERAL embedded PDF glyphs!
enum TrueTypeCmapInjector {

    static func injectUnicodeCmap(into sfnt: Data, unicodeToGID: [UInt16: UInt16]) -> Data? {
        guard sfnt.count >= 12, !unicodeToGID.isEmpty else { return nil }

        let sfntVersion = readUInt32(sfnt, at: 0)
        let numTables = Int(readUInt16(sfnt, at: 4))
        guard numTables > 0, sfnt.count >= 12 + numTables * 16 else { return nil }

        // Read existing SFNT tables (dropping any old non-Unicode cmap).
        var tables: [(tag: UInt32, data: Data)] = []
        let cmapTag: UInt32 = 0x636D6170 // 'cmap'
        let headTag: UInt32 = 0x68656164 // 'head'

        for i in 0..<numTables {
            let off = 12 + i * 16
            let tag = readUInt32(sfnt, at: off)
            let tblOffset = Int(readUInt32(sfnt, at: off + 8))
            let tblLength = Int(readUInt32(sfnt, at: off + 12))
            guard tblOffset >= 0, tblLength >= 0, tblOffset + tblLength <= sfnt.count else { return nil }
            if tag == cmapTag { continue }
            var payload = sfnt.subdata(in: tblOffset..<(tblOffset + tblLength))
            if tag == headTag && payload.count >= 12 {
                // Zero checkSumAdjustment before computing global SFNT checksum.
                payload[8] = 0; payload[9] = 0; payload[10] = 0; payload[11] = 0
            }
            tables.append((tag: tag, data: payload))
        }

        let cmapData = buildFormat4CmapTable(unicodeToGID: unicodeToGID)
        tables.append((tag: cmapTag, data: cmapData))
        tables.sort { $0.tag < $1.tag }

        // Compute SFNT header search parameters.
        let count = tables.count
        var entrySelector: UInt16 = 0
        var maxPow2 = 1
        while maxPow2 * 2 <= count {
            maxPow2 *= 2
            entrySelector += 1
        }
        let searchRange = UInt16(maxPow2 * 16)
        let rangeShift = UInt16(count * 16) - searchRange

        var out = Data()
        appendUInt32(&out, sfntVersion)
        appendUInt16(&out, UInt16(count))
        appendUInt16(&out, searchRange)
        appendUInt16(&out, entrySelector)
        appendUInt16(&out, rangeShift)

        // Reserve table directory records and compute padded offsets.
        var currentOffset = 12 + count * 16
        var headOffsetInOut: Int?
        for t in tables {
            let paddedLen = (t.data.count + 3) & ~3
            appendUInt32(&out, t.tag)
            appendUInt32(&out, tableChecksum(t.data))
            appendUInt32(&out, UInt32(currentOffset))
            appendUInt32(&out, UInt32(t.data.count))
            if t.tag == headTag { headOffsetInOut = currentOffset }
            currentOffset += paddedLen
        }

        for t in tables {
            out.append(t.data)
            let pad = (4 - (t.data.count % 4)) % 4
            if pad > 0 { out.append(contentsOf: [UInt8](repeating: 0, count: pad)) }
        }

        // Write head.checkSumAdjustment = 0xB1B0AFBA - sum(entire font).
        if let headOff = headOffsetInOut, headOff + 12 <= out.count {
            let totalSum = tableChecksum(out)
            let adj = UInt32(0xB1B0AFBA) &- totalSum
            out[headOff + 8] = UInt8((adj >> 24) & 0xFF)
            out[headOff + 9] = UInt8((adj >> 16) & 0xFF)
            out[headOff + 10] = UInt8((adj >> 8) & 0xFF)
            out[headOff + 11] = UInt8(adj & 0xFF)
        }

        return out
    }

    private static func buildFormat4CmapTable(unicodeToGID: [UInt16: UInt16]) -> Data {
        // Group contiguous Unicode code points with identical (gid - code) delta into compact Format 4 segments.
        let sorted = unicodeToGID.keys.filter { $0 < 0xFFFF }.sorted()
        struct Segment { let start: UInt16; let end: UInt16; let delta: Int16 }
        var segments: [Segment] = []

        var i = 0
        while i < sorted.count {
            let start = sorted[i]
            let startGID = unicodeToGID[start]!
            let delta = Int16(bitPattern: startGID &- start)
            var end = start
            while i + 1 < sorted.count {
                let nextCode = sorted[i + 1]
                let nextGID = unicodeToGID[nextCode]!
                let nextDelta = Int16(bitPattern: nextGID &- nextCode)
                if nextCode == end + 1 && nextDelta == delta {
                    end = nextCode
                    i += 1
                } else {
                    break
                }
            }
            segments.append(Segment(start: start, end: end, delta: delta))
            i += 1
        }
        // Mandatory Format 4 sentinel segment (0xFFFF -> glyph 0)
        segments.append(Segment(start: 0xFFFF, end: 0xFFFF, delta: 1))

        let segCount = segments.count
        let segCountX2 = UInt16(segCount * 2)
        var entrySelector: UInt16 = 0
        var maxPow2 = 1
        while maxPow2 * 2 <= segCount {
            maxPow2 *= 2
            entrySelector += 1
        }
        let searchRange = UInt16(maxPow2 * 2)
        let rangeShift = segCountX2 - searchRange

        var sub = Data()
        let subLen = UInt16(16 + segCount * 8)
        appendUInt16(&sub, 4)              // format 4
        appendUInt16(&sub, subLen)         // length
        appendUInt16(&sub, 0)              // language
        appendUInt16(&sub, segCountX2)
        appendUInt16(&sub, searchRange)
        appendUInt16(&sub, entrySelector)
        appendUInt16(&sub, rangeShift)
        for s in segments { appendUInt16(&sub, s.end) }
        appendUInt16(&sub, 0)              // reservedPad
        for s in segments { appendUInt16(&sub, s.start) }
        for s in segments { appendUInt16(&sub, UInt16(bitPattern: s.delta)) }
        for _ in segments { appendUInt16(&sub, 0) } // idRangeOffset = 0 (direct idDelta mapping)

        // cmap header (version 0, 1 encoding record: Platform 3 Encoding 1 -> offset 12)
        var cmap = Data()
        appendUInt16(&cmap, 0)             // version
        appendUInt16(&cmap, 1)             // numTables
        appendUInt16(&cmap, 3)             // platformID = Windows
        appendUInt16(&cmap, 1)             // encodingID = Unicode BMP
        appendUInt32(&cmap, 12)            // offset to subtable
        cmap.append(sub)
        return cmap
    }

    private static func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
        (UInt16(data[data.startIndex + offset]) << 8) | UInt16(data[data.startIndex + offset + 1])
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        (UInt32(data[data.startIndex + offset]) << 24)
            | (UInt32(data[data.startIndex + offset + 1]) << 16)
            | (UInt32(data[data.startIndex + offset + 2]) << 8)
            | UInt32(data[data.startIndex + offset + 3])
    }

    private static func appendUInt16(_ data: inout Data, _ v: UInt16) {
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8(v & 0xFF))
    }

    private static func appendUInt32(_ data: inout Data, _ v: UInt32) {
        data.append(UInt8((v >> 24) & 0xFF))
        data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8(v & 0xFF))
    }

    private static func tableChecksum(_ data: Data) -> UInt32 {
        var sum: UInt32 = 0
        var i = 0
        while i < data.count {
            let b0 = UInt32(data[data.startIndex + i])
            let b1 = i + 1 < data.count ? UInt32(data[data.startIndex + i + 1]) : 0
            let b2 = i + 2 < data.count ? UInt32(data[data.startIndex + i + 2]) : 0
            let b3 = i + 3 < data.count ? UInt32(data[data.startIndex + i + 3]) : 0
            sum = sum &+ ((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
            i += 4
        }
        return sum
    }
}
