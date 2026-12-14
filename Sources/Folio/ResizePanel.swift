import FolioCore
import PDFKit
import SwiftUI

/// Vector-preserving Page Resize panel supporting standard formats, percentage, custom dimensions,
/// orientation, Fit/Fill/Stretch/Canvas modes, margin padding, and live geometric preview.
struct ResizePanel: View {
    @Bindable var store = DocumentStore.shared
    let onClose: () -> Void

    enum Scope: String, CaseIterable, Identifiable {
        case all = "Tutte le pagine"
        case selected = "Selezionate"
        case range = "Intervallo"
        var id: String { rawValue }
    }

    @State private var scope: Scope = .all
    @State private var rangeText: String = ""
    @State private var preset: PagePaperPreset = .a4
    @State private var unit: PageUnit = .millimeters
    @State private var customWidthText: String = "210"
    @State private var customHeightText: String = "297"
    @State private var lockAspect: Bool = false
    @State private var scalePercent: Double = 100
    @State private var orientation: PageOrientationOption = .keepOriginal
    @State private var scaleMode: PDFResizer.ScaleMode = .fit
    @State private var marginMM: Double = 0
    @State private var working: Bool = false
    @State private var errorText: String?

    private var referenceSourceSize: CGSize {
        let idx = targetIndices?.sorted().first ?? store.currentPageIndex
        guard let page = store.document?.page(at: idx) else { return PagePaperPreset.a4.sizeInPoints }
        let b = page.bounds(for: .cropBox)
        let rot = ((page.rotation % 360) + 360) % 360
        return (rot == 90 || rot == 270) ? CGSize(width: b.height, height: b.width) : b.size
    }

    private var currentOptions: PDFResizer.Options {
        let wVal = Double(customWidthText.replacingOccurrences(of: ",", with: ".")) ?? 210
        let hVal = Double(customHeightText.replacingOccurrences(of: ",", with: ".")) ?? 297
        return PDFResizer.Options(
            preset: preset,
            customWidthPoints: unit.toPoints(max(10, wVal)),
            customHeightPoints: unit.toPoints(max(10, hVal)),
            scalePercent: scalePercent,
            orientation: orientation,
            scaleMode: scaleMode,
            marginPoints: PageUnit.millimeters.toPoints(marginMM)
        )
    }

    private var targetIndices: Set<Int>? {
        guard store.pageCount > 0 else { return nil }
        switch scope {
        case .all:
            return Set(0..<store.pageCount)
        case .selected:
            let sel = store.selectedPages.isEmpty ? Set([store.currentPageIndex]) : store.selectedPages
            return sel
        case .range:
            guard let list = try? PageRangeParser.parse(rangeText, pageCount: store.pageCount) else { return nil }
            return Set(list)
        }
    }

    var body: some View {
        PopupShell(
            title: "Ridimensiona pagine",
            subtitle: "Cambia formato, scala o margini mantenendo testo e vettori nitidi",
            maxWidth: 620,
            onClose: onClose
        ) {
            // Scope
            VStack(alignment: .leading, spacing: 8) {
                Text("Applica a")
                    .font(.system(size: TypeScale.small, weight: .semibold))
                    .foregroundStyle(Color.quiet)
                ReederSegmented(
                    options: Scope.allCases,
                    selection: $scope,
                    title: { $0.rawValue },
                    fontSize: TypeScale.small + 1
                )
                if scope == .range {
                    ReederField(placeholder: "Esempio: 1-3, 5", text: $rangeText, monospaced: true)
                }
            }

            Hairline()

            // Preset & dimensions + Geometric Preview side-by-side
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Formato di destinazione")
                            .font(.system(size: TypeScale.small, weight: .semibold))
                            .foregroundStyle(Color.quiet)
                        Picker("", selection: $preset) {
                            ForEach(PagePaperPreset.allCases) { p in
                                Text("\(p.rawValue) - \(p.subtitle)").tag(p)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }

                    if preset == .percentage {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Scala")
                                    .font(.system(size: TypeScale.body))
                                    .foregroundStyle(Color.strong)
                                Spacer()
                                Text("\(Int(scalePercent.rounded()))%")
                                    .font(.system(size: TypeScale.body, weight: .medium).monospacedDigit())
                                    .foregroundStyle(Color.soft)
                            }
                            Slider(value: $scalePercent, in: 25...250, step: 5)
                            HStack(spacing: 6) {
                                ForEach([50, 75, 125, 150], id: \.self) { pct in
                                    QuietButton(title: "\(pct)%", size: TypeScale.small) {
                                        scalePercent = Double(pct)
                                    }
                                }
                            }
                        }
                    } else if preset == .custom {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Larghezza").font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet)
                                ReederField(placeholder: "210", text: $customWidthText, monospaced: true)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Altezza").font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet)
                                ReederField(placeholder: "297", text: $customHeightText, monospaced: true)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Unità").font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet)
                                Picker("", selection: $unit) {
                                    ForEach(PageUnit.allCases) { u in Text(u.rawValue).tag(u) }
                                }
                                .labelsHidden()
                                .frame(width: 62)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Orientamento")
                            .font(.system(size: TypeScale.small, weight: .semibold))
                            .foregroundStyle(Color.quiet)
                        ReederSegmented(
                            options: PageOrientationOption.allCases,
                            selection: $orientation,
                            title: { $0.rawValue },
                            fontSize: TypeScale.small + 1
                        )
                    }
                }
                .frame(maxWidth: .infinity)

