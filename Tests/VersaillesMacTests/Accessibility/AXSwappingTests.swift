import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesMac

/// Undoing a swap, with a window of lies: no window of this Mac is touched.
@Suite("A swap of two windows put back")
struct AXSwappingTests {
    private final class Window: MovableWindow, @unchecked Sendable {
        var now: Rect
        init(_ frame: Rect) { now = frame }
        var frame: Rect? { now }
        var isShown = true
        func isSame(as other: Window) -> Bool { self === other }
        func move(to origin: Point) { now.origin = origin }
        func resize(to size: Size) { now.size = size }
    }

    @Test("Undo puts both windows back even when the task is already cancelled")
    func restoreUnderCancellation() async {
        let left = Rect(x: 0, y: 25, width: 720, height: 875)
        let right = Rect(x: 720, y: 25, width: 720, height: 875)
        let first = Window(right), second = Window(left)
        let app = AppRef(bundleID: "test.app", name: "App", pid: 42)
        let restores = [
            WindowRestore(id: 1, app: app, frame: left, area: Rect(x: 0, y: 25, width: 1440, height: 875)),
            WindowRestore(id: 2, app: app, frame: right, area: Rect(x: 0, y: 25, width: 1440, height: 875)),
        ]
        let windows: [UInt64: Window] = [1: first, 2: second]
        let done = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await AXMenuCommand.restore(restores) { windows[$0.id] }
        }.value
        #expect(done)
        #expect(first.now == left)
        #expect(second.now == right)
    }
}
