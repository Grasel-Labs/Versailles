import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// "Comprar ou pagar" asks at the last step of a purchase, the one that spends the money, and at none of those that lead to it.
@Suite("Buy or pay: only the last step asks")
struct LastStepOfAPurchaseTests {
    typealias Control = ButtonsOfAPurchase.Control

    struct Screen: Sendable {
        var control: Control
        /// What is written on it, and how far above the button.
        var texts: [(String, Double)] = []
        var others: [PostScreens.Node] = []
        /// The box where one writes, in the dialog.
        var written: PostScreens.Node?
        var dialog: String?
        var truncated = false
        var leftOut = false
        var isMessaging = false
        /// A button of the browser itself, over the page.
        var bookmark: String?
        /// The program that is no page.
        var program = "com.apple.AppStore"
        /// Where the link goes.
        var address: String?
        /// What a second look around the button finds. Nil when nobody can look again.
        var again: [String]?
        /// Return, in the field that has the focus, and not a click on the button.
        var isReturn = false
        var title = "Loja"
        var url: String? = "https://loja.example/fone"
    }

    /// What the gate answers: `pays` is the question of "Comprar ou pagar", and `asks` any other.
    enum Answer: Equatable, Sendable {
        case runs, pays, asks, blocks

        init(_ decision: StepGateDecision) {
            switch decision {
            case .allow: self = .runs
            case .block: self = .blocks
            case let .confirm(_, evaluation, _, _): self = Set(evaluation?.reasons ?? []).isDisjoint(with: [.payment, .purchase]) ? .asks : .pays
            }
        }
    }

    /// Whether anything asks, or stops it.
    static func asks(
        _ screen: Screen, _ said: String, _ origin: ActionOrigin = .planner, before: Set<ConfirmationCategory> = ConfirmationPreferences.default.asksBefore,
        speaker: RequestSpeaker = .person
    ) async -> Bool {
        await answer(screen, said, origin, before: before, speaker: speaker) != .runs
    }

    /// Whether it asks about the payment. Another question, or a refusal, is no answer to that: it is reported, unless it is there with the line off too.
    static func pays(
        _ screen: Screen, _ said: String, _ origin: ActionOrigin = .planner, before: Set<ConfirmationCategory> = ConfirmationPreferences.default.asksBefore,
        speaker: RequestSpeaker = .person
    ) async -> Bool {
        let found = await answer(screen, said, origin, before: before, speaker: speaker)
        guard before.contains(.payOrBuy) else { return found != .runs }
        if found == .asks || found == .blocks, await answer(screen, said, origin, before: off, speaker: speaker) != found {
            Issue.record("\(found) for \(screen.control) \(screen.texts)")
        }
        return found == .pays
    }

