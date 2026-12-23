import SwiftUI
import AppKit

/// One borderless, non-activating panel that floats a hover card beside an
/// anchor (a hovered attachment). It never becomes key, so the composer
/// keeps the focus, and it ignores the mouse.
@MainActor
final class HoverCardPanel {
    static let shared = HoverCardPanel()

    private var panel: NSPanel?
    private var hosting: NSHostingView<AnyView>?
    /// The row the visible card belongs to.
    private weak var anchor: NSView?

    /// Shows `content` under `anchor` (the row's view) at once, leading edges
    /// aligned; above it when the screen ends first.
    func show<Content: View>(_ content: Content, beside anchor: NSView) {
        self.anchor = anchor
        present(AnyView(content), beside: anchor)
    }

    /// Hides the card, or with `anchor` only while it is that row's card:
    /// moving between rows can deliver the new row's enter before the old
    /// row's exit.
    func hide(from anchor: NSView? = nil) {
        if let anchor, anchor !== self.anchor { return }
        self.anchor = nil
        panel?.orderOut(nil)
    }

    private func present(_ content: AnyView, beside anchor: NSView) {
        guard let window = anchor.window else { return }
        let panel = self.panel ?? makePanel()
        let hosting = self.hosting ?? NSHostingView(rootView: AnyView(EmptyView()))
        if self.hosting == nil {
            self.hosting = hosting
            panel.contentView = hosting
        }
        hosting.rootView = content
        let size = hosting.fittingSize
        let row = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        // The 12 pt shadow margin is part of `size`.
        let x = min(max(row.minX - 12, screen.minX), screen.maxX - size.width)
        var y = row.minY - size.height + 6
        if y < screen.minY { y = row.maxY - 6 }
        y = min(max(y, screen.minY), screen.maxY - size.height)
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        panel.orderFront(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = true
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        self.panel = panel
        return panel
    }
}
