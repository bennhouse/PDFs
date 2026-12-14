import AppKit
import FolioCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// Left sidebar on `window` plane (248 pt, Reeder §6):
/// segmented switcher for Pagine (thumbnails), Strumenti (PdfCraft-inspired tool list), and Note (annotations).
struct SidebarView: View {
    @Bindable var store = DocumentStore.shared

    var body: some View {
        VStack(spacing: 0) {
            ReederSegmented(
                options: SidebarTab.allCases,
                selection: $store.sidebarTab,
                title: { $0.rawValue },
                fontSize: TypeScale.small + 1,
                verticalPadding: 4,
                horizontalPadding: 5
            )
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 10)

            Hairline().padding(.horizontal, 14)

            Group {
                switch store.sidebarTab {
                case .pages:
                    PagesSidebarList()
                case .tools:
                    ToolsSidebarList()
                case .annotations:
                    AnnotationsSidebarList()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.window)
    }
}

// MARK: - Pages Thumbnail List

private struct PagesSidebarList: View {
    @Bindable var store = DocumentStore.shared
    @State private var draggedPageIndex: Int?

    var body: some View {
        if let doc = store.document, doc.pageCount > 0 {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(0..<doc.pageCount, id: \.self) { index in
                            let activeSel = store.selectedPages.isEmpty
                                ? (store.currentPageIndex == index)
                                : store.selectedPages.contains(index)
                            SidebarPageRow(
                                document: doc,
                                index: index,
                                revision: store.revision,
                                isSelected: activeSel,
                                isCurrent: store.currentPageIndex == index
                            )
                            .id(index)
                            .onTapGesture {
                                if NSEvent.modifierFlags.contains(.command) {
                                    if store.selectedPages.contains(index) {
                                        store.selectedPages.remove(index)
                                    } else {
                                        store.selectedPages.insert(index)
                                    }
                                } else if NSEvent.modifierFlags.contains(.shift),
                                          let anchor = store.selectedPages.min() ?? Optional(store.currentPageIndex) {
                                    let lo = min(anchor, index)
                                    let hi = max(anchor, index)
                                    store.selectedPages = Set(lo...hi)
                                } else {
                                    store.selectedPages = [index]
                                    store.goToPage(index)
                                }
                            }
                            .onDrag {
                                draggedPageIndex = index
                                return NSItemProvider(object: String(index) as NSString)
                            }
                            .onDrop(of: [.plainText], delegate: PageReorderDropDelegate(
                                destinationIndex: index,
                                draggedIndex: $draggedPageIndex,
                                onMove: { from, to in store.movePage(from: from, to: to) }
                            ))
                            .contextMenu {
                                Button("Ruota a destra") { store.rotatePages([index], by: 90) }
                                Button("Ruota a sinistra") { store.rotatePages([index], by: -90) }
                                Button("Duplica pagina") { store.duplicatePages([index]) }
                                Button("Inserisci pagina bianca dopo") { store.insertBlankPage(after: index) }
                                Button("Inserisci pagina con testo…") {
                                    store.currentPageIndex = index
                                    store.activeModal = .textEditor
                                }
                                Divider()
                                Button("Estrai pagina…") {
                                    store.selectedPages = [index]
                                    store.activeModal = .extract
                                }
                                Button("Ridimensiona pagina…") {
                                    store.selectedPages = [index]
                                    store.activeModal = .resize
                                }
                                Divider()
                                Button("Elimina pagina", role: .destructive) {
                                    store.deletePages([index])
                                }
                                .disabled(store.pageCount <= 1)
                            }
                        }
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 14)
                    .overlayScroller()
                }
                .onChange(of: store.currentPageIndex) { _, newIdx in
                    withAnimation(Motion.active) { proxy.scrollTo(newIdx, anchor: .center) }
                }
            }
        } else {
            SidebarEmptyNote(text: "Apri un PDF per vedere le miniature e riordinare le pagine.")
        }
    }
}

private struct SidebarPageRow: View {
    let document: PDFDocument
    let index: Int
    let revision: Int
    let isSelected: Bool
    let isCurrent: Bool
    @State private var hover = false
    @State private var thumbnail: NSImage?