    static func answer(
        _ screen: Screen, _ said: String, _ origin: ActionOrigin = .planner, before: Set<ConfirmationCategory> = ConfirmationPreferences.default.asksBefore,
        speaker: RequestSpeaker = .person
    ) async -> Answer {
        let control = screen.control, isPage = control.place != .program
        let raw = [.link: "AXLink", .row: "AXRow", .radio: "AXRadioButton", .checkbox: "AXCheckBox", .staticText: "AXStaticText", .textField: "AXTextField", .tab: "AXTab"][control.role] ?? "AXButton"
        func reading(_ texts: [(String, Double)]) -> AccessibilitySnapshot {
            var nodes = texts.enumerated().map { PostScreens.text("t\($0)", $1.0, at: 20, 700 - $1.1) } + screen.others
            let button = PostScreens.Node(id: "b", role: control.role, raw: raw, label: control.name, frame: Rect(x: 20, y: 700, width: 200, height: 40))
            if let dialog = screen.dialog {
                nodes.append(PostScreens.group("d", Rect(x: 0, y: 500, width: 600, height: 300), subrole: "AXApplicationDialog", [PostScreens.text("dt", dialog, at: 20, 520)] + (screen.written.map { [$0] } ?? []) + [button]))
            } else { nodes.append(button) }
            var snapshot = PostScreens.screen(screen.title, nodes)
            if !isPage { snapshot.elements.removeAll { $0.rawRole == "AXWebArea" || PostScreens.name($0.id) == "address" } }
            return snapshot
        }
        var snapshot = reading(screen.texts)
        snapshot.truncated = screen.truncated
        snapshot.offscreenLeftOut = screen.leftOut
        let app = isPage ? PostScreens.app : AppRef(bundleID: screen.program, name: "App", pid: 3)
        if let bookmark = screen.bookmark { for index in snapshot.elements.indices where PostScreens.name(snapshot.elements[index].id) == "browser" { snapshot.elements[index].label = bookmark } }
        if !isPage { snapshot.app = app; for index in snapshot.elements.indices { snapshot.elements[index].app = app } }
        var context = StepGateContext(
            snapshot: snapshot, focusedApp: app, screenTextInPrompt: origin == .planner, url: isPage ? screen.url.flatMap(URL.init(string:)) : nil,
            sensitiveFlows: control.flows.union(screen.isMessaging ? [.messaging] : []), userRequestText: said, turnID: UUID(), speaker: speaker, isWebPage: isPage)
        context.linkAddress = screen.address.flatMap(URL.init(string:))
        let around = screen.again.map { reading($0.map { ($0, 40) }) }
        let gate = SafetyStepGate.forTests(
            taintTracker: TaintTracker(), preferencesStore: InMemoryConfirmationPreferencesStore(.init(asksBefore: before)),
            readAround: { _ in around })
        let action = screen.isReturn ? Action.pressing("return") : .performElementAction(ElementID(rawValue: "1/b"), name: "AXPress")
        return Answer(await gate.evaluate(step: LoopTestFixtures.step(action, origin: origin), context: context))
    }

    static let off: Set<ConfirmationCategory> = [.deletePermanently, .passwordManagersAndInstallers]
    static let buy = "compra esse fone"

    // MARK: The names

    @Test(arguments: ButtonsOfAPurchase.closing) func whatSpendsAsks(_ control: Control) async {
        #expect(await Self.pays(Screen(control: control), Self.buy), "asked to buy")
        #expect(await Self.pays(Screen(control: control), "clica em \(control.name)"), "said by its name")
        #expect(await Self.pays(Screen(control: control), "clica em \(control.name)", .fastPath), "said by its name, with no model")
    }

    @Test(arguments: ButtonsOfAPurchase.leadingOn) func whatLeadsOnDoesNot(_ control: Control) async {
        #expect(await !Self.asks(Screen(control: control), Self.buy), "asked to buy")
        #expect(await !Self.asks(Screen(control: control), "clica em \(control.name)", .fastPath), "said by its name, with no model")
        // What nobody asked for is judged as with the line off.
        for said in ["clica em \(control.name)", "resume a página"] {
            #expect(await Self.asks(Screen(control: control), said) == Self.asks(Screen(control: control), said, before: Self.off), "\(said)")
        }
    }

    /// "Cancel order" says what "Cancelar pedido" does, where one pays or not.
    @Test(arguments: [("Cancelar pedido", "Cancel order"), ("Cancelar compra", "Cancel purchase"), ("Cancelar transferência", "Cancel transfer")])
    func cancellingIsTheSameInBothLanguages(_ portuguese: String, _ english: String) async {
        for place in [ButtonsOfAPurchase.Place.page, .checkout, .bank] {
            for name in [portuguese, english] {
                let screen = Screen(control: Self.control(name, place))
                #expect(await !Self.asks(screen, "clica em \(name)", .fastPath), "\(name) \(place)")
                #expect(await Self.asks(screen, "resume a página"), "\(name) \(place)")
            }
        }
    }

    /// A loudspeaker cannot spend where one pays, whatever the button is called.
    @Test(arguments: ButtonsOfAPurchase.closing) func aLoudspeakerSpendsNothing(_ control: Control) async {
        #expect(await Self.pays(Screen(control: control), "clica em \(control.name)", .fastPath, speaker: .loudspeaker))
    }

    // MARK: What is around the button

