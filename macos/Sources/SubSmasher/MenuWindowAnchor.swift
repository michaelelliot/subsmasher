import AppKit
import SwiftUI

/// Keeps the menu's top edge just under its menu bar icon. MenuBarExtra's window normally opens there, but it has been
/// seen opening well below the menu bar, so it's put back whenever it opens, moves or resizes.
struct MenuWindowAnchor: NSViewRepresentable {
    /// The gap macOS 26 leaves between the menu bar icon and the window it opens.
    nonisolated static let gap: CGFloat = 2

    func makeNSView(context: Context) -> AnchorView { AnchorView() }
    func updateNSView(_ nsView: AnchorView, context: Context) {}

    /// Where a window with `frame` on `screen` belongs: `gap` under the one of `icons` on that screen (the menu bar
    /// icon has one per display), keeping its x. Nil when none of them is on that screen.
    nonisolated static func origin(for frame: NSRect, screen: NSRect, icons: [NSRect]) -> NSPoint? {
        guard let icon = icons.first(where: { screen.contains(NSPoint(x: $0.midX, y: $0.midY)) }) else { return nil }
        return NSPoint(x: frame.minX, y: icon.minY - gap - frame.height)
    }

    final class AnchorView: NSView {
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            let names = [NSWindow.didBecomeKeyNotification, NSWindow.didMoveNotification, NSWindow.didResizeNotification]
            observers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak window] _ in
                    MainActor.assumeIsolated {
                        guard let window, window.isVisible, let screen = window.screen else { return }
                        let icons = NSApp.windows.filter { $0.className == "NSStatusBarWindow" && $0.isVisible }.map(\.frame)
                        guard let origin = MenuWindowAnchor.origin(for: window.frame, screen: screen.frame, icons: icons),
                            origin != window.frame.origin
                        else { return }
                        window.setFrameOrigin(origin)
                    }
                }
            }
        }
    }
}
