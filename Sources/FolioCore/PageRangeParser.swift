import Foundation

/// Parses human-friendly page range expressions such as "1, 3-5, 8-10" into 0-based sorted unique page indices.
public enum PageRangeParser {
    public enum ParseError: LocalizedError, Equatable {
        case empty
        case invalidToken(String)
        case outOfBounds(page: Int, total: Int)
        case invertedRange(Int, Int)

        public var errorDescription: String? {
            switch self {
            case .empty:
                return "Inserisci almeno una pagina o un intervallo."
            case .invalidToken(let tok):
                return "Intervallo non valido: \"\(tok)\"."
            case .outOfBounds(let page, let total):
                return "La pagina \(page) è fuori intervallo (1-\(total))."
            case .invertedRange(let a, let b):
                return "Intervallo invertito: \(a)-\(b)."
            }
        }
    }

    /// Parses a 1-based page specification into ordered, deduplicated 0-based page indices.
    public static func parse(_ expression: String, pageCount: Int) throws -> [Int] {
        guard pageCount > 0 else { throw ParseError.empty }
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ParseError.empty }

        var seen = Set<Int>()
        var result: [Int] = []

        let parts = trimmed.split(whereSeparator: { $0 == "," || $0 == ";" })
        for rawPart in parts {
            let token = rawPart.trimmingCharacters(in: .whitespacesAndNewlines)
            if token.isEmpty { continue }

            if token.contains("-") {
                let bounds = token.split(separator: "-", omittingEmptySubsequences: false)
                guard bounds.count == 2 else { throw ParseError.invalidToken(token) }
                let leftStr = bounds[0].trimmingCharacters(in: .whitespaces)
                let rightStr = bounds[1].trimmingCharacters(in: .whitespaces)

                let start: Int
                if leftStr.isEmpty {
                    start = 1
                } else if let v = Int(leftStr) {
                    start = v
                } else {
                    throw ParseError.invalidToken(token)
                }

                let end: Int
                if rightStr.isEmpty {
                    end = pageCount
                } else if let v = Int(rightStr) {
                    end = v
                } else {
                    throw ParseError.invalidToken(token)
                }

                guard start >= 1 && start <= pageCount else {
                    throw ParseError.outOfBounds(page: start, total: pageCount)
                }
                guard end >= 1 && end <= pageCount else {
                    throw ParseError.outOfBounds(page: end, total: pageCount)
                }
                guard start <= end else {
                    throw ParseError.invertedRange(start, end)
                }

                for page in start...end {
                    let idx = page - 1
                    if seen.insert(idx).inserted {
                        result.append(idx)
                    }
                }
            } else {
                guard let page = Int(token) else { throw ParseError.invalidToken(token) }
                guard page >= 1 && page <= pageCount else {
                    throw ParseError.outOfBounds(page: page, total: pageCount)
                }
                let idx = page - 1
                if seen.insert(idx).inserted {
                    result.append(idx)
                }
            }
        }

        guard !result.isEmpty else { throw ParseError.empty }
        return result
    }

    /// Formats a set of 0-based page indices back into a compact 1-based range string like "1, 3-5, 8".
    public static func format(_ indices: [Int]) -> String {
        let sorted = Array(Set(indices)).sorted()
        guard !sorted.isEmpty else { return "" }

        var ranges: [(Int, Int)] = []
        var runStart = sorted[0]
        var runEnd = sorted[0]

        for idx in sorted.dropFirst() {
            if idx == runEnd + 1 {
                runEnd = idx
            } else {
                ranges.append((runStart, runEnd))
                runStart = idx
                runEnd = idx
            }
        }
        ranges.append((runStart, runEnd))

        return ranges.map { a, b in
            a == b ? "\(a + 1)" : "\(a + 1)-\(b + 1)"
        }.joined(separator: ", ")
    }
}
