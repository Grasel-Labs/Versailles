import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

/// An unidentified voice heard over external sound on Linux must not close a tab, window or app over
/// text the person has in the focused field.
@Suite("Wake on Linux: a filled field keeps its draft from an unidentified order")
struct LinuxVoiceDraftTests {
    private struct Apps: FastPathApplicationResolving {
        static let installed = ["notas": "Notas", "notes": "Notas", "safari": "Safari"]
        func resolveApplication(named name: String) -> FastPathApplication? {
            Self.installed[TextNormalizer.normalize(name)].map { FastPathApplication(displayName: $0, bundleID: "com.example." + $0) }
        }
        func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
        func isApplicationRunning(bundleID: String) -> Bool? { ["com.example.Notas", "com.example.Safari"].contains(bundleID) }
    }

    private static func writing(_ value: String?, in role: ElementRole = .textField, subrole: String? = nil,
                                called title: String = "Endereço de entrega", app: String = "com.example.Safari") -> AccessibilitySnapshot {
        let front = AppRef(bundleID: app, name: "App", pid: 1)
        let field = ScreenElement(id: ElementID(rawValue: "f"), role: role, rawRole: role == .textArea ? "AXTextArea" : "AXTextField",
                                  subrole: subrole, title: title, value: value,
                                  frame: Rect(x: 40, y: 200, width: 400, height: 30), isEnabled: true, isFocused: true, app: front)
        return AccessibilitySnapshot(app: front, windowTitle: "Cadastro", elements: [field], capturedAt: .distantPast, focusedElement: field.id)
    }

    /// The browser window in front, with its visible tab strip and, when asked, the focused field.
    private static func browser(_ tabs: [String], value: String? = "Rascunho de teste", field: Bool = true,
                                in role: ElementRole = .textField, subrole: String? = nil,
                                called title: String = "Endereço de entrega", app: String = "com.apple.Safari") -> AccessibilitySnapshot {
        let front = AppRef(bundleID: app, name: "Safari", pid: 1)
        var elements: [ScreenElement] = []
        func add(_ role: ElementRole, _ rawRole: String, _ name: String?, _ depth: Int, _ frame: Rect,
                 value: String? = nil, subrole: String? = nil, focused: Bool = false) {
            var element = ScreenElement(id: ElementID(rawValue: "e\(elements.count)"), role: role, rawRole: rawRole, subrole: subrole,
                                        title: name, value: value, frame: frame, isEnabled: true, isFocused: focused, app: front)
            element.depth = depth
            elements.append(element)
        }
        add(.window, "AXWindow", "Página inicial", 0, Rect(x: 0, y: 0, width: 1_200, height: 800))
        if !tabs.isEmpty {
            add(.group, "AXTabGroup", nil, 1, Rect(x: 0, y: 0, width: 1_200, height: 30))
            for (index, tab) in tabs.enumerated() {
                add(.tab, "AXRadioButton", tab, 2, Rect(x: Double(index) * 200, y: 0, width: 200, height: 30))
            }
        }
        var focused: ElementID?
        if field {
            let id = ElementID(rawValue: "e\(elements.count)")
            add(role, role == .textArea ? "AXTextArea" : "AXTextField", title, 1,
                Rect(x: 40, y: 200, width: 400, height: 30), value: value, subrole: subrole, focused: true)
            focused = id
        }
        return AccessibilitySnapshot(app: front, windowTitle: "Página inicial", elements: elements,
                                     capturedAt: .distantPast, focusedElement: focused)
    }

    private func isHere(_ said: String, _ measured: MeasuredVoice? = nil, on screen: AccessibilitySnapshot) async -> Bool {
        let apps = Apps()
        return await WindowsSessionAssembly.isItsTargetHere(said, measured: measured, fastPath: FastPathEngine(appResolver: apps),
                                                           applications: apps, reader: FakeAccessibilityReader(snapshots: [screen]),
                                                           locale: "pt-BR")
    }

