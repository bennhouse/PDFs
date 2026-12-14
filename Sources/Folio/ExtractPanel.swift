import AppKit
import FolioCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// Extracts chosen pages into a single new PDF, individual PDFs per page, or fixed-size chunks.
struct ExtractPanel: View {
    @Bindable var store = DocumentStore.shared
    let onClose: () -> Void

    @State private var rangeText: String = ""
    @State private var mode: PDFExtractor.Mode = .singleFile
    @State private var chunkSize: Int = 2
    @State private var removeFromOriginal: Bool = false
    @State private var openAfterExtract: Bool = true
    @State private var errorText: String?
    @State private var working: Bool = false

    private var parsedIndices: [Int]? {
        try? PageRangeParser.parse(rangeText, pageCount: store.pageCount)
    }

    private var validationError: String? {
        guard !rangeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        do {
            _ = try PageRangeParser.parse(rangeText, pageCount: store.pageCount)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    var body: some View {
        PopupShell(
            title: "Estrai pagine",
            subtitle: "Crea uno o più nuovi PDF dalle pagine scelte (\(store.pageCount) totali)",
            maxWidth: 540,
            onClose: onClose
        ) {
            // Range input + quick selection buttons
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Pagine da estrarre")
                        .font(.system(size: TypeScale.small, weight: .semibold))
                        .foregroundStyle(Color.quiet)
                    Spacer()
                    if let indices = parsedIndices {
                        Text(indices.count == 1 ? "1 pagina" : "\(indices.count) pagine")
                            .font(.system(size: TypeScale.small, weight: .medium).monospacedDigit())
                            .foregroundStyle(Color.soft)
                    }
                }

                ReederField(placeholder: "Esempio: 1, 3-5, 8-10", text: $rangeText, monospaced: true)

                if let validationError {
                    Text(validationError)
                        .font(.system(size: TypeScale.small))
                        .foregroundStyle(Color.soft)
                }

                HStack(spacing: 6) {
                    QuietButton(title: "Selezionate", size: TypeScale.small) {
                        let sel = store.selectedPages.isEmpty ? [store.currentPageIndex] : Array(store.selectedPages)
                        rangeText = PageRangeParser.format(sel)
                    }
                    QuietButton(title: "Corrente", size: TypeScale.small) {
                        rangeText = "\(store.currentPageIndex + 1)"
                    }
                    QuietButton(title: "Dispari", size: TypeScale.small) {
                        let odd = stride(from: 0, to: store.pageCount, by: 2).map { $0 }
                        rangeText = PageRangeParser.format(odd)
                    }
                    QuietButton(title: "Pari", size: TypeScale.small) {
                        let even = stride(from: 1, to: store.pageCount, by: 2).map { $0 }
                        rangeText = PageRangeParser.format(even)
                    }
                    QuietButton(title: "Tutte", size: TypeScale.small) {
                        rangeText = store.pageCount > 1 ? "1-\(store.pageCount)" : "1"
                    }
                }
            }

            Hairline()

            // Output mode
            VStack(alignment: .leading, spacing: 10) {
                Text("Modalità di creazione")
                    .font(.system(size: TypeScale.small, weight: .semibold))
                    .foregroundStyle(Color.quiet)

                ReederSegmented(
                    options: PDFExtractor.Mode.allCases,
                    selection: $mode,
                    title: { $0.rawValue },
                    fontSize: TypeScale.small + 1
                )

                if mode == .fixedChunks {
                    HStack {
                        Text("Pagine per ogni PDF")
                            .font(.system(size: TypeScale.body))
                            .foregroundStyle(Color.strong)
                        Spacer()
                        Stepper(value: $chunkSize, in: 1...max(1, store.pageCount)) {
                            Text("\(chunkSize)")
                                .font(.system(size: TypeScale.body, weight: .medium).monospacedDigit())
                                .frame(minWidth: 28, alignment: .trailing)
                        }
                    }
                }
            }

            Hairline()

            VStack(alignment: .leading, spacing: 8) {
                if mode == .singleFile {
                    Toggle("Apri il nuovo PDF in PDFs dopo l'estrazione", isOn: $openAfterExtract)
                        .font(.system(size: TypeScale.body))
                }
                Toggle("Rimuovi le pagine estratte dal documento originale", isOn: $removeFromOriginal)
                    .font(.system(size: TypeScale.body))
                    .disabled((parsedIndices?.count ?? 0) >= store.pageCount)
            }

            if let errorText {
                Text(errorText)
                    .font(.system(size: TypeScale.small))
                    .foregroundStyle(Color.soft)
            }
        } footer: {
            QuietButton(title: "Annulla", action: onClose)
            Spacer()
            if working {
                Spinner(size: 12)
            }
            QuietButton(
                title: mode == .singleFile ? "Crea nuovo PDF…" : "Scegli cartella ed estrai…",
                prominent: true
            ) {
                performExtraction()
            }
            .disabled(parsedIndices == nil || working)
        }
        .onAppear {
            let initial = store.selectedPages.isEmpty ? [store.currentPageIndex] : Array(store.selectedPages)
            rangeText = PageRangeParser.format(initial)
        }
    }

