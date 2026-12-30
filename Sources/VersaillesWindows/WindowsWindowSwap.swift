import Foundation
import WinSDK
import VersaillesCore
import VersaillesRuntime

/// The last windows put in place on Windows, for a swap that names none of the two.
final class PlacedWindowLogWindows: @unchecked Sendable {
    static let shared = PlacedWindowLogWindows()
    static let maxAge: TimeInterval = 180
    private struct Entry {
        var app: AppRef
        var frame: Rect?
        var place: WindowPlace?
        var at: Date
    }
    private let lock = NSLock()
    private var entries: [Entry] = []

    func record(_ app: AppRef, frame: Rect? = nil, place: WindowPlace? = nil) {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        entries = entries.filter { now.timeIntervalSince($0.at) < Self.maxAge }
        entries.removeAll { $0.app.pid == app.pid }
        entries.append(Entry(app: app, frame: frame, place: place, at: now))
        if entries.count > 6 { entries.removeFirst(entries.count - 6) }
    }

    func recent() -> [RecentlyPlacedWindow] {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        return entries.filter { now.timeIntervalSince($0.at) < Self.maxAge }.reversed().map {
            RecentlyPlacedWindow(app: $0.app, frame: $0.frame, place: $0.place)
        }
    }
}

extension WindowsMenuCommand {
    public func swappableWindows() async -> [SwappableWindow]? {
        let own = ProcessInfo.processInfo.processIdentifier
        let front = foregroundWindow()
        var result: [SwappableWindow] = []
        for window in applicationWindows() where window.isOnTheScreen {
            guard window.pid != own else { continue }
            let app = window.appRef
            if app.bundleID?.lowercased().contains("versailles") == true { continue }
            guard let area = WindowsWindowPlacement.workArea(of: window.handle) else { continue }
            let frame = WindowsWindowPlacement.visibleFrame(of: window.handle)
            result.append(SwappableWindow(
                id: UInt64(UInt(bitPattern: handleValue(window.handle))), app: app, frame: frame, area: area,
                isFront: front.map { handleValue($0.handle) == handleValue(window.handle) } ?? false,
                block: WindowsWindowPlacement.block(of: window.handle)))
        }
        return result
    }

    public func recentlyPlacedWindows() async -> [RecentlyPlacedWindow] { PlacedWindowLogWindows.shared.recent() }

    public func hasRecentPair() -> Bool { WindowSwapPlanner.hasRecentPair(PlacedWindowLogWindows.shared.recent()) }

    public func performWindowMoves(_ moves: [WindowMove]) async -> WindowMoveOutcome {
        await swapMoves(moves)
    }

    public func restoreWindows(_ restores: [WindowRestore]) async -> Bool {
        let moves = restores.map {
            WindowMove(id: $0.id, app: $0.app, from: $0.frame, to: $0.frame,
                       place: WindowSwapPlanner.place(covering: $0.frame, in: $0.area), area: $0.area)
        }
        // Undo is asked on purpose and finishes even from a task already cancelled: the swap must not inherit it.
        let swapMoves = self.swapMoves
        let outcome = await Task.detached { await swapMoves(moves) }.value
        if case .done(_) = outcome { return true }
        return false
    }
}
