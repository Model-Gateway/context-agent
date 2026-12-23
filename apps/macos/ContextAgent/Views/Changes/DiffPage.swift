import SwiftUI
import AppKit

/// Every changed file's diff on one scrolling page, a card per file. All of
/// it is one read-only `NSTextView`: selection and ⌘F run across files, and
/// AppKit draws only what is visible. The text view draws the cards, tints,
/// line numbers and markers under the text; each card's header is a SwiftUI
/// view laid over an empty 44 pt line, made only while it is near the screen.
/// Long lines wrap, so nothing scrolls sideways.
struct DiffPage<Header: View>: NSViewRepresentable {
    let cards: [ChangeCard]
    let scrollRequest: ChangeScrollRequest?
    /// "Show changes" on a card that was not loaded.
    let load: (ChangeCard) -> Void
    /// The card, whether it is collapsed, and what its chevron does.
    let header: (ChangeCard, Bool, @escaping () -> Void) -> Header

    func makeCoordinator() -> DiffPageController { DiffPageController() }

    func makeNSView(context: Context) -> NSScrollView {
        let controller = context.coordinator
        update(controller)
        return controller.scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        update(context.coordinator)
    }

    @MainActor
    private func update(_ controller: DiffPageController) {
        controller.load = load
        controller.makeHeader = { card, collapsed, toggle in AnyView(header(card, collapsed, toggle)) }
        controller.show(cards)
        controller.scroll(to: scrollRequest)
    }
}

enum DiffPageMetrics {
    static let headerHeight: CGFloat = 44
    static let rowHeight: CGFloat = 20
    static let noteHeight: CGFloat = 44
    static let end: CGFloat = 8
    static let gap: CGFloat = 16
    static let top: CGFloat = 20
    /// Longer files start folded; so does everything past the page's total.
    static let fileLineLimit = 600
    static let pageLineLimit = 6000
    /// A minified line would otherwise wrap over many screens.
    static let lineLengthLimit = 2000
}

// MARK: - Rows

/// One paragraph of the page's text and how to draw around it.
struct DiffPageRow {
    enum Kind: Equatable {
        case header
        case hunk
        case line(ParsedDiff.LineKind)
        case note
        /// "Show changes": loads or unfolds the card.
        case show
        /// A little room under the last line, so that its tint does not run
        /// into the rounded corners.
        case end
        /// The space between two cards.
        case gap
    }

    var kind: Kind
    var card: Int
    var oldNumber: Int?
    var newNumber: Int?

    var background: NSColor? {
        switch kind {
        case .hunk: return Theme.nsSurfaceSunken
        case .line(.addition): return Theme.nsDiffAdded
        case .line(.deletion): return Theme.nsDiffRemoved
        default: return nil
        }
    }
}

private struct DiffPageDocument {
    var text = NSMutableAttributedString()
    var rows: [DiffPageRow] = []
    var starts: [Int] = []
    var maxNumber = 0

