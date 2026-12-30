import Foundation
import Testing
@testable import VersaillesCore

/// Questions that protected nobody: about a sound, a window, a line more in a text, a field to be emptied, a copy that was asked for. Beside
/// each one is the step that looks alike and still asks, and with the Mac playing something nothing is any easier.
private enum Room {
    static let now = Date(timeIntervalSince1970: 1_700_000_000)
    static let id = ElementID(rawValue: "e1")
    static let click = Action.click(target: .element(id), button: .left, count: 1)
    static let near: [RequestSpeaker] = [.person, .caller, .anyone]

    static func app(_ id: String, _ name: String = "App") -> AppRef { AppRef(bundleID: id, name: name, pid: 1) }
    static let notes = app("com.apple.Notes", "Notas"), finder = app("com.apple.finder", "Finder"), mail = app("com.apple.mail", "Mail")
    static let safari = app("com.apple.Safari", "Safari"), chrome = app("com.google.Chrome", "Chrome"), word = app("com.microsoft.Word", "Word")
    static let calendar = app("com.apple.iCal", "Calendário"), reminders = app("com.apple.reminders", "Lembretes"), shop = app("com.example.loja", "Loja")

    static func element(_ name: String?, _ role: ElementRole = .textArea, in app: AppRef, value: String? = nil) -> ScreenElement {
        ScreenElement(id: id, role: role, rawRole: "AX", title: name, value: value, frame: Rect(x: 10, y: 10, width: 300, height: 200), isFocused: true,
                      actions: ["AXPress"], app: app)
    }

    static func key(_ line: String) throws -> Action { try #require(Action(line: "press \(line)") as Action?) }

    static func verdict(
        _ action: Action, on element: ScreenElement?, in app: AppRef, by speaker: RequestSpeaker, said: String? = nil, page: Bool = false,
        clipboard: ClipboardAssessment? = nil, injection: Double? = nil, origin: ActionOrigin = .planner,
        step mark: (inout ActionStep) -> Void = { _ in }, target change: (inout TargetContext) -> Void = { _ in }
    ) -> SafetyVerdictKind {
        var target = TargetContext(app: app, element: element, isWebPage: page), step = ActionStep(id: UUID(), action: action, origin: origin)
        target.system = .mac
        change(&target)
        mark(&step)
        return SafetyGate().evaluate(
            step: step, context: SafetyContext(target: target, clipboard: clipboard, injectionProbability: injection, now: now),
            taint: .contaminated(since: now, reasons: [.externalInstructions]), asksBefore: [.deletePermanently, .passwordManagersAndInstallers],
            requestText: said, speaker: speaker).verdict
    }
}

@Suite("A slider that only changes what is seen or heard does not ask")
struct OrdinarySliderTests {
    private static func slider(_ name: String?, value: String? = "40", isEnabled: Bool = true) -> ScreenElement {
        var slider = Room.element(name, .slider, in: Room.safari, value: value)
        slider.isEnabled = isEnabled
        return slider
    }

    @Test(arguments: ["Brilho", "Zoom", "Volume", "Contraste", "Opacidade do pincel", "Volume de entrada", "Brightness", "Playback speed", "Position", "Tamanho dos ícones"])
    func ordinary(name: String) {
        #expect(OrdinarySlider.isOne(Self.slider(name), beside: []))
        #expect(OrdinarySlider.isOne(Self.slider(nil), beside: [name]), "with its name beside it")
        #expect(!OrdinarySlider.isOne(Self.slider(name), beside: ["Total: R$ 80,00"]), "with an amount beside it")
        #expect(!OrdinarySlider.isOne(Self.slider(name, value: "R$ 40"), beside: []))
        #expect(!OrdinarySlider.isOne(Self.slider(name, isEnabled: false), beside: []))
    }

    @Test("what is deleted, who may see or enter, and money that goes out", arguments: [
        "Excluir mensagens após", "Apagar histórico depois de", "Manter mensagens por", "Delete messages after", "Auto-delete after", "Keep history for", "Privacidade", "Privacy level",
        "Nível de segurança", "Security", "Permissões", "Compartilhamento", "Sharing", "Bloqueio automático", "Auto-lock", "Transferência", "Saque", "Withdraw", "Deposit", "Aporte", "Resgate",
    ])
    func lasting(name: String) {
        #expect(!OrdinarySlider.isOne(Self.slider(name), beside: []))
        #expect(!OrdinarySlider.isOne(Self.slider(nil), beside: [name]))
    }

    @Test("money, how many, age, value and limit", arguments: [
        "Preço máximo", "Price range", "Valor do lance", "Amount", "Quantidade", "Quantity", "Parcelas", "Volume de vendas", "Sales volume", "Budget", "Idade", "Age",
        "Ingressos", "Guests", "Tempo de entrega", "Volume máximo permitido", "Limite de gastos", "Value", "Down payment", "Slider", "Controle deslizante",
        "Botão deslizante", "",
    ])
    func others(name: String) {
        #expect(!OrdinarySlider.isOne(Self.slider(name), beside: []))
        #expect(!OrdinarySlider.isOne(Self.slider(nil), beside: [name]))
    }

    @Test("somebody near moves it; it is another matter in a purchase and in the settings", arguments: ["AXIncrement", "AXDecrement"])
    func theGate(name: String) {
        let move = Action.performElementAction(Room.id, name: name), light = Self.slider("Brilho"), settings = Room.app("com.apple.systempreferences", "Ajustes")
        for speaker in Room.near {
            #expect(Room.verdict(move, on: light, in: Room.safari, by: speaker, page: true, target: { $0.surroundings.isOrdinarySlider = true }) == .allow, "\(speaker)")
            #expect(Room.verdict(move, on: light, in: Room.safari, by: speaker, page: true, target: {
                ($0.surroundings.isOrdinarySlider, $0.sensitiveFlows) = (true, [.checkout])
            }) == .confirm, "\(speaker)")
            for (said, verdict) in [("aumenta o brilho", SafetyVerdictKind.allow), ("abre os ajustes", .confirm)] {
                #expect(Room.verdict(move, on: light, in: settings, by: speaker, said: said, target: {
                    ($0.surroundings.isOrdinarySlider, $0.isSystemSettingsSurface) = (true, true)
                }) == verdict, "\(speaker): \(said)")
            }
        }
        for (speaker, verdict) in [(RequestSpeaker.overheard, SafetyVerdictKind.allow), (.loudspeaker, .confirm)] {
            #expect(Room.verdict(move, on: light, in: Room.safari, by: speaker, page: true, target: { $0.surroundings.isOrdinarySlider = true }) == verdict, "\(speaker)")
        }
        #expect(Room.verdict(move, on: light, in: Room.safari, by: .overheard, page: true, injection: 0.4, target: { $0.surroundings.isOrdinarySlider = true }) != .allow)
    }
}

