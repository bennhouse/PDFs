import AppKit
import Foundation
import PDFKit

/// Muted Reeder "cartoncino"-inspired highlight tones that look crisp on white PDF pages and legible in dark UI.
public enum HighlightTone: String, CaseIterable, Identifiable, Sendable {
    case yellow = "Giallo"
    case teal = "Verde acqua"
    case ochre = "Ocra"
    case rose = "Rosa"
    case blue = "Blu"

    public var id: String { rawValue }

    /// Translucent color applied to PDF highlight annotations.
    public var annotationNSColor: NSColor {
        switch self {
        case .yellow: return NSColor(calibratedRed: 0.96, green: 0.88, blue: 0.42, alpha: 0.55)
        case .teal:   return NSColor(calibratedRed: 0.65, green: 0.85, blue: 0.78, alpha: 0.52)
        case .ochre:  return NSColor(calibratedRed: 0.94, green: 0.76, blue: 0.58, alpha: 0.54)
        case .rose:   return NSColor(calibratedRed: 0.92, green: 0.73, blue: 0.69, alpha: 0.55)
        case .blue:   return NSColor(calibratedRed: 0.69, green: 0.80, blue: 0.90, alpha: 0.55)
        }
    }

    /// Solid paper swatch color for toolbar / sidebar indicators (matches Reeder §12 cardboard palette).
    public var swatchHex: UInt32 {
        switch self {
        case .yellow: return 0xF3E39A
        case .teal:   return 0xCCE0DA
        case .ochre:  return 0xEFD3BC
        case .rose:   return 0xEAD3CB
        case .blue:   return 0xCFDAE3
        }
    }

    public var inkHex: UInt32 {
        switch self {
        case .yellow: return 0x6F5A0C
        case .teal:   return 0x33655B
        case .ochre:  return 0x8A4C22
        case .rose:   return 0x8E3B2D
        case .blue:   return 0x3A5A73
        }
    }
}

public enum MarkupKind: String, CaseIterable, Identifiable, Sendable {
    case highlight = "Evidenzia"
    case underline = "Sottolinea"
    case strikeOut = "Barra"

    public var id: String { rawValue }

    public var pdfSubtype: PDFAnnotationSubtype {
        switch self {
        case .highlight: return .highlight
        case .underline: return .underline
        case .strikeOut: return .strikeOut
        }
    }
}

/// A lightweight descriptor of an annotation inside a PDF document for listing in the sidebar.
public struct AnnotationItem: Identifiable, Hashable {
    public let id: String
    public let pageIndex: Int
    public let subtype: String
    public let excerpt: String
    public let comment: String
    public let color: NSColor
    public let bounds: CGRect
    public let annotationIndex: Int

    public var kindLabel: String {
        switch subtype {
        case "Highlight": return "Evidenziatura"
        case "Underline": return "Sottolineatura"
        case "StrikeOut": return "Barrato"
        case "FreeText":  return "Testo"
        case "Text":      return "Nota"
        case "Square":    return "Area"
        default:          return subtype
        }
    }

