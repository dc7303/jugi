import AppKit
import SwiftUI

/// The field in which the person types a heading's name in place. It takes the keyboard when it shows, with the name
/// selected. Return, a press elsewhere, and the panel closing keep what it holds, and Escape keeps the old name. It
/// is an AppKit field, because SwiftUI's cannot select its text before macOS 15.
struct NameField: NSViewRepresentable {
    let name: String
    /// Called once, when the typing ends, with what the field holds, or with nil after Escape.
    let end: (String?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> Field {
        let field = Field(string: name)
        field.controlSize = .small
        field.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .semibold)
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setAccessibilityLabel("Heading name")
        field.delegate = context.coordinator
        context.coordinator.end = end
        context.coordinator.watch(field)
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.end = end
    }

    static func dismantleNSView(_ field: Field, coordinator: Coordinator) {
        coordinator.stopWatching()
    }

    final class Field: NSTextField {
        /// Taking the keyboard selects the name. It waits for the panel to lay the field out.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window === window else { return }
                window.makeFirstResponder(self)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var end: (String?) -> Void = { _ in }
        private var ended = false
        private var presses: Any?
        private var closing: (any NSObjectProtocol)?

        /// A press on something that does not take the keyboard leaves the keyboard with the field, and so does the
        /// panel closing, so the field learns of both here.
        func watch(_ field: Field) {
            presses = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self, weak field] event in
                MainActor.assumeIsolated {
                    guard let self, let field else { return }
                    if event.window !== field.window || !field.bounds.contains(field.convert(event.locationInWindow, from: nil)) {
                        self.finish(field.stringValue)
                    }
                }
                return event
            }
            closing = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { [weak self, weak field] notification in
                let window = notification.object as? NSWindow
                MainActor.assumeIsolated {
                    guard let self, let field, window === field.window else { return }
                    self.finish(field.stringValue)
                }
            }
        }

        func stopWatching() {
            if let presses { NSEvent.removeMonitor(presses) }
            if let closing { NotificationCenter.default.removeObserver(closing) }
            presses = nil
            closing = nil
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): finish(textView.string)
            case #selector(NSResponder.cancelOperation(_:)): finish(nil)
            default: return false
            }
            return true
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            finish((notification.object as? NSTextField)?.stringValue)
        }

        private func finish(_ name: String?) {
            guard !ended else { return }
            ended = true
            end(name)
        }
    }
}
