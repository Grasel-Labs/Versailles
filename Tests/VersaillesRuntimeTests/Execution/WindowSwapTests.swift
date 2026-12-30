import Foundation
import Testing
@testable import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport

/// Which two windows a swap takes, and where each one goes. Pure: no screen, no clock.
@Suite("Swapping two windows")
struct WindowSwapTests {
    private static let area = Rect(x: 0, y: 25, width: 1440, height: 875)
    private static let leftHalf = Rect(x: 0, y: 25, width: 720, height: 875)
    private static let rightHalf = Rect(x: 720, y: 25, width: 720, height: 875)
    private static let lumora = AppRef(bundleID: "com.example.lumora", name: "Lumora", pid: 7)
    private static let cartas = AppRef(bundleID: "com.example.letters", name: "Cartas", pid: 9)
    private static let terminal = AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 11)

    private static func window(_ id: UInt64, _ app: AppRef, _ frame: Rect, area: Rect = area, front: Bool = false,
                               block: WindowMoveBlock? = nil) -> SwappableWindow {
        SwappableWindow(id: id, app: app, frame: frame, area: area, isFront: front, block: block)
    }

    @Test("Two named windows go to each other's place and size")
    func namedPair() {
        let a = Self.window(1, Self.lumora, Self.leftHalf, front: true), b = Self.window(2, Self.cartas, Self.rightHalf)
        let plan = WindowSwapPlanner.plan(WindowSwap(first: "Lumora", second: "Cartas"), windows: [a, b])
        guard case let .swaps(moves) = plan else { Issue.record("not a swap: \(plan)"); return }
        #expect(moves.count == 2)
        #expect(moves[0].id == a.id && moves[0].to == b.frame && moves[0].place == .right && moves[0].area == Self.area)
        #expect(moves[1].id == b.id && moves[1].to == a.frame && moves[1].place == .left && moves[1].area == Self.area)
    }

    @Test("A named application with no visible window is told, and nothing is moved")
    func namedMissing() {
        let a = Self.window(1, Self.lumora, Self.leftHalf)
        #expect(WindowSwapPlanner.plan(WindowSwap(first: "Lumora", second: "Cartas"), windows: [a]) == .missing("Cartas"))
        #expect(WindowSwapPlanner.plan(WindowSwap(first: "Terminal", second: "Lumora"), windows: [a]) == .missing("Terminal"))
    }

    @Test("A window in full screen, maximized or one that cannot move is named before anything moves")
    func blocked() {
        let a = Self.window(1, Self.lumora, Self.leftHalf, front: true)
        let b = Self.window(2, Self.cartas, Self.rightHalf, block: .fullScreen)
        #expect(WindowSwapPlanner.plan(WindowSwap(first: "Lumora", second: "Cartas"), windows: [a, b]) == .cannotMove(Self.cartas, .fullScreen))
        let c = Self.window(3, Self.terminal, Self.rightHalf, block: .maximized)
        #expect(WindowSwapPlanner.plan(WindowSwap(first: "Lumora", second: "Terminal"), windows: [a, c]) == .cannotMove(Self.terminal, .maximized))
    }

    @Test("Without names, the last two windows placed are taken when they are still visible")
    func recentPair() {
        let a = Self.window(1, Self.lumora, Self.leftHalf, front: true), b = Self.window(2, Self.cartas, Self.rightHalf)
        let c = Self.window(3, Self.terminal, Rect(x: 40, y: 300, width: 400, height: 400))
        let recent = [RecentlyPlacedWindow(app: Self.cartas, frame: Self.rightHalf), RecentlyPlacedWindow(app: Self.terminal, frame: c.frame)]
        let plan = WindowSwapPlanner.plan(WindowSwap(), windows: [a, b, c], recent: recent)
        guard case let .swaps(moves) = plan else { Issue.record("not a swap: \(plan)"); return }
        #expect(Set(moves.map(\.id)) == [b.id, c.id])
    }

    @Test("A third window opened after the placed pair stays out of the pair")
    func thirdOpenedWindowDoesNotJoinThePair() {
        let lumora = Self.window(1, Self.lumora, Self.rightHalf)
        let cartas = Self.window(2, Self.cartas, Self.leftHalf)
        let terminal = Self.window(3, Self.terminal, Self.rightHalf, front: true)
        let recent = [RecentlyPlacedWindow(app: Self.cartas, frame: Self.leftHalf),
                      RecentlyPlacedWindow(app: Self.lumora, frame: Self.rightHalf)]
        #expect(WindowSwapPlanner.hasRecentPair(recent))
        let plan = WindowSwapPlanner.plan(WindowSwap(), windows: [terminal, lumora, cartas], recent: recent)
        guard case let .swaps(moves) = plan else { Issue.record("not a swap: \(plan)"); return }
        #expect(Set(moves.map(\.id)) == [lumora.id, cartas.id])
    }

    @Test("A placed window dragged far still belongs to the recent pair")
    func draggedPairWindowStillFound() {
        let dragged = Self.window(1, Self.lumora, Rect(x: 300, y: 200, width: 400, height: 300))
        let cartas = Self.window(2, Self.cartas, Self.leftHalf)
        let terminal = Self.window(3, Self.terminal, Self.rightHalf, front: true)
        let recent = [RecentlyPlacedWindow(app: Self.cartas, frame: Self.leftHalf),
                      RecentlyPlacedWindow(app: Self.lumora, frame: Self.rightHalf)]
        let plan = WindowSwapPlanner.plan(WindowSwap(), windows: [terminal, dragged, cartas], recent: recent)
        guard case let .swaps(moves) = plan else { Issue.record("not a swap: \(plan)"); return }
        #expect(Set(moves.map(\.id)) == [dragged.id, cartas.id])
    }

    @Test("With three windows and one of the placed pair gone, no other pair is swapped")
    func missingPairWindowWithThreeOpen() {
        let cartas = Self.window(2, Self.cartas, Self.leftHalf)
        let terminal = Self.window(3, Self.terminal, Self.rightHalf, front: true)
        let notes = Self.window(4, AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 13), Rect(x: 300, y: 200, width: 400, height: 300))
        let recent = [RecentlyPlacedWindow(app: Self.cartas, frame: Self.leftHalf),
                      RecentlyPlacedWindow(app: Self.lumora, frame: Self.rightHalf)]
        let plan = WindowSwapPlanner.plan(WindowSwap(), windows: [terminal, cartas, notes], recent: recent)
        #expect(plan == .notEnough, "\(plan)")
    }

    @Test("With only two windows on screen, they are still the pair when one recent one is gone")
    func twoWindowsStillSwapWhenOneRecentIsGone() {
        let cartas = Self.window(2, Self.cartas, Self.leftHalf)
        let terminal = Self.window(3, Self.terminal, Self.rightHalf, front: true)
        let recent = [RecentlyPlacedWindow(app: Self.cartas, frame: Self.leftHalf),
                      RecentlyPlacedWindow(app: Self.lumora, frame: Self.rightHalf)]
        let plan = WindowSwapPlanner.plan(WindowSwap(), windows: [terminal, cartas], recent: recent)
        guard case let .swaps(moves) = plan else { Issue.record("not a swap: \(plan)"); return }
        #expect(Set(moves.map(\.id)) == [terminal.id, cartas.id])
    }

    @Test("Without names and without recent ones, the two visible windows in front that split the screen")
    func splittingPair() {
        let floating = Self.window(1, Self.terminal, Rect(x: 400, y: 200, width: 400, height: 300), front: true)
        let a = Self.window(2, Self.lumora, Self.leftHalf), b = Self.window(3, Self.cartas, Self.rightHalf)
        let plan = WindowSwapPlanner.plan(WindowSwap(), windows: [floating, a, b])
        guard case let .swaps(moves) = plan else { Issue.record("not a swap: \(plan)"); return }
        #expect(Set(moves.map(\.id)) == [a.id, b.id])
    }

    @Test("The owner's sequence: the newest placed window walks past the one over it to the window on the other half", arguments: [
        (false, 2, 3), (true, 1, 3),
    ] as [(Bool, UInt64, UInt64)])
    func ownerSequence(_ reversed: Bool, _ first: UInt64, _ second: UInt64) {
        let notesApp = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 13)
        let browser = Self.window(3, AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 15), Self.rightHalf)
        let terminal = Self.window(1, Self.terminal, Self.leftHalf)
        let notes = Self.window(2, notesApp, Self.leftHalf, front: true)
        let recent = reversed
            ? [RecentlyPlacedWindow(app: Self.terminal, frame: Self.leftHalf), RecentlyPlacedWindow(app: notesApp, frame: Self.leftHalf), RecentlyPlacedWindow(app: browser.app, frame: Self.rightHalf)]
            : [RecentlyPlacedWindow(app: notesApp, frame: Self.leftHalf), RecentlyPlacedWindow(app: Self.terminal, frame: Self.leftHalf), RecentlyPlacedWindow(app: browser.app, frame: Self.rightHalf)]
        let windows = reversed ? [terminal, notes, browser] : [notes, terminal, browser]
        let plan = WindowSwapPlanner.plan(WindowSwap(), windows: windows, recent: recent)
        guard case let .swaps(moves) = plan else { Issue.record("not a swap: \(plan)"); return }
        #expect(Set(moves.map(\.id)) == [first, second])
        #expect(moves[0].to != moves[0].from && moves[1].to != moves[1].from)
    }

    @Test("A window covered by another in front does not join the pair that splits the screen", arguments: [false, true])
    func coveredWindowDoesNotSplit(_ reversed: Bool) {
        let notesApp = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 13)
        let browser = Self.window(3, AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 15), Self.rightHalf)
        let front = Self.window(reversed ? 1 : 2, reversed ? Self.terminal : notesApp, Self.leftHalf, front: true)
        let covered = Self.window(reversed ? 2 : 1, reversed ? notesApp : Self.terminal, Self.leftHalf)
        let plan = WindowSwapPlanner.plan(WindowSwap(), windows: [front, covered, browser])
        guard case let .swaps(moves) = plan else { Issue.record("not a swap: \(plan)"); return }
        #expect(Set(moves.map(\.id)) == [front.id, browser.id])
    }

    @Test("Two windows in the same frame do not report a swap that changes nothing")
    func noOpIsNotSuccess() {
        let a = Self.window(1, Self.lumora, Self.leftHalf), b = Self.window(2, Self.cartas, Self.leftHalf)
        guard case .notEnough = WindowSwapPlanner.plan(WindowSwap(), windows: [a, b]) else {
            Issue.record("reported a swap of equal windows")
            return
        }
    }

    @Test("Two windows of one application are swapped too")
    func sameApp() {
        let a = Self.window(1, Self.lumora, Self.leftHalf, front: true), b = Self.window(2, Self.lumora, Self.rightHalf)
        let plan = WindowSwapPlanner.plan(WindowSwap(), windows: [a, b])
        guard case let .swaps(moves) = plan else { Issue.record("not a swap: \(plan)"); return }
        #expect(moves.map(\.id) == [a.id, b.id])
    }

    @Test("With three or more windows and no pair splitting the screen, the front one and the one on the opposite side")
    func oppositeSide() {
        let a = Self.window(1, Self.lumora, Rect(x: 20, y: 60, width: 400, height: 500), front: true)
        let b = Self.window(2, Self.terminal, Rect(x: 150, y: 80, width: 500, height: 500))
        let c = Self.window(3, Self.cartas, Rect(x: 980, y: 100, width: 400, height: 500))
        let plan = WindowSwapPlanner.plan(WindowSwap(), windows: [a, b, c])
        guard case let .swaps(moves) = plan else { Issue.record("not a swap: \(plan)"); return }
        #expect(Set(moves.map(\.id)) == [a.id, c.id])
    }

    @Test("One window alone in a half goes to the other half")
    func flipOneWindow() {
        let a = Self.window(1, Self.lumora, Self.leftHalf, front: true)
        guard case let .flips(move) = WindowSwapPlanner.plan(WindowSwap(), windows: [a]) else { Issue.record("not a flip"); return }
        #expect(move.id == a.id && move.to == Self.rightHalf && move.place == .right)
        let corner = Rect(x: 0, y: 25, width: 720, height: 437)
        let b = Self.window(2, Self.cartas, corner)
        guard case let .flips(second) = WindowSwapPlanner.plan(WindowSwap(), windows: [b]) else { Issue.record("not a flip"); return }
        #expect(second.place == .topRight && second.to == Rect(x: 720, y: 25, width: 720, height: 437))
    }

    @Test("A window that refuses the size of the other leans on the right edge of that place")
    func keepingOwnSize() {
        let target = Rect(x: 800, y: 100, width: 500, height: 600)
        let place = WindowSwapPlanner.place(covering: target, in: Self.area)
        let own = Size(width: 600, height: 500)
        let kept = place.frame(in: Self.area, keeping: own)
        #expect(kept.size == own)
        #expect(kept.maxX == Self.area.maxX || kept.minX == Self.area.minX)
    }

    @Test("The place that a frame fills")
    func placeCovering() {
        #expect(WindowSwapPlanner.place(covering: Self.leftHalf, in: Self.area) == .left)
        #expect(WindowSwapPlanner.place(covering: Self.rightHalf, in: Self.area) == .right)
        #expect(WindowSwapPlanner.place(covering: Rect(x: 720, y: 25, width: 720, height: 438), in: Self.area) == .topRight)
        #expect(WindowSwapPlanner.place(covering: Rect(x: 0, y: 463, width: 720, height: 437), in: Self.area) == .bottomLeft)
    }

    @Test("Whether two windows split their screen")
    func divides() {
        let a = Self.window(1, Self.lumora, Self.leftHalf), b = Self.window(2, Self.cartas, Self.rightHalf)
        #expect(WindowSwapPlanner.divides(a, b))
        let overlapped = Self.window(3, Self.cartas, Rect(x: 100, y: 25, width: 720, height: 875))
        #expect(!WindowSwapPlanner.divides(a, overlapped))
        let top = Self.window(4, Self.terminal, Rect(x: 0, y: 25, width: 1440, height: 438))
        let bottom = Self.window(5, Self.lumora, Rect(x: 0, y: 463, width: 1440, height: 437))
        #expect(WindowSwapPlanner.divides(top, bottom))
    }

    @Test("A swap named after the catalog finds a window with another name by the same identifier")
    func namedByCatalogID() throws {
        let notes = Self.window(1, AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 13), Self.leftHalf)
        let safari = Self.window(2, AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 15), Self.rightHalf)
        let apps = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Notes", bundleID: "com.apple.Notes", path: "/Applications/Notes.app"),
            InstalledApp(displayName: "Safari", bundleID: "com.apple.Safari", path: "/Applications/Safari.app"),
        ])
        let finder = CitedApplicationFinder(applications: apps, openBundleIDs: { ["com.apple.Notes", "com.apple.Safari"] })
        let actions = try #require(WindowRequest.actions(for: "troca o Notes com o Safari", front: nil, applications: finder, on: .mac))
        guard case let .swapWindows(swap) = actions.first else { Issue.record("not a swap: \(actions)"); return }
        #expect(try actions.first?.line(on: .mac) == "swap-windows \"Notes\" \"Safari\"")
        let plan = WindowSwapPlanner.plan(swap, windows: [notes, safari])
        guard case let .swaps(moves) = plan else { Issue.record("not a swap: \(plan)"); return }
        #expect(Set(moves.map(\.id)) == [notes.id, safari.id])
    }

    @Test("When the resolved identifier does not match a window, the same name is taken; when both exist, the identifier wins")
    func identifierThenName() throws {
        let chrome = Self.window(3, AppRef(bundleID: "com.google.Chrome", name: "Chrome", pid: 23),
                                 Rect(x: 0, y: 25, width: 1440, height: 437))
        let proxy = Self.window(1, AppRef(bundleID: "com.example.proxy", name: "Discord", pid: 21), Self.leftHalf)
        let swap = WindowSwap(first: "Discord", second: "Chrome", firstBundleID: "com.example.discord", secondBundleID: "com.google.Chrome")
        guard case let .swaps(moves) = WindowSwapPlanner.plan(swap, windows: [proxy, chrome]) else {
            Issue.record("not a swap"); return
        }
        #expect(Set(moves.map(\.id)) == [proxy.id, chrome.id])

        let byID = Self.window(4, AppRef(bundleID: "com.example.discord", name: "Discord Proxy", pid: 24), Self.leftHalf)
        let byName = Self.window(5, AppRef(bundleID: "com.example.other", name: "Discord", pid: 25), Self.rightHalf)
        guard case let .swaps(chosen) = WindowSwapPlanner.plan(swap, windows: [byName, byID, chrome]) else {
            Issue.record("not a swap"); return
        }
        #expect(Set(chosen.map(\.id)) == [byID.id, chrome.id])
        _ = try #require(chosen.first { $0.id == chrome.id })
    }

    @Test("The planner is told the one swap-windows line only when the request swaps windows")
    func plannerHint() {
        let now = Date(timeIntervalSince1970: 0), calendar = Calendar(identifier: .gregorian)
        #expect(RequestHints.note(for: "troca eles de lugar", isInAField: false, on: .mac, now: now, calendar: calendar)?.contains("swap-windows") == true)
        #expect(RequestHints.note(for: "swap Terminal and Safari", isInAField: false, on: .mac, now: now, calendar: calendar)?.contains("swap-windows") == true)
        #expect(RequestHints.note(for: "abre a aba do meio", isInAField: false, on: .mac, now: now, calendar: calendar)?.contains("swap-windows") != true)
    }

    @Test("The canonical line of swap-windows reads back, with two names or without a name")
    func canonicalLine() throws {
        let bare = try #require(Action(line: "swap-windows"))
        #expect(try bare.line == "swap-windows")
        let named = try #require(Action(line: "swap-windows \"Terminal\" \"Safari\""))
        #expect(try named.line == "swap-windows \"Terminal\" \"Safari\"")
        #expect(Action(line: "swap-windows \"Terminal\"") == nil)
    }

    @Test("Two screens: each window goes to the other's screen and size")
    func twoScreens() {
        let second = Rect(x: 1440, y: 0, width: 1280, height: 800)
        let a = Self.window(1, Self.lumora, Self.leftHalf, front: true)
        let b = Self.window(2, Self.cartas, Rect(x: 1440, y: 0, width: 640, height: 800), area: second)
        guard case let .swaps(moves) = WindowSwapPlanner.plan(WindowSwap(first: "Lumora", second: "Cartas"), windows: [a, b]) else {
            Issue.record("not a swap"); return
        }
        #expect(moves[0].to == b.frame && moves[0].area == second && moves[0].place == .left)
        #expect(moves[1].to == a.frame && moves[1].area == Self.area && moves[1].place == .left)
    }

    @Test("Whether two distinct windows were placed recently")
    func recentPairDetection() {
        let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 13)
        #expect(!WindowSwapPlanner.hasRecentPair([]))
        #expect(!WindowSwapPlanner.hasRecentPair([RecentlyPlacedWindow(app: Self.lumora, frame: Self.leftHalf)]))
        #expect(!WindowSwapPlanner.hasRecentPair([
            RecentlyPlacedWindow(app: Self.lumora, frame: Self.leftHalf),
            RecentlyPlacedWindow(app: Self.cartas, frame: Self.leftHalf),
        ]))
        #expect(WindowSwapPlanner.hasRecentPair([
            RecentlyPlacedWindow(app: Self.lumora, frame: Self.leftHalf),
            RecentlyPlacedWindow(app: Self.cartas, frame: Self.rightHalf),
        ]))
        #expect(!WindowSwapPlanner.hasRecentPair([
            RecentlyPlacedWindow(app: Self.lumora, frame: Self.leftHalf),
            RecentlyPlacedWindow(app: Self.cartas, frame: Self.leftHalf),
            RecentlyPlacedWindow(app: notes, frame: Self.rightHalf),
        ]))
        #expect(WindowSwapPlanner.hasRecentPair([
            RecentlyPlacedWindow(app: Self.lumora, frame: nil),
            RecentlyPlacedWindow(app: Self.cartas, frame: nil),
        ]))
        #expect(!WindowSwapPlanner.hasRecentPair([
            RecentlyPlacedWindow(app: Self.lumora, frame: nil),
            RecentlyPlacedWindow(app: Self.lumora, frame: nil),
        ]))
        #expect(WindowSwapPlanner.hasRecentPair([
            RecentlyPlacedWindow(app: notes, frame: nil),
            RecentlyPlacedWindow(app: Self.lumora, frame: Self.leftHalf),
        ]))
        #expect(!WindowSwapPlanner.hasRecentPair([
            RecentlyPlacedWindow(app: Self.lumora, frame: nil, place: .left),
            RecentlyPlacedWindow(app: Self.cartas, frame: nil, place: .left),
        ]))
        #expect(WindowSwapPlanner.hasRecentPair([
            RecentlyPlacedWindow(app: Self.lumora, frame: nil, place: .left),
            RecentlyPlacedWindow(app: Self.cartas, frame: nil, place: .right),
        ]))
    }

    @Test("After placing two windows, only real or closely heard place words close a recent swap", arguments: [
        ("Troca eles de Pos.", true), ("Troca eles de Possalo.", true), ("Troca eles de possanalo.", true),
        ("Troca eles de posição.", true), ("Troca eles de lugar.", true), ("Troca eles de lado.", true),
        ("Troca eles de login.", false), ("Troca eles de preços.", false), ("Troca eles de lotes.", false),
        ("Troca eles de pesquisa.", false), ("Troca eles de produção.", false),
        ("Troca eles de posto.", false), ("Troca eles de posse.", false), ("Troca eles de pose.", false),
        ("Troca eles de postos.", false), ("Troca eles de poses.", false), ("Troca eles de positivo.", false),
        ("Troca eles de poste.", false), ("Troca eles de posts.", false),
    ] as [(String, Bool)])
    func nearSwapPlaceWords(_ request: String, _ swaps: Bool) {
        let apps = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Lumora", bundleID: "com.example.lumora", path: "/Applications/Lumora.app"),
            InstalledApp(displayName: "Cartas", bundleID: "com.example.letters", path: "/Applications/Cartas.app"),
        ])
        let finder = CitedApplicationFinder(applications: apps, openBundleIDs: { ["com.example.lumora", "com.example.letters"] })
        let actions = WindowRequest.actions(for: request, front: Self.lumora, applications: finder, on: .mac, hasRecentPair: true)
        if swaps {
            #expect(actions?.compactMap { try? $0.line(on: .mac) } == ["swap-windows"], "\(request)")
        } else {
            #expect(actions == nil, "\(request)")
        }
    }

    @Test("Placed windows with no frame are compared by their asked places", arguments: [
        (WindowPlace.left, WindowPlace.topLeft, false), (WindowPlace.left, WindowPlace.bottomLeft, false),
        (WindowPlace.top, WindowPlace.topRight, false), (WindowPlace.left, WindowPlace.right, true),
        (WindowPlace.top, WindowPlace.bottom, true), (WindowPlace.topLeft, WindowPlace.topRight, true),
        (WindowPlace.topLeft, WindowPlace.bottomRight, true),
    ] as [(WindowPlace, WindowPlace, Bool)])
    func placedPairWithoutFrameUsesPlaces(_ first: WindowPlace, _ second: WindowPlace, _ pair: Bool) {
        let recent = [RecentlyPlacedWindow(app: Self.lumora, frame: nil, place: first),
                      RecentlyPlacedWindow(app: Self.cartas, frame: nil, place: second)]
        #expect(WindowSwapPlanner.hasRecentPair(recent) == pair)
    }

    @Test("Two open windows of the placed app with none near the recorded place are not guessed")
    func twoAppWindowsNoneNearRecordedPlace() {
        let chrome = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 15)
        let chromeA = Self.window(1, chrome, Rect(x: 300, y: 200, width: 400, height: 300))
        let chromeB = Self.window(2, chrome, Rect(x: 800, y: 500, width: 400, height: 300))
        let safari = Self.window(3, AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 17), Self.rightHalf)
        let recent = [RecentlyPlacedWindow(app: safari.app, frame: Self.rightHalf),
                      RecentlyPlacedWindow(app: chrome, frame: Self.leftHalf)]
        #expect(WindowSwapPlanner.recentPairWindows(recent, among: [chromeA, chromeB, safari]) == nil)
        let plan = WindowSwapPlanner.plan(WindowSwap(), windows: [chromeA, chromeB, safari], recent: recent)
        #expect(plan == .notEnough)
    }

    @Test("With several windows of the placed app, the one near the recorded place is taken")
    func severalAppWindowsOneNearRecordedPlace() {
        let chrome = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 15)
        let near = Self.window(1, chrome, Self.leftHalf)
        let far = Self.window(2, chrome, Rect(x: 800, y: 500, width: 400, height: 300))
        let safari = Self.window(3, AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 17), Self.rightHalf)
        let recent = [RecentlyPlacedWindow(app: safari.app, frame: Self.rightHalf),
                      RecentlyPlacedWindow(app: chrome, frame: Self.leftHalf)]
        let pair = WindowSwapPlanner.recentPairWindows(recent, among: [far, near, safari])
        #expect(pair?.first.id == safari.id && pair?.second.id == near.id)
        let placedOnly = [RecentlyPlacedWindow(app: safari.app, frame: nil, place: .right),
                          RecentlyPlacedWindow(app: chrome, frame: nil, place: .left)]
        let byPlace = WindowSwapPlanner.recentPairWindows(placedOnly, among: [far, near, safari])
        #expect(byPlace?.first.id == safari.id && byPlace?.second.id == near.id)
    }

    @Test("With no recorded place, two windows of the app are not guessed; a single one is taken even dragged far")
    func severalAppWindowsWithoutRecordedPlace() {
        let chrome = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 15)
        let dragged = Self.window(1, chrome, Rect(x: 300, y: 200, width: 400, height: 300))
        let second = Self.window(2, chrome, Rect(x: 800, y: 500, width: 400, height: 300))
        let safari = Self.window(3, AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 17), Self.rightHalf)
        let noPlace = [RecentlyPlacedWindow(app: safari.app, frame: nil),
                       RecentlyPlacedWindow(app: chrome, frame: nil)]
        #expect(WindowSwapPlanner.recentPairWindows(noPlace, among: [dragged, second, safari]) == nil)
        let pair = WindowSwapPlanner.recentPairWindows(noPlace, among: [dragged, safari])
        #expect(pair?.first.id == safari.id && pair?.second.id == dragged.id)
    }

    @Test("A hidden placed window yields to two visible windows of the same program that split the screen")
    func hiddenPairYieldsToVisibleSameAppPair() {
        let otherApp = AppRef(bundleID: "com.example.other", name: "Outro", pid: 21)
        let browser = AppRef(bundleID: "com.google.Chrome", name: "Navegador", pid: 23)
        let otherLeft = Self.window(1, otherApp, Self.leftHalf)
        let browserLeft = Self.window(2, browser, Self.leftHalf, front: true)
        let browserRight = Self.window(3, browser, Self.rightHalf)
        let recent = [RecentlyPlacedWindow(app: browser, frame: Self.rightHalf),
                      RecentlyPlacedWindow(app: otherApp, frame: Self.leftHalf)]
        let windows = [browserLeft, browserRight, otherLeft]
        let plan = WindowSwapPlanner.plan(WindowSwap(), windows: windows, recent: recent)
        guard case let .swaps(moves) = plan else { Issue.record("not a swap: \(plan)"); return }
        #expect(Set(moves.map(\.id)) == [browserLeft.id, browserRight.id])
        #expect(WindowSwapPlanner.recentPairWindows(recent, among: windows) == nil)
    }

    @Test("When both placed windows are visible, another visible window of the same program does not replace the pair")
    func visiblePairKeepsPairWhenSameAppWindowAlsoVisible() {
        let otherApp = AppRef(bundleID: "com.example.other", name: "Outro", pid: 21)
        let browser = AppRef(bundleID: "com.google.Chrome", name: "Navegador", pid: 23)
        let browserLeft = Self.window(1, browser, Self.leftHalf)
        let browserRight = Self.window(3, browser, Self.rightHalf)
        let other = Self.window(2, otherApp, Rect(x: 600, y: 350, width: 240, height: 200))
        let recent = [RecentlyPlacedWindow(app: browser, frame: Self.rightHalf),
                      RecentlyPlacedWindow(app: otherApp, frame: nil)]
        let windows = [browserLeft, browserRight, other]
        let plan = WindowSwapPlanner.plan(WindowSwap(), windows: windows, recent: recent)
        guard case let .swaps(moves) = plan else { Issue.record("not a swap: \(plan)"); return }
        #expect(Set(moves.map(\.id)) == [browserRight.id, other.id])
        let pair = WindowSwapPlanner.recentPairWindows(recent, among: windows)
        #expect(pair?.first.id == browserRight.id && pair?.second.id == other.id)
    }

    @Test("After placing two windows, damaged or cut place words still swap them locally", arguments: [
        "Troca eles de Possalo.", "Troca eles de Possanalo.", "Troca eles de Pos",
        "Troca elas de Possalo.", "Troca os dois de Pos", "Troca as duas de Possanalo",
        "Troca as janelas de Possalo.", "Troca eles de luga", "Troca elas de lad",
        "Troca os dois", "Troca as duas", "Troca eles de Possalo, por favor.",
    ])
    func misheardSwapAfterRecentPair(_ request: String) {
        let apps = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Lumora", bundleID: "com.example.lumora", path: "/Applications/Lumora.app"),
            InstalledApp(displayName: "Cartas", bundleID: "com.example.letters", path: "/Applications/Cartas.app"),
        ])
        let finder = CitedApplicationFinder(applications: apps, openBundleIDs: { ["com.example.lumora", "com.example.letters"] })
        let recent = WindowRequest.actions(for: request, front: Self.lumora, applications: finder, on: .mac, hasRecentPair: true)
        #expect(recent?.compactMap { try? $0.line(on: .mac) } == ["swap-windows"], "\(request)")
        let cold = WindowRequest.actions(for: request, front: Self.lumora, applications: finder, on: .mac, hasRecentPair: false)
        #expect(cold == nil, "\(request)")
    }

    @Test("Unrelated objects and phrases stay out even right after placing two windows", arguments: [
        "Troca eles de canal", "troca eles de aba", "troca eles por outros",
        "troca o Safari de lugar com o Notas", "troca eles de pasta",
        "troca eles de tela", "troca eles de nome", "troca eles de po",
        "troca ele de possalo", "troca isso de possalo",
    ])
    func misheardSwapRejectsNearMisses(_ request: String) {
        let apps = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Safari", bundleID: "com.apple.Safari", path: "/Applications/Safari.app"),
            InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/Applications/Notes.app"),
        ])
        let finder = CitedApplicationFinder(applications: apps, openBundleIDs: { ["com.apple.Safari", "com.apple.Notes"] })
        #expect(WindowRequest.actions(for: request, front: nil, applications: finder, on: .mac, hasRecentPair: true) == nil, "\(request)")
    }

    @Test("A window on its way is arrived, kept at its place, or still moving", arguments: [
        ("height", 0, WindowMoveProgress.arrived),
        ("height", 1, .arrived), ("height", 2, .arrived),
        ("height", 3, .arrived), ("height", 4, .keptOwnSize), ("height", 5, .keptOwnSize), ("height", 9, .keptOwnSize),
        ("width", 0, .arrived),
        ("width", 1, .arrived), ("width", 2, .arrived),
        ("width", 3, .arrived), ("width", 4, .keptOwnSize), ("width", 5, .keptOwnSize), ("width", 9, .keptOwnSize),
        ("both", 0, .arrived),
        ("both", 1, .arrived), ("both", 2, .arrived),
        ("both", 3, .arrived), ("both", 4, .keptOwnSize), ("both", 5, .keptOwnSize), ("both", 9, .keptOwnSize),
    ] as [(String, Double, WindowMoveProgress)])
    func windowMoveProgress(_ axis: String, _ less: Double, _ expected: WindowMoveProgress) {
        let area = Rect(x: 0, y: 25, width: 1440, height: 900)
        let place = WindowPlace.left
        let target = place.frame(in: area)
        let size: Size
        switch axis {
        case "height": size = Size(width: target.size.width, height: target.size.height - less)
        case "width": size = Size(width: target.size.width - less, height: target.size.height)
        default: size = Size(width: target.size.width - less, height: target.size.height - less)
        }
        let kept = place.frame(in: area, keeping: size)
        #expect(WindowSwapPlanner.progress(of: kept, toward: target, at: place, in: area) == expected)
        let elsewhere = Rect(x: kept.minX + 100, y: kept.minY + 100, width: size.width, height: size.height)
        #expect(WindowSwapPlanner.progress(of: elsewhere, toward: target, at: place, in: area) == .moving)
    }

    @Test("A window that did not move is still on its way")
    func unmovedWindowProgress() {
        #expect(WindowSwapPlanner.progress(of: Self.leftHalf, toward: Self.rightHalf, at: .right, in: Self.area) == .moving)
    }
}

