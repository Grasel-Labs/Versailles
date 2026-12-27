import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// The model was asked and said it is done, over a calculator whose display shows another number than the one of the sum (#826).
@Suite("The display has the last word on a sum", .timeLimit(.minutes(5)))
struct CalculatorEndTests {
    private static let request = "abre o app Calculadora e faz 12 vezes 8"
    private static let failed = appText("A conta não deu certo: o visor não mostra o resultado de 12 × 8.",
                                        "The sum did not come out: the display does not show the result of 12 × 8.")

    /// The display shows what the last text typed comes to: only "12*8=" gives 96.
    private static func calculator(wrong: String) -> @Sendable (AppRef, [Action]) -> AccessibilitySnapshot {
        { app, done in
            let typed = done.compactMap { if case let .typeText(text, _) = $0 { text } else { nil } }.last
            return MacInFront.calculator(app, done.filter { if case .typeText = $0 { true } else { false } },
                                         result: typed == "12*8=" ? "96" : wrong, before: typed == nil ? "0" : wrong)
        }
    }

    @Test("Another number twice: the person hears it did not come out, and never that it is done", arguments: [
        ("abre o app Calculadora e faz 12 vezes 8", "type \"8*20=\"", "160"), ("abre o app Calculadora e faz 12 vezes 8, quanto dá?", "type \"8*8=\"", "64"),
        // Never closed: the display still shows nothing of it.
        ("abre o app Calculadora e faz 12 vezes 8", "type \"12*8\"", "0"),
    ])
    func stillWrong(_ request: String, _ answer: String, _ shown: String) async {
        let run = await MacInFront(answers: [answer, "done", "done"], show: Self.calculator(wrong: shown)).run(request)
        #expect(run.calls == 3, "\(run.log)")
        #expect(run.errors.contains(Self.failed), "\(run.errors)")
        #expect(run.log.contains { $0.contains("end doubted reason=wrong-sum") || $0.contains("done doubted reason=wrong-sum") }, "\(run.log)")
    }

    @Test("A number told that is not the one on the display is not said", arguments: ["answer \"96\"", "answer \"O resultado é 96.\""])
    func toldOverAnotherNumber(_ answer: String) async {
        let run = await MacInFront(answers: ["type \"8*20=\"", answer, answer], show: Self.calculator(wrong: "160")).run(Self.request + " e me diz o resultado")
        #expect(run.errors.contains(Self.failed), "\(run.errors) \(run.log)")
        #expect(!run.said.contains { $0.contains("96") }, "\(run.said)")
    }

    @Test func typedWholeInTheNewRoundItIsDone() async {
        let run = await MacInFront(answers: ["type \"8*20=\"", "done", "press escape\ntype \"12*8=\"\ndone", "done"], show: Self.calculator(wrong: "160"))
            .run(Self.request)
        #expect(run.typed == ["8*20=", "12*8="])
        #expect(run.errors.isEmpty, "\(run.errors)")
    }

    @Test("No sum in the request, or a display that cannot be read: as before", arguments: [
        ("abre o app Calculadora e faz a conta de luz", "160"), ("abre o app Calculadora e faz 12 vezes 8", "Erro"),
        ("abre o app Calculadora e faz 10 dividido por 3", "160"),
    ])
    func asBefore(_ request: String, _ shown: String) async {
        let run = await MacInFront(answers: ["type \"8*20=\"", "done", "done"], show: Self.calculator(wrong: shown)).run(request)
        #expect(run.calls == 2, "\(run.log)")
        #expect(run.errors.isEmpty, "\(run.errors)")
    }

