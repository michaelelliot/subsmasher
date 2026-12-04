import AppKit
import Testing

@testable import SubSmasher

/// Frames logged on a Mac with its built-in display and two external ones above it, the menu open on the right one.
struct MenuWindowAnchorTests {
    static let rightScreen = NSRect(x: 511, y: 745, width: 1920, height: 1080)
    static let icons = [
        NSRect(x: 2058, y: 1795, width: 67, height: 30),
        NSRect(x: 776, y: 719, width: 67, height: 26),
        NSRect(x: 138, y: 1795, width: 67, height: 30),
    ]

    @Test func movesAWindowThatOpenedBelowTheMenuBarBackUnderTheIcon() {
        let frame = NSRect(x: 2058, y: 1154, width: 320, height: 605)
        #expect(MenuWindowAnchor.origin(for: frame, screen: Self.rightScreen, icons: Self.icons) == NSPoint(x: 2058, y: 1188))
    }

    @Test func leavesAWindowAlreadyUnderTheIconWhereItIs() {
        let frame = NSRect(x: 2058, y: 1188, width: 320, height: 605)
        #expect(MenuWindowAnchor.origin(for: frame, screen: Self.rightScreen, icons: Self.icons) == frame.origin)
    }

    @Test func usesTheIconOnTheWindowsOwnScreen() {
        let builtIn = NSRect(x: 0, y: 0, width: 1147, height: 745)
        let frame = NSRect(x: 776, y: 100, width: 320, height: 541)
        #expect(MenuWindowAnchor.origin(for: frame, screen: builtIn, icons: Self.icons) == NSPoint(x: 776, y: 176))
    }

    @Test func ignoresWhereTheIconsWindowSaysItIsVertically() {
        let lowered = Self.icons.map { $0.offsetBy(dx: 0, dy: -21) }
        let frame = NSRect(x: 2058, y: 1154, width: 320, height: 605)
        #expect(MenuWindowAnchor.origin(for: frame, screen: Self.rightScreen, icons: lowered) == NSPoint(x: 2058, y: 1188))
    }

    @Test func leavesTheWindowAloneWithNoIconOnItsScreen() {
        let frame = NSRect(x: 2058, y: 1188, width: 320, height: 605)
        #expect(MenuWindowAnchor.origin(for: frame, screen: Self.rightScreen, icons: [Self.icons[1]]) == nil)
    }
}
