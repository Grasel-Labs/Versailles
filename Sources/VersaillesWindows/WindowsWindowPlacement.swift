import Foundation
import WinSDK
import VersaillesCore
import VersaillesRuntime

/// Minimize, maximize, hide and a place on the screen: asked of the window, never typed, and only by the name of the command (`WindowsCommand`). Ctrl+H
/// opens a browser's history, Ctrl+M is not minimize, and F11 is full screen, which is not the same as a maximized window: a key that is
/// asked for stays that key.
enum WindowsWindowPlacement {
    /// Hide is minimize every window of that app: Windows has no other way to put an app aside. False when one of them stays.
    static func minimize(_ windows: [HWND]) async -> Bool {
        let open = windows.filter { !IsIconic($0) }
        for window in open { _ = ShowWindowAsync(window, SW_MINIMIZE) }
        return await settles { open.allSatisfy { IsIconic($0) } }
    }

    /// A window of one size has no such button, and it would only move to a corner.
    static func maximize(_ window: HWND) async -> Bool {
        guard GetWindowLongPtrW(window, GWL_STYLE) & LONG_PTR(WS_MAXIMIZEBOX) != 0 else { return false }
        _ = ShowWindowAsync(window, SW_MAXIMIZE)
        return await settles { IsZoomed(window) }
    }

    /// In its place on the screen it is in, without the taskbar. A window of one size goes to the same edges as it is.
    static func place(_ window: HWND, at place: WindowPlace) async throws -> Bool {
        let isResizable = GetWindowLongPtrW(window, GWL_STYLE) & LONG_PTR(WS_THICKFRAME) != 0
        var frame = frames(of: window)
        if IsIconic(window) || IsZoomed(window) {
            _ = ShowWindowAsync(window, SW_RESTORE)
            guard let restored = await restoredFrame(of: window) else { return false }
            frame = restored
        }
        var monitor = MONITORINFO()
        monitor.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
        guard GetMonitorInfoW(MonitorFromWindow(window, DWORD(MONITOR_DEFAULTTONEAREST)), &monitor) else { return false }
        func isAt(_ target: RECT) -> Bool {
            let now = frames(of: window).whole
            return abs(now.left - target.left) <= 2 && abs(now.top - target.top) <= 2
        }
        let target = Self.target(place, in: monitor.rcWork, frame: frame.whole, seen: frame.seen, isResizable: isResizable)
        guard try move(window, to: target, resizing: isResizable), await settles({ isAt(target) }) else { return false }
        let now = frames(of: window)
        guard place.isPossible(for: Rect(now.seen).size, in: Rect(monitor.rcWork)) else { return false }
        guard isResizable else { return true }
        // One that does not get as narrow as that, or as low, stays larger, and leans on the edges it was asked for.
        let own = Self.target(place, in: monitor.rcWork, frame: now.whole, seen: now.seen, isResizable: false)
        guard now.whole.right - now.whole.left > target.right - target.left + 2 || now.whole.bottom - now.whole.top > target.bottom - target.top + 2 else { return true }
        guard try move(window, to: own, resizing: false) else { return false }
        return await settles { isAt(own) }
    }

    /// Every call comes after a wait, for the window to be restored or to get to its place: the screen is looked at here.
    private static func move(_ window: HWND, to target: RECT, resizing: Bool) throws -> Bool {
        try WindowsInputDriver.refuseIfOutOfReach()
        return SetWindowPos(window, nil, target.left, target.top, target.right - target.left, target.bottom - target.top,
                     UINT(SWP_NOZORDER | SWP_NOACTIVATE | SWP_ASYNCWINDOWPOS | (resizing ? 0 : SWP_NOSIZE)))
    }