    private static func attributes(font: NSFont, color: NSColor, height: CGFloat, wraps: Bool = true) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = height
        style.maximumLineHeight = height
        style.lineBreakMode = wraps ? .byWordWrapping : .byClipping
        let natural = font.ascender - font.descender
        return [.font: font, .foregroundColor: color, .paragraphStyle: style, .baselineOffset: ((height - natural) / 2).rounded(.down)]
    }

    /// `shown` cards were unfolded by hand past the size limits.
    static func build(_ cards: [ChangeCard], collapsed: Set<String>, shown: Set<String>) -> DiffPageDocument {
        let mono = Theme.Font.nsMono
        let caption = Theme.Font.nsUI(12)
        let code = attributes(font: mono, color: Theme.nsTextPrimary, height: DiffPageMetrics.rowHeight)
        let quiet = attributes(font: mono, color: Theme.nsTextTertiary, height: DiffPageMetrics.rowHeight)
        let hunk = attributes(font: caption, color: Theme.nsTextTertiary, height: DiffPageMetrics.rowHeight, wraps: false)
        let note = attributes(font: caption, color: Theme.nsTextSecondary, height: DiffPageMetrics.noteHeight, wraps: false)
        let show = attributes(font: caption, color: Theme.nsAccent, height: DiffPageMetrics.noteHeight, wraps: false)
        // The path is in the text, unseen under the header, so that a copied
        // selection and ⌘F know the file.
        let header = attributes(font: caption, color: .clear, height: DiffPageMetrics.headerHeight, wraps: false)
        let gap = attributes(font: NSFont.systemFont(ofSize: 4), color: .clear, height: DiffPageMetrics.gap, wraps: false)

        let end = attributes(font: NSFont.systemFont(ofSize: 4), color: .clear, height: DiffPageMetrics.end, wraps: false)

        var document = DiffPageDocument()
        func append(_ string: String, _ attributes: [NSAttributedString.Key: Any], _ row: DiffPageRow) {
            document.starts.append(document.text.length)
            document.text.append(NSAttributedString(string: string + "\n", attributes: attributes))
            document.rows.append(row)
        }

        var budget = DiffPageMetrics.pageLineLimit
        for (index, card) in cards.enumerated() {
            if index > 0 { append("", gap, DiffPageRow(kind: .gap, card: index - 1)) }
            append(card.path, header, DiffPageRow(kind: .header, card: index))
            guard !collapsed.contains(card.id) else { continue }
            switch card.content {
            case .note(let text):
                append(text, note, DiffPageRow(kind: .note, card: index))
            case .notLoaded:
                append("Show changes", show, DiffPageRow(kind: .show, card: index))
            case .diff(let file):
                let count = file.lineCount
                if file.hunks.isEmpty {
                    let message = file.isBinary ? "Binary file." : file.renamedFrom.map { "Renamed from \($0), with no other changes." } ?? (file.isNew ? "Empty file." : "No text changes.")
                    append(message, note, DiffPageRow(kind: .note, card: index))
                    continue
                }
                if !shown.contains(card.id), count > DiffPageMetrics.fileLineLimit || count > budget {
                    append("Show \(count.formatted()) lines", show, DiffPageRow(kind: .show, card: index))
                    continue
                }
                budget -= count
                for entry in file.hunks {
                    append(entry.label(in: card.path), hunk, DiffPageRow(kind: .hunk, card: index))
                    for line in entry.lines {
                        var text = line.displayText
                        if text.utf16.count > DiffPageMetrics.lineLengthLimit { text = text.prefix(DiffPageMetrics.lineLengthLimit) + " …" }
                        // A stray line separator would start a row of its own.
                        if text.contains(where: \.isNewline) { text = String(text.map { $0.isNewline ? " " : $0 }) }
                        append(text, line.kind == .noNewline ? quiet : code, DiffPageRow(kind: .line(line.kind), card: index, oldNumber: line.oldNumber, newNumber: line.newNumber))
                        document.maxNumber = max(document.maxNumber, line.oldNumber ?? 0, line.newNumber ?? 0)
                    }
                }
                if file.isTruncated {
                    append("The rest of this file is too long to show here.", note, DiffPageRow(kind: .note, card: index))
                } else {
                    // Not empty: the last row of the page needs a glyph to be laid out.
                    append(" ", end, DiffPageRow(kind: .end, card: index))
                }
            }
        }
        // No empty line after the last row.
        if document.text.length > 0 { document.text.deleteCharacters(in: NSRange(location: document.text.length - 1, length: 1)) }
        return document
    }
}

// MARK: - Controller

@MainActor
final class DiffPageController: NSObject {
    let scrollView = NSScrollView()
    fileprivate let textView: DiffPageTextView
    var load: (ChangeCard) -> Void = { _ in }
    var makeHeader: (ChangeCard, Bool, @escaping () -> Void) -> AnyView = { _, _, _ in AnyView(EmptyView()) }

    private var cards: [ChangeCard] = []
    private var collapsed: Set<String> = []
    private var shown: Set<String> = []
    private var headers: [String: DiffHeaderHost] = [:]
    private var handledScroll = 0
    private var built = false

