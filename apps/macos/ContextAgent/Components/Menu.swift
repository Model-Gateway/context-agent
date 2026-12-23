import AppKit
import Observation
import SwiftUI

// The app's own menus, in place of the system's: `MenuButton` opens one from
// a control, `.rightClickMenu` from a right-click. Both list `MenuEntry`s.
//
//     MenuButton {
//         MenuEntry("Copy path", icon: Icons.copy) { copy() }
//         MenuEntry.divider
//         MenuEntry("Discard…", icon: Icons.discard, isDestructive: true) { discard() }.disabled(busy)
//     } label: { … }

// MARK: - Entries

/// A line of a menu: something to do, a heading, or a divider.
struct MenuEntry {
    enum Kind { case action, heading, divider }

    var kind = Kind.action
    var title = ""
    var icon: String?
    /// A picture instead of `icon` (another app's icon).
    var image: NSImage?
    /// The icon's colour, when it means something.
    var tint: Color?
    /// A few quiet words after the title.
    var note: String?
    /// At the trailing edge: a shortcut, or another name for the action.
    var hint: String?
    var isChecked = false
    var isDestructive = false
    var isDisabled = false
    var action: @MainActor () -> Void = {}

    init(
        _ title: String, icon: String? = nil, image: NSImage? = nil, tint: Color? = nil, note: String? = nil, hint: String? = nil,
        isChecked: Bool = false, isDestructive: Bool = false, action: @escaping @MainActor () -> Void
    ) {
        self.title = title
        self.icon = icon
        self.image = image
        self.tint = tint
        self.note = note
        self.hint = hint
        self.isChecked = isChecked
        self.isDestructive = isDestructive
        self.action = action
    }

    private init(kind: Kind, title: String = "") {
        self.kind = kind
        self.title = title
    }

    static let divider = MenuEntry(kind: .divider)
    static func heading(_ title: String) -> MenuEntry { MenuEntry(kind: .heading, title: title) }

    func disabled(_ disabled: Bool) -> MenuEntry {
        var entry = self
        entry.isDisabled = disabled
        return entry
    }

    var isSelectable: Bool { kind == .action && !isDisabled }

    fileprivate var height: CGFloat {
        switch kind {
        case .action: return 30
        case .heading: return 26
        case .divider: return 9
        }
    }

    @MainActor fileprivate var titleWidth: CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: Theme.Font.nsUI(13)]).width) + 1
    }

    /// The width its texts need, with the row's padding.
    @MainActor fileprivate var width: CGFloat {
        func measure(_ text: String?, _ size: CGFloat) -> CGFloat {
            text.map { ceil(($0 as NSString).size(withAttributes: [.font: Theme.Font.nsUI(size)]).width) } ?? 0
        }
        guard kind == .action else { return measure(title, 12) + 16 }
        var width = 16 + measure(title, 13)
        if icon != nil || image != nil { width += 14 + 9 }
        if note != nil { width += 8 + measure(note, 12) }
        if hint != nil { width += 16 + measure(hint, 12) }
        if isChecked { width += 13 + 12 }
        return width + 2
    }
}

@resultBuilder
enum MenuBuilder {
    static func buildExpression(_ entry: MenuEntry) -> [MenuEntry] { [entry] }
    static func buildExpression(_ entries: [MenuEntry]) -> [MenuEntry] { entries }
    static func buildBlock(_ parts: [MenuEntry]...) -> [MenuEntry] { parts.flatMap { $0 } }
    static func buildOptional(_ part: [MenuEntry]?) -> [MenuEntry] { part ?? [] }
    static func buildEither(first part: [MenuEntry]) -> [MenuEntry] { part }
    static func buildEither(second part: [MenuEntry]) -> [MenuEntry] { part }
    static func buildArray(_ parts: [[MenuEntry]]) -> [MenuEntry] { parts.flatMap { $0 } }
}

// MARK: - Opening one

/// Hands the hosting `NSView` of a row to `HoverCardPanel` (the anchor).
final class HoverAnchor {
    weak var view: NSView?
}