    private static func restoredFrame(of window: HWND) async -> (whole: RECT, seen: RECT)? {
        var previous: (whole: RECT, seen: RECT)?
        for _ in 0..<50 {
            if !IsIconic(window), !IsZoomed(window) {
                let now = frames(of: window), w = now.whole, s = now.seen
                let steady = previous.map {
                    $0.whole.left == w.left && $0.whole.top == w.top && $0.whole.right == w.right && $0.whole.bottom == w.bottom
                        && $0.seen.left == s.left && $0.seen.top == s.top && $0.seen.right == s.right && $0.seen.bottom == s.bottom
                } ?? false
                if steady, w.left > -30_000, w.top > -30_000, w.right > w.left, w.bottom > w.top,
                   (0...32).contains(s.left - w.left), (0...32).contains(s.top - w.top),
                   (0...32).contains(w.right - s.right), (0...32).contains(w.bottom - s.bottom) {
                    return now
                }
                previous = now
            } else {
                previous = nil
            }
            guard (try? await Task.sleep(for: .milliseconds(20))) != nil else { return nil }
        }
        return nil
    }

    /// Where the frame goes for what is seen of it to be in its place: there is a border around it that nobody sees.
    static func target(_ place: WindowPlace, in area: RECT, frame: RECT, seen: RECT, isResizable: Bool) -> RECT {
        let free = Rect(area)
        let own = Size(width: Double(seen.right - seen.left), height: Double(seen.bottom - seen.top))
        let shown = isResizable ? place.frame(in: free) : place.frame(in: free, keeping: own)
        return RECT(left: LONG(shown.minX) - (seen.left - frame.left), top: LONG(shown.minY) - (seen.top - frame.top),
                    right: LONG(shown.maxX) + (frame.right - seen.right), bottom: LONG(shown.maxY) + (frame.bottom - seen.bottom))
    }

    private static func frames(of window: HWND) -> (whole: RECT, seen: RECT) {
        var whole = RECT(), seen = RECT()
        _ = GetWindowRect(window, &whole)
        let known = DwmGetWindowAttribute(window, DWORD(DWMWA_EXTENDED_FRAME_BOUNDS.rawValue), &seen, DWORD(MemoryLayout<RECT>.size)) >= 0
        return (whole, known && seen.right > seen.left ? seen : whole)
    }

    /// The frame the person sees of a window, without its invisible border.
    static func visibleFrame(of window: HWND) -> Rect { Rect(frames(of: window).seen) }

    /// The free area of the screen a window is on, the taskbar left out.
    static func workArea(of window: HWND) -> Rect? {
        var monitor = MONITORINFO()
        monitor.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
        guard GetMonitorInfoW(MonitorFromWindow(window, DWORD(MONITOR_DEFAULTTONEAREST)), &monitor) else { return nil }
        return Rect(monitor.rcWork)
    }

    /// Why a window cannot be taken by a swap: maximized, covering its whole screen, or gone.
    static func block(of window: HWND) -> WindowMoveBlock? {
        var monitor = MONITORINFO()
        monitor.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
        guard GetMonitorInfoW(MonitorFromWindow(window, DWORD(MONITOR_DEFAULTTONEAREST)), &monitor) else { return .system }
        if IsZoomed(window) { return .maximized }
        let seen = Rect(frames(of: window).seen), screen = Rect(monitor.rcMonitor)
        if abs(seen.minX - screen.minX) <= 6 && abs(seen.minY - screen.minY) <= 6
            && abs(seen.maxX - screen.maxX) <= 6 && abs(seen.maxY - screen.maxY) <= 6 { return .fullScreen }
        return nil
    }