    /// The old sum goes away with the first key and every number after it changes: the log tells what the model wrote and what was pressed.
    @Test func theLogKeepsTheNumberTheModelWrote() async {
        let show: @Sendable (AppRef, [Action]) -> AccessibilitySnapshot = { app, done in
            let isPressed = done.contains { if case .click = $0 { true } else { false } }
            var elements = isPressed ? [] : [MacInFront.element("e1", .staticText, "AXStaticText", "18×4", at: Rect(x: 0, y: 0, width: 200, height: 20), app: app)]
            let first = elements.count
            elements.append(MacInFront.element("e\(first + 1)", .staticText, "AXStaticText", isPressed ? "8" : "72",
                                               at: Rect(x: 0, y: 30, width: 200, height: 40), app: app))
            for (column, key) in ["8", "Multiplicar"].enumerated() {
                elements.append(MacInFront.element("e\(first + 2 + column)", .button, "AXButton", key,
                                                   at: Rect(x: Double(column) * 50, y: 100, width: 40, height: 40), app: app))
            }
            return MacInFront.screen(app, app.name, elements)
        }
        let run = await MacInFront(answers: ["click @e3\nclick @e4\ndone", "done"], show: show).run("abre o app Calculadora e aperta 8 e vezes")
        #expect(run.log.contains { $0.hasSuffix("its target did not change @e4 -> @e3") }, "\(run.log)")
    }

    // MARK: The display by its value

    private static func shows(_ display: String, expression: String? = nil, history: [String] = []) -> AccessibilitySnapshot {
        let calculator = AppRef(bundleID: "com.apple.calculator", name: "Calculadora", pid: 5)
        func element(_ id: String, _ role: ElementRole, _ value: String?, parent: String? = nil) -> ScreenElement {
            ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: role.rawValue, value: value,
                          frame: Rect(x: 0, y: 0, width: 100, height: 20), parent: parent.map(ElementID.init(rawValue:)), app: calculator)
        }
        var elements = [element("w", .window, nil)]
        if let expression { elements.append(element("x", .staticText, expression, parent: "w")) }
        elements.append(element("d", .staticText, display, parent: "w"))
        elements.append(element("h", .list, nil, parent: "w"))
        for (index, line) in history.enumerated() {
            elements.append(element("r\(index)", .row, nil, parent: "h"))
            elements.append(element("t\(index)", .staticText, line, parent: "r\(index)"))
        }
        var screen = LoopTestFixtures.snapshot(elements: elements, focused: nil)
        screen.app = calculator
        return screen
    }

    private static func isDoubted(_ sum: String, _ screen: AccessibilitySnapshot) -> Bool {
        EndCheck.Watch(request: "abre a calculadora e faz \(sum)", copiesBefore: nil, system: .mac, locale: "pt-BR").wrongSum(on: screen) != nil
    }

    @Test("The right number, however the display writes it, is not doubted", arguments: [
        ("12 vezes 8", "96"), ("12 vezes 8", "= 96"), ("12 vezes 8", "A exibição é 96"), ("12 vezes 8", "\u{200E}96"),
        ("9 dividido por 2", "4,5"), ("9 dividido por 2", "4,50"), ("9 dividido por 2", "4.50"), ("3 menos 6", "-3"), ("3 menos 6", "− 3"),
        ("3 menos 6", "\u{200E}−3"), ("1000 vezes 5", "5000"), ("1000 vezes 5", "5.000"), ("1000 vezes 5", "5,000.00"), ("1000 vezes 5", "5 000"),
        ("123456 vezes 10000", "1,23456E9"), ("123456 vezes 10000", "1.23456e9"), ("12 vezes 8", "9,6E1"),
    ])
    func rightDisplay(sum: String, display: String) {
        #expect(!Self.isDoubted(sum, Self.shows(display, expression: "12×8", history: ["7×8", "56"])))
    }

    @Test("Another number is doubted, whatever the history and the sum being written hold", arguments: [
        ("12 vezes 8", "97"), ("12 vezes 8", "9,6"), ("9 dividido por 2", "4,6"), ("9 dividido por 2", "45"), ("3 menos 6", "3"), ("1000 vezes 5", "500"),
    ])
    func anotherNumber(sum: String, display: String) {
        #expect(Self.isDoubted(sum, Self.shows(display, expression: "12+8", history: ["12×8", "96", "4,5", "-3", "5000"])))
    }
}
