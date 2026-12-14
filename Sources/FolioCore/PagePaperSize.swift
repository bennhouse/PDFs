import CoreGraphics
import Foundation

/// Measurement units for page dimensions.
public enum PageUnit: String, CaseIterable, Identifiable, Sendable {
    case millimeters = "mm"
    case centimeters = "cm"
    case points = "pt"
    case inches = "in"

    public var id: String { rawValue }

    /// Points per unit (1 inch = 72 pt, 1 inch = 25.4 mm).
    public var pointsPerUnit: CGFloat {
        switch self {
        case .points: return 1.0
        case .inches: return 72.0
        case .millimeters: return 72.0 / 25.4
        case .centimeters: return 720.0 / 25.4
        }
    }

    public func toPoints(_ value: Double) -> CGFloat {
        CGFloat(value) * pointsPerUnit
    }

    public func fromPoints(_ points: CGFloat) -> Double {
        Double(points / pointsPerUnit)
    }
}

/// Standard ISO/ANSI and screen page formats (portrait dimensions in PDF points, 72 pt = 1 inch).
public enum PagePaperPreset: String, CaseIterable, Identifiable, Sendable {
    case a3 = "A3"
    case a4 = "A4"
    case a5 = "A5"
    case b5 = "B5"
    case letter = "US Letter"
    case legal = "US Legal"
    case widescreen = "16:9"
    case square = "Quadrato"
    case percentage = "Percentuale"
    case custom = "Personalizzato"

    public var id: String { rawValue }

    /// Canonical size in PDF points (portrait unless inherently landscape like 16:9).
    public var sizeInPoints: CGSize {
        switch self {
        case .a3: return CGSize(width: 841.89, height: 1190.55)
        case .a4: return CGSize(width: 595.28, height: 841.89)
        case .a5: return CGSize(width: 419.53, height: 595.28)
        case .b5: return CGSize(width: 498.90, height: 708.66)
        case .letter: return CGSize(width: 612.0, height: 792.0)
        case .legal: return CGSize(width: 612.0, height: 1008.0)
        case .widescreen: return CGSize(width: 960.0, height: 540.0)
        case .square: return CGSize(width: 595.28, height: 595.28)
        case .percentage: return CGSize(width: 595.28, height: 841.89)
        case .custom: return CGSize(width: 595.28, height: 841.89)
        }
    }

    public var subtitle: String {
        switch self {
        case .a3: return "297 × 420 mm"
        case .a4: return "210 × 297 mm"
        case .a5: return "148 × 210 mm"
        case .b5: return "176 × 250 mm"
        case .letter: return "216 × 279 mm"
        case .legal: return "216 × 356 mm"
        case .widescreen: return "339 × 191 mm"
        case .square: return "210 × 210 mm"
        case .percentage: return "Scala proporzionale"
        case .custom: return "Misure libere"
        }
    }

    /// Identifies the closest standard format for a given PDF page size (within 4 pt tolerance).
    public static func detectName(for size: CGSize) -> String? {
        let w = min(size.width, size.height)
        let h = max(size.width, size.height)
        let candidates: [(String, CGSize)] = [
            ("A3", PagePaperPreset.a3.sizeInPoints),
            ("A4", PagePaperPreset.a4.sizeInPoints),
            ("A5", PagePaperPreset.a5.sizeInPoints),
            ("B5", PagePaperPreset.b5.sizeInPoints),
            ("Letter", PagePaperPreset.letter.sizeInPoints),
            ("Legal", PagePaperPreset.legal.sizeInPoints),
            ("16:9", PagePaperPreset.widescreen.sizeInPoints),
            ("Quadrato", PagePaperPreset.square.sizeInPoints),
        ]
        for (name, ref) in candidates {
            let rw = min(ref.width, ref.height)
            let rh = max(ref.width, ref.height)
            if abs(w - rw) <= 4.5 && abs(h - rh) <= 4.5 {
                return name
            }
        }
        return nil
    }

    /// Formats a PDF page size nicely in millimeters plus optional standard name, e.g. "210 × 297 mm - A4".
    public static func describe(_ size: CGSize) -> String {
        let mmW = Int(round(PageUnit.millimeters.fromPoints(size.width)))
        let mmH = Int(round(PageUnit.millimeters.fromPoints(size.height)))
        if let name = detectName(for: size) {
            return "\(mmW) × \(mmH) mm - \(name)"
        }
        return "\(mmW) × \(mmH) mm"
    }
}

public enum PageOrientationOption: String, CaseIterable, Identifiable, Sendable {
    case keepOriginal = "Originale"
    case portrait = "Verticale"
    case landscape = "Orizzontale"

    public var id: String { rawValue }
}
