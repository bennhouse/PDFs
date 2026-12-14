import AppKit
import FolioCore
import SwiftUI

struct FolioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        ClickAway.install()
        KeyboardNavigation.install()
    }

    var body: some Scene {
        Window("PDFs", id: "main") {
            ContentView()
        }
        .defaultSize(width: 1280, height: 820)
        .windowStyle(.hiddenTitleBar)
        .commands { FolioCommands() }
    }
}

struct FolioCommands: SwiftUI.Commands {
    @Bindable var store = DocumentStore.shared

    var body: some SwiftUI.Commands {
        CommandGroup(replacing: .newItem) {
            Button("Apri PDF…") { store.openPanel() }
                .keyboardShortcut("o")
            Button("Nuova pagina con editor di testo…") { store.activeModal = .textEditor }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Nuovo PDF vuoto (A4)") { store.createNewBlankDocument() }
                .keyboardShortcut("n")
            Divider()
            Button("Unisci altri PDF…") { store.mergePDFPanel() }
                .disabled(store.document == nil)
        }

        CommandGroup(replacing: .saveItem) {
            Button("Salva") { store.save() }
                .keyboardShortcut("s")
                .disabled(store.document == nil)
            Button("Salva con nome…") { store.saveAs() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(store.document == nil)
            Divider()
            Button("Stampa…") { store.printDocument() }
                .keyboardShortcut("p")
                .disabled(store.document == nil)
            Button("Mostra nel Finder") { store.revealInFinder() }
                .disabled(store.fileURL == nil)
        }

        CommandGroup(replacing: .undoRedo) {
            Button(store.undoTitle) { store.undo() }
                .keyboardShortcut("z")
                .disabled(!store.canUndo)
            Button(store.redoTitle) { store.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!store.canRedo)
        }

        CommandMenu("Strumenti") {
            Button("Evidenzia testo selezionato") { store.highlightCurrentSelection(kind: .highlight) }
                .keyboardShortcut("h")
                .disabled(store.document == nil)
            Button("Sottolinea testo selezionato") { store.highlightCurrentSelection(kind: .underline) }
                .disabled(store.document == nil)
            Button("Barra testo selezionato") { store.highlightCurrentSelection(kind: .strikeOut) }
                .disabled(store.document == nil)
            Divider()
            Button("Modifica testo del PDF") {
                store.viewMode = .reader
                store.activeTool = store.activeTool == .freeText ? .pointer : .freeText
            }
            .keyboardShortcut("t")
            .disabled(store.document == nil)
            Button("Aggiungi nota adesiva") {
                store.viewMode = .reader
                store.activeTool = .stickyNote
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(store.document == nil)
            Divider()
            Button("Inserisci pagina con editor di testo…") { store.activeModal = .textEditor }
            Button("Estrai pagine…") { store.activeModal = .extract }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(store.document == nil)
            Button("Ridimensiona pagine…") { store.activeModal = .resize }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(store.document == nil)
            Button("Comprimi PDF…") { store.activeModal = .compress }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(store.document == nil)
            Divider()
            Button("Ruota pagina a sinistra") { store.rotateCurrentPage(by: -90) }
                .keyboardShortcut("l")
                .disabled(store.document == nil)
            Button("Ruota pagina a destra") { store.rotateCurrentPage(by: 90) }
                .keyboardShortcut("r")
                .disabled(store.document == nil)
            Button("Inserisci pagina bianca") { store.insertBlankPage(after: store.currentPageIndex) }
                .disabled(store.document == nil)
            Button("Metadati documento…") { store.activeModal = .metadata }
                .disabled(store.document == nil)
        }

        CommandMenu("Vista") {
            Button("Vista lettura") { store.viewMode = .reader }
                .keyboardShortcut("1")
                .disabled(store.document == nil)
            Button("Organizza pagine") { store.viewMode = .grid }
                .keyboardShortcut("2")
                .disabled(store.document == nil)
            Divider()
            Group {
                Button("Scorrimento continuo") { store.setDisplayLayout(.continuous) }
                    .keyboardShortcut("1", modifiers: [.command, .option])
                Button("Pagina singola") { store.setDisplayLayout(.single) }
                    .keyboardShortcut("2", modifiers: [.command, .option])
                Button("Due pagine affiancate alla volta") { store.setDisplayLayout(.twoUp) }
                    .keyboardShortcut("3", modifiers: [.command, .option])
                Button("Due pagine affiancate continue") { store.setDisplayLayout(.twoUpContinuous) }
                    .keyboardShortcut("4", modifiers: [.command, .option])
                Toggle("Prima pagina come copertina", isOn: $store.displaysAsBook)
            }
            .disabled(store.document == nil)
            Divider()
            Button("Mostra / nascondi barra laterale") {
                withAnimation(Motion.active) { store.sidebarVisible.toggle() }
            }
            .keyboardShortcut("s", modifiers: [.command, .option])
            Button("Cerca nel PDF") { store.showFind() }
                .keyboardShortcut("f")
                .disabled(store.document == nil)
            Divider()
            Button("Aumenta zoom") { store.zoomIn() }
                .keyboardShortcut("+")
                .disabled(store.document == nil)
            Button("Riduci zoom") { store.zoomOut() }
                .keyboardShortcut("-")
                .disabled(store.document == nil)
            Button("Dimensione reale") { store.resetZoom() }
                .keyboardShortcut("0")
                .disabled(store.document == nil)
            Button("Adatta alla finestra") { store.fitPage() }
                .keyboardShortcut("9")
                .disabled(store.document == nil)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            let pdfs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
            if let first = pdfs.first {
                DocumentStore.shared.open(url: first)
                if pdfs.count > 1 {
                    DocumentStore.shared.mergePDFs(urls: Array(pdfs.dropFirst()))
                }
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let store = DocumentStore.shared
            guard store.isDirty, store.document != nil else { return .terminateNow }
            let alert = NSAlert()
            alert.messageText = "Vuoi salvare le modifiche a \"\(store.documentTitle)\"?"
            alert.informativeText = "Se chiudi senza salvare, le modifiche non salvate andranno perse."
            alert.addButton(withTitle: "Salva")
            alert.addButton(withTitle: "Chiudi senza salvare")
            alert.addButton(withTitle: "Annulla")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                store.save()
                return store.isDirty ? .terminateCancel : .terminateNow
            case .alertSecondButtonReturn:
                return .terminateNow
            default:
                return .terminateCancel
            }
        }
    }
}