struct HoverAnchorView: NSViewRepresentable {
    let anchor: HoverAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        anchor.view = nsView
    }
}

/// A button that opens a menu under itself, or above where that fits better.
struct MenuButton<Label: View>: View {
    var alignment: HorizontalAlignment = .leading
    /// Over the button rather than under it, for controls low in the window.
    var above = false
    /// At least this wide.
    var width: CGFloat = 220
    @MenuBuilder let entries: @MainActor () -> [MenuEntry]
    @ViewBuilder let label: Label

    @State private var anchor = HoverAnchor()

    var body: some View {
        Button {
            guard let view = anchor.view else { return }
            MenuPresenter.shared.open(entries(), from: view, alignment: alignment, above: above, width: width)
        } label: {
            label
        }
        .buttonStyle(BareButtonStyle())
        .background(HoverAnchorView(anchor: anchor))
    }
}

/// A menu that picks one of a few values, drawn as a control.
struct MenuPicker<Value: Hashable>: View {
    struct Option {
        var value: Value
        var title: String
        var image: NSImage?
    }

    let label: String
    @Binding var selection: Value
    let options: [Option]
    /// Entries under the options.
    @MenuBuilder var more: @MainActor () -> [MenuEntry]

    /// Shown while the value is none of the options.
    let placeholder: String

    @Environment(\.isEnabled) private var isEnabled

    init(_ label: String, selection: Binding<Value>, options: [Option], placeholder: String = "Choose…", @MenuBuilder more: @escaping @MainActor () -> [MenuEntry] = { [] }) {
        self.label = label
        _selection = selection
        self.options = options
        self.placeholder = placeholder
        self.more = more
    }

    var body: some View {
        let current = options.first { $0.value == selection }
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        MenuButton {
            for option in options {
                MenuEntry(option.title, image: option.image, isChecked: option.value == selection) { selection = option.value }
            }
            MenuEntry.divider
            more()
        } label: {
            HStack(spacing: 7) {
                if let image = current?.image {
                    Image(nsImage: image).resizable().frame(width: 14, height: 14)
                }
                Text(verbatim: current?.title ?? placeholder)
                    .font(Theme.Font.secondary)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Image(icon: Icons.chevronDown)
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .frame(height: 28)
            .background(Theme.surface, in: shape)
            .overlay(shape.strokeBorder(Theme.borderStrong, lineWidth: 1))
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.45)
        }
        .accessibilityLabel(label)
        .accessibilityValue(current?.title ?? placeholder)
    }
}

extension View {
    /// Opens a menu where the view is right-clicked (or control-clicked).
    /// Of nested views the smallest one's menu opens.
    func rightClickMenu(@MenuBuilder _ entries: @escaping @MainActor () -> [MenuEntry]) -> some View {
        modifier(RightClickMenu(entries: entries))
    }

    /// Keeps the menus of whatever this view covers closed.
    func blocksRightClickMenus() -> some View {
        background(RightClickArea(entries: nil))
    }
}

private struct RightClickMenu: ViewModifier {
    let entries: @MainActor () -> [MenuEntry]
    @State private var anchor = HoverAnchor()

    func body(content: Content) -> some View {
        content
            .background(RightClickArea(entries: entries, anchor: anchor))
            .accessibilityAction(named: "Show menu") {
                guard let view = anchor.view else { return }
                MenuPresenter.shared.open(entries(), from: view)
            }
    }
}

private struct RightClickArea: NSViewRepresentable {
    /// nil: nothing opens here, nor in what lies under it.
    let entries: (@MainActor () -> [MenuEntry])?
    var anchor: HoverAnchor?

    func makeNSView(context: Context) -> RightClickView { RightClickView() }

    func updateNSView(_ view: RightClickView, context: Context) {
        view.entries = entries
        view.isEnabled = context.environment.isEnabled
        anchor?.view = view
    }
}

