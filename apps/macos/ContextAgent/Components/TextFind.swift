import AppKit

/// ⌘F inside text (AppCommands "Find"): the `NSTextView`s that show a file,
/// a diff or a tool's full output use AppKit's find bar (`usesFindBar`),
/// which slides in above the text with next / previous, match options and,
/// in the editor, replace.
enum TextFind {
    /// Posted when ⌘F is pressed on the Editor or Changes tab with the focus
    /// somewhere else: the tab's text view shows its find bar.
    static let notification = Notification.Name("ContextAgent.findInText")

    /// Marks the text views ⌘F finds in (the editor, the diff, a tool's
    /// full output). Other text views with a find bar of their own, such as
    /// a SwiftUI `TextEditor`, are left alone.
    static let identifier = NSUserInterfaceItemIdentifier("ContextAgent.findableText")

    @MainActor
    private static func isFindable(_ textView: NSTextView) -> Bool {
        textView.identifier == identifier && textView.usesFindBar && !textView.isHiddenOrHasHiddenAncestor
    }

    /// The text view with the keyboard focus, when it is one ⌘F finds in
    /// (not the composer, the commit message or a search field).
    @MainActor
    static var focused: NSTextView? {
        guard let textView = NSApp.keyWindow?.firstResponder as? NSTextView, isFindable(textView) else { return nil }
        return textView
    }

    /// The first text view ⌘F finds in under `view`.
    @MainActor
    static func first(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView, isFindable(textView) { return textView }
        for subview in view.subviews {
            if let found = first(in: subview) { return found }
        }
        return nil
    }

    /// Shows `textView`'s find bar with the cursor in its field; a visible
    /// bar takes the focus again.
    @MainActor
    static func show(in textView: NSTextView) {
        guard let window = textView.window, !textView.isHiddenOrHasHiddenAncestor else { return }
        if window.firstResponder !== textView { window.makeFirstResponder(textView) }
        let clip = textView.enclosingScrollView?.contentView
        let wasAtTop = clip.map { $0.bounds.origin.y <= -$0.contentInsets.top + 0.5 } ?? false
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        textView.performTextFinderAction(item)
        // The bar lies over the top of the clip view and insets its content:
        // text that was at the top stays at the top, below the bar, instead
        // of starting underneath it.
        if wasAtTop { keepTopBelowBar(of: textView, checks: 10) }
    }

    /// Scrolls text left under the find bar back to its top. The inset
    /// arrives with the bar, at once or a few frames later, and a relayout
    /// of the text may put the top back under it: checked for a second.
    @MainActor
    private static func keepTopBelowBar(of textView: NSTextView, checks: Int) {
        guard checks > 0, let scrollView = textView.enclosingScrollView else { return }
        let clip = scrollView.contentView
        let top = -clip.contentInsets.top
        if scrollView.isFindBarVisible, clip.bounds.origin.y > top, clip.bounds.origin.y <= 0.5 {
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: top))
            scrollView.reflectScrolledClipView(clip)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak textView] in
            if let textView { keepTopBelowBar(of: textView, checks: checks - 1) }
        }
    }

    /// The selection of the focused text, when it is part of one line: what
    /// Find in Files starts with.
    @MainActor
    static var selectedText: String? {
        guard let textView = NSApp.keyWindow?.firstResponder as? NSTextView else { return nil }
        let range = textView.selectedRange()
        guard range.length > 0, range.length <= 200 else { return nil }
        let text = (textView.string as NSString).substring(with: range)
        guard !text.contains(where: \.isNewline), !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return text
    }
}
