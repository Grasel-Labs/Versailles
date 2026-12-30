import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesMac

/// Undoing a swap, with a window of lies: no window of this Mac is touched.
@Suite("A swap of two windows put back")
struct AXSwappingTests {
    private final class Window: MovableWindow, @unchecked Sendable {
        var now: Rect
        var roundsHeightTo: Double?
        var isDeaf = false
        /// How long after it is first told it does what it was told, as a busy program. By the clock and not by how often it is
        /// looked at: on a busy computer the looks come far apart.
        var answersAfter: Duration?
        private var firstTold: ContinuousClock.Instant?
        private var asked: Rect
        init(_ frame: Rect) { (now, asked) = (frame, frame) }
        var frame: Rect? {
            if let answersAfter, let firstTold, firstTold.duration(to: .now) >= answersAfter { now = asked }
            return now
        }
        var isShown = true
        func isSame(as other: Window) -> Bool { self === other }
        func move(to origin: Point) {
            guard !isDeaf else { return }
            asked.origin = origin
            told()
        }
        func resize(to size: Size) {
            guard !isDeaf else { return }
            var size = size
            if let step = roundsHeightTo { size.height = (size.height / step).rounded(.down) * step }
            asked.size = size
            told()
        }
        private func told() {
            if answersAfter == nil { now = asked } else if firstTold == nil { firstTold = .now }
        }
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

    private static let area = Rect(x: 0, y: 25, width: 1440, height: 1175)
    private static let left = Rect(x: 0, y: 25, width: 720, height: 1175)
    private static let right = Rect(x: 720, y: 25, width: 720, height: 1175)
    private static let firstApp = AppRef(bundleID: "test.first", name: "First", pid: 41)
    private static let secondApp = AppRef(bundleID: "test.second", name: "Second", pid: 42)

    private static func moves() -> [WindowMove] {
        [
            WindowMove(id: 1, app: firstApp, from: left, to: right, place: .right, area: area),
            WindowMove(id: 2, app: secondApp, from: right, to: left, place: .left, area: area),
        ]
    }

    @Test("A window that rounds its height to lines of 15 points still swaps")
    func swapWithRoundedHeight() {
        let first = Window(Self.left), second = Window(Self.right)
        first.roundsHeightTo = 15
        second.roundsHeightTo = 15
        let windows: [UInt64: Window] = [1: first, 2: second]
        let outcome = AXMenuCommand.moveTogether(
            Self.moves(), find: { windows[$0.id] }, forbids: { _ in false }, isCancelled: { false })
        guard case let .done(undo) = outcome else { Issue.record("not done: \(outcome)"); return }
        #expect(undo == [
            WindowRestore(id: 1, app: Self.firstApp, frame: Self.left, area: Self.area),
            WindowRestore(id: 2, app: Self.secondApp, frame: Self.right, area: Self.area),
        ])
        #expect(first.now.minX == Self.right.minX && second.now.minX == Self.left.minX)
        #expect(first.now.size.width == Self.right.size.width && second.now.size.width == Self.left.size.width)
    }

    @Test("A busy program that answers late still takes the size of the other window")
    func swapWithSlowWindow() {
        let small = Rect(x: 720, y: 25, width: 720, height: 600)
        let first = Window(Self.left), second = Window(small)
        first.answersAfter = .milliseconds(120)
        let windows: [UInt64: Window] = [1: first, 2: second]
        let outcome = AXMenuCommand.moveTogether([
            WindowMove(id: 1, app: Self.firstApp, from: Self.left, to: small, place: .topRight, area: Self.area),
            WindowMove(id: 2, app: Self.secondApp, from: small, to: Self.left, place: .left, area: Self.area),
        ], find: { windows[$0.id] }, forbids: { _ in false }, isCancelled: { false })
        guard case .done = outcome else { Issue.record("not done: \(outcome)"); return }
        #expect(first.now == small && second.now == Self.left)
    }

    @Test("A window that does not move makes the swap refused and puts both back")
    func swapWithStuckWindow() {
        let first = Window(Self.left), second = Window(Self.right)
        first.isDeaf = true
        let windows: [UInt64: Window] = [1: first, 2: second]
        let outcome = AXMenuCommand.moveTogether(
            Self.moves(), find: { windows[$0.id] }, forbids: { _ in false }, isCancelled: { false })
        #expect(outcome == .refused(app: Self.firstApp))
        #expect(first.now == Self.left && second.now == Self.right)
    }

    @Test("A swap called off puts both windows back")
    func swapCalledOff() {
        let first = Window(Self.left), second = Window(Self.right)
        let windows: [UInt64: Window] = [1: first, 2: second]
        let outcome = AXMenuCommand.moveTogether(
            Self.moves(), find: { windows[$0.id] }, forbids: { _ in false }, isCancelled: { true })
        #expect(outcome == .taken)
        #expect(first.now == Self.left && second.now == Self.right)
    }
}