/// A menu that answers the swap from the test and keeps what it was asked to move and to put back.
private actor SwapMenu: MenuCommandPressing {
    let windows: [SwappableWindow]
    let recent: [RecentlyPlacedWindow]
    let outcome: WindowMoveOutcome
    private(set) var moved: [WindowMove] = []
    private(set) var restored: [WindowRestore] = []

    init(_ windows: [SwappableWindow], recent: [RecentlyPlacedWindow] = [], outcome: WindowMoveOutcome) {
        (self.windows, self.recent, self.outcome) = (windows, recent, outcome)
    }

    func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async throws -> MenuCommandOutcome { .notPressed }
    func swappableWindows() async -> [SwappableWindow]? { windows }
    func recentlyPlacedWindows() async -> [RecentlyPlacedWindow] { recent }
    nonisolated func hasRecentPair() -> Bool { WindowSwapPlanner.hasRecentPair(recent) }
    func performWindowMoves(_ moves: [WindowMove]) async -> WindowMoveOutcome {
        moved.append(contentsOf: moves)
        return outcome
    }
    func restoreWindows(_ restores: [WindowRestore]) async -> Bool {
        restored.append(contentsOf: restores)
        return true
    }
    func hasWindow(of app: AppRef) async -> Bool? { true }
}

private final class CountingMenu: MenuCommandPressing, @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0
    private let windows: [SwappableWindow]
    private let recent: [RecentlyPlacedWindow]

    init(_ windows: [SwappableWindow] = [], recent: [RecentlyPlacedWindow] = []) {
        (self.windows, self.recent) = (windows, recent)
    }

    var readCount: Int { lock.lock(); defer { lock.unlock() }; return reads }
    private func read() { lock.lock(); reads += 1; lock.unlock() }
    func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async throws -> MenuCommandOutcome { .notPressed }
    func swappableWindows() async -> [SwappableWindow]? { read(); return windows }
    func recentlyPlacedWindows() async -> [RecentlyPlacedWindow] { read(); return recent }
    func hasRecentPair() -> Bool { read(); return WindowSwapPlanner.hasRecentPair(recent) }
}

