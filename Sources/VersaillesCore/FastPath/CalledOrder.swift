import Foundation

/// Short orders that are ones only when the person called the assistant for them: "copia isso", "cola aqui", "go down", "refresh", "volta a
/// música". In a room the same words answer somebody ("copy that"), send a child down the stairs or ask for the other song, so what was only
/// overheard goes on as before.
///
/// Each is a whole request out of a closed list, done where the screen says it can be. With one word more ("copia isso pro João", "go down the
/// street"), or on a screen that does not say where it would go, it is for the model, which sees everything.
struct CalledOrder: Equatable {
    var action: Action?
    var intent: ScreenIntent?

    /// What asks for nothing of the clipboard. `front`: the application in front, also when its screen was not read.
    static func read(_ request: [String], front: String?) -> CalledOrder? {
        let words = trimmed(request)
        if let action = wayOfThePage(words) ?? refresh(words, front: front) { return CalledOrder(action: action) }
        return songBefore(words) ? CalledOrder(intent: .media(.previous)) : nil
    }

    /// Without the courtesies at the end. "Logo" is not one here: "copy this logo".
    private static func trimmed(_ words: [String]) -> [String] {
        var words = words[...]
        while words.count > 1, let last = words.last, last != "logo", MediaCommands.softTail.contains(last) { words.removeLast() }
        return Array(words)
    }

    private static func press(_ key: String) -> Action? { (try? KeyCombo(key: key, modifiers: [.command])).map(Action.press) }

    // MARK: - Copy, cut and paste

    private static let copying: Set<String> = ["copia", "copiar", "copy"], cutting: Set<String> = ["recorta", "recortar", "cut"]
    private static let pasting: Set<String> = ["cola", "colar", "paste"]

    /// The keys, where they do what was asked: never in a terminal, where they may stop what is running or run what is pasted, nor around a password.
    static func clipboard(_ request: [String], on screen: AccessibilitySnapshot, system: HostSystem) -> Action? {
        let words = trimmed(request)
        guard let verb = words.first, !KnownApplications.isTerminal(app: screen.app, on: system),
              !KnownApplications.isPasswordManager(screen.app.bundleID, name: screen.app.name) else { return nil }
        let focused = screen.elements.first { $0.id == screen.focusedElement } ?? screen.elements.first(where: \.isFocused)
        guard !SafetyTextAnalysis.isSecureElementEvidence(focused), !isATerminal(focused) else { return nil }
        // Beside its text an editor of code has a terminal, which not all of them name. Only a copy on a Mac does nothing there.
        if KnownApplications.isCodeEditor(screen.app.bundleID, on: system), system != .mac || !copying.contains(verb) { return nil }
        let isInAField = focused.map { $0.isEnabled && [.textField, .textArea, .comboBox].contains($0.role) } == true
        let isAmongFiles = KnownApplications.isFileManager(screen.app.bundleID) && !isInAField
        if pasting.contains(verb) { return isWhatWasCopied(words) && (isInAField || isAmongFiles) ? press("v") : nil }
        let isACut = cutting.contains(verb)
        guard isACut || copying.contains(verb), let named = namesTheSelection(words, isACut: isACut) else { return nil }
        // What is selected in a list is an item, and not its text.
        if named == .text, isAmongFiles || focused.map({ [.list, .row, .cell, .image].contains($0.role) }) == true { return nil }
        // The Finder cuts no file.
        if isACut { return isInAField || isAmongFiles && system != .mac ? press("x") : nil }
        return press("c")
    }

    /// The terminal inside another application, by the name it gives to whoever does not see it: "Terminal 1, zsh", "Terminal input".
    private static func isATerminal(_ field: ScreenElement?) -> Bool {
        [field?.title, field?.label].contains { name in
            name.map { !TextNormalizer.words(TextNormalizer.normalize($0)).isDisjoint(with: ["terminal", "console", "shell"]) } == true
        }
    }

    private enum Selection { case anything, text }