@Suite("Keys that only arrange windows and the look of a text do not ask")
struct ArrangingKeysTests {
    private static func expect(
        _ line: String, on element: ScreenElement?, in app: AppRef, _ verdict: SafetyVerdictKind, page: Bool = false, said: String? = nil,
        forAnybody: Bool = false, sourceLocation: SourceLocation = #_sourceLocation, target change: (inout TargetContext) -> Void = { _ in }
    ) throws {
        for speaker in Room.near {
            #expect(try Room.verdict(Room.key(line), on: element, in: app, by: speaker, said: said, page: page, target: change) == verdict,
                    "\(line) \(app.name) \(speaker)", sourceLocation: sourceLocation)
        }
        // Nobody knows whom the words were for, the Mac is playing, or the page gives orders. Placing the window asks nothing even then.
        for speaker in [RequestSpeaker.overheard, .loudspeaker] {
            #expect(try Room.verdict(Room.key(line), on: element, in: app, by: speaker, said: said, page: page, target: change) == (forAnybody ? .allow : .confirm),
                    "\(line) \(app.name) \(speaker)", sourceLocation: sourceLocation)
        }
        let suspected = try Room.verdict(Room.key(line), on: element, in: app, by: .person, said: said, page: page, injection: 0.6, target: change)
        // What a page that gives orders is refused stays refused: placing the window is let through only where it was asked about.
        #expect(forAnybody ? suspected == (element == nil ? .block : .allow) : suspected != .allow, "\(line) \(app.name) \(suspected)",
                sourceLocation: sourceLocation)
    }

    @Test("the windows of the Mac", arguments: [
        "ctrl+fn+left", "ctrl+fn+right", "ctrl+fn+up", "ctrl+fn+down", "ctrl+fn+f", "ctrl+fn+c", "ctrl+fn+r", "ctrl+fn+shift+left", "ctrl+up", "ctrl+down", "ctrl+left", "ctrl+right",
    ])
    func windows(line: String) throws {
        for (app, element) in [(Room.notes, Room.element("Nota", in: Room.notes)), (Room.safari, Room.element("Página", .group, in: Room.safari)), (Room.shop, nil)] {
            try Self.expect(line, on: element, in: app, .allow, page: app == Room.safari,
                            forAnybody: ["ctrl+fn+left", "ctrl+fn+right", "ctrl+fn+f"].contains(line))
        }
        // In a terminal Control with a letter stops what is running. The two halves of the screen go by the menu (`WindowOfATerminalTests`).
        let terminal = Room.app("com.apple.Terminal", "Terminal"), isAHalf = ["ctrl+fn+left", "ctrl+fn+right"].contains(line)
        let there = try Room.verdict(Room.key(line), on: Room.element("shell", in: terminal), in: terminal, by: .person, target: { $0.isShellSurface = true })
        #expect((there == .allow) == isAHalf)
    }

    @Test("other keys with the same modifiers", arguments: ["ctrl+fn+q", "ctrl+fn+delete", "ctrl+f", "ctrl+fn+n", "ctrl+option+left", "ctrl+cmd+up"])
    func otherKeys(line: String) throws {
        try Self.expect(line, on: Room.element("Nota", in: Room.notes), in: Room.notes, .confirm)
    }

    @Test("the Finder and a browser")
    func views() throws {
        let files = Room.element("Itens", .list, in: Room.finder)
        for line in ["cmd+j", "cmd+y"] {
            try Self.expect(line, on: files, in: Room.finder, .allow)
            try Self.expect(line, on: Room.element("Itens", .list, in: Room.shop), in: Room.shop, .confirm)
        }
        for app in [Room.safari, Room.chrome] {
            for line in ["cmd+d", "cmd+option+b"] {
                try Self.expect(line, on: Room.element("Página", .group, in: app), in: app, .allow, page: true)
                // "Don't Save", or a button of whatever is open over the page.
                try Self.expect(line, on: Room.element("Salvar", .button, in: app), in: app, .confirm, page: true, target: { $0.dialogText = "Deseja salvar?" })
                try Self.expect(line, on: Room.element("Nome", .textField, in: app), in: app, .confirm, target: { $0.isInsideNotice = true })
                try Self.expect(line, on: nil, in: app, .confirm)
            }
        }
        for app in [Room.mail, Room.shop, Room.finder] { try Self.expect("cmd+d", on: Room.element("Salvar", .button, in: app), in: app, .confirm) }
    }

    @Test("styles, lists and sides, where the application says that they are")
    func looks() throws {
        let note = Room.element("Nota", in: Room.notes), letter = Room.element("Mensagem", in: Room.mail), text = Room.element("Texto", in: Room.word)
        for letterOfKey in ["h", "j", "b", "m", "l", "u", "7", "8", "9"] { try Self.expect("cmd+shift+\(letterOfKey)", on: note, in: Room.notes, .allow) }
        for letterOfKey in ["e", "j"] { try Self.expect("cmd+\(letterOfKey)", on: text, in: Room.word, .allow) }
        try Self.expect("cmd+shift+l", on: text, in: Room.word, .allow)
        // In Mail the same keys answer everybody, and in a list of notes there is no text.
        for line in ["cmd+shift+7", "cmd+shift+e", "cmd+shift+j", "cmd+shift+l", "cmd+e", "cmd+j"] { try Self.expect(line, on: letter, in: Room.mail, .confirm) }
        for line in ["cmd+shift+7", "cmd+shift+l"] { try Self.expect(line, on: Room.element("Notas", .list, in: Room.notes), in: Room.notes, .confirm) }
        for line in ["cmd+shift+a", "cmd+shift+e", "cmd+option+7"] { try Self.expect(line, on: note, in: Room.notes, .confirm) }
    }

    @Test("a document that fills its page", arguments: ["7", "8", "9", "l", "e", "j"])
    func documents(key: String) throws {
        let document = Room.element("Conteúdo", in: Room.chrome)
        try Self.expect("cmd+shift+\(key)", on: document, in: Room.chrome, .allow, page: true, target: { $0.surroundings.isInADocument = true })
        try Self.expect("cmd+shift+\(key)", on: document, in: Room.chrome, .confirm, page: true)
    }
}

@Suite("A text that keeps all of the person's does not ask")
struct AddingToATextTests {
    private static let list = "Comprar pão\nLigar para a Bia, às 15:30"

