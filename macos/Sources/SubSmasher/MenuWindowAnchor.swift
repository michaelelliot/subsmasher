import AppKit
import OSLog
import SwiftUI

/// Keeps the menu's top edge just under the menu bar. MenuBarExtra's window normally opens there, but after the app has
/// run a while it has been seen well below the menu bar, so it's put back whenever it opens, moves or resizes, shown or
/// not.
struct MenuWindowAnchor: NSViewRepresentable {
    /// The gap macOS 26 leaves between the menu bar and the window an icon opens.
    nonisolated static let gap: CGFloat = 2

    func makeNSView(context: Context) -> AnchorView { AnchorView() }
    func updateNSView(_ nsView: AnchorView, context: Context) {}

    /// Where a window with `frame` on `screen` belongs: `gap` under the menu bar at the top of `screen`, keeping its x.
    /// The menu bar is as tall as the one of `icons` on that screen (the menu bar icon has one per display). Nil when
    /// none of them is on that screen.
    nonisolated static func origin(for frame: NSRect, screen: NSRect, icons: [NSRect]) -> NSPoint? {
        guard let icon = icons.first(where: { screen.contains(NSPoint(x: $0.midX, y: $0.midY)) }) else { return nil }
        return NSPoint(x: frame.minX, y: screen.maxY - icon.height - gap - frame.height)
    }

    final class AnchorView: NSView {
        private static let log = Logger(subsystem: "local.subsmasher.SubSmasher", category: "menu")
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            let names = [
                NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
                NSWindow.didMoveNotification, NSWindow.didResizeNotification,
            ]
            observers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak window] _ in
                    MainActor.assumeIsolated { if let window { Self.anchor(window, after: name.rawValue) } }
                }
            }
            Self.anchor(window, after: "attaching")
        }

        /// Logs each open and each move, so a misplaced menu can be explained afterwards.
        private static func anchor(_ window: NSWindow, after event: String) {
            let frame = NSStringFromRect(window.frame)
            guard let screen = window.screen else {
                log.notice("\(event, privacy: .public): the menu at \(frame, privacy: .public) is on no screen")
                return
            }
            let icons = NSApp.windows.filter { $0.className == "NSStatusBarWindow" }.map(\.frame)
            let origin = MenuWindowAnchor.origin(for: window.frame, screen: screen.frame, icons: icons)
            let moves = origin.map { $0 != window.frame.origin } ?? false
            if moves || origin == nil || event == "attaching" || event == NSWindow.didBecomeKeyNotification.rawValue {
                log.notice("""
                    \(event, privacy: .public): the menu at \(frame, privacy: .public) belongs at \
                    \(origin.map(NSStringFromPoint) ?? "no icon on its screen", privacy: .public), \
                    visible: \(window.isVisible, privacy: .public), screen: \(NSStringFromRect(screen.frame), privacy: .public), \
                    icons: \(icons.map(NSStringFromRect).joined(separator: ", "), privacy: .public)
                    """)
            }
            if moves, let origin { window.setFrameOrigin(origin) }
        }
    }
}
