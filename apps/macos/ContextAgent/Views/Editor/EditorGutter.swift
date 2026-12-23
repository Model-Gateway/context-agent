import AppKit

/// Beside the text: right-aligned line numbers, and a bar for the lines that
/// differ from the last commit (green: added, blue: edited, a red wedge where
/// lines were deleted). Everything comes from the layout manager's line
/// fragments; `lineStarts` doubles as the line ↔ character map.
final class EditorGutter: NSRulerView, NSViewToolTipOwner {
    private weak var textView: CodeTextView?
    /// UTF-16 offsets where each line starts; always begins with 0.
    private(set) var lineStarts: [Int] = [0]

    var changes: [LineChange] = [] {
        didSet {
            guard changes != oldValue else { return }
            hovered = nil
            needsDisplay = true
        }
    }
    /// A click on a mark: the mark, and where, in the gutter's coordinates.
    var onMarkClick: ((LineChange, NSPoint) -> Void)?
    /// A mark's tooltip.
    var describe: ((LineChange) -> String)?

    private var hovered: LineChange? {
        didSet { if hovered != oldValue { needsDisplay = true } }
    }
    /// What the tooltips in place were made for.
    private var toolTipRects: [NSRect] = []

    private static let font = Theme.Font.nsMono
    private static let digitWidth = ("0" as NSString).size(withAttributes: [.font: font]).width
    /// From the numbers to the marks, and the marks' width.
    private static let markGap: CGFloat = 10, markWidth: CGFloat = 2
    /// From the marks to where the text is cut off when scrolled sideways.
    private static let trailing: CGFloat = 4
    /// The numbers' trailing edge; five digits fit before it moves.
    private var numberEdge: CGFloat = 44
    private var markX: CGFloat { numberEdge + Self.markGap }

    init(scrollView: NSScrollView, textView: CodeTextView) {
        self.textView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        clipsToBounds = true
        ruleThickness = markX + Self.markWidth + Self.trailing
        invalidateLines()
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Lines

    func invalidateLines() {
        lineStarts = TextLines.starts(of: (textView?.string ?? "") as NSString)
        numberEdge = max(44, ceil(CGFloat(String(lineStarts.count).count) * Self.digitWidth) + 6)
        let width = markX + Self.markWidth + Self.trailing
        if abs(ruleThickness - width) > 0.5 {
            // The clip view's left inset follows the thickness but its origin
            // does not: a view at the left edge would end up partly under the
            // gutter (or with a gap), so it is pinned to the new edge.
            let clip = scrollView?.contentView
            let atLeftEdge = clip.map { $0.bounds.origin.x <= -$0.contentInsets.left + 0.5 } ?? false
            ruleThickness = width
            if atLeftEdge, let scrollView, let clip {
                scrollView.tile()
                clip.scroll(to: NSPoint(x: -clip.contentInsets.left, y: clip.bounds.origin.y))
                scrollView.reflectScrolledClipView(clip)
            }
        }
        needsDisplay = true
    }

    /// 1-based line and column of a UTF-16 offset.
    func position(ofCharacter index: Int) -> (line: Int, column: Int) {
        let line = lineIndex(containing: index)
        return (line + 1, index - lineStarts[line] + 1)
    }

    /// First character of a 1-based line (the last line's for a line past the end).
    func characterIndex(ofLine line: Int) -> Int {
        lineStarts[max(0, min(line - 1, lineStarts.count - 1))]
    }

    private func lineIndex(containing index: Int) -> Int {
        var low = 0, high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= index { low = mid } else { high = mid - 1 }
        }
        return low
    }

    /// The line's first row, in the gutter's coordinates (`y` and height count).
    private func row(ofLine line: Int) -> NSRect? {
        guard let textView, let rect = textView.rowRect(atCharacter: lineStarts[line]) else { return nil }
        return convert(rect, from: textView)
    }

    // MARK: Drawing

    /// Hosted in SwiftUI, the dirty rect can span past the ruler, and what is
    /// drawn there runs up over the editor's header: clip to the bounds. The
    /// stock background and separator line are left out.
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        bounds.clip()
        Theme.nsSurface.setFill()
        bounds.fill()
        guard let textView else { return }
        if let current = textView.currentRow {
            Theme.nsSurfaceRaised.setFill()
            let row = convert(current, from: textView)
            NSRect(x: 0, y: row.minY, width: bounds.width, height: row.height).fill()
        }
        for (change, rect) in visibleMarks() { draw(change, in: rect) }
        drawNumbers(in: dirtyRect.intersection(bounds))
        updateToolTips()
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {}