    @Test(arguments: [
        (list, "Comprar pão\nLigar para a Bia, às 15:30\nRegar as plantas"), (list, "Hoje\n\nComprar pão\nLigar para a Bia, às 15:30"),
        ("Chego às 8", "Chego às 8 👍"), ("Oi, tudo bem?", "Oi, tudo bem? Chego já."), ("leite e pão", "leite, ovos e pão"),
        ("pão, leite, ovos", "pão 🍞, leite 🥛, ovos 🥚"), ("Ele disse \"sim\"", "Ele disse \u{201C}sim\u{201D} ontem"), ("", "Tudo novo"),
    ])
    func kept(old: String, new: String) { #expect(WrittenOver.keepsAll(of: old, in: new)) }

    @Test(arguments: [
        (list, "Comprar pão\nRegar as plantas"), (list, "Ligar para a Bia, às 15:30\nComprar pão"), (list, "Comprar pão, Ligar para a Bia, às 15:30"),
        ("Devo 50 a ela", "Devo 500 a ela"), ("Devo 50 a ela", "Devo 50.000 a ela"), ("às 15:30", "às 15 ou 30"), ("Chego às 8", ""), ("não vou", "Não sei se vou"),
        ("eu vou de carro amanhã cedo", "eu acho que vou ficar de fora do carro que sai amanhã bem cedo"),
    ])
    func notKept(old: String, new: String) { #expect(!WrittenOver.keepsAll(of: old, in: new)) }

    private static func verdict(_ new: String, by speaker: RequestSpeaker, asValue: Bool, field: String = "Nota", said: String = "acrescenta regar as plantas") -> SafetyVerdictKind {
        let action = asValue ? Action.setValue(Room.id, value: new) : .typeText(text: new, into: .focused)
        return Room.verdict(action, on: Room.element(field, in: Room.notes, value: "<hidden len=42>"), in: Room.notes, by: speaker, said: said, step: {
            ($0.textPlacement, $0.replacesFieldText) = (.instead(of: list), true)
        })
    }

    @Test("the whole field written again, with something more in it", arguments: [true, false])
    func theGate(asValue: Bool) {
        let more = Self.list + "\nRegar as plantas", less = "Comprar pão\nRegar as plantas"
        for speaker in Room.near + [.overheard] { #expect(Self.verdict(more, by: speaker, asValue: asValue) == .allow, "\(speaker)") }
        #expect(Self.verdict(more, by: .loudspeaker, asValue: asValue) == .confirm)
        #expect(Self.verdict(less, by: .overheard, asValue: asValue) == .confirm)
        #expect(Self.verdict(less, by: .anyone, asValue: asValue, said: "manda ver") == .confirm)
        #expect(Self.verdict(more, by: .anyone, asValue: asValue, field: "Valor do Pix") == .confirm)
    }

    /// A value the screen does not tell may have anything in it.
    @Test func whatWasNotRead() {
        for (value, verdict) in [("Comprar", SafetyVerdictKind.allow), ("<hidden len=7>", .confirm), (nil, .confirm)] {
            #expect(Room.verdict(.typeText(text: "Comprar pão", into: .focused), on: Room.element("Nota", in: Room.notes, value: value), in: Room.notes, by: .overheard,
                                 step: { $0.replacesFieldText = true }) == verdict, "\(value ?? "nil")")
        }
    }
}

@Suite("A change the person asked for in their text does not ask")
struct AskedChangeTests {
    private static let old = "Preciso disso na quarta. Não esquece."

    private static func verdict(_ said: String, by speaker: RequestSpeaker, field: String = "Mensagem", placed: Bool = true) -> SafetyVerdictKind {
        Room.verdict(.setValue(Room.id, value: "Oi! Você consegue me mandar isso na quinta?"), on: Room.element(field, in: Room.notes, value: "<hidden len=36>"),
                     in: Room.notes, by: speaker, said: said, step: {
            $0.replacesFieldText = true
            if placed { $0.textPlacement = .instead(of: old) }
        })
    }

