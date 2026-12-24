import SwiftUI
import AppKit

// Dragging the sidebar's rows to another place (ARCHITECTURE.md "Sidebar").
// `SidebarOrder` applies the remembered order to a list, `ReorderableRows`
// draws the list and moves its rows, and a row opts in with `reorderSource()`.

// MARK: - Order

enum SidebarOrder {
    /// `rows` in the order of `order` (their keys). A row it does not name
    /// follows the row it follows in `rows`, or, with `newFirst`, comes
    /// before every named one (a chat started since).
    static func arrange<Row>(_ rows: [Row], by order: [String], newFirst: Bool = false, key: (Row) -> String) -> [Row] {
        guard !order.isEmpty else { return rows }
        let ranks = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let keyed = rows.map { (key: key($0), row: $0) }
        let named = keyed.filter { ranks[$0.key] != nil }.sorted { ranks[$0.key]! < ranks[$1.key]! }
        if newFirst { return (keyed.filter { ranks[$0.key] == nil } + named).map(\.row) }
        var result = named
        for (index, entry) in keyed.enumerated() where ranks[entry.key] == nil {
            let previous = index > 0 ? result.firstIndex { $0.key == keyed[index - 1].key } : nil
            result.insert(entry, at: previous.map { $0 + 1 } ?? 0)
        }
        return result.map(\.row)
    }

    /// `keys` with the row at `from` taken out and put back at `to`.
    static func moved(_ keys: [String], key: String, to: Int) -> [String] {
        var keys = keys.filter { $0 != key }
        keys.insert(key, at: min(max(to, 0), keys.count))
        return keys
    }

    /// The new order of the keys on show, with the remembered ones that are
    /// not (closed projects) kept near their old neighbours.
    static func merge(_ keys: [String], into old: [String]) -> [String] {
        let known = Set(old)
        return arrange(old + keys.filter { !known.contains($0) }, by: keys) { $0 }
    }
}

// MARK: - The drag

/// One list's drag: the row in hand, how far it moved and the place it would take.
@MainActor
@Observable
final class ReorderDrag {
    struct Item: Equatable {
        var id: String
        var height: CGFloat
    }

    static let spacing: CGFloat = 1
    static let animation: Animation = .easeInOut(duration: 0.15)

    private(set) var id: String?
    private(set) var distance: CGFloat = 0
    private(set) var target = 0

    /// The list as last drawn; `held` is the copy a drag works on.
    @ObservationIgnored var items: [Item] = []
    /// The last place a row may take, while the rest of the list is folded away.
    @ObservationIgnored var lastTarget: Int?
    @ObservationIgnored var onMove: (String, Int) -> Void = { _, _ in }
    /// Lies behind the rows, to find the scroll view they are in.
    @ObservationIgnored weak var anchor: NSView?

    @ObservationIgnored private var held: [Item] = []
    @ObservationIgnored private var source = 0
    @ObservationIgnored private var translation: CGFloat = 0
    @ObservationIgnored private var pointerY: CGFloat = 0
    @ObservationIgnored private var startScroll: CGFloat = 0
    @ObservationIgnored private var settling = false
    /// Esc let go of the row; the rest of this gesture does nothing.
    @ObservationIgnored private var cancelled = false
    @ObservationIgnored private var ticker: Task<Void, Never>?

    /// The gesture moved: `translation` since it began, `pointerY` from the window's top.
    func move(_ row: String, translation: CGFloat, pointerY: CGFloat) {
        guard !settling, !cancelled else { return }
        if id == nil {
            guard let index = items.firstIndex(where: { $0.id == row }) else { return }
            held = items
            source = index
            target = index
            startScroll = scrollOffset
            id = row
            startTicking()
        }
        guard id == row else { return }
        self.translation = translation
        self.pointerY = pointerY
        update()
    }

