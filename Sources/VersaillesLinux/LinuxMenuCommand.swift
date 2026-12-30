import Foundation
import Synchronization
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// The last windows put in place on Linux, shared by every command of the session as on the Mac and Windows.
final class LinuxPlacedWindowLog: Sendable {
    static let shared = LinuxPlacedWindowLog()
    private struct Entry: Sendable {
        var app: AppRef
        var frame: Rect?
        var place: WindowPlace?
        var at: DispatchTime
    }
    private let entries = Mutex<[Entry]>([])
    private let now: @Sendable () -> DispatchTime
    private static let maxAge: TimeInterval = 180
    private static let maxAgeNanoseconds = UInt64(maxAge * 1_000_000_000)

    init(now: @escaping @Sendable () -> DispatchTime = { DispatchTime.now() }) {
        self.now = now
    }

    func record(_ app: AppRef, frame: Rect? = nil, place: WindowPlace? = nil) {
        entries.withLock { list in
            let current = now()
            list = list.filter { Self.isRecent($0.at, now: current) }
            list.removeAll { $0.app.pid == app.pid }
            list.append(Entry(app: app, frame: frame, place: place, at: current))
            if list.count > 6 { list.removeFirst(list.count - 6) }
        }
    }

    func recent() -> [RecentlyPlacedWindow] {
        entries.withLock { list in
            let current = now()
            return list.filter { Self.isRecent($0.at, now: current) }
                .reversed().map { RecentlyPlacedWindow(app: $0.app, frame: $0.frame, place: $0.place) }
        }
    }

    private static func isRecent(_ at: DispatchTime, now: DispatchTime) -> Bool {
        let (age, underflow) = now.uptimeNanoseconds.subtractingReportingOverflow(at.uptimeNanoseconds)
        return underflow || age < maxAgeNanoseconds
    }

    func hasRecentPair() -> Bool { WindowSwapPlanner.hasRecentPair(recent()) }
}

/// What the Window menu does on the Mac for the window in front: the shell does it here, for any program. As keys, F11 is a
/// switch that could enter instead of leaving, Esc takes few programs out of full screen, and the ones that tile a window may be turned
/// off, or be an arrow typed in it while the shortcut is held.
final class LinuxWindowCommand: MenuCommandPressing {
    let shell: GnomeShell
    let placed: PlacedWindows
    /// Why the last placement failed, for the router to say it as it happened: a window that fitted and ran out of time is
    /// not one that refused.
    private let failure = Mutex<WindowPlacementFailure?>(nil)
    private let recentLog: LinuxPlacedWindowLog

    init(shell: GnomeShell = GnomeShell(), placed: PlacedWindows = .shared, recentLog: LinuxPlacedWindowLog = .shared) {
        (self.shell, self.placed, self.recentLog) = (shell, placed, recentLog)
    }

    private struct SwapMove: Encodable, Sendable { var id: UInt64, to: [Double], place: [Double] }
    private struct SwapCall: Encodable, Sendable { var moves: [SwapMove] }
    private enum SwapAnswer: Decodable, Equatable {
        case done, taken, refused, blocked(id: UInt64, why: String), other
        init(from decoder: Decoder) throws {
            let one = try decoder.singleValueContainer()
            guard let text = try? one.decode(String.self) else { self = .refused; return }
            switch text {
            case "done": self = .done
            case "taken": self = .taken
            case "refused": self = .refused
            default:
                let parts = text.split(separator: ":")
                self = parts.count == 3 && parts[0] == "blocked" ? (UInt64(parts[1]).map { .blocked(id: $0, why: String(parts[2])) } ?? .other) : .other
            }
        }
    }

    private static func fractions(of place: WindowPlace) -> [Double] {
        let unit = place.frame(in: Rect(x: 0, y: 0, width: 1000, height: 1000))
        return [unit.minX, unit.minY, unit.size.width, unit.size.height].map { $0 / 1000 }
    }

    private struct FullScreen: Encodable, Sendable { var id: UInt64, on: Bool, byKey: Bool }
    /// `part`: x, y, width and height, from 0 to 1, of what is free in the screen of the window. `byKey` leaves a browser's
    /// full screen with F11, as `FullScreen` does.
    private struct Place: Encodable, Sendable { var id: UInt64, part: [Double], byKey: Bool }
    /// What the shell answers: `true` from an older extension, or why the window did not go.
    private enum PlaceAnswer: Decodable, Equatable {
        case placed, saidRefused, saidTimedOut, saidTaken
        init(from decoder: Decoder) throws {
            let one = try decoder.singleValueContainer()
            if let went = try? one.decode(Bool.self) { self = went ? .placed : .saidRefused; return }
            self = switch try one.decode(String.self) {
            case "timeout": .saidTimedOut
            case "taken": .saidTaken
            default: .saidRefused
            }
        }

        var failure: WindowPlacementFailure? {
            switch self {
            case .placed: nil
            case .saidRefused: .refused
            case .saidTimedOut: .timedOut
            case .saidTaken: .taken
            }
        }
    }

