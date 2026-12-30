import Foundation
import VersaillesCore

/// What a swap asks the windows to do, worked out from the windows on the screen.
public enum WindowSwapPlan: Hashable, Sendable {
    /// Two windows go to each other's place and size.
    case swaps([WindowMove])
    /// One window alone in a half goes to the other half.
    case flips(WindowMove)
    /// The named application has no visible window to swap.
    case missing(String)
    /// A window cannot be moved: the sentence names it and why.
    case cannotMove(AppRef, WindowMoveBlock)
    /// Fewer than two windows to swap.
    case notEnough
}

/// How far one window of a swap is from where it was told to go.
public enum WindowMoveProgress: Hashable, Sendable {
    /// It has the frame it was asked for, within three points.
    case arrived
    /// It kept its own size and rests on the place it was given.
    case keptOwnSize
    /// It is still on its way.
    case moving
}

/// The pure choice of which windows a swap takes and where each one goes.
public enum WindowSwapPlanner {
    public static func plan(
        _ swap: WindowSwap, windows: [SwappableWindow], recent: [RecentlyPlacedWindow] = []
    ) -> WindowSwapPlan {
        let ordered = windows
        if let first = swap.first, let second = swap.second {
            return named(first, swap.firstBundleID, second, swap.secondBundleID, among: ordered)
        }
        if let first = swap.first, swap.second == nil {
            guard let window = matching(first, id: swap.firstBundleID, among: ordered).first else { return .missing(first) }
            return unnamed(among: ordered, recent: recent, front: window)
        }
        return unnamed(among: ordered, recent: recent)
    }

    /// Where one window goes when it takes the other one's place. `to` is the other window's frame, and `place` is the
    /// place of the other window's screen where one that keeps its own size leans.
    public static func move(of window: SwappableWindow, to other: SwappableWindow) -> WindowMove {
        WindowMove(id: window.id, app: window.app, from: window.frame, to: other.frame,
                   place: place(covering: other.frame, in: other.area), area: other.area)
    }

    /// The place of `area` that `frame` fills most closely: a half, a quarter or an arbitrary frame.
    public static func place(covering frame: Rect, in area: Rect) -> WindowPlace {
        WindowPlace.allCases.min { lhs, rhs in
            score(lhs.frame(in: area), frame) < score(rhs.frame(in: area), frame)
        } ?? .left
    }

    /// The other half of the screen for a window alone in one.
    public static func opposite(of place: WindowPlace) -> WindowPlace {
        switch place {
        case .left: .right
        case .right: .left
        case .top: .bottom
        case .bottom: .top
        case .topLeft: .topRight
        case .topRight: .topLeft
        case .bottomLeft: .bottomRight
        case .bottomRight: .bottomLeft
        }
    }

    private static func score(_ lhs: Rect, _ rhs: Rect) -> Double {
        abs(lhs.minX - rhs.minX) + abs(lhs.maxX - rhs.maxX) + abs(lhs.minY - rhs.minY) + abs(lhs.maxY - rhs.maxY)
    }

    private static func matches(_ window: SwappableWindow, _ name: String) -> Bool {
        if let bundle = window.app.bundleID, bundle.caseInsensitiveCompare(name) == .orderedSame { return true }
        return TextNormalizer.normalize(window.app.name) == TextNormalizer.normalize(name)
    }

    private static func matches(_ window: SwappableWindow, id: String) -> Bool {
        window.app.bundleID?.caseInsensitiveCompare(id) == .orderedSame
    }

    /// Windows of `name`: those whose identifier `id` is first; with none, those of the same name (a shortcut or a
    /// launcher may give the running program another identifier).
    private static func matching(_ name: String, id: String?, among windows: [SwappableWindow]) -> [SwappableWindow] {
        if let id {
            let byID = windows.filter { matches($0, id: id) }
            if !byID.isEmpty { return byID }
        }
        return windows.filter { matches($0, name) }
    }

    private static func named(_ first: String, _ firstID: String?, _ second: String, _ secondID: String?,
                              among windows: [SwappableWindow]) -> WindowSwapPlan {
        let firstWindows = matching(first, id: firstID, among: windows)
        let secondWindows = matching(second, id: secondID, among: windows)
        guard let a = firstWindows.first else { return .missing(first) }
        guard let b = secondWindows.first(where: { $0.id != a.id }) else { return .missing(second) }
        return pair(a, b)
    }

