import Foundation
import Synchronization
import Testing
import VersaillesCore
@testable import VersaillesLinux
@testable import VersaillesRuntime

@Suite("What programs show on Linux")
struct LinuxTreeTests {
    private func read(_ program: FakeProgram, on bus: AccessibilityBus, sweeping: Bool) async -> AccessibilityBus.Tree {
        await AccessibilityBus.$sweeping.withValue(sweeping) {
            await bus.tree(from: program.window, maxElements: 3_000, maxDepth: 8, includeOffscreen: true, isEnlarged: false)
        }
    }

    @Test("A short question asked in the middle of a page sweep does not wait for the sweep", .timeLimit(.minutes(1)))
    func shortBehindSweep() async {
        let (underWay, begun) = AsyncStream<Void>.makeStream()
        // Some of the labels are answered: the rest of the group is on its way.
        let program = FakeProgram(labels: 300) { _, count in if count.answered == 10 { begun.yield() } }
        let bus = AccessibilityBus(way: program.way)
        async let tree = read(program, on: bus, sweeping: true)
        for await _ in underWay { break }
        let before = program.counted.answered
        #expect(await bus.states(of: program.other) != nil)
        // Behind three hundred objects at once, it would be some three hundred.
        #expect(program.counted.answered - before < 150)
        let read = await tree
        #expect(read.nodes.count == 301 && !read.truncated)
    }

    @Test("A sweep nobody waits for stops asking, and what it read is not taken for all of it", .timeLimit(.minutes(1)),
          arguments: [("GetChildren", 1), ("GetState", 30), ("Get", 30)])
    func cancelled(method: String, nth: Int) async {
        let (reached, there) = AsyncStream<Void>.makeStream()
        let seen = Mutex(0)
        let program = FakeProgram(labels: 100) { asked, _ in
            if asked == method, seen.withLock({ $0 += 1; return $0 }) == nth { there.yield() }
        }
        let bus = AccessibilityBus(way: program.way)
        let sweep = Task { await read(program, on: bus, sweeping: true) }
        for await _ in reached { break }
        sweep.cancel()
        #expect(await sweep.value.truncated)
        // What was on its way still arrives.
        try? await Task.sleep(for: .milliseconds(300))
        let asked = program.counted.asked
        try? await Task.sleep(for: .milliseconds(200))
        #expect(program.counted.asked == asked)
    }

    @Test("Only a cancelled sweep leaves the groups after the one under way", .timeLimit(.minutes(1)), arguments: [(true, 20), (false, 700)])
    func cancelledGroups(sweeping: Bool, expected: Int) async {
        let (underWay, begun) = AsyncStream<Void>.makeStream()
        let ran = Mutex(0)
        let asking = Task {
            await AccessibilityBus.$sweeping.withValue(sweeping) {
                await AccessibilityBus.shared.together(Array(0..<700)) { item in
                    ran.withLock { $0 += 1 }
                    guard item == 0 else { return }
                    begun.yield()
                    // Until the cancellation.
                    try? await Task.sleep(for: .seconds(50))
                }
            }
        }
        for await _ in underWay { break }
        asking.cancel()
        _ = await asking.value
        #expect(ran.withLock { $0 } == expected)
    }

    @Test("A sweep still makes progress in order while the click checks its window", .timeLimit(.minutes(1)))
    func duringWindowCheck() async {
        let bus = AccessibilityBus()
        let order = Mutex([Int]())
        let items = Array(0..<40)
        await bus.checkingWindow {
            await AccessibilityBus.$sweeping.withValue(true) {
                let answers = await bus.together(items) { item in
                    if item == 0 { try? await Task.sleep(for: .milliseconds(30)) }
                    order.withLock { $0.append(item) }
                    return item
                }
                #expect(answers == items)
            }
        }
        #expect(order.withLock { $0 } == items)
    }

