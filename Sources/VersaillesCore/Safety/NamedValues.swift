import Foundation

/// A value written or said beside the name of what it is: "a senha é …", "CPF: …", "pin do cartão 4821", `{"code": "482913"}`.
///
/// Read word by word, on a screen and in what is written down alike. Each name looks a few words ahead and a value ends where its blank
/// or quote is, found beforehand for every place, so the time grows with the length of the text and no faster, whatever is repeated in it.
package struct NamedValues {
    enum Kind {
        case password, code, document, card
    }

    struct Found {
        var range: NSRange
        var kind: Kind
    }

    private struct Token {
        enum Shape {
            case word, blank, mark
        }

        var shape: Shape
        var start: Int
        var end: Int
        /// The mark itself.
        var mark: Unicode.Scalar = " "
        /// The word in small letters without accents, when it is short enough to be one looked for.
        var word = ""
        var hasDigit = false
        var allDigits = false
        /// "é", which "e" is not.
        var isVerb = false
        /// Written as "%20" or "%3D" in an address.
        var encoded = false
    }

    private let units: [UInt16]
    private var tokens: [Token] = []
    /// Where a value starting at each token ends: in running text at a blank or a quote, in an address also at "&", "#" and "+".
    private var plainEnd: [Int] = []
    private var addressEnd: [Int] = []
    private var found: [Found] = []

    /// In the order of the text, none sharing anything with another.
    static func found(in text: String) -> [Found] {
        var reader = NamedValues(text)
        reader.read()
        return reader.found.sorted { $0.range.location < $1.range.location }.reduce(into: []) { ranges, next in
            if let last = ranges.last, next.range.location < NSMaxRange(last.range) {
                ranges[ranges.count - 1].range = NSUnionRange(last.range, next.range)
            } else {
                ranges.append(next)
            }
        }
    }

    // MARK: - Words

    private static let passwordNames = ["senha", "password", "passwd"]
    private static let codeNames: Set<String> = ["pin", "codigo", "code", "otp", "2fa", "passcode", "cvv", "cvc"]
    private static let documentNames: Set<String> = ["cpf", "cnh", "nis", "pis", "pasep"]
    private static let cardNames: Set<String> = ["cartao", "card"]

    /// What may stand between "senha" and a value said with no "é" or colon.
    private static let passwordFillers: Set<String> = [
        "de", "do", "da", "dos", "das", "e", "para", "pra", "wifi", "wi", "fi", "rede", "banco", "email", "mail", "conta", "cartao", "app",
        "vai", "ser", "ficou", "my", "the", "for", "of",
    ]
    private static let codeFillers: Set<String> = [
        "de", "do", "da", "verificacao", "seguranca", "acesso", "confirmacao", "cartao", "sms",
    ]
    /// Words of a screen that ask for a password, or say something of one, and are none. What describes one is in `PlainPassword`.
    private static let notPasswords: Set<String> = [
        "obrigatoria", "obrigatorio", "muito", "pessoal", "intransferivel", "fraca", "forte", "incorreta", "incorreto", "incorrect", "invalida",
        "invalid", "required", "necessaria", "wrong", "too", "weak", "manager", "gerenciador", "abra", "acesse", "clique", "digite", "va",
        "toque", "use", "crie", "escolha", "informe", "open", "click", "tap", "enter", "choose", "create", "minimo", "deve", "precisa", "must",
        "the", "sua", "seu", "your", "uma", "nao", "not", "opcional", "optional", "show", "hide", "mostrar", "ocultar", "esqueci", "esqueceu",
        "forgot", "diferente", "different", "incorrectly", "expirada", "expired",
    ]

    // MARK: - Reading the text into words

    private init(_ text: String) {
        units = Array(text.utf16)
        var index = 0
        var word = ""
        var letters = 0
        while index < units.count {
            var (scalar, width) = SecretPatternMatcher.scalar(at: index, in: units)
            var encoded = false
            if scalar == "%", let decoded = percent(at: index) {
                (scalar, width) = decoded
                encoded = true
            }
            let properties = scalar.properties
            if properties.isWhitespace || (0x200B...0x200D).contains(scalar.value) || scalar.value == 0x2060 || scalar.value == 0xFEFF {
                if let last = tokens.indices.last, tokens[last].shape == .blank {
                    tokens[last].end = index + width
                } else {
                    tokens.append(Token(shape: .blank, start: index, end: index + width, encoded: encoded))
                }
            } else if properties.isAlphabetic || properties.generalCategory == .decimalNumber
                || properties.generalCategory == .nonspacingMark {
                if tokens.last?.shape != .word {
                    tokens.append(Token(shape: .word, start: index, end: index, allDigits: true))
                    word = ""
                    letters = 0
                }
                let last = tokens.count - 1
                tokens[last].end = index + width
                if properties.generalCategory == .decimalNumber {
                    tokens[last].hasDigit = true
                } else {
                    tokens[last].allDigits = false
                }
                // "é", or "e" with its accent after it.
                if letters == 0 { tokens[last].isVerb = scalar == "é" || scalar == "É" }
                if scalar.value == 0x301, letters == 1, word == "e" { tokens[last].isVerb = true }
                if properties.generalCategory != .nonspacingMark {
                    letters += 1
                    if letters > 1 { tokens[last].isVerb = false }
                    if letters <= 24 { word.unicodeScalars.append(Self.plain(scalar)) }
                    tokens[last].word = letters <= 24 ? word : ""
                }
            } else {
                tokens.append(Token(shape: .mark, start: index, end: index + width, mark: scalar, encoded: encoded))
            }
            index += width
        }
        plainEnd = [Int](repeating: units.count, count: tokens.count)
        addressEnd = plainEnd
        var plain = units.count, address = units.count
        for place in tokens.indices.reversed() {
            let token = tokens[place]
            if token.shape == .blank || isMark(place, "\"") || (isMark(place, "\\") && isMark(place + 1, "\"")) {
                plain = token.start
                address = token.start
            } else if isMark(place, "&"), place + 2 < tokens.count, tokens[place + 1].shape == .word, isMark(place + 2, "=") {
                plain = token.start
                address = token.start
            } else if isMark(place, "&") || isMark(place, "#") || isMark(place, "+") {
                address = token.start
            }
            plainEnd[place] = plain
            addressEnd[place] = address
        }
    }

    /// "%20", "%3A", and the two bytes of an accented letter, "%C3%A9".
    private func percent(at index: Int) -> (Unicode.Scalar, Int)? {
        func byte(_ at: Int) -> UInt32? {
            guard at + 2 < units.count, units[at] == 37, let high = Self.hex(units[at + 1]), let low = Self.hex(units[at + 2]) else { return nil }
            return high * 16 + low
        }
        guard let first = byte(index) else { return nil }
        if first < 0x80 { return (Unicode.Scalar(UInt8(first)), 3) }
        guard first == 0xC2 || first == 0xC3, let second = byte(index + 3), (0x80...0xBF).contains(second),
              let scalar = Unicode.Scalar((first & 0x1F) << 6 | (second & 0x3F)) else { return nil }
        return (scalar, 6)
    }

    private static func hex(_ unit: UInt16) -> UInt32? {
        switch unit {
        case 48...57: return UInt32(unit) - 48
        case 65...70: return UInt32(unit) - 55
        case 97...102: return UInt32(unit) - 87
        default: return nil
        }
    }

    private static func plain(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        if scalar.value < 0x80 { return (65...90).contains(scalar.value) ? Unicode.Scalar(UInt8(scalar.value + 32)) : scalar }
        switch scalar {
        case "á", "à", "â", "ã", "ä", "Á", "À", "Â", "Ã", "Ä": return "a"
        case "é", "è", "ê", "ë", "É", "È", "Ê", "Ë": return "e"
        case "í", "ì", "î", "ï", "Í", "Ì", "Î", "Ï": return "i"
        case "ó", "ò", "ô", "õ", "ö", "Ó", "Ò", "Ô", "Õ", "Ö": return "o"
        case "ú", "ù", "û", "ü", "Ú", "Ù", "Û", "Ü": return "u"
        case "ç", "Ç": return "c"
        default: return scalar
        }
    }

    private func isMark(_ place: Int, _ mark: Unicode.Scalar) -> Bool {
        place >= 0 && place < tokens.count && tokens[place].shape == .mark && tokens[place].mark == mark
    }

    /// The word at `place`, or nothing.
    private func word(_ place: Int) -> String {
        place >= 0 && place < tokens.count && tokens[place].shape == .word ? tokens[place].word : ""
    }

    private func next(after place: Int) -> Int {
        var at = place + 1
        while at < tokens.count, tokens[at].shape == .blank { at += 1 }
        return at
    }

    private func isVerb(_ place: Int) -> Bool {
        let word = word(place)
        return word == "is" || word == "ficou" || (word == "e" && tokens[place].isVerb)
    }

    private static func isPasswordName(_ word: String) -> Bool {
        // "Minhasenha" is one; "1Password" is a program.
        word == "pwd" || word == "senhas" || (word.first?.isLetter == true && passwordNames.contains { word.hasSuffix($0) })
    }

    // MARK: - Names and their values

    private mutating func read() {
        // The last word of "<redacted:credit-card>" names nothing.
        for place in tokens.indices where tokens[place].shape == .word && !isMark(place + 1, ">") {
            let word = tokens[place].word
            if Self.isPasswordName(word) {
                password(named: place)
            } else if Self.codeNames.contains(word) {
                code(named: place)
            } else if Self.documentNames.contains(word) {
                number(named: place, kind: .document, words: 6)
            } else if Self.cardNames.contains(word) {
                number(named: place, kind: .card, words: 5)
            } else if tokens[place].allDigits {
                codeSaidFirst(at: place)
            }
        }
    }

    /// Marks that stand between a name and its value without ending the sentence.
    private static let between: Set<Unicode.Scalar> = ["+", "_", "-", "/", "(", ")", "[", "]", "\"", "'", "\\", "*", "“", "”", "‘", "’", "#", "|", ">"]

    /// Where the value of the password named at `name` starts: after "é", "is" or a colon up to five words away, or right there with a
    /// number in it.
    private mutating func password(named name: Int) {
        var place = name + 1
        var words = 0
        var onlyFillers = true
        while place < tokens.count {
            let token = tokens[place]
            switch token.shape {
            case .blank:
                place += 1
            case .mark:
                if token.mark == ":" || token.mark == "=" { return passwordValue(after: place, named: name) }
                guard Self.between.contains(token.mark) else { return }
                place += 1
            case .word:
                if isVerb(place) { return passwordValue(after: place, named: name) }
                if token.word == "vai", word(next(after: place)) == "ser" { return passwordValue(after: next(after: place), named: name) }
                if onlyFillers, token.hasDigit, cover(from: place, address: inAddress(name, place), atLeast: 4) { return }
                words += 1
                if words > 5 { return }
                onlyFillers = onlyFillers && Self.passwordFillers.contains(token.word)
                place += 1
            }
        }
    }

    private mutating func passwordValue(after connector: Int, named name: Int) {
        var place = connector + 1
        var address = false
        while place < tokens.count {
            let token = tokens[place]
            if token.shape == .blank {
                address = address || token.encoded
                place += 1
            } else if isVerb(place) {
                place += 1
            } else if token.shape == .mark, [":", "=", "+", "\"", "'", "\\", "“", "‘", "("].contains(token.mark) {
                address = address || (token.mark == "+" && tokens[place - 1].shape != .blank)
                place += 1
            } else {
                break
            }
        }
        guard place < tokens.count else { return }
        // "senha: senha é …": the second name has its own value.
        if Self.isPasswordName(word(place)) {
            let after = next(after: place)
            if isMark(after, ":") || isMark(after, "=") || isVerb(after) { return }
        }
        let opening: Unicode.Scalar? = tokens[place - 1].shape == .mark ? tokens[place - 1].mark : nil
        if let opening, let end = closing(opening, from: place) {
            add(tokens[place].start, end, .password, atLeast: 3)
        } else {
            _ = cover(from: place, address: address || inAddress(name, place), atLeast: 3)
        }
    }

    private func inAddress(_ name: Int, _ value: Int) -> Bool {
        isMark(name - 1, "?") || isMark(name - 1, "&") || tokens[value - 1].encoded || (isMark(value - 1, "+") && tokens[value - 2].shape != .blank)
    }

    /// The end of a quoted value, on the same line and not far.
    private func closing(_ opening: Unicode.Scalar, from place: Int) -> Int? {
        let close: Unicode.Scalar
        switch opening {
        case "\"": close = "\""
        case "'": close = "'"
        case "“": close = "”"
        case "‘": close = "’"
        default: return nil
        }
        var at = place
        while at < tokens.count, tokens[at].start - tokens[place].start <= 80 {
            if isMark(at, close) { return isMark(at - 1, "\\") ? tokens[at - 1].start : tokens[at].start }
            if tokens[at].shape == .blank, units[tokens[at].start..<tokens[at].end].contains(where: { $0 == 10 || $0 == 13 }) { return nil }
            at += 1
        }
        return nil
    }

    /// Whether there was a value to cover.
    private mutating func cover(from place: Int, address: Bool, atLeast: Int) -> Bool {
        let start = tokens[place].start
        var end = address ? addressEnd[place] : plainEnd[place]
        guard end - start >= atLeast else { return false }
        if end - start <= 24 {
            var written = String.UnicodeScalarView()
            for scalar in String(decoding: units[start..<end], as: UTF16.self).unicodeScalars { written.append(Self.plain(scalar)) }
            let value = String(written).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?)]}>"))
            // Nothing is under a row of stars.
            if value.count < atLeast || Self.notPasswords.contains(value) || PlainPassword.describing.contains(value)
                || value.allSatisfy({ "*•·.-_".contains($0) }) { return false }
        }
        // The full stop of the sentence is not of a password that is a common word; after anything else it goes with it, as `PlainPassword`
        // takes it.
        if units[end - 1] == 46, end - start <= 32 {
            let word = String(decoding: units[start..<end - 1], as: UTF16.self)
            if word.allSatisfy({ $0.isLetter || $0 == "-" }), !word.dropFirst().contains(where: \.isUppercase) { end -= 1 }
        }
        if units[start..<end].starts(with: "<redacted".utf16) { return false }
        // A card or a document said in groups goes whole.
        if tokens[place].hasDigit, let run = digits(from: place, separators: Self.inOneLine, gap: 1), run.count >= 11 {
            end = max(end, run.end)
        }
        add(start, end, .password, atLeast: atLeast)
        return true
    }

    private mutating func add(_ start: Int, _ end: Int, _ kind: Kind, atLeast: Int = 1) {
        guard end - start >= atLeast, !units[start..<end].starts(with: "<redacted".utf16) else { return }
        found.append(Found(range: NSRange(location: start, length: end - start), kind: kind))
    }

    private static let publicCodeBefore: Set<String> = [
        "zip", "postal", "cep", "promo", "promotional", "promocional", "coupon", "cupom",
        "discount", "desconto", "country", "pais", "area", "dial", "product", "produto",
        "item", "sku", "bar", "barcode", "barras", "qr", "error", "erro", "status",
        "source", "fonte", "color", "colour", "cor", "class", "course", "curso", "turma",
        "language", "lang", "idioma", "airport", "aeroporto", "booking", "reserva", "vs",
    ]
    private static let publicCodeAfter: Set<String> = ["postal", "cep"]
    private static let publicCodeOf: Set<String> = [
        "produto", "barras", "area", "erro", "desconto", "pais", "cor", "curso", "turma",
        "idioma", "aeroporto", "reserva", "status", "fonte", "item", "cupom", "promo", "qr",
        "product", "bar", "error", "discount", "country", "color", "colour", "course", "class",
        "language", "airport", "booking", "source",
    ]

    /// Whether any code label inside `text` names a public (non-secret) code such as a ZIP, promo, or error code.
    package static func isPublicCode(in text: String) -> Bool {
        let reader = NamedValues(text)
        return reader.tokens.indices.contains { index in
            reader.tokens[index].shape == .word
                && ["code", "codigo", "codice"].contains(reader.tokens[index].word)
                && reader.isPublicCode(index)
        }
    }

    /// "Zip code", "error code", "código postal", "código de barras": no secret.
    private func isPublicCode(_ name: Int) -> Bool {
        var before = name - 1
        while before >= 0, tokens[before].shape == .blank || isMark(before, "_") || isMark(before, "-") { before -= 1 }
        if Self.publicCodeBefore.contains(word(before)) { return true }
        var after = name + 1
        while after < tokens.count, tokens[after].shape == .blank || isMark(after, "_") { after += 1 }
        if Self.publicCodeAfter.contains(word(after)) { return true }
        return ["de", "do", "da", "of"].contains(word(after)) && Self.publicCodeOf.contains(word(next(after: after)))
    }

    private mutating func code(named name: Int) {
        guard !isPublicCode(name) else { return }
        var place = name + 1
        var words = 0
        var onlyFillers = true
        while place < tokens.count {
            let token = tokens[place]
            switch token.shape {
            case .blank:
                place += 1
            case .mark:
                if token.mark == ":" || token.mark == "=" { return codeValue(after: place, named: name) }
                guard Self.between.contains(token.mark) else { return }
                place += 1
            case .word:
                if isVerb(place) { return codeValue(after: place, named: name) }
                if token.hasDigit {
                    if onlyFillers { coverCode(at: place, fewest: fewestDigits(of: name, before: place)) }
                    return
                }
                words += 1
                if words > 3 { return }
                onlyFillers = onlyFillers && Self.codeFillers.contains(token.word)
                place += 1
            }
        }
    }

    /// The code on the back of a card has three.
    private func fewestDigits(of name: Int, before value: Int) -> Int {
        tokens[name].word == "cvv" || tokens[name].word == "cvc" || (name..<value).contains { word($0) == "seguranca" } ? 3 : 4
    }

    private mutating func codeValue(after connector: Int, named name: Int) {
        var place = connector + 1
        while place < tokens.count {
            let token = tokens[place]
            guard token.shape == .blank || (token.shape == .mark && (token.mark == ":" || token.mark == "=" || Self.between.contains(token.mark))) else { break }
            place += 1
        }
        guard place < tokens.count, tokens[place].hasDigit else { return }
        // In an address the value may be letters and digits.
        if isMark(place - 1, "="), !tokens[place].allDigits {
            var run = 0
            for unit in units[tokens[place].start..<tokens[place].end] {
                run = (48...57).contains(unit) ? run + 1 : 0
                if run == 4 { return add(tokens[place].start, addressEnd[place], .code) }
            }
            return
        }
        coverCode(at: place, fewest: fewestDigits(of: name, before: place))
    }

    /// Four to eight digits, or three and three.
    private mutating func coverCode(at place: Int, fewest: Int) {
        // "pin: 4111 1111 …": what is there is a card, and goes whole.
        if let card = card(from: place) { return add(card.start, card.end, .code) }
        let token = tokens[place]
        guard token.allDigits else { return }
        let length = token.end - token.start
        if length == 3, place + 2 < tokens.count, tokens[place + 1].end - tokens[place + 1].start == 1,
           tokens[place + 1].shape == .blank || isMark(place + 1, "-"), tokens[place + 2].allDigits,
           tokens[place + 2].end - tokens[place + 2].start == 3 {
            add(token.start, tokens[place + 2].end, .code)
        } else if (fewest...8).contains(length) {
            add(token.start, token.end, .code)
        }
    }

    /// "482913 é seu código".
    private mutating func codeSaidFirst(at place: Int) {
        let token = tokens[place]
        guard (4...8).contains(token.end - token.start) else { return }
        var at = next(after: place)
        guard at < tokens.count, isVerb(at) else { return }
        at = next(after: at)
        if word(at) == "o" { at = next(after: at) }
        guard ["seu", "sua", "your"].contains(word(at)) else { return }
        at = next(after: at)
        if ["verification", "security"].contains(word(at)) { at = next(after: at) }
        if Self.codeNames.contains(word(at)) { add(token.start, token.end, .code) }
    }

    private static let inOneLine: Set<Unicode.Scalar> = [" ", "\u{A0}", ".", "-", "+"]

    private struct Digits {
        var count: Int
        var end: Int
    }

    /// The digits from the first one of the word at `place` on, with no more than `gap` separators between two. Stops at forty.
    private func digits(from place: Int, separators: Set<Unicode.Scalar>?, gap: Int) -> Digits? {
        var at = tokens[place].start
        var count = 0, end = at, apart = 0
        while at < units.count, count < 40 {
            var (scalar, width) = SecretPatternMatcher.scalar(at: at, in: units)
            if scalar == "%", let decoded = percent(at: at) { (scalar, width) = decoded }
            if scalar.properties.generalCategory == .decimalNumber {
                count += 1
                end = at + width
                apart = 0
            } else if count > 0 {
                let separates = separators?.contains(scalar) ?? Self.separatesDigits(scalar)
                apart += 1
                if !separates || apart > gap { break }
            }
            at += width
        }
        return count > 0 ? Digits(count: count, end: end) : nil
    }

    /// Any blank, a line's end too, a dash, or a mark people write between the groups of a number.
    private static func separatesDigits(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isWhitespace || scalar.properties.generalCategory == .format { return true }
        switch scalar.value {
        case 0x2C, 0x2D, 0x2E, 0x2F, 0x5F, 0x7C, 0xB7, 0x2010...0x2015, 0x2022, 0x2212: return true
        default: return false
        }
    }

    private struct Group {
        var start: Int
        var end: Int
        var count = 1
        /// The first two digits.
        var head: Int
        /// The marks between it and the one before, rolled into one number: zero for blanks alone.
        var joint: Int
    }

    /// The groups of digits from the first one of the word at `place` on: as many as a card, a date or a telephone needs. The groups of a
    /// card are also shown apart by ":", "*" or "…", in an address by "+", and one indented under the other.
    private func groups(from place: Int, telephone: Bool = false) -> [Group] {
        groups(at: tokens[place].start, telephone: telephone)
    }

    private func groups(at offset: Int, telephone: Bool) -> [Group] {
        var at = offset
        var groups: [Group] = []
        var joint = 0, apart = 0
        while at < units.count {
            var (scalar, width) = SecretPatternMatcher.scalar(at: at, in: units)
            if scalar == "%", let decoded = percent(at: at) { (scalar, width) = decoded }
            if scalar.properties.generalCategory == .decimalNumber {
                let value = Int(scalar.properties.numericValue ?? 0)
                if let last = groups.indices.last, apart == 0 {
                    groups[last].end = at + width
                    groups[last].count += 1
                    if groups[last].count == 2 { groups[last].head = groups[last].head * 10 + value }
                    if groups[last].count > 19 { break }
                } else {
                    // A card goes on after a first group of four; a date begins with one of one or two.
                    if groups.count == 6 || !telephone && (groups.count == 1 && (groups[0].count == 3 || groups[0].count > 4)
                        || groups.count == 3 && groups[0].count < 3) { break }
                    groups.append(Group(start: at, end: at + width, head: value, joint: joint))
                    joint = 0
                    apart = 0
                }
            } else if !groups.isEmpty {
                guard apart < 8, Self.separatesDigits(scalar) || scalar == ":" || scalar == "*" || scalar == "…" || scalar == "+"
                    || telephone && (scalar == "(" || scalar == ")") else { break }
                apart += 1
                if !scalar.properties.isWhitespace, scalar.properties.generalCategory != .format { joint = joint &* 0x110000 &+ Int(scalar.value) }
            }
            at += width
        }
        return groups
    }

    /// "+5511912345678" is a telephone.
    private func followsAPlus(_ start: Int) -> Bool {
        guard start > 0, units[start - 1] == 43 else { return false }
        return start == 1 || [9, 10, 13, 32, 58, 160].contains(units[start - 2])
    }

    /// Where the date, or the telephone, that begins at `start` ends: neither is the number of a document. A telephone is told by a "+" and
    /// a country code apart from the rest, in fifteen digits at most; in one piece after a "+" it is not told from any other number.
    private func endOfDateOrTelephone(from place: Int, at start: Int) -> Int? {
        if followsAPlus(start) {
            let groups = groups(from: place, telephone: true)
            guard groups.count > 1, groups[0].count < 4 else { return nil }
            var digits = 0
            return groups.prefix { digits += $0.count; return digits <= 15 }.last?.end
        }
        let groups = groups(from: place)
        guard groups.count > 1, groups[0].count < 3, groups[1].joint == 0x2F else { return nil }
        return groups.count > 2 && groups[2].joint == 0x2F ? groups[2].end : groups[1].end
    }

    /// Where the telephone that begins with the "+" word at `place` ends, when it is one.
    private func endOfTelephone(after plus: Int) -> Int {
        guard plus + 1 < tokens.count, tokens[plus + 1].hasDigit, followsAPlus(tokens[plus + 1].start) else { return 0 }
        return endOfDateOrTelephone(from: plus + 1, at: tokens[plus + 1].start) ?? 0
    }

    /// Where "120.45678.90-0", a PIS or a NIS written whole, ends.
    private func endOfPIS(from place: Int) -> Int? {
        guard tokens[place].end - tokens[place].start == 3 else { return nil }
        let groups = groups(from: place, telephone: true)
        guard groups.count > 3, groups[0].count == 3, groups[1].count == 5, groups[2].count == 2, groups[3].count == 1,
              groups[1].joint == 0x2E, groups[2].joint == 0x2E, groups[3].joint == 0x2D else { return nil }
        return groups[3].end
    }

    /// The last token of what starts at `place` and ends at `end`.
    private func lastWord(from place: Int, before end: Int) -> Int {
        var last = place
        while last + 1 < tokens.count, tokens[last + 1].start < end { last += 1 }
        return last
    }

    /// Where "10:00", or "às 10:00:30", ends when it comes right after the date that ends at `place`: it is part of when.
    private func endOfTime(after place: Int) -> Int? {
        var hour = next(after: place)
        if word(hour) == "as" { hour = next(after: hour) }
        var last = hour
        while last + 2 < tokens.count, last < hour + 4, isMark(last + 1, ":"), tokens[last + 2].allDigits,
              tokens[last + 2].end - tokens[last + 2].start == 2 { last += 2 }
        // "30/12" after a colon is a date again, read as one.
        guard last > hour, tokens[hour].allDigits, tokens[hour].end - tokens[hour].start <= 2, !isMark(last + 1, "/") else { return nil }
        return tokens[last].end
    }

    /// A number written as a card is, whatever its last digit: in one piece of thirteen to nineteen digits, or in the groups a card is
    /// shown in with the same mark all through, and starting as the cards in use do. A date, a time, an amount or a telephone is none.
    private func card(from place: Int) -> (start: Int, end: Int)? {
        let groups = groups(from: place)
        guard let first = groups.first, first.count > 1 else { return nil }
        guard (30...69).contains(first.head) || (22...27).contains(first.head) else { return nil }
        if (13...19).contains(first.count) { return followsAPlus(first.start) ? nil : (first.start, first.end) }
        guard first.count == 4, groups.count > 2 else { return nil }
        if groups[1].count == 6, (4...5).contains(groups[2].count), groups[1].joint == groups[2].joint { return (first.start, groups[2].end) }
        guard groups.count > 3, groups[1].count == 4, groups[2].count == 4, (1...4).contains(groups[3].count),
              groups[2].joint == groups[1].joint, groups[3].joint == groups[1].joint else { return nil }
        // Nineteen digits, or a card with the three of its back.
        if groups.count > 4, groups[3].count == 4, groups[4].count == 3, groups[4].joint == groups[1].joint { return (first.start, groups[4].end) }
        return (first.start, groups[3].end)
    }

    /// The number of a document or a card: whatever its last digits, when its name is beside it.
    private mutating func number(named name: Int, kind: Kind, words most: Int) {
        var place = name + 1
        var words = 0
        // Where the last telephone ends that began inside what was passed over as one.
        var telephones = 0
        while place < tokens.count {
            let token = tokens[place]
            switch token.shape {
            case .blank:
                place += 1
            case .mark:
                // A sentence that ends there ("CPF obrigatório. Protocolo …") is over; "n. 12" is not.
                if token.mark == "!" || token.mark == "?" || token.mark == ";" { return }
                if token.mark == ".", place + 1 < tokens.count, tokens[place + 1].shape == .blank, word(place - 1).count > 3 { return }
                place += 1
            case .word:
                // The next name of the kind reads what follows it.
                if (kind == .card ? Self.cardNames : Self.documentNames).contains(token.word) { return }
                if token.hasDigit {
                    var start = token.start
                    while start < token.end {
                        let (scalar, width) = SecretPatternMatcher.scalar(at: start, in: units)
                        if scalar.properties.generalCategory == .decimalNumber { break }
                        start += width
                    }
                    if kind == .card {
                        if let card = card(from: place) { return add(card.start, card.end, kind) }
                    } else if let end = endOfDateOrTelephone(from: place, at: start) {
                        // Passed over whole, as one word, and a date with its time.
                        let end = followsAPlus(start) ? end : endOfTime(after: lastWord(from: place, before: end)) ?? end
                        while place + 1 < tokens.count, tokens[place + 1].start < end {
                            place += 1
                            if isMark(place, "+") { telephones = max(telephones, endOfTelephone(after: place)) }
                            if tokens[place].hasDigit, let pis = endOfPIS(from: place) { add(tokens[place].start, pis, kind) }
                        }
                    } else if let run = digits(from: place, separators: nil, gap: 4), (9...14).contains(run.count), run.end > telephones,
                              !(run.end - token.start > 3 && units[run.end - 3] == 44) {
                        // "1.234.567,89" is money.
                        return add(start, run.end, kind)
                    }
                }
                words += 1
                if words > most { return }
                place += 1
            }
        }
    }
}
