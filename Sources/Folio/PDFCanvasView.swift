import AppKit
import FolioCore
import PDFKit
import SwiftUI

/// Interactive PDFView wrapper supporting direct highlighting, area highlighting,
/// live inline PDF text editing (PdfCraft-style), sticky notes, custom context menu,
/// overlay scrollbars, and viewport-preserving undo/redo.
struct PDFCanvasView: NSViewRepresentable {
    @Bindable var store: DocumentStore

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store)
    }

    func makeNSView(context: Context) -> FolioPDFView {
        let view = FolioPDFView()
        view.autoScales = true
        view.displaysPageBreaks = true
        view.pageBreakMargins = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        view.backgroundColor = .folioCanvas
        view.displayMode = store.displayLayout.pdfDisplayMode
        view.displaysAsBook = store.displaysAsBook
        view.document = store.document
        view.store = store

        store.pdfView = view
        context.coordinator.attach(to: view)
        enforceOverlayScrollbars(in: view)
        return view
    }

    func updateNSView(_ view: FolioPDFView, context: Context) {
        view.store = store
        store.pdfView = view

        if view.document !== store.document {
            view.dismissInlineEditor(commit: false)
            view.invalidateTextBlocksCache()
            let restore = store.pendingViewportRestore
            let isRestoringViewport = (restore != nil && restore?.id != context.coordinator.lastViewportRestoreID)
            view.document = store.document

            if let restore, isRestoringViewport {
                context.coordinator.lastViewportRestoreID = restore.id
                view.autoScales = restore.autoScales
                if !restore.autoScales {
                    view.scaleFactor = restore.scale
                }
                view.layoutDocumentView()
                if let sv = store.findScrollView(in: view) {
                    sv.contentView.setBoundsOrigin(restore.origin)
                    sv.reflectScrolledClipView(sv.contentView)
                }
            } else if let doc = store.document, store.currentPageIndex < doc.pageCount,
                      let page = doc.page(at: store.currentPageIndex) {
                view.go(to: page)
            }
        }

        if context.coordinator.lastTool != store.activeTool {
            context.coordinator.lastTool = store.activeTool
            if store.activeTool != .freeText {
                view.dismissInlineEditor(commit: true)
            }
            view.needsDisplay = true
        }

        if view.displayMode != store.displayLayout.pdfDisplayMode {
            view.dismissInlineEditor(commit: true)
            view.displayMode = store.displayLayout.pdfDisplayMode
        }

        if view.displaysAsBook != store.displaysAsBook {
            view.displaysAsBook = store.displaysAsBook
        }

        if context.coordinator.lastRevision != store.revision {
            context.coordinator.lastRevision = store.revision
            view.invalidateTextBlocksCache()
            if let restore = store.pendingViewportRestore, restore.id != context.coordinator.lastViewportRestoreID {
                context.coordinator.lastViewportRestoreID = restore.id
                view.layoutDocumentView()
                if let sv = store.findScrollView(in: view) {
                    sv.contentView.setBoundsOrigin(restore.origin)
                    sv.reflectScrolledClipView(sv.contentView)
                }
            } else {
                view.layoutDocumentView()
            }
            view.needsDisplay = true
        }

        if context.coordinator.lastAnnotationRevision != store.annotationRevision {
            context.coordinator.lastAnnotationRevision = store.annotationRevision
            view.invalidateTextBlocksCache()
            // Repaint in-place without calling layoutDocumentView(), so vertical scroll never moves!
            view.needsDisplay = true
            view.documentView?.needsDisplay = true
        }

        if context.coordinator.lastAutoFit != store.autoFitTrigger {
            context.coordinator.lastAutoFit = store.autoFitTrigger
            view.autoScales = true
            let scale = view.scaleFactor
            if abs(store.zoomScale - scale) > 0.01 {
                DispatchQueue.main.async { store.zoomScale = scale }
            }
            view.repositionInlineEditor()
        }

        if context.coordinator.lastZoomID != store.zoomCommand.id {
            context.coordinator.lastZoomID = store.zoomCommand.id
            view.autoScales = false
            view.scaleFactor = store.zoomCommand.scale
            view.repositionInlineEditor()
        }

        if let req = store.jumpToPageRequest, req.id != context.coordinator.lastJumpPageID {
            context.coordinator.lastJumpPageID = req.id
            view.dismissInlineEditor(commit: true)
            if let page = view.document?.page(at: req.index) {
                view.go(to: page)
            }
        }

        if let req = store.jumpToBoundsRequest, req.id != context.coordinator.lastJumpBoundsID {
            context.coordinator.lastJumpBoundsID = req.id
            view.dismissInlineEditor(commit: true)
            if let page = view.document?.page(at: req.pageIndex) {
                view.go(to: PDFDestination(page: page, at: CGPoint(x: req.bounds.minX, y: req.bounds.maxY + 40)))
            }
        }

        enforceOverlayScrollbars(in: view)
    }

    private func enforceOverlayScrollbars(in view: NSView) {
        for sub in view.subviews {
            if let sv = sub as? NSScrollView {
                if sv.scrollerStyle != .overlay { sv.scrollerStyle = .overlay }
                sv.autohidesScrollers = true
                sv.borderType = .noBorder
            } else {
                enforceOverlayScrollbars(in: sub)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        let store: DocumentStore
        var lastRevision: Int = -1
        var lastAnnotationRevision: Int = -1
        var lastViewportRestoreID: Int = 0
        var lastTool: ActiveTool = .pointer
        var lastAutoFit: Int = -1
        var lastZoomID: Int = 0
        var lastJumpPageID: Int = 0
        var lastJumpBoundsID: Int = 0
        private var tokens: [NSObjectProtocol] = []

        init(store: DocumentStore) {
            self.store = store
        }

        @MainActor
        func attach(to pdfView: FolioPDFView) {
            let nc = NotificationCenter.default
            tokens.append(nc.addObserver(forName: .PDFViewPageChanged, object: pdfView, queue: .main) { [weak self, weak pdfView] _ in
                MainActor.assumeIsolated {
                    guard let self, let pdfView, let page = pdfView.currentPage,
                          let idx = pdfView.document?.index(for: page), idx != NSNotFound
                    else { return }
                    if self.store.currentPageIndex != idx {
                        self.store.currentPageIndex = idx
                        if self.store.selectedPages.count <= 1 {
                            self.store.selectedPages = [idx]
                        }
                    }
                    pdfView.repositionInlineEditor()
                }
            })
            tokens.append(nc.addObserver(forName: .PDFViewScaleChanged, object: pdfView, queue: .main) { [weak self, weak pdfView] _ in
                MainActor.assumeIsolated {
                    guard let self, let pdfView else { return }
                    let s = pdfView.scaleFactor
                    if abs(self.store.zoomScale - s) > 0.01 {
                        self.store.zoomScale = s
                    }
                    pdfView.repositionInlineEditor()
                }
            })
            if let sv = store.findScrollView(in: pdfView) {
                sv.contentView.postsBoundsChangedNotifications = true
                tokens.append(nc.addObserver(forName: NSView.boundsDidChangeNotification, object: sv.contentView, queue: .main) { [weak pdfView] _ in
                    MainActor.assumeIsolated {
                        pdfView?.repositionInlineEditor()
                    }
                })
            }
        }

        deinit {
            tokens.forEach(NotificationCenter.default.removeObserver)
        }
    }
}

/// Custom PDFView subclass adding PdfCraft-like direct editing interactions:
/// - In-place editing of existing PDF text blocks (click any paragraph to edit directly on the page!)
/// - Auto-highlighting on text selection when a markup tool is active
/// - Dragging rectangular area highlights (for scanned PDFs)
/// - Sticky notes & rich context menu.
final class FolioPDFView: PDFView {
    weak var store: DocumentStore?

    private var areaDragStartView: NSPoint?
    private var areaDragCurrentView: NSPoint?
    private weak var areaDragPage: PDFPage?

    // Cached detected text blocks per page index for fast 60 fps hover/click in text-edit mode.
    private var blocksCache: [Int: [PDFTextBlock]] = [:]
    private var hoveredBlockID: String?
    private var trackingArea: NSTrackingArea?

    // Active inline text editing session (directly overlaid on the clicked PDF paragraph).
    private var activeEditor: InlineTextEditSession?

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    func invalidateTextBlocksCache() {
        blocksCache.removeAll()
        hoveredBlockID = nil
    }

    private func textBlocks(for page: PDFPage) -> [PDFTextBlock] {
        guard let doc = document else { return [] }
        let idx = doc.index(for: page)
        guard idx != NSNotFound else { return [] }
        if let cached = blocksCache[idx] { return cached }
        let extracted = PDFTextEditEngine.extractTextBlocks(on: page)
        blocksCache[idx] = extracted
        return extracted
    }

    // MARK: Mouse Hover & Click Handling

    override func mouseMoved(with event: NSEvent) {
        guard let store, store.activeTool == .freeText, activeEditor == nil else {
            if hoveredBlockID != nil {
                hoveredBlockID = nil
                needsDisplay = true
            }
            super.mouseMoved(with: event)
            return
        }

        let loc = convert(event.locationInWindow, from: nil)
        if let page = page(for: loc, nearest: false) {
            let pagePt = convert(loc, to: page)
            let blocks = textBlocks(for: page)
            let hit = PDFTextEditEngine.block(at: pagePt, in: blocks)
            let nextID = hit?.id
            if nextID != hoveredBlockID {
                hoveredBlockID = nextID
                needsDisplay = true
            }
            NSCursor.iBeam.set()
            return
        }

        if hoveredBlockID != nil {
            hoveredBlockID = nil
            needsDisplay = true
        }
        super.mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredBlockID != nil {
            hoveredBlockID = nil
            needsDisplay = true
        }
        super.mouseExited(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        guard let store else {
            super.mouseDown(with: event)
            return
        }
        let loc = convert(event.locationInWindow, from: nil)

        // If an inline text editor is open and user clicked outside it, commit & close cleanly!
        if let editor = activeEditor {
            if !editor.containsViewPoint(loc) {
                dismissInlineEditor(commit: true)
            } else {
                super.mouseDown(with: event)
                return
            }
        }

        switch store.activeTool {
        case .areaHighlight:
            if let page = page(for: loc, nearest: false) {
                areaDragStartView = loc
                areaDragCurrentView = loc
                areaDragPage = page
                needsDisplay = true
                return
            }

        case .freeText:
            if let page = page(for: loc, nearest: false) {
                let pagePoint = convert(loc, to: page)
                let blocks = textBlocks(for: page)
                if let hitBlock = PDFTextEditEngine.block(at: pagePoint, in: blocks) {
                    beginInlineEdit(on: page, block: hitBlock, newPoint: nil)
                } else {
                    beginInlineEdit(on: page, block: nil, newPoint: pagePoint)
                }
                return
            }

        case .stickyNote:
            if let page = page(for: loc, nearest: false) {
                let pagePoint = convert(loc, to: page)
                promptForText(title: "Nuova nota adesiva", placeholder: "Scrivi il commento della nota…") { [weak self] text in
                    guard let self, let store = self.store else { return }
                    store.addStickyNote(on: page, at: pagePoint, text: text)
                    store.activeTool = .pointer
                    self.needsDisplay = true
                }
                return
            }

        default:
            break
        }

        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if areaDragStartView != nil {
            areaDragCurrentView = convert(event.locationInWindow, from: nil)
            needsDisplay = true
            return
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if let start = areaDragStartView, let end = areaDragCurrentView, let page = areaDragPage {
            areaDragStartView = nil
            areaDragCurrentView = nil
            areaDragPage = nil
            needsDisplay = true

            let p1 = convert(start, to: page)
            let p2 = convert(end, to: page)
            let rect = CGRect(
                x: min(p1.x, p2.x),
                y: min(p1.y, p2.y),
                width: abs(p2.x - p1.x),
                height: abs(p2.y - p1.y)
            )
            if rect.width >= 6 && rect.height >= 6 {
                store?.addAreaHighlight(on: page, bounds: rect)
            }
            return
        }

        super.mouseUp(with: event)

        guard let store else { return }
        switch store.activeTool {
        case .highlight:
            applySelectionMarkupIfPresent(.highlight)
        case .underline:
            applySelectionMarkupIfPresent(.underline)
        case .strikeOut:
            applySelectionMarkupIfPresent(.strikeOut)
        default:
            break
        }
    }

    // MARK: Inline PDF Text Editor Lifecycle

    private func beginInlineEdit(on page: PDFPage, block: PDFTextBlock?, newPoint: CGPoint?) {
        dismissInlineEditor(commit: true)

        let pageBounds = page.bounds(for: .cropBox)
        let targetBounds: CGRect
        let initialText: String
        let initialFont: CTFont
        let fontLabel: String
        let initialLineHeight: CGFloat
        let initialColor: NSColor
        let initialAlignment: NSTextAlignment
        let backgroundColor: NSColor
        var resolvedBlock: PDFTextBlock? = block

        if let rawBlock = block {
            // Calibrate exact embedded CGFont + optical stroke-weight/width match for the clicked block!
            let calibrated = PDFTextEditEngine.calibrateTypography(for: rawBlock, on: page)
            resolvedBlock = calibrated
            targetBounds = calibrated.bounds
            initialText = calibrated.text
            initialFont = calibrated.font
            fontLabel = calibrated.displayFontName
            initialLineHeight = calibrated.lineHeight
            initialColor = calibrated.textColor
            initialAlignment = calibrated.alignment
            backgroundColor = PDFTextEditEngine.sampleBackgroundColor(on: page, around: calibrated.bounds)
        } else {
            let pt = newPoint ?? CGPoint(x: pageBounds.midX - 100, y: pageBounds.midY)
            let w: CGFloat = min(220, max(120, pageBounds.maxX - pt.x - 16))
            let h: CGFloat = 22
            targetBounds = CGRect(
                x: max(pageBounds.minX + 8, min(pt.x, pageBounds.maxX - w - 8)),
                y: max(pageBounds.minY + 8, min(pt.y - h / 2, pageBounds.maxY - h - 8)),
                width: w,
                height: h
            )
            initialText = ""
            let fallback = NSFont(name: "HelveticaNeue", size: 11) ?? NSFont.systemFont(ofSize: 11)
            initialFont = fallback as CTFont
            fontLabel = "Helvetica Neue"
            initialLineHeight = 14
            initialColor = NSColor(calibratedWhite: 0.1, alpha: 1)
            initialAlignment = .left
            backgroundColor = PDFTextEditEngine.sampleBackgroundColor(on: page, around: targetBounds)
        }

        let session = InlineTextEditSession(
            pdfView: self,
            page: page,
            originalBlock: resolvedBlock,
            originalBounds: targetBounds,
            initialText: initialText,
            font: initialFont,
            fontLabel: fontLabel,
            lineHeight: initialLineHeight,
            textColor: initialColor,
            backgroundColor: backgroundColor,
            alignment: initialAlignment,
            onCommit: { [weak self] session in
                guard let self else { return }
                self.store?.commitInlineTextEdit(
                    on: session.page,
                    originalBlock: session.originalBlock,
                    originalBounds: session.originalBounds,
                    newText: session.currentText,
                    font: session.currentFont,
                    lineHeight: session.currentLineHeight,
                    textColor: session.textColor,
                    backgroundColor: session.backgroundColor,
                    alignment: session.alignment
                )
                self.teardownInlineEditor()
            },
            onCancel: { [weak self] in
                self?.teardownInlineEditor()
            },
            onErase: { [weak self] session in
                guard let self else { return }
                self.store?.commitInlineTextEdit(
                    on: session.page,
                    originalBlock: session.originalBlock,
                    originalBounds: session.originalBounds,
                    newText: "",
                    font: session.currentFont,
                    lineHeight: session.currentLineHeight,
                    textColor: session.textColor,
                    backgroundColor: session.backgroundColor,
                    alignment: session.alignment
                )
                self.teardownInlineEditor()
            }
        )

        activeEditor = session
        session.install(in: self)
        hoveredBlockID = nil
        needsDisplay = true
    }

    func dismissInlineEditor(commit: Bool) {
        guard let session = activeEditor else { return }
        if commit {
            session.triggerCommit()
        } else {
            teardownInlineEditor()
        }
    }

    private func teardownInlineEditor() {
        activeEditor?.removeFromSuperview()
        activeEditor = nil
        invalidateTextBlocksCache()
        needsDisplay = true
        window?.makeFirstResponder(self)
    }

    func repositionInlineEditor() {
        activeEditor?.updateLayout(in: self)
    }

    // MARK: Drawing Overlays (Detected Text Blocks + Area Highlight Drag)

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        // Draw subtle Reeder outlines around detected text blocks while in Modifica testo mode.
        if let store, store.activeTool == .freeText {
            if let editing = activeEditor {
                // Highlight the exact target footprint on the PDF page behind the editor card.
                let targetRect = convert(editing.originalBounds.insetBy(dx: -2, dy: -2), from: editing.page)
                if targetRect.intersects(dirtyRect) {
                    let path = NSBezierPath(roundedRect: targetRect, xRadius: 3, yRadius: 3)
                    NSColor.labelColor.withAlphaComponent(0.08).setFill()
                    path.fill()
                    NSColor.labelColor.withAlphaComponent(0.45).setStroke()
                    path.lineWidth = 1.25
                    path.stroke()
                }
            } else {
                for page in visiblePages {
                    let blocks = textBlocks(for: page)
                    for block in blocks {
                        let viewRect = convert(block.bounds.insetBy(dx: -1.5, dy: -1.5), from: page)
                        guard viewRect.intersects(dirtyRect) else { continue }

                        let isHovered = (block.id == hoveredBlockID)
                        let path = NSBezierPath(roundedRect: viewRect, xRadius: 2.5, yRadius: 2.5)
                        if isHovered {
                            NSColor.labelColor.withAlphaComponent(0.07).setFill()
                            path.fill()
                            NSColor.labelColor.withAlphaComponent(0.55).setStroke()
                            path.lineWidth = 1.25
                            path.stroke()
                        } else {
                            NSColor.labelColor.withAlphaComponent(0.18).setStroke()
                            path.lineWidth = 0.75
                            let dash: [CGFloat] = [3, 2.5]
                            path.setLineDash(dash, count: 2, phase: 0)
                            path.stroke()
                        }
                    }
                }
            }
        }

        if let start = areaDragStartView, let end = areaDragCurrentView {
            let rect = NSRect(
                x: min(start.x, end.x),
                y: min(start.y, end.y),
                width: abs(end.x - start.x),
                height: abs(end.y - start.y)
            )
            let tone = store?.highlightTone ?? .yellow
            tone.annotationNSColor.withAlphaComponent(0.35).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
            NSColor.labelColor.withAlphaComponent(0.35).setStroke()
            let border = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
            border.lineWidth = 1
            border.stroke()
        }
    }

    // MARK: Context Menu

    override func menu(for event: NSEvent) -> NSMenu? {
        guard store != nil else { return super.menu(for: event) }
        let menu = NSMenu(title: "PDFs")

        let hasSelection = (currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        if hasSelection {
            let hlMenu = NSMenu(title: "Evidenzia")
            for tone in HighlightTone.allCases {
                let item = NSMenuItem(title: tone.rawValue, action: #selector(contextHighlightTone(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = tone.rawValue
                hlMenu.addItem(item)
            }
            let hlItem = NSMenuItem(title: "Evidenzia", action: #selector(contextHighlightDefault), keyEquivalent: "")
            hlItem.target = self
            hlItem.submenu = hlMenu
            menu.addItem(hlItem)

            let ul = NSMenuItem(title: "Sottolinea", action: #selector(contextUnderline), keyEquivalent: "")
            ul.target = self
            menu.addItem(ul)

            let st = NSMenuItem(title: "Barra", action: #selector(contextStrikeOut), keyEquivalent: "")
            st.target = self
            menu.addItem(st)

            let copyItem = NSMenuItem(title: "Copia testo", action: #selector(PDFView.copy(_:)), keyEquivalent: "")
            copyItem.target = self
            menu.addItem(copyItem)
            menu.addItem(.separator())
        }

        let editTextItem = NSMenuItem(title: "Modifica testo del PDF", action: #selector(contextToggleEditText), keyEquivalent: "")
        editTextItem.target = self
        menu.addItem(editTextItem)

        let insertText = NSMenuItem(title: "Inserisci pagina con editor di testo…", action: #selector(contextOpenTextEditor), keyEquivalent: "")
        insertText.target = self
        menu.addItem(insertText)

        let extractItem = NSMenuItem(title: "Estrai pagine…", action: #selector(contextOpenExtract), keyEquivalent: "")
        extractItem.target = self
        menu.addItem(extractItem)

        let resizeItem = NSMenuItem(title: "Ridimensiona pagine…", action: #selector(contextOpenResize), keyEquivalent: "")
        resizeItem.target = self
        menu.addItem(resizeItem)

        let compressItem = NSMenuItem(title: "Comprimi PDF…", action: #selector(contextOpenCompress), keyEquivalent: "")
        compressItem.target = self
        menu.addItem(compressItem)

        menu.addItem(.separator())

        let rotR = NSMenuItem(title: "Ruota pagina a destra", action: #selector(contextRotateRight), keyEquivalent: "")
        rotR.target = self
        menu.addItem(rotR)

        let rotL = NSMenuItem(title: "Ruota pagina a sinistra", action: #selector(contextRotateLeft), keyEquivalent: "")
        rotL.target = self
        menu.addItem(rotL)

        return menu
    }

    private func applySelectionMarkupIfPresent(_ kind: MarkupKind) {
        guard let sel = currentSelection,
              let str = sel.string, !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        store?.highlightCurrentSelection(kind: kind)
    }

    @objc private func contextHighlightDefault() { store?.highlightCurrentSelection(kind: .highlight) }
    @objc private func contextHighlightTone(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let tone = HighlightTone(rawValue: raw) else { return }
        store?.highlightTone = tone
        store?.highlightCurrentSelection(kind: .highlight, tone: tone)
    }
    @objc private func contextUnderline() { store?.highlightCurrentSelection(kind: .underline) }
    @objc private func contextStrikeOut() { store?.highlightCurrentSelection(kind: .strikeOut) }
    @objc private func contextToggleEditText() { store?.activeTool = .freeText }
    @objc private func contextOpenTextEditor() { store?.activeModal = .textEditor }
    @objc private func contextOpenExtract() { store?.activeModal = .extract }
    @objc private func contextOpenResize() { store?.activeModal = .resize }
    @objc private func contextOpenCompress() { store?.activeModal = .compress }
    @objc private func contextRotateRight() { store?.rotateCurrentPage(by: 90) }
    @objc private func contextRotateLeft() { store?.rotateCurrentPage(by: -90) }

    private func promptForText(title: String, placeholder: String, onCommit: @escaping (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: "Inserisci")
        alert.addButton(withTitle: "Annulla")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 64))
        field.placeholderString = placeholder
        field.usesSingleLineMode = false
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        if alert.runModal() == .alertFirstButtonReturn {
            let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { onCommit(value) }
        }
    }
}

// MARK: - 1:1 Exact-Box Inline PDF Text Editor + Floating Reeder Mini-Bar

@MainActor
private final class InlineTextEditSession: NSObject, NSTextViewDelegate {
    let page: PDFPage
    let originalBlock: PDFTextBlock?
    let originalBounds: CGRect
    var currentFont: CTFont
    let fontLabel: String
    var currentLineHeight: CGFloat
    let textColor: NSColor
    let backgroundColor: NSColor
    var alignment: NSTextAlignment

    private weak var pdfView: FolioPDFView?
    private let onCommit: (InlineTextEditSession) -> Void
    private let onCancel: () -> Void
    private let onErase: (InlineTextEditSession) -> Void
    private var finished = false

    /// Exact 1:1 editor box placed pixel-for-pixel over the clicked PDF text block.
    private let boxView = NSView()
    private let textView = InlinePDFTextView()

    /// Compact floating Reeder mini-bar hovering cleanly above the text box (never covering the text).
    private let toolbarView = NSView()
    private let fontInfoLabel = NSTextField(labelWithString: "")
    private var boldBtn: NSButton!
    private var italicBtn: NSButton!
    private var alignLBtn: NSButton!
    private var alignCBtn: NSButton!
    private var alignRBtn: NSButton!
    private var alignJBtn: NSButton!

    var currentText: String { textView.string }

    init(
        pdfView: FolioPDFView,
        page: PDFPage,
        originalBlock: PDFTextBlock?,
        originalBounds: CGRect,
        initialText: String,
        font: CTFont,
        fontLabel: String,
        lineHeight: CGFloat,
        textColor: NSColor,
        backgroundColor: NSColor,
        alignment: NSTextAlignment,
        onCommit: @escaping (InlineTextEditSession) -> Void,
        onCancel: @escaping () -> Void,
        onErase: @escaping (InlineTextEditSession) -> Void
    ) {
        self.pdfView = pdfView
        self.page = page
        self.originalBlock = originalBlock
        self.originalBounds = originalBounds
        self.currentFont = font
        self.fontLabel = fontLabel
        self.currentLineHeight = lineHeight
        self.textColor = textColor
        self.backgroundColor = backgroundColor
        self.alignment = alignment
        self.onCommit = onCommit
        self.onCancel = onCancel
        self.onErase = onErase
        super.init()

        setupExactBox(initialText: initialText)
        setupFloatingToolbar()
    }

    private var isPaperLight: Bool {
        guard let rgb = backgroundColor.usingColorSpace(.sRGB) else { return true }
        let lum = 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent
        return lum >= 0.45
    }

    private var effectiveInkColor: NSColor {
        if let rgb = textColor.usingColorSpace(.sRGB) {
            let lum = 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent
            if isPaperLight && lum > 0.82 { return NSColor(calibratedWhite: 0.10, alpha: 1) }
            if !isPaperLight && lum < 0.20 { return NSColor(calibratedWhite: 0.92, alpha: 1) }
            return rgb
        }
        return isPaperLight ? NSColor(calibratedWhite: 0.10, alpha: 1) : NSColor(calibratedWhite: 0.92, alpha: 1)
    }

    private func setupExactBox(initialText: String) {
        let paperAppearance = NSAppearance(named: isPaperLight ? .aqua : .darkAqua)
        boxView.appearance = paperAppearance
        boxView.wantsLayer = true
        boxView.layer?.backgroundColor = backgroundColor.cgColor
        boxView.layer?.cornerRadius = 2
        boxView.layer?.borderWidth = 1
        boxView.layer?.borderColor = (isPaperLight ? NSColor(white: 0, alpha: 0.42) : NSColor(white: 1, alpha: 0.45)).cgColor
        boxView.layer?.masksToBounds = false

        textView.appearance = paperAppearance
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = true
        textView.backgroundColor = backgroundColor
        textView.textColor = effectiveInkColor
        textView.insertionPointColor = isPaperLight ? NSColor(calibratedWhite: 0.08, alpha: 1) : .white
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = false
        textView.delegate = self
        textView.string = initialText
        textView.onCommitShortcut = { [weak self] in self?.triggerCommit() }
        textView.onCancelShortcut = { [weak self] in self?.triggerCancel() }

        boxView.addSubview(textView)
    }

    private func setupFloatingToolbar() {
        toolbarView.wantsLayer = true
        toolbarView.layer?.cornerRadius = 8
        toolbarView.layer?.borderWidth = 1
        toolbarView.layer?.shadowColor = NSColor.black.withAlphaComponent(0.24).cgColor
        toolbarView.layer?.shadowRadius = 10
        toolbarView.layer?.shadowOpacity = 1
        toolbarView.layer?.shadowOffset = CGSize(width: 0, height: -2)
        updateToolbarAppearance()

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false

        fontInfoLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        fontInfoLabel.textColor = .secondaryLabelColor
        fontInfoLabel.lineBreakMode = .byTruncatingTail
        fontInfoLabel.maximumNumberOfLines = 1
        fontInfoLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        fontInfoLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 140).isActive = true

        let minusBtn = makeToolButton(symbol: "minus", tooltip: "Riduci dimensione font", action: #selector(decreaseFontSize))
        let plusBtn = makeToolButton(symbol: "plus", tooltip: "Aumenta dimensione font", action: #selector(increaseFontSize))
        boldBtn = makeToolButton(symbol: "bold", tooltip: "Grassetto", action: #selector(toggleBold))
        italicBtn = makeToolButton(symbol: "italic", tooltip: "Corsivo", action: #selector(toggleItalic))
        alignLBtn = makeToolButton(symbol: "text.alignleft", tooltip: "Allinea a sinistra", action: #selector(alignLeft))
        alignCBtn = makeToolButton(symbol: "text.aligncenter", tooltip: "Centra", action: #selector(alignCenter))
        alignRBtn = makeToolButton(symbol: "text.alignright", tooltip: "Allinea a destra", action: #selector(alignRight))
        alignJBtn = makeToolButton(symbol: "text.justify", tooltip: "Giustifica", action: #selector(alignJustified))

        let eraseBtn = makeToolButton(symbol: "trash", tooltip: "Cancella questo blocco dal PDF", action: #selector(eraseBlock))
        let cancelBtn = makeTextButton(title: "Annulla", tooltip: "Annulla (Esc)", action: #selector(cancelClicked))
        let applyBtn = makeTextButton(title: "Applica", tooltip: "Applica modifica (⌘↩)", emphasized: true, action: #selector(applyClicked))

        for v in [
            fontInfoLabel,
            minusBtn, plusBtn,
            makeSeparator(),
            boldBtn!, italicBtn!,
            makeSeparator(),
            alignLBtn!, alignCBtn!, alignRBtn!, alignJBtn!,
            makeSeparator(),
            eraseBtn,
            cancelBtn, applyBtn,
        ] {
            stack.addArrangedSubview(v)
        }

        toolbarView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: toolbarView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: toolbarView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: toolbarView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: toolbarView.bottomAnchor),
        ])

        refreshFontLabel()
        refreshButtonStates()
        toolbarView.layoutSubtreeIfNeeded()
        toolbarView.frame = NSRect(origin: .zero, size: toolbarView.fittingSize)
    }

    private func updateToolbarAppearance() {
        let isDark = pdfView?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        toolbarView.layer?.backgroundColor = (isDark ? NSColor(white: 0.205, alpha: 0.98) : NSColor(white: 0.985, alpha: 0.98)).cgColor
        toolbarView.layer?.borderColor = (isDark ? NSColor(white: 1, alpha: 0.14) : NSColor(white: 0, alpha: 0.14)).cgColor
    }

    private func makeToolButton(symbol: String, tooltip: String, action: Selector) -> NSButton {
        let btn = NSButton()
        btn.isBordered = false
        btn.bezelStyle = .regularSquare
        btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold))
        btn.contentTintColor = .labelColor.withAlphaComponent(0.76)
        btn.toolTip = tooltip
        btn.target = self
        btn.action = action
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 5
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: 22),
            btn.heightAnchor.constraint(equalToConstant: 22),
        ])
        return btn
    }

    private func makeTextButton(title: String, tooltip: String, emphasized: Bool = false, action: Selector) -> NSButton {
        let btn = NSButton(title: title, target: self, action: action)
        btn.isBordered = false
        btn.font = NSFont.systemFont(ofSize: 11.5, weight: emphasized ? .semibold : .medium)
        btn.contentTintColor = emphasized ? .labelColor : .secondaryLabelColor
        btn.toolTip = tooltip
        btn.wantsLayer = true
        if emphasized {
            btn.layer?.cornerRadius = 5
            btn.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
        }
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.heightAnchor.constraint(equalToConstant: 22).isActive = true
        btn.widthAnchor.constraint(greaterThanOrEqualToConstant: emphasized ? 56 : 50).isActive = true
        return btn
    }

    private func makeSeparator() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.folioLine.cgColor
        v.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: 1),
            v.heightAnchor.constraint(equalToConstant: 13),
        ])
        return v
    }

    private func refreshFontLabel() {
        let sz = CTFontGetSize(currentFont)
        let szStr = abs(sz.rounded() - sz) < 0.05 ? "\(Int(sz.rounded())) pt" : String(format: "%.1f pt", sz)
        let shortName = fontLabel.count > 18 ? String(fontLabel.prefix(17)) + "…" : fontLabel
        fontInfoLabel.stringValue = "\(shortName) · \(szStr)"
    }

    private func refreshButtonStates() {
        let traits = CTFontGetSymbolicTraits(currentFont)
        let activeBg = NSColor.labelColor.withAlphaComponent(0.13).cgColor
        boldBtn.layer?.backgroundColor = traits.contains(.traitBold) ? activeBg : nil
        italicBtn.layer?.backgroundColor = traits.contains(.traitItalic) ? activeBg : nil
        alignLBtn.layer?.backgroundColor = alignment == .left ? activeBg : nil
        alignCBtn.layer?.backgroundColor = alignment == .center ? activeBg : nil
        alignRBtn.layer?.backgroundColor = alignment == .right ? activeBg : nil
        alignJBtn.layer?.backgroundColor = alignment == .justified ? activeBg : nil
    }

    func install(in view: FolioPDFView) {
        view.addSubview(boxView)
        view.addSubview(toolbarView)
        updateLayout(in: view)
        view.window?.makeFirstResponder(textView)
        let end = (textView.string as NSString).length
        textView.setSelectedRange(NSRange(location: end, length: 0))
    }

    func removeFromSuperview() {
        boxView.removeFromSuperview()
        toolbarView.removeFromSuperview()
    }

    func containsViewPoint(_ pt: NSPoint) -> Bool {
        boxView.frame.contains(pt) || toolbarView.frame.contains(pt)
    }

    /// Exact view-points per PDF-point on screen (1:1 geometric accuracy).
    private func exactViewScale() -> CGFloat {
        guard let view = pdfView else { return 1.0 }
        let sample = view.convert(CGRect(x: 0, y: 0, width: 100, height: 100), from: page)
        let measured = max(sample.width, sample.height) / 100.0
        return measured > 0.1 ? measured : max(0.25, view.scaleFactor)
    }

    /// Applies the EXACT resolved PDF `CTFont` (embedded CGFont + cascade fallback), exact scaled point size,
    /// exact scaled line-height, and exact alignment 1:1 to the inline `NSTextView`.
    private func applyExactTypography(scale: CGFloat) {
        let pdfSize = CTFontGetSize(currentFont)
        let scaledSize = max(5.0, pdfSize * scale)
        let scaledCTFont = CTFontCreateCopyWithAttributes(currentFont, scaledSize, nil, nil)
        let scaledNSFont = scaledCTFont as NSFont

        let scaledLineH = max(scaledSize * 1.02, currentLineHeight * scale)
        let para = NSMutableParagraphStyle()
        para.alignment = alignment
        para.minimumLineHeight = scaledLineH
        para.maximumLineHeight = scaledLineH
        para.lineBreakMode = .byWordWrapping

        let attrs: [NSAttributedString.Key: Any] = [
            .font: scaledNSFont,
            .foregroundColor: effectiveInkColor,
            .paragraphStyle: para,
        ]
        textView.font = scaledNSFont
        textView.alignment = alignment
        textView.defaultParagraphStyle = para
        textView.typingAttributes = attrs
        if let storage = textView.textStorage, storage.length > 0 {
            storage.setAttributes(attrs, range: NSRange(location: 0, length: storage.length))
        }
    }

    func updateLayout(in view: FolioPDFView) {
        updateToolbarAppearance()
        let scale = exactViewScale()
        applyExactTypography(scale: scale)

        // Exact 1:1 PDF box converted into FolioPDFView coordinates.
        let padPDF: CGFloat = 1.5
        let baseRect = originalBounds.insetBy(dx: -padPDF, dy: -padPDF)
        var box = view.convert(baseRect, from: page)
        box.size.width = max(box.width, 32)

        let padPx = padPDF * scale
        let innerW = max(24, box.width - padPx * 2)

        // Grow downward ONLY if the edited text wraps onto more lines than the original box.
        if let lm = textView.layoutManager, let tc = textView.textContainer {
            tc.containerSize = NSSize(width: innerW, height: 10_000)
            lm.ensureLayout(for: tc)
            let neededH = ceil(lm.usedRect(for: tc).height) + padPx * 2 + 2
            if neededH > box.height {
                let extra = neededH - box.height
                if !view.isFlipped {
                    box.origin.y -= extra
                }
                box.size.height = neededH
            }
        }

        boxView.frame = NSRect(x: floor(box.minX), y: floor(box.minY), width: ceil(box.width), height: ceil(box.height))
        textView.frame = NSRect(
            x: padPx,
            y: padPx,
            width: max(20, boxView.bounds.width - padPx * 2),
            height: max(12, boxView.bounds.height - padPx * 2)
        )

        // Position the compact floating toolbar cleanly above (or below if near top) the exact box.
        toolbarView.layoutSubtreeIfNeeded()
        let tbSize = toolbarView.fittingSize
        let tbX = min(max(8, boxView.frame.minX), max(8, view.bounds.width - tbSize.width - 8))
        let aboveY = view.isFlipped ? (boxView.frame.minY - tbSize.height - 8) : (boxView.frame.maxY + 8)
        let belowY = view.isFlipped ? (boxView.frame.maxY + 8) : (boxView.frame.minY - tbSize.height - 8)
        let tbY: CGFloat
        if view.isFlipped {
            tbY = aboveY >= 8 ? aboveY : min(view.bounds.height - tbSize.height - 8, belowY)
        } else {
            tbY = (aboveY + tbSize.height <= view.bounds.height - 8) ? aboveY : max(8, belowY)
        }
        toolbarView.frame = NSRect(x: round(tbX), y: round(tbY), width: ceil(tbSize.width), height: ceil(tbSize.height))
    }

    func textDidChange(_ notification: Notification) {
        if let pdfView { updateLayout(in: pdfView) }
    }

    func triggerCommit() {
        guard !finished else { return }
        finished = true
        onCommit(self)
    }

    func triggerCancel() {
        guard !finished else { return }
        finished = true
        onCancel()
    }

    private func refreshAll() {
        refreshFontLabel()
        refreshButtonStates()
        if let pdfView { updateLayout(in: pdfView) }
    }

    @objc private func decreaseFontSize() {
        let cur = CTFontGetSize(currentFont)
        let next = max(5.0, cur - 0.5)
        let ratio = next / max(cur, 1)
        currentFont = PDFTextEditEngine.deriveFont(from: currentFont, size: next)
        currentLineHeight = (currentLineHeight * ratio * 2).rounded() / 2
        refreshAll()
    }

    @objc private func increaseFontSize() {
        let cur = CTFontGetSize(currentFont)
        let next = min(96.0, cur + 0.5)
        let ratio = next / max(cur, 1)
        currentFont = PDFTextEditEngine.deriveFont(from: currentFont, size: next)
        currentLineHeight = (currentLineHeight * ratio * 2).rounded() / 2
        refreshAll()
    }

    @objc private func toggleBold() {
        currentFont = PDFTextEditEngine.deriveFont(from: currentFont, size: CTFontGetSize(currentFont), toggleBold: true)
        refreshAll()
    }

    @objc private func toggleItalic() {
        currentFont = PDFTextEditEngine.deriveFont(from: currentFont, size: CTFontGetSize(currentFont), toggleItalic: true)
        refreshAll()
    }

    @objc private func alignLeft() { alignment = .left; refreshAll() }
    @objc private func alignCenter() { alignment = .center; refreshAll() }
    @objc private func alignRight() { alignment = .right; refreshAll() }
    @objc private func alignJustified() { alignment = .justified; refreshAll() }
    @objc private func applyClicked() { triggerCommit() }
    @objc private func cancelClicked() { triggerCancel() }
    @objc private func eraseBlock() {
        guard !finished else { return }
        finished = true
        onErase(self)
    }
}

private final class InlinePDFTextView: NSTextView {
    var onCommitShortcut: (() -> Void)?
    var onCancelShortcut: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onCancelShortcut?()
            return
        }
        if (event.keyCode == 36 || event.keyCode == 76),
           event.modifierFlags.contains(.command) { // Cmd+Return
            onCommitShortcut?()
            return
        }
        super.keyDown(with: event)
    }
}
