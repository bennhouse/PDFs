import AppKit
import FolioCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// PdfCraft-inspired interactive visual page organizer grid following Reeder §6 & §10:
/// items sit directly on `page` (no cards), column count reflows smoothly (0.28 s),
/// selected page has a 3 pt white inner frame with subtle dark hairline.
struct PageGridView: View {
    @Bindable var store = DocumentStore.shared
    @State private var draggedIndex: Int?
    @State private var lastTapIndex: Int?
    @State private var lastTapTime: TimeInterval = 0

    var body: some View {
        VStack(spacing: 0) {
            // Contextual batch action bar when in page grid mode
            HStack(spacing: 6) {
                let count = store.selectedPages.count
                Text(count == 0
                     ? "\(store.pageCount) pagine"
                     : (count == 1 ? "1 pagina selezionata" : "\(count) pagine selezionate"))
                    .font(.system(size: TypeScale.body, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.soft)

                Spacer()

                QuietButton(title: "Seleziona tutte") {
                    store.selectedPages = Set(0..<store.pageCount)
                }
                .disabled(store.pageCount == 0)

                Hairline(vertical: true).frame(height: 14).padding(.horizontal, 2)

                IconButton(symbol: "rotate.left", size: 26, symbolSize: 12, label: "Ruota selezionate a sinistra") {
                    store.rotatePages(activeTargets, by: -90)
                }
                IconButton(symbol: "rotate.right", size: 26, symbolSize: 12, label: "Ruota selezionate a destra") {
                    store.rotatePages(activeTargets, by: 90)
                }
                IconButton(symbol: "plus.square.on.square", size: 26, symbolSize: 12, label: "Duplica selezionate") {
                    store.duplicatePages(activeTargets)
                }
                IconButton(symbol: "doc.on.doc", size: 26, symbolSize: 12, label: "Estrai selezionate") {
                    store.activeModal = .extract
                }
                IconButton(symbol: "arrow.up.left.and.arrow.down.right", size: 26, symbolSize: 12, label: "Ridimensiona selezionate") {
                    store.activeModal = .resize
                }
                IconButton(symbol: "trash", size: 26, symbolSize: 12, label: "Elimina selezionate") {
                    store.deletePages(activeTargets)
                }
                .disabled(activeTargets.count >= store.pageCount)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 8)
            .background(Color.page)
            .overlay(alignment: .bottom) { Hairline() }

            if let doc = store.document, doc.pageCount > 0 {
                GeometryReader { geo in
                    let usable = max(200, geo.size.width - 56)
                    let cols = max(2, Int((usable + 22) / 218))
                    let columns = Array(repeating: GridItem(.flexible(minimum: 150, maximum: 260), spacing: 22), count: cols)

                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 26) {
                            ForEach(0..<doc.pageCount, id: \.self) { index in
                                PageGridCell(
                                    document: doc,
                                    index: index,
                                    revision: store.revision,
                                    selected: store.selectedPages.contains(index)
                                )
                                // Single tap fires immediately (0 ms delay; double-tap detected manually without SwiftUI's 350 ms wait).
                                .onTapGesture {
                                    handleTap(index)
                                }
                                .onDrag {
                                    draggedIndex = index
                                    return NSItemProvider(object: String(index) as NSString)
                                }
                                .onDrop(of: [.plainText], delegate: GridDropDelegate(
                                    destination: index,
                                    draggedIndex: $draggedIndex,
                                    onMove: { from, to in store.movePage(from: from, to: to) }
                                ))
                            }
                        }
                        .animation(Motion.reduceMotion ? .easeOut(duration: 0.18) : Motion.grid, value: cols)
                        .padding(.horizontal, 28)
                        .padding(.top, 20)
                        .padding(.bottom, 40)
                        .overlayScroller()
                    }
                }
            }
        }
        .background(Color.page)
    }

    private var activeTargets: Set<Int> {
        store.selectedPages.isEmpty ? Set([store.currentPageIndex]) : store.selectedPages
    }

    private func handleTap(_ index: Int) {
        let now = ProcessInfo.processInfo.systemUptime
        let mods = NSEvent.modifierFlags
        let isPlainClick = !mods.contains(.command) && !mods.contains(.shift)

        if isPlainClick, lastTapIndex == index, (now - lastTapTime) <= NSEvent.doubleClickInterval {
            lastTapIndex = nil
            lastTapTime = 0
            store.currentPageIndex = index
            store.selectedPages = [index]
            withAnimation(Motion.active) { store.viewMode = .reader }
            store.goToPage(index)
            return
        }

        lastTapIndex = index
        lastTapTime = now

        if mods.contains(.command) {
            if store.selectedPages.contains(index) {
                store.selectedPages.remove(index)
            } else {
                store.selectedPages.insert(index)
            }
        } else if mods.contains(.shift), let anchor = store.selectedPages.min() {
            let lo = min(anchor, index)
            let hi = max(anchor, index)
            store.selectedPages = Set(lo...hi)
        } else {
            store.selectedPages = [index]
            store.currentPageIndex = index
        }
    }
}