    /// "Copia", "copia isso", "copia o texto", "copy what I selected".
    private static func namesTheSelection(_ words: [String], isACut: Bool) -> Selection? {
        let thing = Array(words.dropFirst())
        // "Cut it", "cut that": also said to have something stop.
        if ["it", "that"].contains(thing.first), thing.count == 1 { return isACut ? nil : .anything }
        if thing.isEmpty || pointing.contains(thing) || selected.contains(thing) { return .anything }
        let last = thing.last ?? "", noun = ["selecionado", "selecionada"].contains(last) ? thing.dropLast() : thing[...]
        if noun.count == 2, pointers.contains(noun[0]), ["texto", "trecho", "text"].contains(noun[1]) { return .text }
        return thing == ["the", "selected", "text"] ? .text : nil
    }

    /// "Cola", "cola aqui", "paste it here", "cola o que eu copiei".
    private static func isWhatWasCopied(_ words: [String]) -> Bool {
        var thing = Array(words.dropFirst())
        if ["aqui", "here"].contains(thing.last) { thing.removeLast() }
        return thing.isEmpty || pointing.contains(thing) || copied.contains(thing) || thing.count == 2 && pointers.contains(thing[0]) && ["texto", "text"].contains(thing[1])
    }

    private static let pointers: Set<String> = ["o", "esse", "este", "the", "this", "that"]
    private static let pointing: Set<[String]> = [["isso"], ["isto"], ["this"], ["that"], ["it"]]
    private static let selected: Set<[String]> = [
        ["a", "selecao"], ["o", "que", "esta", "selecionado"], ["o", "que", "selecionei"], ["o", "que", "eu", "selecionei"], ["the", "selection"],
        ["what", "is", "selected"], ["what", "s", "selected"], ["what", "i", "selected"],
    ]
    private static let copied: Set<[String]> = [
        ["o", "que", "esta", "copiado"], ["o", "que", "copiei"], ["o", "que", "eu", "copiei"], ["o", "texto", "copiado"], ["what", "i", "copied"],
        ["the", "copied", "text"],
    ]

    // MARK: - The page

    /// "Go down", "go up a bit", "go down the page". Not "go down the street".
    private static func wayOfThePage(_ words: [String]) -> Action? {
        guard words.first == "go" else { return nil }
        var way = Array(words.dropFirst())
        if way.count > 2, ["the", "this"].contains(way[way.count - 2]), ["page", "screen", "list", "document"].contains(way[way.count - 1]) { way.removeLast(2) }
        return CommandGrammar.wayAlone(way)
    }

    /// "Refresh the page", "recarrega essa aba", "dá um F5". Only in a browser: elsewhere the same keys may answer a message, and what is to be
    /// updated may be a table. "Atualiza" alone says too little.
    private static func refresh(_ words: [String], front: String?) -> Action? {
        guard KnownApplications.isBrowser(front), let verb = words.first else { return nil }
        let rest = Array(words.dropFirst())
        let isAsked: Bool
        switch verb {
        case "refresh", "reload":
            isAsked = rest.isEmpty || rest == ["page"] || rest.count == 2 && ["the", "this"].contains(rest[0]) && ["page", "tab", "site", "website"].contains(rest[1])
        case "recarrega", "recarregar", "atualiza", "atualizar":
            let recharges = verb.hasPrefix("recarrega")
            isAsked = rest.isEmpty && recharges || rest.count == 2 && ["a", "essa", "esta"].contains(rest[0]) && ["pagina", "aba", "guia"].contains(rest[1])
                || recharges && rest.count == 2 && ["o", "esse", "este"].contains(rest[0]) && rest[1] == "site"
        case "da", "de", "dar":
            var given = rest[...]
            if ["um", "1"].contains(given.first) { given = given.dropFirst() }
            let place = given.dropFirst()
            isAsked = ["refresh", "f5", "reload"].contains(given.first)
                && (place.isEmpty || place.count == 2 && ["na", "nessa", "nesta"].contains(place[place.startIndex]) && ["pagina", "aba", "guia"].contains(place.last))
        default: return nil
        }
        return isAsked ? press("r") : nil
    }

    // MARK: - The song before

    /// "Volta a música", "volta uma faixa", "go back a song", "go back to the previous song". "Volta umas três músicas" counts them.
    private static func songBefore(_ words: [String]) -> Bool {
        if words.starts(with: ["go", "back"]) {
            let rest = Array(words.dropFirst(2))
            return rest.count == 2 && ["a", "one", "1"].contains(rest[0]) && ["song", "track"].contains(rest[1])
                || rest == ["to", "the", "previous", "song"] || rest == ["to", "the", "previous", "track"]
        }
        return words.count == 3 && ["volta", "voltar"].contains(words[0]) && ["a", "essa", "esta", "uma", "1"].contains(words[1]) && ["musica", "faixa"].contains(words[2])
    }