                // Live proportional diagram
                geometricPreview
                    .frame(width: 170)
            }

            Hairline()

            // Scaling mode & padding margin
            VStack(alignment: .leading, spacing: 10) {
                Text("Adattamento del contenuto")
                    .font(.system(size: TypeScale.small, weight: .semibold))
                    .foregroundStyle(Color.quiet)
                Picker("", selection: $scaleMode) {
                    ForEach(PDFResizer.ScaleMode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)

                HStack {
                    Text("Margine aggiuntivo")
                        .font(.system(size: TypeScale.body))
                        .foregroundStyle(Color.strong)
                    Spacer()
                    Text("\(Int(marginMM.rounded())) mm")
                        .font(.system(size: TypeScale.body, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color.soft)
                }
                Slider(value: $marginMM, in: 0...30, step: 1)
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
            QuietButton(title: "Ridimensiona pagine", prominent: true) {
                applyResize()
            }
            .disabled(targetIndices == nil || working)
        }
        .onAppear {
            let sel = store.selectedPages.isEmpty ? [store.currentPageIndex] : Array(store.selectedPages)
            rangeText = PageRangeParser.format(sel)
            let src = referenceSourceSize
            customWidthText = String(format: "%.0f", unit.fromPoints(src.width))
            customHeightText = String(format: "%.0f", unit.fromPoints(src.height))
        }
        .onChange(of: unit) { oldUnit, newUnit in
            let wPts = oldUnit.toPoints(Double(customWidthText.replacingOccurrences(of: ",", with: ".")) ?? 210)
            let hPts = oldUnit.toPoints(Double(customHeightText.replacingOccurrences(of: ",", with: ".")) ?? 297)
            let fmt = newUnit == .inches ? "%.2f" : "%.0f"
            customWidthText = String(format: fmt, newUnit.fromPoints(wPts))
            customHeightText = String(format: fmt, newUnit.fromPoints(hPts))
        }
    }

    private var geometricPreview: some View {
        let src = referenceSourceSize
        let dst = currentOptions.targetSize(for: src)
        let maxDim = max(src.width, src.height, dst.width, dst.height, 1)
        let scale = 92.0 / maxDim
        let dstW = max(24, dst.width * scale)
        let dstH = max(24, dst.height * scale)

        let insetPts = min(currentOptions.marginPoints, min(dst.width, dst.height) * 0.4)
        let contentBox = CGRect(origin: .zero, size: dst).insetBy(dx: insetPts, dy: insetPts)
        let drawn = PDFResizer.computeDrawRect(sourceSize: src, into: contentBox, mode: scaleMode)

        return VStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.emptyWellFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.emptyWellEdge, lineWidth: 1)
                    )

                // Target sheet representation
                ZStack(alignment: .bottomLeading) {
                    Rectangle()
                        .fill(Color.raised)
                        .frame(width: dstW, height: dstH)
                        .overlay(
                            // Clipped content rect representation
                            Rectangle()
                                .fill(Color.primary.opacity(0.11))
                                .frame(
                                    width: max(8, drawn.width * scale),
                                    height: max(8, drawn.height * scale)
                                )
                                .overlay(
                                    Rectangle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.75)
                                )
                        )
                        .clipped()
                        .overlay(Rectangle().strokeBorder(Color.edge, lineWidth: 1))
                        .shadow(color: Color.shadow, radius: 3, y: 1)
                }
            }
            .frame(height: 118)

            VStack(spacing: 2) {
                Text("Da \(PagePaperPreset.describe(src))")
                    .font(.system(size: TypeScale.small).monospacedDigit())
                    .foregroundStyle(Color.quiet)
                    .lineLimit(1)
                Text("A \(PagePaperPreset.describe(dst))")
                    .font(.system(size: TypeScale.small, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.strong)
                    .lineLimit(1)
            }
        }
    }

    private func applyResize() {
        guard let targets = targetIndices,
              let pdfData = store.document?.dataRepresentation()
        else { return }

        let opts = currentOptions
        working = true
        errorText = nil
        store.busyMessage = "Ridimensionamento pagine"

        Task {
            let result: Result<Data, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    return .success(try PDFResizer.resize(pdfData: pdfData, pageIndices: targets, options: opts))
                } catch {
                    return .failure(error)
                }
            }.value

            store.busyMessage = nil
            working = false

            switch result {
            case .success(let newData):
                let count = targets.count
                let msg = count == 1 ? "Ridimensionata 1 pagina" : "Ridimensionate \(count) pagine"
                store.replaceDocumentData(newData, actionName: "ridimensionamento pagine", toast: msg)
                onClose()
            case .failure(let err):
                errorText = err.localizedDescription
            }
        }
    }
}
