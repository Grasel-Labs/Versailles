import Foundation
import Testing
@testable import VersaillesCore

@Suite("Authentication approval button names")
struct AuthenticationApprovalTests {
    private func evaluate(
        title: String? = nil, label: String? = nil, value: String? = nil, help: String? = nil, request: String? = nil
    ) -> SafetyEvaluation {
        let element = ScreenElement(
            id: ElementID(rawValue: "auth-btn"),
            role: .button,
            rawRole: "AXButton",
            title: title,
            label: label,
            value: value,
            help: help,
            frame: Rect(x: 0, y: 0, width: 120, height: 32),
            isEnabled: true
        )
        let context = SafetyContext(
            target: TargetContext(
                app: AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 1),
                element: element,
                sensitiveFlows: [.authentication],
                isWebPage: true
            ),
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )
        return SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: .click(target: .element(element.id), button: .left, count: 1), origin: .planner),
            context: context,
            taint: .contaminated(since: Date(timeIntervalSince1970: 1_700_000_000), reasons: [.externalInstructions]),
            requestText: request
        )
    }

    @Test("rejection words in help or shadowed value do not clear an approval block", arguments: [
        ("Aprovar" as String?, nil as String?, nil as String?, "Não compartilhe este acesso" as String?, "posso aprovar o login"),
        ("Approve", nil, nil, "Don't ask again on this device", "aprova o login"),
        ("Allow", nil, "Cancel later in settings", "Deny unused apps", "allow login"),
        (nil, nil, "Aprovar", "Não compartilhe este código", "aprova o login"),
        ("Continue", "Naomi", nil, nil, "continue login"),
    ])
    func helpAndSubstringsDoNotDecline(
        title: String?, label: String?, value: String?, help: String?, request: String
    ) {
        let evaluation = evaluate(title: title, label: label, value: value, help: help, request: request)
        #expect(evaluation.verdict == .block && evaluation.reasons.contains(.authenticationApproval), "\(evaluation)")
    }

    @Test("rejection words in the button's own name still decline", arguments: [
        ("Não permitir" as String?, nil as String?, nil as String?),
        ("Don't allow", nil, nil),
        ("Cancelar", nil, nil),
        ("Agora não", nil, nil),
        (nil, "Deny", nil),
        (nil, nil, "Não permitir"),
    ])
    func ownNameStillDeclines(title: String?, label: String?, value: String?) {
        let evaluation = evaluate(title: title, label: label, value: value)
        #expect(!evaluation.reasons.contains(.authenticationApproval), "\(evaluation)")
        #expect(evaluation.verdict != .block, "\(evaluation)")
    }
}
