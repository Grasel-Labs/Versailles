import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// What the Window menu does on the Mac for the window in front: the shell does it here, for any program. As keys, F11 is a
/// switch that could enter instead of leaving, Esc takes few programs out of full screen, and the ones that tile a window may be turned
/// off, or be an arrow typed in it while the shortcut is held.
struct LinuxWindowCommand: MenuCommandPressing {
    var shell = GnomeShell()
    private struct FullScreen: Encodable, Sendable { var id: UInt64, on: Bool, byKey: Bool }
    /// `part`: x, y, width and height, from 0 to 1, of what is free in the screen of the window.
    private struct Place: Encodable, Sendable { var id: UInt64, part: [Double] }

    func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async -> MenuCommandOutcome {
        guard let on = Self.entersFullScreen(titles), let window = try? await shell.state().front, window.pid == app.pid,
              (try? await shell.call(
                "FullScreen", FullScreen(id: window.id, on: on, byKey: KnownApplications.isBrowser(app.bundleID)), as: Bool.self)) == true
        else { return .notPressed }
        return .pressed
    }

    /// Nil when the item is another one: no program has a menu bar to look for it in.
    static func entersFullScreen(_ titles: [String]) -> Bool? {
        [true, false].first { ScreenIntentResolver.fullScreenMenuTitles(enter: $0) == titles }
    }

    func pressMenuItem(
        titledAnyOf titles: [String], inSubmenuTitledAnyOf submenus: [String], in app: AppRef, timeout: Duration
    ) async -> MenuCommandOutcome {
        let halves = [("Left", [0, 0, 0.5, 1]), ("Right", [0.5, 0, 0.5, 1])]
        guard let (side, part) = halves.first(where: { titles.contains($0.0) }) else { return .notPressed }
        do {
            guard let front = try await shell.state().front, front.pid == app.pid else {
                WindowsTrace.log("window: not put on the half \(side), another one is in front")
                return .notPressed
            }
            guard try await shell.call("Place", Place(id: front.id, part: part), as: Bool.self) else {
                WindowsTrace.log("window: did not go to the half \(side)")
                return .notPressed
            }
        } catch {
            WindowsTrace.log("window: not put on the half \(side): \(error)")
            return .notPressed
        }
        return .pressed
    }
}
