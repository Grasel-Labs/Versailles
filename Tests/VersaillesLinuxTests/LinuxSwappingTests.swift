import Dispatch
import Foundation
import Synchronization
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
        let command = LinuxWindowCommand(shell: GnomeShell(bus: gnome.way), recentLog: LinuxPlacedWindowLog())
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


    @Test("The command that places and the one that reads the recent pair share the log, as the session builds them")
    func sharedRecentLogBetweenSessionCommands() async throws {
        let front = Mutex<Int32>(40)
        let gnome = FakeShell(reply: { call in
            switch call.method {
            case "Windows": return Self.state(front.withLock { $0 })
            case "Place": return "true"
            default: return "null"
            }
        }, picture: nil)
        let bus = GnomeShell(bus: gnome.way)
        let executorCommand = LinuxWindowCommand(shell: bus), routerCommand = LinuxWindowCommand(shell: bus)
        let lumora = AppRef(bundleID: "org.example.lumora", name: "Lumora", pid: 40)
        let cartas = AppRef(bundleID: "org.example.cartas", name: "Cartas", pid: 41)
        #expect(try await executorCommand.pressMenuItem(titledAnyOf: WindowPlace.right.itemTitles, inSubmenuTitledAnyOf: WindowPlace.menuTitles, in: lumora, timeout: .seconds(1)) == .pressed)
        front.withLock { $0 = 41 }
        #expect(try await executorCommand.pressMenuItem(titledAnyOf: WindowPlace.left.itemTitles, inSubmenuTitledAnyOf: WindowPlace.menuTitles, in: cartas, timeout: .seconds(1)) == .pressed)
        #expect(await routerCommand.recentlyPlacedWindows().count == 2)
        #expect(routerCommand.hasRecentPair())

        front.withLock { $0 = 40 }
        #expect(try await executorCommand.pressMenuItem(titledAnyOf: WindowPlace.left.itemTitles, inSubmenuTitledAnyOf: WindowPlace.menuTitles, in: lumora, timeout: .seconds(1)) == .pressed)
        front.withLock { $0 = 41 }
        #expect(try await executorCommand.pressMenuItem(titledAnyOf: WindowPlace.left.itemTitles, inSubmenuTitledAnyOf: WindowPlace.menuTitles, in: cartas, timeout: .seconds(1)) == .pressed)
        #expect(!routerCommand.hasRecentPair(), "two windows placed at the same place overlap")
    }

    @Test("The recent placement log survives a clock that goes backwards")
    func recentLogClockGoingBackwards() {
        let now = Mutex<DispatchTime>(DispatchTime(uptimeNanoseconds: 200_000_000_000))
        let log = LinuxPlacedWindowLog(now: { now.withLock { $0 } })
        let lumora = AppRef(bundleID: "org.example.lumora", name: "Lumora", pid: 40)
        let cartas = AppRef(bundleID: "org.example.cartas", name: "Cartas", pid: 41)
        log.record(lumora, frame: nil, place: .left)
        now.withLock { $0 = DispatchTime(uptimeNanoseconds: 100_000_000_000) }
        #expect(log.recent().map(\.app.pid) == [40])
        log.record(cartas, frame: nil, place: .right)
        #expect(log.recent().map(\.app.pid) == [41, 40])
    }

    @Test("Recording and reading the recent placements at once never overflows")
    func recentLogConcurrentRecordAndRecent() async {
        let log = LinuxPlacedWindowLog()
        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<4 {
                group.addTask {
                    for step in 0..<2000 {
                        let pid = Int32(40 + (worker + step) % 4)
                        log.record(AppRef(bundleID: "org.example.app\(pid)", name: "App\(pid)", pid: pid), frame: nil, place: .left)
                    }
                }
                group.addTask {
                    for _ in 0..<2000 {
                        _ = log.recent()
                        _ = log.hasRecentPair()
                    }
                }
            }
        }
        #expect(!log.recent().isEmpty)
    }

    private static func state(_ pid: Int32) -> String {
        let left = pid == 40 ? "true" : "false", right = pid == 41 ? "true" : "false"
        return """
            {"windows":[
              {"id":7,"pid":40,"title":"","kind":0,"app":"org.example.lumora.desktop","wmClass":"Lumora","frame":[0,32,960,1048],"focused":\(left),"x11":false,"shown":true,"fullscreen":false,"maximized":false},
              {"id":8,"pid":41,"title":"","kind":0,"app":"org.example.cartas.desktop","wmClass":"Cartas","frame":[960,32,960,1048],"focused":\(right),"x11":false,"shown":true,"fullscreen":false,"maximized":false}
            ],"screens":[{"frame":[0,0,1920,1080],"primary":true,"scale":1}],"pointer":[0,0],"overview":false,"asking":false}
            """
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
        let command = LinuxWindowCommand(shell: GnomeShell(bus: gnome.way), recentLog: LinuxPlacedWindowLog())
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
        let command = LinuxWindowCommand(shell: GnomeShell(bus: gnome.way), recentLog: LinuxPlacedWindowLog())
        let restore = WindowRestore(id: 7, app: AppRef(bundleID: nil, name: "Terminal", pid: 40),
                                    frame: Rect(x: 0, y: 32, width: 960, height: 1048), area: Rect(x: 0, y: 32, width: 1920, height: 1048))
        #expect(await command.restoreWindows([restore]))
    }

    @Test("Undoing the swap works even when the task is already cancelled")
    func restoreWhenCancelled() async throws {
        let gnome = FakeShell(reply: { call in call.method == "Swap" ? #""done""# : "null" }, picture: nil)
        let command = LinuxWindowCommand(shell: GnomeShell(bus: gnome.way), recentLog: LinuxPlacedWindowLog())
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