    override init() {
        let storage = NSTextStorage()
        let layoutManager = DiffPageLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        textView = DiffPageTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), textContainer: container)
        super.init()
        layoutManager.page = textView
        // Geist Mono asks for extra leading, which would push rows past 20 pt.
        layoutManager.usesFontLeading = false

        textView.isEditable = false
        textView.isSelectable = true
        // Plain-text mode replaces the paragraph styles with one default.
        textView.isRichText = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.identifier = TextFind.identifier
        textView.drawsBackground = true
        textView.backgroundColor = Theme.nsSurfaceSunken
        textView.textContainerInset = NSSize(width: 0, height: DiffPageMetrics.top)
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.setAccessibilityLabel("Changes")
        textView.onLayout = { [weak self] in self?.placeHeaders() }
        textView.onShow = { [weak self] card in self?.unfold(card) }

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Theme.nsSurfaceSunken

        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        // ⌘F with the focus elsewhere (the file list, the message).
        NotificationCenter.default.addObserver(self, selector: #selector(find), name: TextFind.notification, object: nil)
    }

    @objc private func scrolled() { placeHeaders() }
    @objc private func find() { TextFind.show(in: textView) }

    func show(_ cards: [ChangeCard]) {
        if built, cards == self.cards {
            refreshHeaders()
            return
        }
        // A ticked file is another card: it stays folded or unfolded.
        let ids = Set(cards.map(\.id))
        for old in self.cards where !ids.contains(old.id) {
            let new = ChangeCard.id(path: old.path, staged: !old.staged)
            if collapsed.remove(old.id) != nil, ids.contains(new) { collapsed.insert(new) }
            if shown.remove(old.id) != nil, ids.contains(new) { shown.insert(new) }
        }
        self.cards = cards
        rebuild(keeping: nil)
    }

    /// Lays the text out again; the card at the top of the screen (or
    /// `card`) stays where it is.
    private func rebuild(keeping card: String?) {
        let clip = scrollView.contentView
        let anchor = built ? textView.anchor(at: clip.bounds.minY, card: card) : nil
        let document = DiffPageDocument.build(cards, collapsed: collapsed, shown: shown)
        built = true
        textView.show(document.text, rows: document.rows, starts: document.starts, cards: cards, maxNumber: document.maxNumber)
        if let anchor, let frame = textView.cardFrame(anchor.card) {
            scroll(toY: frame.minY + min(anchor.offset, max(0, frame.height - DiffPageMetrics.headerHeight)), animated: false)
        }
        placeHeaders()
        refreshHeaders()
    }

    private func toggle(_ id: String) {
        if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) }
        rebuild(keeping: id)
    }

    private func unfold(_ card: ChangeCard) {
        shown.insert(card.id)
        if card.content == .notLoaded { load(card) } else { rebuild(keeping: card.id) }
    }

    // MARK: Scrolling

    /// Waits for the card when the request comes before its diff.
    func scroll(to request: ChangeScrollRequest?) {
        guard let request, request.token != handledScroll, textView.bounds.width > 0 else { return }
        let exact = ChangeCard.id(path: request.path, staged: request.staged)
        guard let id = cards.first(where: { $0.id == exact })?.id ?? cards.first(where: { $0.path == request.path })?.id else { return }
        let first = handledScroll == 0
        handledScroll = request.token
        if collapsed.remove(id) != nil { rebuild(keeping: nil) }
        // The first layout pass sets the page's real width.
        DispatchQueue.main.async { [weak self] in
            guard let self, let frame = self.textView.cardFrame(id) else { return }
            self.scroll(toY: frame.minY - 12, animated: !first)
        }
    }

    private func scroll(toY y: CGFloat, animated: Bool) {
        let clip = scrollView.contentView
        let top = -clip.contentInsets.top
        let target = NSPoint(x: 0, y: max(top, min(y, textView.frame.height - clip.bounds.height)))
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                clip.animator().setBoundsOrigin(target)
            }
        } else {
            clip.scroll(to: target)
        }
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: Headers

    private func placeHeaders() {
        let visible = scrollView.contentView.bounds.insetBy(dx: 0, dy: -300)
        var keep: Set<String> = []
        for (index, card) in cards.enumerated() {
            guard let frame = textView.headerFrame(index), frame.intersects(visible) else { continue }
            keep.insert(card.id)
            let host = headers[card.id] ?? {
                let host = DiffHeaderHost(rootView: header(for: card))
                host.sizingOptions = []
                headers[card.id] = host
                textView.addSubview(host)
                return host
            }()
            if host.frame != frame { host.frame = frame }
        }
        for (id, host) in headers where !keep.contains(id) {
            host.removeFromSuperview()
            headers[id] = nil
        }
    }

    private func refreshHeaders() {
        for card in cards {
            headers[card.id]?.rootView = header(for: card)
        }
    }

    private func header(for card: ChangeCard) -> AnyView {
        makeHeader(card, collapsed.contains(card.id)) { [weak self] in self?.toggle(card.id) }
    }
}

