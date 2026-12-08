import AppKit
import Testing

@testable import SubSmasher

/// Heights from a Mac where the menu shrank from 1011 to 585 points after a refresh.
struct MenuWindowFitTests {
    static let window = NSRect(x: 2057, y: 782, width: 320, height: 1011)

    @Test func shrinksAWindowTallerThanItsMenuKeepingItsTopEdge() {
        let frame = MenuWindowFit.frame(for: Self.window, contentHeight: 1011, menuHeight: 585)
        #expect(frame == NSRect(x: 2057, y: 1208, width: 320, height: 585))
        #expect(frame?.maxY == Self.window.maxY)
    }

    @Test func leavesAWindowThatFitsItsMenuAlone() {
        #expect(MenuWindowFit.frame(for: Self.window, contentHeight: 1011, menuHeight: 1011) == nil)
    }

    @Test func leavesGrowingTheWindowToSwiftUI() {
        #expect(MenuWindowFit.frame(for: Self.window, contentHeight: 1011, menuHeight: 1100) == nil)
    }

    @Test func keepsAnyWindowChromeAboveTheContent() {
        let titled = NSRect(x: 2057, y: 782, width: 320, height: 1039)
        let frame = MenuWindowFit.frame(for: titled, contentHeight: 1011, menuHeight: 585)
        #expect(frame == NSRect(x: 2057, y: 1208, width: 320, height: 613))
    }
}