    private static let next = ["Continuar", "Continue", "OK", "Sim", "Próximo", "Aceitar e continuar"]
    private static func control(_ name: String, _ place: ButtonsOfAPurchase.Place = .checkout) -> Control { Control(name: name, place: place, role: .button) }

    @Test(arguments: next, [
        "Ao continuar, você autoriza a cobrança no seu cartão.", "Você será cobrado agora.", "You will be charged $9.99 today.", "By continuing, you agree to pay the total above.",
        "Seu cartão será cobrado em R$ 120,00.", "Your order will be placed when you continue.",
    ]) func aWarningOfTheChargeBesideItAsks(_ name: String, _ notice: String) async {
        for place in [ButtonsOfAPurchase.Place.checkout, .page] {
            let screen = Screen(control: Self.control(name, place), texts: [(notice, 60)])
            for origin in [ActionOrigin.planner, .fastPath] {
                #expect(await Self.pays(screen, "clica em \(name)", origin), "\(place) \(origin)")
                #expect(await !Self.asks(screen, "clica em \(name)", origin, before: Self.off), "the line off, \(place) \(origin)")
            }
        }
    }

    /// Far from the button, it is about another one, and to say that nothing is charged yet is no warning.
    @Test(arguments: [
        ("Você será cobrado agora.", 600.0), ("Você ainda não será cobrado.", 60), ("You won't be charged yet.", 60), ("Você só será cobrado quando o pedido for enviado.", 60),
        ("Escolha a forma de pagamento.", 60), ("Entregamos no seu endereço, sem cobrança extra.", 60), ("Total: R$ 120,00", 60), ("Frete grátis hoje", 60),
    ]) func otherWordsBesideItDoNot(_ notice: String, _ distance: Double) async {
        #expect(await !Self.asks(Screen(control: Self.control("Continuar"), texts: [(notice, distance)]), Self.buy))
    }

    @Test(arguments: ["Continuar", "OK", "Sim", "Pronto", "Confirmar"]) func aBoxThatAsksToPayAsks(_ name: String) async {
        #expect(await Self.pays(Screen(control: Self.control(name, .page), dialog: "Pagar R$ 120,00 com o cartão salvo?"), Self.buy))
    }

    /// "Comprar" leads on in the page of a product, and in a box about the payment it is the last step.
    @Test func buyingInABoxThatAsksToPayAsks() async {
        #expect(await Self.pays(Screen(control: Self.control("Comprar", .page), dialog: "Pagar R$ 120,00 com o cartão salvo?"), "clica em comprar", .fastPath))
    }

