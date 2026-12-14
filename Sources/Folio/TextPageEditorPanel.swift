import AppKit
import FolioCore
import PDFKit
import SwiftUI

/// Built-in rich text editor panel for composing and inserting one or more crisp vector pages
/// directly into the open PDF (or creating a new PDF from scratch).
struct TextPageEditorPanel: View {
    @Bindable var store = DocumentStore.shared
    let onClose: () -> Void

    enum InsertPosition: String, CaseIterable, Identifiable {
        case afterCurrent = "Dopo la pagina corrente"
        case beforeCurrent = "Prima della pagina corrente"
        case beginning = "All'inizio"
        case end = "Alla fine"
        var id: String { rawValue }
    }

    enum PaperChoice: String, CaseIterable, Identifiable {
        case matchDocument = "Come pagina corrente"
        case a4 = "A4"
        case a5 = "A5"
        case letter = "US Letter"
        case legal = "US Legal"
        var id: String { rawValue }
    }

    enum FontChoice: String, CaseIterable, Identifiable {
        case system = "Sistema"
        case serif = "Serif"
        case mono = "Monospazio"
        case helvetica = "Helvetica"
        var id: String { rawValue }

        func font(size: CGFloat, bold: Bool = false, italic: Bool = false) -> NSFont {
            var base: NSFont
            switch self {
            case .system:
                base = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            case .serif:
                base = NSFont(name: bold ? "Georgia-Bold" : "Georgia", size: size) ?? NSFont.systemFont(ofSize: size)
            case .mono:
                base = NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .semibold : .regular)
            case .helvetica:
                base = NSFont(name: bold ? "HelveticaNeue-Medium" : "HelveticaNeue", size: size) ?? NSFont.systemFont(ofSize: size)
            }
            if italic {
                base = NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
            }
            return base
        }
    }

    struct InkOption: Identifiable, Hashable {
        let id: String
        let name: String
        let hex: UInt32
        var nsColor: NSColor {
            NSColor(
                calibratedRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
                green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                blue: CGFloat(hex & 0xFF) / 255.0,
                alpha: 1.0
            )
        }
    }

    private let inks: [InkOption] = [
        InkOption(id: "ink", name: "Inchiostro", hex: 0x1A1A1A),
        InkOption(id: "slate", name: "Grigio scuro", hex: 0x52565C),
        InkOption(id: "brick", name: "Rosso mattone", hex: 0x8E3B2D),
        InkOption(id: "blue", name: "Blu ardesia", hex: 0x3A5A73),
        InkOption(id: "teal", name: "Verde bosco", hex: 0x33655B),
    ]

    @State private var position: InsertPosition = .afterCurrent
    @State private var paperChoice: PaperChoice = .matchDocument
    @State private var landscape: Bool = false
    @State private var marginPreset: TextPageRenderer.MarginPreset = .normal
    @State private var paperStyle: TextPageRenderer.PaperStyle = .white
    @State private var headerText: String = ""
    @State private var showPageNumbers: Bool = false

    @State private var fontChoice: FontChoice = .system
    @State private var fontSize: CGFloat = 13
    @State private var attributedText: NSAttributedString = TextPageEditorPanel.initialAttributedText()
    @State private var editorBridge = RichTextEditorBridge()
    @State private var estimatedPages: Int = 1
    @State private var previewImage: NSImage?

    private var pageConfig: TextPageRenderer.PageConfig {
        var size: CGSize
        switch paperChoice {
        case .matchDocument:
            if let page = store.document?.page(at: store.currentPageIndex) {
                let b = page.bounds(for: .cropBox)
                let rot = ((page.rotation % 360) + 360) % 360
                size = (rot == 90 || rot == 270) ? CGSize(width: b.height, height: b.width) : b.size
            } else {
                size = PagePaperPreset.a4.sizeInPoints
            }
        case .a4: size = PagePaperPreset.a4.sizeInPoints
        case .a5: size = PagePaperPreset.a5.sizeInPoints
        case .letter: size = PagePaperPreset.letter.sizeInPoints
        case .legal: size = PagePaperPreset.legal.sizeInPoints
        }
        if landscape && size.width < size.height {
            size = CGSize(width: size.height, height: size.width)
        } else if !landscape && paperChoice != .matchDocument && size.width > size.height {
            size = CGSize(width: size.height, height: size.width)
        }
        return TextPageRenderer.PageConfig(
            pageSize: size,
            marginPoints: marginPreset.points,
            paperStyle: paperStyle,
            headerText: headerText,
            showPageNumbers: showPageNumbers
        )
    }

    var body: some View {
        PopupShell(
            title: store.document == nil ? "Nuovo PDF da editor di testo" : "Inserisci pagina di testo",
            subtitle: "Scrivi e formatta - il testo viene salvato in vettoriale e paginato automaticamente",
            maxWidth: 840,
            onClose: onClose
        ) {
            // Top page settings row
            HStack(spacing: 10) {
                if store.document != nil {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Posizione").font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet)
                        Picker("", selection: $position) {
                            ForEach(InsertPosition.allCases) { p in Text(p.rawValue).tag(p) }
                        }
                        .labelsHidden()
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Formato").font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet)
                    Picker("", selection: $paperChoice) {
                        ForEach(PaperChoice.allCases) { p in Text(p.rawValue).tag(p) }
                    }
                    .labelsHidden()
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Margini").font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet)
                    Picker("", selection: $marginPreset) {
                        ForEach(TextPageRenderer.MarginPreset.allCases) { m in Text(m.rawValue).tag(m) }
                    }
                    .labelsHidden()
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Sfondo").font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet)
                    Picker("", selection: $paperStyle) {
                        ForEach(TextPageRenderer.PaperStyle.allCases) { s in Text(s.rawValue).tag(s) }
                    }
                    .labelsHidden()
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Orientamento").font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet)
                    HStack(spacing: 2) {
                        IconButton(symbol: "rectangle.portrait", size: 26, symbolSize: 12, active: !landscape, label: "Verticale") {
                            landscape = false
                        }
                        IconButton(symbol: "rectangle", size: 26, symbolSize: 12, active: landscape, label: "Orizzontale") {
                            landscape = true
                        }
                    }
                }
            }

            Hairline()

            // Rich formatting toolbar
            HStack(spacing: 6) {
                Menu {
                    Button("Titolo 1 (22 pt)") { editorBridge.applyHeading(size: 22, weight: .bold) }
                    Button("Titolo 2 (16 pt)") { editorBridge.applyHeading(size: 16, weight: .semibold) }
                    Button("Corpo (13 pt)") { editorBridge.applyHeading(size: 13, weight: .regular) }
                    Button("Citazione (12 pt corsivo)") { editorBridge.applyQuote() }
                } label: {
                    HStack(spacing: 4) {
                        Text("Stile")
                            .font(.system(size: TypeScale.small + 1, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .foregroundStyle(Color.soft)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .raised(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .menuStyle(.button)
                .buttonStyle(.plain)

                Picker("", selection: $fontChoice) {
                    ForEach(FontChoice.allCases) { f in Text(f.rawValue).tag(f) }
                }
                .labelsHidden()
                .frame(width: 108)
                .onChange(of: fontChoice) { _, newFont in
                    editorBridge.applyFont(newFont.font(size: fontSize))
                }

                HStack(spacing: 2) {
                    IconButton(symbol: "minus", size: 22, symbolSize: 10, label: "Riduci carattere") {
                        fontSize = max(9, fontSize - 1)
                        editorBridge.applyFontSize(fontSize)
                    }
                    Text("\(Int(fontSize)) pt")
                        .font(.system(size: TypeScale.small).monospacedDigit())
                        .foregroundStyle(Color.soft)
                        .frame(minWidth: 32)
                    IconButton(symbol: "plus", size: 22, symbolSize: 10, label: "Aumenta carattere") {
                        fontSize = min(36, fontSize + 1)
                        editorBridge.applyFontSize(fontSize)
                    }
                }

                Hairline(vertical: true).frame(height: 16).padding(.horizontal, 2)

                IconButton(symbol: "bold", size: 26, symbolSize: 12, label: "Grassetto (⌘B)") {
                    editorBridge.toggleBold()
                }
                IconButton(symbol: "italic", size: 26, symbolSize: 12, label: "Corsivo (⌘I)") {
                    editorBridge.toggleItalic()
                }
                IconButton(symbol: "underline", size: 26, symbolSize: 12, label: "Sottolineato (⌘U)") {
                    editorBridge.toggleUnderline()
                }

                Hairline(vertical: true).frame(height: 16).padding(.horizontal, 2)

                IconButton(symbol: "text.alignleft", size: 26, symbolSize: 12, label: "Allinea a sinistra") {
                    editorBridge.setAlignment(.left)
                }
                IconButton(symbol: "text.aligncenter", size: 26, symbolSize: 12, label: "Centra") {
                    editorBridge.setAlignment(.center)
                }
                IconButton(symbol: "text.alignright", size: 26, symbolSize: 12, label: "Allinea a destra") {
                    editorBridge.setAlignment(.right)
                }
                IconButton(symbol: "text.justify", size: 26, symbolSize: 12, label: "Giustifica") {
                    editorBridge.setAlignment(.justified)
                }

                Hairline(vertical: true).frame(height: 16).padding(.horizontal, 2)

                IconButton(symbol: "list.bullet", size: 26, symbolSize: 12, label: "Inserisci elenco puntato") {
                    editorBridge.insertBulletPrefix()
                }

                Menu {
                    ForEach(inks) { ink in
                        Button(ink.name) { editorBridge.applyColor(ink.nsColor) }
                    }
                } label: {
                    Image(systemName: "paintbrush.pointed")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.soft)
                        .frame(width: 26, height: 26)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .help("Colore testo")

                Spacer()
            }

            // Editor + Live Miniature Preview side by side
            HStack(alignment: .top, spacing: 16) {
                RichTextEditorView(
                    attributedText: $attributedText,
                    bridge: editorBridge,
                    paperBackground: paperStyle.fillColor
                )
                .frame(minHeight: 280, maxHeight: 330)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.edge, lineWidth: 1)
                )

                // Live page miniature + header/footer options
                VStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.emptyWellFill)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.emptyWellEdge, lineWidth: 1)
                            )

                        if let previewImage {
                            Image(nsImage: previewImage)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(Color.edge, lineWidth: 1)
                                )
                                .shadow(color: Color.shadow, radius: 4, y: 1)
                                .padding(10)
                        }
                    }
                    .frame(width: 170, height: 225)

                    Text(estimatedPages == 1 ? "Anteprima - 1 pagina" : "Anteprima - \(estimatedPages) pagine")
                        .font(.system(size: TypeScale.small, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color.soft)

                    ReederField(placeholder: "Intestazione (opzionale)", text: $headerText)
                    Toggle("Numera pagine", isOn: $showPageNumbers)
                        .font(.system(size: TypeScale.small))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(width: 170)
            }
        } footer: {
            QuietButton(title: "Annulla", action: onClose)
            Spacer()
            Text(PagePaperPreset.describe(pageConfig.pageSize))
                .font(.system(size: TypeScale.small).monospacedDigit())
                .foregroundStyle(Color.quiet)
            QuietButton(
                title: store.document == nil ? "Crea nuovo PDF" : "Inserisci nel PDF",
                prominent: true
            ) {
                commitInsertedPages()
            }
        }
        .onAppear {
            if store.document == nil { paperChoice = .a4 }
            refreshPreview()
        }
        .onChange(of: attributedText) { _, _ in refreshPreview() }
        .onChange(of: pageConfig) { _, _ in refreshPreview() }
    }

    private func refreshPreview() {
        let cfg = pageConfig
        estimatedPages = TextPageRenderer.estimatedPageCount(for: attributedText, config: cfg)
        previewImage = TextPageRenderer.renderFirstPagePreview(
            from: attributedText,
            config: cfg,
            maxSize: CGSize(width: 280, height: 380)
        )
    }

    private func commitInsertedPages() {
        let cfg = pageConfig
        guard let rendered = TextPageRenderer.renderPDFDocument(from: attributedText, config: cfg) else {
            return
        }
        let targetIndex: Int
        if let doc = store.document {
            switch position {
            case .afterCurrent: targetIndex = min(doc.pageCount, store.currentPageIndex + 1)
            case .beforeCurrent: targetIndex = max(0, store.currentPageIndex)
            case .beginning: targetIndex = 0
            case .end: targetIndex = doc.pageCount
            }
        } else {
            targetIndex = 0
        }
        store.insertRenderedPages(from: rendered, at: targetIndex)
        onClose()
    }

    private static func initialAttributedText() -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 4
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .regular),
            .foregroundColor: NSColor(calibratedWhite: 0.12, alpha: 1),
            .paragraphStyle: para,
        ]
        return NSAttributedString(string: "", attributes: attrs)
    }
}