    private static func unnamed(
        among windows: [SwappableWindow], recent: [RecentlyPlacedWindow], front: SwappableWindow? = nil
    ) -> WindowSwapPlan {
        // The two windows the app placed last. A window the person dragged is still the same one; if one of them
        // is gone and three or more windows are open, no other pair is guessed.
        if let last = lastPlacedPair(recent) {
            if let chosen = recentPairChoice(last, among: windows) {
                return pair(chosen.first, chosen.second)
            }
            if windows.count >= 3 { return .notEnough }
        }
        // Older fallback: the newest placed window and the first older one not over it.
        let placed = recentWindows(recent, among: windows)
        if let newest = placed.first, let other = placed.dropFirst().first(where: { !coversMuch(newest, $0) }) {
            return pair(newest, other)
        }

        // The two visible windows in front that split the screen; one covered by another in front does not enter.
        let visible = windows.enumerated().filter { isVisible($0.element, at: $0.offset, among: windows) }.map(\.element)
        for (index, first) in visible.enumerated() where index + 1 < visible.count {
            for second in visible[(index + 1)...] where divides(first, second) {
                return pair(first, second)
            }
        }

        if let front {
            // "Troque ele de lugar": with two windows side by side it swaps them; alone in a half, it goes to the other half.
            if let other = windows.first(where: { $0.id != front.id }), windows.count == 2 { return pair(front, other) }
            if windows.count == 1, front.block == nil {
                let current = place(covering: front.frame, in: front.area)
                let toPlace = opposite(of: current)
                let to = toPlace.frame(in: front.area)
                guard to != front.frame else { return .notEnough }
                return .flips(WindowMove(id: front.id, app: front.app, from: front.frame, to: to, place: toPlace, area: front.area))
            }
        }

        if windows.count == 1 {
            let only = windows[0]
            if let block = only.block { return .cannotMove(only.app, block) }
            let current = place(covering: only.frame, in: only.area)
            let toPlace = opposite(of: current)
            let to = toPlace.frame(in: only.area)
            guard to != only.frame else { return .notEnough }
            return .flips(WindowMove(id: only.id, app: only.app, from: only.frame, to: to, place: toPlace, area: only.area))
        }
        if windows.count == 2 { return pair(windows[0], windows[1]) }
        guard windows.count >= 2 else { return .notEnough }
        let first = front ?? windows[0]
        let others = windows.filter { $0.id != first.id }
        guard let opposite = oppositeWindow(of: first, among: others) else { return pair(first, others[0]) }
        return pair(first, opposite)
    }

    private static func recentWindows(_ recent: [RecentlyPlacedWindow], among windows: [SwappableWindow]) -> [SwappableWindow] {
        var result: [SwappableWindow] = []
        for placed in recent {
            guard let found = matching(placed, among: windows), !result.contains(where: { $0.id == found.id }) else { continue }
            result.append(found)
        }
        return result
    }

    /// Whether the app placed two distinct windows recently, so a short or misheard swap refers to that pair.
    public static func hasRecentPair(_ recent: [RecentlyPlacedWindow]) -> Bool {
        lastPlacedPair(recent) != nil
    }

    /// The two windows the app placed last, newest first, with or without a frame.
    private static func lastPlacedPair(_ recent: [RecentlyPlacedWindow]) -> (first: RecentlyPlacedWindow, second: RecentlyPlacedWindow)? {
        guard recent.count >= 2 else { return nil }
        var picked: [RecentlyPlacedWindow] = []
        for entry in recent {
            if let first = picked.first, sameWindow(first, entry) { continue }
            picked.append(entry)
            if picked.count == 2 { break }
        }
        guard picked.count == 2 else { return nil }
        if let a = picked[0].frame, let b = picked[1].frame {
            guard overlapsLittle(a, b) else { return nil }
        } else if let firstPlace = picked[0].place, let secondPlace = picked[1].place {
            let unit = Rect(x: 0, y: 0, width: 1000, height: 1000)
            guard overlapsLittle(firstPlace.frame(in: unit), secondPlace.frame(in: unit)) else { return nil }
        }
        return (picked[0], picked[1])
    }

    /// Whether two frames meet in at most 5% of the smaller one.
    private static func overlapsLittle(_ a: Rect, _ b: Rect) -> Bool {
        let overlap = a.intersection(b).map(areaOf) ?? 0
        let smaller = min(areaOf(a), areaOf(b))
        return smaller > 0 && overlap <= 0.05 * smaller
    }

