import SwiftUI

/// Inline Reeder find bar pinned at the top of the content sheet (§8).
struct FindBar: View {
    @Bindable var store = DocumentStore.shared
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.quiet)
                ZStack(alignment: .leading) {
                    if store.searchQuery.isEmpty {
                        Text("Cerca nel documento…")
                            .font(.system(size: TypeScale.body))
                            .foregroundStyle(Color.quiet)
                            .allowsHitTesting(false)
                    }
                    TextField("", text: $store.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: TypeScale.body))
                        .foregroundStyle(Color.strong)
                        .focused($focused)
                        .onSubmit { store.nextSearchMatch() }
                }
                if !store.searchQuery.isEmpty {
                    IconButton(symbol: "xmark.circle.fill", size: 18, symbolSize: 11, label: "Svuota ricerca") {
                        store.performSearch("")
                    }
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .frame(maxWidth: 320)
            .raised(RoundedRectangle(cornerRadius: 7, style: .continuous), strong: focused)

            if !store.searchQuery.isEmpty {
                Text(store.searchMatches.isEmpty
                     ? "Nessun risultato"
                     : "\(store.currentMatchIndex + 1) di \(store.searchMatches.count)")
                    .font(.system(size: TypeScale.small).monospacedDigit())
                    .foregroundStyle(Color.quiet)
            }

            IconButton(symbol: "chevron.up", size: 24, symbolSize: 11, label: "Risultato precedente") {
                store.previousSearchMatch()
            }
            .disabled(store.searchMatches.isEmpty)

            IconButton(symbol: "chevron.down", size: 24, symbolSize: 11, label: "Risultato successivo") {
                store.nextSearchMatch()
            }
            .disabled(store.searchMatches.isEmpty)

            Spacer()

            IconButton(symbol: "xmark", size: 24, symbolSize: 10, weight: .bold, label: "Chiudi ricerca (Esc)") {
                store.hideFind()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color.page)
        .overlay(alignment: .bottom) { Hairline() }
        .onAppear { focused = true }
        .onChange(of: store.searchQuery) { _, newValue in
            store.performSearch(newValue)
        }
    }
}