    /// The button came up, or the gesture was taken away: the row settles
    /// into its place, then the list takes the new order.
    func drop() {
        cancelled = false
        guard let row = id, !settling else { return }
        ticker?.cancel()
        settling = true
        let (from, to) = (source, target)
        withAnimation(Self.animation) {
            distance = shift(from: from, to: to)
        } completion: { [self] in
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                if from != to { onMove(row, to) }
                id = nil
                distance = 0
            }
            settling = false
        }
    }

    private func cancel() {
        withAnimation(Self.animation) { target = source }
        drop()
        cancelled = true
    }

    /// How far a row that is not in hand makes way.
    func offset(of row: String) -> CGFloat {
        guard id != nil, let index = held.firstIndex(where: { $0.id == row }) else { return 0 }
        let step = held[source].height + Self.spacing
        if index > source, index <= target { return -step }
        if index < source, index >= target { return step }
        return 0
    }

    private func shift(from: Int, to: Int) -> CGFloat {
        func total(_ range: Range<Int>) -> CGFloat { held[range].reduce(0) { $0 + $1.height + Self.spacing } }
        return to > from ? total(from + 1..<to + 1) : -total(to..<from)
    }

    private func update() {
        let moved = translation + scrollOffset - startScroll
        // The row stays within its own list.
        let clamped = min(max(moved, shift(from: source, to: 0)), shift(from: source, to: held.count - 1))
        if clamped != distance { distance = clamped }

        // A neighbour makes way once the row's leading edge passes its middle.
        var tops: [CGFloat] = []
        var y: CGFloat = 0
        for item in held {
            tops.append(y)
            y += item.height + Self.spacing
        }
        let top = tops[source] + clamped
        let bottom = top + held[source].height
        var place = source
        for index in held.indices {
            let middle = tops[index] + held[index].height / 2
            if index > source, bottom > middle { place += 1 }
            if index < source, top < middle { place -= 1 }
        }
        if let lastTarget, place > lastTarget { place = max(lastTarget, min(source, place)) }
        if place != target {
            withAnimation(Self.animation) { target = place }
        }
    }

    // MARK: Scrolling

    private var scrollView: NSScrollView? { anchor?.enclosingScrollView }
    private var scrollOffset: CGFloat { scrollView?.contentView.bounds.origin.y ?? 0 }

    /// While a row is in hand: scrolls when the pointer is at the list's top
    /// or bottom edge, follows the scroll wheel and watches for Esc.
    private func startTicking() {
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 16_000_000)
                guard !Task.isCancelled, let self, self.id != nil else { return }
                if NSApp.isActive, CGEventSource.keyState(.combinedSessionState, key: 53) {
                    self.cancel()
                    return
                }
                self.autoscroll()
                self.update()
            }
        }
    }

    private func autoscroll() {
        guard let scrollView, let content = scrollView.window?.contentView, let document = scrollView.documentView else { return }
        let frame = scrollView.convert(scrollView.bounds, to: nil)
        let (top, bottom) = (content.bounds.height - frame.maxY, content.bounds.height - frame.minY)
        let edge: CGFloat = 28
        var step: CGFloat = 0
        if pointerY < top + edge { step = -min((top + edge - pointerY) / 3, 10) }
        if pointerY > bottom - edge { step = min((pointerY - bottom + edge) / 3, 10) }
        guard step != 0 else { return }
        let clip = scrollView.contentView
        let limit = max(document.frame.height - clip.bounds.height, 0)
        let y = min(max(clip.bounds.origin.y + step, 0), limit)
        guard y != clip.bounds.origin.y else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        scrollView.reflectScrolledClipView(clip)
    }
}

// MARK: - The list

/// The sidebar rows of one list, which can be dragged to another place in it.
struct ReorderableRows<Row: Identifiable, Content: View>: View where Row.ID == String {
    var rows: [Row]
    /// The last place a row may take; nil: any.
    var lastTarget: Int?
    var height: (Row) -> CGFloat
    /// The row with this id was dropped at this index of `rows`.
    var onMove: (String, Int) -> Void
    @ViewBuilder var content: (Row) -> Content

    @State private var drag = ReorderDrag()

    var body: some View {
        let _ = configure()
        VStack(alignment: .leading, spacing: ReorderDrag.spacing) {
            ForEach(rows) { row in
                content(row)
                    .environment(\.reorderContext, rows.count > 1 ? ReorderContext(id: row.id, drag: drag) : nil)
                    .modifier(ReorderedRow(id: row.id, drag: drag))
            }
        }
        .background(ReorderAnchor(drag: drag))
    }

    private func configure() {
        drag.items = rows.map { ReorderDrag.Item(id: $0.id, height: height($0)) }
        drag.lastTarget = lastTarget
        drag.onMove = onMove
    }
}

/// Lifts the row in hand above the others and moves those out of its way.
private struct ReorderedRow: ViewModifier {
    var id: String
    var drag: ReorderDrag

    func body(content: Content) -> some View {
        let lifted = drag.id == id
        let shape = RoundedRectangle(cornerRadius: Theme.Metrics.radiusSmall, style: .continuous)
        content
            .background {
                if lifted {
                    shape.fill(Theme.surfaceRaised)
                        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                }
            }
            .offset(y: lifted ? drag.distance : drag.offset(of: id))
            .zIndex(lifted ? 1 : 0)
    }
}

/// An empty view behind the rows: the way to their scroll view.
private struct ReorderAnchor: NSViewRepresentable {
    var drag: ReorderDrag

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        drag.anchor = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        drag.anchor = view
    }
}

// MARK: - The row

/// What `reorderSource()` drags: the list's row it is in.
struct ReorderContext: Equatable {
    var id: String
    var drag: ReorderDrag

    static func == (a: ReorderContext, b: ReorderContext) -> Bool {
        a.id == b.id && a.drag === b.drag
    }
}

extension EnvironmentValues {
    @Entry var reorderContext: ReorderContext? = nil
}

extension View {
    /// Dragging this view moves its row within the `ReorderableRows` it is in.
    func reorderSource() -> some View {
        modifier(ReorderSource())
    }
}

private struct ReorderSource: ViewModifier {
    @Environment(\.reorderContext) private var context
    /// Falls back to false when the gesture is taken away without ending.
    @GestureState private var active = false

    func body(content: Content) -> some View {
        content
            .highPriorityGesture(
                DragGesture(minimumDistance: 5, coordinateSpace: .global)
                    .updating($active) { _, state, _ in state = true }
                    .onChanged { value in
                        guard let context else { return }
                        context.drag.move(context.id, translation: value.translation.height, pointerY: value.location.y)
                    }
                    .onEnded { _ in context?.drag.drop() },
                including: context == nil ? .subviews : .all
            )
            .onChange(of: active) { _, active in
                if !active { context?.drag.drop() }
            }
    }
}
