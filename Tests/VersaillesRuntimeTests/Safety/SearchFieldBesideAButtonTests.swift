import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// A field called a search only by its label keeps the question when a send or pay button sits beside it.
@Suite("Return in a field labeled as a search")
struct SearchFieldBesideAButtonTests {
    private static let whatsapp = AppRef(bundleID: "net.whatsapp.WhatsApp", name: "WhatsApp", pid: 21)
    private static let slack = AppRef(bundleID: "com.tinyspeck.slackmacgap", name: "Slack", pid: 22)

    private func screen(_ nodes: [StepScreen.Node], app: AppRef = StepScreen.safari, isPage: Bool = true,
                        flows: Set<SensitiveFlow> = []) -> StepScreen {
        let screen = isPage ? StepScreen.page(nodes, in: app) : StepScreen(app: app, title: "Conversa", nodes: nodes)
        return screen.with { $0.flows = flows }
    }

    private func returnAnswer(_ nodes: [StepScreen.Node], app: AppRef = StepScreen.safari, isPage: Bool = true,
                              flows: Set<SensitiveFlow> = []) async -> StepScreen.Answer {
        await screen(nodes, app: app, isPage: isPage, flows: flows).answer(.pressing("return"), origin: .planner)
    }

    @Test func aSearchLabelBesideASendButtonAsks() async {
        let field = StepScreen.box("f", "Pesquisar", "", at: 100, 280).with { $0.isFocused = true }
        // An unnamed icon beside the search box (the magnifier, the microphone, the clear "x") does not turn it into a message.
        let unnamed = StepScreen.Node(id: "send", role: .button, raw: "AXButton", frame: Rect(x: 420, y: 285, width: 40, height: 40))
        #expect(await returnAnswer([field, unnamed]) == .runs)
        // A button that says "Enviar" does.
        let send = StepScreen.button("send", "Enviar", at: 420, 285)
        #expect(await returnAnswer([field, send]).asks)
        // A button that says "Pagar" does.
        let pay = StepScreen.Node(id: "pay", role: .button, raw: "AXButton", name: "Pagar", frame: Rect(x: 420, y: 285, width: 80, height: 40))
        #expect(await returnAnswer([field, pay]).asks)
        // "Comprar" beside a product is an offer, not paying: the box stays a search.
        let buy = StepScreen.button("buy", "Comprar", at: 420, 285)
        #expect(await returnAnswer([field, buy]) == .runs)
        // The same box with a search button beside it stays a search.
        let search = StepScreen.button("search", "Pesquisar", at: 420, 285)
        #expect(await returnAnswer([field, search]) == .runs)
        // A box only labeled as a search and with no neighbor stays a search.
        #expect(await returnAnswer([field]) == .runs)
    }

    @Test func aSearchLabelBesideAPayButtonAsks() async {
        let field = StepScreen.box("f", "Pesquisar", "", at: 100, 280).with { $0.isFocused = true }
        let pay = StepScreen.Node(id: "pay", role: .button, raw: "AXButton", name: "Pagar", frame: Rect(x: 420, y: 285, width: 80, height: 40))
        #expect(await returnAnswer([field, pay]).asks)
    }

    /// A search box labeled "Pesquisar" with an unnamed icon beside it (at the end, and one on each side) stays a
    /// search in a common page and in a conversation app: Return runs, and writing in it runs too.
    @Test(arguments: ["page", "WhatsApp", "Slack"])
    func aSearchFieldWithUnnamedIconsStaysASearch(_ place: String) async {
        let app: AppRef
        let isPage: Bool
        let flows: Set<SensitiveFlow>
        switch place {
        case "page":
            app = StepScreen.safari
            isPage = true
            flows = []
        case "WhatsApp":
            app = Self.whatsapp
            isPage = false
            flows = []
        default:
            app = Self.slack
            isPage = false
            flows = []
        }
        func icon(_ id: String, at x: Double) -> StepScreen.Node {
            StepScreen.Node(id: id, role: .button, raw: "AXButton", frame: Rect(x: x, y: 285, width: 40, height: 40))
        }
        for bothSides in [false, true] {
            let field = StepScreen.box("f", "Pesquisar", "", at: 200, 280).with { $0.isFocused = true }
            var nodes = [field]
            if bothSides { nodes.insert(icon("before", at: 140), at: 0) }
            nodes.append(icon("after", at: 520))
            let screen = screen(nodes, app: app, isPage: isPage, flows: flows)
            let snapshot = screen.snapshot
            let fieldElement = snapshot.elements.first { $0.id == ElementID(rawValue: "f") }!
            #expect(ComposerNeighborhood.isSearchField(fieldElement, in: snapshot), "\(place) bothSides=\(bothSides) isSearchField")
            let pressing = await screen.answer(.pressing("return"), origin: .planner)
            #expect(pressing == .runs, "\(place) bothSides=\(bothSides) Return: \(pressing)")
            let typing = await screen.answer(.typeText(text: "bolo", into: .element(ElementID(rawValue: "f"))), origin: .planner)
            #expect(typing == .runs, "\(place) bothSides=\(bothSides) typing: \(typing)")
        }
    }
}