    var body: some View {
        let image = thumbnail ?? ThumbnailCache.shared.cached(document: document, revision: revision, pageIndex: index, bucket: .sidebar)
        HStack(spacing: 10) {
            ZStack {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    Rectangle()
                        .fill(Color.primary.opacity(0.04))
                }
            }
            .frame(width: 44, height: 58)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Color.edge, lineWidth: 1)
            )
            .shadow(color: Color.shadow, radius: 2, y: 1)

            VStack(alignment: .leading, spacing: 2) {
                Text("Pagina \(index + 1)")
                    .font(.system(size: TypeScale.body, weight: isCurrent ? .medium : .regular).monospacedDigit())
                    .foregroundStyle(isCurrent ? Color.strong : Color.soft)
                if let page = document.page(at: index) {
                    let b = page.bounds(for: .cropBox)
                    let rot = ((page.rotation % 360) + 360) % 360
                    let sz = (rot == 90 || rot == 270) ? CGSize(width: b.height, height: b.width) : b.size
                    Text(PagePaperPreset.describe(sz))
                        .font(.system(size: TypeScale.small).monospacedDigit())
                        .foregroundStyle(Color.quiet)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        // Reeder §6 sidebar selection: 14 pt outer margin, corner 7, 10 pt inner padding, flat selection fill
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? Color.selection : (hover ? Color.primary.opacity(0.05) : .clear))
        )
        .padding(.horizontal, 14)
        .contentShape(Rectangle())
        .onHover { h in hover = h }
        .task(id: "\(ObjectIdentifier(document).hashValue)-\(index)-\(revision)") {
            if let hit = ThumbnailCache.shared.cached(document: document, revision: revision, pageIndex: index, bucket: .sidebar) {
                thumbnail = hit
            } else {
                thumbnail = await ThumbnailCache.shared.thumbnail(document: document, revision: revision, pageIndex: index, bucket: .sidebar)
            }
        }
    }
}

private struct PageReorderDropDelegate: DropDelegate {
    let destinationIndex: Int
    @Binding var draggedIndex: Int?
    let onMove: (Int, Int) -> Void

    func performDrop(info: DropInfo) -> Bool {
        defer { draggedIndex = nil }
        guard let from = draggedIndex, from != destinationIndex else { return false }
        onMove(from, destinationIndex)
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}

// MARK: - PdfCraft-Inspired Tools List

private struct ToolsSidebarList: View {
    @Bindable var store = DocumentStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                toolSection("Elaborazione PDF") {
                    SidebarToolRow(
                        symbol: "arrow.down.right.and.arrow.up.left",
                        title: "Comprimi PDF",
                        detail: "Riduce peso, DPI e immagini",
                        enabled: store.document != nil
                    ) { store.activeModal = .compress }

                    SidebarToolRow(
                        symbol: "doc.on.doc",
                        title: "Estrai pagine",
                        detail: "Crea nuovi PDF da intervalli",
                        enabled: store.document != nil
                    ) { store.activeModal = .extract }

                    SidebarToolRow(
                        symbol: "doc.badge.plus",
                        title: "Inserisci pagina testo",
                        detail: "Scrivi e formatta nuove pagine",
                        enabled: true
                    ) { store.activeModal = .textEditor }

                    SidebarToolRow(
                        symbol: "arrow.up.left.and.arrow.down.right",
                        title: "Ridimensiona pagine",
                        detail: "A4, Letter, scala o personalizzato",
                        enabled: store.document != nil
                    ) { store.activeModal = .resize }
                }

                Hairline().padding(.horizontal, 14)

                toolSection("Evidenziatura e annotazioni") {
                    SidebarToolRow(
                        symbol: "highlighter",
                        title: "Evidenzia testo",
                        detail: "Seleziona testo sul foglio",
                        active: store.activeTool == .highlight,
                        enabled: store.document != nil
                    ) {
                        store.viewMode = .reader
                        store.activeTool = store.activeTool == .highlight ? .pointer : .highlight
                    }

                    SidebarToolRow(
                        symbol: "rectangle.dashed",
                        title: "Evidenzia area",
                        detail: "Trascina su PDF scansionati",
                        active: store.activeTool == .areaHighlight,
                        enabled: store.document != nil
                    ) {
                        store.viewMode = .reader
                        store.activeTool = store.activeTool == .areaHighlight ? .pointer : .areaHighlight
                    }

                    SidebarToolRow(
                        symbol: "text.cursor",
                        title: "Modifica testo PDF",
                        detail: "Clicca un testo per modificarlo",
                        active: store.activeTool == .freeText,
                        enabled: store.document != nil
                    ) {
                        store.viewMode = .reader
                        store.activeTool = store.activeTool == .freeText ? .pointer : .freeText
                    }

                    SidebarToolRow(
                        symbol: "note.text",
                        title: "Aggiungi nota adesiva",
                        detail: "Commento agganciato alla pagina",
                        active: store.activeTool == .stickyNote,
                        enabled: store.document != nil
                    ) {
                        store.viewMode = .reader
                        store.activeTool = store.activeTool == .stickyNote ? .pointer : .stickyNote
                    }

                    // Compact highlight swatch picker
                    HStack(spacing: 8) {
                        ForEach(HighlightTone.allCases) { tone in
                            Button {
                                store.highlightTone = tone
                            } label: {
                                Circle()
                                    .fill(Color(hex: tone.swatchHex))
                                    .frame(width: 20, height: 20)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(
                                                Color(hex: tone.inkHex).opacity(store.highlightTone == tone ? 0.85 : 0.28),
                                                lineWidth: store.highlightTone == tone ? 2 : 0.75
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(tone.rawValue)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 4)
                    .disabled(store.document == nil)
                }

                Hairline().padding(.horizontal, 14)

                toolSection("Organizza documento") {
                    SidebarToolRow(
                        symbol: "square.grid.2x2",
                        title: "Griglia pagine",
                        detail: "Riordina, ruota o elimina",
                        active: store.viewMode == .grid,
                        enabled: store.document != nil
                    ) {
                        withAnimation(Motion.active) {
                            store.viewMode = store.viewMode == .grid ? .reader : .grid
                        }
                    }

                    SidebarToolRow(
                        symbol: "doc.badge.gearshape",
                        title: "Unisci altri PDF",
                        detail: "Accoda pagine da altri file",
                        enabled: store.document != nil
                    ) { store.mergePDFPanel() }

                    SidebarToolRow(
                        symbol: "rotate.right",
                        title: "Ruota pagina corrente",
                        detail: "90° in senso orario",
                        enabled: store.document != nil
                    ) { store.rotateCurrentPage(by: 90) }

                    SidebarToolRow(
                        symbol: "info.circle",
                        title: "Metadati PDF",
                        detail: "Titolo, autore e parole chiave",
                        enabled: store.document != nil
                    ) { store.activeModal = .metadata }
                }
            }
            .padding(.top, 10)
            .padding(.bottom, 16)
            .overlayScroller()
        }
    }

