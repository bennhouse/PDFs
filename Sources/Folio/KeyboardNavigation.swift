import AppKit
import PDFKit

/// Handles keyboard scrolling and page turning (Up/Down/Left/Right, PageUp/PageDown, Space, Home/End)
/// regardless of which non-text control currently holds first responder, without ever interfering with
/// text fields, search bar, or modal popups.
@MainActor
enum KeyboardNavigation {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let handled = MainActor.assumeIsolated { handle(event) }
            return handled ? nil : event
        }
    }

    private static func handle(_ event: NSEvent) -> Bool {
        let store = DocumentStore.shared

        // Never intercept when no document is open, a modal/sheet/alert is active, or Cmd/Ctrl is held.
        guard store.document != nil,
              store.activeModal == nil,
              NSApp.modalWindow == nil,
              let window = event.window,
              window.attachedSheet == nil
        else { return false }

        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods.contains(.command) || mods.contains(.control) { return false }

        // Never intercept while typing inside any text field / search bar / rich editor.
        if let responder = window.firstResponder {
            if responder is NSTextView || responder is NSTextField { return false }
            if let tv = responder as? NSText, tv.isFieldEditor { return false }
        }

        switch store.viewMode {
        case .reader:
            return handleReaderKey(event, mods: mods, store: store)
        case .grid:
            return handleGridKey(event, mods: mods, store: store)
        }
    }

    private static func handleReaderKey(_ event: NSEvent, mods: NSEvent.ModifierFlags, store: DocumentStore) -> Bool {
        guard let pdfView = store.pdfView else { return false }
        let isContinuous = store.displayLayout.isContinuous

        switch event.keyCode {
        case 125: // Down arrow
            if !isContinuous || mods.contains(.option) {
                pdfView.goToNextPage(nil)
            } else {
                scroll(pdfView: pdfView, store: store, deltaY: mods.contains(.shift) ? 48 : 96)
            }
            return true

        case 126: // Up arrow
            if !isContinuous || mods.contains(.option) {
                pdfView.goToPreviousPage(nil)
            } else {
                scroll(pdfView: pdfView, store: store, deltaY: mods.contains(.shift) ? -48 : -96)
            }
            return true

        case 124: // Right arrow
            pdfView.goToNextPage(nil)
            return true

        case 123: // Left arrow
            pdfView.goToPreviousPage(nil)
            return true

        case 121: // Page Down
            if !isContinuous {
                pdfView.goToNextPage(nil)
            } else {
                scrollByPage(pdfView: pdfView, store: store, direction: 1)
            }
            return true

        case 116: // Page Up
            if !isContinuous {
                pdfView.goToPreviousPage(nil)
            } else {
                scrollByPage(pdfView: pdfView, store: store, direction: -1)
            }
            return true

        case 49: // Space / Shift+Space
            let dir: CGFloat = mods.contains(.shift) ? -1 : 1
            if !isContinuous {
                dir > 0 ? pdfView.goToNextPage(nil) : pdfView.goToPreviousPage(nil)
            } else {
                scrollByPage(pdfView: pdfView, store: store, direction: dir)
            }
            return true

        case 115: // Home
            pdfView.goToFirstPage(nil)
            return true

        case 119: // End
            pdfView.goToLastPage(nil)
            return true

        default:
            return false
        }
    }

    private static func handleGridKey(_ event: NSEvent, mods: NSEvent.ModifierFlags, store: DocumentStore) -> Bool {
        let total = store.pageCount
        guard total > 0 else { return false }
        let current = store.currentPageIndex
        let next: Int?

        switch event.keyCode {
        case 123, 126: // Left / Up
            next = max(0, current - 1)
        case 124, 125: // Right / Down
            next = min(total - 1, current + 1)
        case 115: // Home
            next = 0
        case 119: // End
            next = total - 1
        default:
            next = nil
        }

        guard let target = next else { return false }
        if mods.contains(.shift) {
            let anchor = store.selectedPages.min() ?? current
            let lo = min(anchor, target)
            let hi = max(anchor, target)
            store.selectedPages = Set(lo...hi)
        } else {
            store.selectedPages = [target]
        }
        store.currentPageIndex = target
        return true
    }

    /// Scrolls the PDFView's internal NSScrollView vertically: positive `deltaY` always scrolls visually DOWN.
    private static func scroll(pdfView: PDFView, store: DocumentStore, deltaY: CGFloat) {
        guard let sv = store.findScrollView(in: pdfView),
              let docView = sv.documentView
        else { return }

        let clip = sv.contentView
        let visible = clip.bounds
        let docBounds = docView.bounds
        let signedDelta = docView.isFlipped ? deltaY : -deltaY
        let maxY = max(docBounds.minY, docBounds.maxY - visible.height)
        let targetY = min(max(docBounds.minY, visible.origin.y + signedDelta), maxY)
        let nextOrigin = NSPoint(x: visible.origin.x, y: targetY)

        clip.setBoundsOrigin(nextOrigin)
        sv.reflectScrolledClipView(clip)
    }

    private static func scrollByPage(pdfView: PDFView, store: DocumentStore, direction: CGFloat) {
        guard let sv = store.findScrollView(in: pdfView) else { return }
        let step = max(120, sv.contentView.bounds.height * 0.85)
        scroll(pdfView: pdfView, store: store, deltaY: step * direction)
    }
}