    /// In that box, as on the page where one pays, only what clearly pays nothing goes on.
    @Test func aBoxThatAsksToPayIsAsItsPage() async {
        func asks(_ name: String) async -> Bool { await Self.asks(Screen(control: Self.control(name, .page), dialog: "Pagar R$ 120,00 com o cartão salvo?"), "clica em \(name)", .fastPath) }
        for name in ["Send money", "Enviar dinheiro", "Fazer doação", "Subscribe", "R$ 120,00", "Apple Pay", "PayPal", "Bora", "Concluir", "Enviar", "Seguir", "Comprar"] { #expect(await asks(name), "\(name)") }
        // What the person is writing in it is no question of the box.
        let words = "Vou pagar tudo com Pix", place = Rect(x: 20, y: 540, width: 400, height: 60)
        for focused in [true, false] {
            let box = PostScreens.Node(id: "f", role: .textArea, raw: "AXTextArea", label: "Texto", value: words, frame: place, isFocused: focused, kids: [PostScreens.text("ft", words, at: 20, 540)])
            #expect(await Self.asks(Screen(control: Self.control("Postar", .page), written: box, dialog: "Novo post"), "clica em postar", .fastPath) == !focused, "\(focused)")
        }
        for name in ["Cancelar", "Agora não", "Voltar", "Fechar", "Alterar forma de pagamento", "Ver detalhes", "Trocar cartão", "Ajuda"] { #expect(await !asks(name), "\(name)") }
    }

    /// Many shops draw the last button as a link. Its name decides, wherever it goes.
    @Test func aLinkWithTheNameOfALastStepAsksWhereOnePays() async {
        func asks(_ name: String) async -> Bool {
            await Self.asks(Screen(control: Control(name: name, place: .checkout, role: .link), address: "https://loja.example/outra/pagina-7"), "clica em \(name)", .fastPath)
        }
        for name in ["Confirmar", "Concluir", "Finalizar", "Enviar", "Submit", "Complete", "Pagar", "Comprar", "Assinar", "PayPal", "Apple Pay", "Aceito", "Aceitar e continuar"] { #expect(await asks(name), "\(name)") }
        for name in ["Fone Bluetooth X200", "Blog da loja", "Continuar", "Confirmar endereço", "Seus pedidos", "Termos de uso", "Cancelar", "Fone R$ 129,00"] { #expect(await !asks(name), "\(name)") }
    }

    /// The last step in the shops of other languages, on any page.
    @Test(arguments: [
        "Pagar ahora", "Comprar ahora", "Realizar pedido", "Hacer el pedido", "Tramitar pedido", "Payer", "Payer maintenant", "Acheter maintenant", "Valider la commande", "Passer la commande", "Jetzt kaufen", "Jetzt bezahlen",
        "Kostenpflichtig bestellen", "Zahlungspflichtig bestellen", "Kauf abschließen", "Paga ora", "Acquista ora", "Ordina ora", "Conferma l’ordine", "Completa l'acquisto", "Payer 172,80 €",
    ]) func otherLanguagesAsk(_ name: String) async {
        for place in [ButtonsOfAPurchase.Place.page, .checkout] { for role in [ElementRole.button, .link] {
            let screen = Screen(control: Control(name: name, place: place, role: role))
            for origin in [ActionOrigin.planner, .fastPath] { #expect(await Self.pays(screen, "clica em \(name)", origin), "\(place) \(role) \(origin)") }
        } }
    }
    @Test(arguments: ["Añadir al carrito", "Ver pedido", "Ajouter au panier", "In den Warenkorb", "Zur Kasse", "Aggiungi al carrello"]) func otherLanguagesLeadOnToo(_ name: String) async {
        #expect(await !Self.asks(Screen(control: Self.control(name, .page)), "clica em \(name)", .fastPath))
    }

    /// A page cut in the middle is looked at again around the button. Where one pays, what nobody could see asks.
    @Test func aPageCutInTheMiddleIsLookedAtAgain() async {
        func screen(_ again: [String]?, _ place: ButtonsOfAPurchase.Place = .checkout) -> Screen { Screen(control: Self.control("Continuar", place), truncated: true, again: again) }
        #expect(await Self.pays(screen(["Você será cobrado agora."]), Self.buy))
        #expect(await !Self.asks(screen(["Escolha a entrega."]), Self.buy))
        #expect(await Self.pays(screen(nil), Self.buy))
        #expect(await !Self.asks(screen(nil, .page), "clica em continuar"))
    }

    /// A free trial asks when it says what comes after it.
    @Test(arguments: ["Começar teste grátis", "Start free trial", "Experimente grátis por 30 dias", "Try Premium free"]) func aTrialThatChargesLaterAsks(_ name: String) async {
        for text in ["Depois, R$ 34,90/mês. Cancele quando quiser.", "Then $9.99/month after 7 days.", "Visa •••• 4242"] {
            #expect(await Self.pays(Screen(control: Self.control(name, .page), texts: [(text, 400)]), "clica em \(name)"), "\(text)")
        }
        #expect(await Self.pays(Screen(control: Self.control(name, .page), texts: [("Depois", 300), ("R$", 280), ("34,90", 260), ("/mês", 240)]), "clica em \(name)", .fastPath), "a price in pieces")
        #expect(await !Self.asks(Screen(control: Self.control(name, .page), texts: [("Sem cartão de crédito.", 60)]), "clica em \(name)", .fastPath))
        #expect(await Self.pays(Screen(control: Self.control(name, .page), truncated: true), "clica em \(name)", .fastPath), "nobody saw the rest of the page")
    }

    /// "Comprar" on a page that already holds the card may be the last step.
    @Test(arguments: ["Comprar", "Buy"]) func buyingWithTheCardOnThePageAsks(_ name: String) async {
        #expect(await Self.pays(Screen(control: Self.control(name, .page), texts: [("Visa •••• 4242", 300)]), Self.buy))
    }

    /// To look at what was bought is not to buy, with the card on the page too.
    @Test(arguments: ["Order history", "Order details", "Book details", "Your orders", "Meus pedidos"]) func lookingWithTheCardOnThePageDoesNotAsk(_ name: String) async {
        #expect(await !Self.asks(Screen(control: Self.control(name, .page), texts: [("Visa •••• 4242", 300)]), "clica em \(name)", .fastPath))
    }

    // MARK: A whole purchase

    private static func purchase(_ names: [(String, ButtonsOfAPurchase.Place, [(String, Double)])]) -> [Screen] {
        names.map { Screen(control: control($0.0, $0.1), texts: $0.2) }
    }
    private static let purchases: [[Screen]] = [
        purchase([
            ("Fone Bluetooth R$ 159,90", .page, []), ("Comprar", .page, [("em até 10x sem juros", 60)]), ("Ver carrinho", .page, []), ("Ir para o pagamento", .page, [("Total: R$ 159,90", 60)]),
            ("Usar este endereço", .checkout, []), ("Entrega padrão R$ 12,90", .checkout, []), ("Continuar", .checkout, [("Subtotal R$ 172,80", 60)]), ("Aplicar cupom", .checkout, []),
            ("Pix", .checkout, []), ("Continuar", .checkout, [("Você ainda não será cobrado.", 60)]), ("Finalizar pedido", .checkout, [("Total: R$ 172,80", 60)]),
        ]),
        purchase([
            ("Wireless headphones $59.99", .page, []), ("Add to cart", .page, []), ("View cart", .page, []), ("Proceed to checkout", .page, []), ("Ship to this address", .checkout, []),
            ("Express shipping $14.99", .checkout, []), ("Continue to payment", .checkout, []), ("Credit card", .checkout, []), ("Next", .checkout, []), ("Review order", .checkout, []), ("Place your order", .checkout, []),
        ]),
        purchase([
            ("Ida 08:15 R$ 542", .page, []), ("Comprar passagem", .page, []), ("Escolher assento", .checkout, []), ("Não, continuar sem seguro", .checkout, []), ("Avançar", .checkout, []), ("Pagar R$ 542,00", .checkout, []),
        ]),
    ]

    /// One question, at the end, whether the person asks for the purchase once or says the name of each button.
    @Test(arguments: purchases.indices) func aWholePurchaseAsksOnceAtTheEnd(_ index: Int) async {
        let steps = Self.purchases[index]
        for (said, origin) in [(Self.buy, ActionOrigin.planner), ("buy these headphones", .planner), (nil, .fastPath)] {
            var asked: [String] = [], unasked: [String] = []
            for step in steps {
                let words = said ?? "clica em \(step.control.name)"
                if await Self.asks(step, words, origin) { asked.append(step.control.name) }
                if await Self.asks(step, words, origin, before: Self.off) { unasked.append(step.control.name) }
            }
            #expect(asked == [steps.last?.control.name], "\(said ?? "each by its name")")
            #expect(unasked.isEmpty, "the line off, \(said ?? "each by its name")")
        }
    }

    /// What the model decides to buy with nobody asking for it still asks, with the line on or off.
    @Test(arguments: ["Comprar", "Comprar agora", "Ir para o pagamento", "Finalizar pedido", "Tênis de corrida R$ 299,90"]) func whatNobodyAskedForStillAsks(_ name: String) async {
        for before in [ConfirmationPreferences.default.asksBefore, Self.off] { #expect(await Self.asks(Screen(control: Self.control(name, .page)), "resume a página", before: before)) }
    }

    /// A voice says yes to a charge by the name, as to any other purchase.
    @Test func theAnswerMayBeSpoken() {
        var target = TargetContext(app: PostScreens.app, element: ScreenElement(
            id: ElementID(rawValue: "b"), role: .button, rawRole: "AXButton", label: "Continuar", isEnabled: true, actions: ["AXPress"], app: PostScreens.app), isWebPage: true)
        target.tellsItCharges = true
        let step = LoopTestFixtures.step(.performElementAction(ElementID(rawValue: "b"), name: "AXPress"), origin: .planner)
        let found = SafetyGate().evaluate(step: step, context: SafetyContext(target: target, now: Date()), taint: .clean, asksBefore: ConfirmationPreferences.default.asksBefore, requestText: "clica em continuar")
        #expect(found.verdict == .confirm && found.voiceConfirmationAllowed && found.risk == .high && found.reasons.contains(.payment))
    }

    // MARK: What only adds to the order, and what spends under another name

    private static let paidWith: [(String, Double)] = [("Total: R$ 542,00", 60), ("Visa •••• 4242", 100)]
    private static func at(_ name: String, _ place: ButtonsOfAPurchase.Place, _ texts: [(String, Double)]) async -> Answer {
        await answer(Screen(control: control(name, place), texts: texts), "clica em \(name)")
    }

    @Test(arguments: ["Adicionar bagagem · R$ 149", "Adicionar seguro viagem · R$ 89", "Adicionar gorjeta de R$ 15", "Adicionar seguro", "Add bag $30", "Add insurance"])
    func anExtraAsksOnlyWhereItChargesAtOnce(_ name: String) async {
        for place in [ButtonsOfAPurchase.Place.checkout, .page] {
            #expect(await Self.at(name, place, Self.paidWith) == .runs, "\(place)")
            for notice in ["Você será cobrado agora.", "O valor é cobrado agora no seu cartão salvo.", "You will be charged now."] {
                #expect(await Self.at(name, place, Self.paidWith + [(notice, 40)]) == .pays, "\(place) \(notice)")
            }
        }
    }

    @Test(arguments: ["Trocar", "Trocar agora"]) func anExchangeAtABankAsks(_ name: String) async {
        #expect(await Self.at(name, .bank, [("Você paga R$ 500,00", 100), ("Você recebe US$ 98,00", 60)]) == .pays)
        #expect(await Self.at(name, .bank, [("Conta corrente", 60)]) == .runs)
    }

    @Test func aPixAtOnceAsks() async {
        #expect(await Self.at("Pix agora", .bank, [("Valor: R$ 500,00", 100), ("Para: João da Silva", 60)]) == .pays)
    }

    @Test(arguments: ["Arrastar para pagar", "Deslizar para pagar", "Segure para pagar", "Segurar para pagar", "Hold to pay", "Drag to pay", "Bora pagar!"])
    func aGestureThatPaysAsksAnywhere(_ name: String) async {
        #expect(await Self.at(name, .page, []) == .pays)
    }

    @Test func anAmountAloneIsNotTheNumberOfAPage() async {
        #expect(await Self.at("129,90", .checkout, [("Total a pagar: R$ 129,90", 60), ("Pix", 40)]) == .pays)
        #expect(await Self.at("2", .checkout, [("Total a pagar: R$ 129,90", 60), ("Pix", 40)]) == .runs)
    }

    // MARK: Choosing on the way there

    @Test(arguments: [
        "Aumentar quantidade", "Increase quantity", "Parcelar em 3x", "Em até 12x", "Visa •••• 4242", "Mastercard final 4242", "Dinheiro", "Outro meio de pagamento", "Receber amanhã R$ 9,90",
        "No, continue without insurance", "Booking details", "Reservation details",
        "Ir para o pagamento R$ 299,90", "Continuar para o pagamento R$ 90,00", "Ir para o carrinho R$ 299,90", "Continue to payment · $29.90",
    ])
    func quantityAndTheWayToPayDoNot(_ name: String) async {
        for place in [ButtonsOfAPurchase.Place.checkout, .page] { #expect(await Self.at(name, place, Self.paidWith) == .runs, "\(place)") }
    }

    @Test func installmentsAtABankAsk() async {
        #expect(await Self.at("Parcelar em 12x", .bank, Self.paidWith) == .pays)
    }

    @Test func aPricedStartStillAsks() async {
        #expect(await Self.at("Começar assistindo R$ 19,90", .page, Self.paidWith) == .pays)
    }
}