    private func drawNumbers(in rect: NSRect) {
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: Theme.nsTextTertiary]
        for line in visibleLines() {
            guard let row = row(ofLine: line) else { continue }
            guard row.maxY >= rect.minY, row.minY <= rect.maxY else { continue }
            let label = NSAttributedString(string: String(line + 1), attributes: attributes)
            let size = label.size()
            label.draw(at: NSPoint(x: numberEdge - size.width, y: row.minY + (CodeTextView.lineHeight - size.height) / 2))
        }
    }

    private func visibleLines() -> ClosedRange<Int> {
        guard let textView, let layoutManager = textView.layoutManager, let container = textView.textContainer else { return 0...0 }
        let glyphs = layoutManager.glyphRange(forBoundingRect: textView.visibleRect, in: container)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        return lineIndex(containing: characters.location)...lineIndex(containing: NSMaxRange(characters))
    }

    private func draw(_ change: LineChange, in rect: NSRect) {
        switch change.kind {
        case .added: Theme.nsSuccess.setFill()
        case .edited: Theme.nsAccent.setFill()
        case .deleted: Theme.nsDanger.setFill()
        }
        guard change.kind == .deleted else {
            return NSRect(x: markX, y: rect.minY, width: change == hovered ? 4 : Self.markWidth, height: rect.height).fill()
        }
        let wedge = NSBezierPath()
        let half: CGFloat = change == hovered ? 5 : 4
        wedge.move(to: NSPoint(x: markX, y: rect.midY - half))
        wedge.line(to: NSPoint(x: markX + half + 1, y: rect.midY))
        wedge.line(to: NSPoint(x: markX, y: rect.midY + half))
        wedge.close()
        wedge.fill()
    }

    // MARK: Marks

    /// The marks on screen with the rows they cover; for deleted lines a few
    /// points around the seam where they were.
    private func visibleMarks() -> [(change: LineChange, rect: NSRect)] {
        guard !changes.isEmpty else { return [] }
        let visible = visibleLines()
        return changes.compactMap { change in
            guard change.lines.upperBound >= visible.lowerBound, change.lines.lowerBound <= visible.upperBound + 1 else { return nil }
            return rect(of: change, within: visible).map { (change, $0) }
        }
    }

    private func rect(of change: LineChange, within visible: ClosedRange<Int>) -> NSRect? {
        let last = lineStarts.count - 1
        /// The upper edge of a line; past the last one, its lower edge.
        func top(_ line: Int) -> CGFloat? {
            line <= last ? row(ofLine: line)?.minY : row(ofLine: last)?.maxY
        }
        if change.kind == .deleted {
            guard let seam = top(change.lines.lowerBound) else { return nil }
            return NSRect(x: numberEdge, y: seam - 6, width: bounds.width - numberEdge, height: 12)
        }
        // The part on screen is enough, and quick to find in a long one.
        let first = max(change.lines.lowerBound, visible.lowerBound - 1), end = min(change.lines.upperBound, visible.upperBound + 2)
        guard first < end, let minY = top(first), let maxY = top(end) else { return nil }
        return NSRect(x: numberEdge, y: minY, width: bounds.width - numberEdge, height: maxY - minY)
    }

    private func mark(at point: NSPoint) -> LineChange? {
        guard bounds.contains(point) else { return nil }
        let hits = visibleMarks().filter { $0.rect.contains(point) }
        // The seam lies over the ends of its neighbours.
        return (hits.first { $0.change.kind == .deleted } ?? hits.first)?.change
    }

    /// Tooltips are tied to places: they follow the marks as they scroll.
    private func updateToolTips() {
        let rects = visibleMarks().map(\.rect)
        guard rects != toolTipRects else { return }
        toolTipRects = rects
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            removeAllToolTips()
            for rect in toolTipRects { addToolTip(rect.intersection(bounds), owner: self, userData: nil) }
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData: UnsafeMutableRawPointer?) -> String {
        mark(at: point).flatMap { describe?($0) } ?? ""
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard !trackingAreas.contains(where: { $0.owner === self }) else { return }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        hovered = mark(at: convert(event.locationInWindow, from: nil))
        (hovered == nil ? NSCursor.arrow : NSCursor.pointingHand).set()
    }

    override func cursorUpdate(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseExited(with event: NSEvent) { hovered = nil }

    /// The marks are buttons, which work in a window that is not in front.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        event.map { mark(at: convert($0.locationInWindow, from: nil)) != nil } ?? false
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let mark = mark(at: point) { onMarkClick?(mark, point) }
    }

    // MARK: Accessibility

    /// The marks on screen, as buttons that open their menu.
    override func accessibilityChildren() -> [Any]? {
        guard let window else { return nil }
        markElements = visibleMarks().map { change, rect in
            let element = MarkElement()
            element.setAccessibilityRole(.button)
            element.setAccessibilityParent(self)
            element.setAccessibilityLabel(change.summary)
            element.setAccessibilityFrame(window.convertToScreen(convert(rect.intersection(bounds), to: nil)))
            element.press = { [weak self] in self?.onMarkClick?(change, NSPoint(x: rect.midX, y: rect.midY)) }
            return element
        }
        return markElements
    }

    /// Accessibility does not keep them alive.
    private var markElements: [MarkElement] = []

    private final class MarkElement: NSAccessibilityElement {
        var press: () -> Void = {}

        override func accessibilityPerformPress() -> Bool {
            press()
            return true
        }
    }
}

extension LineChange {
    /// "Added lines 12–14", "Edited line 3", "2 lines deleted after line 7".
    var summary: String {
        let numbers = lines.count == 1 ? "line \(lines.lowerBound + 1)" : "lines \(lines.lowerBound + 1)–\(lines.upperBound)"
        switch kind {
        case .added: return "Added \(numbers)"
        case .edited: return "Edited \(numbers)"
        case .deleted:
            let count = committed.count == 1 ? "1 line" : "\(committed.count) lines"
            return "\(count) deleted " + (lines.lowerBound == 0 ? "at the start" : "after line \(lines.lowerBound)")
        }
    }
}
