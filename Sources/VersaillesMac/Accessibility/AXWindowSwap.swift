import AppKit
import ApplicationServices
import os
import VersaillesCore
import VersaillesRuntime

/// The last windows this application put in place, by their application and frame, kept for a few minutes for a swap
/// that names none of the two.
final class PlacedWindowLog: Sendable {
    static let shared = PlacedWindowLog()
    static let maxAge: Duration = .seconds(180)
    private struct Entry: Sendable {
        var app: AppRef
        var frame: Rect?
        var place: WindowPlace?
        var at: ContinuousClock.Instant
    }
    private let entries = OSAllocatedUnfairLock<[Entry]>(initialState: [])

    func record(_ app: AppRef, frame: Rect?, place: WindowPlace? = nil) {
        entries.withLock { list in
            let now = ContinuousClock.now
            list = list.filter { $0.at.duration(to: now) < Self.maxAge }
            list.removeAll { entry in
                guard entry.app.pid == app.pid else { return false }
                guard let old = entry.frame, let new = frame else { return true }
                return Self.close(old, new, within: 24)
            }
            list.append(Entry(app: app, frame: frame, place: place, at: now))
            if list.count > 6 { list.removeFirst(list.count - 6) }
        }
    }

    func recent() -> [RecentlyPlacedWindow] {
        entries.withLock { list in
            let now = ContinuousClock.now
            return list.filter { $0.at.duration(to: now) < Self.maxAge }.reversed().map {
                RecentlyPlacedWindow(app: $0.app, frame: $0.frame, place: $0.place)
            }
        }
    }

    func hasRecentPair() -> Bool { WindowSwapPlanner.hasRecentPair(recent()) }

    private static func close(_ one: Rect, _ other: Rect, within tolerance: Double) -> Bool {
        abs(one.minX - other.minX) <= tolerance && abs(one.minY - other.minY) <= tolerance
            && abs(one.maxX - other.maxX) <= tolerance && abs(one.maxY - other.maxY) <= tolerance
    }
}

extension AXMenuCommand {
    public func swappableWindows() async -> [SwappableWindow]? {
        guard AXIsProcessTrusted() else { return nil }
        let screens = await Self.screens()
        let listed = WindowList.onScreen() ?? []
        let frontPid = await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0 }
        let ownPid = ProcessInfo.processInfo.processIdentifier
        var ownBundles: Set<String> = ["dev.versailles.app", "dev.versailles.testhost"]
        if let own = Bundle.main.bundleIdentifier?.lowercased() { ownBundles.insert(own) }
        var accessibility: [pid_t: [AXMovableWindow]] = [:]
        var result: [SwappableWindow] = []
        for info in listed {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPid,
                  let running = NSRunningApplication(processIdentifier: pid) else { continue }
            if let bundle = running.bundleIdentifier?.lowercased(), ownBundles.contains(bundle) || bundle == "com.apple.dock" { continue }
            let owner = (info[kCGWindowOwnerName as String] as? String ?? "").lowercased()
            if owner == "window server" || owner == "dock" { continue }
            guard (info[kCGWindowLayer as String] as? Int) == 0 else { continue }
            guard (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.01 else { continue }
            guard let bounds = info[kCGWindowBounds as String] as? NSDictionary, let cg = CGRect(dictionaryRepresentation: bounds) else { continue }
            guard cg.width >= 80, cg.height >= 60 else { continue }
            guard let number = (info[kCGWindowNumber as String] as? NSNumber)?.uint64Value, number != 0 else { continue }
            let frame = Rect(x: cg.minX, y: cg.minY, width: cg.width, height: cg.height)
            let windows = accessibility[pid] ?? AXMovableWindow.listed(of: pid)
            accessibility[pid] = windows
            guard let ax = windows.filter({ $0.isOrdinary }).min(by: { Self.distance($0.frame, frame) < Self.distance($1.frame, frame) }),
                  Self.distance(ax.frame, frame) <= 24, let actual = ax.frame, let area = AXWindowMover.area(for: actual, screens: screens) else { continue }
            var block: WindowMoveBlock?
            if ax.isFullScreen { block = .fullScreen }
            else if Self.fills(actual, area) { block = .maximized }
            else if !ax.canMove { block = .system }
            let app = AppRef(bundleID: running.bundleIdentifier, name: running.localizedName ?? owner, pid: pid)
            result.append(SwappableWindow(id: number, app: app, frame: actual, area: area, isFront: false, block: block))
        }
        if let index = result.firstIndex(where: { $0.app.pid == frontPid }) { result[index].isFront = true }
        else if !result.isEmpty { result[0].isFront = true }
        return result
    }

