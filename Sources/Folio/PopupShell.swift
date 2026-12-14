import AppKit
import SwiftUI

/// Dimmed backdrop behind Reeder modal panels (§3, §14): 32% black, absorbs clicks and scroll wheel.
struct DimLayer: NSViewRepresentable {
    let onClick: () -> Void

    func makeNSView(context: Context) -> DimView {
        let v = DimView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.32).cgColor
        v.onClick = onClick
        return v
    }

    func updateNSView(_ v: DimView, context: Context) { v.onClick = onClick }

    final class DimView: NSView {
        var onClick: (() -> Void)?
        override func mouseDown(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) { onClick?() }
        override func scrollWheel(with event: NSEvent) {}
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}

/// Canonical Reeder modal popup (§3, §14): `page` bg, corner 14, `edge` 1pt, black 28% shadow r24 y8,
/// top-left 26pt close button, Esc and outside-click dismissal.
struct PopupShell<Content: View, Footer: View>: View {
    let title: String
    var subtitle: String? = nil
    var maxWidth: CGFloat = 600
    let onClose: () -> Void
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        ZStack {
            DimLayer(onClick: onClose)
                .ignoresSafeArea()
                .accessibilityLabel("Chiudi")

            VStack(alignment: .leading, spacing: 0) {
                // Header: top-left close button + title
                HStack(alignment: .center, spacing: 10) {
                    IconButton(symbol: "xmark", size: 26, symbolSize: 11, weight: .bold, label: "Chiudi (Esc)", action: onClose)
                        .keyboardShortcut(.cancelAction)
                        .padding(.leading, -6)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.system(size: TypeScale.popupTitle, weight: .semibold))
                            .foregroundStyle(Color.strong)
                        if let subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.system(size: TypeScale.small))
                                .foregroundStyle(Color.quiet)
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal, 22)
                .padding(.top, 16)
                .padding(.bottom, 12)

                Hairline()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        content()
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 16)
                    .overlayScroller()
                }
                .frame(maxHeight: 560)

                Hairline()

                HStack(spacing: 10) {
                    footer()
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
            }
            .frame(maxWidth: maxWidth)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.page)
                    .shadow(color: .black.opacity(0.28), radius: 24, y: 8)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.edge, lineWidth: 1)
            )
            .padding(.horizontal, 48)
            .padding(.vertical, 32)
        }
        .tint(.primary)
        .focusEffectDisabled()
    }
}
