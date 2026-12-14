import AppKit
import SwiftUI

/// Typography scale from "Linee guida estetica - Reeder.md" §5.
enum TypeScale {
    static let title: CGFloat = 21
    static let popupTitle: CGFloat = 17
    static let large: CGFloat = 15
    static let body: CGFloat = 13
    static let small: CGFloat = 11
}

extension Color {
    static let strong = Color.primary
    static let soft = Color.primary.opacity(0.75)
    static let quiet = Color(nsColor: .secondaryLabelColor)

    /// Single colour for all hairlines and sheet/panel edges (§2).
    static let line = Color(nsColor: .folioLine)
    static let edge = Color.line

    /// Plane 1: top bar and sidebar.
    static let window = Color(nsColor: .windowBackgroundColor)
    /// Plane 2: main document sheet and modal panels.
    static let page = Color.adaptive(light: NSColor(white: 0.985, alpha: 1), dark: NSColor(white: 0.205, alpha: 1))
    /// Plane 3: raised controls (fields, selected segments, raised buttons).
    static let raised = Color.adaptive(light: .white, dark: NSColor(white: 0.27, alpha: 1))

    /// Flat selection fill (§2).
    static let selection = Color.adaptive(light: NSColor(white: 0, alpha: 0.10), dark: NSColor(white: 1, alpha: 0.12))
    /// Subtle recess behind segmented switchers (§17).
    static let well = Color.adaptive(light: NSColor(white: 0, alpha: 0.05), dark: NSColor(white: 0, alpha: 0.22))
    /// Empty-state sunken well (§13).
    static let emptyWellFill = Color.primary.opacity(0.035)
    static let emptyWellEdge = Color.primary.opacity(0.05)

    /// Shadows and edges (§2, §3).
    static let shadow = Color.adaptive(light: NSColor(white: 0, alpha: 0.08), dark: NSColor(white: 0, alpha: 0.40))
    static let raisedEdge = Color.adaptive(light: NSColor(white: 0, alpha: 0.08), dark: NSColor(white: 1, alpha: 0.07))
    static let raisedShadow = Color.adaptive(light: NSColor(white: 0, alpha: 0.06), dark: NSColor(white: 0, alpha: 0.25))

    static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }

    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: 1.0
        )
    }
}

extension NSColor {
    static let folioLine = NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.11)
            : NSColor(white: 0, alpha: 0.11)
    }

    static let folioCanvas = NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 0.175, alpha: 1.0)
            : NSColor(white: 0.945, alpha: 1.0)
    }
}

extension View {
    /// Plane 3 raised surface (§3): lighter fill, 1 pt raisedEdge, soft shadow.
    func raised<S: InsettableShape>(_ shape: S, strong: Bool = false) -> some View {
        background(
            shape.fill(Color.raised)
                .shadow(color: Color.raisedShadow, radius: strong ? 3 : 1.5, y: 1)
                .overlay(shape.strokeBorder(Color.raisedEdge, lineWidth: 1))
        )
    }
}

enum Motion {
    static let standard = Animation.timingCurve(0.3, 0, 0.2, 1, duration: 0.25)
    static let hover = Animation.easeOut(duration: 0.12)
    static let grid = Animation.timingCurve(0.3, 0, 0.2, 1, duration: 0.28)
    static let enter = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.36)

    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static var active: Animation { reduceMotion ? .easeOut(duration: 0.18) : standard }
}

struct Hairline: View {
    var vertical = false
    var body: some View {
        Rectangle()
            .fill(Color.line)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

/// Secondary text button (§7): 13 medium, padding 8x4, corner 6, hover fill 8%.
struct QuietButton: View {
    let title: String
    var size: CGFloat = TypeScale.body
    var prominent: Bool = false
    let action: () -> Void
    @State private var hover = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(
                    !isEnabled ? Color.primary.opacity(0.28) :
                    (prominent || hover ? Color.strong : Color.soft)
                )
                .padding(.horizontal, prominent ? 12 : 8)
                .padding(.vertical, prominent ? 6 : 4)
                .background {
                    if prominent {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.raised)
                            .shadow(color: Color.raisedShadow, radius: hover ? 2.5 : 1.5, y: 1)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(hover ? Color.primary.opacity(0.16) : Color.raisedEdge, lineWidth: 1)
                            )
                    } else {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(isEnabled && hover ? 0.08 : 0))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.hover) { hover = h } }
    }
}

/// Round icon button (§4, §7): 32 pt in top bar (symbol 15 medium), 26 pt in popups/controls.
struct IconButton: View {
    let symbol: String
    var size: CGFloat = 26
    var symbolSize: CGFloat = 12
    var weight: Font.Weight = .semibold
    var active: Bool = false
    var rotation: Double = 0
    let label: String
    let action: () -> Void
    @State private var hover = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: weight))
                .rotationEffect(.degrees(rotation))
                .foregroundStyle(
                    !isEnabled ? Color.primary.opacity(0.28) :
                    (active || hover ? Color.strong : Color.soft)
                )
                .frame(width: size, height: size)
                .background(
                    Circle().fill(
                        Color.primary.opacity(
                            !isEnabled ? 0 : (active ? 0.12 : (hover ? 0.12 : 0))
                        )
                    )
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .onHover { h in withAnimation(Motion.hover) { hover = h } }
    }
}