    public static func == (lhs: AnnotationItem, rhs: AnnotationItem) -> Bool {
        lhs.id == rhs.id && lhs.comment == rhs.comment && lhs.excerpt == rhs.excerpt
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

/// Creates, inspects, and removes standard PDF markup annotations (Highlight, Underline, StrikeOut, FreeText, Sticky Note, Area).
public enum PDFMarkupEngine {
    /// Applies a multi-line standard PDF markup annotation (using `quadrilateralPoints` per page) to a `PDFSelection`.
    @discardableResult
    public static func addMarkup(
        to selection: PDFSelection,
        kind: MarkupKind = .highlight,
        tone: HighlightTone = .yellow,
        comment: String? = nil
    ) -> [PDFAnnotation] {
        let lines = selection.selectionsByLine()
        guard !lines.isEmpty else { return [] }

        // Group line selections by page so multi-line text on one page produces a single cohesive annotation.
        var byPage: [(PDFPage, [PDFSelection])] = []
        for line in lines {
            for page in line.pages {
                if let existingIdx = byPage.firstIndex(where: { $0.0 === page }) {
                    byPage[existingIdx].1.append(line)
                } else {
                    byPage.append((page, [line]))
                }
            }
        }

        var created: [PDFAnnotation] = []
        for (page, pageLines) in byPage {
            var unionBounds = CGRect.null
            var lineRects: [CGRect] = []
            for line in pageLines {
                let r = line.bounds(for: page)
                guard !r.isEmpty && r.width > 0.5 && r.height > 0.5 else { continue }
                lineRects.append(r)
                unionBounds = unionBounds.union(r)
            }
            guard !lineRects.isEmpty, !unionBounds.isNull else { continue }

            let ann = PDFAnnotation(bounds: unionBounds, forType: kind.pdfSubtype, withProperties: nil)
            ann.color = kind == .highlight
                ? tone.annotationNSColor
                : NSColor(
                    calibratedRed: CGFloat((tone.inkHex >> 16) & 0xFF) / 255.0,
                    green: CGFloat((tone.inkHex >> 8) & 0xFF) / 255.0,
                    blue: CGFloat(tone.inkHex & 0xFF) / 255.0,
                    alpha: 0.92
                )

            // Quadrilateral points are expressed in coordinates relative to `ann.bounds.origin`.
            var quads: [NSValue] = []
            for r in lineRects {
                let x0 = r.minX - unionBounds.minX
                let x1 = r.maxX - unionBounds.minX
                let y0 = r.minY - unionBounds.minY
                let y1 = r.maxY - unionBounds.minY
                // PDF spec order: top-left, top-right, bottom-left, bottom-right
                quads.append(NSValue(point: NSPoint(x: x0, y: y1)))
                quads.append(NSValue(point: NSPoint(x: x1, y: y1)))
                quads.append(NSValue(point: NSPoint(x: x0, y: y0)))
                quads.append(NSValue(point: NSPoint(x: x1, y: y0)))
            }
            ann.quadrilateralPoints = quads

            let excerpt = pageLines.compactMap(\.string).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if let comment, !comment.isEmpty {
                ann.contents = comment
            } else if !excerpt.isEmpty {
                ann.contents = ""
            }
            ann.userName = NSFullUserName()
            ann.modificationDate = Date()

            page.addAnnotation(ann)
            created.append(ann)
        }
        return created
    }

    /// Adds a translucent rectangular area highlight (useful for scanned PDFs without selectable text).
    @discardableResult
    public static func addAreaHighlight(
        on page: PDFPage,
        bounds: CGRect,
        tone: HighlightTone
    ) -> PDFAnnotation {
        let ann = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
        ann.color = tone.annotationNSColor
        let w = bounds.width
        let h = bounds.height
        ann.quadrilateralPoints = [
            NSValue(point: NSPoint(x: 0, y: h)),
            NSValue(point: NSPoint(x: w, y: h)),
            NSValue(point: NSPoint(x: 0, y: 0)),
            NSValue(point: NSPoint(x: w, y: 0)),
        ]
        ann.userName = NSFullUserName()
        ann.modificationDate = Date()
        page.addAnnotation(ann)
        return ann
    }

    /// Adds a clean editable FreeText box directly onto a PDF page.
    @discardableResult
    public static func addFreeText(
        on page: PDFPage,
        at point: CGPoint,
        text: String,
        fontSize: CGFloat = 13,
        textColor: NSColor = NSColor(white: 0.12, alpha: 1),
        backgroundColor: NSColor = .clear
    ) -> PDFAnnotation {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
        let measured = (text as NSString).boundingRect(
            with: NSSize(width: 280, height: 400),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        let w = max(110, ceil(measured.width) + 14)
        let h = max(fontSize + 10, ceil(measured.height) + 10)
        let pageBounds = page.bounds(for: .cropBox)
        let x = min(max(pageBounds.minX + 8, point.x), pageBounds.maxX - w - 8)
        let y = min(max(pageBounds.minY + 8, point.y - h / 2), pageBounds.maxY - h - 8)

        let ann = PDFAnnotation(bounds: CGRect(x: x, y: y, width: w, height: h), forType: .freeText, withProperties: nil)
        ann.contents = text
        ann.font = font
        ann.fontColor = textColor
        ann.color = backgroundColor
        let border = PDFBorder()
        border.lineWidth = backgroundColor == .clear ? 0 : 0.75
        ann.border = border
        ann.userName = NSFullUserName()
        ann.modificationDate = Date()
        page.addAnnotation(ann)
        return ann
    }

    /// Adds a sticky comment note annotation onto a PDF page.
    @discardableResult
    public static func addStickyNote(
        on page: PDFPage,
        at point: CGPoint,
        text: String,
        tone: HighlightTone = .yellow
    ) -> PDFAnnotation {
        let bounds = CGRect(x: point.x - 11, y: point.y - 11, width: 22, height: 22)
        let ann = PDFAnnotation(bounds: bounds, forType: .text, withProperties: nil)
        ann.contents = text
        ann.color = tone.annotationNSColor.withAlphaComponent(0.95)
        ann.iconType = .comment
        ann.userName = NSFullUserName()
        ann.modificationDate = Date()
        page.addAnnotation(ann)
        return ann
    }

    /// Lists all user-facing markup & text annotations across the entire PDFDocument.
    public static func listAnnotations(in document: PDFDocument) -> [AnnotationItem] {
        let supportedTypes: Set<String> = ["Highlight", "Underline", "StrikeOut", "FreeText", "Text", "Square"]
        var items: [AnnotationItem] = []

        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            for (annIndex, ann) in page.annotations.enumerated() {
                let rawType = (ann.type ?? "").replacingOccurrences(of: "/", with: "")
                guard supportedTypes.contains(rawType) else { continue }

                var excerpt = ""
                if rawType == "Highlight" || rawType == "Underline" || rawType == "StrikeOut" {
                    if let sel = page.selection(for: ann.bounds), let str = sel.string {
                        excerpt = str.replacingOccurrences(of: "\n", with: " ")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                let comment = (ann.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let item = AnnotationItem(
                    id: "\(pageIndex)-\(annIndex)-\(rawType)-\(Int(ann.bounds.minX))-\(Int(ann.bounds.minY))",
                    pageIndex: pageIndex,
                    subtype: rawType,
                    excerpt: excerpt,
                    comment: comment,
                    color: ann.color,
                    bounds: ann.bounds,
                    annotationIndex: annIndex
                )
                items.append(item)
            }
        }
        return items
    }
}