/// A card header: the arrow pointer instead of the text view's I-beam.
private final class DiffHeaderHost: NSHostingView<AnyView> {
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }
}

/// Paints the selection on the code only, not across card headers and gaps.
private final class DiffPageLayoutManager: NSLayoutManager {
    weak var page: DiffPageTextView?

    override func fillBackgroundRectArray(_ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange range: NSRange, color: NSColor) {
        guard let page else { return super.fillBackgroundRectArray(rects, count: count, forCharacterRange: range, color: color) }
        let bands = (0..<count).flatMap { page.codeBands(in: rects[$0]) }
        guard !bands.isEmpty else { return }
        super.fillBackgroundRectArray(bands, count: bands.count, forCharacterRange: range, color: color)
    }
}

// MARK: - Text view

fileprivate final class DiffPageTextView: NSTextView {
    var onLayout: (() -> Void)?
    var onShow: ((ChangeCard) -> Void)?

    private var rows: [DiffPageRow] = []
    private var starts: [Int] = []
    private var cards: [ChangeCard] = []
    /// Top and bottom of each row, wrapped lines included.
    private var tops: [CGFloat] = []
    private var bottoms: [CGFloat] = []
    /// Row range of each card, without the gap after it.
    private var cardRows: [Range<Int>] = []
    private var maxNumber = 0

    private static let shadowReach: CGFloat = 14
    private static let numberFont = AppFont.ns(AppFont.code, size: 11.5)
    private static let digitWidth = ("0" as NSString).size(withAttributes: [.font: numberFont]).width
    private static let markerWidth: CGFloat = 28
    private static let radius: CGFloat = 12

    // MARK: Geometry

    /// Next to an open sidebar the page can get narrow: one column of
    /// numbers and thinner margins.
    private var isCompact: Bool { bounds.width < 480 }
    private var margin: CGFloat { isCompact ? 10 : 20 }
    private var numberWidth: CGFloat { max(36, CGFloat(String(maxNumber).count) * Self.digitWidth + 12) }
    private var gutter: CGFloat { numberWidth * (isCompact ? 1 : 2) + Self.markerWidth }

    override var textContainerOrigin: NSPoint {
        NSPoint(x: margin + gutter, y: textContainerInset.height)
    }

    private var laidOutWidth: CGFloat = 0

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if newSize.width != laidOutWidth { layoutRows() }
    }

    func show(_ text: NSAttributedString, rows: [DiffPageRow], starts: [Int], cards: [ChangeCard], maxNumber: Int) {
        self.rows = rows
        self.starts = starts
        self.cards = cards
        self.maxNumber = maxNumber
        var ranges: [Range<Int>] = []
        for (index, row) in rows.enumerated() where row.kind != .gap {
            if row.kind == .header { ranges.append(index..<index + 1) } else { ranges[ranges.count - 1] = ranges[ranges.count - 1].lowerBound..<index + 1 }
        }
        cardRows = ranges
        textStorage?.setAttributedString(text)
        layoutRows()
    }

    private func layoutRows() {
        guard let layoutManager, let container = textContainer else { return }
        laidOutWidth = bounds.width
        let width = max(60, bounds.width - 2 * margin - gutter - 12)
        if container.size.width != width { container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude) }
        layoutManager.ensureLayout(for: container)
        let inset = textContainerInset.height
        tops = Array(repeating: 0, count: rows.count)
        bottoms = tops
        var row = -1
        layoutManager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)) { [self] rect, _, _, glyphs, _ in
            let character = layoutManager.characterIndexForGlyph(at: glyphs.location)
            while row + 1 < starts.count, starts[row + 1] <= character {
                row += 1
                tops[row] = rect.minY + inset
            }
            if row >= 0 { bottoms[row] = rect.maxY + inset }
        }
        sizeToFit()
        needsDisplay = true
        onLayout?()
    }

    /// The first row whose bottom is below `y`.
    private func firstRow(below y: CGFloat) -> Int {
        var low = 0, high = rows.count
        while low < high {
            let mid = (low + high) / 2
            if bottoms[mid] <= y { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// The parts of `rect` that lie on lines of code, notes and labels.
    func codeBands(in rect: NSRect) -> [NSRect] {
        guard bottoms.count == rows.count else { return [rect] }
        var bands: [NSRect] = []
        var row = firstRow(below: rect.minY)
        while row < rows.count, tops[row] < rect.maxY {
            switch rows[row].kind {
            case .header, .gap, .end: break
            default:
                let band = rect.intersection(NSRect(x: rect.minX, y: tops[row], width: rect.width, height: bottoms[row] - tops[row]))
                if let last = bands.last, last.maxY == band.minY {
                    bands[bands.count - 1] = last.union(band)
                } else if !band.isEmpty {
                    bands.append(band)
                }
            }
            row += 1
        }
        return bands
    }

    private func frame(ofCard index: Int) -> NSRect? {
        guard cardRows.indices.contains(index), bottoms.count == rows.count else { return nil }
        let range = cardRows[index]
        let top = tops[range.lowerBound]
        return NSRect(x: margin, y: top, width: max(0, bounds.width - 2 * margin), height: bottoms[range.upperBound - 1] - top)
    }

    func cardFrame(_ id: String) -> NSRect? {
        cards.firstIndex { $0.id == id }.flatMap(frame(ofCard:))
    }

    func headerFrame(_ index: Int) -> NSRect? {
        frame(ofCard: index).map { NSRect(x: $0.minX, y: $0.minY, width: $0.width, height: DiffPageMetrics.headerHeight) }
    }

    /// The card at `y` (or the given one) and how far into it `y` is.
    func anchor(at y: CGFloat, card: String?) -> (card: String, offset: CGFloat)? {
        guard y > 0 else { return nil }
        if let card, let frame = cardFrame(card) { return (card, y - frame.minY) }
        let row = firstRow(below: y)
        guard rows.indices.contains(row), let frame = frame(ofCard: rows[row].card) else { return nil }
        return (cards[rows[row].card].id, y - frame.minY)
    }

    // MARK: Drawing

    /// Everything but the text: drawn first, so the selection lies over it.
    override func drawBackground(in rect: NSRect) {
        let rect = rect.intersection(bounds)
        Theme.nsSurfaceSunken.setFill()
        rect.fill()
        guard !rows.isEmpty, bottoms.count == rows.count else { return }
        // Also the cards whose shadow alone reaches into `rect`.
        let first = firstRow(below: rect.minY - Self.shadowReach)
        guard first < rows.count else { return }
        var index = rows[first].card
        while let frame = frame(ofCard: index), frame.minY < rect.maxY + Self.shadowReach {
            drawCard(index, frame: frame, in: rect)
            index += 1
        }
    }

    private func drawCard(_ index: Int, frame: NSRect, in rect: NSRect) {
        // The same corners as SwiftUI's continuous rounded rectangles.
        let outline = NSBezierPath(cgPath: Path(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), cornerRadius: Self.radius, style: .continuous).cgPath)
        drawShadow(of: frame, in: rect)
        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        Theme.nsSurface.setFill()
        frame.intersection(rect).fill()
        let numbers: [NSAttributedString.Key: Any] = [.font: Self.numberFont, .foregroundColor: Theme.nsTextTertiary]
        let range = cardRows[index]
        var row = max(range.lowerBound, firstRow(below: rect.minY))
        while row < range.upperBound, tops[row] < rect.maxY {
            let entry = rows[row]
            let band = NSRect(x: frame.minX, y: tops[row], width: frame.width, height: bottoms[row] - tops[row])
            if let color = entry.background {
                color.setFill()
                band.fill()
            }
            if case .line(let kind) = entry.kind {
                draw(numbersOf: entry, attributes: numbers, x: frame.minX, y: band.minY)
                draw(markerOf: kind, x: frame.minX, y: band.minY)
            } else if entry.kind == .header, range.count > 1 {
                Theme.nsBorder.setFill()
                NSRect(x: band.minX, y: band.maxY - 1, width: band.width, height: 1).fill()
            }
            row += 1
        }
        NSGraphicsContext.restoreGraphicsState()
        Theme.nsBorder.setStroke()
        outline.stroke()
    }

    /// The soft double shadow of the app's cards. A long card casts it from
    /// the part in sight only, so that thousands of lines cost nothing.
    private func drawShadow(of frame: NSRect, in rect: NSRect) {
        let visible = frame.intersection(rect.insetBy(dx: -60, dy: -60))
        guard !visible.isEmpty else { return }
        let shape = NSBezierPath(roundedRect: visible.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.radius, yRadius: Self.radius)
        for (alpha, offset, blur) in [(0.04, 1.0, 2.0), (0.03, 3.0, 10.0)] {
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(alpha)
            shadow.shadowOffset = NSSize(width: 0, height: -offset)
            shadow.shadowBlurRadius = blur
            shadow.set()
            Theme.nsSurface.setFill()
            shape.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private func draw(numbersOf row: DiffPageRow, attributes: [NSAttributedString.Key: Any], x: CGFloat, y: CGFloat) {
        func label(_ number: Int?, right: CGFloat) {
            guard let number else { return }
            let text = NSAttributedString(string: String(number), attributes: attributes)
            let size = text.size()
            // One point down, on the baseline of the larger code.
            text.draw(at: NSPoint(x: right - size.width, y: y + (DiffPageMetrics.rowHeight - size.height) / 2 + 1))
        }
        if isCompact {
            label(row.newNumber ?? row.oldNumber, right: x + numberWidth)
        } else {
            label(row.oldNumber, right: x + numberWidth)
            label(row.newNumber, right: x + 2 * numberWidth)
        }
    }

    private func draw(markerOf kind: ParsedDiff.LineKind, x: CGFloat, y: CGFloat) {
        let string: String, color: NSColor
        switch kind {
        case .addition: (string, color) = ("+", Theme.nsSuccess)
        case .deletion: (string, color) = ("−", Theme.nsDanger)
        default: return
        }
        let text = NSAttributedString(string: string, attributes: [.font: Theme.Font.nsMono, .foregroundColor: color])
        let size = text.size()
        text.draw(at: NSPoint(x: x + gutter - Self.markerWidth + (Self.markerWidth - size.width) / 2, y: y + (DiffPageMetrics.rowHeight - size.height) / 2))
    }

    // MARK: Mouse

    private func row(at event: NSEvent) -> DiffPageRow? {
        let point = convert(event.locationInWindow, from: nil)
        let index = firstRow(below: point.y)
        guard rows.indices.contains(index), tops[index] <= point.y, point.x >= margin, point.x <= bounds.width - margin else { return nil }
        return rows[index]
    }

    override func mouseDown(with event: NSEvent) {
        if let row = row(at: event), row.kind == .show {
            onShow?(cards[row.card])
            return
        }
        super.mouseDown(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        switch row(at: event)?.kind {
        case .header?: NSCursor.arrow.set()
        case .show?: NSCursor.pointingHand.set()
        default: super.mouseMoved(with: event)
        }
    }
}