/// Marks where a right-click menu opens. It takes no events itself:
/// `MenuPresenter` looks the click up among these, so that the views on top
/// keep their clicks, drags and hover.
private final class RightClickView: NSView {
    var entries: (@MainActor () -> [MenuEntry])?
    var isEnabled = true

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { MenuPresenter.shared.areas.remove(self) } else { MenuPresenter.shared.areas.add(self) }
    }

    /// Within `bounds` too: a view that does not clip has a `visibleRect` as
    /// large as what its scroll view shows.
    func contains(_ point: NSPoint) -> Bool {
        !isHiddenOrHasHiddenAncestor && bounds.intersection(visibleRect).contains(convert(point, from: nil))
    }
}

// MARK: - The open menu

@MainActor
@Observable
private final class MenuModel {
    static let padding: CGFloat = 5
    static let spacing: CGFloat = 1

    let entries: [MenuEntry]
    let width: CGFloat
    /// Lines the notes up in a column where every entry has one.
    let titleWidth: CGFloat?
    /// The card's height; less than `contentHeight` where the screen is short.
    var height: CGFloat = 0
    var highlighted: Int?
    var offset: CGFloat = 0

    init(entries: [MenuEntry], width: CGFloat) {
        self.entries = entries
        let actions = entries.filter { $0.kind == .action }
        if let widest = actions.map(\.titleWidth).max(), actions.allSatisfy({ $0.note != nil }) {
            titleWidth = widest
            let needed = actions.map { $0.width - $0.titleWidth }.max() ?? 0
            self.width = max(width, needed + widest + 8 + 2 * Self.padding)
        } else {
            titleWidth = nil
            self.width = width
        }
        height = contentHeight
    }

    var contentHeight: CGFloat {
        entries.reduce(0) { $0 + $1.height } + CGFloat(max(0, entries.count - 1)) * Self.spacing + 2 * Self.padding
    }

    private func top(of index: Int) -> CGFloat {
        entries[..<index].reduce(Self.padding) { $0 + $1.height + Self.spacing }
    }

    /// The entry at a point of the card, y down.
    func index(at point: CGPoint) -> Int? {
        guard point.x >= 0, point.x <= width, point.y >= 0, point.y <= height else { return nil }
        let y = point.y + offset
        return entries.indices.first { y >= top(of: $0) && y < top(of: $0) + entries[$0].height + Self.spacing }
    }

    func scroll(by delta: CGFloat) {
        offset = min(max(offset + delta, 0), max(0, contentHeight - height))
    }

    func highlight(_ index: Int, reveal: Bool = false) {
        highlighted = index
        guard reveal else { return }
        let first = top(of: index) - Self.padding, last = top(of: index) + entries[index].height + Self.padding
        if first < offset { offset = first } else if last > offset + height { offset = last - height }
    }

    /// ↑ ↓, over headings, dividers and what is off, around the ends.
    func move(_ step: Int) {
        let selectable = entries.indices.filter { entries[$0].isSelectable }
        guard !selectable.isEmpty else { return }
        guard let highlighted, let position = selectable.firstIndex(of: highlighted) else {
            return highlight(step > 0 ? selectable[0] : selectable[selectable.count - 1], reveal: true)
        }
        highlight(selectable[(position + step + selectable.count) % selectable.count], reveal: true)
    }

    /// The next entry starting with a typed letter.
    func jump(to letter: String) {
        let matches = entries.indices.filter { entries[$0].isSelectable && entries[$0].title.lowercased().hasPrefix(letter.lowercased()) }
        guard let next = matches.first(where: { $0 > highlighted ?? -1 }) ?? matches.first else { return }
        highlight(next, reveal: true)
    }
}

/// Shows one menu at a time in a panel that never takes the keyboard focus
/// from the window: while it is open, keys and clicks come here first.
@MainActor
final class MenuPresenter {
    static let shared = MenuPresenter()

    /// Room around the card for its shadow.
    fileprivate static let margin: CGFloat = 40
    /// Between a control and its menu.
    private static let gap: CGFloat = 6

    fileprivate let areas = NSHashTable<RightClickView>.weakObjects()
    private var panel: NSPanel?
    /// The window the menu belongs to; it closes when that moves.
    private weak var owner: NSWindow?
    private var model: MenuModel?
    /// Where the right mouse button went down, to choose by dragging.
    private var pressed: NSPoint?
    private var monitor: Any?

