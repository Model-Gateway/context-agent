import SwiftUI
import AppKit

/// Invisible strip over the edge between two panes: dragging it resizes the
/// pane it belongs to, a double-click restores the default size. Lay it over
/// the edge as an overlay with the same alignment.
struct ResizeHandle: View {
    /// The side of the pane the strip lies on; dragging away from the pane makes it larger.
    var edge: Edge
    var size: CGFloat
    var range: ClosedRange<CGFloat>
    var defaultSize: CGFloat
    var onResize: (CGFloat) -> Void

    @State private var startSize: CGFloat?
    @State private var hovering = false
    @State private var showingCursor = false

    private static let thickness: CGFloat = 8

    private var isVertical: Bool { edge == .leading || edge == .trailing }
    /// Half of the strip lies outside the pane.
    private var shift: CGFloat { edge == .leading || edge == .top ? -Self.thickness / 2 : Self.thickness / 2 }

    var body: some View {
        Color.clear
            .frame(width: isVertical ? Self.thickness : nil, height: isVertical ? nil : Self.thickness)
            .contentShape(Rectangle())
            .offset(x: isVertical ? shift : 0, y: isVertical ? 0 : shift)
            .onHover { inside in
                hovering = inside
                updateCursor()
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = startSize ?? size
                        startSize = start
                        onResize(clamped(start + growth(value.translation)))
                    }
                    .onEnded { _ in
                        startSize = nil
                        updateCursor()
                    }
            )
            .onTapGesture(count: 2) { onResize(clamped(defaultSize)) }
            .onDisappear {
                if showingCursor { NSCursor.pop() }
            }
            .accessibilityHidden(true)
    }

    private func growth(_ translation: CGSize) -> CGFloat {
        switch edge {
        case .leading: return -translation.width
        case .trailing: return translation.width
        case .top: return -translation.height
        case .bottom: return translation.height
        }
    }

    private func clamped(_ size: CGFloat) -> CGFloat {
        min(max(size, range.lowerBound), range.upperBound)
    }

    /// Keeps the resize cursor while hovering or dragging (the pointer can
    /// outrun the strip mid-drag).
    private func updateCursor() {
        let wants = hovering || startSize != nil
        if wants, !showingCursor {
            (isVertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
            showingCursor = true
        } else if !wants, showingCursor {
            NSCursor.pop()
            showingCursor = false
        }
    }
}
