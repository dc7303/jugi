import AppKit
import JugiMenuCore
import SwiftUI

/// What the person drags in the list, and where the pointer is.
struct Drag: Equatable {
    var item: Dragged
    /// How far down the list the pointer is, or nil while it is outside the list, where a drop changes nothing.
    var height: Double?
    /// From where to where down the list the part that shows is.
    var showing: ClosedRange<Double>
}

/// The view behind the list's rows that follows the mouse while the person drags a row or a heading. A press reaches it
/// through the parts of a row that take no presses of their own, so the buttons, the menus, and the text that can be
/// selected work as before. It is an AppKit view, because a SwiftUI drag hands the row to macOS, which lets it leave the
/// panel for other apps, and a SwiftUI gesture cannot scroll the list under the pointer.
struct DragSurface: NSViewRepresentable {
    /// What a press at a height of the list grabs.
    let grab: (Double) -> Dragged?
    /// Called as the drag moves, and with nil when it ends.
    let drag: (Drag?) -> Void
    /// Called when the person lets go inside the list, with how far down the list, and which part of the list shows.
    let drop: (Dragged, Double, ClosedRange<Double>) -> Void

    func makeNSView(context: Context) -> Surface {
        Surface()
    }

    func updateNSView(_ surface: Surface, context: Context) {
        surface.owner = self
    }

    final class Surface: NSView {
        var owner: DragSurface?
        private var press: Press?
        private var edgeScroll: Timer?
        private var closing: (any NSObjectProtocol)?

        private struct Press {
            let item: Dragged
            let start: NSPoint
            /// Where the pointer is in the window. The place in the list under it changes when the list scrolls.
            var location: NSPoint
            var dragging = false
        }

        /// The pointer must move this far before the press is a drag, so that a click moves nothing.
        private static let slack: CGFloat = 4
        /// The list scrolls while the pointer is within this distance of its top or bottom edge.
        private static let edge: CGFloat = 28
        /// The points that the list scrolls each sixtieth of a second while the pointer is at the edge itself.
        private static let fastestStep: CGFloat = 8

        override var isFlipped: Bool { true }

        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            end()
            let point = convert(event.locationInWindow, from: nil)
            press = owner?.grab(point.y).map { Press(item: $0, start: point, location: event.locationInWindow) }
        }

        override func mouseDragged(with event: NSEvent) {
            guard var press else { return }
            let point = convert(event.locationInWindow, from: nil)
            guard press.dragging || hypot(point.x - press.start.x, point.y - press.start.y) >= Self.slack else { return }
            if !press.dragging { NSCursor.closedHand.push() }
            press.dragging = true
            press.location = event.locationInWindow
            self.press = press
            track()
        }

        override func mouseUp(with event: NSEvent) {
            guard let press else { return }
            let point = convert(event.locationInWindow, from: nil)
            let inside = visibleRect.contains(point), showing = showing
            end()
            if press.dragging, inside { owner?.drop(press.item, point.y, showing) }
        }

        /// A drag ends with no drop when the panel closes under it, where no release of the mouse may reach the view.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            end()
            if let closing { NotificationCenter.default.removeObserver(closing) }
            closing = window.map { window in
                NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.end() }
                }
            }
        }

        /// Tells where the pointer is in the list now, and scrolls the list while the pointer is near its top or bottom.
        private func track() {
            guard let press else { return }
            let point = convert(press.location, from: nil)
            let inside = visibleRect.contains(point)
            owner?.drag(Drag(item: press.item, height: inside ? point.y : nil, showing: showing))
            guard inside, step(at: point.y) != 0 else {
                edgeScroll?.invalidate()
                edgeScroll = nil
                return
            }
            guard edgeScroll == nil else { return }
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.scrollOn() }
            }
            RunLoop.main.add(timer, forMode: .common)
            edgeScroll = timer
        }

        private func scrollOn() {
            guard let press else { return }
            let visible = visibleRect
            scroll(NSPoint(x: visible.minX, y: visible.minY + step(at: convert(press.location, from: nil).y)))
            track()
        }

        /// How far to scroll for a pointer at `height`: up near the top edge of what shows, down near the bottom edge,
        /// faster the nearer the edge, in whole points, and not past either end of the list.
        private func step(at height: CGFloat) -> CGFloat {
            let visible = visibleRect
            func speed(_ distance: CGFloat) -> CGFloat {
                (max(Self.edge - distance, 0) / Self.edge * Self.fastestStep).rounded(.up)
            }
            let up = min(speed(height - visible.minY), visible.minY - bounds.minY)
            let down = min(speed(visible.maxY - height), bounds.maxY - visible.maxY)
            return down - up
        }

        private var showing: ClosedRange<Double> {
            Double(visibleRect.minY)...Double(visibleRect.maxY)
        }

        private func end() {
            guard let press else { return }
            self.press = nil
            edgeScroll?.invalidate()
            edgeScroll = nil
            guard press.dragging else { return }
            NSCursor.pop()
            owner?.drag(nil)
        }
    }
}
