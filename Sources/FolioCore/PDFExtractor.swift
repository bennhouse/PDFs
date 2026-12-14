import Foundation
import PDFKit

/// Extracts pages from a PDF into a single new PDF, one PDF per page, or fixed-size chunks.
public enum PDFExtractor {
    public enum Mode: String, CaseIterable, Identifiable, Sendable {
        case singleFile = "Un unico PDF"
        case onePerPage = "Un PDF per pagina"
        case fixedChunks = "Dividi ogni N pagine"

        public var id: String { rawValue }
    }

    public struct ExtractedDocument {
        public let suggestedSuffix: String
        public let pageIndices: [Int]
        public let data: Data
    }

    public enum ExtractionError: LocalizedError {
        case emptySelection
        case writeFailed

        public var errorDescription: String? {
            switch self {
            case .emptySelection: return "Nessuna pagina selezionata per l'estrazione."
            case .writeFailed: return "Impossibile generare il nuovo documento PDF."
            }
        }
    }

    /// Builds one or more new PDF payloads from the given 0-based page indices.
    public static func extract(
        from sourceData: Data,
        pageIndices: [Int],
        mode: Mode,
        chunkSize: Int = 2
    ) throws -> [ExtractedDocument] {
        guard let source = PDFDocument(data: sourceData), !pageIndices.isEmpty else {
            throw ExtractionError.emptySelection
        }
        let valid = pageIndices.filter { $0 >= 0 && $0 < source.pageCount }
        guard !valid.isEmpty else { throw ExtractionError.emptySelection }

        let groups: [(String, [Int])]
        switch mode {
        case .singleFile:
            let label = PageRangeParser.format(valid).replacingOccurrences(of: ", ", with: "_").replacingOccurrences(of: " ", with: "")
            groups = [("pag_\(label)", valid)]
        case .onePerPage:
            let digits = max(2, String(source.pageCount).count)
            groups = valid.map { idx in
                let num = String(format: "%0\(digits)d", idx + 1)
                return ("pag_\(num)", [idx])
            }
        case .fixedChunks:
            let step = max(1, chunkSize)
            var chunks: [(String, [Int])] = []
            var offset = 0
            var part = 1
            while offset < valid.count {
                let end = min(offset + step, valid.count)
                let slice = Array(valid[offset..<end])
                chunks.append(("parte_\(String(format: "%02d", part))", slice))
                offset = end
                part += 1
            }
            groups = chunks
        }

        var outputs: [ExtractedDocument] = []
        outputs.reserveCapacity(groups.count)

        for (suffix, group) in groups {
            let newDoc = PDFDocument()
            for (destIdx, srcIdx) in group.enumerated() {
                if let page = source.page(at: srcIdx)?.copy() as? PDFPage {
                    newDoc.insert(page, at: destIdx)
                }
            }
            if let attrs = source.documentAttributes {
                newDoc.documentAttributes = attrs
            }
            guard let data = newDoc.dataRepresentation() else {
                throw ExtractionError.writeFailed
            }
            outputs.append(ExtractedDocument(suggestedSuffix: suffix, pageIndices: group, data: data))
        }

        return outputs
    }
}