    func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async throws -> MenuCommandOutcome {
        placed.forget()
        guard let on = Self.entersFullScreen(titles), let window = try await shell.state().front, window.pid == app.pid,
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
    ) async throws -> MenuCommandOutcome {
        failure.withLock { $0 = nil }
        guard let place = WindowPlace.allCases.first(where: { $0.itemTitles.first.map(titles.contains) == true }) else { return .notPressed }
        // The common account of the places, on a screen of 1000, gives the fractions the shell takes.
        let unit = place.frame(in: Rect(x: 0, y: 0, width: 1000, height: 1000))
        let part = [unit.minX, unit.minY, unit.size.width, unit.size.height].map { $0 / 1000 }
        do {
            guard let front = try await shell.state().front, front.pid == app.pid else {
                WindowsTrace.log("window: not put in place \(place.rawValue), another one is in front")
                return .notPressed
            }
            let answer = try await shell.call(
                "Place", Place(id: front.id, part: part, byKey: KnownApplications.isBrowser(app.bundleID)), as: PlaceAnswer.self)
            failure.withLock { $0 = answer.failure }
            guard answer == .placed else {
                WindowsTrace.log("window: did not go to place \(place.rawValue): \(answer)")
                return .notPressed
            }
            placed.wasPlaced(front.id, on: part)
            recentLog.record(app, frame: nil, place: place)
        } catch let reason as ScreenOutOfReach {
            throw reason
        } catch {
            WindowsTrace.log("window: not put in place \(place.rawValue): \(error)")
            return .notPressed
        }
        return .pressed
    }

    /// Whatever is asked of a window next, the one before is not taken back to its place.
    func mayPlaceWindow(of app: AppRef) async -> Bool {
        placed.forget()
        return true
    }

    func forgetWindows() async { placed.forget() }

    func watchWindow(of app: AppRef, goingTo place: WindowPlace) async { placed.keep(by: shell) }

    func lastPlacementFailure() async -> WindowPlacementFailure? { failure.withLock { $0 } }

    func swappableWindows() async -> [SwappableWindow]? {
        guard let state = try? await shell.state() else { return nil }
        let own = ProcessInfo.processInfo.processIdentifier
        let screens = state.screens.map(\.rect).filter { $0.size.width > 0 && $0.size.height > 0 }
        let area = screens.first ?? Rect(x: 0, y: 0, width: 0, height: 0)
        let frontID = state.front?.id
        return state.windows.compactMap { window in
            guard window.shown, window.isMain, window.pid != own, window.kind != 1, window.kind != 2 else { return nil }
            let app = window.appRef
            if app.bundleID?.lowercased().contains("versailles") == true { return nil }
            let screen = screens.first { $0.contains(window.frame.center) } ?? area
            var block: WindowMoveBlock?
            if window.fullscreen == true { block = .fullScreen } else if window.maximized == true { block = .maximized }
            return SwappableWindow(id: window.id, app: app, frame: window.frame, area: screen,
                                   isFront: window.id == frontID, block: block)
        }
    }

    func recentlyPlacedWindows() async -> [RecentlyPlacedWindow] { recentLog.recent() }

    func hasRecentPair() -> Bool { recentLog.hasRecentPair() }

    func performWindowMoves(_ moves: [WindowMove]) async -> WindowMoveOutcome {
        guard !moves.isEmpty else { return .notEnoughWindows }
        let call = SwapCall(moves: moves.map {
            SwapMove(id: $0.id, to: [$0.to.minX, $0.to.minY, $0.to.size.width, $0.to.size.height], place: Self.fractions(of: $0.place))
        })
        do {
            let answer = try await shell.call("Swap", call, as: SwapAnswer.self)
            switch answer {
            case .done:
                for move in moves { recentLog.record(move.app, frame: nil, place: move.place) }
                return .done(undo: moves.map { WindowRestore(id: $0.id, app: $0.app, frame: $0.from, area: $0.area) })
            case .taken: return .taken
            case .refused: return .refused(app: moves[0].app)
            case let .blocked(id, why):
                return .blocked(app: moves.first { $0.id == id }?.app ?? moves[0].app, why: WindowMoveBlock(rawValue: why) ?? .system)
            case .other: return .unavailable
            }
        } catch {
            WindowsTrace.log("window swap failed: \(error)")
            return .unavailable
        }
    }

    func restoreWindows(_ restores: [WindowRestore]) async -> Bool {
        let moves = restores.map {
            WindowMove(id: $0.id, app: $0.app, from: $0.frame, to: $0.frame,
                       place: WindowSwapPlanner.place(covering: $0.frame, in: $0.area), area: $0.area)
        }
        // Undo is asked on purpose and finishes even from a task already cancelled: the shell call must not inherit it.
        return await Task.detached { [self] in
            if case .done(_) = await performWindowMoves(moves) { return true }
            return false
        }.value
    }
}