    private func toolSection<V: View>(_ title: String, @ViewBuilder content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: TypeScale.small, weight: .semibold))
                .foregroundStyle(Color.quiet)
                .padding(.horizontal, 24)
                .padding(.bottom, 4)
            content()
        }
    }
}

private struct SidebarToolRow: View {
    let symbol: String
    let title: String
    let detail: String
    var active: Bool = false
    var enabled: Bool = true
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(!enabled ? Color.primary.opacity(0.28) : (active ? Color.strong : Color.soft))
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: TypeScale.body, weight: active ? .medium : .regular))
                        .foregroundStyle(!enabled ? Color.primary.opacity(0.32) : Color.strong)
                        .lineLimit(1)
                    Text(detail)
                        .font(.system(size: TypeScale.small))
                        .foregroundStyle(!enabled ? Color.primary.opacity(0.22) : Color.quiet)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(active ? Color.selection : (enabled && hover ? Color.primary.opacity(0.05) : .clear))
            )
            .padding(.horizontal, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { h in withAnimation(Motion.hover) { hover = h } }
    }
}

// MARK: - Annotations & Highlights List

private struct AnnotationsSidebarList: View {
    @Bindable var store = DocumentStore.shared

    var body: some View {
        if store.document == nil {
            SidebarEmptyNote(text: "Apri un PDF per consultare evidenziature e note.")
        } else if store.annotations.isEmpty {
            SidebarEmptyNote(text: "Nessuna evidenziatura o nota. Seleziona del testo e premi ⌘H per evidenziare.")
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(store.annotations) { item in
                        AnnotationSidebarRow(item: item)
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 14)
                .overlayScroller()
            }
        }
    }
}

private struct AnnotationSidebarRow: View {
    @Bindable var store = DocumentStore.shared
    let item: AnnotationItem
    @State private var hover = false
    @State private var editing = false
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color(nsColor: item.color).opacity(0.95))
                    .frame(width: 9, height: 9)
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
                Text("\(item.kindLabel) - Pag. \(item.pageIndex + 1)")
                    .font(.system(size: TypeScale.small, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.quiet)
                Spacer()
                if hover {
                    IconButton(symbol: "pencil", size: 20, symbolSize: 10, label: "Modifica nota") {
                        draft = item.comment
                        editing.toggle()
                    }
                    IconButton(symbol: "trash", size: 20, symbolSize: 10, label: "Elimina annotazione") {
                        store.deleteAnnotation(item)
                    }
                }
            }

            if !item.excerpt.isEmpty {
                Text("\"\(item.excerpt)\"")
                    .font(.system(size: TypeScale.small))
                    .foregroundStyle(Color.strong)
                    .lineLimit(3)
            }

            if editing {
                ReederField(placeholder: "Aggiungi un commento…", text: $draft) {
                    store.updateAnnotationComment(item, newComment: draft)
                    editing = false
                }
                HStack(spacing: 6) {
                    QuietButton(title: "Salva", size: TypeScale.small, prominent: true) {
                        store.updateAnnotationComment(item, newComment: draft)
                        editing = false
                    }
                    QuietButton(title: "Annulla", size: TypeScale.small) {
                        editing = false
                    }
                }
            } else if !item.comment.isEmpty {
                Text(item.comment)
                    .font(.system(size: TypeScale.small))
                    .foregroundStyle(Color.soft)
                    .lineLimit(3)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(hover ? Color.primary.opacity(0.05) : .clear)
        )
        .padding(.horizontal, 14)
        .contentShape(Rectangle())
        .onTapGesture { store.jumpToAnnotation(item) }
        .onHover { h in withAnimation(Motion.hover) { hover = h } }
    }
}

private struct SidebarEmptyNote: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading) {
            Text(text)
                .font(.system(size: TypeScale.small))
                .foregroundStyle(Color.quiet)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.emptyWellFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.emptyWellEdge, lineWidth: 1)
                        )
                )
                .padding(14)
            Spacer()
        }
    }
}
