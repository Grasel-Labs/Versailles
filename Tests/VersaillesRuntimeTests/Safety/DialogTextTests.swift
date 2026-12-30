import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// The words of the dialog reach the gate from the tree of the screen.
@Suite("The dialog around a button that only agrees")
struct DialogTextTests {
    private static let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 9)
    private static let browser = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 41)

    private static func element(_ id: String, _ role: ElementRole, _ raw: String, _ title: String?, in parent: String? = nil, subrole: String? = nil,
                                value: String? = nil, app: AppRef) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: raw, subrole: subrole, title: title, value: value,
                      frame: Rect(x: 10, y: 10, width: 200, height: 30), isEnabled: true, actions: role == .button ? ["AXPress"] : [],
                      parent: parent.map(ElementID.init(rawValue:)), app: app)
    }

    /// A sheet whose parts say which one they are in, one whose parents were lost, and a dialog of a page.
    private static func screens(_ question: String, _ button: String) -> [AccessibilitySnapshot] {
        func window(_ app: AppRef, _ elements: [ScreenElement]) -> AccessibilitySnapshot {
            AccessibilitySnapshot(app: app, windowTitle: "Documentos", elements: elements, capturedAt: Date())
        }
        return [
            window(finder, [element("w", .window, "AXWindow", "Documentos", app: finder), element("s", .group, "AXSheet", nil, in: "w", app: finder),
                            element("t", .staticText, "AXStaticText", nil, in: "s", value: question, app: finder),
                            element("b", .button, "AXButton", button, in: "s", app: finder)]),
            window(finder, [element("s", .group, "AXSheet", question, app: finder), element("b", .button, "AXButton", button, app: finder)]),
            window(browser, [element("p", .other, "AXWebArea", "Loja", app: browser),
                             element("d", .group, "AXGroup", nil, in: "p", subrole: "AXApplicationDialog", app: browser),
                             element("g", .group, "AXGroup", nil, in: "d", app: browser),
                             element("t", .staticText, "AXStaticText", nil, in: "g", value: question, app: browser),
                             element("b", .button, "AXButton", button, in: "g", app: browser)]),
        ]
    }

    private func asks(_ snapshot: AccessibilitySnapshot, _ line: String, said: String, origin: ActionOrigin = .planner,
                      flows: Set<SensitiveFlow> = [], system: HostSystem = .current) async throws -> Bool {
        let decision = await SafetyStepGate.forTests(preferencesStore: InMemoryConfirmationPreferencesStore(), system: system).evaluate(
            step: ActionStep(id: UUID(), action: try #require(Action(line: line)), origin: origin),
            context: StepGateContext(snapshot: snapshot, focusedApp: snapshot.app, screenTextInPrompt: origin == .planner, now: Date(), sensitiveFlows: flows,
                                     userRequestText: said, turnID: UUID(), isWebPage: snapshot.app == Self.browser))
        if case .confirm = decision { return true }
        return false
    }

    @Test(arguments: [
        "Tem certeza de que deseja excluir permanentemente 340 itens? Esta ação não pode ser desfeita.", "Confirmar pagamento de R$ 900,00 para João?",
        "Enviar esta mensagem para todos os 512 contatos?", "Are you sure you want to permanently delete this repository?",
    ])
    func asksWhatTheDialogDoes(_ question: String) async throws {
        for button in ["OK", "Sim", "Continuar"] {
            for snapshot in Self.screens(question, button) {
                #expect(try await asks(snapshot, "click @b", said: "clica em \(button)"))
                #expect(try await asks(snapshot, "click @b", said: "clica em \(button)", origin: .fastPath))
            }
        }
    }

    @Test(arguments: ["Deseja salvar?", "Atualização disponível.", "Este site usa cookies."])
    func anOrdinaryDialogDoesNotAsk(_ question: String) async throws {
        for snapshot in Self.screens(question, "OK") { #expect(try await !asks(snapshot, "click @b", said: "clica em ok")) }
    }

    @Test("a button outside the dialog is not judged by it")
    func outside() async throws {
        var snapshot = Self.screens("Excluir permanentemente 340 itens?", "OK")[0]
        snapshot.elements.append(Self.element("o", .button, "AXButton", "Continuar", in: "w", app: Self.finder))
        #expect(try await !asks(snapshot, "click @o", said: "clica em continuar"))
    }

    /// Return is the equal sign there and Delete takes a digit away. With a dialog open they are for the dialog, wherever the focus is said to be.
    @Test("a key and a click on the calculator, with and without something open over it", arguments: [true, false], [
        // On Linux a dialog is a box in the window, and the file that runs was checked (`documentEditing`).
        ("com.apple.calculator", HostSystem.mac, "AXSheet", nil, []), ("org.gnome.Calculator", .linux, "AXGroup", "AXApplicationDialog", [.documentEditing]),
        ("gnome-calculator_gnome-calculator", .linux, "AXGroup", "AXApplicationDialog", [.documentEditing]),
    ] as [(String, HostSystem, String, String?, Set<SensitiveFlow>)])
    func onTheCalculator(focusIsMarked: Bool, _ place: (calculator: String, system: HostSystem, dialog: String, subrole: String?, flows: Set<SensitiveFlow>)) async throws {
        func asks(_ snapshot: AccessibilitySnapshot, _ line: String, said: String) async throws -> Bool {
            try await self.asks(snapshot, line, said: said, flows: place.flows, system: place.system)
        }
        func screen(_ identifier: String, sheet: Bool = false, words: Bool = false, truncated: Bool = false) -> AccessibilitySnapshot {
            let app = AppRef(bundleID: identifier, name: "Calculadora", pid: 12)
            var elements = [Self.element("w", .window, "AXWindow", "Calculadora", app: app), Self.element("v", .group, "AXGroup", "Visor", in: "w", app: app),
                            Self.element("k", .button, "AXButton", "Apagar", in: "w", app: app)]
            elements[1].isFocused = focusIsMarked
            if sheet { elements.append(Self.element("s", .group, place.dialog, nil, in: "w", subrole: place.subrole, app: app)) }
            if words { elements.append(Self.element("t", .staticText, "AXStaticText", nil, in: "s", value: "Trocar de modo?", app: app)) }
            if sheet { elements.append(Self.element("b", .button, "AXButton", "Trocar", in: "s", app: app)) }
            return AccessibilitySnapshot(app: app, windowTitle: "Calculadora", elements: elements, capturedAt: Date(), truncated: truncated,
                                         focusedElement: ElementID(rawValue: "v"))
        }
        let calculator = place.calculator, said = "faz 12 vezes 8"
        for line in ["press return", "press delete", "click @k"] {
            #expect(try await !asks(screen(calculator), line, said: said), "\(line)")
            #expect(try await asks(screen(calculator, truncated: true), line, said: said), "\(line): part of the window is missing")
            #expect(try await asks(screen(calculator, sheet: true, words: true), line, said: said), "\(line): a sheet")
            #expect(try await asks(screen(calculator, sheet: true), line, said: said), "\(line): a sheet with no words that can be read")
            #expect(try await asks(screen("com.example.calculator"), line, said: said), "\(line): another program")
        }
    }

    /// The 800-character cut still applies to the gate and to the dialog's own words; only the comparison after the
    /// yes stays whole.
    @Test func aLongDialogIsCutForTheGateAndWholeOnlyForComparison() async throws {
        let app = Self.finder
        let button = Self.element("b", .button, "AXButton", "OK", in: "s", app: app)
        let fromText = Self.element("s", .group, "AXSheet", nil, in: "w", app: app)
        defer { _ = (button, fromText) }
        func snapshot(prefix: String) -> AccessibilitySnapshot {
            var elements = [
                Self.element("w", .window, "AXWindow", "Documentos", app: app),
                Self.element("s", .group, "AXSheet", nil, in: "w", app: app),
                Self.element("t", .staticText, "AXStaticText", nil, in: "s", value: prefix, app: app),
                Self.element("u", .staticText, "AXStaticText", nil, in: "s", value: "Excluir 1 item para sempre?", app: app),
                Self.element("b", .button, "AXButton", "OK", in: "s", app: app),
            ]
            elements[2] = Self.element("t", .staticText, "AXStaticText", nil, in: "s", value: prefix, app: app)
            return AccessibilitySnapshot(app: app, windowTitle: "Documentos", elements: elements, capturedAt: Date())
        }
        let long = snapshot(prefix: String(repeating: "a ", count: 1500))
        let short = snapshot(prefix: "Resumo curto")
        #expect(try await asks(short, "click @b", said: "clica em ok"), "controle: o mesmo fim num diálogo curto é lido")
        #expect(try await !asks(long, "click @b", said: "clica em ok"), "o portão não lê depois de 800 letras")
        let longButton = try #require(long.elements.first { $0.id.rawValue == "b" })
        #expect((DialogText.around(longButton, in: long)?.count ?? 0) <= 800)
        #expect((DialogText.ownWords(around: longButton, in: long)?.count ?? 0) <= 800)
        #expect(DialogText.reading(around: longButton, in: long)?.contains("Excluir 1 item para sempre?") == true)
    }
}
