import AppKit
import FolioCore
import Foundation
import PDFKit

/// Headless verification suite invoked via `Folio --self-test` (works with Command Line Tools without XCTest).
@MainActor
enum SelfTest {
    static func run() -> Int32 {
        var passed = 0
        var failed = 0

        func check(_ name: String, _ block: () throws -> Void) {
            do {
                try block()
                print("PASS  \(name)")
                passed += 1
            } catch {
                fputs("FAIL  \(name): \(error)\n", stderr)
                failed += 1
            }
        }

        struct AssertError: LocalizedError {
            let message: String
            var errorDescription: String? { message }
        }

        func expect(_ cond: Bool, _ msg: String) throws {
            if !cond { throw AssertError(message: msg) }
        }

        func makeSamplePDF(pages: Int) throws -> Data {
            let combined = PDFDocument()
            for i in 1...pages {
                let text = NSAttributedString(
                    string: "Pagina \(i)\nContenuto vettoriale di test per Folio PDF studio.",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 16),
                        .foregroundColor: NSColor.black,
                    ]
                )
                guard let doc = TextPageRenderer.renderPDFDocument(
                    from: text,
                    config: TextPageRenderer.PageConfig(pageSize: PagePaperPreset.a4.sizeInPoints)
                ), let page = doc.page(at: 0)?.copy() as? PDFPage else {
                    throw AssertError(message: "Unable to render sample page \(i)")
                }
                combined.insert(page, at: i - 1)
            }
            guard let data = combined.dataRepresentation() else {
                throw AssertError(message: "Unable to serialize sample PDF")
            }
            return data
        }

        check("PageRangeParser ranges, dedup, open bounds and error handling") {
            let parsed = try PageRangeParser.parse("1, 3-5, 4, 8-10", pageCount: 10)
            try expect(parsed == [0, 2, 3, 4, 7, 8, 9], "Unexpected indices: \(parsed)")
            try expect(PageRangeParser.format(parsed) == "1, 3-5, 8-10", "Unexpected formatted range")
            try expect(try PageRangeParser.parse("-3, 9-", pageCount: 10) == [0, 1, 2, 8, 9], "Open bounds failed")
            var threw = false
            do { _ = try PageRangeParser.parse("5-2", pageCount: 5) } catch { threw = true }
            try expect(threw, "Inverted range must throw")
        }

        check("TextPageRenderer multi-page automatic vector pagination") {
            let body = (1...120).map { "Paragrafo \($0) di prova per la paginazione vettoriale di Folio." }.joined(separator: "\n\n")
            let attr = NSAttributedString(
                string: body,
                attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.black]
            )
            let cfg = TextPageRenderer.PageConfig(
                pageSize: PagePaperPreset.a4.sizeInPoints,
                marginPoints: TextPageRenderer.MarginPreset.normal.points,
                paperStyle: .warmPaper,
                headerText: "Documento di prova",
                showPageNumbers: true
            )
            guard let doc = TextPageRenderer.renderPDFDocument(from: attr, config: cfg) else {
                throw AssertError(message: "renderPDFDocument returned nil")
            }
            try expect(doc.pageCount > 1, "Expected > 1 pages, got \(doc.pageCount)")
            let firstText = doc.page(at: 0)?.string ?? ""
            try expect(firstText.contains("Paragrafo 1"), "Missing selectable vector text")
            try expect(firstText.contains("Documento di prova"), "Missing header text")
        }

        check("PDFExtractor single PDF, one-per-page, and fixed chunks") {
            let source = try makeSamplePDF(pages: 5)
            let single = try PDFExtractor.extract(from: source, pageIndices: [0, 2, 4], mode: .singleFile)
            try expect(single.count == 1, "Expected 1 doc")
            try expect(PDFDocument(data: single[0].data)?.pageCount == 3, "Expected 3 pages")

            let perPage = try PDFExtractor.extract(from: source, pageIndices: [1, 3], mode: .onePerPage)
            try expect(perPage.count == 2, "Expected 2 docs")
            try expect(PDFDocument(data: perPage[0].data)?.pageCount == 1, "Expected 1 page")

            let chunks = try PDFExtractor.extract(from: source, pageIndices: [0, 1, 2, 3, 4], mode: .fixedChunks, chunkSize: 2)
            try expect(chunks.count == 3, "Expected 3 chunks")
            try expect(PDFDocument(data: chunks[2].data)?.pageCount == 1, "Last chunk should have 1 page")
        }

        check("PDFResizer vector resize, orientation, and text preservation") {
            let source = try makeSamplePDF(pages: 2)
            let opts = PDFResizer.Options(
                preset: .a5,
                orientation: .landscape,
                scaleMode: .fit,
                marginPoints: PageUnit.millimeters.toPoints(5)
            )
            let resized = try PDFResizer.resize(pdfData: source, pageIndices: [0], options: opts)
            guard let doc = PDFDocument(data: resized),
                  let p0 = doc.page(at: 0),
                  let p1 = doc.page(at: 1) else {
                throw AssertError(message: "Invalid resized PDF")
            }
            let s0 = p0.bounds(for: .mediaBox).size
            let s1 = p1.bounds(for: .mediaBox).size
            try expect(abs(s0.width - PagePaperPreset.a5.sizeInPoints.height) < 2.0, "Unexpected p0 width \(s0.width)")
            try expect(abs(s0.height - PagePaperPreset.a5.sizeInPoints.width) < 2.0, "Unexpected p0 height \(s0.height)")
            try expect(abs(s1.width - PagePaperPreset.a4.sizeInPoints.width) < 2.0, "p1 should remain A4")
            try expect((p0.string ?? "").contains("Pagina 1"), "Vector text must remain selectable after resize")
        }

        check("PDFCompressor QuartzFilter vector mode and rasterize mode") {
            let source = try makeSamplePDF(pages: 2)
            let vecRes = try PDFCompressor.compress(pdfData: source, options: PDFCompressor.Preset.vectorBalanced.defaultOptions)
            guard let vecDoc = PDFDocument(data: vecRes.data) else {
                throw AssertError(message: "Vector compressed PDF unreadable")
            }
            try expect(vecDoc.pageCount == 2, "Expected 2 pages after vector compression")
            try expect((vecDoc.page(at: 0)?.string ?? "").contains("Pagina 1"), "Vector compression must keep selectable text")

            let rasRes = try PDFCompressor.compress(
                pdfData: source,
                options: PDFCompressor.Options(mode: .rasterizePages, dpi: 96, jpegQuality: 0.45, grayscale: true, stripMetadata: true)
            )
            guard let rasDoc = PDFDocument(data: rasRes.data) else {
                throw AssertError(message: "Raster compressed PDF unreadable")
            }
            try expect(rasDoc.pageCount == 2, "Expected 2 pages after raster compression")
        }

        check("PDFMarkupEngine multi-line highlight, freeText, stickyNote and listing") {
            let source = try makeSamplePDF(pages: 1)
            guard let doc = PDFDocument(data: source),
                  let sel = doc.findString("Pagina 1", withOptions: []).first,
                  let page = doc.page(at: 0) else {
                throw AssertError(message: "Unable to find sample text")
            }
            let created = PDFMarkupEngine.addMarkup(to: sel, kind: .highlight, tone: .yellow, comment: "Importante")
            try expect(created.count == 1, "Expected 1 highlight annotation")
            PDFMarkupEngine.addFreeText(on: page, at: CGPoint(x: 100, y: 200), text: "Nota libera")
            PDFMarkupEngine.addStickyNote(on: page, at: CGPoint(x: 150, y: 250), text: "Promemoria")

            let list = PDFMarkupEngine.listAnnotations(in: doc)
            try expect(list.count == 3, "Expected 3 annotations, got \(list.count)")
            try expect(list.contains(where: { $0.subtype == "Highlight" && $0.comment == "Importante" }), "Missing highlight")
            try expect(list.contains(where: { $0.subtype == "FreeText" && $0.comment == "Nota libera" }), "Missing freeText")
            try expect(list.contains(where: { $0.subtype == "Text" && $0.comment == "Promemoria" }), "Missing stickyNote")
        }

        check("PDFTextEditEngine exact embedded font, size, leading, and vector page rewrite") {
            let georgia = NSFont(name: "Georgia", size: 11.5) ?? NSFont.systemFont(ofSize: 11.5)
            let para = NSMutableParagraphStyle()
            para.lineSpacing = 2.5
            let attr = NSAttributedString(
                string: "Titolo in Georgia\nPrima riga del paragrafo originale per verificare il font esatto.\nSeconda riga del paragrafo originale.",
                attributes: [.font: georgia, .foregroundColor: NSColor.black, .paragraphStyle: para]
            )
            guard let doc = TextPageRenderer.renderPDFDocument(
                from: attr,
                config: TextPageRenderer.PageConfig(pageSize: PagePaperPreset.a4.sizeInPoints)
            ), let page = doc.page(at: 0) else {
                throw AssertError(message: "Unable to create Georgia sample PDF")
            }

            let blocks = PDFTextEditEngine.extractTextBlocks(on: page)
            try expect(!blocks.isEmpty, "Expected detected text blocks")
            let first = PDFTextEditEngine.calibrateTypography(for: blocks[0], on: page)
            try expect(abs(first.fontSize - 11.5) <= 1.0, "Expected ~11.5 pt font, got \(first.fontSize)")
            let psName = CTFontCopyPostScriptName(first.font) as String
            try expect(psName.lowercased().contains("georgia"), "Expected Georgia font preserved, got \(psName)")

            let bg = PDFTextEditEngine.sampleBackgroundColor(on: page, around: first.bounds)
            guard let rewritten = PDFTextEditEngine.rewritePageWithTextEdit(
                page: page,
                originalBounds: first.bounds,
                newText: "Paragrafo riscritto in vettoriale con lo stesso font Georgia.",
                font: first.font,
                lineHeight: first.lineHeight,
                textColor: first.textColor,
                backgroundColor: bg,
                alignment: first.alignment
            ) else {
                throw AssertError(message: "rewritePageWithTextEdit returned nil")
            }

            let newText = rewritten.page.string ?? ""
            try expect(newText.contains("Paragrafo riscritto in vettoriale"), "Missing rewritten vector text")

            // Verify font preserved even after reloading rewritten page from raw PDF bytes
            let reloadedDoc = PDFDocument(data: rewritten.data)
            let reloadedPage = reloadedDoc?.page(at: 0)
            let reloadedBlocks = reloadedPage.map { PDFTextEditEngine.extractTextBlocks(on: $0) } ?? []
            let matched = reloadedBlocks.first(where: { $0.text.contains("Paragrafo riscritto") })
            try expect(matched != nil, "Rewritten text should remain an editable native block")
            if let matched {
                let reloadedPS = CTFontCopyPostScriptName(matched.font) as String
                try expect(reloadedPS.lowercased().contains("georgia"), "Reloaded font changed to \(reloadedPS)")
            }
        }

        print("\nFolio self-test: \(passed) passed, \(failed) failed")
        return failed == 0 ? 0 : 1
    }
}