// MARK: - AppKit NSTextView Bridge for Rich Editing

@MainActor
final class RichTextEditorBridge {
    weak var textView: NSTextView?

    func toggleBold() {
        toggleTrait(.boldFontMask)
    }

    func toggleItalic() {
        toggleTrait(.italicFontMask)
    }

    func toggleUnderline() {
        guard let tv = textView else { return }
        let range = tv.selectedRange()
        if range.length > 0, let storage = tv.textStorage {
            let current = storage.attribute(.underlineStyle, at: range.location, effectiveRange: nil) as? Int ?? 0
            let next = current == 0 ? NSUnderlineStyle.single.rawValue : 0
            storage.addAttribute(.underlineStyle, value: next, range: range)
            tv.didChangeText()
        } else {
            var attrs = tv.typingAttributes
            let current = attrs[.underlineStyle] as? Int ?? 0
            attrs[.underlineStyle] = current == 0 ? NSUnderlineStyle.single.rawValue : 0
            tv.typingAttributes = attrs
        }
    }

    func applyFont(_ font: NSFont) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()
        if range.length > 0, let storage = tv.textStorage {
            storage.addAttribute(.font, value: font, range: range)
            tv.didChangeText()
        } else {
            tv.typingAttributes[.font] = font
        }
    }

    func applyFontSize(_ size: CGFloat) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()
        if range.length > 0, let storage = tv.textStorage {
            storage.enumerateAttribute(.font, in: range) { value, subRange, _ in
                let base = (value as? NSFont) ?? NSFont.systemFont(ofSize: size)
                let resized = NSFontManager.shared.convert(base, toSize: size)
                storage.addAttribute(.font, value: resized, range: subRange)
            }
            tv.didChangeText()
        } else {
            let base = (tv.typingAttributes[.font] as? NSFont) ?? NSFont.systemFont(ofSize: size)
            tv.typingAttributes[.font] = NSFontManager.shared.convert(base, toSize: size)
        }
    }

    func applyHeading(size: CGFloat, weight: NSFont.Weight) {
        guard let tv = textView else { return }
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = size > 15 ? 3 : 4
        para.paragraphSpacing = size > 15 ? 8 : 4
        let range = tv.selectedRange()
        if range.length > 0, let storage = tv.textStorage {
            storage.addAttributes([.font: font, .paragraphStyle: para], range: range)
            tv.didChangeText()
        } else {
            tv.typingAttributes[.font] = font
            tv.typingAttributes[.paragraphStyle] = para
        }
    }

    func applyQuote() {
        guard let tv = textView else { return }
        let base = NSFont(name: "Georgia-Italic", size: 12.5)
            ?? NSFontManager.shared.convert(NSFont.systemFont(ofSize: 12.5), toHaveTrait: .italicFontMask)
        let para = NSMutableParagraphStyle()
        para.firstLineHeadIndent = 16
        para.headIndent = 16
        para.lineSpacing = 4
        let color = NSColor(calibratedWhite: 0.34, alpha: 1)
        let range = tv.selectedRange()
        if range.length > 0, let storage = tv.textStorage {
            storage.addAttributes([.font: base, .paragraphStyle: para, .foregroundColor: color], range: range)
            tv.didChangeText()
        } else {
            tv.typingAttributes[.font] = base
            tv.typingAttributes[.paragraphStyle] = para
            tv.typingAttributes[.foregroundColor] = color
        }
    }

    func setAlignment(_ alignment: NSTextAlignment) {
        guard let tv = textView else { return }
        let range = (tv.string as NSString).paragraphRange(for: tv.selectedRange())
        if let storage = tv.textStorage, range.length > 0 {
            let existing = (storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
                ?? NSMutableParagraphStyle()
            existing.alignment = alignment
            storage.addAttribute(.paragraphStyle, value: existing, range: range)
            tv.didChangeText()
        } else {
            let p = (tv.typingAttributes[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
                ?? NSMutableParagraphStyle()
            p.alignment = alignment
            tv.typingAttributes[.paragraphStyle] = p
        }
    }

    func applyColor(_ color: NSColor) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()
        if range.length > 0, let storage = tv.textStorage {
            storage.addAttribute(.foregroundColor, value: color, range: range)
            tv.didChangeText()
        } else {
            tv.typingAttributes[.foregroundColor] = color
        }
    }

    func insertBulletPrefix() {
        guard let tv = textView else { return }
        let sel = tv.selectedRange()
        let prefix = sel.location == 0 ? "• " : "\n• "
        tv.insertText(prefix, replacementRange: sel)
    }

    private func toggleTrait(_ trait: NSFontTraitMask) {
        guard let tv = textView else { return }
        let fm = NSFontManager.shared
        let range = tv.selectedRange()
        if range.length > 0, let storage = tv.textStorage {
            storage.enumerateAttribute(.font, in: range) { value, subRange, _ in
                let font = (value as? NSFont) ?? NSFont.systemFont(ofSize: 13)
                let hasTrait = fm.traits(of: font).contains(trait)
                let updated = hasTrait ? fm.convert(font, toNotHaveTrait: trait) : fm.convert(font, toHaveTrait: trait)
                storage.addAttribute(.font, value: updated, range: subRange)
            }
            tv.didChangeText()
        } else {
            let font = (tv.typingAttributes[.font] as? NSFont) ?? NSFont.systemFont(ofSize: 13)
            let hasTrait = fm.traits(of: font).contains(trait)
            tv.typingAttributes[.font] = hasTrait ? fm.convert(font, toNotHaveTrait: trait) : fm.convert(font, toHaveTrait: trait)
        }
    }
}

private struct RichTextEditorView: NSViewRepresentable {
    @Binding var attributedText: NSAttributedString
    let bridge: RichTextEditorBridge
    let paperBackground: NSColor

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = paperBackground

        let tv = NSTextView()
        tv.isRichText = true
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = true
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isContinuousSpellCheckingEnabled = true
        tv.usesFontPanel = false
        tv.drawsBackground = true
        tv.backgroundColor = paperBackground
        tv.textContainerInset = NSSize(width: 18, height: 18)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true

        let para = NSMutableParagraphStyle()
        para.lineSpacing = 4
        tv.typingAttributes = [
            .font: NSFont.systemFont(ofSize: 13, weight: .regular),
            .foregroundColor: NSColor(calibratedWhite: 0.12, alpha: 1),
            .paragraphStyle: para,
        ]
        tv.insertionPointColor = NSColor(calibratedWhite: 0.15, alpha: 1)
        tv.delegate = context.coordinator
        if attributedText.length > 0 {
            tv.textStorage?.setAttributedString(attributedText)
        }

        scroll.documentView = tv
        bridge.textView = tv
        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        scroll.backgroundColor = paperBackground
        if let tv = scroll.documentView as? NSTextView {
            tv.backgroundColor = paperBackground
            bridge.textView = tv
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let parent: RichTextEditorView
        init(parent: RichTextEditorView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.attributedText = NSAttributedString(attributedString: tv.attributedString())
        }
    }
}