    var isOpen: Bool { model != nil }

    private init() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .keyDown, .scrollWheel,
        ]) { event in
            MainActor.assumeIsolated { MenuPresenter.shared.handle(event) }
        }
        for name in [NSApplication.didResignActiveNotification, NSWindow.didResizeNotification, NSWindow.didMoveNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated {
                    if window == nil || window === MenuPresenter.shared.owner { MenuPresenter.shared.close() }
                }
            }
        }
    }

    /// Under (or above) a control, their edges aligned.
    func open(_ entries: [MenuEntry], from view: NSView, alignment: HorizontalAlignment = .leading, above: Bool = false, width: CGFloat = 220) {
        guard let window = view.window else { return }
        let control = window.convertToScreen(view.convert(view.bounds, to: nil))
        present(entries, in: window, width: width) { size, screen in
            let x = alignment == .trailing ? control.maxX - size.width : control.minX
            let over = control.maxY + Self.gap, under = control.minY - Self.gap - size.height
            let fitsOver = over + size.height <= screen.maxY, fitsUnder = under >= screen.minY
            return NSPoint(x: x, y: above ? (fitsOver || !fitsUnder ? over : under) : (fitsUnder || !fitsOver ? under : over))
        }
    }

    /// At a point of the window.
    func open(_ entries: [MenuEntry], at point: NSPoint, in window: NSWindow) {
        let point = window.convertPoint(toScreen: point)
        present(entries, in: window, width: 220) { size, screen in
            let under = point.y - size.height
            return NSPoint(x: point.x + size.width > screen.maxX ? point.x - size.width : point.x + 1, y: under >= screen.minY ? under : point.y)
        }
        pressed = point
    }

    /// `origin`: the card's bottom left corner, for its size and the screen.
    private func present(_ entries: [MenuEntry], in window: NSWindow, width: CGFloat, origin: (NSSize, NSRect) -> NSPoint) {
        close()
        let entries = Self.tidy(entries)
        guard entries.contains(where: { $0.kind == .action }) else { return }
        let widest = entries.map(\.width).max() ?? 0
        let model = MenuModel(entries: entries, width: min(max(width, widest + 2 * MenuModel.padding), max(width, 460)))
        let screen = ((window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame).insetBy(dx: 6, dy: 6)
        model.height = min(model.contentHeight, 520, screen.height)
        if let current = entries.firstIndex(where: { $0.isChecked && $0.isSelectable }) { model.highlight(current, reveal: true) }

        let size = NSSize(width: model.width, height: model.height)
        var corner = origin(size, screen)
        corner.x = min(max(corner.x, screen.minX), screen.maxX - size.width)
        corner.y = min(max(corner.y, screen.minY), screen.maxY - size.height)

        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.appearance = window.effectiveAppearance
        let hosting = MenuHostingView(rootView: MenuCard(model: model))
        hosting.sizingOptions = []
        panel.contentView = hosting
        panel.setFrame(NSRect(origin: corner, size: size).insetBy(dx: -Self.margin, dy: -Self.margin), display: true)
        self.panel = panel
        self.model = model
        owner = window
        panel.orderFront(nil)
        NSAccessibility.post(element: hosting, notification: .created)
    }

    func close() {
        pressed = nil
        model = nil
        guard let panel else { return }
        self.panel = nil
        panel.orderOut(nil)
    }

    /// Closes the menu, then does what the entry says.
    fileprivate func choose(_ index: Int?) {
        guard let model, let index, model.entries.indices.contains(index), model.entries[index].isSelectable else { return }
        let action = model.entries[index].action
        close()
        action()
    }

    /// Whether the open menu offers the entry, for the self-test.
    func has(titled title: String) -> Bool {
        model?.entries.contains { $0.title == title && $0.isSelectable } == true
    }

    /// The self-test's way to pick an entry.
    func choose(titled title: String) -> Bool {
        guard let index = model?.entries.firstIndex(where: { $0.title == title && $0.isSelectable }) else { return false }
        choose(index)
        return true
    }

    fileprivate func hover(_ point: NSPoint?) {
        guard let model else { return }
        let index = point.flatMap { model.index(at: $0) }
        model.highlighted = index.flatMap { model.entries[$0].isSelectable ? $0 : nil }
    }

    /// Conditions around entries can leave dividers at the ends or in pairs.
    private static func tidy(_ entries: [MenuEntry]) -> [MenuEntry] {
        var result: [MenuEntry] = []
        for entry in entries where entry.kind != .divider || (result.last.map { $0.kind != .divider } ?? false) { result.append(entry) }
        if result.last?.kind == .divider { result.removeLast() }
        return result
    }

    // MARK: Events

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let model else { return openForRightClick(event) ? nil : event }
        switch event.type {
        case .keyDown:
            return handle(key: event, model: model) ? nil : event
        case .scrollWheel:
            if cardPoint(event) != nil { model.scroll(by: -event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 10)) }
            return nil
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            guard cardPoint(event) == nil else { return nil }
            // Clicking away only closes the menu; a right-click may open the next one.
            close()
            return event.type == .rightMouseDown && !openForRightClick(event) ? event : nil
        case .leftMouseDragged, .rightMouseDragged:
            if pressed != nil || cardPoint(event) != nil { hover(cardPoint(event)) }
            return nil
        case .leftMouseUp, .rightMouseUp:
            // The button of the click that opened the menu, let go in place.
            if let pressed, let released = screenPoint(event), hypot(released.x - pressed.x, released.y - pressed.y) < 4 {
                self.pressed = nil
                return nil
            }
            if let point = cardPoint(event) { choose(model.index(at: point)) } else if pressed != nil { close() }
            return nil
        default:
            return event
        }
    }

    private func handle(key event: NSEvent, model: MenuModel) -> Bool {
        // A shortcut goes on to the window.
        if !event.modifierFlags.intersection([.command, .control]).isEmpty {
            close()
            return false
        }
        switch event.keyCode {
        case 53, 48: close() // Esc, Tab
        case 125: model.move(1)
        case 126: model.move(-1)
        case 36, 76, 49: choose(model.highlighted) // Return, Enter, Space
        default:
            if let letter = event.charactersIgnoringModifiers, letter.count == 1 { model.jump(to: letter) }
        }
        return true
    }

    /// Opens the menu under a right-click. False where there is none, or
    /// where the click belongs to text being edited or selected.
    private func openForRightClick(_ event: NSEvent) -> Bool {
        guard event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)),
              let window = event.window, window.attachedSheet == nil else { return false }
        let point = event.locationInWindow
        let hits = areas.allObjects.filter { $0.window === window && $0.contains(point) }
        guard !hits.contains(where: { $0.entries == nil }) else { return false }
        if let content = window.contentView, let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point) {
            if let text = hit as? NSTextView, text.isEditable || text.selectedRange().length > 0 { return false }
            if let field = hit as? NSTextField, field.isEditable { return false }
        }
        guard let area = hits.filter(\.isEnabled).min(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }),
              let entries = area.entries?(), !entries.isEmpty else { return false }
        open(entries, at: point, in: window)
        return isOpen
    }

    private func screenPoint(_ event: NSEvent) -> NSPoint? {
        event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? event.locationInWindow
    }

    /// The event's place on the card, y down; nil beside it.
    private func cardPoint(_ event: NSEvent) -> NSPoint? {
        guard let panel, let point = screenPoint(event) else { return nil }
        let card = panel.frame.insetBy(dx: Self.margin, dy: Self.margin)
        return card.contains(point) ? NSPoint(x: point.x - card.minX, y: card.maxY - point.y) : nil
    }
}