    /// Moves the windows of a swap together, each to the frame the other had. One that refuses that size keeps its own
    /// and leans on the place of the other. Nothing moves when a window cannot.
    static func swap(_ moves: [WindowMove]) async -> WindowMoveOutcome {
        guard !moves.isEmpty else { return .notEnoughWindows }
        do { try WindowsInputDriver.refuseIfOutOfReach() } catch { return .blocked(app: moves[0].app, why: .system) }
        var entries: [(move: WindowMove, window: HWND, original: (whole: RECT, seen: RECT))] = []
        for move in moves {
            guard let window = HWND(bitPattern: Int(move.id)) else { return .blocked(app: move.app, why: .system) }
            let now = frames(of: window)
            guard now.whole.right > now.whole.left, now.whole.bottom > now.whole.top else { return .blocked(app: move.app, why: .system) }
            if let why = block(of: window) { return .blocked(app: move.app, why: why) }
            entries.append((move, window, now))
        }
        let originals = entries.map {
            WindowRestore(id: $0.move.id, app: $0.move.app, frame: Rect(x: Double($0.original.seen.left), y: Double($0.original.seen.top),
                                                               width: Double($0.original.seen.right - $0.original.seen.left),
                                                               height: Double($0.original.seen.bottom - $0.original.seen.top)),
                          area: $0.move.area)
        }
        // Both are told first, before any wait: they move together.
        for entry in entries {
            let now = frames(of: entry.window)
            _ = try? move(entry.window, to: whole(for: entry.move.to, seeing: now), resizing: true)
        }
        var done = Array(repeating: false, count: entries.count)
        var lastAsk = Array(repeating: Date(), count: entries.count), last = [Rect?](repeating: nil, count: entries.count)
        let began = Date(), deadline = began.addingTimeInterval(1.5)
        while Date() < deadline {
            do { try await Task.sleep(for: .milliseconds(20)) } catch {
                for entry in entries { _ = try? move(entry.window, to: entry.original.whole, resizing: true) }
                return .taken
            }
            if Task.isCancelled {
                for entry in entries { _ = try? move(entry.window, to: entry.original.whole, resizing: true) }
                return .taken
            }
            var allDone = true
            for index in entries.indices where !done[index] {
                let entry = entries[index], now = frames(of: entry.window)
                let seen = Rect(now.seen), rests = seen == last[index]
                last[index] = seen
                // One still where it was may only be late to answer: until then it has refused nothing.
                let hasMoved = seen != Rect(entry.original.seen)
                let progress = WindowSwapPlanner.progress(of: seen, toward: entry.move.to, at: entry.move.place, in: entry.move.area)
                if progress == .arrived || progress == .keptOwnSize && rests && (hasMoved || Date().timeIntervalSince(began) >= 0.3) {
                    done[index] = true
                    continue
                }
                allDone = false
                if Date().timeIntervalSince(lastAsk[index]) >= 0.1 {
                    lastAsk[index] = Date()
                    let own = Size(width: Double(now.seen.right - now.seen.left), height: Double(now.seen.bottom - now.seen.top))
                    let refusesSize = hasMoved && WindowSwapPlanner.refusesSize(of: seen, toward: entry.move.to)
                    let target = refusesSize
                        ? entry.move.place.frame(in: entry.move.area, keeping: own)
                        : entry.move.to
                    _ = try? move(entry.window, to: whole(for: target, seeing: now), resizing: !refusesSize)
                }
            }
            if allDone {
                for entry in entries {
                    PlacedWindowLogWindows.shared.record(entry.move.app, frame: visibleFrame(of: entry.window), place: entry.move.place)
                }
                return .done(undo: originals)
            }
        }
        for entry in entries { _ = try? move(entry.window, to: entry.original.whole, resizing: true) }
        _ = await settles(timeout: .milliseconds(300)) {
            entries.allSatisfy { Rect(frames(of: $0.window).seen) == Rect($0.original.seen) }
        }
        return .refused(app: entries[done.firstIndex(of: false) ?? 0].move.app)
    }

    /// The whole frame that shows `seen` inside the invisible border of `now`.
    private static func whole(for seen: Rect, seeing now: (whole: RECT, seen: RECT)) -> RECT {
        RECT(left: LONG(seen.minX) - (now.seen.left - now.whole.left), top: LONG(seen.minY) - (now.seen.top - now.whole.top),
             right: LONG(seen.maxX) + (now.whole.right - now.seen.right), bottom: LONG(seen.maxY) + (now.whole.bottom - now.seen.bottom))
    }

    /// The program gets to it when it can: up to `timeout`, one second by default.
    private static func settles(timeout: Duration = .seconds(1), _ isDone: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while true {
            if isDone() { return true }
            guard ContinuousClock.now < deadline else { return false }
            guard (try? await Task.sleep(for: .milliseconds(20))) != nil else { return false }
        }
    }
}

private extension Rect {
    init(_ area: RECT) { self.init(x: Double(area.left), y: Double(area.top), width: Double(area.right - area.left), height: Double(area.bottom - area.top)) }
}
