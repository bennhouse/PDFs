import AppKit
import FolioCore
import Foundation
import Observation
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

enum WorkspaceViewMode: String, CaseIterable, Identifiable {
    case reader = "Lettura"
    case grid = "Pagine"

    var id: String { rawValue }
}

enum SidebarTab: String, CaseIterable, Identifiable {
    case pages = "Pagine"
    case tools = "Strumenti"
    case annotations = "Note"

    var id: String { rawValue }
}

enum ActiveTool: String, CaseIterable, Identifiable {
    case pointer = "Seleziona"
    case highlight = "Evidenzia"
    case underline = "Sottolinea"
    case strikeOut = "Barra"
    case areaHighlight = "Evidenzia area"
    case freeText = "Modifica testo"
    case stickyNote = "Aggiungi nota"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .pointer: return "cursorarrow"
        case .highlight: return "highlighter"
        case .underline: return "underline"
        case .strikeOut: return "strikethrough"
        case .areaHighlight: return "rectangle.dashed"
        case .freeText: return "text.cursor"
        case .stickyNote: return "note.text"
        }
    }
}

enum DisplayLayoutMode: String, CaseIterable, Identifiable {
    case continuous = "Continua"
    case single = "Singola"
    case twoUp = "Due pagine alla volta"
    case twoUpContinuous = "Affiancate continue"

    var id: String { rawValue }

    var pdfDisplayMode: PDFDisplayMode {
        switch self {
        case .continuous: return .singlePageContinuous
        case .single: return .singlePage
        case .twoUp: return .twoUp
        case .twoUpContinuous: return .twoUpContinuous
        }
    }

    var isContinuous: Bool {
        self == .continuous || self == .twoUpContinuous
    }

    var symbol: String {
        switch self {
        case .continuous: return "rectangle.split.1x2"
        case .single: return "doc"
        case .twoUp: return "book"
        case .twoUpContinuous: return "book.pages"
        }
    }
}

enum ActiveModal: Identifiable, Equatable {
    case compress
    case extract
    case resize
    case textEditor
    case metadata

    var id: String {
        switch self {
        case .compress: return "compress"
        case .extract: return "extract"
        case .resize: return "resize"
        case .textEditor: return "textEditor"
        case .metadata: return "metadata"
        }
    }
}

/// Central document state and command dispatcher for Folio (inspired by PdfCraft's clean workbench state).
@MainActor
@Observable
final class DocumentStore {
    static let shared = DocumentStore()

    // MARK: Document state
    var document: PDFDocument?
    var fileURL: URL?
    var fileSizeBytes: Int = 0
    var isDirty: Bool = false
    /// Incremented whenever the PDF structure/pages change so thumbnails & layout refresh.
    var revision: Int = 0
    /// Incremented when only annotations change (repaints canvas in-place without relayout or scroll reset).
    var annotationRevision: Int = 0

    // MARK: Navigation & selection
    var currentPageIndex: Int = 0
    var selectedPages: Set<Int> = []
    var viewMode: WorkspaceViewMode = .reader
    var sidebarVisible: Bool = true
    var sidebarTab: SidebarTab = .pages
    var displayLayout: DisplayLayoutMode = .continuous
    var displaysAsBook: Bool = false
    var zoomScale: CGFloat = 1.0
    var autoFitTrigger: Int = 0
    var zoomCommand: (scale: CGFloat, id: Int) = (1.0, 0)
    var jumpToPageRequest: (index: Int, id: Int)? = nil
    var jumpToBoundsRequest: (pageIndex: Int, bounds: CGRect, id: Int)? = nil
    /// Pending exact viewport scroll/zoom restore used after structural undo/redo.
    var pendingViewportRestore: (origin: NSPoint, scale: CGFloat, autoScales: Bool, id: Int)? = nil

    // MARK: Editing tools & markup
    var activeTool: ActiveTool = .pointer
    var highlightTone: HighlightTone = .yellow
    var annotations: [AnnotationItem] = []

