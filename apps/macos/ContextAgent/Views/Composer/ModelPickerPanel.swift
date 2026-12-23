import AppKit
import Observation
import SwiftUI

/// Where the open panel stands and how tall its card may get.
@MainActor
@Observable
final class ModelPickerPlacement {
    /// Over the chip, growing upwards, rather than under the composer.
    var isAbove = false
    var maxHeight: CGFloat = 460
    /// The card's own height, reported back so that clicks beside it count as outside.
    @ObservationIgnored var cardHeight: CGFloat = 0
}

/// Opens the model picker in a panel of its own, from the composer's card
/// (it goes in the card's background). A panel rather than the app's menu,
/// because the search field needs the keyboard, and rather than a native
/// popover, for the look of the menus and no arrow. It is a child window,
/// so it follows the main one.
struct ModelPickerPanel<Content: View>: NSViewRepresentable {
    let isPresented: Bool
    /// From the card's bottom edge up to the chip's top one.
    let chipTop: CGFloat
    let dismiss: () -> Void
    @ViewBuilder let content: (ModelPickerPlacement) -> Content

    func makeNSView(context: Context) -> ModelPickerAnchor { ModelPickerAnchor() }

    func updateNSView(_ view: ModelPickerAnchor, context: Context) {
        view.chipTop = chipTop
        view.dismiss = dismiss
        view.makeContent = { AnyView(content($0)) }
        view.isPresented = isPresented
    }

    static func dismantleNSView(_ view: ModelPickerAnchor, coordinator: ()) {
        guard view.isOpen else { return }
        view.close()
        // Not while SwiftUI is updating.
        DispatchQueue.main.async { view.dismiss() }
    }
}

final class ModelPickerAnchor: NSView {
    /// Room around the card for its shadow.
    static let margin: CGFloat = 40
    private static let gap: CGFloat = 8
    /// The card without a status line; what "has room" is measured against.
    private static let usualHeight: CGFloat = 363

    var chipTop: CGFloat = 0
    var dismiss: () -> Void = {}
    var makeContent: (ModelPickerPlacement) -> AnyView = { _ in AnyView(EmptyView()) }
    var isPresented = false {
        didSet { if isPresented != oldValue { sync() } }
    }
    var isOpen: Bool { panel != nil }

    private var panel: NSPanel?
    private var placement = ModelPickerPlacement()
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// ⌘⇧M from another tab presents the picker before the composer is on screen.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        sync()
    }

    private func sync() {
        guard isPresented, window != nil else { return close() }
        // Once this update has laid the composer out.
        DispatchQueue.main.async { [weak self] in
            guard let self, isPresented, panel == nil, let window else { return }
            open(from: window)
        }
    }

    private func open(from window: NSWindow) {
        window.layoutIfNeeded()
        let card = window.convertToScreen(convert(bounds, to: nil))
        let screen = ((window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame).insetBy(dx: 6, dy: 6)
        let under = card.minY - Self.gap, over = card.minY + chipTop + Self.gap
        // Inside the window where it fits, else anywhere on the screen.
        let areas = [screen.intersection(window.frame), screen]
        let placement = ModelPickerPlacement()
        placement.isAbove = {
            for area in areas {
                if under - area.minY >= Self.usualHeight { return false }
                if area.maxY - over >= Self.usualHeight { return true }
            }
            return screen.maxY - over > under - screen.minY
        }()
        placement.maxHeight = min(placement.isAbove ? screen.maxY - over : under - screen.minY, 460)
        self.placement = placement

        let size = NSSize(width: ModelPicker.width, height: placement.maxHeight)
        let x = min(max(card.maxX - size.width, screen.minX), screen.maxX - size.width)
        let frame = NSRect(origin: NSPoint(x: x, y: placement.isAbove ? over : under - size.height), size: size)

        let panel = KeyPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.title = "Models"
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.appearance = window.effectiveAppearance
        let hosting = NSHostingView(rootView: makeContent(placement))
        hosting.sizingOptions = []
        panel.contentView = hosting
        // Laid out and drawn before it shows, so nothing moves in after it.
        panel.setFrame(frame.insetBy(dx: -Self.margin, dy: -Self.margin), display: true)
        self.panel = panel
        window.addChildWindow(panel, ordered: .above)
        panel.makeKey()
        watch(window)
    }

    func close() {
        guard let panel else { return }
        self.panel = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        MenuPresenter.shared.close()
        let owner = panel.parent
        let hadKeyboard = panel.isKeyWindow
        owner?.removeChildWindow(panel)
        panel.orderOut(nil)
        if hadKeyboard { owner?.makeKey() }
    }

    /// A click elsewhere only closes the picker, as with the app's menus.
    private func watch(_ window: NSWindow) {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, !MenuPresenter.shared.isOpen, !self.isOnCard(event) else { return event }
                guard event.window === panel || event.window === panel.parent else { return event }
                if event.type != .scrollWheel { self.dismiss() }
                return nil
            }
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss() }
            },
            center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss() }
            },
        ]
    }

    private func isOnCard(_ event: NSEvent) -> Bool {
        guard let panel, event.window === panel else { return false }
        var card = NSRect(origin: .zero, size: panel.frame.size).insetBy(dx: Self.margin, dy: Self.margin)
        if !placement.isAbove { card.origin.y = card.maxY - placement.cardHeight }
        card.size.height = placement.cardHeight
        return card.contains(event.locationInWindow)
    }

    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }
}
