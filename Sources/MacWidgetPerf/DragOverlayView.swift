// Copyright (c) 2026 LanDen Labs - Dennis Lang
import AppKit

/// Which window edges a resize drag moves. Empty means "move the whole window".
struct ResizeEdges: OptionSet {
    let rawValue: Int
    static let left   = ResizeEdges(rawValue: 1 << 0)
    static let right  = ResizeEdges(rawValue: 1 << 1)
    static let top    = ResizeEdges(rawValue: 1 << 2)
    static let bottom = ResizeEdges(rawValue: 1 << 3)

    /// Width of the grab zone along each edge, in points.
    static let margin: CGFloat = 6

    /// Edges under `point` (window/view coordinates, origin bottom-left) for a view of `size`.
    static func hit(_ point: NSPoint, in size: NSSize) -> ResizeEdges {
        var e: ResizeEdges = []
        if point.x <= margin               { e.insert(.left) }
        if point.x >= size.width - margin  { e.insert(.right) }
        if point.y <= margin               { e.insert(.bottom) }
        if point.y >= size.height - margin { e.insert(.top) }
        return e
    }
}

/// Transparent overlay shown in drag mode. Mouse handling lives in `WidgetWindow.sendEvent`;
/// this view only supplies the cursors (open hand to move, resize arrows on edges/corners).
final class DragOverlayView: NSView {
    var onMove: ((NSPoint) -> Void)?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        let m = ResizeEdges.margin
        let w = bounds.width, h = bounds.height
        addCursorRect(bounds.insetBy(dx: m, dy: m), cursor: .openHand)

        // Edges (excluding corners)
        addCursorRect(NSRect(x: 0,     y: m,     width: m,         height: h - 2 * m), cursor: Self.cursor(for: .left))
        addCursorRect(NSRect(x: w - m, y: m,     width: m,         height: h - 2 * m), cursor: Self.cursor(for: .right))
        addCursorRect(NSRect(x: m,     y: 0,     width: w - 2 * m, height: m),         cursor: Self.cursor(for: .bottom))
        addCursorRect(NSRect(x: m,     y: h - m, width: w - 2 * m, height: m),         cursor: Self.cursor(for: .top))

        // Corners
        addCursorRect(NSRect(x: 0,     y: 0,     width: m, height: m), cursor: Self.cursor(for: [.left,  .bottom]))
        addCursorRect(NSRect(x: w - m, y: 0,     width: m, height: m), cursor: Self.cursor(for: [.right, .bottom]))
        addCursorRect(NSRect(x: 0,     y: h - m, width: m, height: m), cursor: Self.cursor(for: [.left,  .top]))
        addCursorRect(NSRect(x: w - m, y: h - m, width: m, height: m), cursor: Self.cursor(for: [.right, .top]))
    }

    private static func cursor(for edges: ResizeEdges) -> NSCursor {
        if #available(macOS 15.0, *) {
            let pos: NSCursor.FrameResizePosition
            switch edges {
            case [.left, .top]:     pos = .topLeft
            case [.right, .top]:    pos = .topRight
            case [.left, .bottom]:  pos = .bottomLeft
            case [.right, .bottom]: pos = .bottomRight
            case .left:             pos = .left
            case .right:            pos = .right
            case .top:              pos = .top
            default:                pos = .bottom
            }
            return .frameResize(position: pos, directions: .all)
        }
        // macOS 13/14 have no public diagonal resize cursor
        switch edges {
        case .left, .right: return .resizeLeftRight
        case .top, .bottom: return .resizeUpDown
        default:            return .crosshair
        }
    }
}
