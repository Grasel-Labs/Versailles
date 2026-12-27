import Foundation
import Testing
@testable import VersaillesCore

/// "Copia isso", "go down" and "refresh the page" each waited for a model that had nothing to think about.
@Suite("Short orders of whoever called")
struct CalledOrderTests {
    private struct Apps: FastPathApplicationResolving {
        var front: String?
        private static let names = ["notes": "com.apple.Notes", "calculator": "com.apple.calculator", "safari": "com.apple.Safari"]
        func resolveApplication(named name: String) -> FastPathApplication? {
            Self.names[TextNormalizer.normalize(name)].map { FastPathApplication(displayName: name.capitalized, bundleID: $0) }
        }
        func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
        func frontBundleID() -> String? { front }
    }

    enum Place: CaseIterable { case page, field, files, list, secret, terminal, passwords }

    private static func element(_ id: String, _ role: ElementRole, _ rawRole: String, title: String? = nil, subrole: String? = nil, isFocused: Bool = false) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole, subrole: subrole, title: title,
                      frame: Rect(x: 10, y: 10, width: 90, height: 24), isFocused: isFocused, actions: role == .button ? ["AXPress"] : [])
    }

    private static func screen(_ place: Place, on system: HostSystem = .mac, buttons: [String] = []) -> AccessibilitySnapshot {
        let field = element("field", .textArea, "AXTextArea", isFocused: true), row = element("row", .row, "AXRow", title: "Relatório", isFocused: true)
        let (bundle, focused): (String, ScreenElement?) = switch place {
        case .page: ("com.google.Chrome", nil)
        case .field: ("com.apple.TextEdit", field)
        case .files: (system == .windows ? #"C:\Windows\explorer.exe"# : system == .linux ? "org.gnome.Nautilus" : "com.apple.finder", row)
        case .list: ("com.apple.mail", row)
        case .secret: ("com.google.Chrome", element("secret", .textField, "AXTextField", subrole: "AXSecureTextField", isFocused: true))
        case .terminal: (system == .windows ? #"C:\Windows\System32\cmd.exe"# : "com.apple.Terminal", field)
        case .passwords: ("com.1password.1password", field)
        }
        return AccessibilitySnapshot(
            app: AppRef(bundleID: bundle, name: "App", pid: 1), windowTitle: "Janela",
            elements: [focused].compactMap { $0 } + buttons.enumerated().map { element("b\($0.offset)", .button, "AXButton", title: $0.element) },
            capturedAt: Date(timeIntervalSince1970: 0), focusedElement: focused?.id)
    }

    private static func said(_ text: String, _ origin: RequestOrigin = .shortcut, isFinal: Bool = true, isJudged: Bool = false) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: isFinal, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test", origin: origin,
                          conversation: isJudged ? .silence : nil, soundWhileSaid: false, isJudgedRequest: isJudged)
    }

    private func decide(
        _ text: String, _ origin: RequestOrigin = .shortcut, isFinal: Bool = true, isJudged: Bool = false, on screen: AccessibilitySnapshot?, system: HostSystem = .mac
    ) -> FastPathDecision {
        FastPathEngine(appResolver: Apps(front: screen?.app.bundleID), system: system).evaluate(
            transcript: Self.said(text, origin, isFinal: isFinal, isJudged: isJudged), sessionOpen: true, snapshot: screen, lastActionLine: nil)
    }

    /// The keys of the clipboard, which are no decision of the grammar.
    private func keys(
        _ text: String, _ origin: RequestOrigin = .shortcut, isFinal: Bool = true, isJudged: Bool = false, on screen: AccessibilitySnapshot, system: HostSystem = .mac
    ) -> String? {
        FastPathEngine(system: system).clipboardOrder(Self.said(text, origin, isFinal: isFinal, isJudged: isJudged), on: screen).flatMap { try? $0.line }
    }

    private func button(_ text: String, _ origin: RequestOrigin = .shortcut, isFinal: Bool = true, isJudged: Bool = false) -> String? {
        FastPathEngine().buttonAsked(Self.said(text, origin, isFinal: isFinal, isJudged: isJudged))
    }

    private func lines(_ decision: FastPathDecision) -> [String] { decision.actions.compactMap { try? $0.line } }

    // MARK: - Copy, cut and paste

    static let copies = [
        "copia isso", "Copia isso.", "copie isso", "copia isto", "copia", "pode copiar isso", "você pode copiar isso?", "copia isso, por favor", "copia isso pra mim",
        "copia a seleção", "copia o que está selecionado", "copia o que eu selecionei", "copy this", "copy that", "Copy it.", "copy", "can you copy this?", "please copy this",
        "copy this for me", "copy the selection", "copy what's selected", "copy what I selected",
    ]
    static let textCopies = [
        "copia o texto", "copia esse texto", "copie este texto", "copia o trecho", "copia o texto selecionado", "copia esse trecho selecionado", "copy the text", "copy this text",
        "copy the selected text",
    ]

    @Test(arguments: copies)
    func whatIsSelectedIsCopied(_ text: String) {
        for place in [Place.page, .field, .files, .list] {
            #expect(keys(text, on: Self.screen(place)) == "press cmd+c", "\(text) \(place)")
            #expect(decide(text, on: Self.screen(place)).actions.isEmpty, "\(text): the gate is to judge it as a model's")
        }
        #expect(keys(text, on: Self.screen(.files, on: .windows), system: .windows) == "press cmd+c")
    }

    @Test(arguments: textCopies)
    func aSelectedTextIsCopiedButNoItemOfAList(_ text: String) {
        for place in [Place.page, .field] { #expect(keys(text, on: Self.screen(place)) == "press cmd+c", "\(text) \(place)") }
        for place in [Place.files, .list] { #expect(keys(text, on: Self.screen(place)) == nil, "\(text) \(place)") }
    }

    @Test(arguments: [
        "recorta isso", "recorte isso", "recorta", "recorta o texto", "recorta a seleção", "pode recortar isso", "cut this", "cut the text", "cut the selection", "cut",
        "can you cut this text?",
    ])
    func whatIsSelectedInAFieldIsCut(_ text: String) {
        #expect(keys(text, on: Self.screen(.field)) == "press cmd+x", "\(text)")
        for place in [Place.page, .files, .list] { #expect(keys(text, on: Self.screen(place)) == nil, "\(text) \(place)") }
    }

    @Test func onlyTheMacDoesNotCutAFile() {
        #expect(keys("recorta isso", on: Self.screen(.files, on: .linux), system: .linux) == "press cmd+x")
        #expect(keys("recorta isso", on: Self.screen(.files, on: .windows), system: .windows) == "press cmd+x")
        #expect(keys("recorta isso", on: Self.screen(.files)) == nil)
    }

    @Test(arguments: [
        "cola", "cola aqui", "Cole aqui.", "cola isso", "cola isso aqui", "cola o texto", "cola o texto aqui", "cola o que eu copiei", "pode colar aqui", "cola aqui, por favor",
        "cola aqui pra mim", "paste", "paste here", "Paste it.", "paste it here", "paste this here", "paste the text", "paste what I copied", "can you paste it here?",
        "can you paste it here for me?",
    ])
    func whatWasCopiedIsPastedWhereTheCursorIs(_ text: String) {
        for place in [Place.field, .files] { #expect(keys(text, on: Self.screen(place)) == "press cmd+v", "\(text) \(place)") }
        for place in [Place.page, .list] { #expect(keys(text, on: Self.screen(place)) == nil, "\(text): nothing says where it goes") }
    }

    @Test("What a request only starts with changes nothing", arguments: [
        ("agora copia isso", "press cmd+c"), ("now copy this", "press cmd+c"), ("okay so copy that", "press cmd+c"), ("agora pode recortar isso?", "press cmd+x"),
        ("now paste it here", "press cmd+v"), ("beleza, cola aqui", "press cmd+v"),
    ])
    func afterALeadWord(_ text: String, _ line: String) { #expect(keys(text, on: Self.screen(.field)) == line, "\(text)") }

    @Test(arguments: ["copia isso", "recorta isso", "cola aqui", "copy this", "cut this", "paste", "copy the text"])
    func neverInATerminalNorAroundAPassword(_ text: String) {
        for place in [Place.secret, .terminal, .passwords] { #expect(keys(text, on: Self.screen(place)) == nil, "\(text) \(place)") }
        #expect(keys(text, on: Self.screen(.terminal, on: .windows), system: .windows) == nil)
        #expect(decide(text, on: nil).actions.isEmpty, "with no screen, nobody knows")
    }

    @Test("Nor in the terminal inside another application", arguments: ["copia isso", "recorta isso", "cola aqui"])
    func neverInATerminalInsideAnother(_ text: String) {
        func screen(_ bundle: String, _ label: String?) -> AccessibilitySnapshot {
            var field = Self.element("field", .textArea, "AXTextArea", isFocused: true)
            field.label = label
            return AccessibilitySnapshot(app: AppRef(bundleID: bundle, name: "App", pid: 1), windowTitle: "Janela", elements: [field],
                                         capturedAt: Date(timeIntervalSince1970: 0), focusedElement: field.id)
        }
        for label in ["Terminal 1, zsh", "Terminal input", "Console"] { #expect(keys(text, on: screen("com.google.Chrome", label)) == nil, "\(text) \(label)") }
        #expect(keys(text, on: screen("com.google.Chrome", "Mensagem")) != nil)
        // Not every editor names its terminal, and there a cut with nothing selected takes the whole line.
        let isACopy = text == "copia isso"
        for editor in ["com.microsoft.VSCode", "com.jetbrains.intellij"] { #expect((keys(text, on: screen(editor, nil)) != nil) == isACopy, "\(text) \(editor)") }
        for editor in [#"C:\Programs\Microsoft VS Code\Code.exe"#, #"C:\Programs\Notepad++\notepad++.exe"#] {
            #expect(keys(text, on: screen(editor, nil), system: .windows) == nil, "\(text) \(editor)")
        }
        // There Ctrl+C ends what runs in the terminal beside the text, as on Windows.
        for editor in ["code", "com.visualstudio.code", "jetbrains-idea-ce", "org.gnome.Builder", "/usr/bin/geany"] {
            #expect(keys(text, on: screen(editor, nil), system: .linux) == nil, "\(text) \(editor)")
        }
        #expect(keys(text, on: screen("org.gnome.TextEditor", nil), system: .linux) != nil)
    }

    // MARK: - The page and the song

    @Test(arguments: [
        ("go down", -400.0), ("Go down.", -400), ("go down a bit", -400), ("go down a little", -400), ("go further down", -400), ("go down the page", -400), ("go down more", -400),
        ("please go down", -400), ("can you go down?", -400), ("go up", 400), ("go up a little bit", 400), ("go up the page", 400), ("now go up", 400),
    ])
    func thePageGoesDownAndUp(_ text: String, _ dy: Double) {
        for screen in [Self.screen(.page), Self.screen(.field), nil] {
            #expect(decide(text, on: screen).actions == [.scroll(target: .focused, dx: 0, dy: dy)], "\(text)")
        }
    }

    @Test(arguments: [
        "refresh the page", "refresh this page", "Refresh page.", "refresh", "refresh the tab", "reload this page", "reload", "refresh the website", "can you refresh the page?",
        "refresh the page for me", "recarrega", "recarrega essa página", "recarregue esta página", "recarrega a aba", "recarrega o site", "atualiza essa página", "atualize esta página",
        "atualiza a guia", "dá um refresh", "dá um refresh na página", "dá um F5", "dá refresh nessa aba",
    ])
    func thePageOfABrowserIsReadAgain(_ text: String) {
        #expect(lines(decide(text, on: Self.screen(.page))) == ["press cmd+r"], "\(text)")
        for place in [Place.list, .files, .field] { #expect(!lines(decide(text, on: Self.screen(place))).contains("press cmd+r"), "\(text) \(place): it answers a message there") }
    }

    @Test(arguments: [
        "volta a música", "Volte a música.", "volta essa música", "volta uma música", "volta uma faixa", "pode voltar a música", "go back a song", "go back one track",
        "go back to the previous song",
    ])
    func theSongBefore(_ text: String) {
        let decision = decide(text, on: Self.screen(.page))
        #expect(decision.route == .local && decision.intent == .media(.previous), "\(text)")
    }

    @Test func onlyTheMusicIsBroughtBack() {
        func brings(_ text: String) -> Bool {
            let now = Date(timeIntervalSince1970: 0)
            return FastPathEngine().bringsTheMusicBack(
                Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test", origin: .shortcut))
        }
        for text in ["volta a música", "Volte a música, por favor.", "pode voltar a música", "volta a música pra mim", "beleza, volta a música", "agora volta a música"] { #expect(brings(text), "\(text)") }
        for text in ["volta uma música", "música anterior", "go back a song", "volta a página", "volta a música?"] { #expect(!brings(text), "\(text)") }
    }

    // MARK: - For me

    @Test(arguments: [
        ("aumenta o volume pra mim", ScreenIntent.volume(steps: 2)), ("abaixa o som para mim", .volume(steps: -2)), ("turn the volume up for me", .volume(steps: 2)),
        ("mute the sound for me", .mute), ("pausa a música pra mim", .media(.pause)), ("pause the video for me", .media(.pause)),
        ("coloca em tela cheia pra mim", .fullScreen(enter: true)),
    ])
    func whomItIsForChangesNothing(_ text: String, _ intent: ScreenIntent) {
        #expect(decide(text, on: Self.screen(.page)).intent == intent, "\(text)")
    }

    @Test(arguments: [
        ("atualiza a página pra mim", "press cmd+r"), ("fecha a aba pra mim", "press cmd+w"), ("seleciona tudo pra mim", "press cmd+a"), ("reload the page for me", "press cmd+r"),
        ("minimiza a janela pra mim", "press cmd+m"),
    ])
    func norDoesItForTheKeys(_ text: String, _ line: String) {
        #expect(lines(decide(text, on: Self.screen(.page))) == [line], "\(text)")
    }

    @Test(arguments: [
        "passa a música pra mim", "passa o vídeo pra mim", "manda isso pra mim", "repete isso pra mim", "volta pra mim", "liga pra mim", "pass the song for me",
        "send this for me", "repeat that for me", "come back for me", "traz a próxima pra mim", "agora passa a música pra mim", "pode passar a música pra mim",
    ])
    func whatIsHandedToMeIsAnotherThing(_ text: String) {
        let decision = decide(text, on: Self.screen(.page))
        #expect(decision.actions.isEmpty && decision.intent == nil, "\(text): \(decision.actions) \(String(describing: decision.intent))")
    }

    // MARK: - Names

    @Test(arguments: [("open up Notes", "Notes"), ("open up Notes please", "Notes"), ("open up the Calculator", "Calculator"), ("can you open up Safari?", "Safari"), ("open up Notes for me", "Notes")])
    func openUpIsToOpen(_ text: String, _ app: String) throws {
        #expect(lines(decide(text, on: Self.screen(.page))) == [try Action.openApplication(name: app).line], "\(text)")
    }

    @Test(arguments: [
        ("click the button Send", "send"), ("click the Send button", "send"), ("click on the button Send", "send"), ("click on the Send button", "send"),
        ("clica no botão Enviar", "enviar"), ("clique no botão Enviar", "enviar"), ("click the Next button", "next"), ("click the button 2", "2"),
        ("click the Buy Now button", "buy now"), ("can you click the Send button?", "send"), ("now click the Send button please", "send"),
    ])
    func aButtonByItsName(_ text: String, _ name: String) { #expect(button(text) == name, "\(text)") }

    @Test(arguments: [
        "click the first button", "click the last button", "click the 2 button", "click the button", "clica no botão", "click Send", "click the button of the form da página",
        "clica no botão de enviar a proposta", "click send button and wait", "click the Send button?", "click the \"Send\" button", "how do I click the Send button",
        "don't click the Send button", "he said click the Send button",
    ])
    func aButtonThatIsOnlyDescribed(_ text: String) { #expect(button(text) == nil, "\(text)") }

    /// Nothing here is one of the short orders, whoever says it and wherever it is said.
    static let lookalikes = [
        // Asked about, not asked for.
        "como eu copio isso?", "como copiar isso?", "como faço pra copiar isso", "copia isso?", "o que é copiar?", "dá pra copiar isso?", "eu copiei isso?", "você copiou isso?",
        "por que não consigo copiar isso", "onde eu colo isso?", "posso colar aqui?", "o que acontece se eu colar aqui", "qual é o atalho pra copiar", "como recorta isso?",
        "how do I copy this?", "how do I paste here", "copy that?", "did you copy that?", "what does copy that mean", "can I copy this?", "why can't I copy this", "where do I paste this?",
        "what happens if I refresh the page?", "how do I refresh the page", "should I refresh the page?", "did you refresh the page?", "why did the page refresh", "how do I go down?",
        "como eu volto a música?", "como atualiza a página?", "o que é dar um F5?",
        // Denied.
        "não copia isso", "não cola aqui", "não recorta isso", "copia isso não", "não atualiza a página", "não volta a música", "don't copy that", "don't paste it here", "do not refresh the page",
        "don't go down", "never copy this",
        // Quoted, or words to write.
        "escreve copia isso", "digita cola aqui", "write copy that", "type paste here", "anota copia isso", "o que significa \"copy that\"", "\"copia isso\"", "copy \"this\"", "copia “o texto”",
        "ele disse copia isso", "she said copy that", "the sign says go down", "a mensagem diz cola aqui", "pesquisa copia isso", "search for go down",
        // More was asked: what, where to, for whom.
        "copia isso pro João", "copia isso e manda pra Ana", "copia o título", "copia o texto do e-mail", "copia o texto da imagem", "copia o link", "copia a tabela", "copia essa pasta",
        "copia o parágrafo", "copia o primeiro parágrafo", "copia tudo", "copia isso na nota", "copia o arquivo", "copia o e-mail da Ana", "copia o texto em negrito", "copia esse texto traduzido",
        "copia a senha", "copia o código que chegou", "copia o número do pedido", "copia o endereço", "copia isso em outra janela", "copia o estilo dele",
        "copy this to Notes", "copy that into an email", "copy the title", "copy the link", "copy the whole page", "copy the text from the image", "copy the first paragraph", "copy the file",
        "copy this folder", "copy the password", "copy the address", "copy everything", "copy John on this", "copy the table", "copy that style", "copy this text and translate it", "copy me on it",
        "cola isso no Notas", "cola na nota", "cola no e-mail do João", "cola na segunda linha", "cola sem formatação", "cola aqui embaixo do título", "cola o link", "cola a imagem", "cola tudo",
        "cola isso e envia", "cola quente", "cola de sapateiro", "cola o texto no final", "cola o último item copiado",
        "paste it into Notes", "paste the link", "paste without formatting", "paste it at the end", "paste it and send", "paste the image", "paste this in the terminal", "paste it below the title",
        "paste the second item", "paste John's address",
        "recorta a imagem", "recorta o vídeo", "recorta o primeiro parágrafo", "recorta esse pedaço do áudio", "recorta isso e cola embaixo", "recorta a foto em quadrado",
        "cut the video", "cut it", "cut that", "cut it out", "cut the first paragraph", "cut the audio at 2 minutes", "cut the crap", "cut here", "cut my hair", "cut the image in half",
        // Other ways down, other things to refresh, other ways back.
        "go down the street", "go down to the comments", "go down two lines", "go down to the second paragraph", "go down in history", "go down with the ship", "go down a floor", "go downstairs",
        "go up the stairs", "go up to the title", "go up a level", "go up one folder", "go up against them", "going down", "go down the list of names", "go up or down",
        "refresh my memory", "refresh the data", "refresh the table", "refresh the feed", "refresh the list of orders", "refresh every page", "refresh the page every minute",
        "refresh the page until it is there", "refresh the page and click Send", "reload the game", "reload the app", "refresh the token", "a refreshing drink",
        "atualiza", "atualiza o app", "atualiza a planilha", "atualiza o sistema", "atualiza os dados da página", "atualiza a página da empresa", "atualiza o texto da página", "atualiza o site",
        "recarrega o celular", "recarrega a bateria", "recarrega o cartão", "recarrega a página a cada minuto", "dá um refresh na planilha", "dá um F5 no projeto", "dá um jeito",
        "volta a música do começo", "volta a música um pouco", "volta umas três músicas", "volta a música que tocou ontem", "volta as músicas", "volta o vídeo", "volta a música pra Ana",
        "volta a tocar a música", "volta a aula", "volta a música dez segundos", "go back two songs", "go back to the song I liked", "go back to the chorus", "go back a page of songs",
        "go back to the previous owner", "volta à música do show",
        // Words that are a courtesy in one language and a thing in the other.
        "copy this logo", "cut this logo", "copy that logo", "copia esse logo", "paste it here for me?", "\"paste it here for me\"", "aumenta o volume pra mim?", "open up Notes?",
        "\"go down\"", "refresh?", "\"open up Notes\"", "volta a música?",
        "open up about it", "open up to me", "open up a bank account", "open up the conversation with Ana", "open up a bit more space", "open up your heart",
    ]

    @Test func thereAreEnoughOfThem() {
        #expect(Set(Self.lookalikes).count == Self.lookalikes.count && Self.lookalikes.count >= 150, "\(Self.lookalikes.count)")
    }

    @Test(arguments: lookalikes)
    func whatOnlyResemblesThemIsNotDoneHere(_ text: String) {
        let ofThese: Set<String> = ["press cmd+c", "press cmd+x", "press cmd+v", "press cmd+r"]
        for place in [Place.page, .field, .files, .list] {
            for origin in [RequestOrigin.shortcut, .typed, .openMicrophone] {
                let decision = decide(text, origin, on: Self.screen(place))
                let scrolls = decision.actions.contains { if case .scroll = $0 { true } else { false } }
                let opens = decision.actions.contains { if case .openApplication = $0 { true } else { false } }
                #expect(keys(text, origin, on: Self.screen(place)) == nil, "\(text) \(place) \(origin)")
                #expect(ofThese.isDisjoint(with: lines(decision)) && !scrolls && !opens && decision.intent != .media(.previous) && decision.intent != .media(.play),
                        "\(text) \(place) \(origin): \(lines(decision)) \(String(describing: decision.intent))")
            }
        }
    }

    // MARK: - Who said it

    static let ofTheClipboard = ["copia isso", "copy that", "cola aqui", "paste it here", "recorta isso"]
    static let short = ["go down", "go up a bit", "refresh", "volta a música", "go back a song", "aumenta o volume pra mim", "open up Notes"]

    /// Also when the microphone judged them a request: "cola aqui" is said to somebody at the same desk.
    @Test(arguments: ofTheClipboard + short, [false, true])
    func whatWasOnlyOverheardGoesOnAsBefore(_ text: String, _ isJudged: Bool) {
        for place in Place.allCases {
            let heard = decide(text, .openMicrophone, isJudged: isJudged, on: Self.screen(place))
            #expect(heard.actions.isEmpty && heard.intent == nil, "\(text) \(place)")
            #expect(keys(text, .openMicrophone, isJudged: isJudged, on: Self.screen(place)) == nil, "\(text) \(place)")
        }
        #expect(button("click the Send button", .openMicrophone, isJudged: isJudged) == nil)
    }

    @Test func callingByNameIsEnough() {
        for text in Self.short {
            let decision = decide("Versailles, " + text, .openMicrophone, on: Self.screen(.page))
            #expect(!decision.actions.isEmpty || decision.intent != nil, "\(text)")
        }
        for text in Self.ofTheClipboard { #expect(keys("Versailles, " + text, .openMicrophone, on: Self.screen(.field)) != nil, "\(text)") }
        #expect(button("Versailles, click the Send button", .openMicrophone) == "send")
    }

    @Test func aRequestStillBeingSaidWaits() {
        for text in Self.short {
            let decision = decide(text, isFinal: false, on: Self.screen(.page))
            #expect(decision.actions.isEmpty && decision.intent == nil, "\(text)")
        }
        for text in Self.ofTheClipboard { #expect(keys(text, isFinal: false, on: Self.screen(.field)) == nil, "\(text)") }
        #expect(button("click the Send button", isFinal: false) == nil)
    }
}
