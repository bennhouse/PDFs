import AppKit
import FolioCore
import SwiftUI
import UniformTypeIdentifiers

/// PDF Compression popup panel with presets, DPI/JPEG/grayscale controls, and live before/after size preview.
struct CompressPanel: View {
    @Bindable var store = DocumentStore.shared
    let onClose: () -> Void

    @State private var preset: PDFCompressor.Preset = .vectorBalanced
    @State private var options = PDFCompressor.Preset.vectorBalanced.defaultOptions
    @State private var previewResult: PDFCompressor.Result?
    @State private var estimating = false
    @State private var errorText: String?
    @State private var estimateTask: Task<Void, Never>?

    var body: some View {
        PopupShell(
            title: "Comprimi PDF",
            subtitle: "Riduce il peso del file ottimizzando immagini e risoluzione",
            maxWidth: 560,
            onClose: onClose
        ) {
            // Preset picker
            VStack(alignment: .leading, spacing: 6) {
                Text("Profilo")
                    .font(.system(size: TypeScale.small, weight: .semibold))
                    .foregroundStyle(Color.quiet)
                Picker("", selection: $preset) {
                    ForEach(PDFCompressor.Preset.allCases) { p in
                        Text(p.rawValue).tag(p)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                Text(preset.summary)
                    .font(.system(size: TypeScale.small))
                    .foregroundStyle(Color.quiet)
            }

            Hairline()

            // Method
            VStack(alignment: .leading, spacing: 8) {
                Text("Metodo di compressione")
                    .font(.system(size: TypeScale.small, weight: .semibold))
                    .foregroundStyle(Color.quiet)
                ReederSegmented(
                    options: PDFCompressor.CompressionMode.allCases,
                    selection: $options.mode,
                    title: { $0.rawValue },
                    fontSize: TypeScale.small + 1
                )
            }

            // DPI & JPEG quality sliders
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Risoluzione immagini")
                        .font(.system(size: TypeScale.body))
                        .foregroundStyle(Color.strong)
                    Spacer()
                    Text("\(Int(options.dpi.rounded())) dpi")
                        .font(.system(size: TypeScale.body, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color.soft)
                }
                Slider(value: $options.dpi, in: 72...300, step: 1)

                HStack {
                    Text("Qualità JPEG")
                        .font(.system(size: TypeScale.body))
                        .foregroundStyle(Color.strong)
                    Spacer()
                    Text("\(Int((options.jpegQuality * 100).rounded()))%")
                        .font(.system(size: TypeScale.body, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color.soft)
                }
                Slider(value: $options.jpegQuality, in: 0.20...0.95, step: 0.01)

                HStack(spacing: 20) {
                    Toggle("Scala di grigi", isOn: $options.grayscale)
                        .font(.system(size: TypeScale.body))
                    Toggle("Rimuovi metadati", isOn: $options.stripMetadata)
                        .font(.system(size: TypeScale.body))
                }
            }

            Hairline()

            // Live Size Preview Box
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Originale")
                        .font(.system(size: TypeScale.small))
                        .foregroundStyle(Color.quiet)
                    Text(formatBytes(previewResult?.originalBytes ?? store.fileSizeBytes))
                        .font(.system(size: TypeScale.large, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color.strong)
                }

                Image(systemName: "arrow.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.quiet)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Stimato")
                        .font(.system(size: TypeScale.small))
                        .foregroundStyle(Color.quiet)
                    if estimating {
                        HStack(spacing: 6) {
                            Spinner(size: 12)
                            Text("Calcolo…")
                                .font(.system(size: TypeScale.body))
                                .foregroundStyle(Color.quiet)
                        }
                    } else if let res = previewResult {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(formatBytes(res.compressedBytes))
                                .font(.system(size: TypeScale.large, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Color.strong)
                            let pct = Int(res.savingsPercent.rounded())
                            Text(pct > 0 ? "-\(pct)%" : (pct == 0 ? "Invariato" : "+\(abs(pct))%"))
                                .font(.system(size: TypeScale.small, weight: .medium).monospacedDigit())
                                .foregroundStyle(Color.quiet)
                        }
                    } else {
                        Text("-")
                            .font(.system(size: TypeScale.large))
                            .foregroundStyle(Color.quiet)
                    }
                }

                Spacer()

                QuietButton(title: "Aggiorna stima", size: TypeScale.small) {
                    scheduleEstimate(immediate: true)
                }
                .disabled(estimating)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.emptyWellFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.emptyWellEdge, lineWidth: 1)
                    )
            )