    @Test("The sweep gets the same labels without asking for them again, until something changes", .timeLimit(.minutes(1)))
    func sharedReading() async {
        let program = FakeProgram(labels: 25)
        let bus = AccessibilityBus(way: program.way)
        let sharing = SharedTreeReading()
        func read(_ sweeping: Bool) async -> AccessibilityBus.Tree {
            await AccessibilityBus.$sweeping.withValue(sweeping) {
                await bus.tree(from: program.window, maxElements: 100, maxDepth: 8, includeOffscreen: sweeping,
                               isEnlarged: false, sharing: sharing)
            }
        }
        let shown = await read(false)
        #expect(!sharing.finishing)
        let first = program.counted.asked
        let scan = await read(true)
        #expect(sharing.finishing)
        let reused = program.counted.asked - first
        #expect(shown.nodes.count == 26 && scan.nodes.count == 26 && !scan.truncated)
        #expect(scan.nodes.map(\.name) == shown.nodes.map(\.name))
        #expect(scan.nodes.map(\.parent) == shown.nodes.map(\.parent))
        #expect(reused < first / 2)
        sharing.invalidate()
        #expect(!sharing.finishing)
        let before = program.counted.asked
        let again = await read(true)
        #expect(again.nodes.count == 26 && !again.truncated)
        #expect(program.counted.asked - before == first)
    }

    @Test("Only matching text from this reading is shared, never a changed field or a password")
    func sharedWords() {
        let reading = SharedTreeReading()
        var button = node(43, name: "Open")
        button.description = "More"
        var other = button
        other.name = ""
        other.description = ""
        other.parent = 12
        other.depth = 3
        #expect(reading.filled(other) == nil)
        reading.keepWords(button)
        let filled = reading.filled(other)
        #expect(filled?.name == "Open" && filled?.description == "More")
        #expect(filled?.parent == 12 && filled?.depth == 3)
        other.role = AccessibleKind.passwordText
        #expect(reading.filled(other) == nil)
        reading.invalidate()
        #expect(reading.filled(button) == nil)
    }

    private func node(_ role: Int, _ states: AccessibleStates = AccessibleStates(.enabled), name: String = "", text: String? = nil,
                      actions: [String] = [], range: [Double]? = nil) -> AccessibleNode {
        AccessibleNode(object: Accessible(program: ":1.5", path: "/a/1"), role: role, states: states, name: name, text: text, actions: actions, range: range)
    }

    private func element(_ node: AccessibleNode) -> ScreenElement {
        node.element(kind: .of(role: node.role, states: node.states), frame: nil, parent: nil, app: nil)
    }

    @Test("The words of a password never leave the program that holds it")
    func password() {
        let secret = element(node(AccessibleKind.passwordText, AccessibleStates(.enabled, .editable, .focused), name: "Password", text: "invented"))
        #expect(secret.subrole == "AXSecureTextField")
        #expect(secret.value == nil)
        #expect(secret.title == "Password")
        #expect(!String(describing: secret).contains("invented"))
    }

    @Test("A tab the strip has no room for is still found by its name and by its number")
    func tabsOutOfSight() {
        let strip = node(AccessibleKind.tabs, AccessibleStates(.visible, .showing))
        #expect(node(AccessibleKind.tab, AccessibleStates(.visible)).isOpenTab(of: strip))
        #expect(!node(AccessibleKind.tab).isOpenTab(of: strip), "hidden by the program")
        #expect(!node(43, AccessibleStates(.visible)).isOpenTab(of: strip), "a button of the strip")
        #expect(!node(AccessibleKind.tab, AccessibleStates(.visible)).isOpenTab(of: node(AccessibleKind.panel)))

        let app = AppRef(bundleID: "firefox", name: "Firefox", pid: 7)
        var elements = [ScreenElement(id: ElementID(rawValue: "strip"), role: .group, rawRole: "AXTabGroup", depth: 1, app: app)]
        for (number, name) in ["Recipes", "Weather", "Bank", "Maps"].enumerated() {
            var tab = node(AccessibleKind.tab, number < 2 ? AccessibleStates(.visible, .showing) : AccessibleStates(.visible), name: name)
            (tab.object, tab.depth) = (Accessible(program: ":1.5", path: "/a/\(name)"), 2)
            elements.append(tab.element(kind: .of(role: tab.role, states: tab.states), frame: Rect(x: Double(number) * 76, y: 0, width: 76, height: 44),
                                        parent: elements[0].id, app: app))
        }
        #expect(elements.dropFirst().map { $0.frame != nil } == [true, true, false, false], "nowhere to click, in the reading and in the check before the press")
        let screen = AccessibilitySnapshot(app: app, windowTitle: "Recipes", elements: elements, capturedAt: Date())
        for (target, name) in [(TabTarget.named("bank", site: nil), "Bank"), (.last, "Maps"), (.position(3), "Bank"), (.position(1), "Recipes")] {
            let asked = elements.first { $0.title == name }!.id
            #expect(ScreenIntentResolver(on: .linux).selectTab(target, on: screen) == .actions([.performElementAction(asked, name: "AXPress")]))
        }
    }