private final class ExpiringMenu: MenuCommandPressing, @unchecked Sendable {
    private let lock = NSLock()
    private var recent: [RecentlyPlacedWindow]

    init(_ recent: [RecentlyPlacedWindow]) { self.recent = recent }

    func setRecent(_ recent: [RecentlyPlacedWindow]) { lock.lock(); self.recent = recent; lock.unlock() }
    private var current: [RecentlyPlacedWindow] { lock.lock(); defer { lock.unlock() }; return recent }
    func recentlyPlacedWindows() async -> [RecentlyPlacedWindow] { current }
    func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async throws -> MenuCommandOutcome { .notPressed }
    func hasRecentPair() -> Bool { WindowSwapPlanner.hasRecentPair(current) }
    func swappableWindows() async -> [SwappableWindow]? { nil }
}

@Suite("The swap through the executor")
struct WindowSwapExecutorTests {
    private static let area = Rect(x: 0, y: 25, width: 1440, height: 875)
    private static let lumora = AppRef(bundleID: "com.example.lumora", name: "Lumora", pid: 7)
    private static let cartas = AppRef(bundleID: "com.example.letters", name: "Cartas", pid: 9)
    private static let terminal = AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 11)
    private static let left = Rect(x: 0, y: 25, width: 720, height: 875)
    private static let right = Rect(x: 720, y: 25, width: 720, height: 875)

    private func executor(_ menu: SwapMenu, resolver: (any FastPathApplicationResolving)? = nil) -> ActionExecutor {
        ActionExecutor(
            input: FakeInputDriver(), applications: FakeApplicationController(runningApplications: [Self.lumora, Self.cartas]),
            accessibility: FakeAccessibilityReader(snapshots: [], frontmost: Self.lumora),
            applicationResolver: resolver, clock: RecordingClock(), menuCommand: menu,
            style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) }, system: .mac)
    }

    @Test("One step swaps the pair, keeps where each was, and undo puts both back")
    func swapAndUndo() async throws {
        let a = SwappableWindow(id: 1, app: Self.lumora, frame: Self.left, area: Self.area, isFront: true)
        let b = SwappableWindow(id: 2, app: Self.cartas, frame: Self.right, area: Self.area)
        let undo = [WindowRestore(id: 1, app: Self.lumora, frame: Self.left, area: Self.area),
                    WindowRestore(id: 2, app: Self.cartas, frame: Self.right, area: Self.area)]
        let menu = SwapMenu([a, b], outcome: .done(undo: undo))
        let step = ActionStep(id: UUID(), action: .swapWindows(WindowSwap(first: "Lumora", second: "Cartas")), origin: .fastPath,
                              provenance: StepProvenance(referencedElementIDs: [], textFromScreen: false, snapshotGeneration: 1))
        let result = await executor(menu).executeStep(step, approvedTarget: nil, approvedDropTarget: nil, approvedApplication: Self.lumora)
        #expect(result.outcome == .success)
        #expect(result.windowInPlace)
        #expect(result.swapUndo == undo)
        #expect(await menu.moved.map(\.id) == [1, 2])
        #expect(await executor(menu).restoreWindows(undo))
        #expect(await menu.restored == undo)
    }

    @Test("The model's short names reach the window by the catalog identifier, not its visible name")
    func modelNamesResolved() async throws {
        let chromeApp = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 15)
        let notesApp = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 13)
        let a = SwappableWindow(id: 1, app: chromeApp, frame: Self.left, area: Self.area, isFront: true)
        let b = SwappableWindow(id: 2, app: notesApp, frame: Self.right, area: Self.area)
        let undo = [WindowRestore(id: 1, app: chromeApp, frame: Self.left, area: Self.area),
                    WindowRestore(id: 2, app: notesApp, frame: Self.right, area: Self.area)]
        let menu = SwapMenu([a, b], outcome: .done(undo: undo))
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Google Chrome", bundleID: "com.google.Chrome", path: "/Applications/Google Chrome.app"),
            InstalledApp(displayName: "Notes", bundleID: "com.apple.Notes", path: "/Applications/Notes.app"),
        ])
        let step = ActionStep(id: UUID(), action: .swapWindows(WindowSwap(first: "Chrome", second: "Notes")), origin: .fastPath,
                              provenance: StepProvenance(referencedElementIDs: [], textFromScreen: false, snapshotGeneration: 1))
        let result = await executor(menu, resolver: catalog).executeStep(step, approvedTarget: nil, approvedDropTarget: nil, approvedApplication: chromeApp)
        #expect(result.outcome == .success)
        #expect(Set(await menu.moved.map(\.id)) == [1, 2])
    }

    @Test("A named app with no visible window fails with the sentence that names it, and nothing moves")
    func missingApp() async throws {
        let a = SwappableWindow(id: 1, app: Self.lumora, frame: Self.left, area: Self.area, isFront: true)
        let menu = SwapMenu([a], outcome: .notEnoughWindows)
        let step = ActionStep(id: UUID(), action: .swapWindows(WindowSwap(first: "Lumora", second: "Cartas")), origin: .fastPath,
                              provenance: StepProvenance(referencedElementIDs: [], textFromScreen: false, snapshotGeneration: 1))
        let result = await executor(menu).executeStep(step, approvedTarget: nil, approvedDropTarget: nil, approvedApplication: Self.lumora)
        guard case let .failed(reason) = result.outcome else { Issue.record("not failed: \(result.outcome)"); return }
        #expect(ActionExecutor.windowSwapMissingApp(reason) == "Cartas")
        #expect(await menu.moved.isEmpty)
        #expect(SpokenMessages.windowSwapMissing("Cartas", preferredLanguages: ["pt-BR"]) == "O app Cartas não tem janela visível para trocar.")
        #expect(SpokenMessages.windowSwapMissing("Cartas", preferredLanguages: ["en-US"]) == "Cartas has no visible window to swap.")
    }

    @Test("A window that cannot move, or is refused, gives its sentence and keeps both as they were")
    func blockedAndRefused() {
        #expect(SpokenMessages.windowSwapBlocked("Notas", why: .fullScreen, preferredLanguages: ["pt-BR"]) == "Não deu pra trocar: a janela do Notas está em tela cheia.")
        #expect(SpokenMessages.windowSwapBlocked("Notas", why: .maximized, preferredLanguages: ["en-US"]) == "I couldn't swap: Notas's window is maximized.")
        #expect(SpokenMessages.windowSwapNotEnough(preferredLanguages: ["pt-BR"]) == "Não há duas janelas para trocar.")
        #expect(ActionExecutor.windowSwapBlocked(ActionExecutor.windowSwapBlockedReason(Self.cartas, .maximized))?.why == .maximized)
    }

    @Test("Routing a misheard swap after two placed windows skips the model on every system", arguments: [
        "Troca eles de Possalo.", "Troca eles de Possanalo.", "Troca eles de Pos", "Troca os dois",
    ])
    func routeMisheardSwapWithRecentPair(_ request: String) async throws {
        let apps = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Lumora", bundleID: "com.example.lumora", path: "/Applications/Lumora.app"),
            InstalledApp(displayName: "Cartas", bundleID: "com.example.letters", path: "/Applications/Cartas.app"),
        ])
        let pair = [RecentlyPlacedWindow(app: Self.lumora, frame: Self.left),
                    RecentlyPlacedWindow(app: Self.cartas, frame: Self.right)]
        let snapshot = AccessibilitySnapshot(app: Self.lumora, elements: [], capturedAt: Date(timeIntervalSince1970: 0))
        for system in HostSystem.allCases {
            let generator = FakeGeneratorProvider(events: [.textDelta("done\n")])
            var engine = TurnRouterEngine(
                fastPath: FastPathEngine(appResolver: apps, system: system), generator: generator,
                plannerPromptBuilder: PlannerPromptBuilder(configuration: PlannerPromptConfiguration(isWindows: system == .windows, isLinux: system == .linux))
            )
            engine.citedApplications = CitedApplicationFinder(applications: apps, openBundleIDs: { ["com.example.lumora", "com.example.letters"] })
            engine.menuCommand = SwapMenu([], recent: pair, outcome: .notEnoughWindows)
            var transcript = RoutingFixtures.transcript(request)
            transcript.origin = .shortcut
            let decision = try await engine.route(transcript: transcript, snapshot: snapshot, screenImage: nil,
                                                  context: RouterSessionContext(sessionOpen: true), speculated: nil)
            guard case let .steps(steps, _, route) = decision else {
                Issue.record("expected local swap on \(system) for \(request), got \(decision)")
                continue
            }
            #expect(route == .local)
            #expect(steps.map(\.action) == [.swapWindows(WindowSwap())])
            #expect(generator.recordedRequests().isEmpty)
        }
    }

    @Test("With no pair in the last placements, a misheard swap goes to the model", arguments: [
        [RecentlyPlacedWindow(app: Self.lumora, frame: Self.left)],
        [RecentlyPlacedWindow(app: Self.lumora, frame: Self.left), RecentlyPlacedWindow(app: Self.cartas, frame: Self.left)],
        [RecentlyPlacedWindow(app: Self.lumora, frame: Self.left), RecentlyPlacedWindow(app: Self.cartas, frame: Self.left),
         RecentlyPlacedWindow(app: Self.terminal, frame: Self.right)],
    ] as [[RecentlyPlacedWindow]])
    func routeMisheardSwapWithoutRecentPair(_ recent: [RecentlyPlacedWindow]) async throws {
        let apps = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Lumora", bundleID: "com.example.lumora", path: "/Applications/Lumora.app"),
            InstalledApp(displayName: "Cartas", bundleID: "com.example.letters", path: "/Applications/Cartas.app"),
        ])
        let snapshot = AccessibilitySnapshot(app: Self.lumora, elements: [], capturedAt: Date(timeIntervalSince1970: 0))
        let generator = FakeGeneratorProvider(events: [.textDelta("done\n")])
        var engine = TurnRouterEngine(
            fastPath: FastPathEngine(appResolver: apps, system: .mac), generator: generator,
            plannerPromptBuilder: PlannerPromptBuilder(configuration: PlannerPromptConfiguration())
        )
        engine.citedApplications = CitedApplicationFinder(applications: apps, openBundleIDs: { ["com.example.lumora", "com.example.letters"] })
        engine.menuCommand = SwapMenu([], recent: recent, outcome: .notEnoughWindows)
        var transcript = RoutingFixtures.transcript("Troca eles de Possalo.")
        transcript.origin = .shortcut
        let decision = try await engine.route(transcript: transcript, snapshot: snapshot, screenImage: nil,
                                              context: RouterSessionContext(sessionOpen: true), speculated: nil)
        if case let .steps(steps, _, route) = decision, route == .local, steps.contains(where: { if case .swapWindows = $0.action { true } else { false } }) {
            Issue.record("should not swap locally without a valid recent pair: \(recent)")
        }
        #expect(!generator.recordedRequests().isEmpty, "the request should reach the model")
    }

    @Test("With a recent pair, needsNoModel and speculation ask no model for a misheard swap")
    func misheardSwapNeedsNoModelAndSpeculation() async throws {
        let apps = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Lumora", bundleID: "com.example.lumora", path: "/Applications/Lumora.app"),
            InstalledApp(displayName: "Cartas", bundleID: "com.example.letters", path: "/Applications/Cartas.app"),
        ])
        let snapshot = AccessibilitySnapshot(app: Self.lumora, elements: [], capturedAt: Date(timeIntervalSince1970: 0))
        let pair = [RecentlyPlacedWindow(app: Self.lumora, frame: Self.left),
                    RecentlyPlacedWindow(app: Self.cartas, frame: Self.right)]
        let generator = FakeGeneratorProvider(events: [.textDelta("done\n")])
        var engine = TurnRouterEngine(
            fastPath: FastPathEngine(appResolver: apps, system: .mac), generator: generator,
            plannerPromptBuilder: PlannerPromptBuilder(configuration: PlannerPromptConfiguration()),
            plannerSpeculationEnabled: true
        )
        engine.citedApplications = CitedApplicationFinder(applications: apps, openBundleIDs: { ["com.example.lumora", "com.example.letters"] })
        engine.menuCommand = SwapMenu([], recent: pair, outcome: .notEnoughWindows)
        var transcript = RoutingFixtures.transcript("Troca eles de Possalo.")
        transcript.origin = .shortcut
        let context = RoutingContext(snapshot: snapshot, sessionOpen: true)
        #expect(engine.needsNoModel(transcript, on: snapshot, context: context))

        var partial = RoutingFixtures.transcript("Troca eles de Possalo.", final: false)
        partial.origin = .shortcut
        partial.endsSegment = true
        let prepared = await engine.speculate(transcript: partial, context: context)
        #expect(prepared?.route == .local)
        if case let .local(actions)? = prepared?.payload {
            #expect(actions == [.swapWindows(WindowSwap())])
        } else {
            Issue.record("expected a local swap prepared route, got \(String(describing: prepared))")
        }
        #expect(generator.recordedRequests().isEmpty)
    }

    @Test("With three windows and one placed pair window gone, a misheard swap goes to the model")
    func routeMisheardSwapWithMissingPairWindow() async throws {
        let apps = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Lumora", bundleID: "com.example.lumora", path: "/Applications/Lumora.app"),
            InstalledApp(displayName: "Cartas", bundleID: "com.example.letters", path: "/Applications/Cartas.app"),
        ])
        let snapshot = AccessibilitySnapshot(app: Self.lumora, elements: [], capturedAt: Date(timeIntervalSince1970: 0))
        let pair = [RecentlyPlacedWindow(app: Self.cartas, frame: Self.left),
                    RecentlyPlacedWindow(app: Self.lumora, frame: Self.right)]
        let cartas = SwappableWindow(id: 1, app: Self.cartas, frame: Self.left, area: Self.area)
        let terminal = SwappableWindow(id: 2, app: Self.terminal, frame: Self.right, area: Self.area, isFront: true)
        let notes = SwappableWindow(id: 3, app: AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 13),
                                    frame: Rect(x: 300, y: 200, width: 400, height: 300), area: Self.area)
        let generator = FakeGeneratorProvider(events: [.textDelta("done\n")])
        var engine = TurnRouterEngine(
            fastPath: FastPathEngine(appResolver: apps, system: .mac), generator: generator,
            plannerPromptBuilder: PlannerPromptBuilder(configuration: PlannerPromptConfiguration())
        )
        engine.citedApplications = CitedApplicationFinder(applications: apps, openBundleIDs: { ["com.example.lumora", "com.example.letters"] })
        engine.menuCommand = SwapMenu([terminal, cartas, notes], recent: pair, outcome: .notEnoughWindows)
        var transcript = RoutingFixtures.transcript("Troca eles de Possalo.")
        transcript.origin = .shortcut
        let decision = try await engine.route(transcript: transcript, snapshot: snapshot, screenImage: nil,
                                              context: RouterSessionContext(sessionOpen: true), speculated: nil)
        if case let .steps(steps, _, route) = decision, route == .local, steps.contains(where: { if case .swapWindows = $0.action { true } else { false } }) {
            Issue.record("should not swap locally when a recent pair window is gone")
        }
        #expect(!generator.recordedRequests().isEmpty, "the request should reach the model")
    }

    @Test("Speculation reads no window log for a phrase that is not a swap", arguments: [
        "Boa tarde.", "Abre o Safari.", "troca de aba", "troca eles de login.", "troca eles de preços.",
    ])
    func speculationDoesNotReadWindowsForNonSwap(_ request: String) async {
        let apps = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Lumora", bundleID: "com.example.lumora", path: "/Applications/Lumora.app"),
            InstalledApp(displayName: "Cartas", bundleID: "com.example.letters", path: "/Applications/Cartas.app"),
        ])
        let snapshot = AccessibilitySnapshot(app: Self.lumora, elements: [], capturedAt: Date(timeIntervalSince1970: 0))
        let pair = [RecentlyPlacedWindow(app: Self.lumora, frame: Self.left),
                    RecentlyPlacedWindow(app: Self.cartas, frame: Self.right)]
        let menu = CountingMenu([SwappableWindow(id: 1, app: Self.lumora, frame: Self.left, area: Self.area),
                                 SwappableWindow(id: 2, app: Self.cartas, frame: Self.right, area: Self.area)], recent: pair)
        let generator = FakeGeneratorProvider(events: [.textDelta("done\n")])
        var engine = TurnRouterEngine(
            fastPath: FastPathEngine(appResolver: apps, system: .mac), generator: generator,
            plannerPromptBuilder: PlannerPromptBuilder(configuration: PlannerPromptConfiguration()),
            plannerSpeculationEnabled: true
        )
        engine.citedApplications = CitedApplicationFinder(applications: apps, openBundleIDs: { ["com.example.lumora", "com.example.letters"] })
        engine.menuCommand = menu
        var partial = RoutingFixtures.transcript(request, final: false)
        partial.origin = .shortcut
        _ = await engine.speculate(transcript: partial, context: RoutingContext(snapshot: snapshot, sessionOpen: true))
        #expect(menu.readCount == 0, "\(request)")
    }

    @Test("Speculation asks the recent pair only when the phrase may be a swap")
    func speculationReadsPairOnlyForSwapPhrase() async {
        let apps = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Lumora", bundleID: "com.example.lumora", path: "/Applications/Lumora.app"),
            InstalledApp(displayName: "Cartas", bundleID: "com.example.letters", path: "/Applications/Cartas.app"),
        ])
        let snapshot = AccessibilitySnapshot(app: Self.lumora, elements: [], capturedAt: Date(timeIntervalSince1970: 0))
        let pair = [RecentlyPlacedWindow(app: Self.lumora, frame: Self.left),
                    RecentlyPlacedWindow(app: Self.cartas, frame: Self.right)]
        let menu = CountingMenu([SwappableWindow(id: 1, app: Self.lumora, frame: Self.left, area: Self.area),
                                 SwappableWindow(id: 2, app: Self.cartas, frame: Self.right, area: Self.area)], recent: pair)
        let generator = FakeGeneratorProvider(events: [.textDelta("done\n")])
        var engine = TurnRouterEngine(
            fastPath: FastPathEngine(appResolver: apps, system: .mac), generator: generator,
            plannerPromptBuilder: PlannerPromptBuilder(configuration: PlannerPromptConfiguration()),
            plannerSpeculationEnabled: true
        )
        engine.citedApplications = CitedApplicationFinder(applications: apps, openBundleIDs: { ["com.example.lumora", "com.example.letters"] })
        engine.menuCommand = menu
        var partial = RoutingFixtures.transcript("Troca eles de Possalo.", final: false)
        partial.origin = .shortcut
        partial.endsSegment = true
        let prepared = await engine.speculate(transcript: partial, context: RoutingContext(snapshot: snapshot, sessionOpen: true))
        #expect(menu.readCount > 0)
        #expect(prepared?.route == .local)
        #expect(generator.recordedRequests().isEmpty)
    }

    @Test("Two windows of the placed app none near the recorded place go to the model")
    func routeMisheardSwapWithTwoAppWindowsNoneNear() async throws {
        let apps = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Lumora", bundleID: "com.example.lumora", path: "/Applications/Lumora.app"),
            InstalledApp(displayName: "Cartas", bundleID: "com.example.letters", path: "/Applications/Cartas.app"),
        ])
        let snapshot = AccessibilitySnapshot(app: Self.lumora, elements: [], capturedAt: Date(timeIntervalSince1970: 0))
        let chrome = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 15)
        let pair = [RecentlyPlacedWindow(app: Self.cartas, frame: Self.right),
                    RecentlyPlacedWindow(app: chrome, frame: Self.left)]
        let chromeA = SwappableWindow(id: 1, app: chrome, frame: Rect(x: 300, y: 200, width: 400, height: 300), area: Self.area)
        let chromeB = SwappableWindow(id: 2, app: chrome, frame: Rect(x: 800, y: 500, width: 400, height: 300), area: Self.area)
        let cartas = SwappableWindow(id: 3, app: Self.cartas, frame: Self.right, area: Self.area)
        let generator = FakeGeneratorProvider(events: [.textDelta("done\n")])
        var engine = TurnRouterEngine(
            fastPath: FastPathEngine(appResolver: apps, system: .mac), generator: generator,
            plannerPromptBuilder: PlannerPromptBuilder(configuration: PlannerPromptConfiguration())
        )
        engine.citedApplications = CitedApplicationFinder(applications: apps, openBundleIDs: { ["com.example.lumora", "com.example.letters"] })
        engine.menuCommand = SwapMenu([chromeA, chromeB, cartas], recent: pair, outcome: .notEnoughWindows)
        var transcript = RoutingFixtures.transcript("Troca eles de Possalo.")
        transcript.origin = .shortcut
        let decision = try await engine.route(transcript: transcript, snapshot: snapshot, screenImage: nil,
                                              context: RouterSessionContext(sessionOpen: true), speculated: nil)
        if case let .steps(steps, _, route) = decision, route == .local, steps.contains(where: { if case .swapWindows = $0.action { true } else { false } }) {
            Issue.record("should not swap locally when two windows of the placed app are not near the recorded place")
        }
        #expect(!generator.recordedRequests().isEmpty, "the request should reach the model")
    }

    @Test("An expired recent pair stays false even after the router read it earlier")
    func expiredRecentPairDoesNotStayTrue() async throws {
        let apps = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Lumora", bundleID: "com.example.lumora", path: "/Applications/Lumora.app"),
            InstalledApp(displayName: "Cartas", bundleID: "com.example.letters", path: "/Applications/Cartas.app"),
        ])
        let snapshot = AccessibilitySnapshot(app: Self.lumora, elements: [], capturedAt: Date(timeIntervalSince1970: 0))
        let pair = [RecentlyPlacedWindow(app: Self.lumora, frame: Self.left),
                    RecentlyPlacedWindow(app: Self.cartas, frame: Self.right)]
        let menu = ExpiringMenu(pair)
        let generator = FakeGeneratorProvider(events: [.textDelta("done\n")])
        var engine = TurnRouterEngine(
            fastPath: FastPathEngine(appResolver: apps, system: .mac), generator: generator,
            plannerPromptBuilder: PlannerPromptBuilder(configuration: PlannerPromptConfiguration()),
            plannerSpeculationEnabled: true
        )
        engine.citedApplications = CitedApplicationFinder(applications: apps, openBundleIDs: { ["com.example.lumora", "com.example.letters"] })
        engine.menuCommand = menu
        var transcript = RoutingFixtures.transcript("Troca eles de Possalo.")
        transcript.origin = .shortcut
        let context = RoutingContext(snapshot: snapshot, sessionOpen: true)
        var partial = RoutingFixtures.transcript("Troca eles de Possalo.", final: false)
        partial.origin = .shortcut
        partial.endsSegment = true
        #expect(engine.needsNoModel(transcript, on: snapshot, context: context))
        _ = await engine.speculate(transcript: partial, context: context)
        menu.setRecent([])
        #expect(!engine.needsNoModel(transcript, on: snapshot, context: context))
    }
}

/// The aliases Linux builds from the shared table, without the Mac's bundle identifiers.
enum LinuxAliases {
    static let test: [String: String] = AppNameMatcher.defaultAliases.filter { !$0.value.hasPrefix("com.apple.") }
}