/// Round icon menu matching `IconButton`.
struct IconMenu<Content: View>: View {
    let symbol: String
    var size: CGFloat = 32
    var symbolSize: CGFloat = 15
    var weight: Font.Weight = .medium
    let label: String
    @ViewBuilder let content: () -> Content
    @State private var hover = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Menu {
            content()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: weight))
                .foregroundStyle(!isEnabled ? Color.primary.opacity(0.28) : (hover ? Color.strong : Color.soft))
                .frame(width: size, height: size)
                .background(Circle().fill(Color.primary.opacity(isEnabled && hover ? 0.12 : 0)))
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(width: size, height: size)
        .help(label)
        .accessibilityLabel(label)
        .onHover { h in withAnimation(Motion.hover) { hover = h } }
    }
}

/// Reeder segmented control (§9, §17): recessed `well`, selected segment `raised` sliding cleanly.
struct ReederSegmented<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var fontSize: CGFloat = TypeScale.body
    var verticalPadding: CGFloat = 4
    var horizontalPadding: CGFloat = 6
    @Namespace private var pillNS
    @State private var hovered: Option?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let selected = option == selection
                Button {
                    withAnimation(Motion.active) { selection = option }
                } label: {
                    Text(title(option))
                        .font(.system(size: fontSize, weight: selected ? .medium : .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .foregroundStyle(selected ? Color.strong : (hovered == option ? Color.strong : Color.soft))
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, horizontalPadding)
                        .padding(.vertical, verticalPadding)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(Color.raised)
                                    .shadow(color: Color.raisedShadow, radius: 1.5, y: 1)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .strokeBorder(Color.raisedEdge, lineWidth: 1)
                                    )
                                    .matchedGeometryEffect(id: "reeder-seg", in: pillNS)
                            } else if hovered == option {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(Color.primary.opacity(0.04))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { h in hovered = h ? option : (hovered == option ? nil : hovered) }
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.well)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.line, lineWidth: 1)
                )
        )
    }
}

/// Neutral raised text field with custom placeholder behind the text (§8) so it never shifts on focus.
struct ReederField: View {
    let placeholder: String
    @Binding var text: String
    var monospaced: Bool = false
    var onSubmit: (() -> Void)? = nil
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .leading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(.system(size: TypeScale.body))
                    .foregroundStyle(Color.quiet)
                    .allowsHitTesting(false)
            }
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(monospaced ? .system(size: TypeScale.body).monospacedDigit() : .system(size: TypeScale.body))
                .foregroundStyle(Color.strong)
                .focused($focused)
                .onSubmit { onSubmit?() }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.raised)
                .shadow(color: Color.raisedShadow, radius: focused ? 3 : 1.5, y: 1)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(focused ? Color.primary.opacity(0.18) : Color.raisedEdge, lineWidth: 1)
                )
        )
    }
}

/// Small neutral spinner (§13): 11-12 pt, 1.6 pt stroke, `soft`, 0.9 s turn (never system blue).
struct Spinner: View {
    var size: CGFloat = 12
    var color: Color = .soft
    @State private var turning = false

    var body: some View {
        Circle()
            .trim(from: 0.15, to: 0.85)
            .stroke(color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(turning ? 360 : 0))
            .onAppear {
                guard !Motion.reduceMotion else { return }
                withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { turning = true }
            }
    }
}

/// Enforces overlay scrollbars with no track so content never reflows (§16).
struct OverlayScroller: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ v: Probe, context: Context) { v.apply() }

    final class Probe: NSView {
        private var observers: [Any] = []
        private var styleWatch: NSKeyValueObservation?
        private weak var watched: NSScrollView?

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            apply()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            guard let sv = enclosingScrollView else { return }
            if sv.scrollerStyle != .overlay { sv.scrollerStyle = .overlay }
            sv.autohidesScrollers = true
            if sv.hasHorizontalScroller { sv.hasHorizontalScroller = false }
            guard watched !== sv else { return }
            watched = sv
            styleWatch = sv.observe(\.scrollerStyle, options: [.new]) { [weak self] sv, _ in
                guard sv.scrollerStyle != .overlay else { return }
                DispatchQueue.main.async { self?.apply() }
            }
            let nc = NotificationCenter.default
            observers.append(nc.addObserver(
                forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                DispatchQueue.main.async { self?.apply() }
            })
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}

extension View {
    func overlayScroller() -> some View {
        background(OverlayScroller().frame(width: 0, height: 0))
    }
}