    private func performExtraction() {
        guard let indices = parsedIndices,
              let sourceData = store.document?.dataRepresentation()
        else { return }

        let baseName = store.fileURL?.deletingPathExtension().lastPathComponent ?? "Documento"

        if mode == .singleFile {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = "\(baseName)_estratto.pdf"
            panel.prompt = "Estrai"
            guard panel.runModal() == .OK, let destURL = panel.url else { return }

            working = true
            errorText = nil
            Task {
                let result: Result<[PDFExtractor.ExtractedDocument], Error> = await Task.detached(priority: .userInitiated) {
                    do {
                        return .success(try PDFExtractor.extract(from: sourceData, pageIndices: indices, mode: .singleFile))
                    } catch {
                        return .failure(error)
                    }
                }.value

                working = false
                switch result {
                case .success(let docs):
                    guard let first = docs.first else { return }
                    do {
                        try first.data.write(to: destURL, options: .atomic)
                        if removeFromOriginal && indices.count < store.pageCount {
                            store.deletePages(Set(indices))
                        }
                        if openAfterExtract {
                            store.open(url: destURL)
                        } else {
                            NSWorkspace.shared.activateFileViewerSelecting([destURL])
                        }
                        store.showToast("Creato \(destURL.lastPathComponent)")
                        onClose()
                    } catch {
                        errorText = "Scrittura non riuscita: \(error.localizedDescription)"
                    }
                case .failure(let err):
                    errorText = err.localizedDescription
                }
            }
        } else {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.prompt = "Salva qui"
            panel.message = "Scegli la cartella in cui creare i nuovi file PDF"
            guard panel.runModal() == .OK, let folderURL = panel.url else { return }

            let capturedMode = mode
            let capturedChunk = chunkSize
            working = true
            errorText = nil
            Task {
                let result: Result<[PDFExtractor.ExtractedDocument], Error> = await Task.detached(priority: .userInitiated) {
                    do {
                        return .success(try PDFExtractor.extract(from: sourceData, pageIndices: indices, mode: capturedMode, chunkSize: capturedChunk))
                    } catch {
                        return .failure(error)
                    }
                }.value

                working = false
                switch result {
                case .success(let docs):
                    do {
                        var createdURLs: [URL] = []
                        for item in docs {
                            let url = folderURL.appendingPathComponent("\(baseName)_\(item.suggestedSuffix).pdf")
                            try item.data.write(to: url, options: .atomic)
                            createdURLs.append(url)
                        }
                        if removeFromOriginal && indices.count < store.pageCount {
                            store.deletePages(Set(indices))
                        }
                        if !createdURLs.isEmpty {
                            NSWorkspace.shared.activateFileViewerSelecting(createdURLs)
                        }
                        store.showToast("Creati \(createdURLs.count) nuovi file PDF")
                        onClose()
                    } catch {
                        errorText = "Scrittura non riuscita: \(error.localizedDescription)"
                    }
                case .failure(let err):
                    errorText = err.localizedDescription
                }
            }
        }
    }
}