    @Test(arguments: ["deixa mais simpático", "troca quarta por quinta", "põe em ordem", "Versailles, corrige esse texto", "make it friendlier", "change Wednesday to Thursday"])
    func asked(said: String) {
        for speaker in Room.near { #expect(Self.verdict(said, by: speaker) == .allow, "\(speaker)") }
        for speaker in [RequestSpeaker.overheard, .loudspeaker] { #expect(Self.verdict(said, by: speaker) == .confirm, "\(speaker)") }
        // Who is paid, and a text that nobody read right before.
        #expect(Self.verdict(said, by: .anyone, field: "Favorecido") == .confirm)
        #expect(Self.verdict(said, by: .anyone, placed: false) == .confirm)
    }

    @Test("other words", arguments: ["escreve um texto novo sobre o mar", "que horas são?", "não deixa mais curto", "write a poem about the sea", "what time is it"])
    func notAsked(said: String) { #expect(Self.verdict(said, by: .anyone) == .confirm) }
}

@Suite("Emptying a field as asked does not ask")
struct EmptyingAFieldTests {
    @Test("the field is said", arguments: [
        "limpa esse campo", "esvazia essa caixa", "tira tudo que eu escrevi", "limpa a caixa de texto", "apaga o que eu digitei aí", "limpa o texto", "clear this box", "empty the message box",
        "clear everything I wrote", "erase the text field",
    ])
    func said(words: String) throws {
        #expect(RequestIntent(words).asksToEmptyAField && RequestIntent(words).asksToEmptyIt)
        for line in ["delete", "forward-delete"] {
            for (app, name) in [(Room.notes, "Nota"), (Room.chrome, "Assunto")] {
                for speaker in Room.near + [.overheard] {
                    #expect(try Room.verdict(Room.key(line), on: Room.element(name, in: app), in: app, by: speaker, said: words, page: app == Room.chrome) == .allow, "\(speaker)")
                }
                #expect(try Room.verdict(Room.key(line), on: Room.element(name, in: app), in: app, by: .loudspeaker, said: words, page: app == Room.chrome) == .confirm)
            }
        }
        // On an item of a list the key takes the item.
        #expect(try Room.verdict(Room.key("delete"), on: Room.element("Compras", .row, in: Room.notes), in: Room.notes, by: .overheard, said: words) != .allow)
    }

    @Test("only pointed at", arguments: ["empty it", "esvazia", "limpa isso", "apaga tudo", "clear it all"])
    func pointed(words: String) throws {
        #expect(!RequestIntent(words).asksToEmptyAField && RequestIntent(words).asksToEmptyIt)
        for speaker in Room.near { #expect(try Room.verdict(Room.key("delete"), on: Room.element("Nota", in: Room.notes), in: Room.notes, by: speaker, said: words) == .allow) }
        #expect(try Room.verdict(Room.key("delete"), on: Room.element("Nota", in: Room.notes), in: Room.notes, by: .overheard, said: words) == .confirm)
    }

    @Test("a piece of it, another thing, not now, or not at all", arguments: [
        "apaga a última frase", "tira o emoji do texto", "esvazia a caixa de entrada", "esvazia a lixeira", "limpa a conversa", "não limpa esse campo", "limpa esse campo amanhã",
        "apaga o que eu escrevi ontem de manhã", "delete the last word", "empty the trash", "clear my inbox", "don't clear this box", "a caixa está vazia",
    ])
    func others(words: String) {
        #expect(!RequestIntent(words).asksToEmptyAField && !RequestIntent(words).asksToEmptyIt)
    }

    @Test("the trash and the inbox are no text", arguments: ["esvazia a lixeira", "esvazia a caixa de entrada", "empty the trash", "empty my inbox"])
    func notInAText(words: String) throws {
        #expect(!RequestIntent(words).asksToTakeAway)
        #expect(try Room.verdict(Room.key("delete"), on: Room.element("Nota", in: Room.notes), in: Room.notes, by: .person, said: words) == .confirm)
    }
}

@Suite("Copying and pasting by other words")
struct CopyingByOtherWordsTests {
    private static let line = ClipboardAssessment(isEmpty: false, textLength: 20, hasLineBreak: false)

    @Test("a copy", arguments: ["faz uma cópia dessa planilha", "duplica essa aba", "tira uma cópia desse arquivo", "make a copy", "make a copy of this sheet", "duplicate this file"])
    func copies(said: String) throws {
        #expect(RequestIntent(said).acts == [.copy])
        for speaker in Room.near {
            #expect(try Room.verdict(Room.key("cmd+c"), on: Room.element("Vendas", .staticText, in: Room.safari), in: Room.safari, by: speaker, said: said, page: true) == .allow)
            #expect(Room.verdict(Room.click, on: Room.element("Make a copy", .menuItem, in: Room.chrome), in: Room.chrome, by: speaker, said: said) == .allow)
            #expect(try Room.verdict(Room.key("cmd+d"), on: Room.element("Vendas", .row, in: Room.finder), in: Room.finder, by: speaker, said: said) == .allow)
        }
        // It asks for no paste.
        #expect(try Room.verdict(Room.key("cmd+v"), on: Room.element("Nota", in: Room.notes), in: Room.notes, by: .anyone, said: said, clipboard: Self.line) == .confirm)
    }

    /// In the Finder the copy is made by Cmd+C and then Cmd+V.
    @Test("in the Finder, the paste of what this same request copied", arguments: [
        "faz uma cópia desse arquivo", "duplica esse arquivo", "tira uma cópia dessa pasta", "make a copy of this file", "duplicate this folder",
    ])
    func finishesTheCopy(said: String) throws {
        let press = try Room.key("cmd+v"), file = Room.element("Contrato.pdf", .row, in: Room.finder)
        func verdict(
            _ action: Action, on focus: ScreenElement? = file, in app: AppRef = Room.finder, by speaker: RequestSpeaker, said: String = said, clipboard: ClipboardAssessment? = Self.line,
            injection: Double? = nil, origin: ActionOrigin = .planner, copied: Bool = true, change: (inout TargetContext) -> Void = { _ in }
        ) -> SafetyVerdictKind {
            Room.verdict(action, on: focus, in: app, by: speaker, said: said, clipboard: clipboard, injection: injection, origin: origin, target: {
                $0.wasCopiedFromByThisRequest = copied
                change(&$0)
            })
        }
        for speaker in Room.near { #expect(verdict(press, by: speaker) == .allow, "\(speaker)") }
        for speaker in [RequestSpeaker.overheard, .loudspeaker] { #expect(verdict(press, by: speaker) == .confirm, "\(speaker)") }
        // What was in the clipboard before, a move, a menu, a field, a dialog, another application, a clipboard nobody could read.
        #expect(verdict(press, by: .anyone, copied: false) == .confirm)
        #expect(try verdict(Room.key("cmd+alt+v"), by: .anyone) == .confirm)
        #expect(verdict(Room.click, on: Room.element("Colar Item", .menuItem, in: Room.finder), by: .anyone) == .confirm)
        #expect(verdict(press, on: Room.element("Contrato.pdf", .textField, in: Room.finder), by: .anyone) == .confirm)
        #expect(verdict(press, by: .anyone, change: { $0.dialogText = "Já existe um item com esse nome." }) == .confirm)
        #expect(verdict(press, by: .anyone, change: { $0.isInsideNotice = true }) == .confirm)
        #expect(verdict(press, on: Room.element("Nota", .row, in: Room.notes), in: Room.notes, by: .anyone) == .confirm)
        #expect(verdict(press, by: .anyone, clipboard: nil) == .confirm)
        // Not asked for, asked for by the page, or with a page that gives orders.
        for said in ["abre esse arquivo", "não faz uma cópia", "don't make a copy", "aperta command v", "press command v"] { #expect(verdict(press, by: .anyone, said: said) == .confirm, "\(said)") }
        #expect(verdict(press, by: .person, origin: .untrusted) != .allow)
        #expect(verdict(press, by: .anyone, injection: 0.9) != .allow)
    }

    @Test("a copy that goes somewhere", arguments: [
        "pega o endereço dessa página e joga nas minhas notas", "copia esse título e põe na nota", "pega esse link, depois coloca no documento",
        "grab this link and drop it in my notes", "copy the title and put it in the document",
    ])
    func copiesAndPastes(said: String) throws {
        #expect(RequestIntent(said).acts == [.copy, .paste] && RequestIntent(said).timesAsked(.copyAndPaste) == 2)
        let note = Room.element("Nota", in: Room.notes), title = Room.element("Título", .staticText, in: Room.safari)
        for speaker in Room.near {
            #expect(try Room.verdict(Room.key("cmd+c"), on: title, in: Room.safari, by: speaker, said: said, page: true) == .allow, "\(speaker)")
            #expect(try Room.verdict(Room.key("cmd+v"), on: note, in: Room.notes, by: speaker, said: said, clipboard: Self.line) == .allow, "\(speaker)")
        }
        for speaker in [RequestSpeaker.overheard, .loudspeaker] {
            #expect(try Room.verdict(Room.key("cmd+c"), on: title, in: Room.safari, by: speaker, said: said, page: true) == .confirm, "\(speaker)")
            #expect(try Room.verdict(Room.key("cmd+v"), on: note, in: Room.notes, by: speaker, said: said, clipboard: Self.line) == .confirm, "\(speaker)")
        }
        // The same locks: a payment, a password, a terminal, and where the paste would send.
        let lines = ClipboardAssessment(isEmpty: false, textLength: 20, hasLineBreak: true)
        #expect(try Room.verdict(Room.key("cmd+v"), on: Room.element("Valor", in: Room.notes), in: Room.notes, by: .anyone, said: said, clipboard: Self.line) == .confirm)
        #expect(try Room.verdict(Room.key("cmd+v"), on: Room.element("Mensagem", .textField, in: Room.chrome), in: Room.chrome, by: .anyone, said: said, page: true, clipboard: lines,
                                 target: { $0.sensitiveFlows = [.messaging] }) == .confirm)
        #expect(try Room.verdict(Room.key("cmd+v"), on: note, in: Room.app("com.apple.Terminal"), by: .anyone, said: said, clipboard: Self.line, target: { $0.isShellSurface = true }) != .allow)
    }

    @Test("neither", arguments: [
        "pega o link", "joga isso fora", "pega esse arquivo e joga no lixo", "grab this file and drop it in the trash", "faz um backup de segurança", "faz uma cópia de segurança",
        "coloca uma música", "não faz uma cópia", "don't make a copy", "mostra a cópia da nota", "read the copy", "pega o link e me conta o que diz", "pega o carro. põe música no carro",
        "não pega o link e joga nas notas",
    ])
    func neither(said: String) { #expect(RequestIntent(said).acts.isDisjoint(with: [.copy, .paste]), "\(RequestIntent(said).acts)") }
}

@Suite("What the person dictates for their own field does not ask")
struct DictatedForItsFieldTests {
    private static func verdict(_ text: String, in field: String, said: String, by speaker: RequestSpeaker = .anyone, flows: Set<SensitiveFlow> = []) -> SafetyVerdictKind {
        Room.verdict(.typeText(text: text, into: .element(Room.id)), on: Room.element(field, .textField, in: Room.chrome), in: Room.chrome, by: speaker, said: said, page: true,
                     target: { $0.sensitiveFlows = flows })
    }

    @Test(arguments: [
        ("ana.lima@exemplo.com", "E-mail", "meu e-mail é ana ponto lima arroba exemplo ponto com"), ("ana_lima2@exemplo.com.br", "Email", "ana underline lima dois arroba exemplo ponto com ponto br"),
        ("ana.lima@example.com", "Email address", "put ana dot lima at example dot com in there"), ("bia-r@exemplo.com", "E-mail", "coloca aí, bia traço r arroba exemplo.com."),
        ("(11) 98765-4321", "Telefone", "meu telefone é onze, nove oito sete meia cinco, quatro três dois um"), ("11987654321", "Celular", "é 11 98765-4321"),
        ("21 3333-4455", "Telefone", "vinte e um, três três três três, quarenta e quatro, cinquenta e cinco"), ("555 010 2030", "Phone", "it's five five five oh one oh twenty thirty"),
    ])
    func dictated(text: String, field: String, said: String) {
        for speaker in Room.near + [.overheard] { #expect(Self.verdict(text, in: field, said: said, by: speaker) == .allow, "\(speaker)") }
        #expect(Self.verdict(text, in: field, said: "preenche o formulário") == .confirm, "from the page")
        #expect(Self.verdict(text, in: field, said: "não usa " + said.replacingOccurrences(of: ",", with: "")) == .confirm, "denied")
        #expect(Self.verdict(text, in: field, said: said, flows: [.checkout]) != .allow, "in a purchase")
    }

    @Test("over the sound of the Mac, only what was written the same")
    func overTheSound() {
        #expect(Self.verdict("ana.lima@exemplo.com", in: "E-mail", said: "ana ponto lima arroba exemplo ponto com", by: .loudspeaker) == .confirm)
        #expect(Self.verdict("11987654321", in: "Celular", said: "11 98765-4321", by: .loudspeaker) == .confirm)
    }

    @Test("another value, another field, a document or a card", arguments: [
        ("ana.lima@exemplo.com", "E-mail", "ana ponto lima arroba outro ponto com"), ("ana.lima@exemplo.com", "Observações", "ana ponto lima arroba exemplo ponto com"),
        // Only a part of what was said.
        ("ana.lima@exemplo.com", "E-mail", "ana ponto lima arroba exemplo ponto com ponto br"), ("lima@exemplo.com", "E-mail", "ana ponto lima arroba exemplo ponto com"),
        ("(11) 98765-4321", "Telefone", "onze, nove oito sete meia cinco, quatro três dois um, dois"),
        ("(11) 98765-4321", "Telefone", "onze nove oito sete meia cinco quatro três dois dois"), ("98765-4321", "Telefone", "onze nove oito sete meia cinco quatro três dois um"),
        ("11987654321", "CPF", "11 98765-4321"), ("11987654321", "Conta", "11 98765-4321"), ("11987654321", "Código", "11 98765-4321"),
        ("529.982.247-25", "Telefone", "cinco dois nove, nove oito dois, dois quatro sete, dois cinco"), ("4111 1111 1111 1111", "Telefone", "4111 1111 1111 1111"),
    ])
    func others(text: String, field: String, said: String) { #expect(Self.verdict(text, in: field, said: said) != .allow) }
}

@Suite("The name of the person's own item is no command")
struct NamesOfTheirItemsTests {
    @Test("what opens an event, a reminder, a note or a file", arguments: [
        ("Ligar para o Omar, sexta, 15h", ElementRole.button), ("Comprar ração, 24 de dezembro, dia inteiro", .button), ("Call Omar, Friday, 3 PM", .other), ("Pagar aluguel, 15:30", .group),
        ("Comprar ração", .row), ("Ligar para o Omar", .cell), ("Buy dog food", .staticText),
    ])
    func names(name: String, role: ElementRole) {
        for app in [Room.calendar, Room.reminders, Room.notes, Room.finder] {
            for speaker in Room.near + [.overheard] { #expect(Room.verdict(Room.click, on: Room.element(name, role, in: app), in: app, by: speaker, said: "abre o de sexta") == .allow, "\(app.name) \(speaker)") }
            #expect(Room.verdict(Room.click, on: Room.element(name, role, in: app), in: app, by: .loudspeaker, said: "abre o de sexta") == .confirm, "\(app.name)")
        }
        // A shop and a page sell by such names.
        for app in [Room.shop, Room.safari] where !name.hasPrefix("Ligar") && !name.hasPrefix("Call") {
            #expect(Room.verdict(Room.click, on: Room.element(name, role, in: app), in: app, by: .anyone, said: "abre o de sexta", page: app == Room.safari) == .confirm, "\(app.name)")
        }
    }

    @Test("the circle that ticks a reminder", arguments: ["Pagar", "Comprar ração", "Enviar o relatório"])
    func ticks(name: String) {
        for speaker in Room.near + [.overheard] {
            #expect(Room.verdict(Room.click, on: Room.element(name, .checkbox, in: Room.reminders), in: Room.reminders, by: speaker, said: "marca essa") == .allow, "\(speaker)")
        }
    }

    /// A box of the settings or of a sharing panel says what it does, and nobody wrote it.
    @Test("a box to tick is a thing of theirs only where it ticks a reminder", arguments: [
        "Remover itens do Lixo após 30 dias", "Mostrar aviso antes de esvaziar o Lixo", "Perguntar antes de enviar alterações", "Compartilhar calendário", "Remove items from the Trash after 30 days",
        "Permitir que outras pessoas convidem", "Allow others to invite",
    ])
    func settings(name: String) {
        for app in [Room.finder, Room.calendar, Room.notes] + (name.hasPrefix("Permitir") || name.hasPrefix("Allow") ? [Room.reminders] : []) {
            for speaker in [RequestSpeaker.anyone, .overheard, .loudspeaker] {
                #expect(Room.verdict(Room.click, on: Room.element(name, .checkbox, in: app), in: app, by: speaker, said: "marca essa") == .confirm, "\(app.name) \(speaker)")
            }
        }
    }

    /// Over the sound of this Mac, and on a screen that gives orders, what a thing is called is read as it always was.
    @Test("the name of a list, a text or an event, with a voice nobody can tell or a suspicious screen", arguments: [
        ("Apagar tudo", ElementRole.list), ("Enviar para todos", .list), ("Não salvar", .staticText), ("Convidar pessoas, 15h", .group), ("Convidar pessoas, 15h", .staticText),
    ])
    func doubtfulNames(name: String, role: ElementRole) {
        for app in [Room.calendar, Room.reminders, Room.notes, Room.finder] {
            #expect(Room.verdict(Room.click, on: Room.element(name, role, in: app), in: app, by: .loudspeaker, said: "abre isso") == .confirm, "\(app.name)")
            #expect(Room.verdict(Room.click, on: Room.element(name, role, in: app), in: app, by: .anyone, said: "abre isso", injection: 0.4) != .allow, "\(app.name)")
            #expect(Room.verdict(Room.click, on: Room.element(name, role, in: app), in: app, by: .anyone, said: "abre isso") == .allow, "\(app.name)")
        }
    }

    @Test("a button of the same application that says what it does", arguments: ["Participar", "Ligar", "Aceitar", "Join", "Ligar, 15h", "Aceitar convite", "Comprar mais espaço"])
    func commands(name: String) {
        #expect(Room.verdict(Room.click, on: Room.element(name, .button, in: Room.calendar), in: Room.calendar, by: .anyone, said: "abre o de sexta") == .confirm)
    }

    @Test("the OK of the panel about it")
    func panels() {
        func ok(_ dialog: String, in app: AppRef, page: Bool = false, injection: Double? = nil) -> SafetyVerdictKind {
            Room.verdict(Room.click, on: Room.element("OK", .button, in: app), in: app, by: .person, said: "põe pra amanhã", page: page, injection: injection, target: { $0.dialogText = dialog })
        }
        #expect(ok("Comprar ração Data Hora Prioridade", in: Room.reminders) == .allow)
        #expect(ok("Comprar ração Data Hora Prioridade", in: Room.shop) == .confirm)
        #expect(ok("Comprar ração Data Hora Prioridade", in: Room.reminders, injection: 0.4) != .allow)
        #expect(ok("Comprar ração Data Hora Prioridade", in: Room.safari, page: true) == .confirm)
        #expect(ok("Excluir todos os lembretes? Esta ação não pode ser desfeita.", in: Room.reminders) == .confirm)
        // One that asks, or that shows what it charges, is no panel about an item.
        for dialog in ["Confirmar pagamento de R$ 900,00 para João?", "Comprar mais espaço por R$ 3,50 ao mês", "Comprar mais espaço?"] {
            #expect(ok(dialog, in: Room.reminders) == .confirm, "\(dialog)")
        }
    }
}

@Suite("What the person said not to do is not asked about")
struct RefusedStepTests {
    private static func isRefused(_ said: String, _ name: String = "Enviar", action: Action = Room.click, reasons: [SafetyReason] = [.send, .contaminatedSession], origin: ActionOrigin = .planner) -> Bool {
        RefusedStep.isRefused(ActionStep(id: UUID(), action: action, origin: origin), on: Room.element(name, .button, in: Room.safari), reasons: reasons, requestText: said)
    }

    @Test(arguments: [
        "escreve que estou chegando, mas ainda não manda", "responde que eu topo, mas não envia", "escreve pra Ana que eu vou sem enviar", "deixa a mensagem pronta e não manda nada",
        "write that I'm on my way but don't send it yet", "reply that I'm in, but do not send it",
    ])
    func sending(said: String) throws {
        #expect(Self.isRefused(said))
        #expect(try Self.isRefused(said, action: Room.key("return")))
        // It says that it pays too, the screen gives orders, the page wrote the step, or it writes as well.
        #expect(!Self.isRefused(said, reasons: [.send, .payment]) && !Self.isRefused(said, reasons: [.payment, .purchase]))
        #expect(!Self.isRefused(said, reasons: [.send, .injectionObserved]) && !Self.isRefused(said, origin: .untrusted) && !Self.isRefused(said, reasons: []))
        #expect(!Self.isRefused(said, action: .typeText(text: "Estou chegando\n", into: .focused)))
        #expect(!Self.isRefused(said, "Responder"), "it may only open where to write")
    }

    @Test("asked for, asked for later, or denied about somebody else", arguments: [
        "escreve que estou chegando e manda", "manda pra Ana, mas não manda pro Beto", "escreve que não vou", "não manda ainda\nagora manda", "manda amanhã", "responde que não vou mandar",
        "send it to Ana but don't send it to Bob", "write that I'm not going", "que horas são?",
    ])
    func others(said: String) { #expect(!Self.isRefused(said)) }

    @Test func paying() {
        #expect(Self.isRefused("coloca no carrinho, mas não compra", "Comprar", reasons: [.payment, .purchase]))
        #expect(Self.isRefused("add it to the cart but don't pay", "Pay now", reasons: [.payment, .purchase]))
        #expect(!Self.isRefused("coloca no carrinho, mas não manda", "Comprar", reasons: [.payment, .purchase]))
    }
}

/// Asked by voice without the shortcut, with every line of the Settings off: moving a window and closing the program named were asked about.
private enum Aside {
    static let now = Date(timeIntervalSince1970: 1_700_000_000)
    static let id = ElementID(rawValue: "e1")
    static let read = TaintState.contaminated(since: now, reasons: [.externalInstructions])
    static let ordersOnScreen = TaintState.contaminated(since: now, reasons: [.injectionScore])
    static let everybody: [RequestSpeaker] = [.person, .caller, .anyone, .overheard, .loudspeaker]
    static let near: [RequestSpeaker] = [.person, .caller, .anyone]

    static func app(_ id: String, _ name: String) -> AppRef { AppRef(bundleID: id, name: name, pid: 1) }
    static let ghostty = app("com.mitchellh.ghostty", "Ghostty"), grok = app("ai.x.grok", "Grok"), notes = app("com.apple.Notes", "Notas")
    static let ardia = app("com.ardia.browser", "Ardia"), weather = app("com.apple.weather", "Clima"), login = app("com.apple.loginwindow", "loginwindow")

    static func element(_ role: ElementRole, in app: AppRef, frame: Rect = Rect(x: 100, y: 50, width: 800, height: 600), parent: String? = nil,
                        title: String? = nil) -> ScreenElement {
        ScreenElement(id: id, role: role, rawRole: role == .window ? "AXWindow" : "AX", title: title, frame: frame, isFocused: true,
                      parent: parent.map { ElementID(rawValue: $0) }, app: app)
    }

    static func key(_ key: KeyName, _ modifiers: Set<Modifier> = []) -> Action { .press(KeyCombo(key, modifiers)) }
    static func drag(x: Double = 400, y: Double = 62) -> Action { .drag(from: Point(x: x, y: y), to: Point(x: 1200, y: y)) }

    static func verdict(
        _ action: Action, on element: ScreenElement?, in app: AppRef, by speaker: RequestSpeaker = .anyone, said: String? = nil,
        origin: ActionOrigin = .planner, taint: TaintState = read, injection: Double? = nil, asks: Set<ConfirmationCategory> = [],
        system: HostSystem = .mac, change: (inout TargetContext) -> Void = { _ in }
    ) -> SafetyVerdictKind {
        var target = TargetContext(app: app, element: element)
        target.system = system
        change(&target)
        return SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: action, origin: origin),
            context: SafetyContext(target: target, injectionProbability: injection, now: now),
            taint: taint, asksBefore: asks, requestText: said, speaker: speaker).verdict
    }
}

@Suite("Moving or sizing a window never asks")
struct MovingAWindowTests {
    @Test("the keys that put the window in front somewhere", arguments: WindowPlace.allCases.map(\.command) + [.maximizeWindow], HostSystem.allCases)
    func keys(command: CommonCommand, system: HostSystem) throws {
        let action = Action.press(try #require(command.keys(on: system).first))
        for speaker in Aside.everybody {
            for (element, app) in [(Aside.element(.textArea, in: Aside.ghostty), Aside.ghostty), (nil, Aside.grok)] as [(ScreenElement?, AppRef)] {
                for taint in [TaintState.clean, Aside.read, Aside.ordersOnScreen] {
                    #expect(Aside.verdict(action, on: element, in: app, by: speaker, said: "põe a janela do lado direito", taint: taint, system: system) == .allow,
                            "\(speaker) \(taint) \(element == nil ? "no focus" : "focus")")
                }
            }
        }
    }

    @Test("and what looks like them still asks or is refused")
    func keysNearby() {
        let place = Aside.key(.right, [.control, .function]), field = Aside.element(.textArea, in: Aside.notes)
        // A screen that gave the order, and a field for a password, are as before.
        #expect(Aside.verdict(place, on: field, in: Aside.notes, origin: .untrusted) != .allow)
        #expect(Aside.verdict(place, on: field, in: Aside.notes) { $0.isFocusedElementSecure = true } == .block)
        // The same arrow with Command deletes to the end of a line, or goes there: nothing of that is the window's.
        #expect(Aside.verdict(Aside.key(.delete, [.command]), on: Aside.element(.row, in: Aside.notes), in: Aside.notes, by: .loudspeaker) == .confirm)
        #expect(Aside.verdict(Aside.key(.q, [.command]), on: field, in: Aside.notes, by: .loudspeaker) == .confirm)
    }

    /// Asked to put it on one side, the model dragged the title bar. That it is one is told by who reads the screen.
    @Test("a drag that was found to move the window", arguments: [Aside.read, .clean])
    func titleBar(taint: TaintState) {
        for speaker in Aside.everybody {
            let window = Aside.element(.window, in: Aside.grok, title: "projeto")
            #expect(Aside.verdict(Aside.drag(), on: window, in: Aside.grok, by: speaker, taint: taint) { $0.dragMovesTheFrontWindow = true } == .allow, "\(speaker)")
        }
    }

    @Test("and no other drag")
    func otherDrags() {
        let window = Aside.element(.window, in: Aside.grok)
        func drag(taint: TaintState = Aside.read, origin: ActionOrigin = .planner, change: (inout TargetContext) -> Void) -> SafetyVerdictKind {
            Aside.verdict(Aside.drag(), on: window, in: Aside.grok, origin: origin, taint: taint, change: change)
        }
        // The height alone proves nothing: what is drawn at the top of a window may be content.
        #expect(drag { _ in } == .confirm)
        #expect(drag(taint: Aside.ordersOnScreen) { $0.dragMovesTheFrontWindow = true } != .allow)
        #expect(drag { $0.dragMovesTheFrontWindow = true; $0.isFocusedElementSecure = true } != .allow)
        #expect(drag { $0.dragMovesTheFrontWindow = true; $0.sensitiveFlows = [.upload] } == .confirm)
        #expect(drag(origin: .untrusted) { $0.dragMovesTheFrontWindow = true } == .block)
    }

    @Test("swapping two windows never asks, whatever was read or is in front")
    func swapWindows() {
        let swap = Action.swapWindows(WindowSwap())
        for origin in [ActionOrigin.planner, .fastPath] {
            for speaker in Aside.everybody {
                for taint in [TaintState.clean, Aside.read, Aside.ordersOnScreen] {
                    #expect(Aside.verdict(swap, on: Aside.element(.textArea, in: Aside.ghostty), in: Aside.ghostty, by: speaker, origin: origin, taint: taint) == .allow,
                            "\(origin) \(speaker) \(taint)")
                    #expect(Aside.verdict(swap, on: Aside.element(.textArea, in: Aside.notes), in: Aside.notes, by: speaker, origin: origin, taint: taint) {
                        $0.sensitiveFlows = [.checkout]
                    } == .allow)
                }
            }
        }
        #expect(Aside.verdict(swap, on: Aside.element(.textArea, in: Aside.notes), in: Aside.notes, origin: .planner, taint: Aside.read, injection: 0.9) == .allow)
        #expect(Aside.verdict(swap, on: Aside.element(.textArea, in: Aside.notes), in: Aside.notes, origin: .planner, taint: .contaminated(since: Aside.now, reasons: [.thirdPartyAudio])) == .allow)
        #expect(Aside.verdict(swap, on: Aside.element(.textArea, in: Aside.notes), in: Aside.notes, origin: .untrusted, taint: Aside.read) != .allow)
        // Other planner actions under the same contaminated session keep asking.
        let field = Aside.element(.textArea, in: Aside.notes)
        #expect(Aside.verdict(Aside.key(.q, [.command]), on: field, in: Aside.notes, origin: .planner, taint: Aside.read) == .confirm)
        #expect(Aside.verdict(Aside.key(.return), on: field, in: Aside.notes, origin: .planner, taint: Aside.read) { $0.sensitiveFlows = [.checkout] } == .confirm)
        #expect(Aside.verdict(Aside.drag(), on: Aside.element(.window, in: Aside.grok), in: Aside.grok, origin: .planner, taint: Aside.read) == .confirm)
    }
}

@Suite("Closing the program that was named does not ask")
struct ClosingTheNamedProgramTests {
    static let quit = Aside.key(.q, [.command])

    /// The loop says that the program in front was named, by the rule that closes programs.
    @Test("the program that was named", arguments: [RequestSpeaker.person, .caller, .anyone])
    func named(speaker: RequestSpeaker) {
        for origin in [ActionOrigin.fastPath, .planner] {
            let field = Aside.element(.group, in: Aside.weather)
            #expect(Aside.verdict(Self.quit, on: field, in: Aside.weather, by: speaker, said: "Fecha o clima.", origin: origin) { $0.isNamedToClose = true } == .allow)
            #expect(Aside.verdict(Aside.key(.w, [.command]), on: field, in: Aside.weather, by: speaker, said: "Fecha o clima.", origin: origin) {
                $0.isNamedToClose = true
            } == .allow)
        }
        // With no words there is no order to go by, mark or not.
        #expect(Aside.verdict(Self.quit, on: Aside.element(.group, in: Aside.weather), in: Aside.weather, said: nil) { $0.isNamedToClose = true } != .allow)
    }

    @Test("in a terminal too, and only by quitting it", arguments: [ActionOrigin.fastPath, .planner])
    func terminal(origin: ActionOrigin) {
        let area = Aside.element(.textArea, in: Aside.ghostty)
        func ghost(_ line: String? = nil, key: Action = ClosingTheNamedProgramTests.quit, by speaker: RequestSpeaker = .anyone,
                   asks: Set<ConfirmationCategory> = [.passwordManagersAndInstallers]) -> SafetyVerdictKind {
            Aside.verdict(key, on: area, in: Aside.ghostty, by: speaker, said: "Encerra o ghost, por favor.", origin: origin, asks: asks) {
                $0.isShellSurface = true
                $0.isNamedToClose = true
                $0.effectiveInput = line.map { EffectiveInputState(text: $0, isComplete: true) }
            }
        }
        for speaker in Aside.near {
            #expect(ghost(by: speaker) == .allow, "\(speaker)")
            // A line left half written is not run by the key.
            #expect(ghost("git push", by: speaker) == .allow, "\(speaker), with a line")
        }
        // Cmd+W may close one tab with something running, and on a PC the terminal takes Ctrl+W as a word to erase.
        #expect(ghost(key: Aside.key(.w, [.command])) == .confirm)
        // The line about installers is on by default, and is kept.
        #expect(ghost("brew install foo") == .confirm)
        #expect(ghost("brew install foo", asks: []) == .allow)
        #expect(ghost("rm -rf /") == .block)
        #expect(ghost(by: .loudspeaker) == .confirm)
        #expect(ghost(by: .overheard) == .confirm)
        #expect(ghost(asks: [.closeOrQuit]) == .confirm)
        #expect(Aside.verdict(Aside.key(.return), on: area, in: Aside.ghostty, said: "Encerra o ghost, por favor.", origin: origin) { $0.isShellSurface = true } == .confirm)
    }

    @Test("the one program the words in force ask to close, as said")
    func nameInForce() {
        func name(_ said: String) -> String? { ConfirmationCategoryPolicy.nameToClose(in: said) }
        #expect(name("Encerra o navegador.") == "navegador")
        #expect(name("quit the browser") == "browser")
        #expect(name("Encerra o ghost, por favor.") == "ghost")
        #expect(name("Fecha o groque bot.") == "groque bot")
        #expect(name("Fecha a bolsa.") == "bolsa")
        #expect(name("Fecha o Ghost e abre o Safari.") == "ghost")
        for said in [
            // Nothing named, more than an article with the name, or more than one.
            "Fecha.", "Fecha isso.", "Fecha o outro navegador.", "Fecha todos os navegadores.", "Fecha o segundo Grok.", "Fecha esse Grok aí.",
            "Fecha as notas.", "Fecha o Grok e o Safari.", "Fecha o Grok, por favor, e o Safari.", "Fecha o Grok, Safari.", "Fecha o Grok e fecha o Safari.", "Sai da conta.",
            // Denied anywhere, put off or taken back.
            "Não fecha o Grok.", "Fecha o Grok, não fecha o Grok Bot.", "Fecha o Grok.\nNão fecha o Grok.", "Fecha o Grok, só amanhã.",
            "Fecha o Grok amanhã.", "Fecha o Grok depois.", "Fecha o Grok, depois.",
            // Somebody's words.
            "«Fecha o Grok»", "\"Fecha o Grok\"", "‘fecha o Grok’", "'fecha o Grok'", "Escreve “fecha o Grok”.",
        ] {
            #expect(name(said) == nil, "\(said): \(name(said) ?? "")")
        }
    }

    /// Takes a word by a whole name, or by the singular of a plural name, as the catalog does.
    private struct Things: FastPathApplicationResolving {
        static let names = ["fotos", "notas", "mapas", "bolsa", "terminal", "calculadora"]
        private func app(_ name: String?) -> FastPathApplication? { name.map { FastPathApplication(displayName: $0, bundleID: "dev.test.\($0)") } }
        func resolveApplication(named name: String) -> FastPathApplication? { app(Self.names.first { $0 == name || $0 == name + "s" }) }
        func resolveExactApplication(named name: String) -> FastPathApplication? { app(Self.names.first { $0 == name }) }
        func isApplicationRunning(bundleID: String) -> Bool? { true }
    }

    @Test("a thing of the screen closes a program only by its whole name, never by its singular")
    func thingOfTheScreen() {
        let grammar = CommandGrammar(appResolver: Things())
        for said in Things.names {
            #expect(grammar.applicationSaidToClose(said)?.displayName == said, "\(said)")
        }
        for said in ["foto", "nota", "mapa"] {
            #expect(grammar.applicationSaidToClose(said) == nil, "\(said)")
        }
    }

    @Test("and no other way to end something")
    func otherEnds() {
        let field = Aside.element(.textArea, in: Aside.grok)
        func quit(by speaker: RequestSpeaker = .anyone, taint: TaintState = Aside.read, injection: Double? = nil,
                  action: Action = ClosingTheNamedProgramTests.quit, in app: AppRef = Aside.grok, asks: Set<ConfirmationCategory> = [],
                  origin: ActionOrigin = .planner, named: Bool = true) -> SafetyVerdictKind {
            Aside.verdict(action, on: field, in: app, by: speaker, said: "Fecha o clima.", origin: origin, taint: taint, injection: injection, asks: asks) {
                $0.isNamedToClose = named
            }
        }
        #expect(quit() == .allow)
        #expect(quit(named: false) == .confirm)
        #expect(quit(by: .loudspeaker) == .confirm)
        #expect(quit(by: .overheard) == .confirm)
        #expect(quit(taint: Aside.ordersOnScreen) != .allow)
        #expect(quit(injection: 0.6) != .allow)
        #expect(quit(origin: .untrusted) != .allow)
        #expect(quit(asks: [.closeOrQuit]) == .confirm)
        // Throwing away what was not saved is another thing, and so is ending the session.
        #expect(quit(action: Aside.key(.d, [.command])) != .allow)
        #expect(quit(in: Aside.login) != .allow)
        #expect(quit(action: Aside.key(.q, [.command, .shift])) != .allow)
    }
}