    /// The on-screen windows of the last placed pair, matching by application so one dragged far is still found.
    public static func recentPairWindows(
        _ recent: [RecentlyPlacedWindow], among windows: [SwappableWindow]
    ) -> (first: SwappableWindow, second: SwappableWindow)? {
        guard let last = lastPlacedPair(recent),
              let chosen = recentPairChoice(last, among: windows),
              !chosen.replaced else { return nil }
        return (chosen.first, chosen.second)
    }

    /// The pair from the last placement among `windows`. When one of the two is in view and the other hidden by a
    /// window of the visible one's own program that splits the screen with it, that visible pair is the one.
    private static func recentPairChoice(
        _ last: (first: RecentlyPlacedWindow, second: RecentlyPlacedWindow), among windows: [SwappableWindow]
    ) -> (first: SwappableWindow, second: SwappableWindow, replaced: Bool)? {
        guard let first = matchingSameApp(last.first, among: windows),
              let second = matchingSameApp(last.second, among: windows),
              first.id != second.id else { return nil }
        let firstVisible = isVisible(first, among: windows)
        let secondVisible = isVisible(second, among: windows)
        if firstVisible != secondVisible {
            let visible = firstVisible ? first : second
            if let other = windows.first(where: { window in
                window.id != visible.id && sameApp(window.app, visible.app)
                    && isVisible(window, among: windows) && divides(visible, window)
            }) {
                return (visible, other, true)
            }
        }
        return (first, second, false)
    }

    private static func isVisible(_ window: SwappableWindow, among windows: [SwappableWindow]) -> Bool {
        guard let index = windows.firstIndex(where: { $0.id == window.id }) else { return false }
        return isVisible(window, at: index, among: windows)
    }

    private static func sameWindow(_ first: RecentlyPlacedWindow, _ second: RecentlyPlacedWindow) -> Bool {
        let sameApp: Bool
        if let a = first.app.bundleID, let b = second.app.bundleID {
            sameApp = a.caseInsensitiveCompare(b) == .orderedSame
        } else {
            sameApp = first.app.pid != 0 && first.app.pid == second.app.pid
                || TextNormalizer.normalize(first.app.name) == TextNormalizer.normalize(second.app.name)
        }
        guard sameApp else { return false }
        guard let a = first.frame, let b = second.frame else { return true }
        return abs(a.minX - b.minX) <= 16 && abs(a.minY - b.minY) <= 16
            && abs(a.maxX - b.maxX) <= 16 && abs(a.maxY - b.maxY) <= 16
    }

    private static func coversMuch(_ first: SwappableWindow, _ second: SwappableWindow) -> Bool {
        let overlap = first.frame.intersection(second.frame).map(areaOf) ?? 0
        let smaller = min(areaOf(first.frame), areaOf(second.frame))
        guard smaller > 0 else { return false }
        return overlap > 0.05 * smaller
    }

    /// Whether `other` covers most of `window`, so `window` is not in view.
    private static func hides(_ other: SwappableWindow, _ window: SwappableWindow) -> Bool {
        let overlap = other.frame.intersection(window.frame).map(areaOf) ?? 0
        let own = areaOf(window.frame)
        guard own > 0 else { return false }
        return overlap > 0.5 * own
    }

    /// Whether no window in front of `window` lies over it enough to hide it.
    private static func isVisible(_ window: SwappableWindow, at index: Int, among windows: [SwappableWindow]) -> Bool {
        for (otherIndex, other) in windows.enumerated() where other.id != window.id {
            guard hides(other, window) else { continue }
            if window.isFront && !other.isFront { continue }
            if other.isFront && !window.isFront { return false }
            if otherIndex < index { return false }
        }
        return true
    }

    private static func matching(_ placed: RecentlyPlacedWindow, among windows: [SwappableWindow]) -> SwappableWindow? {
        let own = windows.filter { sameApp($0.app, placed.app) }
        guard let frame = placed.frame else { return own.first }
        return own.min { score($0.frame, frame) < score($1.frame, frame) }.flatMap { score($0.frame, frame) <= 16 ? $0 : nil }
    }

    private static func matchingSameApp(_ placed: RecentlyPlacedWindow, among windows: [SwappableWindow]) -> SwappableWindow? {
        let own = windows.filter { sameApp($0.app, placed.app) }
        guard !own.isEmpty else { return nil }
        // A single window of the program is the placed one even dragged far; with more than one, only the one
        // near the recorded place is taken, and none is guessed when there is no recorded place.
        if own.count == 1 { return own[0] }
        guard let recorded = placed.frame ?? placed.place.map({ $0.frame(in: own[0].area) }) else { return nil }
        return own.min { score($0.frame, recorded) < score($1.frame, recorded) }
            .flatMap { score($0.frame, recorded) <= 16 ? $0 : nil }
    }