    // MARK: Search
    var findVisible: Bool = false
    var searchQuery: String = ""
    var searchMatches: [PDFSelection] = []
    var currentMatchIndex: Int = 0

    // MARK: Modals, busy state, notifications
    var activeModal: ActiveModal? = nil
    var busyMessage: String? = nil
    var toastMessage: String? = nil
    var alertMessage: String? = nil

    // MARK: Undo / Redo stack (in-place for annotations & single-page vector text edits -> zero scroll jump)
    private enum UndoEntry {
        case fullSnapshot(actionName: String, data: Data, pageIndex: Int)
        case pageRewritten(actionName: String, pageIndex: Int, beforePageData: Data, afterPageData: Data)
        case annotationsAdded(actionName: String, items: [(pageIndex: Int, annotation: PDFAnnotation)])
        case annotationRemoved(actionName: String, pageIndex: Int, annotation: PDFAnnotation)
        case annotationCommentChanged(actionName: String, pageIndex: Int, annotation: PDFAnnotation, oldComment: String?, newComment: String?)

        var actionName: String {
            switch self {
            case .fullSnapshot(let n, _, _),
                 .pageRewritten(let n, _, _, _),
                 .annotationsAdded(let n, _),
                 .annotationRemoved(let n, _, _),
                 .annotationCommentChanged(let n, _, _, _, _):
                return n
            }
        }
    }
    private var undoStack: [UndoEntry] = []
    private var redoStack: [UndoEntry] = []
    private let maxUndoDepth = 35

    /// Weak reference to the live PDFView for selection-based commands.
    weak var pdfView: PDFView?

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var undoTitle: String { undoStack.last.map { "Annulla \($0.actionName)" } ?? "Annulla" }
    var redoTitle: String { redoStack.last.map { "Ripristina \($0.actionName)" } ?? "Ripristina" }

    var pageCount: Int { document?.pageCount ?? 0 }

    var documentTitle: String {
        if let url = fileURL {
            return url.lastPathComponent
        }
        if document != nil {
            return "Senza titolo.pdf"
        }
        return "PDFs"
    }

    var currentPageSizeDescription: String {
        guard let page = document?.page(at: currentPageIndex) else { return "" }
        let b = page.bounds(for: .cropBox)
        let rot = ((page.rotation % 360) + 360) % 360
        let sz = (rot == 90 || rot == 270) ? CGSize(width: b.height, height: b.width) : b.size
        return PagePaperPreset.describe(sz)
    }

    var formattedFileSize: String {
        guard fileSizeBytes > 0 else { return "" }
        return ByteCountFormatter.string(fromByteCount: Int64(fileSizeBytes), countStyle: .file)
    }

    // MARK: Opening & Creating PDFs

