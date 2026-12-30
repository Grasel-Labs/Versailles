import Foundation

/// What a page says of paying, read once for all its controls: what there is to pay, what to pay it with, and the warnings that going on charges.
/// Whether the page may charge is the first half of the rule of "Comprar ou pagar"; what the control says of itself (`PurchaseClick.says`) is the other.
public struct PaymentReading: Sendable {
    public enum Answer: Sendable {
        case no
        /// A total with nothing to pay it with, or the other way round: it charges if what was not read has the rest.
        case half
        case charges
    }

    private enum Kind {
        /// "Total: R$ 172,80", an amount typed in "Valor"; a price by itself; one in the name of a product, which counts beside the button.
        case total, bare, price
        /// The end of a card; its field and an option that is marked; "Forma de pagamento: Pix", which people also tell each other; and "Pix" by
        /// itself, which every shop has at the foot of its pages, and which pays only what is due.
        case card, chosen, way, named
        case cookies, message
    }
    private struct Sign: Sendable {
        var kind: Kind, index: Int, page: Int, frame: Rect?, text: String
    }

    private struct Detail: Sendable {
        var index: Int, page: Int, text: String
    }

    private struct Sentence: Sendable {
        var texts: [String], index: Int, page: Int, frame: Rect?
    }
    /// Lazy caches for work needed only when a button asks: warning classification and approval-binding details.
    private final class Warnings: @unchecked Sendable {
        enum Word { case warning, terms, nothing }
        private let lock = NSLock()
        private var found: [Int: Word] = [:]
        private var foundDetails: [Detail]?

        func word(of sentence: Sentence, at place: Int) -> Word {
            lock.lock()
            defer { lock.unlock() }
            if let known = found[place] { return known }
            let word: Word = sentence.texts.contains(where: ChargeNotice.warns) ? .warning : sentence.texts.contains(where: ChargeNotice.sumsUp) ? .terms : .nothing
            found[place] = word
            return word
        }

        func details(elements: [ScreenElement], again: [ScreenElement], pages: [Int], signs: [Sign]) -> [Detail] {
            lock.lock()
            defer { lock.unlock() }
            if let foundDetails { return foundDetails }
            let computed = PaymentReading.readDetails(elements, again: again, pages: pages, signs: signs)
            foundDetails = computed
            return computed
        }
    }

    private var signs: [Sign] = [], sentences: [Sentence] = [], warnings = Warnings(), places: [ElementID: Int] = [:], pages: [Int] = [], parents: [Int: Int] = [:], ends: [Int] = []
    private let elements: [ScreenElement], again: [ScreenElement]
    private let isPage: Bool
    /// The program around the page, and what was read again around the button.
    private static let outside = -1, around = -2

    /// `again`: what a second look around the button found.
    public init(_ elements: [ScreenElement], again: [ScreenElement] = []) {
        self.elements = elements
        self.again = again
        isPage = elements.contains { $0.rawRole == "AXWebArea" }
        var open: [(page: Int, depth: Int)] = []
        ends = Array(repeating: elements.count, count: elements.count)
        var holders: [Int] = []
        for (index, element) in elements.enumerated() {
            while let last = holders.last, elements[last].depth >= element.depth { ends[last] = index; holders.removeLast() }
            holders.append(index)
            while let last = open.last, last.depth >= element.depth { open.removeLast() }
            if element.rawRole == "AXWebArea" {
                parents[index] = open.last?.page ?? Self.outside
                open.append((index, element.depth))
            }
            pages.append(open.last?.page ?? Self.outside)
            if places[element.id] == nil { places[element.id] = index }
        }
        read(elements, pieced: Self.pieced(elements)) { [pages] in pages[$0] }
        read(again, pieced: Self.pieced(again)) { _ in Self.around }
    }

    // MARK: The answer

    /// Whether pressing `button`, which says `says` of itself, may charge.
    func answer(for button: ScreenElement, saying says: PurchaseClick.Says, isPaidHere: Bool = false, isMessaging: Bool = false) -> Answer {
        // "Concluir" ticks "Pagar boleto R$ 120,00" off the list of the person.
        guard says != .leads, isPage || !ItemName.keepsTheirThings(button.app) else { return .no }
        let mine = inReach(of: button), ends = PurchaseClick.endsSomething(button)
        let found = signs.filter { mine.contains($0) }
        func has(_ kinds: Kind...) -> Bool { found.contains { kinds.contains($0.kind) } }
        func isBeside(_ kind: Kind) -> Bool { found.contains { $0.kind == kind && Self.isNear($0.frame, button.frame) } }

        let isReady = has(.card, .chosen)
        let words = sentences.indices.filter { mine.contains(sentences[$0].index, of: sentences[$0].page) && Self.isNear(sentences[$0].frame, button.frame) }.map { warnings.word(of: sentences[$0], at: $0) }
        if words.contains(.warning) || (isPaidHere || isReady) && words.contains(.terms) && says != .adds { return .charges }
        if says == .adds || PurchaseClick.isFreeBesideABill(button) { return .no }
        if says == .exchanges { return found.filter { [.total, .bare, .price].contains($0.kind) && Self.isNear($0.frame, button.frame) }.count >= 2 ? .charges : .no }
        if says == .isATrial, isReady || sentences.contains(where: { mine.contains($0.index, of: $0.page) && $0.texts.contains(where: PaidFollow.sells) }) { return .charges }
        if says == .buys, isReady { return .charges }
        // "Aceitar" under "Usamos cookies", over the page of a product. In an e-mail with a receipt, "Arquivar" is about the e-mail.
        if PurchaseClick.accepts(button), isBeside(.cookies) { return .no }
        if isMessaging, !ends { return .no }
        // People tell each other of money, and "Enviar" sends that too: there only what one pays with counts, not the word for it.
        let isTold = isMessaging || PurchaseClick.sendsSomething(button) && has(.message)
        let isPayable = isReady || !isTold && (has(.way) || PurchaseClick.namesWhatPays(button))
        let singlePrice = isReady && !isMessaging && !PurchaseClick.sendsSomething(button) && found.lazy.filter { $0.kind == .price }.prefix(2).count == 1
        let isOwed = has(.total, .bare) || isBeside(.price) || singlePrice
        let isDue = found.contains { $0.kind == .total && Self.isDue(Said($0.text)) }
        if isOwed, isPayable { return .charges }
        // "Continuar" is on every step, beside the same total and the same "Pix" of the foot of the page. "OK" says yes to that total.
        if says != .goesOn, isDue && !isTold && has(.named) || says == .agrees && isPaidHere && has(.total) { return .charges }
        guard says != .goesOn else { return .no }
        return isReady || !isTold && (has(.way) || isDue) ? .half : .no
    }