    public func recentlyPlacedWindows() async -> [RecentlyPlacedWindow] { PlacedWindowLog.shared.recent() }
    public func hasRecentPair() -> Bool { PlacedWindowLog.shared.hasRecentPair() }

    public func performWindowMoves(_ moves: [WindowMove]) async -> WindowMoveOutcome {
        guard AXIsProcessTrusted(), !moves.isEmpty else { return moves.isEmpty ? .notEnoughWindows : .blocked(app: moves[0].app, why: .system) }
        guard !Task.isCancelled else { return .taken }
        let isCancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Self.queue.async {
                    continuation.resume(returning: Self.moveTogether(
                        moves, find: { Self.movableWindow(id: $0.id, app: $0.app) },
                        isCancelled: { isCancelled.withLock { $0 } }))
                }
            }
        } onCancel: { isCancelled.withLock { $0 = true } }
    }

    public func restoreWindows(_ restores: [WindowRestore]) async -> Bool {
        guard AXIsProcessTrusted(), !restores.isEmpty else { return false }
        return await Self.restore(restores) { Self.movableWindow(id: $0.id, app: $0.app) }
    }

    /// Puts back the windows of a swap. Undo is asked on purpose and finishes even when the task that asks is already
    /// cancelled: a request called off after the swap still owes the person both windows as they were.
    static func restore<W: MovableWindow & Sendable>(_ restores: [WindowRestore], find: @escaping @Sendable (WindowRestore) -> W?) async -> Bool {
        await withCheckedContinuation { continuation in
            Self.queue.async {
                var all = true
                for restore in restores {
                    guard let window = find(restore) else { all = false; continue }
                    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
                    Self.tell(window, restore.frame)
                    var last: Rect?, rested = 0
                    while ContinuousClock.now < deadline {
                        let now = window.frame
                        if Self.close(now, restore.frame, within: 3) { last = now; break }
                        rested = now == last ? rested + 1 : 0
                        last = now
                        if rested >= 3 { Self.tell(window, restore.frame); rested = 0 }
                        usleep(10_000)
                    }
                    if !Self.close(window.frame, restore.frame, within: 4) { all = false }
                }
                continuation.resume(returning: all)
            }
        }
    }

    // MARK: - Moving both windows together (on `AXMenuCommand.queue`)

    private struct SwapProgress { var last: Rect?; var rested = 0; var corrections = 0; var isDone = false }

    static func moveTogether<W: MovableWindow & Sendable>(
        _ moves: [WindowMove], find: @escaping @Sendable (WindowMove) -> W?,
        forbids: @escaping @Sendable (AppRef) -> Bool = { SystemQuestion.forbidsMoving($0) },
        isCancelled: @escaping @Sendable () -> Bool
    ) -> WindowMoveOutcome {
        guard moves.count >= 1 else { return .notEnoughWindows }
        var windows: [(move: WindowMove, window: W, original: Rect)] = []
        for move in moves {
            if forbids(move.app) { return .blocked(app: move.app, why: .system) }
            guard let window = find(move), let frame = window.frame else {
                return .blocked(app: move.app, why: .system)
            }
            if window.isFullScreen { return .blocked(app: move.app, why: .fullScreen) }
            if !window.isShown { return .blocked(app: move.app, why: .system) }
            if fills(frame, move.area) { return .blocked(app: move.app, why: .maximized) }
            guard window.canMove else { return .blocked(app: move.app, why: .system) }
            windows.append((move, window, frame))
        }
        let originals = windows.map { WindowRestore(id: $0.move.id, app: $0.move.app, frame: $0.original, area: $0.move.area) }
        let hands = windows.map { _ in Hands() }
        // Both are told first, before any wait: they move together, not one after the other.
        for entry in windows { tell(entry.window, entry.move.to) }
        var progress = Array(repeating: SwapProgress(), count: windows.count)
        let started = ContinuousClock.now
        let limit: Duration = .seconds(1.5), late: Duration = .milliseconds(300)
        while true {
            if isCancelled() {
                // A window the person took in hand is theirs: put back only the others.
                for (index, entry) in windows.enumerated() where !hands[index].haveTouched(entry.window.frame) {
                    tell(entry.window, entry.original)
                }
                return .taken
            }
            var allDone = true
            for index in windows.indices where !progress[index].isDone {
                let entry = windows[index], move = entry.move
                guard let now = entry.window.frame else {
                    for one in windows { tell(one.window, one.original) }
                    return .refused(app: move.app)
                }
                let state = WindowSwapPlanner.progress(of: now, toward: move.to, at: move.place, in: move.area)
                if state == .arrived {
                    progress[index].isDone = true
                    continue
                }
                if state == .keptOwnSize {
                    // It refuses that size and rests on the place with its own: ready once it stops moving. One that was there
                    // from the start may only be late to answer.
                    progress[index].rested = now == progress[index].last ? progress[index].rested + 1 : 0
                    progress[index].last = now
                    if progress[index].rested >= 2, now != entry.original || started.duration(to: ContinuousClock.now) >= late {
                        progress[index].isDone = true
                        continue
                    }
                    allDone = false
                    continue
                }
                allDone = false
                progress[index].rested = now == progress[index].last ? progress[index].rested + 1 : 0
                progress[index].last = now
                if progress[index].rested >= 2 {
                    let elapsed = started.duration(to: ContinuousClock.now)
                    guard elapsed < late else {
                        for one in windows { tell(one.window, one.original) }
                        return .refused(app: move.app)
                    }
                    // A busy program answers late: it is told again now and then, and waited for until then.
                    guard elapsed >= .milliseconds(100) * progress[index].corrections else { continue }
                    progress[index].corrections += 1
                    progress[index].rested = 0
                    // One still where it was has refused nothing yet.
                    if now != entry.original, WindowSwapPlanner.refusesSize(of: now, toward: move.to) {
                        tell(entry.window, move.place.frame(in: move.area, keeping: now.size))
                    } else {
                        tell(entry.window, move.to)
                    }
                }
            }
            if allDone {
                for entry in windows where !entry.move.app.name.isEmpty {
                    PlacedWindowLog.shared.record(entry.move.app, frame: entry.window.frame, place: entry.move.place)
                }
                return .done(undo: originals)
            }
            if started.duration(to: ContinuousClock.now) >= limit {
                for one in windows { tell(one.window, one.original) }
                let failed = windows.indices.first { !progress[$0].isDone }.map { windows[$0].move.app } ?? windows[0].move.app
                return .refused(app: failed)
            }
            usleep(10_000)
        }
    }

    private static func movableWindow(id: UInt64, app: AppRef) -> AXMovableWindow? {
        let listed = WindowList.onScreen() ?? []
        let bounds = listed.first { (($0[kCGWindowNumber as String] as? NSNumber)?.uint64Value) == id }
            .flatMap { $0[kCGWindowBounds as String] as? NSDictionary }
            .flatMap { CGRect(dictionaryRepresentation: $0) }
        let frame = bounds.map { Rect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height) }
        let windows = AXMovableWindow.listed(of: app.pid).filter { $0.isOrdinary }
        guard let frame else { return windows.first }
        return windows.min { distance($0.frame, frame) < distance($1.frame, frame) }.flatMap { distance($0.frame, frame) <= 24 ? $0 : nil }
    }

    private static func tell<W: MovableWindow>(_ window: W, _ frame: Rect) {
        window.resize(to: frame.size)
        window.move(to: frame.origin)
        window.resize(to: frame.size)
    }

    private static func distance(_ one: Rect?, _ other: Rect) -> Double {
        guard let one else { return .infinity }
        return abs(one.minX - other.minX) + abs(one.minY - other.minY) + abs(one.maxX - other.maxX) + abs(one.maxY - other.maxY)
    }

    private static func close(_ one: Rect?, _ other: Rect, within tolerance: Double) -> Bool {
        guard let one else { return false }
        return abs(one.minX - other.minX) <= tolerance && abs(one.minY - other.minY) <= tolerance
            && abs(one.maxX - other.maxX) <= tolerance && abs(one.maxY - other.maxY) <= tolerance
    }

    private static func fills(_ frame: Rect, _ area: Rect) -> Bool {
        abs(frame.minX - area.minX) <= 6 && abs(frame.minY - area.minY) <= 6
            && abs(frame.maxX - area.maxX) <= 6 && abs(frame.maxY - area.maxY) <= 6
    }
}