            if let errorText {
                Text(errorText)
                    .font(.system(size: TypeScale.small))
                    .foregroundStyle(Color.soft)
            }
        } footer: {
            QuietButton(title: "Annulla", action: onClose)
            Spacer()
            QuietButton(title: "Salva copia…") {
                runCompression(saveAsCopy: true)
            }
            .disabled(estimating)
            QuietButton(title: "Applica al documento", prominent: true) {
                runCompression(saveAsCopy: false)
            }
            .disabled(estimating)
        }
        .onAppear { scheduleEstimate(immediate: true) }
        .onDisappear { estimateTask?.cancel() }
        .onChange(of: preset) { _, newPreset in
            if newPreset != .custom {
                options = newPreset.defaultOptions
            }
        }
        .onChange(of: options) { _, newVal in
            if preset != .custom && newVal != preset.defaultOptions {
                preset = .custom
            }
            scheduleEstimate(immediate: false)
        }
    }

    private func scheduleEstimate(immediate: Bool) {
        estimateTask?.cancel()
        guard let docData = store.document?.dataRepresentation() else { return }
        let capturedOptions = options
        estimating = true
        errorText = nil

        estimateTask = Task {
            if !immediate {
                try? await Task.sleep(for: .milliseconds(320))
            }
            guard !Task.isCancelled else { return }

            let outcome: Result<PDFCompressor.Result, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    return .success(try PDFCompressor.compress(pdfData: docData, options: capturedOptions))
                } catch {
                    return .failure(error)
                }
            }.value

            guard !Task.isCancelled else { return }
            estimating = false
            switch outcome {
            case .success(let res):
                previewResult = res
            case .failure(let err):
                errorText = err.localizedDescription
            }
        }
    }

    private func runCompression(saveAsCopy: Bool) {
        if let ready = previewResult {
            commitResult(ready, saveAsCopy: saveAsCopy)
            return
        }
        guard let docData = store.document?.dataRepresentation() else { return }
        let capturedOptions = options
        store.busyMessage = "Compressione PDF"
        estimating = true

        Task {
            let outcome: Result<PDFCompressor.Result, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    return .success(try PDFCompressor.compress(pdfData: docData, options: capturedOptions))
                } catch {
                    return .failure(error)
                }
            }.value
            store.busyMessage = nil
            estimating = false
            switch outcome {
            case .success(let res):
                commitResult(res, saveAsCopy: saveAsCopy)
            case .failure(let err):
                errorText = err.localizedDescription
            }
        }
    }

    private func commitResult(_ res: PDFCompressor.Result, saveAsCopy: Bool) {
        let pct = Int(res.savingsPercent.rounded())
        let summary = pct > 0
            ? "PDF compresso: \(formatBytes(res.compressedBytes)) (-\(pct)%)"
            : "PDF ottimizzato: \(formatBytes(res.compressedBytes))"

        if saveAsCopy {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            panel.canCreateDirectories = true
            let base = store.fileURL?.deletingPathExtension().lastPathComponent ?? "Documento"
            panel.nameFieldStringValue = "\(base)_compresso.pdf"
            panel.prompt = "Salva"
            if panel.runModal() == .OK, let url = panel.url {
                do {
                    try res.data.write(to: url, options: .atomic)
                    store.showToast("Salvata copia compressa (\(formatBytes(res.compressedBytes)))")
                    onClose()
                } catch {
                    errorText = "Salvataggio non riuscito: \(error.localizedDescription)"
                }
            }
        } else {
            store.replaceDocumentData(res.data, actionName: "compressione PDF", toast: summary)
            onClose()
        }
    }

    private func formatBytes(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(max(0, count)), countStyle: .file)
    }
}
