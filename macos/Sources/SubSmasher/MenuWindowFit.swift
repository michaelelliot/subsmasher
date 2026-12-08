import AppKit
import SwiftUI

/// Keeps the menu's window as tall as the menu. MenuBarExtra grows its window when the menu gets taller but doesn't
/// shrink it when the menu gets shorter, and centres the menu in the space left over, which opens a gap under the menu
/// bar. This shrinks the window back to the menu, keeping its top edge where it is.
struct MenuWindowFit: NSViewRepresentable {
    func makeNSView(context: Context) -> FitView { FitView() }
    func updateNSView(_ nsView: FitView, context: Context) {}

    /// The frame that shrinks a window whose content area is `contentHeight` tall to a menu `menuHeight` tall, keeping
    /// its top edge. Nil when the menu already fills it or is taller.
    nonisolated static func frame(for frame: NSRect, contentHeight: CGFloat, menuHeight: CGFloat) -> NSRect? {
        let excess = contentHeight - menuHeight
        guard excess >= 0.5 else { return nil }
        return NSRect(x: frame.minX, y: frame.minY + excess, width: frame.width, height: frame.height - excess)
    }

    /// Sits behind the menu, so it's always the menu's size.
    final class FitView: NSView {
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observer.map(NotificationCenter.default.removeObserver)
            observer = window.map { window in
                NotificationCenter.default.addObserver(
                    forName: NSWindow.didResizeNotification, object: window, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.fitWindow() }
                }
            }
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            // Not while SwiftUI is still laying out the menu.
            DispatchQueue.main.async { [weak self] in self?.fitWindow() }
        }

        private func fitWindow() {
            guard let window, let contentHeight = window.contentView?.bounds.height,
                let frame = MenuWindowFit.frame(for: window.frame, contentHeight: contentHeight, menuHeight: bounds.height)
            else { return }
            window.setFrame(frame, display: true)
        }
    }
}