/// Follows the pointer: SwiftUI's hover needs a key window.
private final class MenuHostingView: NSHostingView<MenuCard> {
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard !trackingAreas.contains(where: { $0.owner === self && $0.options.contains(.activeAlways) && $0.userInfo?["menu"] != nil }) else { return }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: ["menu": true]))
    }

    override func mouseMoved(with event: NSEvent) { follow(event) }
    override func mouseEntered(with event: NSEvent) { follow(event) }
    override func mouseExited(with event: NSEvent) { MenuPresenter.shared.hover(nil) }

    private func follow(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let margin = MenuPresenter.margin
        MenuPresenter.shared.hover(NSPoint(x: point.x - margin, y: (isFlipped ? point.y : bounds.height - point.y) - margin))
    }
}

private struct MenuCard: View {
    let model: MenuModel

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(spacing: MenuModel.spacing) {
            ForEach(model.entries.indices, id: \.self) { index in
                MenuRow(entry: model.entries[index], titleWidth: model.titleWidth, isHighlighted: model.highlighted == index)
                    .accessibilityAction { MenuPresenter.shared.choose(index) }
            }
        }
        .padding(MenuModel.padding)
        .offset(y: -model.offset)
        .frame(width: model.width, height: model.height, alignment: .top)
        .clipShape(shape)
        .overlay(alignment: .topTrailing) { scroller }
        .background {
            shape.fill(Theme.sheet)
                .shadow(color: .black.opacity(0.06), radius: 1.5, y: 1)
                .shadow(color: .black.opacity(0.12), radius: 16, y: 12)
        }
        .overlay(shape.strokeBorder(Theme.border, lineWidth: 1))
        .padding(MenuPresenter.margin)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Menu")
    }

    /// Shows that there is more than fits.
    @ViewBuilder private var scroller: some View {
        if model.contentHeight > model.height + 1 {
            let track = model.height - 12, thumb = max(24, track * model.height / model.contentHeight)
            Capsule()
                .fill(Theme.textTertiary.opacity(0.5))
                .frame(width: 4, height: thumb)
                .offset(x: -3, y: 6 + (track - thumb) * model.offset / (model.contentHeight - model.height))
        }
    }
}

