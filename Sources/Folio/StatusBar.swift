import SwiftUI

/// 24 pt bottom status bar inside the content sheet (like Tag's StatusBar, Reeder §2 & §5).
struct StatusBar: View {
    @Bindable var store = DocumentStore.shared

    var body: some View {
        HStack(spacing: 10) {
            // Left: active tool hint or page info
            if store.document != nil {
                Text("Pagina \(store.currentPageIndex + 1) di \(store.pageCount)")
                    .foregroundStyle(Color.soft)
                    .monospacedDigit()

                if !store.currentPageSizeDescription.isEmpty {
                    Text("·").foregroundStyle(Color.quiet)
                    Text(store.currentPageSizeDescription)
                        .foregroundStyle(Color.quiet)
                        .monospacedDigit()
                }

                if !store.formattedFileSize.isEmpty {
                    Text("·").foregroundStyle(Color.quiet)
                    Text(store.formattedFileSize)
                        .foregroundStyle(Color.quiet)
                        .monospacedDigit()
                }
            } else {
                Text("Nessun documento aperto")
                    .foregroundStyle(Color.quiet)
            }

            Spacer()

            // Center-right: busy spinner or brief toast message
            if let busy = store.busyMessage {
                HStack(spacing: 5) {
                    Text(busy).foregroundStyle(Color.quiet)
                    Spinner(size: 11)
                }
            } else if let toast = store.toastMessage {
                Text(toast)
                    .foregroundStyle(Color.soft)
                    .transition(.opacity)
            } else if store.activeTool != .pointer {
                HStack(spacing: 5) {
                    Text("Strumento: \(store.activeTool.rawValue)")
                        .foregroundStyle(Color.soft)
                    QuietButton(title: "Esci", size: TypeScale.small) {
                        store.activeTool = .pointer
                    }
                }
            }

            // Right: display layout & zoom controls (only in Reader mode)
            if store.document != nil && store.viewMode == .reader {
                Hairline(vertical: true).frame(height: 12)

                HStack(spacing: 2) {
                    ForEach(DisplayLayoutMode.allCases) { mode in
                        IconButton(
                            symbol: mode.symbol,
                            size: 20,
                            symbolSize: 10,
                            weight: .medium,
                            active: store.displayLayout == mode,
                            label: "Vista: \(mode.rawValue)"
                        ) {
                            store.setDisplayLayout(mode)
                        }
                    }
                }

                Hairline(vertical: true).frame(height: 12)

                HStack(spacing: 2) {
                    IconButton(symbol: "minus", size: 20, symbolSize: 10, weight: .semibold, label: "Riduci zoom (⌘-)") {
                        store.zoomOut()
                    }
                    Button {
                        store.fitPage()
                    } label: {
                        Text("\(Int((store.zoomScale * 100).rounded()))%")
                            .font(.system(size: TypeScale.small).monospacedDigit())
                            .foregroundStyle(Color.quiet)
                            .frame(minWidth: 38)
                    }
                    .buttonStyle(.plain)
                    .help("Adatta alla finestra (⌘9)")
                    IconButton(symbol: "plus", size: 20, symbolSize: 10, weight: .semibold, label: "Aumenta zoom (⌘+)") {
                        store.zoomIn()
                    }
                }
            }
        }
        .font(.system(size: TypeScale.small))
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(Color.page)
        .overlay(alignment: .top) { Hairline() }
    }
}
