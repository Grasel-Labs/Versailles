import Foundation
import Glibc
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesLinux

@Suite("What a picture of Linux may show")
struct LinuxPrivacyTests {
    private func window(_ id: Int, pid: Int = 40, kind: Int = 0, app: String? = "org.example.Notes.desktop", at x: Double = 0, width: Double = 300) throws -> ShellWindow {
        let app = app.map { "\"\($0)\"" } ?? "null"
        return try JSONDecoder().decode(ShellWindow.self, from: Data("""
            {"id":\(id),"pid":\(pid),"title":"Notes","kind":\(kind),"app":\(app),"wmClass":\(app),"frame":[\(x),0,\(width),200],"focused":true,"x11":false,"shown":true}
            """.utf8))
    }

    private func node(_ role: Int, _ extents: Rect?, parent: Int? = 0) -> AccessibleNode {
        AccessibleNode(object: Accessible(program: ":1.5", path: "/a"), role: role, states: AccessibleStates(.showing), extents: extents, parent: parent)
    }

    // MARK: No password, or nobody could tell

    @Test("A window read to its end tells its passwords; one that was not tells nothing")
    func passwords() {
        let root = node(23, Rect(x: 0, y: 0, width: 300, height: 200), parent: nil), field = Rect(x: 10, y: 20, width: 100, height: 30)
        #expect(AccessibilityBus.passwords(in: .init(nodes: [root, node(29, field)])) == [])
        #expect(AccessibilityBus.passwords(in: .init(nodes: [root, node(AccessibleKind.passwordText, field)]))?.count == 1)
        #expect(AccessibilityBus.passwords(in: .init(nodes: [root, node(29, field)], unread: true)) == nil, "too long, or a part of it did not answer")
        #expect(AccessibilityBus.passwords(in: .init(nodes: [root])) == nil, "a window with nothing inside")
        #expect(AccessibilityBus.passwords(in: .init()) == nil)
        #expect(AccessibilityBus.passwords(in: .init(nodes: [root, node(AccessibleKind.passwordText, nil)])) == nil, "there is one, nobody says where")
        for role in [AccessibleKind.webDocument, AccessibleKind.webFrame] {
            var text = node(116, field)
            text.parent = 1
            #expect(AccessibilityBus.passwords(in: .init(nodes: [root, node(role, field)]))?.count == 1, "a page that was not told yet")
            #expect(AccessibilityBus.passwords(in: .init(nodes: [root, node(role, field), text])) == [])
        }
    }

    @Test("A page that was not told yet is where what holds it is, whatever place it says")
    func untold() {
        let root = node(23, Rect(x: 0, y: 0, width: 300, height: 200), parent: nil), nowhere = Rect(x: 0, y: 87, width: 0, height: 0)
        let holder = node(39, Rect(x: 0, y: 40, width: 300, height: 160)), frame = Rect(x: 10, y: 50, width: 100, height: 60)
        func hidden(_ nodes: AccessibleNode...) -> [Rect]? { AccessibilityBus.passwords(in: .init(nodes: [root] + nodes)) }
        let page = AccessibleKind.webDocument, inner = AccessibleKind.webFrame
        #expect(hidden(holder, node(page, nowhere, parent: 1)) == [Rect(x: 0, y: 40, width: 300, height: 160)])
        #expect(hidden(node(39, nowhere), node(page, nowhere, parent: 1)) == nil, "nobody says where")
        #expect(hidden(holder, node(page, holder.extents, parent: 1), node(inner, frame, parent: 2), node(page, nowhere, parent: 3)) == [frame], "in a frame")
        #expect(hidden(holder, node(page, holder.extents, parent: 1), node(inner, nowhere, parent: 2), node(page, nowhere, parent: 3)) == [nowhere], "one with no room")
    }

    @Test("A browser tells its passwords only with a page that has something in it")
    func browsers() {
        typealias Part = AccessibilityBus.BrowserPart
        let page = AccessibleKind.webDocument, frame = AccessibleKind.webFrame, password = AccessibleKind.passwordText
        let whole = Rect(x: 0, y: 0, width: 300, height: 200), field = Rect(x: 10, y: 20, width: 100, height: 30)
        func fields(_ parts: Part...) -> [Rect]? { AccessibilityBus.passwords(in: parts).fields }
        let full = Part(role: page, isEmpty: false, place: whole)
        #expect(fields(full) == [])
        #expect(fields(full, Part(role: password, isEmpty: true, place: field)) == [field])
        #expect(fields(full, Part(role: password, shows: false, isEmpty: true, place: nil)) == [], "it does not show")
        #expect(fields(Part(role: page, isEmpty: true, place: whole)) == [whole], "not told yet")
        #expect(fields(Part(role: page, isEmpty: nil, place: whole)) == [whole], "it did not answer")
        #expect(fields(full, Part(role: frame, isEmpty: true, place: field)) == [field], "the page of another site inside this one")
        #expect(fields(full, Part(role: nil, isEmpty: false, place: field)) == [field], "nobody says what it is")
        for unknown in [nil, Rect(x: -1, y: -1, width: -1, height: -1)] {
            #expect(fields(full, Part(role: password, isEmpty: true, place: unknown)) == nil, "there is one, nobody says where")
            #expect(fields(full, Part(role: page, isEmpty: true, place: unknown)) == nil)
        }
        #expect(!AccessibilityBus.passwords(in: []).sawAPage && AccessibilityBus.passwords(in: [full]).sawAPage)
        #expect(!AccessibilityBus.passwords(in: [Part(role: page, shows: false, isEmpty: false, place: whole)]).sawAPage, "the page of another tab")
    }