private struct MenuRow: View {
    let entry: MenuEntry
    let titleWidth: CGFloat?
    let isHighlighted: Bool

    var body: some View {
        switch entry.kind {
        case .divider:
            Rectangle()
                .fill(Theme.border)
                .frame(height: 1)
                .padding(.horizontal, 8)
                .frame(height: entry.height)
                .accessibilityHidden(true)
        case .heading:
            Text(verbatim: entry.title)
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.top, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: entry.height)
                .accessibilityAddTraits(.isHeader)
        case .action:
            action
        }
    }

    private var action: some View {
        HStack(spacing: 0) {
            Group {
                if let image = entry.image {
                    Image(nsImage: image).resizable()
                } else if let icon = entry.icon {
                    Image(icon: icon)
                        .font(.system(size: 11.5))
                        .foregroundStyle(entry.isDestructive ? Theme.danger : entry.tint ?? Theme.textSecondary)
                }
            }
            .frame(width: entry.icon == nil && entry.image == nil ? 0 : 14, height: 14)
            .padding(.trailing, entry.icon == nil && entry.image == nil ? 0 : 9)
            Text(verbatim: entry.title)
                .font(Theme.Font.secondary)
                .foregroundStyle(entry.isDestructive ? Theme.danger : Theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(minWidth: titleWidth, alignment: .leading)
                .layoutPriority(1)
            if let note = entry.note {
                Text(verbatim: note)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .padding(.leading, titleWidth == nil ? 8 : 14)
            }
            Spacer(minLength: 0)
            if let hint = entry.hint {
                Text(verbatim: hint)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize()
                    .padding(.leading, 12)
            }
            if entry.isChecked {
                Image(icon: Icons.copied)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textPrimary)
                    .frame(width: 13)
                    .padding(.leading, 12)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: entry.height)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isHighlighted ? Theme.sheetHighlight : .clear))
        .opacity(entry.isDisabled ? 0.4 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([entry.title, entry.note].compactMap { $0 }.joined(separator: ": "))
        .accessibilityAddTraits(entry.isChecked ? [.isButton, .isSelected] : .isButton)
        .disabled(entry.isDisabled)
    }
}