    /// The same for what is pressed at `target`, by a click or by Return in a field.
    public func answer(at target: TargetContext, byReturn: Bool) -> Answer {
        guard let pressed = target.element, !target.editsDocuments else { return .no }
        let flows = target.sensitiveFlows
        return answer(for: pressed, saying: Self.says(at: target, byReturn: byReturn), isPaidHere: !flows.isDisjoint(with: [.checkout, .banking]), isMessaging: flows.contains(.messaging))
    }

    /// Which of the buttons around one field charge. Those of the same words say the same of themselves, and are judged once, wherever they are.
    public struct Around {
        private let reading: PaymentReading, target: TargetContext
        private var said: [ScreenElement: PurchaseClick.Says] = [:]
        /// How many buttons had their words judged.
        var judged: Int { said.count }

        public init(_ reading: PaymentReading, target: TargetContext) { (self.reading, self.target) = (reading, target) }

        public mutating func charges(_ button: ScreenElement) -> Bool {
            var there = target
            there.element = button
            guard !there.editsDocuments else { return false }
            let wording = button.wording
            let says = said[wording] ?? PurchaseClick.says(button, on: there)
            said[wording] = says
            let flows = there.sensitiveFlows
            return reading.answer(for: button, saying: says, isPaidHere: !flows.isDisjoint(with: [.checkout, .banking]), isMessaging: flows.contains(.messaging)) == .charges
        }
    }

    private static func says(at target: TargetContext, byReturn: Bool) -> PurchaseClick.Says {
        guard let pressed = target.element else { return .leads }
        let isAField = [.textField, .textArea, .comboBox].contains(pressed.role) || KeyOnAButton.sendsItsForm(pressed)
        return byReturn && isAField ? PurchaseClick.saysOfReturn(in: pressed) : PurchaseClick.says(pressed, on: target)
    }

    /// Whether what a cut page left out around `target` may be a payment, and is worth reading again. Most pages are cut, and "Curtir" on one that
    /// shows nothing to pay stays as it was read. So does Return in a field.
    public func mayHideAPayment(at target: TargetContext, byReturn: Bool) -> Bool {
        guard let pressed = target.element, !target.editsDocuments else { return false }
        let says = Self.says(at: target, byReturn: byReturn), mine = inReach(of: pressed)
        guard says != .leads, says != .adds else { return false }
        return !target.sensitiveFlows.isDisjoint(with: [.checkout, .banking]) || signs.contains { [.total, .card, .chosen, .way, .named].contains($0.kind) && mine.contains($0) }
            || !byReturn && (says != .unknown || PurchaseClick.mayPay(pressed) || PurchaseClick.hasNoName(pressed))
    }

    /// A local reading can name the step that "Continue" leads to. Unrelated words do not say where it goes.
    public func mayFinishCheckout(at target: TargetContext, byReturn: Bool) -> Bool {
        switch Self.says(at: target, byReturn: byReturn) {
        case .agrees, .unknown: return true
        case .goesOn:
            return !sentences.contains { line in
                line.page == Self.around && Self.isNear(line.frame, target.element?.frame)
                    && line.texts.contains { PurchaseClick.choosesDelivery($0) }
            }
        default: return false
        }
    }

    /// Whether what `target` says leaves it to the page. Only then is the page worth reading.
    public static func matters(at target: TargetContext, byReturn: Bool) -> Bool { target.element.map { byReturn || PurchaseClick.says($0, on: target) != .leads } == true }

    /// An amount immediately followed by a masked card under the same parent is enough to ask.
    /// The complete reading is still needed to bind approval to all amounts and installments.
    public static func paymentGroup(in elements: [ScreenElement]) -> ElementID? {
        for index in elements.indices.reversed() where index > 0 {
            let card = elements[index]
            guard card.role == .staticText, let text = card.value, text.contains("•") || text.contains("*"),
                  let parent = card.parent, elements[index - 1].parent == parent,
                  elements[index - 1].role == .staticText, let total = elements[index - 1].value else { continue }
            let amount = Said(total), number = Said(text)
            if isATotal(amount), isToPay(amount), showsACard(number), !isPaid(number), !isPaid(amount) { return parent }
        }
        return nil
    }

    /// Whether `target` only adds to the order: an amount and a card beside it are not about it.
    public static func onlyAdds(_ target: TargetContext) -> Bool { target.element.map { PurchaseClick.says($0, on: target) == .adds } == true }

    /// Whether `target` is a trial, which charges later.
    public static func isATrial(_ target: TargetContext) -> Bool { target.element.map { PurchaseClick.says($0, on: target) == .isATrial } == true }

