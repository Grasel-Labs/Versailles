import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime
@testable import VersaillesLinux

/// The swap on Linux, with the extension of lies: the windows come from `Windows`, the move goes to `Swap`.
@Suite("Swapping windows on Linux")
struct LinuxSwappingTests {
    private static let state = """
        {"windows":[
          {"id":7,"pid":40,"title":"","kind":0,"app":"org.gnome.Terminal.desktop","wmClass":"Terminal","frame":[0,32,960,1048],"focused":true,"x11":false,"shown":true,"fullscreen":false,"maximized":false},
          {"id":8,"pid":41,"title":"","kind":0,"app":"firefox.desktop","wmClass":"firefox","frame":[960,32,960,1048],"focused":false,"x11":false,"shown":true,"fullscreen":false,"maximized":false}
        ],"screens":[{"frame":[0,0,1920,1080],"primary":true,"scale":1}],"pointer":[0,0],"overview":false,"asking":false}
        """

    @Test("The two visible windows split the screen, and the Swap call moves each to the other's frame")
    func swapOnLinux() async throws {
        let gnome = FakeShell(reply: { call in
            switch call.method {
            case "Windows": return Self.state
            case "Swap": return #""done""#
            default: return "null"
            }
        }, picture: nil)
        let command = LinuxWindowCommand(shell: GnomeShell(bus: gnome.way))
        let windows = try #require(await command.swappableWindows())
        #expect(windows.count == 2)
        let plan = WindowSwapPlanner.plan(WindowSwap(), windows: windows)
        guard case let .swaps(moves) = plan else { Issue.record("not a swap: \(plan)"); return }
        let outcome = await command.performWindowMoves(moves)
        guard case let .done(undo) = outcome else { Issue.record("not done: \(outcome)"); return }
        #expect(undo.map { $0.id } == [7, 8])
        let swap = try #require(gnome.everythingAsked.first { $0.method == "Swap" })
        #expect(swap.arguments.contains("\"id\":7") && swap.arguments.contains("\"id\":8"))
        #expect(swap.arguments.contains("\"to\":[960,32,960,1048]") || swap.arguments.contains("\"to\":[960,32,960,1048.0]"))
    }

    private static let oneFullScreen = """
        {"windows":[
          {"id":7,"pid":40,"title":"","kind":0,"app":"org.gnome.Terminal.desktop","wmClass":"Terminal","frame":[0,32,960,1048],"focused":true,"x11":false,"shown":true,"fullscreen":false,"maximized":false},
          {"id":8,"pid":41,"title":"","kind":0,"app":"firefox.desktop","wmClass":"firefox","frame":[960,32,960,1048],"focused":false,"x11":false,"shown":true,"fullscreen":true,"maximized":false}
        ],"screens":[{"frame":[0,0,1920,1080],"primary":true,"scale":1}],"pointer":[0,0],"overview":false,"asking":false}
        """

    @Test("A window in full screen is named before anything moves")
    func fullScreenIsNamed() async throws {
        let gnome = FakeShell(reply: { call in
            switch call.method {
            case "Windows": return Self.oneFullScreen
            case "Swap": return #""blocked:8:fullScreen""#
            default: return "null"
            }
        }, picture: nil)
        let command = LinuxWindowCommand(shell: GnomeShell(bus: gnome.way))
        let windows = try #require(await command.swappableWindows())
        guard case let .cannotMove(app, why) = WindowSwapPlanner.plan(WindowSwap(), windows: windows) else {
            Issue.record("not blocked"); return
        }
        #expect(why == .fullScreen && app.pid == 41)
        #expect(await command.performWindowMoves([]) == .notEnoughWindows)
    }

    @Test("Undoing the swap puts both windows back")
    func restore() async throws {
        let gnome = FakeShell(reply: { call in call.method == "Swap" ? #""done""# : "null" }, picture: nil)
        let command = LinuxWindowCommand(shell: GnomeShell(bus: gnome.way))
        let restore = WindowRestore(id: 7, app: AppRef(bundleID: nil, name: "Terminal", pid: 40),
                                    frame: Rect(x: 0, y: 32, width: 960, height: 1048), area: Rect(x: 0, y: 32, width: 1920, height: 1048))
        #expect(await command.restoreWindows([restore]))
    }

    @Test("Undoing the swap works even when the task is already cancelled")
    func restoreWhenCancelled() async throws {
        let gnome = FakeShell(reply: { call in call.method == "Swap" ? #""done""# : "null" }, picture: nil)
        let command = LinuxWindowCommand(shell: GnomeShell(bus: gnome.way))
        let area = Rect(x: 0, y: 32, width: 1920, height: 1048)
        let restores = [
            WindowRestore(id: 7, app: AppRef(bundleID: nil, name: "Terminal", pid: 40),
                          frame: Rect(x: 0, y: 32, width: 960, height: 1048), area: area),
            WindowRestore(id: 8, app: AppRef(bundleID: nil, name: "Firefox", pid: 41),
                          frame: Rect(x: 960, y: 32, width: 960, height: 1048), area: area),
        ]
        let done = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await command.restoreWindows(restores)
        }.value
        #expect(done)
        let swap = try #require(gnome.everythingAsked.first { $0.method == "Swap" })
        #expect(swap.arguments.contains("\"id\":7") && swap.arguments.contains("\"id\":8"))
    }
}