    /// "Volta a música" with nothing playing asks for it to go on, and not for the one before.
    static func bringsTheMusicBack(_ request: [String]) -> Bool {
        let words = trimmed(request)
        return songBefore(words) && words[1] == "a"
    }

    // MARK: - A button by its name

    /// "Send" in "click the button Send" and in "click the Send button". Nil when what is left says which of them by its place ("the last button")
    /// or by what it does ("o botão de fechar").
    static func button(_ request: [String]) -> String? {
        var words = trimmed(request)
        guard let verb = words.first, ["clica", "clique", "click", "clik"].contains(verb) else { return nil }
        words.removeFirst()
        if let on = words.first, ["em", "no", "na", "on"].contains(on) { words.removeFirst() }
        words = TextNormalizer.words(TextNormalizer.stripLeadingArticle(words.joined(separator: " ")))
        guard words.count > 1, words.isDisjoint(with: ["de", "da", "do"]) else { return nil }
        if ["botao", "button"].contains(words[0]) { return words.dropFirst().joined(separator: " ") }
        guard words.removeLast() == "button" else { return nil }
        let isAPlace = words.count == 1 && (CommandGrammar.positionWords.subtracting(["next", "previous"]).contains(words[0]) || words[0].allSatisfy(\.isNumber))
        return isAPlace ? nil : words.joined(separator: " ")
    }

    // MARK: - For whom

    /// How many words at the end only say that it is for whoever asks: "aumenta o volume pra mim", "mute the sound for me". None where they say to
    /// whom something goes or is said, "passa a música pra mim", "repete isso pra mim", nor after one word alone: "volta pra mim".
    static func lengthOfForMe(_ words: [String]) -> Int {
        guard words.count > 3, [["pra", "mim"], ["para", "mim"], ["for", "me"]].contains(Array(words.suffix(2))), let verb = words.first,
              !toSomebody.contains(verb) else { return 0 }
        return 2
    }
    private static let toSomebody: Set<String> = [
        "passa", "passe", "passar", "pass", "manda", "mande", "mandar", "send", "envia", "envie", "enviar", "repete", "repita", "repetir", "repeat", "again", "de", "da",
        "fala", "fale", "diz", "diga", "tell", "say", "le", "leia", "read", "escreve", "escreva", "digita", "digite", "write", "type", "anota", "anote", "note", "traz", "traga",
        "bring", "liga", "ligue", "call", "vem", "come", "pergunta", "pergunte", "ask", "responde", "responda", "answer",
    ]
}

extension FastPathEngine {
    /// The keys of "copia isso" and "cola aqui" on this screen. They are judged as what a model chooses (`CalledOnScreen`), and so are no decision of
    /// the grammar.
    public func clipboardOrder(_ transcript: Transcript, on screen: AccessibilitySnapshot) -> Action? {
        orders(in: transcript).lazy.compactMap { CalledOrder.clipboard($0, on: screen, system: system) }.first
    }

    /// The name, normalized, of the button that `transcript` asks to click.
    public func buttonAsked(_ transcript: Transcript) -> String? { orders(in: transcript).lazy.compactMap(CalledOrder.button).first }

    /// Whether `transcript` asks for the music back, which with nothing playing is to go on with it.
    public func bringsTheMusicBack(_ transcript: Transcript) -> Bool { orders(in: transcript).contains(where: CalledOrder.bringsTheMusicBack) }