    @Test("The tree keeps an open tab the strip has no room for, and reads the strip's hidden children")
    func offscreenTabKeptInTheTree() {
        let strip = node(AccessibleKind.tabs, AccessibleStates(.visible, .showing))
        let openTab = node(AccessibleKind.tab, AccessibleStates(.visible, .enabled), name: "Maps")
        let hiddenTab = node(AccessibleKind.tab, AccessibleStates(.enabled), name: "Hidden")
        let button = node(43, AccessibleStates(.visible, .enabled), name: "New tab")
        let panel = node(AccessibleKind.panel, AccessibleStates(.visible, .showing))

        // The strip's children are read even when the program hides them: a strip scrolls.
        #expect(AccessibilityBus.readsHiddenChildren(includeOffscreen: false, onlyPlaces: false, parentRole: AccessibleKind.tabs),
                "a tab strip reads its hidden children")
        #expect(AccessibilityBus.readsHiddenChildren(includeOffscreen: true, onlyPlaces: true, parentRole: 0),
                "includeOffscreen reads everything hidden")
        #expect(!AccessibilityBus.readsHiddenChildren(includeOffscreen: false, onlyPlaces: false, parentRole: AccessibleKind.panel),
                "a panel does not read its hidden children")
        #expect(!AccessibilityBus.readsHiddenChildren(includeOffscreen: false, onlyPlaces: true, parentRole: AccessibleKind.tabs),
                "onlyPlaces reads no hidden children")

        // An open tab outside the window stays in the tree, apart from the element limit.
        #expect(AccessibilityBus.keepsOffscreenTab(onlyPlaces: false, isInPage: false, node: openTab, parent: strip),
                "an open tab of the strip stays")
        #expect(!AccessibilityBus.keepsOffscreenTab(onlyPlaces: false, isInPage: false, node: hiddenTab, parent: strip),
                "a tab the program hides does not stay")
        #expect(!AccessibilityBus.keepsOffscreenTab(onlyPlaces: false, isInPage: false, node: button, parent: strip),
                "a button of the strip does not stay")
        #expect(!AccessibilityBus.keepsOffscreenTab(onlyPlaces: false, isInPage: false, node: openTab, parent: panel),
                "a tab outside a strip does not stay")
        #expect(!AccessibilityBus.keepsOffscreenTab(onlyPlaces: false, isInPage: true, node: openTab, parent: strip),
                "a tab inside a page does not stay")
        #expect(!AccessibilityBus.keepsOffscreenTab(onlyPlaces: true, isInPage: false, node: openTab, parent: strip),
                "onlyPlaces keeps no offscreen tab")
    }

    @Test("A password inside boxes with padding, which GTK leaves out of its place, is covered where it is")
    func padding() {
        func tree(_ rects: [Rect]) -> [AccessibleNode] {
            rects.enumerated().map { index, rect in
                var box = node(AccessibleKind.passwordText)
                (box.extents, box.parent) = (rect, index == 0 ? nil : index - 1)
                return box
            }
        }
        // As GTK tells a field in two boxes, each with 21 points at the sides and 17 above and below.
        let padded = tree([Rect(x: 54, y: 283, width: 532, height: 102), Rect(x: 54, y: 283, width: 490, height: 68),
                           Rect(x: 54, y: 283, width: 448, height: 34)])
        #expect(AccessibilityBus.cover(2, in: padded) == Rect(x: 54, y: 283, width: 490, height: 68), "to 96,317 and its size")
        let margins = tree([Rect(x: 0, y: 0, width: 500, height: 360), Rect(x: 20, y: 59, width: 460, height: 242)])
        #expect(AccessibilityBus.cover(1, in: margins) == Rect(x: 20, y: 59, width: 460, height: 242), "margins are in the sums")
        let page = tree([Rect(x: 0, y: 0, width: 800, height: 900), Rect(x: 0, y: 0, width: 800, height: 34)])
        #expect(AccessibilityBus.cover(1, in: page)?.size.height == 82, "an empty page is not all padding")
    }

    /// An alert, a dialog, and the ones that choose a colour, a file and a letter, in a window of their own or drawn inside another.
    @Test("Every dialog of GTK is a dialog for the gate", arguments: [2, 16, 9, 19, 22], [true, false])
    func dialogs(role: Int, isRoot: Bool) {
        #expect(DialogText.isDialog(node(role).element(kind: .of(role: role, isRoot: isRoot), frame: nil, parent: nil, app: nil)))
    }

    @Test("A window that keeps the others from the keys is a dialog; one that does not is not", arguments: [AccessibleKind.frame, AccessibleKind.window])
    func windows(role: Int) {
        func isDialog(_ states: AccessibleStates) -> Bool {
            DialogText.isDialog(node(role).element(kind: .of(role: role, states: states, isRoot: true), frame: nil, parent: nil, app: nil))
        }
        #expect(isDialog(AccessibleStates(.enabled, .modal)))
        #expect(!isDialog(AccessibleStates(.enabled, .active)))
    }

    @Test("Only what Firefox has yet to place is waited for")
    func places() {
        #expect(AccessibilityBus.isYetToBePlaced(Rect(x: -1, y: -1, width: -1, height: -1)))
        for width in [-1_774_311_472.0, 0, 40] { #expect(!AccessibilityBus.isYetToBePlaced(Rect(x: 0, y: 0, width: width, height: 31_907))) }
        #expect(!AccessibilityBus.isYetToBePlaced(nil))
    }

    @Test("A file is called by its name, and what it is comes apart", arguments: [
        ("list.txt. File", "list.txt", "File"), ("Fotos. Pasta. Favoritado", "Fotos", "Pasta. Favoritado"), ("v1. File. old. File", "v1. File. old", "File"),
        ("Dr. Folder", "Dr", "Folder"), ("list.txt", "list.txt", nil), ("Sr. Silva", "Sr. Silva", nil),
    ] as [(String, String, String?)])
    func files(_ said: String, _ name: String, _ kind: String?) {
        func file(in bundle: String, _ role: Int) -> ScreenElement {
            node(role, name: said).element(kind: .of(role: role, states: AccessibleStates(.enabled)), frame: nil, parent: nil, app: AppRef(bundleID: bundle, name: "Files", pid: 7))
        }
        for role in [56, 90] {
            let shown = file(in: "org.gnome.Nautilus", role)
            #expect((shown.title, shown.value) == (name, kind))
            #expect(file(in: "org.example.Other", role).title == said, "only that one says it so")
        }
        #expect(file(in: "org.gnome.Nautilus", 29).title == said, "a text is what it is")
    }

    @Test("A field says what is in it; a label has it as its name")
    func fields() {
        let field = element(node(79, AccessibleStates(.enabled, .editable), text: "hello"))
        #expect((field.role, field.value, field.title) == (.textField, "hello", nil))
        let area = element(node(61, AccessibleStates(.enabled, .editable, .multiLine), text: "a\nb"))
        #expect(area.role == .textArea)
        let paragraph = element(node(73, AccessibleStates(.enabled, .editable, .focusable), text: "Dear all"))
        #expect((paragraph.role, paragraph.value, paragraph.title) == (.textArea, "Dear all", nil), "its name must not change while it is typed in")
        #expect(paragraph.label?.isEmpty == false, "what is in a field without a name is kept from the model")
        #expect(element(node(73, text: "Dear all")).role == .staticText)
        let writer = element(node(94, AccessibleStates(.enabled, .editable, .managesDescendants), text: "Dear all\nSee you"))
        #expect((writer.role, writer.value) == (.textArea, "Dear all\nSee you"), "a document is one field, whatever paragraph is written in")
        #expect(AccessibleKind.of(role: 73, states: AccessibleStates(.editable, .focusable), parentRole: 94).role == .staticText)
        let label = element(node(29, name: "Total"))
        #expect((label.role, label.title, label.value) == (.staticText, "Total", nil))
    }

    @Test("Switches and boxes say whether they are on")
    func toggles() {
        #expect(element(node(130, AccessibleStates(.enabled, .checked))).value == "1")
        #expect(element(node(7)).value == "0")
    }

    @Test("A click is found under the many names it has, and the menu of the right button is never one")
    func actions() {
        #expect(AccessibleAction.index(of: "AXPress", among: ["menu.popup", "Click"]) == 1)
        #expect(AccessibleAction.index(of: "AXPress", among: ["clipboard.copy", "selection.delete"]) == nil)
        #expect(AccessibleAction.index(of: "AXShowMenu", among: ["press", "showContextMenu"]) == 1)
        // The bar of a video in Chrome.
        #expect(AccessibleAction.index(of: "AXIncrement", among: ["doDefault", "showContextMenu", "decrement", "increment"]) == 3)
        #expect(AccessibleAction.index(of: "AXDecrement", among: ["doDefault", "showContextMenu", "decrement", "increment"]) == 2)
        #expect(AccessibleAction.index(of: "AXIncrement", among: ["activate"]) == nil)
        #expect(element(node(43, name: "OK", actions: ["click"])).actions == ["AXPress"])
        let row = element(node(56, name: "Ana", text: "Ana", actions: ["expand or contract", "edit", "activate"]))
        #expect(row.actions.isEmpty, "opening a row is not what one click on it does")
        #expect(row.value == nil)
    }

    @Test("A cell of a sheet, whose name is its place, says what is in it")
    func sheet() {
        let cell = element(node(56, name: "B5", text: "30"))
        #expect((cell.role, cell.title, cell.value) == (.cell, "B5", "30"))
    }

    @Test("States and identities as they come over the bus")
    func wire() {
        let states = AccessibleStates(.list([.number(Double(1 << 12)), .number(Double(1 << 9))]))
        #expect(states.contains(.focused) && states.contains(.checkable) && !states.contains(.enabled))
        let object = Accessible(program: ":1.5", path: "/org/a11y/atspi/accessible/7")
        #expect(Accessible(object.id) == object)
        #expect(object.id == object.id && object.id.rawValue.count < 8, "the model reads the name of every element")
        #expect(Accessible(ElementID(rawValue: "window-3")) == nil && Accessible(ElementID(rawValue: "e0")) == nil)
        let names = AccessibleNames(limit: 4)
        let ids = (1...6).map { names.id(of: Accessible(program: ":1.5", path: "/\($0)")) }
        #expect(Set(ids).count == 6)
        #expect(names.object(ids[0]) == nil && names.object(ids[5])?.path == "/6", "the oldest are forgotten, never taken for another")
        #expect(Accessible(.list([.text(":1.5"), .text(Accessible.nowhere)])) == nil)
    }

    @Test("What is left of a place behind a window")
    func covered() {
        let field = Rect(x: 0, y: 0, width: 10, height: 10)
        #expect(uncovered(field, by: Rect(x: 20, y: 0, width: 5, height: 5)) == [field])
        #expect(uncovered(field, by: Rect(x: -5, y: -5, width: 50, height: 50)).isEmpty)
        let left = uncovered(field, by: Rect(x: 2, y: 2, width: 4, height: 4))
        #expect(left.reduce(0) { $0 + $1.size.width * $1.size.height } == 84)
    }
}
