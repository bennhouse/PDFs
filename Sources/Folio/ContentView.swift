import SwiftUI
import UniformTypeIdentifiers

/// Main Reeder-styled window layout: 40 pt frameless top bar + 248 pt sidebar on `window`
/// + content sheet on `page` (top-left corner radius 10, `edge` border, `shadow` r6) + full-window modal overlays.
struct ContentView: View {
    @Bindable var store = DocumentStore.shared
    @State private var fullScreen = false
    @State private var dropping = false

    private var sheetShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: store.sidebarVisible ? 10 : 0,
            style: .continuous
        )
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                TopBar(fullScreen: fullScreen)
                HStack(spacing: 0) {
                    if store.sidebarVisible {
                        SidebarView()
                            .frame(width: 260)
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }

                    contentSheet
                }
            }
            .ignoresSafeArea(.container, edges: .top)
            .background(Color.window)

            // Reeder §3 & §14: modal popups dim the ENTIRE window, top bar included.
            if let modal = store.activeModal {
                Group {
                    switch modal {
                    case .compress:
                        CompressPanel { closeModal() }
                    case .extract:
                        ExtractPanel { closeModal() }
                    case .resize:
                        ResizePanel { closeModal() }
                    case .textEditor:
                        TextPageEditorPanel { closeModal() }
                    case .metadata:
                        MetadataPanel { closeModal() }
                    }
                }
                .transition(.opacity)
                .zIndex(50)
            }
        }
        .background(WindowHook(
            onWindow: { WindowChrome.configure($0) },
            onFullScreen: { fs in withAnimation(Motion.active) { fullScreen = fs } }
        ))
        .tint(.primary)
        .focusEffectDisabled()
        .alert("PDFs", isPresented: Binding(
            get: { store.alertMessage != nil },
            set: { if !$0 { store.alertMessage = nil } }
        )) {
            Button("OK") { store.alertMessage = nil }
        } message: {
            Text(store.alertMessage ?? "")
        }
        .frame(minWidth: 960, minHeight: 600)
    }

    private var contentSheet: some View {
        ZStack {
            if store.document != nil {
                Group {
                    switch store.viewMode {
                    case .reader:
                        PDFCanvasView(store: store)
                    case .grid:
                        PageGridView()
                    }
                }
            } else {
                emptyState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) {
            if store.findVisible && store.document != nil && store.viewMode == .reader {
                FindBar()
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            StatusBar()
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.32), lineWidth: 2)
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let pdfs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
            guard let first = pdfs.first else { return false }
            if store.document == nil {
                store.open(url: first)
                if pdfs.count > 1 {
                    store.mergePDFs(urls: Array(pdfs.dropFirst()))
                }
            } else if pdfs.count == 1 {
                store.open(url: first)
            } else {
                store.mergePDFs(urls: pdfs)
            }
            return true
        } isTargeted: { dropping = $0 }
        .background(Color.page)
        .clipShape(sheetShape)
        .overlay(sheetShape.strokeBorder(Color.edge, lineWidth: 1))
        .background(sheetShape.fill(Color.page).shadow(color: Color.shadow, radius: 6, x: -1, y: 1))
    }

    /// Reeder §13 empty state: subtle sunken well, no dashed border, no app icon, crisp copy.
    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "doc.text")
                .font(.system(size: 24, weight: .regular))
                .foregroundStyle(Color.quiet)

            VStack(alignment: .leading, spacing: 4) {
                Text("Apri un PDF o trascinalo qui")
                    .font(.system(size: TypeScale.large, weight: .semibold))
                    .foregroundStyle(Color.strong)
                Text("Modifica, evidenzia, comprimi, ridimensiona, estrai pagine o inserisci nuove pagine di testo.")
                    .font(.system(size: TypeScale.body))
                    .foregroundStyle(Color.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                QuietButton(title: "Apri PDF…", prominent: true) {
                    store.openPanel()
                }
                QuietButton(title: "Crea pagina di testo…") {
                    store.activeModal = .textEditor
                }
            }
            .padding(.top, 2)
        }
        .padding(24)
        .frame(maxWidth: 420, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.emptyWellFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.emptyWellEdge, lineWidth: 1)
                )
        )
        .padding(28)
    }

    private func closeModal() {
        withAnimation(Motion.active) { store.activeModal = nil }
    }
}
