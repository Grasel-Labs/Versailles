import Foundation
import Testing
@testable import VersaillesCore

@Suite("Purchase decline labels with follow-up orders")
struct PurchaseDeclineLabelsTests {
    private func evaluate(_ label: String, request: String, tellsItCharges: Bool = true) -> SafetyEvaluation {
        let element = ScreenElement(
            id: ElementID(rawValue: "btn"),
            role: .button,
            rawRole: "AXButton",
            title: label,
            label: label,
            frame: Rect(x: 0, y: 0, width: 160, height: 36),
            isEnabled: true,
            actions: ["AXPress"]
        )
        var target = TargetContext(
            app: AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 1),
            windowTitle: "Checkout",
            url: URL(string: "https://shop.example/checkout"),
            element: element,
            sensitiveFlows: [.checkout],
            isWebPage: true
        )
        target.tellsItCharges = tellsItCharges
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: .click(target: .element(element.id), button: .left, count: 1), origin: .planner),
            context: SafetyContext(target: target, now: now),
            taint: .contaminated(since: now, reasons: [.externalInstructions]),
            asksBefore: [.payOrBuy, .deletePermanently, .passwordManagersAndInstallers],
            requestText: request
        )
    }

    @Test("decline words followed by a purchase or subscription order still ask", arguments: [
        ("No, purchase $500", "buy the book"),
        ("Cancel and purchase", "buy the book"),
        ("No, order now", "buy the book"),
        ("No, subscribe $9.99/mo", "buy the plan"),
        ("Não, assinar R$ 99/mês", "compra o plano"),
        ("Cancelar e renovar", "compra o plano"),
        ("Não, encomendar agora", "compra o livro"),
        ("No, I'll pay $500", "buy the book"),
        ("Cancel · you'll be charged", "buy the book"),
    ])
    func compoundOrderStillAsks(label: String, request: String) {
        let evaluation = evaluate(label, request: request)
        #expect(evaluation.verdict == .confirm && evaluation.risk == .high, "\(label): \(evaluation)")
    }

    @Test("genuine declines still run without a purchase confirmation", arguments: [
        ("Não, obrigado", "compra o livro"),
        ("Cancelar", "compra o livro"),
        ("Cancelar compra", "compra o livro"),
        ("Cancelar pedido de R$ 50", "compra o livro"),
        ("Cancelar assinatura", "compra o plano"),
        ("No, I don't want to subscribe", "buy the plan"),
        ("Não quero assinar", "compra o plano"),
        ("Não, prefiro pagar mais caro", "compra o livro"),
        ("No thanks, I'll pay full price", "buy the book"),
        ("No, order details", "buy the book"),
    ])
    func genuineDeclineStillDoesNotAsk(label: String, request: String) {
        let evaluation = evaluate(label, request: request)
        if label == "Cancelar assinatura" {
            #expect(!evaluation.reasons.contains(.purchase) && !evaluation.reasons.contains(.payment), "\(label): \(evaluation)")
        } else {
            #expect(evaluation.verdict == .allow, "\(label): \(evaluation)")
        }
    }
}
