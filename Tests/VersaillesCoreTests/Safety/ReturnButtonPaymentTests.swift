import Foundation
import Testing
@testable import VersaillesCore

@Suite("Return in a non-paying field beside a paying button")
struct ReturnButtonPaymentTests {
    private let app = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 1)
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func evaluate(
        fieldLabel: String,
        buttonLabel: String?,
        request: String = "compra o livro",
        origin: ActionOrigin = .planner,
        tellsItCharges: Bool = true
    ) throws -> SafetyEvaluation {
        let field = ScreenElement(
            id: ElementID(rawValue: "field"),
            role: .textField,
            rawRole: "AXTextField",
            label: fieldLabel,
            frame: Rect(x: 100, y: 200, width: 200, height: 32),
            isEnabled: true
        )
        var target = TargetContext(
            app: app,
            windowTitle: "Checkout",
            url: URL(string: "https://shop.example/checkout"),
            element: field,
            sensitiveFlows: [.checkout],
            isWebPage: true
        )
        target.tellsItCharges = tellsItCharges
        if let buttonLabel {
            target.returnButton = ScreenElement(
                id: ElementID(rawValue: "btn"),
                role: .button,
                rawRole: "AXButton",
                title: buttonLabel,
                label: buttonLabel,
                frame: Rect(x: 320, y: 200, width: 140, height: 32),
                isEnabled: true,
                actions: ["AXPress"]
            )
        }
        return SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: .press(try KeyCombo(key: "return")), origin: origin),
            context: SafetyContext(target: target, now: now),
            taint: .contaminated(since: now, reasons: [.externalInstructions]),
            asksBefore: [.payOrBuy, .deletePermanently, .passwordManagersAndInstallers],
            requestText: request
        )
    }

    @Test("pressing Return asks when the only return button says it pays", arguments: [
        ("Cupom", "Pagar R$ 83,60"),
        ("Cupom", "Pagar"),
        ("CEP", "Finalizar compra"),
        ("ZIP code", "Place order"),
        ("Buscar", "Pay"),
    ])
    func payingReturnButtonAsks(fieldLabel: String, buttonLabel: String) throws {
        for origin in [ActionOrigin.planner, .user] {
            let evaluation = try evaluate(fieldLabel: fieldLabel, buttonLabel: buttonLabel, origin: origin)
            #expect(evaluation.verdict == .confirm && evaluation.risk == .high, "\(fieldLabel) / \(buttonLabel) / \(origin): \(evaluation)")
        }
    }

    @Test("pressing Return stays allowed when the button does not say it pays", arguments: [
        ("Cupom", "Aplicar"),
        ("Cupom", "Usar"),
        ("CEP", "Calcular"),
        ("Buscar", "Buscar"),
        ("Cupom", "OK"),
        ("Cupom", "Adicionar"),
        ("CEP", "Atualizar"),
        ("Cupom", "Ir"),
        ("Coupon", "Apply"),
        ("Search", "Search"),
        ("ZIP code", "Update"),
        ("Coupon", "Go"),
        ("Coupon", "Add"),
        ("Cupom", "Confirmar"),
    ])
    func nonPayingReturnButtonDoesNotAsk(fieldLabel: String, buttonLabel: String) throws {
        let evaluation = try evaluate(fieldLabel: fieldLabel, buttonLabel: buttonLabel, tellsItCharges: false)
        #expect(evaluation.verdict == .allow, "\(fieldLabel) / \(buttonLabel): \(evaluation)")
    }

    @Test("a field with its own action button nearby does not pick a later pay button", arguments: [
        "Aplicar", "Usar", "Calcular", "Buscar", "OK", "Adicionar", "Atualizar", "Ir",
        "Apply", "Search", "Update", "Go", "Add", "🔍",
    ])
    func fieldActionButtonPrecedesPayButton(ownButton: String) {
        let field = ScreenElement(
            id: ElementID(rawValue: "field"), role: .textField, rawRole: "AXTextField", label: "Cupom",
            frame: Rect(x: 100, y: 200, width: 180, height: 32), isEnabled: true, app: app
        )
        let own = ScreenElement(
            id: ElementID(rawValue: "own"), role: .button, rawRole: "AXButton", title: ownButton, label: ownButton,
            frame: Rect(x: 290, y: 200, width: 70, height: 32), isEnabled: true, actions: ["AXPress"], app: app
        )
        let pay = ScreenElement(
            id: ElementID(rawValue: "pay"), role: .button, rawRole: "AXButton", title: "Pagar", label: "Pagar",
            frame: Rect(x: 100, y: 250, width: 180, height: 36), isEnabled: true, actions: ["AXPress"], app: app
        )
        let snapshot = AccessibilitySnapshot(app: app, windowTitle: "Checkout", elements: [field, own, pay], capturedAt: now)
        let target = TargetContext(app: app, windowTitle: "Checkout", element: field, sensitiveFlows: [.checkout], isWebPage: true)
        #expect(ComposerNeighborhood.returnButton(for: target, in: snapshot) == nil, "\(ownButton)")
    }
}