    @Test("Only a window with the size the shell gives is taken for it, and all the ones that may be it")
    func alike() throws {
        let shell = try window(1)
        func shown(_ title: String, _ width: Double, _ path: String) -> AccessibilityBus.Window {
            .init(object: Accessible(program: ":1.5", path: path), title: title, states: AccessibleStates(.showing), extents: Rect(x: 0, y: 0, width: width, height: 200))
        }
        let same = shown("Notes", 300, "/1"), twin = shown("Notes", 300, "/2"), renamed = shown("Other", 300, "/3"), large = shown("Notes", 900, "/4")
        #expect(AccessibilityBus.alike([large, renamed, same, twin], shell).map(\.object.path) == ["/1", "/2"])
        #expect(AccessibilityBus.alike([large, renamed], shell).map(\.object.path) == ["/3"], "the title came later")
        #expect(AccessibilityBus.alike([large], shell).isEmpty)
    }

    @Test("A window that did not say whether it shows is looked into, as one that does")
    func mayShow() {
        func window(_ states: AccessibleStates) -> AccessibilityBus.Window { .init(object: Accessible(program: ":1.5", path: "/1"), title: "", states: states) }
        #expect(window(AccessibleStates(.showing)).mayShow && window(AccessibleStates()).mayShow)
        #expect(!window(AccessibleStates(.active)).mayShow)
    }

    private typealias Secrets = LinuxAccessibilityReader.Secrets

    @Test("What could not be checked is covered whole, and so is a window whose password moved while the picture was taken")
    func paint() {
        let frame = Rect(x: 0, y: 0, width: 300, height: 200), field = Rect(x: 10, y: 20, width: 100, height: 30), lower = Rect(x: 10, y: 60, width: 100, height: 30)
        func secrets(_ fields: [Rect]?, _ frame: Rect = frame) -> Secrets { Secrets(shown: [frame], fields: fields) }
        #expect(Secrets.paint(secrets([]), secrets([])) == [])
        #expect(Secrets.paint(secrets([field]), secrets([field])) == [field])
        #expect(Secrets.paint(secrets(nil), secrets(nil)).contains(frame))
        #expect(Secrets.paint(secrets([]), secrets(nil)).contains(frame))
        #expect(Secrets.paint(secrets(nil), secrets([])).contains(frame))
        #expect(Secrets.paint(secrets([field]), secrets([lower])).contains(frame), "it was somewhere between the two")
        #expect(Secrets.paint(nil, secrets([])) == [], "a window that opened has none")
        #expect(Secrets.paint(nil, secrets([field])).contains(frame))
        #expect(Secrets.paint(secrets([field]), nil).contains(frame), "one that closed had one")
        let moved = Rect(x: 400, y: 0, width: 300, height: 200)
        #expect(Secrets.paint(secrets(nil), secrets(nil, moved)).contains(Rect(x: 0, y: 0, width: 700, height: 200)), "wherever it was on the way")
    }

    // MARK: Which windows are looked into

    private func plan(_ windows: ShellWindow...) -> LinuxAccessibilityReader.Look {
        LinuxAccessibilityReader.look(at: windows, own: [99]) { AppRef(bundleID: $0.app.map(DesktopEntry.identifier), name: "", pid: $0.pid) }
    }

