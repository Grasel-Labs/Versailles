import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesLinux

/// Behind the lock and under a question of the system, nothing is read, pressed or moved.
@Suite struct LinuxOutOfReachTests {
    private static func gnome(asking: Bool?) -> FakeShell {
        FakeShell { method in
            guard let asking else { return nil }
            return method != "Windows" ? "true" : """
                {"windows":[{"id":7,"pid":40,"title":"","kind":0,"app":null,"wmClass":null,"frame":[0,0,9,9],"focused":true,"x11":false,"shown":true}],
                "screens":[],"pointer":[0,0],"overview":false,"asking":\(asking)}
                """
        }
    }

    /// Nil: the extension is off, as it is behind the lock.
    private static let cases: [(Bool?, ScreenOutOfReach?)] = [(false, nil), (true, .systemWindow), (nil, .unknownScreen)]

    @Test(arguments: cases) func theScreenAndTheHandsSayWhyTheyCannotBeUsed(_ asking: Bool?, _ reason: ScreenOutOfReach?) {
        let gnome = Self.gnome(asking: asking), shell = GnomeShell(bus: gnome.way)
        let screen: any ScreenSource = LinuxScreenSource(reader: LinuxAccessibilityReader(includeConsoleHostsAsOwn: false), shell: shell)
        let hands: any InputDriver = LinuxInputDriver(shell: shell)
        #expect(screen.outOfReach == reason)
        #expect(hands.outOfReach == reason)
    }

    /// "Nothing pressed" would be taken for a window that did not move, or for a program that did not come back.
    @Test(arguments: [(true, ScreenOutOfReach.systemWindow), (nil, .unknownScreen)] as [(Bool?, ScreenOutOfReach)])
    func theWindowsAreNotTouchedAndTheReasonGoesUp(_ asking: Bool?, _ reason: ScreenOutOfReach) async {
        let gnome = Self.gnome(asking: asking), shell = GnomeShell(bus: gnome.way)
        let app = AppRef(bundleID: "org.example.Editor", name: "Editor", pid: 40), window = LinuxWindowCommand(shell: shell, recentLog: LinuxPlacedWindowLog())
        await #expect(throws: reason) {
            try await window.pressMenuItem(titledAnyOf: ScreenIntentResolver.fullScreenMenuTitles(enter: true), in: app, timeout: .seconds(1))
        }
        await #expect(throws: reason) {
            try await window.pressMenuItem(titledAnyOf: ["Left"], inSubmenuTitledAnyOf: [], in: app, timeout: .seconds(1))
        }
        await #expect(throws: reason) { try await LinuxApplicationController(entries: .shared, shell: shell).activate(app) }
        #expect(Set(gnome.everythingAsked.map(\.method)) == ["Windows"])
    }
}