    /// The amounts and what pays them, around `button`: a yes is for these. A clock beside them goes on.
    public func toPay(around button: ScreenElement) -> [String] {
        let mine = inReach(of: button)
        // Keep order and repetitions. A subtotal can remain beside a new total, and installments can change independently.
        let prices = signs.lazy.filter { $0.kind == .price && mine.contains($0) }.prefix(2).count
        var details = signs.compactMap { sign -> String? in
            guard mine.contains(sign) else { return nil }
            switch sign.kind {
            case .total, .bare, .card, .chosen, .way, .named: return sign.text
            case .price: return prices == 1 || Self.isNear(sign.frame, button.frame) || sign.text.range(of: #"\d+\s*[xX]\b|\bparcela"#, options: .regularExpression) != nil ? sign.text : nil
            case .message, .cookies: return nil
            }
        }
        for (place, sentence) in sentences.enumerated() where mine.contains(sentence.index, of: sentence.page) && Self.isNear(sentence.frame, button.frame) {
            if warnings.word(of: sentence, at: place) == .warning { details += sentence.texts }
        }
        // Parsed lazily here so ordinary clicks that only call `answer` never pay for detail matching.
        for detail in warnings.details(elements: elements, again: again, pages: pages, signs: signs) where mine.contains(detail.index, of: detail.page) {
            details.append(detail.text)
        }
        return details.map {
            SafetyTextAnalysis.normalized($0).replacingOccurrences(of: #"\d+(?::\d\d)+|\d+ ?(?:s|seg\w*|sec\w*|min\w*|h|horas?|hours?)\b"#, with: "", options: .regularExpression)
        }
    }

    /// An explicit warning on the same cart can be above the entire order.
    func warnsOfPayment(around button: ScreenElement) -> Bool {
        let mine = inReach(of: button)
        return sentences.indices.contains { mine.contains(sentences[$0].index, of: sentences[$0].page) && warnings.word(of: sentences[$0], at: $0) == .warning }
    }

    /// Whether something around `button` is what pays, whatever there is to pay.
    func hasWhatPays(around button: ScreenElement) -> Bool {
        let mine = inReach(of: button)
        return signs.contains { [.card, .chosen, .way].contains($0.kind) && mine.contains($0) }
    }

    /// Whether `button` is on a page.
    func hasRead(_ button: ScreenElement) -> Bool { places[button.id].map { pages[$0] != Self.outside } == true }
    func isOnAPage(_ index: Int) -> Bool { pages[index] != Self.outside }

    /// What is said of a button: on its own page and on those around that one. An advertisement is a page of its own, and so are often the fields
    /// of a card, which no advertisement has. The bookmarks of the browser are of no page.
    private struct Reach {
        var pages: Set<Int>?, own: Range<Int>, isPage: Bool
        func contains(_ index: Int, of page: Int) -> Bool {
            guard page != PaymentReading.around else { return true }
            return !own.contains(index) && pages?.contains(page) != false
        }
        func contains(_ sign: Sign) -> Bool {
            contains(sign.index, of: sign.page) || isPage && sign.page != PaymentReading.outside && pages?.contains(PaymentReading.outside) == false && !own.contains(sign.index) && [.card, .chosen].contains(sign.kind)
        }
    }
    private func inReach(of button: ScreenElement) -> Reach {
        guard let place = places[button.id] else { return Reach(pages: nil, own: 0..<0, isPage: isPage) }
        var found: Set<Int> = [pages[place]], page = pages[place]
        while let next = parents[page], next != Self.outside { found.insert(next); page = next }
        return Reach(pages: found, own: place..<ends[place], isPage: isPage)
    }

    // MARK: The reading

    private mutating func read(_ elements: [ScreenElement], pieced: [Int: String], page: (Int) -> Int) {
        var isUnderItsName = false, wasPaid = false, last: Int?
        for (index, other) in elements.enumerated() {
            let here = page(index)
            if last != here { (isUnderItsName, wasPaid, last) = (false, false, here) }
            func add(_ kind: Kind, _ text: String) { signs.append(Sign(kind: kind, index: index, page: here, frame: other.frame, text: text)) }
            let named = [other.title, other.label, other.placeholder].compactMap { $0 }, isField = Self.isAField(other)
            if isField {
                if named.contains(where: Self.isForAMessage) { add(.message, "") }
                // "Valor", with "50,00" typed in it.
                if let value = other.value, named.contains(where: { Self.isATotal(Said($0)) }), value.contains(where: { $0.isNumber && $0 != "0" }) { add(.total, value) }
            }
            if Self.isChosenToPay(other) { add(.chosen, (named + [other.value ?? ""]).joined(separator: " ")) }
            // What is typed in a field is of the person: its name says what it is for. In a list, the value is what was chosen.
            var texts = [.textField, .textArea].contains(other.role) ? named : named + [other.value, other.help].compactMap { $0 }
            if let together = pieced[index] { texts.append(together) }
            var seen: Set<String> = []
            texts = texts.filter { $0.contains { $0.isLetter || $0.isNumber } && seen.insert($0).inserted }
            var saids = texts.map(Said.init)
            for said in saids {
                if Self.isToPay(said) { add(Self.isATotal(said) || Self.asksForIt(said) ? .total : Self.isOnlyAPrice(said) ? .bare : .price, said.text) }
                if said.normal.contains("cookie") { add(.cookies, said.text) }
            }
            // "Pago com Visa •••• 4242" is of an order from before.
            let isBlank = saids.isEmpty
            saids.removeAll { !Self.maySpeakOfPaying($0) }
            if !saids.isEmpty, !saids.contains(where: Self.isPaid), !wasPaid {
                if let card = saids.first(where: Self.showsACard) { add(.card, card.text) }
                if let way = saids.first(where: { Self.namesWhatPays($0) || Self.isAPixToPay($0) || isUnderItsName && Self.isOnlyNamed($0) }) { add(.way, way.text) } else if Self.isOnlyShown(other), let way = saids.first(where: Self.isOnlyNamed) { add(.named, way.text) }
            }
            guard other.role == .staticText, !isBlank else { continue }
            guard let said = saids.first else {
                (isUnderItsName, wasPaid) = (false, wasPaid && pieced[index] != nil)
                continue
            }
            // "Forma de pagamento", "10% de desconto no Pix", "Pix".
            isUnderItsName = Self.isTheNameOfWhatPays(said) || ["pagamento", "payment"].contains(said.words.joined(separator: " ")) || isUnderItsName && Self.isOffered(said)
            // "Pago com", "Visa", "••••", "4242": up to the end of that card.
            let isInTheMiddle = pieced[index] != nil || SubscriptionButton.cards.contains(said.normal)
            wasPaid = Self.endsBeforeWhatPaid(said) || wasPaid && isInTheMiddle && !saids.contains(where: Self.showsACard)
        }
        sentences += Self.sentences(elements, page: page)
    }

    /// What each text says, and those that go on from the ones before them as one: "Ao continuar, você autoriza", "a cobrança". A link may be in the
    /// middle of a sentence; a capital letter, a control and a gap end it.
    private static func sentences(_ elements: [ScreenElement], page: (Int) -> Int) -> [Sentence] {
        var found: [Sentence] = [], goesOn = false, last = 0
        for (index, element) in elements.enumerated() where !isAField(element) {
            let texts = [element.value, element.label, element.title, element.help].compactMap { $0 }.filter { $0.contains(where: \.isLetter) || $0.contains(where: \.isNumber) }
            guard let text = texts.first else { continue }
            let isText = element.role == .staticText || element.role == .link
            if isText, goesOn, page(last) == page(index), Self.isInTheMiddle(text, after: found[found.count - 1].texts[0]), found[found.count - 1].texts[0].count + text.count <= longest, isRightAfter(element.frame, found[found.count - 1].frame) {
                // A line may also stand on its own, even when the previous line runs into it.
                let previous = found[found.count - 1].texts[0]
                if last == found[found.count - 1].index { found[found.count - 1].texts.append(previous) }
                found[found.count - 1].texts += texts
                found[found.count - 1].texts[0] += " " + text
                found[found.count - 1].frame = joined(found[found.count - 1].frame, element.frame)
            } else { found.append(Sentence(texts: texts, index: index, page: page(index), frame: element.frame)) }
            (goesOn, last) = (isText, index)
        }
        return found
    }
    private static let longest = 400
    /// "R$ 20,00" and "a cobrança" go on, and so does the name after "de", "to" or a comma: "Você autoriza a", "Loja", "a cobrar".
    private static func isInTheMiddle(_ text: String, after before: String) -> Bool {
        if text.first(where: { !$0.isWhitespace })?.isUppercase != true || ["R$", "US$"].contains(where: text.hasPrefix) || before.trimmingCharacters(in: .whitespaces).hasSuffix(",") { return true }
        return before.split(separator: " ").last.map { joining.contains($0.lowercased()) } == true
    }
    private static let joining: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "de", "do", "da", "dos", "das", "em", "no", "na", "nos", "nas", "por", "pelo", "pela", "com", "para", "ao", "e", "ou", "que", "seu", "sua",
        "the", "an", "to", "of", "in", "on", "at", "by", "for", "with", "from", "and", "or", "that", "your", "our", "you",
    ]
    private static func isRightAfter(_ frame: Rect?, _ before: Rect?) -> Bool {
        guard let frame, let before else { return true }
        return frame.minY - before.maxY <= 16 && before.minY - frame.maxY <= 16
    }
    private static func joined(_ one: Rect?, _ other: Rect?) -> Rect? {
        guard let one, let other else { return nil }
        let x = min(one.minX, other.minX), y = min(one.minY, other.minY)
        return Rect(x: x, y: y, width: max(one.maxX, other.maxX) - x, height: max(one.maxY, other.maxY) - y)
    }

    /// Many shops write a price in pieces: "Total", "R$" and "172,80", each a text of its own, and the card too ("Visa", "••••", "4242"). For each
    /// element that goes on from the ones right before it, in the order they are read, what they say together.
    private static func pieced(_ elements: [ScreenElement]) -> [Int: String] {
        var found: [Int: String] = [:], run: [String] = []
        func has(_ pattern: String, _ text: String) -> Bool { SecretPatternMatcher.containsMatch(pattern: pattern, in: text) }
        for (index, element) in elements.enumerated() {
            guard !isAField(element), element.role != .button else { run = []; continue }
            guard let text = [element.value, element.label, element.title].compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) }).first(where: { !$0.isEmpty }) else { continue }
            let isAPiece = text.count <= 24 && has(piece, SafetyTextAnalysis.normalized(text)), isANumber = text.contains(where: \.isNumber)
            // A second number is only the cents of the first: "R$", "172", "80".
            let goesOn = isAPiece && !run.isEmpty && run.count < 7
                && (!isANumber || !run.contains { $0.contains(where: \.isNumber) } || !run.contains { has(#"[.,]\d{2}$"#, $0) } && has(#"^[.,]?\d{2}$"#, text))
            if goesOn {
                run.append(text)
                found[index] = run.joined(separator: " ")
            } else { run = isANumber && !isAPiece ? [] : [text] }
        }
        return found
    }
    private static let piece = #"^(?:r\$|us\$|[$€£/]|brl|usd|eur|reais|[\d.,:]+|[•●∙·*]+|por|per|a|mes|month|mo|ano|year|final|terminad[oa]|em|ending|in|\s)+$"#

    /// A text, with what is asked of it over and over.
    private struct Said {
        var text: String, normal: String, words: [String]
        init(_ text: String) { self.text = text; normal = SafetyTextAnalysis.normalized(text); words = RequestIntent.words(normal) }
        func has(_ pattern: String) -> Bool { SecretPatternMatcher.containsMatch(pattern: pattern, in: normal) }
    }

    // MARK: What there is to pay

    /// "Total: R$ 172,80". Not "R$ 0,00", nor "Saldo: R$ 500,00", which is there to be spent.
    private static func isToPay(_ said: Said) -> Bool {
        // "Balance due" is what is owed.
        guard said.text.contains(where: { $0.isNumber && $0 != "0" }), balances.isDisjoint(with: said.words) || said.words.contains("due") else { return false }
        return RiskClassifier.namesAnAmount(said.normal) || isATotal(said) && said.has(#"\d[.,]\d{2}\b"#)
    }
    private static func isATotal(_ said: Said) -> Bool { said.words.count <= 12 && !totals.isDisjoint(with: said.words) }
    /// "Valor" is also of what is in a shop window.
    private static func isDue(_ said: Said) -> Bool { asksForIt(said) || !totals.subtracting(["valor", "amount", "quantia"]).union(["cobrado", "charged"]).isDisjoint(with: said.words) }
    /// "Confirma o pagamento de R$ 172,80?", "Você está enviando R$ 172,80 para João".
    private static func asksForIt(_ said: Said) -> Bool {
        said.text.contains("?") && ChargeNotice.asksToPay(said.text) || said.has(#"\b(?:enviando|transferindo|sending|transferring) \S*(?:r\$|\$|€|£|\d)"#)
    }
    private static func isOnlyAPrice(_ said: Said) -> Bool { said.has(piece) }
    private static let balances: Set<String> = ["saldo", "balance"]
    private static let totals: Set<String> = ["total", "subtotal", "valor", "pagar", "pay", "due", "amount", "quantia"]

    // MARK: What to pay it with

    /// Whether `text` has a word of paying or four digits together, without which it names nothing to pay with. Most of a page has neither.
    private static func maySpeakOfPaying(_ said: Said) -> Bool {
        var digits = 0
        for character in said.text {
            digits = character.isNumber ? digits + 1 : 0
            if digits == 4 { return true }
        }
        return said.words.contains(where: ofPaying.contains)
    }
    private static let ofPaying = ways.union(payNamed).union(["qr", "bcb", "pagamento", "payment", "pagar", "pague", "pagando", "pagos", "pago", "paid", "pay", "paying", "entrega", "retirada", "receber", "delivery", "pickup"])

    static func isAWayToPay(_ text: String) -> Bool { isAWayToPay(Said(text)) }
    private static func isAWayToPay(_ said: Said) -> Bool { isNamed(said) || saysPayment(said) }
    private static func isNamed(_ said: Said) -> Bool {
        !ways.isDisjoint(with: said.words) || showsACard(said) || zip(said.words, said.words.dropFirst()).contains { payNamed.contains($0) && ["pay", "pago"].contains($1) }
    }
    private static func saysPayment(_ said: Said) -> Bool {
        let text = " \(said.words.joined(separator: " ")) "
        return ["forma de pagamento", "metodo de pagamento", "meio de pagamento", "payment method", "paying with", "pay with", "pagando com", "pagar com", "pague com"].contains { text.contains(" \($0) ") }
    }

    /// "Visa •••• 4242", "**** 4242", "Terminado em 4242". "Final 2026" is of a match.
    private static func showsACard(_ said: Said) -> Bool {
        guard said.text.contains(where: \.isNumber) else { return false }
        return SubscriptionButton.showsACard(said.text) || said.has(#"\*{2,}[-\s]*\d{4}(?!\d)"#)
            || said.words.count <= 4 && SubscriptionButton.isACard(said.text) && !said.text.contains("…") && !said.text.contains("..")
    }

    /// The field of a card, an option that is marked, what a list shows as chosen. One whose mark was not read may have it. "3x de R$ 40,00" is how
    /// many times, and no card.
    private static func isChosenToPay(_ element: ScreenElement) -> Bool {
        let named = [element.title, element.label, element.placeholder].compactMap { $0 }, value = element.value ?? "", isEmpty = value.isEmpty
        func isNamed(_ text: String) -> Bool { let said = Said(text); return Self.isNamed(said) && !said.has(#"\b\d{1,2} ?x\b|\bparcela"#) }
        return switch element.role {
        case .textField, .textArea: named.contains(where: isAWayToPay)
        case .comboBox, .popUpButton: isEmpty ? named.contains(where: isNamed) : isNamed(value)
        case .radio, .checkbox: !["0", "false", "off"].contains(value.lowercased()) && named.contains(where: isNamed)
        case .button, .tab: ["1", "true", "on"].contains(value.lowercased()) && named.contains(where: isNamed)
        default: false
        }
    }

    /// "Forma de pagamento: Pix", "Pagamento: boleto", "Boleto selecionado". "À vista no Pix" and "10x no cartão" sell, and choose nothing.
    private static func namesWhatPays(_ said: Said) -> Bool {
        if paysOnDelivery(said) { return true }
        guard isNamed(said) else { return false }
        if !chosen.isDisjoint(with: said.words) { return true }
        // "Pagamento: Pix com desconto de 5%" chose Pix, the first word after the label. "Forma de pagamento: 5% no Pix" sells it.
        if ["pagamento:", "payment:", "payment method:"].contains(where: said.normal.contains), let value = said.normal.split(separator: ":").dropFirst().first.map({ RequestIntent.words(String($0)) }),
           value.first.map(ways.contains) == true { return true }
        guard !isOffered(said), !said.text.contains("%") else { return false }
        return saysPayment(said) || said.words.count <= 4 && ["pagamento", "payment"].contains(where: said.words.contains)
    }
    private static let chosen: Set<String> = ["selecionado", "selecionada", "escolhido", "escolhida", "selected", "chosen", "escolheu", "selecionou", "chose"]

    /// "Pix", "Total no Pix", "Pix - 10% de desconto", with nothing that says that it is the one chosen.
    private static func isOnlyNamed(_ said: Said) -> Bool {
        said.words.count <= 6 && !ways.subtracting(balances).isDisjoint(with: said.words) && !isOffered(said)
    }
    /// "À vista no Pix", "10x no cartão", "Aceitamos Pix": what a shop says to sell. After its own name, it is about that one.
    private static func isOffered(_ said: Said) -> Bool {
        isNamed(said) && said.words.first.map(ways.contains) != true && !["forma de pagamento", "metodo de pagamento", "payment method"].contains(where: said.normal.contains)
            && said.has(#"%|\bdesconto|\boff\b|\bdiscount|\bjuros|\ba vista\b|\baceit|\baccept|\b\d+ ?x\b|\bcashback|\bganhe|\bmenos\b|^(?:no|na|em|com|with|on|by)\b"#)
    }
    /// "Pagamento na entrega": that order is closed with nothing else to choose.
    private static func paysOnDelivery(_ said: Said) -> Bool {
        said.has(#"\b(?:pag\w+|dinheiro|maquininha) (?:na|no ato da|ao) (?:entrega|retirada|receber)\b|\b(?:payment|pay|cash) on (?:delivery|pickup)\b"#) && !said.normal.contains("aceit") && !said.normal.contains("accept")
    }

    /// "Forma de pagamento", over the text that says which.
    private static func isTheNameOfWhatPays(_ said: Said) -> Bool { said.words.count <= 4 && saysPayment(said) && !isNamed(said) }

    /// The code to pay with is on the screen: "Pix copia e cola", "QR Code do Pix".
    private static func isAPixToPay(_ said: Said) -> Bool {
        let words = said.words
        return words.count <= 8 && (words.contains("qr") || words.contains("pix") && !["copia", "cola", "codigo", "code"].allSatisfy { !words.contains($0) }) || said.normal.contains("br.gov.bcb.pix")
    }

    private static func isPaid(_ said: Said) -> Bool { said.has(paid + #"\b"#) }
    private static func endsBeforeWhatPaid(_ said: Said) -> Bool { said.has(paid + #":? *$"#) }
    /// Not "Mercado Pago com…", "a ser pago com…" nor "to be paid with…".
    private static let paid = #"(?<!mercado )(?<!ser )(?<!sera )(?<!be )\b(?:pago|paid) (?:com|via|por|pelo|no|na|em|with|by|using|on)"#
    private static let ways = SubscriptionButton.waysToPay.union(SubscriptionButton.cards).union(balances)
        .union(["boletos", "cartoes", "cards", "carteira", "wallet", "gpay", "picpay", "mercadopago", "venmo", "klarna", "affirm", "afterpay", "mastercard", "creditos", "credits", "transferencia", "parcelas", "dinheiro", "maquininha", "cash"])
    private static let payNamed: Set<String> = ["google", "apple", "samsung", "shop", "amazon", "mercado"]

    /// "PayPal", "Google Pay", "Carteira digital". "Carteira de couro" and "Frete pago" are none.
    static func namesAWallet(_ text: String) -> Bool {
        let words = RequestIntent.words(SafetyTextAnalysis.normalized(text))
        return !PurchaseClick.wallets.subtracting(["pago"]).isDisjoint(with: words) || zip(words, words.dropFirst()).contains { payNamed.contains($0) && ["pay", "pago"].contains($1) }
            || words.contains("saldo") || !["carteira", "wallet"].allSatisfy { !words.contains($0) } && (words.count == 1 || words.contains("digital"))
    }

    /// "Forma de pagamento", "Pagamento: Pix", "Boleto selecionado": what pays is already chosen, or is chosen there. "10% de desconto no Pix" is not that.
    static func saysWhatPays(_ text: String) -> Bool {
        let said = Said(text)
        return namesWhatPays(said) || isTheNameOfWhatPays(said) || isAPixToPay(said)
    }

    // MARK: Recipient, account and quantity

    private struct EmittedKey: Hashable {
        var page: Int, index: Int
    }

    private struct DetailCandidate {
        var hasDigit: Bool
        var hasColon: Bool
        var hasSpecial: Bool
        var startsWithRecipient: Bool
        var mayMatch: Bool { hasDigit || hasColon || hasSpecial || startsWithRecipient }
    }

    private static let recipientStarterWords: Set<String> = [
        "para", "destinatario", "favorecido", "beneficiario", "recebedor", "titular",
        "to", "recipient", "beneficiary", "payee", "account",
        "voce", "you", "you're", "youre", "enviando", "transferindo", "sending", "transferring",
        "pix", "ted", "transferencia", "pagamento", "pagar", "enviar", "transferir", "transfer", "payment", "pay", "send",
    ]
    private static let recipientStarterScalars: Set<UInt32> = Set("abdefprstvy".unicodeScalars.map(\.value))

    private static func readDetails(_ elements: [ScreenElement], again: [ScreenElement], pages: [Int], signs: [Sign]) -> [Detail] {
        var emitted: [EmittedKey: Set<String>] = [:]
        for sign in signs where sign.kind != .message && sign.kind != .cookies {
            emitted[EmittedKey(page: sign.page, index: sign.index), default: []].insert(sign.text)
        }
        var found: [Detail] = []
        scanDetails(elements, page: { pages[$0] }, emitted: emitted, into: &found)
        scanDetails(again, page: { _ in Self.around }, emitted: emitted, into: &found)
        return found
    }

    private static func scanDetails(_ elements: [ScreenElement], page: (Int) -> Int, emitted: [EmittedKey: Set<String>], into found: inout [Detail]) {
        var pendingDetail: (label: String, requiresCapitalizedName: Bool)?
        var last: Int?
        for (index, other) in elements.enumerated() {
            let here = page(index)
            if last != here { (pendingDetail, last) = (nil, here) }
            let named = [other.title, other.label, other.placeholder].compactMap { $0 }, isField = Self.isAField(other)
            if isField || other.role == .popUpButton {
                if let value = other.value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
                   let label = named.first(where: { Self.isDetailFieldLabel($0) }) {
                    found.append(Detail(index: index, page: here, text: "\(label): \(value)"))
                }
            }
            if isField || other.role == .button || other.role == .link || other.role == .popUpButton {
                pendingDetail = nil
                if isField { continue }
            }
            var rawTexts = [.textField, .textArea].contains(other.role) ? named : named + [other.value, other.help].compactMap { $0 }
            var seen: Set<String> = []
            rawTexts = rawTexts.filter { $0.contains { $0.isLetter || $0.isNumber } && seen.insert($0).inserted }
            if other.role == .staticText, let first = rawTexts.first {
                if let label = Self.standaloneDetailLabel(first) {
                    pendingDetail = label
                } else if let pending = pendingDetail {
                    pendingDetail = nil
                    if !Self.isPaymentDetail(first),
                       Self.isPendingDetailValue(first, for: pending.label, requiresCapitalizedName: pending.requiresCapitalizedName) {
                        found.append(Detail(index: index, page: here, text: "\(pending.label): \(first)"))
                    }
                }
            }
            guard other.role != .textField && other.role != .textArea else { continue }
            let already = emitted[EmittedKey(page: here, index: index)]
            for text in rawTexts where already?.contains(text) != true && Self.isPaymentDetail(text) {
                found.append(Detail(index: index, page: here, text: text))
            }
        }
    }

    private static func detailCandidate(_ raw: String) -> DetailCandidate {
        var hasDigit = false, hasColon = false, hasSpecial = false
        var firstScalar: Unicode.Scalar?
        for scalar in raw.unicodeScalars {
            if firstScalar == nil, !scalar.properties.isWhitespace { firstScalar = scalar }
            if (scalar.value >= 48 && scalar.value <= 57) || scalar.properties.numericType != nil {
                hasDigit = true
            } else if scalar == ":" {
                hasColon = true
            } else if scalar == "*" || scalar == "•" || scalar == "@" {
                hasSpecial = true
            }
        }
        let startsWithRecipient = firstScalar.map { startsWithRecipientWord(raw, first: $0) } ?? false
        return DetailCandidate(hasDigit: hasDigit, hasColon: hasColon, hasSpecial: hasSpecial, startsWithRecipient: startsWithRecipient)
    }

    private static func startsWithRecipientWord(_ raw: String, first: Unicode.Scalar) -> Bool {
        if first.value < 128 {
            let lower = first.value >= 65 && first.value <= 90 ? first.value + 32 : first.value
            guard recipientStarterScalars.contains(lower) else { return false }
        }
        let trimmed = raw.drop(while: \.isWhitespace)
        guard let end = trimmed.firstIndex(where: { !$0.isLetter && $0 != "'" && $0 != "’" }) else {
            return isRecipientStarter(trimmed)
        }
        return isRecipientStarter(trimmed[..<end])
    }

    private static func isRecipientStarter(_ word: Substring) -> Bool {
        if word.utf8.allSatisfy({ $0 < 128 }) {
            var bytes = [UInt8]()
            bytes.reserveCapacity(word.utf8.count)
            for byte in word.utf8 { bytes.append(byte >= 65 && byte <= 90 ? byte + 32 : byte) }
            return recipientStarterWords.contains(String(decoding: bytes, as: UTF8.self))
        }
        return recipientStarterWords.contains(SafetyTextAnalysis.normalized(String(word)))
    }

    private static let detailFieldLabels: Set<String> = [
        "para", "destinatario", "favorecido", "beneficiario", "recebedor", "titular",
        "to", "recipient", "beneficiary", "payee", "account holder",
        "conta", "conta corrente", "conta poupanca", "conta destino", "numero da conta", "n da conta",
        "agencia", "ag", "banco", "codigo do banco", "cod banco", "iban", "cpf", "cnpj", "cpf/cnpj",
        "chave pix", "chave do pix", "chave", "pix key",
        "account", "account number", "acct", "bank account", "branch", "branch code",
        "routing", "routing number", "sort code", "swift", "bic", "bank", "tax id", "documento", "document",
        "qtd", "qtde", "quant", "quantidade", "qty", "quantity", "unidades", "units", "itens", "items",
    ]
    private static let quantityLabels: Set<String> = [
        "qtd", "qtde", "quant", "quantidade", "qty", "quantity", "unidades", "units", "itens", "items",
    ]
    private static let keyLabels: Set<String> = ["chave", "chave pix", "chave do pix", "pix key"]
    private static let documentLabels: Set<String> = ["cpf", "cnpj", "cpf/cnpj", "tax id", "documento", "document"]
    private static let notRecipientStarts: Set<String> = [
        "voce", "you", "your", "todos", "todas", "everyone", "all", "mais", "more",
        "sua", "seu", "esta", "este", "essa", "esse", "quem", "who", "aqui", "here",
        "agora", "now", "hoje", "today", "melhor", "best", "continuar", "continue",
        "pagar", "pay", "confirmar", "confirm", "finalizar", "finish", "cancelar", "cancel",
        "saber", "learn", "ver", "see", "aproveitar", "enjoy", "economizar", "save", "garantir", "get", "start",
    ]
    private static let quantityExcludedAfter: Set<String> = [
        "mais", "more", "faster", "rapido", "rapida", "pontos", "ponto", "points", "point",
        "cashback", "milhas", "milha", "miles", "mile", "vezes", "sem", "com", "de", "of",
        "off", "desconto", "discount", "juros", "interest", "bonus", "gratis", "free", "velocidade", "speed",
    ]
    private static let quantityExcludedBefore: Set<String> = [
        "ate", "up", "ganhe", "earn", "acumule", "compre", "buy",
    ]

    private static let recipientColonRegex = try? NSRegularExpression(
        pattern: #"^(?:destinatario|favorecido|beneficiario|recebedor|titular|para|recipient|beneficiary|payee|account holder|to|send to|sending to|transfer to|transferring to|pay to|payment to|pagar para|pagamento para|enviar para|enviando para|transferir para|transferindo para|transferencia para|pix para)\s*:\s*\S"#
    )
    private static let recipientStrongLabelRegex = try? NSRegularExpression(
        pattern: #"^(?:destinatario|favorecido|beneficiario|recebedor|titular|recipient|beneficiary|payee|account holder)\s+\S"#
    )
    private static let recipientTransferPhraseRegex = try? NSRegularExpression(
        pattern: #"^(?:(?:voce esta |you are |you're )?(?:enviando|transferindo|sending|transferring)\b.{0,40}\b(?:para|to)\s+\S|(?:pix|ted|transferencia|pagamento|pagar|enviar|transferir|transfer|payment|pay|send)\s+(?:para|to)\s+\S)"#
    )
    private static let accountColonRegex = try? NSRegularExpression(
        pattern: #"\b(?:conta(?: corrente| poupanca| destino)?|numero da conta|n\.? da conta|agencia|ag\.?|codigo do banco|cod\.? banco|banco|iban|cpf/?cnpj|cpf|cnpj|chave(?: do)? pix|chave|account(?: number)?|acct\.?|bank account|branch(?: code)?|routing(?: number)?|sort code|swift|bic|bank|tax id|pix key)\s*:\s*\S"#
    )
    private static let documentColonRegex = try? NSRegularExpression(
        pattern: #"\b(?:documento|document)\s*:\s*[^\n]*[\d*•]"#
    )
    private static let pixColonRegex = try? NSRegularExpression(
        pattern: #"\bpix\s*:\s*([^\n]+)"#
    )
    private static let accountNumberRegex = try? NSRegularExpression(
        pattern: #"(?:^|\s)(?:agencia|ag\.?|branch(?: code)?|conta(?: corrente| poupanca| destino)?|account(?: number)?|acct\.?|routing(?: number)?|sort code)\s*:?\s*[\d*•][\d*•.\-/]*"#
    )
    private static let swiftBicRegex = try? NSRegularExpression(
        pattern: #"(?:^|\s)(?:swift|bic)\s*:?\s*[a-z]{4}[a-z]{2}[a-z0-9]{2}(?:[a-z0-9]{3})?\b"#
    )
    private static let documentValueRegex = try? NSRegularExpression(
        pattern: #"(?:^|\s)(?:cpf/?cnpj|cpf|cnpj|tax id)\s*:?\s*(?=[a-z0-9*•.\-/]*[\d*•])[a-z0-9*•][a-z0-9*•.\-/]{5,}"#
    )
    private static let pixKeyInlineRegex = try? NSRegularExpression(
        pattern: #"(?:^|\s)(?:chave(?: do)? pix|pix key)\s*:?\s*\S"#
    )
    private static let ibanInlineRegex = try? NSRegularExpression(
        pattern: #"(?:^|\s)iban\s*:?\s*[a-z]{2}\d{2}(?:\s*[a-z0-9]){8,}"#
    )
    private static let maskedOrFormattedCPFRegex = try? NSRegularExpression(
        pattern: #"(?<![\d.\-*•])(?:[\d*•]{3}\.\d{3}\.\d{3}-[\d*•]{2}|\d{3}\.[\d*•]{3}\.[\d*•]{3}-[\d*•]{2}|\d{3}\.\d{3}\.\d{3}-\d{2})(?![\d\-])"#
    )
    private static let maskedOrFormattedCNPJRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Z0-9./\-*•])(?:[\d*•]{2}\.[\d*•]{3}\.[\d*•]{3}/[\d*•]{4}-[\d*•]{2}|[A-Z0-9]{2}\.[A-Z0-9]{3}\.[A-Z0-9]{3}/[A-Z0-9]{4}-\d{2})(?![A-Z0-9\-])"#
    )
    private static let quantityLabelRegex = try? NSRegularExpression(
        pattern: #"\b(?:qtd|qtde|quant|quantidade|qty|quantity)\s*[:.]?\s*\d|\b(?:unidades|units|itens|items)\s*:\s*\d|^\d{1,5}\s+(?:unidades?|units?|itens?|items?)$"#
    )
    private static let quantityTimesRegex = try? NSRegularExpression(
        pattern: #"(?:\(\s*\d{1,4}\s*x\s*\)|(?:^|[\s\-–—·,])\d{1,4}\s*x(?=$|[\s,.)]))"#
    )

    private static func cleanDetailLabel(_ text: String) -> String {
        SafetyTextAnalysis.normalized(text).trimmingCharacters(in: CharacterSet(charactersIn: ":. *"))
    }

    private static func isDetailFieldLabel(_ text: String) -> Bool {
        text.utf8.count <= 32 && detailFieldLabels.contains(cleanDetailLabel(text))
    }

    private static func standaloneDetailLabel(_ text: String) -> (label: String, requiresCapitalizedName: Bool)? {
        guard text.utf8.count <= 32 else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasColon = trimmed.hasSuffix(":")
        let cleaned = cleanDetailLabel(trimmed)
        guard detailFieldLabels.contains(cleaned) else { return nil }
        return (cleaned, !hasColon && (cleaned == "para" || cleaned == "to"))
    }

    private static func isPendingDetailValue(_ text: String, for label: String, requiresCapitalizedName: Bool) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.contains(where: { $0.isLetter || $0.isNumber }) else { return false }
        let words = RequestIntent.words(SafetyTextAnalysis.normalized(trimmed))
        guard words.count <= (requiresCapitalizedName ? 6 : 12) else { return false }
        if requiresCapitalizedName {
            guard trimmed.first?.isUppercase == true, let first = words.first, !notRecipientStarts.contains(first),
                  !trimmed.hasSuffix("!"), !trimmed.hasSuffix("?") else { return false }
        }
        if quantityLabels.contains(label) { return trimmed.contains(where: \.isNumber) }
        if keyLabels.contains(label) { return trimmed.contains { $0.isNumber || "@+*•".contains($0) } }
        if documentLabels.contains(label) { return trimmed.contains { $0.isNumber || "*•".contains($0) } }
        return true
    }

    private static func isPaymentDetail(_ text: String) -> Bool {
        let candidate = detailCandidate(text)
        guard candidate.mayMatch else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let normal = SafetyTextAnalysis.normalized(trimmed)
        if candidate.startsWithRecipient, isRecipient(trimmed, normal: normal) { return true }
        if (candidate.hasDigit || candidate.hasColon || candidate.hasSpecial),
           isAccountOrDocumentOrPixKey(trimmed, normal: normal, hasDigit: candidate.hasDigit, hasSpecial: candidate.hasSpecial) {
            return true
        }
        return candidate.hasDigit && isQuantity(normal)
    }

    private static func isRecipient(_ raw: String, normal: String) -> Bool {
        if SecretPatternMatcher.containsMatch(regex: recipientColonRegex, in: normal) { return true }
        if SecretPatternMatcher.containsMatch(regex: recipientStrongLabelRegex, in: normal) { return true }
        if SecretPatternMatcher.containsMatch(regex: recipientTransferPhraseRegex, in: normal) {
            if let marker = normal.range(of: #"\b(?:para|to)\s+(\S+)"#, options: .regularExpression) {
                let firstWord = normal[marker].split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
                if !notRecipientStarts.contains(firstWord) { return true }
            }
        }
        // Bare "Para Maria" / "To Alice" without a colon requires a short capitalized name to skip ad copy.
        for prefix in ["para ", "to "] where normal.hasPrefix(prefix) {
            guard raw.count > prefix.count, !raw.hasSuffix("!"), !raw.hasSuffix("?") else { continue }
            let rest = raw.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            let words = RequestIntent.words(String(normal.dropFirst(prefix.count)))
            guard (1...6).contains(words.count), rest.first?.isUppercase == true,
                  let first = words.first, !notRecipientStarts.contains(first) else { continue }
            return true
        }
        return false
    }

    private static func isAccountOrDocumentOrPixKey(_ raw: String, normal: String, hasDigit: Bool, hasSpecial: Bool) -> Bool {
        if SecretPatternMatcher.containsMatch(regex: accountColonRegex, in: normal)
            || SecretPatternMatcher.containsMatch(regex: documentColonRegex, in: normal)
            || SecretPatternMatcher.containsMatch(regex: accountNumberRegex, in: normal)
            || SecretPatternMatcher.containsMatch(regex: swiftBicRegex, in: normal)
            || SecretPatternMatcher.containsMatch(regex: documentValueRegex, in: normal)
            || SecretPatternMatcher.containsMatch(regex: pixKeyInlineRegex, in: normal)
            || SecretPatternMatcher.containsMatch(regex: ibanInlineRegex, in: normal) {
            return true
        }
        if let pixColonRegex,
           let match = pixColonRegex.firstMatch(in: normal, range: NSRange(normal.startIndex..., in: normal)),
           let range = Range(match.range(at: 1), in: normal) {
            let value = String(normal[range])
            let isPromo = value.contains("%") || value.range(of: #"\b(?:desconto|off|discount|juros|cashback)\b"#, options: .regularExpression) != nil
            if !isPromo, value.contains(where: { $0.isNumber || "@+*•".contains($0) }) { return true }
        }
        guard hasDigit || hasSpecial else { return false }
        let upper = raw.uppercased()
        return (hasDigit && (PaymentAndIdentityData.containsCPF(raw)
            || PaymentAndIdentityData.containsCNPJ(raw)
            || PaymentAndIdentityData.containsIBAN(raw)))
            || SecretPatternMatcher.containsMatch(regex: maskedOrFormattedCPFRegex, in: raw)
            || SecretPatternMatcher.containsMatch(regex: maskedOrFormattedCNPJRegex, in: upper)
    }

    private static func isQuantity(_ normal: String) -> Bool {
        if SecretPatternMatcher.containsMatch(regex: quantityLabelRegex, in: normal) { return true }
        guard let regex = quantityTimesRegex else { return false }
        let full = NSRange(normal.startIndex..., in: normal)
        return regex.matches(in: normal, range: full).contains { match in
            guard let range = Range(match.range, in: normal) else { return false }
            let before = normal[..<range.lowerBound].split(whereSeparator: { !$0.isLetter && !$0.isNumber }).last.map(String.init)
            if let before, quantityExcludedBefore.contains(before) { return false }
            let after = normal[range.upperBound...].split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first.map(String.init)
            if let after, quantityExcludedAfter.contains(after) { return false }
            return true
        }
    }

    // MARK: Around it

    /// "Mensagem", "Escreva um comentário".
    private static func isForAMessage(_ name: String) -> Bool { !messages.isDisjoint(with: RequestIntent.words(SafetyTextAnalysis.normalized(name))) }
    private static let messages: Set<String> = ["mensagem", "message", "imessage", "comentario", "comment", "resposta", "reply", "responder"]

    /// Not an option that nobody marked, nor a button that would choose it.
    private static func isOnlyShown(_ element: ScreenElement) -> Bool { [.staticText, .image, .cell, .row, .group, .other].contains(element.role) }

    private static func isAField(_ element: ScreenElement) -> Bool { [.textField, .textArea, .comboBox].contains(element.role) }

    /// A warning is written beside its button. With no place, nobody knows.
    private static func isNear(_ one: Rect?, _ other: Rect?) -> Bool {
        guard let one, let other else { return true }
        return max(one.minY - other.maxY, other.minY - one.maxY) <= nearby
    }
    private static let nearby = 240.0
}