    @Test("closing a tab, window or app waits while a field is filled", arguments: ["fecha a aba do banco", "fecha aquela aba do Clube de Xadrez", "fecha a janela", "fecha o Notas"])
    func closingWaitsForFilledField(said: String) async {
        for form in [Self.writing("Rascunho de teste"), Self.writing("Rascunho de teste", in: .textArea, called: "Mensagem"),
                     Self.writing("Rua", in: .comboBox)] {
            #expect(await !isHere(said, on: form), "\(said)")
        }
        #expect(await !isHere("fecha o Notas", on: Self.writing("Rascunho de teste", in: .textArea, app: "com.example.Notas")),
                "closing the app in front over its own draft")
    }

    @Test("a secure filled field is never closed over either",
          arguments: ["fecha a aba do banco", "fecha aquela aba do Clube de Xadrez"])
    func closingWaitsForSecureField(said: String) async {
        #expect(await !isHere(said, on: Self.writing("segredo de teste", subrole: "AXSecureTextField", called: "Senha")))
    }

    @Test("an empty field, a search field or no field does not stop a clear close", arguments: ["fecha a aba do banco", "fecha aquela aba do Clube de Xadrez", "fecha a janela", "fecha o Notas"])
    func clearClosesPass(said: String) async {
        #expect(await isHere(said, on: Self.writing("")))
        #expect(await isHere(said, on: Self.writing("receita de pão", called: "Pesquisar")))
        let bare = AccessibilitySnapshot(app: AppRef(bundleID: "com.example.Safari", name: "Safari", pid: 1), elements: [], capturedAt: .distantPast)
        #expect(await isHere(said, on: bare), "with the cursor in no field")
    }

    @Test("other commands over a filled field keep their own rules")
    func otherCommandsStayAsTheyWere() async {
        let form = Self.writing("Rascunho de teste")
        #expect(await isHere("pausa a música", on: form), "a media command opens or closes no page")
        #expect(await !isHere("abre o Notas", on: form), "bringing another app over a filled field already waited")
        #expect(await isHere("abre o Notas", on: Self.writing("")), "with nothing written yet")
        #expect(await isHere("abre o Notas", on: Self.writing("receita de pão", called: "Pesquisar")), "a search is typed over all the time")
    }

    @Test("a measured order does not close a visible tab over a focused draft",
          arguments: [MeasuredVoice.partly, .mixed], ["fecha a aba do Clube de Xadrez", "fecha a aba do Banco", "fecha aquela aba do Clube de Xadrez", "fecha aquela aba do Banco"])
    func measuredCloseOfVisibleTabWaitsForDraft(measured: MeasuredVoice, said: String) async {
        let tabs = ["Clube de xadrez", "Banco"]
        #expect(await !isHere(said, measured, on: Self.browser(tabs, value: "Rascunho de teste")))
        #expect(await !isHere(said, measured, on: Self.browser(tabs, value: "Rascunho de teste", in: .textArea, called: "Mensagem")))
        #expect(await isHere(said, measured, on: Self.browser(tabs, value: "")), "empty field")
        #expect(await isHere(said, measured, on: Self.browser(tabs, value: "receita de pão", called: "Pesquisar")), "search field")
        #expect(await isHere(said, measured, on: Self.browser(tabs, field: false)), "no focused field")
        #expect(await !isHere(said, measured, on: Self.browser(tabs, value: "segredo de teste", subrole: "AXSecureTextField", called: "Senha")),
                "secure field")
    }

    @Test("a measured order still needs the tab title in sight before the draft check",
          arguments: [MeasuredVoice.partly, .mixed], ["fecha a aba do Clube de Xadrez", "fecha a aba do Banco", "fecha aquela aba do Clube de Xadrez", "fecha aquela aba do Banco"])
    func measuredCloseStillChecksTabTitle(measured: MeasuredVoice, said: String) async {
        #expect(await !isHere(said, measured, on: Self.browser(["Receitas de pão"], value: "Rascunho de teste")))
        #expect(await !isHere(said, measured, on: Self.browser(["Receitas de pão"], value: "")))
        #expect(await !isHere(said, measured, on: Self.browser([], value: "")))
    }

    @Test("closing Notes over its own focused draft waits when the voice is measured partly")
    func measuredCloseOfNotesWaitsForDraft() async {
        let note: (String?) -> AccessibilitySnapshot = { value in
            Self.browser([], value: value, app: "com.example.Notas")
        }
        #expect(await !isHere("fecha o Notas", .partly, on: note("Rascunho de teste")))
        #expect(await !isHere("fecha o Notas", .partly, on: Self.browser([], value: "Rascunho de teste", in: .textArea, app: "com.example.Notas")))
        #expect(await isHere("fecha o Notas", .partly, on: note("")), "empty field")
        #expect(await isHere("fecha o Notas", .partly, on: Self.browser([], value: "receita de pão", called: "Pesquisar", app: "com.example.Notas")))
        #expect(await !isHere("fecha o Notas", .partly, on: Self.browser([], value: "segredo de teste", subrole: "AXSecureTextField", called: "Senha", app: "com.example.Notas")),
                "secure field")
        #expect(await !isHere("fecha o Notas", .mixed, on: note("")), "mixed still permits no non-tab close")
    }
}