    /// What whoever called asks for: "go down", which is no application, "refresh", "volta a música" and, where the rest of the grammar found no whole
    /// order (`decision`), "open up Notes" and, without its end, "aumenta o volume pra mim".
    func calledOrder(
        _ transcript: Transcript, after decision: FastPathDecision, sessionOpen: Bool, snapshot: AccessibilitySnapshot?, lastActionLine: String?
    ) -> FastPathDecision? {
        guard isCalledOrder(transcript) else { return nil }
        let isRead = Self.isWholeOrder(decision)
        let isNamed = Addressing.stripWake(normalized: TextNormalizer.normalize(transcript.text), original: transcript.text, config: config).hasWakeWord
        let asked = withoutCourtesy(restored(transcript), isWhole: true), readings = readings(of: asked)
        for words in readings {
            let order = Array(words.dropLast(Self.lengthOfForMe(readings))), isOpenUp = !isRead && order.count > 2 && order[0] == "open" && order[1] == "up"
            guard let order = (isOpenUp ? grammar.wholeNameOpening(Array(order.dropFirst(2))) : nil).map({ CalledOrder(action: $0) })
                    ?? CalledOrder.read(order, front: snapshot?.app.bundleID ?? appResolver?.frontBundleID()) else { continue }
            return FastPathDecision(addressed: true, stop: false, route: .local, actions: order.action.map { [$0] } ?? [],
                                    reason: isNamed ? .wakeWord : .openSessionCommand, intent: order.intent)
        }
        let tokens = LiveSpeechTokens(asked.text), tail = Self.lengthOfForMe(readings)
        guard !isRead, tail > 0, tokens.tokens.count > tail else { return nil }
        var rest = asked
        rest.text = tokens.text(of: 0..<(tokens.tokens.count - tail))
        let order = evaluateRestored(rest, sessionOpen: sessionOpen || isNamed, snapshot: snapshot, lastActionLine: lastActionLine)
        return !order.stop && Self.isWholeOrder(order) ? order : nil
    }

    /// Whether these are words that whoever called the assistant orders: by a key, by typing or by its name. Said in a room they are nobody's order,
    /// also when they were judged one (`Transcript.isJudgedRequest`). "Copia isso?" asks back, "pode copiar isso?" is polite, and what is between
    /// quotes is a text.
    public func isCalledOrder(_ transcript: Transcript) -> Bool {
        let words = Addressing.stripWake(normalized: TextNormalizer.normalize(transcript.text), original: transcript.text, config: config)
        return transcript.isFinal && (transcript.origin.isDeliberate || words.hasWakeWord) && !Self.isAskedBackOrQuoted(words.originalRemainder ?? transcript.text)
    }

    /// `said`: the request as it was written, with no name of the assistant's.
    public static func isAskedBackOrQuoted(_ said: String) -> Bool {
        isQuoted(said)
            || said.contains("?") && !(StopPhrases.endsAsAQuestion(said) && isPolite(TextNormalizer.words(TextNormalizer.normalize(said))))
    }

    /// What is between quotes is a text, whatever it says.
    public static func isQuoted(_ said: String) -> Bool { said.contains(where: "\"“”«»".contains) }

    /// "Pode copiar isso?", "now can you go down?".
    private static func isPolite(_ words: [String]) -> Bool {
        let opening = words.prefix(5)
        return !opening.isDisjoint(with: politeModals)
            || zip(opening, opening.dropFirst()).contains { ["can", "could", "would", "will"].contains($0) && $1 == "you" }
    }

    /// The words of a called order, as each way the grammar has of reading them leaves them; none when it is no such order.
    private func orders(in transcript: Transcript) -> [[String]] {
        guard isCalledOrder(transcript) else { return [] }
        let readings = readings(of: withoutCourtesy(restored(transcript), isWhole: true))
        return readings.map { $0.dropLast(Self.lengthOfForMe(readings)) }
    }

    /// `asked`, and `asked` without each of the words it only starts with, in the plain form and without "pode" and "can you".
    private func readings(of asked: Transcript) -> [[String]] {
        ([asked] + withoutLeadWords(asked)).map { said in
            let stripped = Addressing.stripWake(normalized: TextNormalizer.normalize(said.text), original: said.text, config: config)
            let order = stripped.originalRemainder ?? said.text
            return TextNormalizer.words(Self.stripRequestLeadIns(TextNormalizer.normalize(FormalOrder.plain(order) ?? order)))
        }
    }

    /// With "agora passa a música pra mim", what is said to whom is in one reading and not in the other.
    private static func lengthOfForMe(_ readings: [[String]]) -> Int { readings.map(CalledOrder.lengthOfForMe).min() ?? 0 }
}

private extension Collection where Element: Hashable {
    func isDisjoint(with others: Set<Element>) -> Bool { !contains(where: others.contains) }
}
