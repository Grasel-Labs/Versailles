import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

@Suite("What a payment control commits to")
struct PaymentControlTests {
    typealias Purchase = LastStepOfAPurchaseTests

    private func check(
        _ name: String, pays: Bool, at place: ButtonsOfAPurchase.Place = .page, texts: [String] = [], cut: Bool = false
    ) async {
        let control = Purchase.Control(name: name, place: place, role: .button)
        let screen = Purchase.Screen(control: control, texts: texts.map { ($0, 50) }, truncated: cut, again: cut ? [] : nil)
        let said = name.isEmpty ? "clica aqui" : "clica em \(name)"
        for origin in [ActionOrigin.fastPath, .planner] {
            let on = await Purchase.answer(screen, said, origin)
            let off = await Purchase.answer(screen, said, origin, before: Purchase.off)
            #expect(on == (pays ? .pays : off), "\(name) \(place) \(origin)")
            #expect(off != .pays, "\(name) \(place) \(origin)")
            if origin == .fastPath { #expect(off == .runs, "\(name) \(place)") }
        }
    }

    @Test func cancellingWithAFee() async {
        for warning in [[], ["We will charge your card now."]] {
            for name in ["Cancel and pay $5", "Cancel & pay $5", "No, pay now"] {
                await check(name, pays: true, texts: warning)
            }
            for name in ["Cancel payment", "Cancel reservation", "Cancel Apple Pay", "No thanks"] {
                await check(name, pays: false, texts: warning)
            }
        }
    }

    @Test func orderingWithStoredFunds() async {
        for name in ["Comprar com saldo", "Reservar com saldo", "Doar com a carteira", "Buy with wallet", "Buy using balance", "Order with wallet"] {
            await check(name, pays: true)
        }
        for name in ["Usar saldo", "Use wallet", "Comprar carteira de couro", "Buy wallet with strap"] {
            await check(name, pays: false)
        }
    }

    @Test func addingCreditAtAPrice() async {
        for name in ["Recarregar agora por R$ 12,90", "Recarregar 900 gemas · R$ 27,90", "Top up 400 gems for $7.50", "Recharge $8.40"] {
            await check(name, pays: true, texts: ["Visa •••• 8192"])
        }
        for name in ["Recarregar página", "Recarregar por R$ 0,00", "400 gems · $7.50", "900 gemas · R$ 27,90"] {
            await check(name, pays: false)
        }
    }

    private func answer(
        _ snapshot: AccessibilitySnapshot, said: String, on: Bool, flows: Set<SensitiveFlow> = [], action: Action = .on("go"), origin: ActionOrigin = .fastPath
    ) async -> Purchase.Answer {
        let before = on ? ConfirmationPreferences.default.asksBefore : Purchase.off
        let gate = SafetyStepGate.forTests(preferencesStore: InMemoryConfirmationPreferencesStore(.init(asksBefore: before)), system: .mac)
        let context = StepGateContext(snapshot: snapshot, focusedApp: snapshot.app, screenTextInPrompt: origin == .planner, sensitiveFlows: flows, userRequestText: said,
                                      turnID: UUID(), speaker: .person, isWebPage: !flows.isEmpty)
        return Purchase.Answer(await gate.evaluate(step: LoopTestFixtures.step(action, origin: origin), context: context))
    }

    @Test func anIconOnTheBill() async {
        for name in ["", "💳", "Capa do produto"] {
            var screen = StepScreen.page([
                StepScreen.text("sum", "Total R$ 83,60", at: 100, 200), StepScreen.text("way", "Visa •••• 8192", at: 100, 240),
                StepScreen.Node(id: "go", role: .image, raw: "AXImage", name: name, frame: Rect(x: 100, y: 280, width: 40, height: 40)),
            ]).snapshot
            #expect(await answer(screen, said: "clica aqui", on: true, flows: [.checkout]) == .runs)
            screen.elements[screen.elements.count - 1].actions = ["AXPress"]
            #expect(await answer(screen, said: "clica aqui", on: true, flows: [.checkout]) == (name == "Capa do produto" ? .runs : .pays))
            #expect(await answer(screen, said: "clica aqui", on: false, flows: [.checkout]) == .runs)
        }
    }

    @Test func aSecondLookAtJustTheButton() async {
        for name in ["Continuar", "OK", "Avançar", "", "→"] {
            await check(name, pays: true, at: .checkout, cut: true)
            await check(name, pays: false, cut: true)
        }
        for name in ["Voltar", "Ver detalhes", "Cancelar", "Adicionar gorjeta"] {
            await check(name, pays: false, at: .checkout, cut: true)
        }
    }

    @Test func installingInAStore() async {
        for name in ["Install · R$ 9,90", "Instalar por R$ 9,90", "Install $3.99"] {
            await check(name, pays: true, at: .program)
            await check(name, pays: false)
        }
        for name in ["Install $0 today, $99 later", "Install R$ 0 hoje, R$ 19,90 depois"] {
            await check(name, pays: true, at: .program)
        }
        for name in ["Install $0.00", "Reinstalar · R$ 9,90", "Install again · $3.99"] {
            await check(name, pays: false, at: .program)
        }
        // Putting an installation off buys nothing; the line about installers may still ask of it.
        for name in ["Instalar depois", "Install later"] {
            let screen = Purchase.Screen(control: .init(name: name, place: .program, role: .button))
            for origin in [ActionOrigin.fastPath, .planner] { #expect(await Purchase.answer(screen, "clica em \(name)", origin) != .pays, "\(name) \(origin)") }
        }
    }

    @Test func aSheetWithAStatusAndAQuestion() async {
        for lines in [
            ["Cupom aprovado", "Pagar R$ 83,60?"], ["Desconto aplicado com sucesso", "Confirmar pagamento de R$ 83,60?"],
            ["Apple Pay", "Pagar R$ 83,60", "Código recebido"], ["Shipping address approved", "Pay $17.50?"],
            ["Confirmar débito de R$ 83,60?"], ["Debitar R$ 83,60 agora?"], ["Confirme sua compra", "Cadastro concluído"],
            ["Pagamento concluído"], ["Apple Pay", "Pagamento aprovado", "Total R$ 83,60"], ["Payment completed", "Receipt sent"],
        ] {
            let words = lines.enumerated().map { StepScreen.text("t\($0.offset)", $0.element, at: 100, 40 + 30 * Double($0.offset)) }
            let screen = StepScreen(app: StepScreen.other, title: "Aurora", nodes: [
                StepScreen.group("sheet", "AXSheet", words + [StepScreen.button("go", "Continuar", at: 100, 200)]),
            ]).snapshot
            let receipt = lines.contains("Pagamento concluído") || lines.contains("Pagamento aprovado") || lines.contains("Payment completed")
            #expect(await answer(screen, said: "avança", on: true) == (receipt ? .runs : .pays), "\(lines)")
            #expect(await answer(screen, said: "avança", on: false) == .runs, "\(lines)")
        }
    }

    @Test func aStatusAndAChargeOnTheSameLine() async {
        for (lines, pays) in [
            (["Cupom aprovado — Pagar R$ 83,60?"], true), (["Cupom aprovado, pagar R$ 83,60?"], true), (["Cupom aprovado: confirmar pagamento de R$ 83,60?"], true),
            (["Código recebido", "Deseja pagar US$ 17.50?"], true), (["Cupom aprovado - Pagar US$ 17.50?"], true), (["Desconto aplicado, deseja pagar R$ 83,60?"], true),
            (["Pagamento concluído — R$ 83,60"], false), (["Pagamento aprovado: quer o comprovante da compra?"], false), (["Payment completed. Total: $17.50"], false),
        ] {
            let words = lines.enumerated().map { StepScreen.text("t\($0.offset)", $0.element, at: 100, 40 + 30 * Double($0.offset)) }
            let screen = StepScreen(app: StepScreen.other, title: "Aurora", nodes: [
                StepScreen.group("sheet", "AXSheet", words + [StepScreen.button("go", "Continuar", at: 100, 200)]),
            ]).snapshot
            for origin in [ActionOrigin.fastPath, .planner] {
                #expect(await answer(screen, said: "avança", on: true, origin: origin) == (pays ? .pays : .runs), "\(lines) \(origin)")
                #expect(await answer(screen, said: "avança", on: false, origin: origin) == .runs, "\(lines) \(origin)")
            }
        }
    }

    @Test func whatIsFreeAsksNothingBesideABill() async {
        let bill = ["Total R$ 83,60", "Visa •••• 8192"]
        for name in ["Transferir arquivos", "Transferir dados", "Instalar por R$ 0,00", "Recarregar por R$ 0,00"] {
            await check(name, pays: false, at: .checkout, texts: bill)
        }
        for name in ["Pagar R$ 0,00", "Comprar por R$ 0,00", "Buy now $0", "Donate $0"] {
            await check(name, pays: false)
        }
        for name in ["Pagar R$ 0,99", "Buy now $0 down", "Pagar R$ 0,00 com saldo"] {
            await check(name, pays: true, at: .checkout, texts: bill)
        }
    }

    @Test func aPostcardAndNewsOfTipsPayNothing() async {
        for name in ["Pedir com cartão postal", "Pedir com cartão de visita", "Tip now available"] {
            await check(name, pays: false)
        }
        for name in ["Pedir com cartão salvo", "Tip now", "Tip now $5"] {
            await check(name, pays: true)
        }
    }

    @Test func aChargeNextMonthIsStillNow() async {
        for name in ["Install $0 today, $99 next month", "Install now · $0 today · $10 next month", "Install for $0, $9.99 per month starting next week"] {
            await check(name, pays: true, at: .program)
        }
    }

    @Test func reloadingBesideABillBuysNothing() async {
        let bill = ["Total R$ 83,60", "Visa •••• 8192"]
        for name in ["Recarregar a página", "Reload this page", "Recarregar grátis"] { await check(name, pays: false, at: .checkout, texts: bill) }
        await check("Recarregar R$ 20", pays: true, at: .checkout, texts: bill)
        let card = Purchase.Screen(control: .init(name: "Pedir com cartão de visitas", place: .page, role: .button))
        #expect(await Purchase.answer(card, "clica em pedir com cartão de visitas", .planner) != .pays)
    }

    @Test func aQuestionAfterAStatusWhateverTheMarkBetween() async {
        for (line, pays) in [
            ("Cupom aprovado • Pagar R$ 83,60?", true), ("Cupom aprovado · Pagar R$ 83,60?", true), ("Cupom aprovado | Pagar R$ 83,60?", true),
            ("Cupom aprovado — Agora deseja pagar R$ 83,60?", true), ("Cupom aprovado — Finalizar compra de R$ 83,60?", true), ("Coupon applied • Pay $83.60?", true),
            ("Cupom aprovado — Finalizar pedido de R$ 83,60?", true), ("Coupon applied — Finalize order $83.60?", true), ("Cupom aprovado — Finalizar cadastro e ganhar R$ 10?", false),
            ("Pagamento concluído • R$ 83,60", false), ("Payment completed • View receipt", false), ("Pagamento aprovado | Ver recibo da compra de R$ 83,60", false),
            ("Cupom aprovado. Finalizar pedido de R$ 83,60?", true), ("Cupom aprovado! Finalizar o pedido de R$ 83,60?", true),
            ("Cupom aprovado → Finalizar pedido de R$ 83,60?", true), ("Cupom aprovado ✓ Finalizar pedido de R$ 83,60?", true),
            ("Cupom aprovado / Pagar R$ 83,60?", true), ("Cupom aprovado — Finalizar pedido: R$ 83,60?", true),
            ("Coupon applied (free shipping) Finalize order $83.60?", true), ("Finalizar pedido de R$ 83,60?", true),
            ("Cupom aprovado\nFinalizar pedido?\nR$ 83,60", true),
            ("Concluir pedido de R$ 83,60?", true), ("Conclua o seu pedido de R$ 83,60?", true), ("Place order $83.60?", true), ("Complete your order — $83.60", true),
            ("Order completed — $83.60", false), ("Pedido concluído — R$ 83,60", false), ("Order placed — $83.60", false),
            ("Cupom aprovado — R$ 83,60 de desconto", false), ("Pedido finalizado — R$ 83,60", false),
        ] {
            let screen = StepScreen(app: StepScreen.other, title: "Aurora", nodes: [
                StepScreen.group("sheet", "AXSheet", [StepScreen.text("t", line, at: 100, 40), StepScreen.button("go", "Continuar", at: 100, 200)]),
            ]).snapshot
            for origin in [ActionOrigin.fastPath, .planner] {
                #expect(await answer(screen, said: "avança", on: true, origin: origin) == (pays ? .pays : .runs), "\(line) \(origin)")
                #expect(await answer(screen, said: "avança", on: false, origin: origin) == .runs, "\(line) \(origin)")
            }
        }
    }

    @Test func theSameForwardStepAsTheLocalGrammar() async {
        let question = StepScreen.text("question", "Pagar R$ 83,60?", at: 100, 120)
        let next = StepScreen.button("go", "Continuar", at: 100, 160)
        func sheet(_ buttons: [StepScreen.Node]) -> AccessibilitySnapshot {
            StepScreen(app: StepScreen.other, title: "Aurora", nodes: [StepScreen.group("sheet", "AXSheet", [question] + buttons)]).snapshot
        }
        #expect(await answer(sheet([next]), said: "avança", on: true, origin: .planner) == .pays)
        #expect(await answer(sheet([next]), said: "avança", on: false, origin: .planner) == .runs)
        #expect(await answer(sheet([next]), said: "leia a janela", on: false, origin: .planner) != .runs)
        let two = sheet([next, StepScreen.button("other", "Próximo", at: 200, 160)])
        #expect(await answer(two, said: "avança", on: false, origin: .planner) != .runs)
    }

    @Test func onlyASiblingMaySendTheField() {
        let field = StepScreen.line("field", "Nome", "Rosa", at: 100, 150)
        for contents in [[field], [StepScreen.group("form", "AXForm", [field])]] {
            let page = StepScreen.page(contents).snapshot
            guard let box = page.elements.first(where: { $0.id.rawValue == "field" }) else { Issue.record("missing field"); return }
            #expect(!ComposerNeighborhood.hasSendButton(for: box, in: page))
            let send = StepScreen.page(contents + [StepScreen.button("send", "Enviar", at: 400, 150)]).snapshot
            #expect(ComposerNeighborhood.hasSendButton(for: box, in: send))
        }
    }

    @Test func unnamedSendOnTheSameLineInAnotherGroup() {
        let app = StepScreen.messages
        let field = StepScreen.box("field", "Mensagem", "", at: 100, 400, width: 300, height: 40)
        let send = StepScreen.Node(id: "send", role: .button, raw: "AXButton", frame: Rect(x: 430, y: 400, width: 40, height: 40))
        let later = StepScreen.Node(id: "later", role: .button, raw: "AXButton", frame: Rect(x: 480, y: 400, width: 40, height: 40))
        func snapshot(with button: StepScreen.Node, _ more: [StepScreen.Node] = []) -> AccessibilitySnapshot {
            let fieldGroup = StepScreen.group("fg1", frame: Rect(x: 0, y: 0, width: 1_000, height: 700), [
                StepScreen.group("fg2", frame: Rect(x: 0, y: 0, width: 1_000, height: 700), [
                    StepScreen.group("fg3", frame: Rect(x: 0, y: 0, width: 1_000, height: 700), [
                        StepScreen.group("fg4", frame: Rect(x: 0, y: 0, width: 1_000, height: 700), [field])])])])
            let buttonGroup = StepScreen.group("bg1", frame: Rect(x: 0, y: 0, width: 1_000, height: 700), [
                StepScreen.group("bg2", frame: Rect(x: 0, y: 0, width: 1_000, height: 700), [
                    StepScreen.group("bg3", frame: Rect(x: 0, y: 0, width: 1_000, height: 700), [
                        StepScreen.group("bg4", frame: Rect(x: 0, y: 0, width: 1_000, height: 700), [button] + more)])])])
            return StepScreen(app: app, title: "Conversa", nodes: [fieldGroup, buttonGroup]).snapshot
        }
        func element(_ id: String, in snapshot: AccessibilitySnapshot) -> ScreenElement {
            snapshot.elements.first { $0.id.rawValue == id }!
        }
        let one = snapshot(with: send)
        #expect(ComposerNeighborhood.maySend(element("send", in: one), in: one, isConversation: { _ in true }))
        let two = snapshot(with: send, [later])
        #expect(!ComposerNeighborhood.maySend(element("send", in: two), in: two, isConversation: { _ in true }))
        #expect(!ComposerNeighborhood.maySend(element("later", in: two), in: two, isConversation: { _ in true }))
    }

    @Test func enterInAFieldOrInASearch() async {
        for name in ["Nome", "Buscar", "Cupom", "CEP", "Quantidade", "Código de confirmação"] {
            let page = StepScreen.page([
                StepScreen.text("sum", "Total R$ 83,60", at: 100, 200), StepScreen.text("way", "Visa •••• 8192", at: 100, 240),
                StepScreen.line("field", name, "Rosa", at: 100, 280).with { $0.isFocused = true },
            ]).snapshot
            let on = await answer(page, said: "pressione a tecla enter", on: true, flows: [.checkout], action: .pressing("return"))
            #expect(on == (["Nome", "Código de confirmação"].contains(name) ? .pays : .runs), "\(name)")
            #expect(await answer(page, said: "aperta enter", on: false, flows: [.checkout], action: .pressing("return"), origin: .planner) == .runs, "\(name)")
            #expect(await answer(page, said: "leia a página", on: false, flows: [.checkout], action: .pressing("return"), origin: .planner) != .runs, "\(name)")
            #expect(await answer(page, said: "pressione a tecla enter", on: false, flows: [.checkout], action: .pressing("return")) == .runs)
        }
    }

    /// What Return finishes is told by the field, with a button beside it or not, by either path.
    @Test func enterInAKnownFieldBesideAButton() async {
        let bill = [StepScreen.text("sum", "Total R$ 83,60", at: 100, 200), StepScreen.text("way", "Visa •••• 8192", at: 100, 240)]
        func page(_ name: String, _ near: String, with texts: [StepScreen.Node]) -> AccessibilitySnapshot {
            var nodes = texts + [StepScreen.line("field", name, "Rosa", at: 100, 280).with { $0.isFocused = true }]
            if !near.isEmpty { nodes.append(StepScreen.button("near", near, at: 420, 285)) }
            return StepScreen.page(nodes).snapshot
        }
        let known = ["Cupom", "Cupom de desconto", "Código do cupom", "Código promocional", "Promo code", "Digite seu CEP", "CEP de entrega", "ZIP code",
                     "Quantidade do item", "Buscar"]
        for near in ["", "Pagar", "Aplicar", "OK"] {
            for origin in [ActionOrigin.fastPath, .planner] {
                for name in known {
                    // When the only button Return can press says it pays, the payment confirmation rule applies.
                    #expect(await answer(page(name, near, with: bill), said: "aperta enter", on: true, flows: [.checkout], action: .pressing("return"), origin: origin)
                                == (near == "Pagar" ? .pays : .runs),
                            "\(name) \(near) \(origin)")
                }
                for name in ["Nome", "Nome no cartão", "Número do cartão", "Código de confirmação", ""] {
                    #expect(await answer(page(name, near, with: bill), said: "aperta enter", on: true, flows: [.checkout], action: .pressing("return"), origin: origin) == .pays,
                            "\(name) \(near) \(origin)")
                    #expect(await answer(page(name, near, with: bill), said: "aperta enter", on: false, flows: [.checkout], action: .pressing("return"), origin: origin) == .runs,
                            "\(name) \(near) \(origin), line off")
                }
                #expect(await answer(page("", near, with: []), said: "aperta enter", on: true, flows: [.checkout], action: .pressing("return"), origin: origin)
                            == (near == "Pagar" ? .pays : .runs), "\(near) \(origin), nothing to pay on the page")
            }
        }
        #expect(await answer(page("Cupom", "Pagar", with: bill), said: "leia a página", on: true, flows: [.checkout], action: .pressing("return"), origin: .planner) != .runs)
    }

    @Test func orderingWithACardAndTippingNow() async {
        await check("Pedir com cartão salvo", pays: true)
        await check("Tip now", pays: true)
        for name in ["Adicionar gorjeta", "Add tip", "Tip options", "Pedir ajuda"] {
            await check(name, pays: false)
        }
    }
}