private struct PageGridCell: View {
    let document: PDFDocument
    let index: Int
    let revision: Int
    let selected: Bool
    @State private var thumbnail: NSImage?
    @State private var hover = false

    private var pageSizeLabel: String? {
        guard let page = document.page(at: index) else { return nil }
        let b = page.bounds(for: .cropBox)
        let rot = ((page.rotation % 360) + 360) % 360
        let sz = (rot == 90 || rot == 270) ? CGSize(width: b.height, height: b.width) : b.size
        return PagePaperPreset.detectName(for: sz)
    }

    var body: some View {
        let image = thumbnail ?? ThumbnailCache.shared.cached(document: document, revision: revision, pageIndex: index, bucket: .grid)
        VStack(spacing: 8) {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white)

                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .padding(1)
                    } else {
                        Image(systemName: "doc")
                            .font(.system(size: 20))
                            .foregroundStyle(Color.quiet)
                    }
                }
                .aspectRatio(0.74, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            selected ? Color.primary.opacity(0.65) : Color.edge,
                            lineWidth: selected ? 2 : 1
                        )
                )
                .shadow(color: Color.shadow, radius: 4, y: 1)

                // Crisp high-contrast checkmark token on selected pages (Reeder §11 style)
                if selected {
                    ZStack {
                        Circle()
                            .fill(Color(nsColor: NSColor(white: 0.14, alpha: 0.94)))
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.white)
                    }
                    .frame(width: 22, height: 22)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5))
                    .shadow(color: .black.opacity(0.30), radius: 2, y: 1)
                    .padding(8)
                }
            }

            HStack(spacing: 6) {
                Text("Pagina \(index + 1)")
                    .font(.system(size: TypeScale.body, weight: selected ? .semibold : .regular).monospacedDigit())
                    .foregroundStyle(selected ? Color.strong : Color.soft)
                if let name = pageSizeLabel {
                    Text(name)
                        .font(.system(size: TypeScale.small))
                        .foregroundStyle(selected ? Color.soft : Color.quiet)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(
                Capsule(style: .continuous)
                    .fill(selected ? Color.primary.opacity(0.12) : .clear)
            )
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selected ? Color.selection : (hover ? Color.primary.opacity(0.04) : .clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(selected ? Color.primary.opacity(0.22) : .clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { h in hover = h }
        .task(id: "\(ObjectIdentifier(document).hashValue)-\(index)-\(revision)") {
            if let hit = ThumbnailCache.shared.cached(document: document, revision: revision, pageIndex: index, bucket: .grid) {
                thumbnail = hit
            } else {
                thumbnail = await ThumbnailCache.shared.thumbnail(document: document, revision: revision, pageIndex: index, bucket: .grid)
            }
        }
    }
}

private struct GridDropDelegate: DropDelegate {
    let destination: Int
    @Binding var draggedIndex: Int?
    let onMove: (Int, Int) -> Void

    func performDrop(info: DropInfo) -> Bool {
        defer { draggedIndex = nil }
        guard let from = draggedIndex, from != destination else { return false }
        onMove(from, destination)
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}