    private static func sameApp(_ first: AppRef, _ second: AppRef) -> Bool {
        if let a = first.bundleID, let b = second.bundleID { return a.caseInsensitiveCompare(b) == .orderedSame }
        return first.pid == second.pid && first.pid > 0
            || TextNormalizer.normalize(first.name) == TextNormalizer.normalize(second.name)
    }

    /// Whether two windows share a screen and fill it together without lying over one another: the halves of a screen
    /// or two quarters beside each other.
    public static func divides(_ first: SwappableWindow, _ second: SwappableWindow) -> Bool {
        let area = first.area
        let shared = first.area.intersection(second.area).map(areaOf) ?? 0
        guard shared >= 0.8 * min(areaOf(first.area), areaOf(second.area)) else { return false }
        let overlap = first.frame.intersection(second.frame).map(areaOf) ?? 0
        let smaller = min(areaOf(first.frame), areaOf(second.frame))
        guard smaller > 0, overlap <= 0.05 * smaller else { return false }
        let minX = min(first.frame.minX, second.frame.minX), maxX = max(first.frame.maxX, second.frame.maxX)
        let minY = min(first.frame.minY, second.frame.minY), maxY = max(first.frame.maxY, second.frame.maxY)
        let box = Rect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).intersection(area) ?? Rect(x: 0, y: 0, width: 0, height: 0)
        let covered = (areaOf(first.frame) + areaOf(second.frame)) / max(areaOf(area), 1)
        return box.size.width >= area.size.width * 0.9 && box.size.height >= area.size.height * 0.45 && covered >= 0.85
    }

    private static func oppositeWindow(of front: SwappableWindow, among others: [SwappableWindow]) -> SwappableWindow? {
        let center = front.area.center, isLeft = front.frame.center.x < center.x, isTop = front.frame.center.y < center.y
        let onOtherSide = others.filter { window in
            let c = window.frame.center
            let otherLeft = c.x < center.x, otherTop = c.y < center.y
            return otherLeft != isLeft || otherTop != isTop
        }
        let pool = onOtherSide.isEmpty ? others : onOtherSide
        return pool.min { lhs, rhs in
            let leftOverlap = lhs.frame.intersection(front.frame).map(areaOf) ?? 0
            let rightOverlap = rhs.frame.intersection(front.frame).map(areaOf) ?? 0
            if leftOverlap != rightOverlap { return leftOverlap < rightOverlap }
            let leftDistance = abs(lhs.frame.center.x - front.frame.center.x) + abs(lhs.frame.center.y - front.frame.center.y)
            let rightDistance = abs(rhs.frame.center.x - front.frame.center.x) + abs(rhs.frame.center.y - front.frame.center.y)
            return leftDistance > rightDistance
        }
    }

    private static func pair(_ first: SwappableWindow, _ second: SwappableWindow) -> WindowSwapPlan {
        if let block = first.block { return .cannotMove(first.app, block) }
        if let block = second.block { return .cannotMove(second.app, block) }
        guard first.id != second.id, first.frame != second.frame else { return .notEnough }
        return .swaps([move(of: first, to: second), move(of: second, to: first)])
    }

    /// Where a window is in the swap: arrived, resting at its place with its own size, or still on its way.
    public static func progress(of now: Rect, toward target: Rect, at place: WindowPlace, in area: Rect) -> WindowMoveProgress {
        if !refusesSize(of: now, toward: target), edgesClose(now, target) { return .arrived }
        guard refusesSize(of: now, toward: target) else { return .moving }
        let fallback = place.frame(in: area, keeping: now.size)
        return edgesClose(now, fallback) ? .keptOwnSize : .moving
    }

    /// Whether `now` differs from the size asked for by more than what counts as arrived, in either dimension.
    public static func refusesSize(of now: Rect, toward target: Rect) -> Bool {
        abs(now.size.width - target.size.width) > tolerance || abs(now.size.height - target.size.height) > tolerance
    }

    private static func edgesClose(_ one: Rect, _ other: Rect) -> Bool {
        abs(one.minX - other.minX) <= tolerance && abs(one.minY - other.minY) <= tolerance
            && abs(one.maxX - other.maxX) <= tolerance && abs(one.maxY - other.maxY) <= tolerance
    }

    private static let tolerance = 3.0

    private static func areaOf(_ rect: Rect) -> Double { max(0, rect.size.width) * max(0, rect.size.height) }
}