    @Test("Every kind of window that may take a password is looked into, not only the plain ones", arguments: [0, 2, 3, 4, 5, 7, 8, 11, 12, 15])
    func kinds(kind: Int) throws { #expect(try plan(window(1, kind: kind)).parts.map(\.window.id) == [1]) }

    @Test("The desktop, our own windows and what is wholly behind another are not")
    func leftOut() throws {
        #expect(try plan(window(1, kind: 1)).parts.isEmpty)
        #expect(try plan(window(1, pid: 99)).parts.isEmpty)
        #expect(try plan(window(1), window(2)).parts.map(\.window.id) == [1])
        #expect(try plan(window(1), window(2, width: 500)).parts.map(\.window.id) == [1, 2])
    }

    @Test("What is behind a terminal, which may be see-through, or behind a tip counts as shown")
    func seeThrough() throws {
        #expect(try plan(window(1, app: "org.gnome.Ptyxis.desktop"), window(2)).parts.map(\.window.id) == [1, 2])
        #expect(try plan(window(1, kind: 11), window(2)).parts.map(\.window.id) == [1, 2])
        #expect(try plan(window(1, kind: 14), window(2)).parts.map(\.window.id) == [2], "what is being dragged is a picture")
    }

    @Test("What a browser opened is known by its place: the thing itself, or the open field its list hangs from")
    func opened() {
        let menu = Rect(x: 359, y: 478, width: 408, height: 356)
        #expect(AccessibilityBus.isDrawn(Rect(x: 358, y: 477, width: 408, height: 355), isOpenField: false, in: menu))
        #expect(!AccessibilityBus.isDrawn(Rect(x: 359, y: 478, width: 408, height: 300), isOpenField: false, in: menu))
        #expect(!AccessibilityBus.isDrawn(Rect(x: 160, y: 61, width: 1280, height: 810), isOpenField: false, in: menu))
        let list = Rect(x: 327, y: 451, width: 320, height: 50)
        #expect(AccessibilityBus.isDrawn(Rect(x: 327, y: 410, width: 280, height: 40), isOpenField: true, in: list))
        #expect(AccessibilityBus.isDrawn(Rect(x: 327, y: 501, width: 320, height: 40), isOpenField: true, in: list))
        #expect(!AccessibilityBus.isDrawn(Rect(x: 327, y: 200, width: 320, height: 40), isOpenField: true, in: list))
        #expect(!AccessibilityBus.isDrawn(Rect(x: 40, y: 410, width: 320, height: 40), isOpenField: true, in: list))
        #expect(!AccessibilityBus.isDrawn(Rect(x: 327, y: 410, width: 320, height: 40), isOpenField: false, in: list))
    }

    @Test("Only GTK tells a menu with its window, and only one that is not there by itself")
    func toldWithTheirWindow() throws {
        func shown(_ width: Double) -> AccessibilityBus.Window {
            .init(object: Accessible(program: ":1.5", path: "/1"), title: "", states: AccessibleStates(.showing), extents: Rect(x: 0, y: 0, width: width, height: 200))
        }
        let menu = try window(1, kind: 9)
        #expect(AccessibilityBus.isToldWithItsWindow(menu, among: [shown(900)], toolkit: "GTK"))
        #expect(!AccessibilityBus.isToldWithItsWindow(menu, among: [shown(900), shown(300)], toolkit: "GTK"), "it is there, and was not read")
        #expect(!AccessibilityBus.isToldWithItsWindow(menu, among: [shown(900)], toolkit: "Qt"))
        #expect(!AccessibilityBus.isToldWithItsWindow(menu, among: [], toolkit: "GTK"))
    }

    @Test("A menu that nobody could tell about is hidden, whatever the window beside it says")
    func menus() throws {
        let menu = Rect(x: 0, y: 0, width: 300, height: 200), look = try plan(window(1, kind: 9), window(2, width: 500))
        let hidden = LinuxAccessibilityReader.Hidden(look, answers: [nil, []])
        #expect(hidden.windows[1]?.fields == nil && hidden.windows[2]?.fields == [])
        #expect(LinuxAccessibilityReader.Hidden.paint(before: hidden, after: hidden).contains(menu))
        #expect(LinuxAccessibilityReader.Hidden.paint(before: hidden, after: .init(plan(), answers: [])).contains(menu))
    }

    @Test("On a larger screen a field out of the pages is where it says, and one in a page nobody can measure is nowhere")
    func largerScreen() {
        let field = Rect(x: 100, y: 40, width: 300, height: 60), page = Accessible(program: ":1.5", path: "/1")
        #expect(AccessibilityBus.inPoints(field, page: nil) == field, "a question of the browser itself")
        #expect(AccessibilityBus.inPoints(field, page: (page, 2)) == Rect(x: 50, y: 20, width: 150, height: 30))
        #expect(AccessibilityBus.inPoints(field, page: (page, nil)) == nil)
    }

    @Test("A password manager is covered whole")
    func manager() throws {
        let look = try plan(window(1, app: "org.gnome.seahorse.Application.desktop"))
        #expect(look.rects == [Rect(x: 0, y: 0, width: 300, height: 200)] && look.parts.isEmpty)
    }

    // MARK: Whose window it is

    @Test("A program in a box of Flatpak is the one that talks for it, and no other", arguments: [
        ("0::/user.slice/user-1000.slice/user@1000.service/app.slice/app-flatpak-org.example.Notes-41.scope\n", "app-flatpak-org.example.Notes-41.scope"),
        ("0::/user.slice/user-1000.slice/user@1000.service/app.slice/app-gnome-org.example.Notes-41.scope\n", nil),
        ("0::/\n", nil), ("0::/app-flatpak-x-1.scope/app-gnome-y-2.scope\n", nil), ("", nil),
    ] as [(String, String?)])
    func boxes(cgroup: String, scope: String?) { #expect(flatpakScope(in: cgroup) == scope) }

    @Test("A program that keeps a terminal open is one, whatever its name")
    func holdsATerminal() throws {
        let own = ProcessInfo.processInfo.processIdentifier
        let file = open("/dev/ptmx", O_RDWR | O_NOCTTY)
        try #require(file >= 0)
        #expect(applicationReference(pid: own, desktopFile: nil, entries: DesktopEntries(folders: [])).name == "Terminal")
        close(file)
        #expect(applicationReference(pid: -1, desktopFile: "window:7", wmClass: "XTerm", entries: DesktopEntries(folders: [])).bundleID == "XTerm")
        let element = AccessibleKind.of(role: AccessibleKind.terminal)
        #expect(element.role == .textArea && element.subrole == ScreenElement.terminalSubrole)
    }

    // MARK: Numbers of other programs

    @Test("A number that makes no sense is no number", arguments: [
        (0, 0), (41, 41), (-1, -1), (2.9, 2), (2_147_483_647, 2_147_483_647),
        (.nan, nil), (.infinity, nil), (-.infinity, nil), (1e300, nil), (2_147_483_648, nil), (-9e18, nil),
    ] as [(Double, Int?)])
    func numbers(told: Double, read: Int?) { #expect(BusValue.number(told).whole == read) }

    @Test("States that make no sense are none, and a place that makes no sense is nowhere")
    func nonsense() {
        for wrong in [-1, .nan, .infinity, 1e300, 4_294_967_296] as [Double] {
            #expect(AccessibleStates(.list([.number(wrong), .number(512)])) == AccessibleStates(.checkable), "\(wrong)")
            #expect(AccessibilityBus.place(.list([.number(wrong), .number(0), .number(10), .number(wrong)])) == nil || wrong == -1)
        }
        #expect(AccessibilityBus.place(.list([.number(1), .number(2), .number(3), .number(4)])) == Rect(x: 1, y: 2, width: 3, height: 4))
        #expect(AccessibilityBus.place(.list([.number(1), .number(2)])) == nil)
    }

    @Test("A slider with a value that makes no sense has none")
    func ranges() {
        for wrong in [.nan, .infinity, -.infinity, 1e300, -1e15] as [Double] {
            #expect(AccessibilityBus.range([wrong, 0, 1]) == nil && AccessibilityBus.range([0, wrong, 1]) == nil && AccessibilityBus.range([0, 0, wrong]) == nil, "\(wrong)")
        }
        #expect(AccessibilityBus.range([0.5, 0, 1]) == [0.5, 0, 1])
        #expect(AccessibilityBus.range([5_400_000_000, 0, 86_400_000_000]) != nil, "a film, in microseconds")
    }

    @Test("A place far out of the picture, or that is no place, is painted as far as the picture goes")
    func paintsAnything() {
        var picture = LinuxScreenSource.Pixels(bytes: [UInt8](repeating: 9, count: 4 * 4 * 4), width: 4, height: 4)
        LinuxScreenSource.cover([Rect(x: .nan, y: 0, width: 1, height: 1)], in: &picture)
        #expect(picture.bytes.prefix(16).allSatisfy { $0 != 9 } && picture.bytes.dropFirst(16).allSatisfy { $0 == 9 }, "the column nobody knows, the row is the first")
        LinuxScreenSource.cover([Rect(x: .nan, y: .nan, width: 1, height: 1)], in: &picture)
        #expect(picture.bytes.allSatisfy { $0 != 9 }, "where it is nobody knows")
        LinuxScreenSource.cover([Rect(x: -1e300, y: -1e300, width: .infinity, height: 1e301), Rect(x: 1e300, y: 0, width: 5, height: 5)], in: &picture)
    }

    @Test("An address no program can have is an answer of failure, not a wait without end")
    func addresses() async {
        for (program, path) in [(":1.5", "not a path"), ("no name", "/a"), ("", "/a")] {
            await #expect(throws: VersaillesError.self) { try await SessionBus.session.call(program, path, "org.example.Nothing", "Ask", timeout: .milliseconds(50)) }
        }
    }
}
