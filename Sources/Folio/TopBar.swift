import FolioCore
import SwiftUI

/// 40 pt frameless top bar following Reeder §4: 32 pt round icon buttons (15 pt medium symbol),
/// 4 pt spacing, empty middle drags the window and handles system double-click.
struct TopBar: View {
    @Bindable var store = DocumentStore.shared
    let fullScreen: Bool

    var body: some View {
        HStack(spacing: 4) {
            // Left group: Open, Sidebar toggle, Reader/Grid toggle
            IconButton(symbol: "plus", size: 32, symbolSize: 15, weight: .medium, label: "Apri PDF (⌘O)") {
                store.openPanel()
            }
            IconButton(
                symbol: "sidebar.left",
                size: 32,
                symbolSize: 15,
                weight: .medium,
                active: store.sidebarVisible,
                label: "Mostra o nascondi barra laterale (⌥⌘S)"
            ) {
                withAnimation(Motion.active) { store.sidebarVisible.toggle() }
            }

            if store.document != nil {
                Hairline(vertical: true)
                    .frame(height: 16)
                    .padding(.horizontal, 4)

                IconButton(
                    symbol: "doc.text",
                    size: 32,
                    symbolSize: 15,
                    weight: .medium,
                    active: store.viewMode == .reader,
                    label: "Vista lettura (⌘1)"
                ) {
                    withAnimation(Motion.active) { store.viewMode = .reader }
                }
                IconButton(
                    symbol: "square.grid.2x2",
                    size: 32,
                    symbolSize: 15,
                    weight: .medium,
                    active: store.viewMode == .grid,
                    label: "Organizza pagine (⌘2)"
                ) {
                    withAnimation(Motion.active) { store.viewMode = .grid }
                }
            }

            // Center: draggable window chrome with subtle document title
            ZStack {
                DragArea()
                if store.document != nil {
                    HStack(spacing: 5) {
                        Text(store.documentTitle)
                            .font(.system(size: TypeScale.body, weight: .medium))
                            .foregroundStyle(Color.soft)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if store.isDirty {
                            Circle()
                                .fill(Color.quiet)
                                .frame(width: 5, height: 5)
                                .help("Modifiche non salvate")
                        }
                    }
                    .allowsHitTesting(false)
                    .padding(.horizontal, 12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Right group: Markup & PDF Tools
            Group {
                // Highlight toggle + color picker menu
                highlightControl

                IconButton(
                    symbol: "text.cursor",
                    size: 32,
                    symbolSize: 15,
                    weight: .medium,
                    active: store.activeTool == .freeText,
                    label: "Modifica testo del PDF (⌘T)"
                ) {
                    store.activeTool = store.activeTool == .freeText ? .pointer : .freeText
                    if store.activeTool == .freeText {
                        store.viewMode = .reader
                        store.showToast("Clicca un testo del PDF per modificarlo, o uno spazio vuoto per scrivere")
                    }
                }

                IconButton(
                    symbol: "note.text",
                    size: 32,
                    symbolSize: 15,
                    weight: .medium,
                    active: store.activeTool == .stickyNote,
                    label: "Aggiungi nota sulla pagina (⇧⌘T)"
                ) {
                    store.activeTool = store.activeTool == .stickyNote ? .pointer : .stickyNote
                    if store.activeTool == .stickyNote {
                        store.viewMode = .reader
                        store.showToast("Clicca sulla pagina per inserire una nota")
                    }
                }

                Hairline(vertical: true)
                    .frame(height: 16)
                    .padding(.horizontal, 4)

                IconButton(
                    symbol: "doc.badge.plus",
                    size: 32,
                    symbolSize: 15,
                    weight: .medium,
                    label: "Inserisci pagina con editor di testo (⇧⌘N)"
                ) {
                    store.activeModal = .textEditor
                }

                IconButton(
                    symbol: "doc.on.doc",
                    size: 32,
                    symbolSize: 15,
                    weight: .medium,
                    label: "Estrai pagine in nuovi PDF (⇧⌘E)"
                ) {
                    store.activeModal = .extract
                }

                IconButton(
                    symbol: "arrow.up.left.and.arrow.down.right",
                    size: 32,
                    symbolSize: 15,
                    weight: .medium,
                    label: "Ridimensiona pagine (⇧⌘R)"
                ) {
                    store.activeModal = .resize
                }

                IconButton(
                    symbol: "arrow.down.right.and.arrow.up.left",
                    size: 32,
                    symbolSize: 15,
                    weight: .medium,
                    label: "Comprimi PDF (⇧⌘K)"
                ) {
                    store.activeModal = .compress
                }

                Hairline(vertical: true)
                    .frame(height: 16)
                    .padding(.horizontal, 4)

                IconButton(
                    symbol: "magnifyingglass",
                    size: 32,
                    symbolSize: 15,
                    weight: .medium,
                    active: store.findVisible,
                    label: "Cerca nel PDF (⌘F)"
                ) {
                    store.findVisible ? store.hideFind() : store.showFind()
                }

                IconButton(
                    symbol: "square.and.arrow.down",
                    size: 32,
                    symbolSize: 15,
                    weight: .medium,
                    label: "Salva (⌘S)"
                ) {
                    store.save()
                }

                IconMenu(symbol: "ellipsis", size: 32, symbolSize: 15, weight: .medium, label: "Altre azioni") {
                    Button("Salva con nome…") { store.saveAs() }
                    Button("Unisci altri PDF…") { store.mergePDFPanel() }
                    Divider()
                    Button("Ruota pagina a sinistra") { store.rotateCurrentPage(by: -90) }
                    Button("Ruota pagina a destra") { store.rotateCurrentPage(by: 90) }
                    Button("Inserisci pagina bianca") { store.insertBlankPage(after: store.currentPageIndex) }
                    Divider()
                    Button("Metadati documento…") { store.activeModal = .metadata }
                    Button("Stampa…") { store.printDocument() }
                    if store.fileURL != nil {
                        Divider()
                        Button("Mostra nel Finder") { store.revealInFinder() }
                    }
                }
            }
            .disabled(store.document == nil && false)
            .opacity(store.document == nil ? 0.45 : 1.0)
            .allowsHitTesting(store.document != nil)
        }
        .padding(.leading, fullScreen ? WindowChrome.fullScreenInset : WindowChrome.lightsWidth)
        .padding(.trailing, 10)
        .frame(height: WindowChrome.barHeight)
        .background(DragArea())
    }

    /// Highlight mode toggle with a tiny cardboard-swatch dot + tone/markup menu.
    private var highlightControl: some View {
        HStack(spacing: 0) {
            IconButton(
                symbol: "highlighter",
                size: 32,
                symbolSize: 15,
                weight: .medium,
                active: store.activeTool == .highlight || store.activeTool == .areaHighlight,
                label: "Evidenzia testo selezionato o attiva modalità evidenziatore (⌘H)"
            ) {
                // If user currently has text selected in PDFView, highlight it immediately!
                if let sel = store.pdfView?.currentSelection,
                   let str = sel.string, !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    store.highlightCurrentSelection(kind: .highlight)
                } else {
                    store.activeTool = store.activeTool == .highlight ? .pointer : .highlight
                    if store.activeTool == .highlight {
                        store.viewMode = .reader
                        store.showToast("Evidenziatore attivo - seleziona del testo")
                    }
                }
            }

            Menu {
                Section("Colore evidenziatura") {
                    ForEach(HighlightTone.allCases) { tone in
                        Button {
                            store.highlightTone = tone
                            if store.activeTool == .pointer {
                                store.activeTool = .highlight
                            }
                        } label: {
                            HStack {
                                Text(tone.rawValue)
                                if store.highlightTone == tone {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                Divider()
                Section("Modalità marcatura") {
                    Button("Evidenzia testo") { store.activeTool = .highlight; store.viewMode = .reader }
                    Button("Sottolinea testo") { store.activeTool = .underline; store.viewMode = .reader }
                    Button("Barra testo") { store.activeTool = .strikeOut; store.viewMode = .reader }
                    Button("Evidenzia area libera (PDF scansionati)") {
                        store.activeTool = .areaHighlight
                        store.viewMode = .reader
                        store.showToast("Trascina un rettangolo sulla pagina per evidenziare")
                    }
                    Divider()
                    Button("Torna a puntatore") { store.activeTool = .pointer }
                }
            } label: {
                ZStack {
                    Circle()
                        .fill(Color(hex: store.highlightTone.swatchHex))
                        .frame(width: 11, height: 11)
                        .overlay(
                            Circle()
                                .strokeBorder(Color(hex: store.highlightTone.inkHex).opacity(0.45), lineWidth: 0.75)
                        )
                }
                .frame(width: 20, height: 32)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .help("Colore e tipo di evidenziazione")
        }
    }
}