    func openPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Apri"
        panel.message = "Scegli un file PDF da aprire in PDFs"
        if panel.runModal() == .OK, let url = panel.url {
            open(url: url)
        }
    }

    func open(url: URL) {
        guard url.pathExtension.lowercased() == "pdf" else {
            alertMessage = "Seleziona un file con estensione .pdf."
            return
        }
        guard let doc = PDFDocument(url: url) else {
            alertMessage = "Impossibile aprire \"\(url.lastPathComponent)\". Il file potrebbe essere danneggiato o protetto."
            return
        }
        load(document: doc, url: url, dirty: false)
    }

    func load(document doc: PDFDocument, url: URL?, dirty: Bool) {
        undoStack.removeAll()
        redoStack.removeAll()
        self.document = doc
        self.fileURL = url
        self.isDirty = dirty
        self.currentPageIndex = 0
        self.selectedPages = doc.pageCount > 0 ? [0] : []
        self.searchMatches = []
        self.currentMatchIndex = 0
        self.findVisible = false
        self.activeTool = .pointer
        refreshFileSize()
        refreshAnnotations()
        revision += 1
        autoFitTrigger += 1
    }

    func createNewBlankDocument(preset: PagePaperPreset = .a4) {
        let blank = NSAttributedString(string: "")
        let cfg = TextPageRenderer.PageConfig(pageSize: preset.sizeInPoints)
        guard let doc = TextPageRenderer.renderPDFDocument(from: blank, config: cfg) else { return }
        load(document: doc, url: nil, dirty: true)
    }

    // MARK: Saving (Atomic, Fearless Saving)

    func save() {
        guard let doc = document else { return }
        if let url = fileURL {
            write(document: doc, to: url)
        } else {
            saveAs()
        }
    }

    func saveAs() {
        guard let doc = document else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = fileURL?.lastPathComponent ?? "Documento.pdf"
        panel.prompt = "Salva"
        if panel.runModal() == .OK, let url = panel.url {
            write(document: doc, to: url)
        }
    }

    private func write(document doc: PDFDocument, to url: URL) {
        guard let data = doc.dataRepresentation() else {
            alertMessage = "Impossibile generare i dati del PDF per il salvataggio."
            return
        }
        do {
            try data.write(to: url, options: .atomic)
            self.fileURL = url
            self.fileSizeBytes = data.count
            self.isDirty = false
            showToast("Salvato in \(url.lastPathComponent)")
        } catch {
            alertMessage = "Salvataggio non riuscito: \(error.localizedDescription)"
        }
    }

    // MARK: Undo / Redo

    func recordUndo(actionName: String) {
        guard let doc = document, let data = doc.dataRepresentation() else { return }
        pushUndo(.fullSnapshot(actionName: actionName, data: data, pageIndex: currentPageIndex))
    }

    private func pushUndo(_ entry: UndoEntry) {
        undoStack.append(entry)
        if undoStack.count > maxUndoDepth { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func undo() {
        guard let entry = undoStack.popLast() else { return }
        switch entry {
        case .annotationsAdded(let name, let items):
            guard let doc = document else { return }
            for (pageIdx, ann) in items {
                doc.page(at: pageIdx)?.removeAnnotation(ann)
            }
            redoStack.append(.annotationsAdded(actionName: name, items: items))
            markAnnotationsMutated()
            showToast("Annullato: \(name)")

        case .annotationRemoved(let name, let pageIdx, let ann):
            guard let doc = document else { return }
            doc.page(at: pageIdx)?.addAnnotation(ann)
            redoStack.append(.annotationRemoved(actionName: name, pageIndex: pageIdx, annotation: ann))
            markAnnotationsMutated()
            showToast("Annullato: \(name)")

        case .annotationCommentChanged(let name, let pageIdx, let ann, let oldC, let newC):
            ann.contents = oldC
            redoStack.append(.annotationCommentChanged(actionName: name, pageIndex: pageIdx, annotation: ann, oldComment: oldC, newComment: newC))
            markAnnotationsMutated()
            showToast("Annullato: \(name)")

        case .pageRewritten(let name, let pageIdx, let beforeData, let afterData):
            if replaceSinglePage(at: pageIdx, withPageData: beforeData) {
                redoStack.append(.pageRewritten(actionName: name, pageIndex: pageIdx, beforePageData: beforeData, afterPageData: afterData))
                showToast("Annullato: \(name)")
            }

        case .fullSnapshot(let name, let data, let pageIdx):
            guard let currentDoc = document, let currentData = currentDoc.dataRepresentation() else { return }
            redoStack.append(.fullSnapshot(actionName: name, data: currentData, pageIndex: currentPageIndex))
            restoreSnapshot(data: data, pageIndex: pageIdx)
            showToast("Annullato: \(name)")
        }
    }

    func redo() {
        guard let entry = redoStack.popLast() else { return }
        switch entry {
        case .annotationsAdded(let name, let items):
            guard let doc = document else { return }
            for (pageIdx, ann) in items {
                doc.page(at: pageIdx)?.addAnnotation(ann)
            }
            undoStack.append(.annotationsAdded(actionName: name, items: items))
            markAnnotationsMutated()
            showToast("Ripristinato: \(name)")

        case .annotationRemoved(let name, let pageIdx, let ann):
            guard let doc = document else { return }
            doc.page(at: pageIdx)?.removeAnnotation(ann)
            undoStack.append(.annotationRemoved(actionName: name, pageIndex: pageIdx, annotation: ann))
            markAnnotationsMutated()
            showToast("Ripristinato: \(name)")

        case .annotationCommentChanged(let name, let pageIdx, let ann, let oldC, let newC):
            ann.contents = newC
            undoStack.append(.annotationCommentChanged(actionName: name, pageIndex: pageIdx, annotation: ann, oldComment: oldC, newComment: newC))
            markAnnotationsMutated()
            showToast("Ripristinato: \(name)")

        case .pageRewritten(let name, let pageIdx, let beforeData, let afterData):
            if replaceSinglePage(at: pageIdx, withPageData: afterData) {
                undoStack.append(.pageRewritten(actionName: name, pageIndex: pageIdx, beforePageData: beforeData, afterPageData: afterData))
                showToast("Ripristinato: \(name)")
            }

        case .fullSnapshot(let name, let data, let pageIdx):
            guard let currentDoc = document, let currentData = currentDoc.dataRepresentation() else { return }
            undoStack.append(.fullSnapshot(actionName: name, data: currentData, pageIndex: currentPageIndex))
            restoreSnapshot(data: data, pageIndex: pageIdx)
            showToast("Ripristinato: \(name)")
        }
    }

    private func restoreSnapshot(data: Data, pageIndex: Int) {
        guard let restored = PDFDocument(data: data) else { return }
        // Capture exact scroll origin & zoom before swapping document so vertical position never jumps.
        if let view = pdfView, let sv = findScrollView(in: view) {
            let origin = sv.contentView.bounds.origin
            pendingViewportRestore = (origin, view.scaleFactor, view.autoScales, (pendingViewportRestore?.id ?? 0) + 1)
        }
        self.document = restored
        self.currentPageIndex = min(pageIndex, max(0, restored.pageCount - 1))
        self.selectedPages = restored.pageCount > 0 ? [currentPageIndex] : []
        self.isDirty = true
        self.fileSizeBytes = data.count
        refreshAnnotations()
        revision += 1
    }

    func findScrollView(in view: NSView) -> NSScrollView? {
        for sub in view.subviews {
            if let sv = sub as? NSScrollView { return sv }
            if let nested = findScrollView(in: sub) { return nested }
        }
        return nil
    }

    func setDisplayLayout(_ mode: DisplayLayoutMode) {
        if viewMode != .reader { viewMode = .reader }
        displayLayout = mode
        if !mode.isContinuous {
            autoFitTrigger += 1
        }
    }

    // MARK: Navigation & Zoom

    func goToPage(_ index: Int) {
        guard let doc = document, doc.pageCount > 0 else { return }
        let clamped = min(max(0, index), doc.pageCount - 1)
        currentPageIndex = clamped
        jumpToPageRequest = (clamped, (jumpToPageRequest?.id ?? 0) + 1)
    }

    func jumpToAnnotation(_ item: AnnotationItem) {
        if viewMode != .reader { viewMode = .reader }
        currentPageIndex = item.pageIndex
        jumpToBoundsRequest = (item.pageIndex, item.bounds, (jumpToBoundsRequest?.id ?? 0) + 1)
    }

    func zoomIn() {
        let next = min(5.0, (zoomScale * 1.25 * 20).rounded() / 20)
        setZoom(next)
    }

    func zoomOut() {
        let next = max(0.25, (zoomScale / 1.25 * 20).rounded() / 20)
        setZoom(next)
    }

    func resetZoom() {
        setZoom(1.0)
    }

    func fitPage() {
        autoFitTrigger += 1
    }

    func setZoom(_ value: CGFloat) {
        zoomScale = value
        zoomCommand = (value, zoomCommand.id + 1)
    }

    // MARK: Page Manipulation (Rotate, Reorder, Duplicate, Delete, Merge)

    func rotatePages(_ indices: Set<Int>, by degrees: Int) {
        guard let doc = document, !indices.isEmpty else { return }
        recordUndo(actionName: "rotazione pagine")
        for idx in indices where idx >= 0 && idx < doc.pageCount {
            if let page = doc.page(at: idx) {
                page.rotation = (page.rotation + degrees + 360) % 360
            }
        }
        markMutated()
    }

    func rotateCurrentPage(by degrees: Int) {
        let targets = selectedPages.isEmpty ? Set([currentPageIndex]) : selectedPages
        rotatePages(targets, by: degrees)
    }

    func duplicatePages(_ indices: Set<Int>) {
        guard let doc = document, !indices.isEmpty else { return }
        recordUndo(actionName: "duplicazione pagine")
        let sorted = indices.sorted(by: >)
        for idx in sorted where idx >= 0 && idx < doc.pageCount {
            if let copy = doc.page(at: idx)?.copy() as? PDFPage {
                doc.insert(copy, at: idx + 1)
            }
        }
        markMutated()
    }

    func deletePages(_ indices: Set<Int>) {
        guard let doc = document, !indices.isEmpty else { return }
        guard indices.count < doc.pageCount else {
            alertMessage = "Non puoi eliminare tutte le pagine del documento. Deve restarne almeno una."
            return
        }
        recordUndo(actionName: "eliminazione pagine")
        for idx in indices.sorted(by: >) where idx >= 0 && idx < doc.pageCount {
            doc.removePage(at: idx)
        }
        currentPageIndex = min(currentPageIndex, max(0, doc.pageCount - 1))
        selectedPages = [currentPageIndex]
        markMutated()
        goToPage(currentPageIndex)
    }

    func movePage(from sourceIndex: Int, to destinationIndex: Int) {
        guard let doc = document,
              sourceIndex >= 0, sourceIndex < doc.pageCount,
              destinationIndex >= 0, destinationIndex < doc.pageCount,
              sourceIndex != destinationIndex,
              let page = doc.page(at: sourceIndex)
        else { return }
        recordUndo(actionName: "riordino pagine")
        doc.removePage(at: sourceIndex)
        doc.insert(page, at: destinationIndex)
        currentPageIndex = destinationIndex
        selectedPages = [destinationIndex]
        markMutated()
    }

    func mergePDFPanel() {
        guard document != nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Unisci"
        panel.message = "Seleziona uno o più PDF da accodare al documento corrente"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        mergePDFs(urls: panel.urls)
    }

    func mergePDFs(urls: [URL]) {
        guard let doc = document else { return }
        recordUndo(actionName: "unione PDF")
        var added = 0
        for url in urls {
            guard let other = PDFDocument(url: url) else { continue }
            for i in 0..<other.pageCount {
                if let page = other.page(at: i)?.copy() as? PDFPage {
                    doc.insert(page, at: doc.pageCount)
                    added += 1
                }
            }
        }
        if added > 0 {
            markMutated()
            showToast(added == 1 ? "Aggiunta 1 pagina" : "Aggiunte \(added) pagine")
        }
    }

    func insertBlankPage(after index: Int) {
        guard let doc = document else { return }
        recordUndo(actionName: "inserimento pagina bianca")
        let refSize = doc.page(at: max(0, min(index, doc.pageCount - 1)))?.bounds(for: .cropBox).size
            ?? PagePaperPreset.a4.sizeInPoints
        let blank = NSAttributedString(string: "")
        guard let rendered = TextPageRenderer.renderPDFDocument(
            from: blank,
            config: TextPageRenderer.PageConfig(pageSize: refSize)
        ), let page = rendered.page(at: 0)?.copy() as? PDFPage else { return }
        let insertAt = min(max(0, index + 1), doc.pageCount)
        doc.insert(page, at: insertAt)
        currentPageIndex = insertAt
        selectedPages = [insertAt]
        markMutated()
        goToPage(insertAt)
    }

    // MARK: Markup & Annotations

    func highlightCurrentSelection(kind: MarkupKind = .highlight, tone: HighlightTone? = nil) {
        guard let doc = document, let view = pdfView, let selection = view.currentSelection,
              let text = selection.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            showToast("Seleziona del testo nel PDF per evidenziarlo")
            return
        }
        let created = PDFMarkupEngine.addMarkup(to: selection, kind: kind, tone: tone ?? highlightTone)
        let pairs: [(Int, PDFAnnotation)] = created.compactMap { ann in
            guard let page = ann.page else { return nil }
            let idx = doc.index(for: page)
            return idx != NSNotFound ? (idx, ann) : nil
        }
        if !pairs.isEmpty {
            pushUndo(.annotationsAdded(actionName: kind.rawValue.lowercased(), items: pairs))
        }
        view.clearSelection()
        markAnnotationsMutated()
    }

    func addAreaHighlight(on page: PDFPage, bounds: CGRect) {
        guard let doc = document else { return }
        let ann = PDFMarkupEngine.addAreaHighlight(on: page, bounds: bounds, tone: highlightTone)
        let idx = doc.index(for: page)
        if idx != NSNotFound {
            pushUndo(.annotationsAdded(actionName: "evidenziatura area", items: [(idx, ann)]))
        }
        markAnnotationsMutated()
    }

    /// Replaces a single page in-place while preserving exact vertical/horizontal scroll position and zoom.
    @discardableResult
    private func replaceSinglePage(at pageIdx: Int, withPageData pageData: Data) -> Bool {
        guard let doc = document,
              pageIdx >= 0, pageIdx < doc.pageCount,
              let holder = PDFDocument(data: pageData),
              let replacement = holder.page(at: 0)?.copy() as? PDFPage
        else { return false }

        if let view = pdfView, let sv = findScrollView(in: view) {
            let origin = sv.contentView.bounds.origin
            pendingViewportRestore = (origin, view.scaleFactor, view.autoScales, (pendingViewportRestore?.id ?? 0) + 1)
        }

        doc.removePage(at: pageIdx)
        doc.insert(replacement, at: pageIdx)
        markMutated()
        return true
    }

    /// Commits a pure-vector PDF text edit preserving the exact original font, size, box, leading, and alignment.
    func commitInlineTextEdit(
        on page: PDFPage,
        originalBlock: PDFTextBlock?,
        originalBounds: CGRect,
        newText: String,
        font: CTFont,
        lineHeight: CGFloat,
        textColor: NSColor,
        backgroundColor: NSColor,
        alignment: NSTextAlignment
    ) {
        guard let doc = document else { return }
        let pageIdx = doc.index(for: page)
        guard pageIdx != NSNotFound else { return }

        // No-op when empty space was left empty, or an existing block was untouched.
        if originalBlock == nil && newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return
        }
        if let orig = originalBlock,
           orig.text == newText,
           abs(CTFontGetSize(orig.font) - CTFontGetSize(font)) < 0.15,
           (CTFontCopyPostScriptName(orig.font) as String) == (CTFontCopyPostScriptName(font) as String),
           orig.alignment == alignment {
            return
        }

        // Snapshot ONLY the single original page for instant, lightweight Undo.
        let beforeHolder = PDFDocument()
        if let copy = page.copy() as? PDFPage { beforeHolder.insert(copy, at: 0) }
        guard let beforeData = beforeHolder.dataRepresentation() else { return }

        guard let rewritten = PDFTextEditEngine.rewritePageWithTextEdit(
            page: page,
            originalBounds: originalBounds,
            newText: newText,
            font: font,
            lineHeight: lineHeight,
            textColor: textColor,
            backgroundColor: backgroundColor,
            alignment: alignment
        ) else { return }

        // Preserve exact scroll origin & zoom across the 1-page swap!
        if let view = pdfView, let sv = findScrollView(in: view) {
            let origin = sv.contentView.bounds.origin
            pendingViewportRestore = (origin, view.scaleFactor, view.autoScales, (pendingViewportRestore?.id ?? 0) + 1)
        }

        doc.removePage(at: pageIdx)
        doc.insert(rewritten.page, at: pageIdx)

        let afterHolder = PDFDocument()
        if let copy = rewritten.page.copy() as? PDFPage { afterHolder.insert(copy, at: 0) }
        if let afterData = afterHolder.dataRepresentation() {
            pushUndo(.pageRewritten(
                actionName: originalBlock == nil ? "inserimento testo" : "modifica testo",
                pageIndex: pageIdx,
                beforePageData: beforeData,
                afterPageData: afterData
            ))
        }
        markMutated()
    }

    func addFreeText(on page: PDFPage, at point: CGPoint, text: String, fontSize: CGFloat = 13) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let doc = document else { return }
        let ann = PDFMarkupEngine.addFreeText(on: page, at: point, text: trimmed, fontSize: fontSize)
        let idx = doc.index(for: page)
        if idx != NSNotFound {
            pushUndo(.annotationsAdded(actionName: "inserimento testo", items: [(idx, ann)]))
        }
        markAnnotationsMutated()
    }

    func addStickyNote(on page: PDFPage, at point: CGPoint, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let doc = document else { return }
        let ann = PDFMarkupEngine.addStickyNote(on: page, at: point, text: trimmed, tone: highlightTone)
        let idx = doc.index(for: page)
        if idx != NSNotFound {
            pushUndo(.annotationsAdded(actionName: "aggiunta nota", items: [(idx, ann)]))
        }
        markAnnotationsMutated()
    }

    func updateAnnotationComment(_ item: AnnotationItem, newComment: String) {
        guard let page = document?.page(at: item.pageIndex),
              item.annotationIndex < page.annotations.count
        else { return }
        let ann = page.annotations[item.annotationIndex]
        let oldComment = ann.contents
        ann.contents = newComment
        pushUndo(.annotationCommentChanged(
            actionName: "modifica nota",
            pageIndex: item.pageIndex,
            annotation: ann,
            oldComment: oldComment,
            newComment: newComment
        ))
        markAnnotationsMutated()
    }

    func deleteAnnotation(_ item: AnnotationItem) {
        guard let page = document?.page(at: item.pageIndex),
              item.annotationIndex < page.annotations.count
        else { return }
        let target = page.annotations[item.annotationIndex]
        page.removeAnnotation(target)
        pushUndo(.annotationRemoved(actionName: "rimozione annotazione", pageIndex: item.pageIndex, annotation: target))
        markAnnotationsMutated()
    }

    func refreshAnnotations() {
        guard let doc = document else {
            annotations = []
            return
        }
        annotations = PDFMarkupEngine.listAnnotations(in: doc)
    }

    // MARK: Replace document payload (after Compress / Resize)

    func replaceDocumentData(_ newData: Data, actionName: String, toast: String) {
        guard let newDoc = PDFDocument(data: newData) else { return }
        recordUndo(actionName: actionName)
        self.document = newDoc
        self.currentPageIndex = min(currentPageIndex, max(0, newDoc.pageCount - 1))
        self.selectedPages = newDoc.pageCount > 0 ? [currentPageIndex] : []
        self.fileSizeBytes = newData.count
        self.isDirty = true
        refreshAnnotations()
        revision += 1
        goToPage(currentPageIndex)
        showToast(toast)
    }

    /// Inserts rendered pages from the built-in text editor at `insertIndex` (or creates a new document if none open).
    func insertRenderedPages(from renderedDoc: PDFDocument, at insertIndex: Int) {
        guard renderedDoc.pageCount > 0 else { return }
        if let doc = document {
            recordUndo(actionName: "inserimento pagine di testo")
            let target = min(max(0, insertIndex), doc.pageCount)
            for i in 0..<renderedDoc.pageCount {
                if let page = renderedDoc.page(at: i)?.copy() as? PDFPage {
                    doc.insert(page, at: target + i)
                }
            }
            currentPageIndex = target
            selectedPages = Set(target..<(target + renderedDoc.pageCount))
            markMutated()
            goToPage(target)
            let count = renderedDoc.pageCount
            showToast(count == 1 ? "Inserita 1 pagina" : "Inserite \(count) pagine")
        } else {
            load(document: renderedDoc, url: nil, dirty: true)
            showToast("Creato nuovo PDF")
        }
    }

    // MARK: Search

    func showFind() {
        guard document != nil else { return }
        if viewMode != .reader { viewMode = .reader }
        withAnimation(Motion.active) { findVisible = true }
    }

    func hideFind() {
        withAnimation(Motion.active) { findVisible = false }
        searchMatches = []
        currentMatchIndex = 0
        pdfView?.highlightedSelections = nil
    }

    func performSearch(_ query: String) {
        searchQuery = query
        guard let doc = document else { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchMatches = []
            currentMatchIndex = 0
            pdfView?.highlightedSelections = nil
            return
        }
        let matches = doc.findString(trimmed, withOptions: [.caseInsensitive, .diacriticInsensitive])
        searchMatches = matches
        currentMatchIndex = 0
        pdfView?.highlightedSelections = matches
        if let first = matches.first {
            focusSearchMatch(first)
        }
    }

    func nextSearchMatch() {
        guard !searchMatches.isEmpty else { return }
        currentMatchIndex = (currentMatchIndex + 1) % searchMatches.count
        focusSearchMatch(searchMatches[currentMatchIndex])
    }

    func previousSearchMatch() {
        guard !searchMatches.isEmpty else { return }
        currentMatchIndex = (currentMatchIndex - 1 + searchMatches.count) % searchMatches.count
        focusSearchMatch(searchMatches[currentMatchIndex])
    }

    private func focusSearchMatch(_ selection: PDFSelection) {
        pdfView?.setCurrentSelection(selection, animate: true)
        pdfView?.go(to: selection)
        if let page = selection.pages.first, let idx = document?.index(for: page), idx != NSNotFound {
            currentPageIndex = idx
        }
    }

    // MARK: Metadata

    func updateMetadata(title: String, author: String, subject: String, keywords: String) {
        guard let doc = document else { return }
        recordUndo(actionName: "modifica metadati")
        var attrs = doc.documentAttributes ?? [:]
        attrs[PDFDocumentAttribute.titleAttribute] = title
        attrs[PDFDocumentAttribute.authorAttribute] = author
        attrs[PDFDocumentAttribute.subjectAttribute] = subject
        let kwList = keywords.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        attrs[PDFDocumentAttribute.keywordsAttribute] = kwList
        doc.documentAttributes = attrs
        markMutated()
        showToast("Metadati aggiornati")
    }

    // MARK: Print & Reveal

    func printDocument() {
        guard let doc = document else { return }
        let printInfo = NSPrintInfo.shared
        printInfo.horizontalPagination = .fit
        printInfo.verticalPagination = .fit
        if let op = doc.printOperation(for: printInfo, scalingMode: .pageScaleToFit, autoRotate: true) {
            op.showsPrintPanel = true
            op.showsProgressPanel = true
            op.run()
        }
    }

    func revealInFinder() {
        guard let url = fileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: Helpers

    func markMutated() {
        isDirty = true
        refreshFileSize()
        refreshAnnotations()
        revision += 1
    }

    /// Lightweight mutation for in-place annotation changes: refreshes annotations list & repaints canvas
    /// without relayouting the PDFDocument or shifting vertical scroll position.
    func markAnnotationsMutated() {
        isDirty = true
        refreshAnnotations()
        annotationRevision += 1
    }

    func refreshFileSize() {
        if let url = fileURL, !isDirty,
           let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? Int {
            fileSizeBytes = size
        } else if let data = document?.dataRepresentation() {
            fileSizeBytes = data.count
        } else {
            fileSizeBytes = 0
        }
    }

    func showToast(_ message: String) {
        withAnimation(Motion.active) { toastMessage = message }
        let captured = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.8))
            if self.toastMessage == captured {
                withAnimation(Motion.active) { self.toastMessage = nil }
            }
        }
    }
}
