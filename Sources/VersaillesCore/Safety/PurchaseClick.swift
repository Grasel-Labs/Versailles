import Foundation

/// The click that closes a purchase: the last step, the one that spends the money, and the only one "Comprar ou pagar" asks about (product
/// decision, 27/12/2026). Choosing a product, the cart, the delivery and the way to pay only lead there.
/// One rule: where a page may charge (`PaymentReading`, or a page known to take payments), every control asks, but for those that say that they are
/// not the last step (`says`). Where it may not, only a name that spends by itself asks: "Pagar", "Comprar agora".
///
/// `RiskClassifier` calls "payment" whatever speaks of money, and that keeps deciding what nobody asked for. This one is about what the
/// person did ask for: to follow somebody, to look at an order or to cancel an appointment buys nothing.
public enum PurchaseClick {
    /// A new instruction in the help or the value of an otherwise unchanged control must be judged before using an earlier approval.
    public static func describesPayment(_ help: String?) -> Bool {
        guard let help, !help.isEmpty else { return false }
        if ChargeNotice.asksToPay(help) || ChargeNotice.speaksOfMoney(help) { return true }
        let place = Place(isPage: false, isPaidHere: false, isBank: false, isPriced: false, speaksOfMoney: true)
        return parts(in: help).contains { closes($0, place) }
    }

    /// "Pagar R$ 45", "Comprar", "Depositar R$ 45": `text` orders a payment, where "Total R$ 45" only shows a price.
    public static func ordersPayment(_ text: String) -> Bool {
        if ChargeNotice.isWarned(by: text) { return true }
        let place = Place(isPage: false, isPaidHere: false, isBank: false, isPriced: true, speaksOfMoney: true)
        let ordering: Set<String> = ["pagar", "pague", "comprar", "compre", "pay", "buy"]
        return parts(in: text).contains { part -> Bool in
            // "Total da compra R$ 45" only shows a price.
            part.contains(where: ordering.contains) || !["total", "subtotal"].contains(part.first)
                && (closes(part, place) || orders(in: [part]).contains { $0.first.map(spendingVerbs.contains) == true })
        }
    }

    /// Whether Return in this field of a checkout finishes no purchase: it is a search, a coupon, a postal code, a quantity or a
    /// filter, or a field without a name on a page that shows nothing to pay. A field of the card or of a confirmation is where one pays.
    static func returnBuysNothing(_ target: TargetContext) -> Bool {
        guard target.sensitiveFlows == [.checkout], let field = target.element, [.textField, .comboBox].contains(field.role),
              DialogPurpose.ofReturn(target) != .pay else { return false }
        if target.isInASearchField { return true }
        let names = [field.label, field.title, field.placeholder].compactMap { $0 }.flatMap(words)
        guard payingFields.isDisjoint(with: names) else { return false }
        return !closingNothing.isDisjoint(with: names) || (names.isEmpty ? !target.tellsItCharges : names.allSatisfy(["codigo", "code"].contains))
    }

    static func mayClose(_ step: ActionStep, reasons: [SafetyReason], context: SafetyContext, requestText: String?) -> Bool {
        let target = context.target, own = Set(reasons), takesMoney = !own.isDisjoint(with: [.payment, .purchase])
        guard ConfirmationCategoryPolicy.isClickLike(step.action) else {
            // Return in a field usually finishes no purchase, unless its only return button says that it pays.
            if case let .press(combo) = step.action, combo.key == "return", returnBuysNothing(target) {
                return buttonSaysItPays(target.returnButton)
            }
            return (takesMoney || target.tellsItCharges) && !target.isInASearchField
        }
        if DialogPurpose.of(step.action, target: target) == .pay { return true }
        // A box that asks to pay is as the page where one pays.
        let isInABox = DialogPurpose.ofReturn(target) == .pay && !target.paysOnlyInTheDraft, isPaidHere = isInABox || !target.sensitiveFlows.isDisjoint(with: [.checkout, .banking])
        guard let element = target.element else { return takesMoney || own.contains(.sensitiveFlow) && isPaidHere }
        // First what the control says of money that goes out now. No exception below undoes it.
        if spendsNow(element) { return true }
        // Only the name can decline. A hint can describe the other choice in the dialog.
        let namesOnButton = [element.title, element.label].compactMap { $0 }.filter { !$0.isEmpty }
        let primary = namesOnButton.isEmpty ? [element.value].compactMap { $0 } : namesOnButton
        if !primary.isEmpty, primary.allSatisfy({ givesUp(ShortcutHint.removed(from: $0)) }) { return false }
        // The cart, that one leaves to pay somewhere else.
        if target.onlyLeavesTheCart, !isInABox, isAPage(target) { return false }
        if target.tellsItCharges { return true }
        // "Move $100 to savings" on a row or a cell, too. `spendsNow` reads it on the other controls.
        let name = SafetyTextAnalysis.normalized(primary.joined(separator: " "))
        if !spendsNowOn.contains(element.role), RiskClassifier.namesAnAmount(name), orders(in: parts(in: name)).contains(where: { $0.first.map(shifting.contains) == true }) { return true }
        // What costs nothing and what moves things buys nothing, also where one pays.
        if buysNothing(element) || isAtZero(element, paying.union(buying).subtracting(moving)) { return false }
        // An option to choose and a field to write in, whatever they are called.
        if [.radio, .checkbox, .popUpButton, .textField, .textArea, .comboBox].contains(element.role) { return false }
        let parts = parts(of: element), hasPrice = PaidFollow.price(on: element) != nil
        let isPriced = hasPrice || SafetyTextAnalysis.namesAnAmount(element)
        let place = Place(
            isPage: isAPage(target), isPaidHere: isPaidHere, isBank: target.sensitiveFlows.contains(.banking), isPriced: isPriced,
            speaksOfMoney: takesMoney || isPaidHere || !own.isDisjoint(with: [.send, .submit]),
            movesThings: RiskClassifier.movesThingsOnly(SafetyTextAnalysis.elementText(element)))
        if place.isBank, names(of: element).contains(where: exchangesMoney) { return true }
        if hasPrice {
            if orders(in: parts).contains(where: topsUp) { return true }
            if isStore(target), primary.contains(where: installs) { return true }
        }
        if parts.contains(where: { closes($0, place) }) || !own.isDisjoint(with: [.send, .submit, .payment, .purchase]) && sendsAndPays(element, by: reaching) || names(of: element).contains(where: ChargeNotice.isWarned) || PaidFollow.mayFollow(element) && PaidFollow.charges(element)
            // In a store of applications, the price is the button that buys.
            || isPriced && isStore(target) && !parts.contains(where: { $0.contains { $0.count > 2 && !$0.contains(where: \.isNumber) } }) {
            return isPriced || isPaidHere || !isFree(step, element, reasons: reasons, context: context, requestText: requestText)
        }
        // Where one pays, a name that nobody knows may be the one that does. In a box that asks to pay, so may "Pronto".
        let says = says(element, place, target)
        return isInABox ? says != .leads && says != .adds : isPaidHere && own.contains { $0 != .contaminatedSession } && ![.leads, .adds, .exchanges, .goesOn, .agrees].contains(says)
    }

    /// Whether a button's own text says it pays or finishes a purchase ("Pagar", "Pagar R$ 83,60", "Finalizar compra", "Pay", "Place order").
    static func buttonSaysItPays(_ element: ScreenElement?) -> Bool {
        guard let element else { return false }
        if spendsNow(element) { return true }
        let namesOnButton = [element.title, element.label].compactMap { $0 }.filter { !$0.isEmpty }
        let primary = namesOnButton.isEmpty ? [element.value].compactMap { $0 } : namesOnButton
        if primary.isEmpty || primary.allSatisfy({ givesUp(ShortcutHint.removed(from: $0)) }) { return false }
        let place = Place(isPage: true, isPaidHere: false, isBank: false, isPriced: false, speaksOfMoney: true)
        return primary.flatMap { parts(in: ShortcutHint.removed(from: $0)) }.contains { closes($0, place) }
    }

    /// Its name, its value or its help says it: a warning of a charge, a verb that spends beside a price above zero or beside the word money,
    /// or a fee to give something up. "Enviar" spends only with the money right after it. "Move $100 to savings" is "Transfer $100".
    private static func spendsNow(_ element: ScreenElement) -> Bool {
        guard spendsNowOn.contains(element.role) else { return false }
        if names(of: element).contains(where: { name in
            guard ChargeNotice.isWarned(by: name) else { return false }
            let normal = SafetyTextAnalysis.normalized(name)
            // "No thanks, I'll pay full price" declines an upsell without an amount or fee notice; "No, I'll pay $500" or "you'll be charged" still spends.
            let warnsOfCharge = ["charg", "bill", "debit", "deduct", "invoic", "cobr", "fatur", "descont", "lancad", "taxa", "multa", "fee", "penalty"]
                .contains(where: normal.contains)
            return warnsOfCharge || SafetyTextAnalysis.namesAPositiveAmount(normal) || !givesUp(name)
        }) { return true }
        let name = [element.title, element.label].compactMap { $0 }.joined(separator: " "), value = element.value ?? ""
        return [name, name + " | " + value, value, element.help ?? ""].contains { written in
            let text = TextNormalizer.normalizeNumberWords(SafetyTextAnalysis.normalized(ShortcutHint.removed(from: written)))
            let isPriced = SafetyTextAnalysis.namesAPositiveAmount(text)
            return orders(in: parts(in: text)).contains { order in
                guard let verb = order.first else { return false }
                let rest = order.dropFirst()
                if ActionVerbs.cancel.contains(verb) { return isPriced && (SafetyTextAnalysis.namesAPriceAfterFor(text) || costs(parts(in: text))) }
                guard spendingVerbs.contains(verb) || sending.contains(verb) else { return false }
                if rest.drop(while: between.contains).first.map(cash.contains) == true { return true }
                // "Move $0.00 to Ana" is still a transfer.
                if spendingVerbs.contains(verb) { return isPriced || shifting.contains(verb) && RiskClassifier.namesAnAmount(text) }
                return isPriced && rest.first.map { ["r", "us", "usd", "brl"].contains($0) || $0.allSatisfy(\.isNumber) } == true
            }
        }
    }
    /// "Cancel for $5", "Cancelar · multa de R$ 20"; "Cancelar pedido de R$ 50" only names what is given up, and "você não será cobrado"
    /// says that nothing is paid.
    private static func costs(_ parts: [[String]]) -> Bool {
        parts.contains { part in
            part.indices.contains { charges.contains(part[$0]) && denials.isDisjoint(with: part[..<$0].suffix(3)) }
        }
    }
    // "t" is what is left of "won't".
    private static let denials: Set<String> = ["nao", "nunca", "sem", "nenhum", "nenhuma", "no", "not", "never", "without", "t"]
    private static let charges: Set<String> = ["cobrado", "cobrada", "charged", "taxa", "multa", "fee", "penalty", "pay", "pagar", "custa", "costs"]
    /// A row or a cell of a statement only tells what was spent.
    private static let spendsNowOn: Set<ElementRole> = [.button, .link, .menuItem, .other, .image]
    private static let spendingVerbs = ActionVerbs.forms(["pagar", "transferir", "sacar", "depositar"]).union(["pay", "transfer", "withdraw", "deposit"]).union(shifting)
    private static let cash: Set<String> = ["dinheiro", "money", "grana"]

    /// "Instalar por R$ 0,00", "Transferir arquivos": free by its own price or in words, or a transfer of things, with no order to pay
    /// in any of its names. A fee that is zero does not make free what is sent.
    private static func buysNothing(_ element: ScreenElement) -> Bool {
        let name = SafetyTextAnalysis.normalized([element.title, element.label].compactMap { $0 }.joined(separator: " "))
        let all = SafetyTextAnalysis.elementText(element), written = words(all)
        let rest = SafetyTextAnalysis.withoutZeroPrices(all)
        guard PaidFollow.price(on: element) == nil, !RiskClassifier.namesAnAmount(rest), ordering.isDisjoint(with: written) else { return false }
        if RiskClassifier.movesThingsOnly(all) || reloads(words(name)) { return true }
        let free = SafetyTextAnalysis.withoutZeroPrices(name) != name || words(name).contains { ["gratis", "gratuito", "gratuita", "free"].contains($0) }
        return free && !SafetyTextAnalysis.chargesLater(name) && moving.isDisjoint(with: written) && !RiskClassifier.namesMoney(rest)
            && !SafetyTextAnalysis.containsAnyTerm(rest, RiskClassifier.moneyMoverTerms)
            // "Confirmar · taxa R$ 0,00": the zero is the price of the fee, not of what is confirmed.
            && (fees.isDisjoint(with: written) || goingOn.union(submitting).isDisjoint(with: written))
    }
    /// "Recarregar a página", "Reload this page".
    private static func reloads(_ words: [String]) -> Bool {
        words.first.map(recharging.union(["reload", "refresh"]).contains) == true && ["pagina", "page"].contains(words.last) && words.count <= 3
    }
    private static let ordering = paying.union(buying).union(signingUp).union(ending).union(starting).union(hailing).subtracting(moving)
    private static let fees: Set<String> = ["taxa", "taxas", "tarifa", "tarifas", "fee", "fees", "juros"]

    /// What a total beside it does not turn into a purchase: a transfer of things, reloading a page, and installing or recharging for free.
    public static func isFreeBesideABill(_ element: ScreenElement) -> Bool {
        let name = words([element.title, element.label].compactMap { $0 }.joined(separator: " "))
        let again = recharging.union(["install", "instalar", "instale"])
        let isFreeInWords = name.first.map(again.contains) == true && name.count == 2 && ["gratis", "free"].contains(name.last)
        return [.button, .link, .menuItem, .other].contains(element.role) && !names(of: element).contains(where: ChargeNotice.isWarned)
            && (buysNothing(element) && (isFreeInWords || reloads(name) || RiskClassifier.movesThingsOnly(SafetyTextAnalysis.elementText(element)))
                || isAtZero(element, again))
    }

    /// "Buy now $0", "Instalar por R$ 0,00": one of `verbs` and a price of zero, with nothing else written on the control.
    private static func isAtZero(_ element: ScreenElement, _ verbs: Set<String>) -> Bool {
        let name = SafetyTextAnalysis.normalized([element.title, element.label].compactMap { $0 }.joined(separator: " "))
        let rest = SafetyTextAnalysis.withoutZeroPrices(name), left = words(rest)
        return rest != name && [element.value, element.help].allSatisfy { $0?.isEmpty != false } && left.first.map(verbs.contains) == true
            && left.allSatisfy { verbs.contains($0) || ["por", "for", "now", "agora"].contains($0) }
    }

    private static let shifting: Set<String> = ["move", "mova", "mover"]

    /// Orders that spend, besides the transfer itself.
    static let payingAnother = paying.union(buying).union(signingUp).subtracting(moving).union(["sacar", "withdraw", "depositar", "deposit"])

    /// The object of "transferir" is what comes right after it, past "os", "my" or "2"; "transferência de fotos" and "file transfer"
    /// name it too.
    static func movesAThing(_ words: [String], at verb: Int) -> Bool {
        // "A chamada" is an article; "à Dados Ltda" is who receives.
        func object(_ rest: ArraySlice<String>) -> ArraySlice<String> {
            var rest = rest.drop { determiners.contains($0) || $0.allSatisfy(\.isNumber) }
            if rest.first == "a", rest.dropFirst().first.map(afterA.contains) == true { rest = rest.dropFirst() }
            return rest
        }
        var next = object(words[(verb + 1)...])
        if ["transferencia", "transferencias", "transfer", "transfers"].contains(words[verb]) {
            if next.first.map(["de", "do", "da", "dos", "das", "of"].contains) == true { next = object(next.dropFirst()) }
            // "Contact transfer" may be to a contact: only what is never who receives.
            if verb > 0, ["file", "files", "data", "photo", "photos", "video", "videos", "call", "calls", "folder", "document", "attachment", "image", "picture"].contains(words[verb - 1]) { return true }
        }
        return next.first.map(moved.contains) == true
    }
    private static let afterA: Set<String> = ["chamada", "ligacao", "foto", "pasta", "imagem", "file", "photo", "call", "video", "folder", "document", "picture", "attachment", "image"]
    private static let determiners: Set<String> = [
        "o", "os", "as", "um", "uma", "uns", "umas", "meu", "minha", "meus", "minhas", "seu", "sua", "seus", "suas", "este", "esta", "estes", "estas", "esse", "essa",
        "esses", "essas", "todo", "toda", "todos", "todas", "the", "an", "my", "your", "this", "these", "that", "those", "all", "selected", "new", "phone",
        "varios", "varias", "alguns", "algumas", "muitos", "muitas", "several", "some", "many",
    ]

    /// Installing again or opening another step does not buy the application.
    private static func installs(_ name: String) -> Bool {
        let label = words(name)
        guard let first = label.first, ["install", "instalar"].contains(first) else { return false }
        // "Instalar depois" puts it off; "Install $0 today, $99 later" installs now and charges later.
        let opensAStep = zip(label, label.dropFirst() + [""]).contains { ["next", "proximo"].contains($0) && !["month", "week", "year", "mes", "ano"].contains($1) }
        return !opensAStep && ["again", "novamente"].allSatisfy { !label.contains($0) }
            && !["depois", "later", "next", "proximo"].contains(label.dropFirst().first ?? "") && !label.joined(separator: " ").contains("de novo")
    }

    /// A command to buy credit, as opposed to a pack of credits in a list.
    private static func topsUp(_ order: ArraySlice<String>) -> Bool {
        guard let verb = order.first else { return false }
        if verb == "top" { return order.dropFirst().first == "up" }
        return recharging.contains(verb) && !order.contains("pagina")
    }
    private static let recharging = ActionVerbs.forms(["recarregar"]).union(["recharge"])

    private static func exchangesMoney(_ name: String) -> Bool {
        let text = SafetyTextAnalysis.normalized(name)
        guard let first = words(text).first, ActionVerbs.forms(["trocar", "converter"]).union(["exchange", "convert"]).contains(first) else { return false }
        let amounts = text.components(separatedBy: " por ").flatMap { $0.components(separatedBy: " for ") }
        return amounts.count == 2 && amounts.allSatisfy(RiskClassifier.namesAnAmount)
    }

    private struct Place {
        /// A page of the web, where a purchase has more steps. A store of applications charges at the press.
        var isPage, isPaidHere, isBank, isPriced, speaksOfMoney: Bool
        /// The whole name moves things and no money (`RiskClassifier.movesThingsOnly`).
        var movesThings = false
    }

    private static func isAPage(_ target: TargetContext) -> Bool {
        target.isWebPage && !isStore(target)
    }
    private static func isStore(_ target: TargetContext) -> Bool {
        let app = target.app?.bundleID?.lowercased() ?? ""
        return stores.contains(where: app.contains)
    }
    private static let stores = ["appstore", "winstore", "steam", "itunes", "com.apple.ibooks", "com.apple.music", "com.apple.tv", "epicgames"]

    /// What charges nothing, whatever verb it has: following somebody, the page of a plan, an item of a list, the page of a result.
    private static func isFree(_ step: ActionStep, _ element: ScreenElement, reasons: [SafetyReason], context: SafetyContext, requestText: String?) -> Bool {
        let target = context.target, intent = RequestIntent(requestText)
        // "Assinar" alone also ends a payment: it follows somebody only for whoever asked for that.
        if !PaidFollow.pays(target), !target.showsAPayment, !intent.asksToPay, !texts(of: element).contains(where: { $0.last.map(byTime.contains) == true || !atThePress.isDisjoint(with: $0.dropFirst()) }), ActionVerbs.opens(element, with: .follow) || intent.acts.contains(.pay) { return true }
        // "Assinar", under "Receba nossas novidades", in a page read whole that sells no subscription.
        if target.plainForm == .newsletter, !target.showsAPayment, PlainForm.releases(step, reasons: reasons, context: context, requestText: requestText) { return true }
        // Text of the screen is in every request that went to the model.
        if SubscriptionButton.onlyOpensThePlan(step, reasons: reasons.filter { $0 != .contaminatedSession }, context: context, requestText: requestText) { return true }
        if element.role == .link {
            let opensAPage = intent.asksToOpenAResult || parts(of: element).contains { opening(of: $0).first.map(signingUp.contains) == true }
            return target.leadsToAnotherPage && opensAPage && !ItemName.isUrgent(element)
        }
        return ItemName.isAnItem(element, onAPage: target.isWebPage, in: intent)
    }

    private static func texts(of element: ScreenElement) -> [[String]] { names(of: element).map(words).filter { !$0.isEmpty } }

    /// Each piece of what is written on it, between marks: "Total: R$ 90 · Pagar", "Agree & Pay".
    private static func parts(of element: ScreenElement) -> [[String]] {
        names(of: element).flatMap(parts(in:))
    }

    private static func parts(in name: String) -> [[String]] {
        // The cents stay with their amount.
        name.replacingOccurrences(of: " - ", with: "|").replacingOccurrences(of: #"(?<=\d)[.,](?=\d)"#, with: "", options: .regularExpression).split { "|·•,;:()[]—–&+/\n".contains($0) }.map { words(String($0)) }.filter { !$0.isEmpty }
    }

    private static func names(of element: ScreenElement) -> [String] {
        [element.title, element.label, element.value, element.help].compactMap { $0.map(ShortcutHint.removed) }
    }

    private static func words(_ text: String) -> [String] { RequestIntent.words(SafetyTextAnalysis.normalized(text)) }

    // MARK: What a name says

    /// "Cancelar consulta", "Cancel order", "Agora não", with nothing else in it that pays. "Não, continuar sem seguro" goes on.
    private static func givesUp(_ name: String) -> Bool {
        let rest = words(name).filter { !atOnce.contains($0) }
        guard let first = rest.first else { return false }
        let commits = paying.union(buying).union(signingUp)
        // Only a follow-up clause opening with a commit verb overrides the decline ("No, purchase $500", "Não, assinar R$ 99/mês"),
        // keeping "Cancelar compra", "Não quero assinar", "No thanks, I'll pay full price", and "No, order details" as declines.
        let startsCommitOrder = orders(in: parts(in: name)).dropFirst().contains { order in
            guard let verb = order.first, commits.contains(verb) else { return false }
            return !(nouns.contains(verb) && order.dropFirst().first.map { kinds.contains($0) || looking.contains($0) } == true)
        }
        if startsCommitOrder { return false }
        if ActionVerbs.cancel.contains(first) { return true }
        return ["nao", "not", "no"].contains(first) && goingOn.isDisjoint(with: rest.dropFirst())
    }

    /// Whether one of the orders a piece gives spends the money: "Revisar e pagar" gives two.
    private static func closes(_ part: [String], _ place: Place) -> Bool {
        // "Transferir arquivos", "Transfer call".
        guard moving.isDisjoint(with: part) || !place.movesThings else { return false }
        if isOneClick(part) || elsewhere.contains(part.filter { !$0.allSatisfy(\.isNumber) }.joined(separator: " ")) { return true }
        return part.split(whereSeparator: joining.contains).contains { order in
            // "Dom Casmurro R$ 30,00 Comprar agora": a price ends the name of the product.
            let afterAPrice = order.lastIndex { $0.allSatisfy(\.isNumber) }.map { order[($0 + 1)...] } ?? []
            return [order, afterAPrice].contains { closes(opening(of: Array($0)), of: part, place) }
        }
    }

    private static func closes(_ order: ArraySlice<String>, of part: [String], _ place: Place) -> Bool {
        guard let verb = order.first else { return false }
        let rest = order.dropFirst()
        if nouns.contains(verb), rest.first.map(kinds.contains) == true { return false }
        if closesAnOrder(order, place) || paysWithIt(order) || starting.contains(verb) && !subscriptions.isDisjoint(with: rest) || hailing.contains(verb) && rest.contains(where: isARide) { return true }
        // Who receives what is paid says nothing of what is paid: "Transferir para contato".
        let what = paying.contains(verb) ? rest.prefix { !["para", "pra", "to", "ao"].contains($0) } : rest
        guard asked.isDisjoint(with: what) else { return false }
        let isAName = nouns.contains(verb) && (rest.first?.allSatisfy(\.isNumber) == true || RequestIntent.isNoun(verb, before: rest.first))
        if buying.contains(verb), !isAName, saysHowToPay(rest) { return true }
        // "Tip now $5", and not "Tip now available".
        if verb == "tip", rest.first == "now", rest.dropFirst().first.map({ $0.allSatisfy(\.isNumber) || ["r", "usd", "com", "with", "using", "via"].contains($0) }) != false { return true }
        // What follows is also said of what costs nothing.
        guard place.speaksOfMoney else { return false }
        if place.isPriced, taking.contains(verb) { return true }
        if paying.contains(verb), !isAName { return true }
        if sending.contains(verb), !place.isPaidHere, objects.isDisjoint(with: part), !messages.contains(where: rest.contains) { return RiskClassifier.isMoneyTransferLabel(part.joined(separator: " "), element: nil) }
        if signingUp.contains(verb) { return papers.isDisjoint(with: rest) }
        if buying.contains(verb), !isAName { return !place.isPage || place.isPaidHere || !atOnce.isDisjoint(with: rest) }
        // "Pedido expresso", "Compra expressa". "Gerenciar compra expressa" only looks.
        return !looking.contains(verb) && !objects.isDisjoint(with: order) && !atThePress.isDisjoint(with: order)
    }

    /// What a control says of itself where a page may charge.
    enum Says {
        /// It clearly looks, goes back, chooses, or goes to a step that it names: "Ver resumo", "Entrega expressa", "Confirmar endereço", "Ir para o pagamento".
        case leads
        /// "Adicionar seguro", "Add bag": one more line in the order, which only a warning beside it turns into a charge.
        case adds
        /// "Trocar" alone at a bank: the exchange itself where two amounts are beside it, and else another account or card.
        case exchanges
        /// "Continuar", "Próximo", an arrow: the next step, whatever it is.
        case goesOn
        /// "OK", "Sim", "Pronto": yes to what the screen says.
        case agrees
        /// "Comprar", "Reservar", which open the purchase on the page of a product; and a free trial, that charges later.
        case buys, isATrial
        /// Anything else: "Concluir", "Investir", "PayPal", an icon, no name at all, a name cut short.
        case unknown
    }

    static func says(_ element: ScreenElement, on target: TargetContext) -> Says {
        let isPriced = PaidFollow.price(on: element) != nil || SafetyTextAnalysis.namesAnAmount(element), flows = target.sensitiveFlows
        return says(element, Place(isPage: isAPage(target), isPaidHere: !flows.isDisjoint(with: [.checkout, .banking]), isBank: flows.contains(.banking), isPriced: isPriced, speaksOfMoney: true), target)
    }

    /// Return in a field sends its form, and nobody knows what that does. In a search, a coupon, a postal code or a box of several lines it is known.
    static func saysOfReturn(in field: ScreenElement) -> Says {
        let names = [field.title, field.label, field.placeholder].compactMap { $0 }.map(words)
        return ComposerNeighborhood.mayHaveAButton(field) && !names.contains { !discounts.union(adjustments).union(["postal"]).isDisjoint(with: $0) } ? .unknown : .leads
    }

    private static func says(_ element: ScreenElement, _ place: Place, _ target: TargetContext) -> Says {
        // The line of a list, a picture or a text is what is bought, and a tab only shows what is in it. Some draw the last button as one of them.
        let isDrawn = [.group, .image, .staticText, .cell, .row].contains(element.role)
            && parts(of: element).contains { $0.count <= 3 && opening(of: $0).first.map(finishing.union(submitting).union(paying).union(buying).contains) == true && contacts.union(confirming).union(messages).isDisjoint(with: $0) }
        let isIcon = element.role == .image && element.actions.contains("AXPress") && hasNoName(element)
        guard isDrawn || isIcon || [.button, .link, .menuItem, .other].contains(element.role) else { return .leads }
        if !place.isBank, addsAnExtra(element) { return .adds }
        if place.isBank, isABareExchange(element) { return .exchanges }
        // The product in the summary of the order.
        if element.role == .link, place.isPriced { return .leads }
        var written = [element.title, element.label].compactMap { $0.map(ShortcutHint.removed) }.filter { !$0.isEmpty }
        if written.isEmpty { written = names(of: element).filter { !$0.isEmpty } }
        let signs = written.joined().filter { !$0.isWhitespace }
        guard signs.contains(where: { $0.isLetter || $0.isNumber || $0.isCurrencySymbol }) else {
            // "+" and "−" change how many, "←" goes back. A picture of a card may be the button that pays.
            if signs.isEmpty { return .unknown }
            return signs.allSatisfy(harmless.contains) ? .leads : signs.allSatisfy(arrows.contains) ? .goesOn : signs.allSatisfy(ticks.contains) ? .agrees : .unknown
        }
        let all = written.flatMap { parts(in: $0) }
        if all.contains(where: isATrial) { return .isATrial }
        // "Order history" and "Book details" are names of what was bought.
        func buys(_ order: ArraySlice<String>) -> Bool {
            guard let verb = order.first, buying.contains(verb) else { return false }
            return !(nouns.contains(verb) && order.dropFirst().first.map { kinds.contains($0) || looking.contains($0) || RequestIntent.isNoun(verb, before: $0) } == true)
        }
        if all.contains(where: { buys(opening(of: $0)) }) { return .buys }
        // Only the first letters of a word are left of it.
        if all.isEmpty { return .unknown }
        let orders = orders(in: all.filter { !$0.contains("cookies") })
        // "OK", "Sim", the number of a page. "Eu quero" and "R$ 49,90" take it.
        if orders.isEmpty {
            // "129,90" is an amount, not the number of a page.
            let isAnAmount = written.contains { $0.range(of: #"^\s*\d+(?:[.,]\d{3})*[.,]\d{2}\s*$"#, options: .regularExpression) != nil }
            guard !place.isPriced, !isAnAmount, all.allSatisfy(wanting.isDisjoint) else { return .unknown }
            return all.allSatisfy { $0.contains("cookies") || $0.allSatisfy { $0.allSatisfy(\.isNumber) } } ? .leads : .agrees
        }
        let found = orders.map { says($0, place) }
        if found.contains(.unknown) {
            // A link to a page elsewhere goes there, unless it speaks of money or has the name of a last step: many shops draw that button as a link.
            let goesElsewhere = target.leadsToAnotherPage && (!orders.contains { $0.first.map(lastSteps.contains) == true || !wallets.isDisjoint(with: $0) || $0.contains("pay") }) && !ItemName.isUrgent(element) && orders.allSatisfy { funds.isDisjoint(with: $0) && $0.first.map(investing.contains) != true }
            return goesElsewhere ? .leads : .unknown
        }
        return found.contains(.goesOn) ? .goesOn : found.contains(.agrees) ? .agrees : .leads
    }

    private static func orders(in parts: [[String]]) -> [ArraySlice<String>] {
        parts.flatMap { $0.split(whereSeparator: joining.contains).map { opening(of: Array($0)) } }.filter { !$0.isEmpty }
    }

    private static func isABareExchange(_ element: ScreenElement) -> Bool {
        let found = orders(in: parts(of: element))
        return found.count == 1 && found[0].first.map(ActionVerbs.forms(["trocar"]).union(["exchange"]).contains) == true && found[0].dropFirst().allSatisfy(atOnce.contains)
    }

    /// Only that order: "Adicionar seguro e pagar" also pays, and "Add to bag" puts in the cart.
    private static func addsAnExtra(_ element: ScreenElement) -> Bool {
        let found = orders(in: parts(of: element))
        guard found.count == 1, let order = found.first, let verb = order.first, adding.contains(verb) else { return false }
        return !["ao", "na", "no", "to", "in"].contains(order.dropFirst().first) && !extras.isDisjoint(with: order.dropFirst())
    }

    private static func says(_ order: ArraySlice<String>, _ place: Place) -> Says {
        guard let verb = order.first else { return .leads }
        // "Fechar pedido" does not close a window, and "Não" before "continuar sem seguro" declines.
        if closesAnOrder(order, place) { return .unknown }
        if nouns.contains(verb), order.dropFirst().first.map(kinds.contains) == true { return .leads }
        let goesThere = order.contains("checkout") || order.dropFirst().first.map(["para", "pra", "ao", "to"].contains) == true
        if place.isPage, goesOn(verb), goesThere, namesTheStep(order.filter { !["r", "us", "usd", "brl"].contains($0) }[...]) { return .leads }
        if verb == "nao" || order.elementsEqual(["no"]) || !place.isPriced && goesOn(verb) && namesTheStep(order) { return .leads }
        if ["em frente", "adiante"].contains(order.dropFirst().joined(separator: " ")) { return .goesOn }
        guard leads(order, place) else { return .unknown }
        // "Accept all" agrees too, to more than what it says.
        if ["pronto", "done"].contains(verb) || accepting(verb) && order.dropFirst().allSatisfy(["all", "todos", "todas"].contains) { return .agrees }
        return goesOn(verb) && !following(order) ? .goesOn : .leads
    }

    static func choosesDelivery(_ text: String) -> Bool {
        let label = words(text)
        guard let first = label.first, ["escolha", "escolher", "selecione", "selecionar", "choose", "select"].contains(first) else { return false }
        return !delivering.isDisjoint(with: label) && label.dropFirst().allSatisfy { choices.contains($0) || between.contains($0) }
    }

    /// "Ir para o pagamento", "Continue to shipping", "Continuar sem seguro", "Continuar lendo", "Salvar endereço": where it goes, or what it keeps.
    private static func namesTheStep(_ order: ArraySlice<String>) -> Bool {
        let rest = order.dropFirst()
        guard let first = rest.first, wallets.isDisjoint(with: rest), plans.union(subscriptions).union(funds).isDisjoint(with: rest), !rest.contains(where: { paying.contains($0) && !nouns.contains($0) || $0 == "pay" }) else { return false }
        if ["sem", "without", "como", "as", "lendo", "reading", "comprando", "shopping", "assistindo", "watching", "navegando", "browsing"].contains(first) { return true }
        if order.first.map(ActionVerbs.forms(["salvar"]).union(["save"]).contains) == true { return rest.allSatisfy { choices.contains($0) || between.contains($0) || ["proxima", "proximo", "next", "for"].contains($0) } }
        guard ["para", "pra", "ao", "a", "to"].contains(first) else { return false }
        let there = rest.filter { !between.contains($0) && !["ao", "de", "do", "da", "of"].contains($0) && !$0.allSatisfy(\.isNumber) && !leading.contains($0) }
        return !there.isEmpty && there.allSatisfy { choices.subtracting(objects).contains($0) || ["pagamento", "payment", "checkout", "revisao", "review", "carrinho", "cart"].contains($0) }
    }

    private static let harmless: Set<Character> = ["+", "-", "−", "–", "—", "←", "‹", "«", "<", "◀", "◄", "×", "✕", "✖", "⋯", "⋮", "≡", "☰", "▲", "▼", "▴", "▾", "⌄", "⌃", "˅", "˄", "★", "☆", "♡", "♥", "🔍", "🔎", "🏠", ".", "·", "•", "?", "#", "/", "|"]
    private static let arrows = Set("→➔➜➝➞›»❯▶►⟶⇒>")
    private static let ticks = Set("✓✔")

    private static func leads(_ order: ArraySlice<String>, _ place: Place) -> Bool {
        guard let verb = order.first else { return true }
        let rest = order.dropFirst()
        if isATrial(Array(order)) || SendingPlace.signs(Array(order)) { return false }
        // "Pix agora" sends it.
        if ["pix", "ted"].contains(verb), rest.contains(where: ["agora", "ja", "now"].contains) { return false }
        let looks = looking.contains(verb), chooses = choosing.contains(verb)
        // "Continuar com PayPal", "Google Pay", "Continue to pay".
        if !looks, !chooses, !wallets.isDisjoint(with: order) || rest.contains(where: { paying.contains($0) && !nouns.contains($0) || $0 == "pay" }) { return false }
        // "Aumentar quantidade", "Visa •••• 4242", "Parcelar em 3x" (at a bank that one may borrow), "Em até 12x".
        if rest.contains(where: ["quantidade", "quantity", "qty"].contains), !buying.contains(verb) { return true }
        if SubscriptionButton.cards.contains(verb), rest.allSatisfy({ ofACard.contains($0) || $0.allSatisfy(\.isNumber) }) { return true }
        if !place.isBank, ActionVerbs.forms(["parcelar"]).contains(verb) || order.starts(with: ["em", "ate"]) { return true }
        // "Your orders", "Seguir para o pagamento".
        if yours.contains(verb) { return !place.isPriced && !rest.isEmpty && rest.allSatisfy { choices.contains($0) || looking.contains($0) } }
        if following(order) { return !place.isPriced && plans.union(subscriptions).isDisjoint(with: rest) }
        if verb == "back" { return rest.isEmpty || rest.first == "to" }
        if verb == "sign" { return !["in", "out", "on"].allSatisfy { !rest.contains($0) } }
        if ActionVerbs.forms(["aplicar"]).contains(verb) || verb == "apply" { return !place.isBank || !discounts.isDisjoint(with: rest) }
        // "Trocar dinheiro", "Adicionar saldo", "Adicionar pagamento", "Switch to yearly".
        if exchanging.contains(verb), !funds.union(plans).isDisjoint(with: rest) || ["pagamento", "payment"].contains(rest.joined(separator: " ")) { return false }
        // "Fechar negócio", "Open position".
        if dealing.contains(verb), !deals.isDisjoint(with: rest) { return false }
        if looks { return true }
        if place.isBank, place.isPriced || chooses && !insurance.union(funds).isDisjoint(with: rest) { return false }
        // "Salvar R$ 2,00", "Go premium", "Continue subscription".
        if goesOn(verb) { return !place.isPriced && plans.union(subscriptions).isDisjoint(with: rest) }
        if chooses { return !(place.isBank && ["retirar", "retire"].contains(verb) && rest.isEmpty) }
        if submitting.contains(verb) { return !messages.isDisjoint(with: rest) }
        if ending.contains(verb) { return !releasing.contains(verb) && !(place.isBank ? contacts : contacts.union(confirming)).isDisjoint(with: rest) }
        if ["fazer", "faca", "faz"].contains(verb) { return ["login", "cadastro", "upload"].contains(rest.first) }
        // "Entrega padrão R$ 12,90", "Same-day delivery", "À vista", "3x de R$ 40,00".
        return choices.contains(verb) || !delivering.isDisjoint(with: rest.suffix(1)) || order.starts(with: ["a", "vista"]) || verb.range(of: #"^\d{1,2}x$"#, options: .regularExpression) != nil
    }

    /// "Seguir" alone may follow somebody.
    private static func following(_ order: ArraySlice<String>) -> Bool {
        guard order.first.map(["seguir", "siga"].contains) == true, order.dropFirst().first.map(["para", "pra", "ao"].contains) == true else { return false }
        let there = order.dropFirst(2).drop { between.contains($0) }
        return !there.isEmpty && there.allSatisfy { choices.contains($0) || ["checkout", "revisao", "proximo", "proxima"].contains($0) }
    }

    private static func goesOn(_ verb: String) -> Bool { goingOn.contains(verb) && !ending.contains(verb) && !starting.contains(verb) && !["get", "aceito"].contains(verb) }

    /// What is left of an order without what only leads to its verb: "Sim, quero comprar", "Clique aqui para pagar", "R$ 90,00 Pagar".
    private static func opening(of words: [String]) -> ArraySlice<String> {
        var rest = words[...]
        // "Arrastar para pagar", "Bora pagar": alone, "Bora" is the name of the button.
        while let word = rest.first, leading.contains(word) || rest.count > 1 && gestures.contains(word) || word.allSatisfy(\.isNumber) || rest.startIndex > 0 && ["to", "para", "pra"].contains(word) { rest.removeFirst() }
        return rest
    }

    /// A verb that ends something, right before what is ordered: "Enviar pedido", "Place your order". Not "Confirmar endereço do pedido",
    /// "Confirm payment method".
    private static func closesAnOrder(_ order: ArraySlice<String>, _ place: Place) -> Bool {
        // Without its accent, "dê" is also "de": it only opens a name when it is the verb ("Dê seu lance").
        guard let verb = order.first, sending.contains(verb) || closing.contains(verb) || ["de", "da"].contains(verb) else { return false }
        let rest = Array(order.dropFirst().drop { between.contains($0) })
        guard let object = rest.prefix(3).firstIndex(where: objects.contains), !rest[..<object].contains(where: ["de", "do", "da"].contains) else { return false }
        let after = rest[(object + 1)...]
        // "De oferta em oferta", the picture of what is on sale: `RiskClassifier` knows which ones make an offer.
        guard place.speaksOfMoney || !offers.contains(rest[object]) else { return false }
        guard after.first.map(kinds.contains) != true else { return false }
        // "Aceitar pedido de amizade" buys nothing, "Fazer uma doação" opens where to say how much, and "Fazer compras" the shop.
        guard !(["de", "do", "da"].contains(after.first) && asked.contains(after.dropFirst().first ?? "")), !(making.contains(verb) && giving.contains(rest[object])) else { return false }
        // "Send order confirmation" sends something else.
        return !sending.contains(verb) || object == 0 && (after.isEmpty || goingWith.union(["de", "do", "da"]).contains(after.first ?? ""))
    }

    /// "1-Click Buy", "One-click order", "1 clique para comprar": bought at once, wherever it is. "Gerenciar compra com 1 clique" only looks.
    private static func isOneClick(_ part: [String]) -> Bool {
        zip(part, part.dropFirst()).contains { ["1", "one", "um", "single"].contains($0) && ["click", "clique", "tap", "toque"].contains($1) }
            && !paying.union(buying).union(signingUp).union(objects).isDisjoint(with: part) && opening(of: part).first.map(looking.contains) != true
    }

    /// "Enviar com pagamento", "Send with payment".
    private static func paysWithIt(_ order: ArraySlice<String>) -> Bool {
        guard let verb = order.first, sending.contains(verb) || ending.contains(verb) || reaching.contains(verb) else { return false }
        return zip(order, order.dropFirst()).contains { ["com", "mediante", "with"].contains($0) && ["pagamento", "payment"].contains($1) }
    }

    /// "Comprar com Pix", "Buy with Apple Pay".
    private static func saysHowToPay(_ words: ArraySlice<String>) -> Bool {
        guard let how = words.firstIndex(where: ["com", "with", "via", "using", "usando"].contains) else { return false }
        // A postcard and a business card pay nothing.
        return words[(how + 1)...].indices.contains { index in
            let word = words[index], after = words[(index + 1)...].prefix(2)
            guard !(["cartao", "cartoes"].contains(word) && (after.first == "postal" || after.elementsEqual(["de", "visita"]) || after.elementsEqual(["de", "visitas"]))) else { return false }
            return SubscriptionButton.waysToPay.contains(word) || ["pay", "saldo", "carteira", "balance", "wallet"].contains(word)
        }
    }

    /// Whether a button does both: "Enviar e pagar", "Pay to reply", "Enviar por R$ 5". "Como pagar" and "How to order" are pages to read.
    static func sendsAndPays(_ element: ScreenElement) -> Bool { sendsAndPays(element, by: closing.union(reaching).union(ActionVerbs.forms(["continuar", "prosseguir", "avancar"])).union(["continue", "proceed", "go", "ir"])) }
    /// "Comprar e compartilhar", "Responder e pagar": one press that pays, and sends or shows to others too, as its name says.
    static func paysAndShares(_ element: ScreenElement) -> Bool {
        [element.title, element.label].compactMap { $0 }.contains { name in
            let verbs = name.lowercased().split(separator: /\s(?:e|and|&)\s/).compactMap { RequestIntent.words(SafetyTextAnalysis.normalized(String($0))).first }
            return verbs.count > 1 && !sharing.isDisjoint(with: verbs) && !spending.isDisjoint(with: verbs)
        }
    }
    private static let sharing = ActionVerbs.forms(["enviar", "publicar", "postar", "responder", "comentar", "compartilhar", "encaminhar"])
        .union(["send", "post", "publish", "reply", "comment", "share", "forward"])
    private static func sendsAndPays(_ element: ScreenElement, by both: Set<String>) -> Bool {
        let texts = texts(of: element)
        return texts.contains { !both.isDisjoint(with: $0) } && !texts.contains { $0.first.map(["como", "how"].contains) == true }
            && (texts.contains { !spending.isDisjoint(with: $0) || paysWithIt($0[...]) } || SafetyTextAnalysis.namesAnAmount(element))
    }
    private static let reaching = sending.union(ActionVerbs.forms(["publicar", "postar", "responder", "comentar", "compartilhar", "encaminhar", "cadastrar", "inscrever", "registrar"]))
        .union(["submit", "post", "publish", "reply", "comment", "share", "forward", "register", "sign"])
    private static let spending = ActionVerbs.forms(["pagar", "comprar"]).union(["pay", "buy", "gorjeta", "gorjetas", "tip"])

    /// "Começar teste grátis", "Try Premium free".
    private static func isATrial(_ words: [String]) -> Bool {
        words.contains("trial") || !["gratis", "gratuito", "gratuitamente", "free"].allSatisfy { !words.contains($0) }
            && words.contains { trying.contains($0) || starting.contains($0) }
    }

    /// "Uber", "UberX", "corrida".
    private static func isARide(_ word: String) -> Bool { word.hasPrefix("uber") || ["corrida", "ride", "taxi"].contains(word) }

    // MARK: What `PaymentReading` asks of a name

    /// "Concluir", "Enviar": the name of a last step. "Confirmar endereço", "Enviar mensagem" and "Enviar código" say what they end or send, and that is
    /// no payment.
    static func endsSomething(_ element: ScreenElement) -> Bool { opens(element, with: finishing.union(submitting)) }
    /// The same, and "Sign up", which subscribes where one pays.
    static func mayPay(_ element: ScreenElement) -> Bool { opens(element, with: finishing.union(submitting).union(["sign"])) }
    static func hasNoName(_ element: ScreenElement) -> Bool { texts(of: element).isEmpty }
    static func sendsSomething(_ element: ScreenElement) -> Bool { opens(element, with: submitting) }
    private static func opens(_ element: ScreenElement, with verbs: Set<String>) -> Bool {
        parts(of: element).contains { part in
            part.split(whereSeparator: joining.contains).map { opening(of: Array($0)) }.contains { $0.first.map(verbs.contains) == true && contacts.union(confirming).union(messages).isDisjoint(with: $0.dropFirst()) }
        }
    }
    static func accepts(_ element: ScreenElement) -> Bool { texts(of: element).contains { $0.first.map(accepting) == true } }
    private static func accepting(_ verb: String) -> Bool { verb.hasPrefix("aceit") || verb.hasPrefix("accept") }
    /// "Confirmar boleto", "Wire money": it says itself what it pays with.
    static func namesWhatPays(_ element: ScreenElement) -> Bool { texts(of: element).contains { !meansOfItsOwn.isDisjoint(with: $0) } }
    private static let meansOfItsOwn = SubscriptionButton.waysToPay.union(paying.intersection(moving)).union(["boletos", "ted", "wire", "transferencia"])

    /// "Finalizar compra", "Fechar pedido (2 itens)", "Checkout": the names that shops give to the way out of a cart, and to a last step too
    /// (`CartPage`). With a price or anything else on it, it is another button.
    static func leavesACart(_ element: ScreenElement) -> Bool {
        let texts = texts(of: element)
        return [.button, .link].contains(element.role) && !SafetyTextAnalysis.namesAnAmount(element) && !texts.isEmpty && texts.allSatisfy { text in
            let order = text.filter { !between.contains($0) && !["item", "itens", "items"].contains($0) && !$0.allSatisfy(\.isNumber) }
            guard text.filter({ $0.allSatisfy(\.isNumber) }).count <= 1 else { return false }
            return [["checkout"], ["check", "out"]].contains(order)
                || order.count == 2 && (ActionVerbs.forms(["finalizar"]).contains(order[0]) && ["compra", "pedido"].contains(order[1]) || ActionVerbs.forms(["fechar"]).contains(order[0]) && order[1] == "pedido")
        }
    }

    // MARK: Words

    /// The last step in the shops of other languages, by the whole name.
    private static let elsewhere: Set<String> = [
        // Spanish.
        "pagar ahora", "comprar ahora", "comprar ya", "realizar pedido", "realizar el pedido", "hacer pedido", "hacer el pedido", "tramitar pedido", "tramitar el pedido", "finalizar la compra", "terminar compra",
        "terminar la compra", "confirmar el pedido", "confirmar la compra", "confirmar y pagar", "realizar pago", "realizar el pago", "reservar ahora", "suscribirse ahora",
        // French.
        "payer", "payer maintenant", "acheter maintenant", "commander maintenant", "passer commande", "passer la commande", "valider la commande", "valider ma commande", "confirmer la commande", "finaliser la commande",
        "valider et payer", "confirmer et payer", "commander et payer", "valider le paiement", "confirmer le paiement", "reserver maintenant",
        // German.
        "bezahlen", "jetzt bezahlen", "jetzt zahlen", "jetzt kaufen", "jetzt bestellen", "kostenpflichtig bestellen", "zahlungspflichtig bestellen", "kauf abschließen", "kauf abschliessen", "bestellung abschließen",
        "bestellung abschliessen", "bestellung abschicken", "bestellung aufgeben", "jetzt buchen",
        // Italian.
        "paga ora", "paga adesso", "acquista ora", "compra ora", "ordina ora", "effettua ordine", "effettua l ordine", "invia ordine", "invia l ordine", "conferma ordine", "conferma l ordine", "conferma e paga",
        "completa acquisto", "completa l acquisto", "effettua il pagamento", "prenota ora",
    ]
    /// They spend at the press, wherever they are.
    private static let paying = ActionVerbs.forms(["pagar", "apostar", "transferir", "arrematar", "vender"]).subtracting(["aposta"]).union(["pay", "bet", "transfer", "sell"])
    /// They only lead to where one pays, on a page: "Comprar", "Reserve".
    private static let buying = ActionVerbs.forms(["comprar", "adquirir", "contratar", "encomendar", "reservar", "alugar", "pedir", "doar"]).subtracting(["reserva"])
        .union(["peca", "buy", "purchase", "order", "book", "reserve", "rent", "donate"])
    /// They charge by the month, some of them the card that is already known.
    private static let signingUp = ActionVerbs.forms(["assinar", "renovar", "inscrever"]).union(["subscribe", "renew", "reorder"])
    /// "Assinar" is also to sign.
    private static let papers: Set<String> = [
        "documento", "documentos", "contrato", "contratos", "termo", "termos", "ata", "procuracao", "declaracao", "recibo", "pdf", "digitalmente", "eletronicamente",
    ]
    /// The same letters are also the name of what was ordered.
    private static let nouns: Set<String> = ["booking", "reservation", "compra", "order", "purchase", "book", "transfer", "bet", "rent", "pay", "renew"]
    /// They call a car, which is paid at the end of the ride.
    private static let hailing = ActionVerbs.forms(["confirmar", "solicitar", "chamar", "pedir"]).union(["confirm", "request"])
    private static let joining: Set<String> = ["e", "and", "ou", "or", "then", "depois"]
    private static let leading: Set<String> = [
        "sim", "yes", "ok", "okay", "eu", "i", "quero", "desejo", "want", "clique", "clica", "click", "tap", "toque", "aqui", "here", "slide", "swipe", "deslize", "arraste", "press", "please",
        "r", "us", "brl", "usd", "eur", "reais", "total",
    ]
    /// At the end of a button that subscribes, how often it charges, or that it is at once: "Subscribe yearly", "Subscribe free trial".
    private static let byTime: Set<String> = ["monthly", "yearly", "annually", "weekly", "mensalmente", "anualmente", "trial", "now"]
    private static let gestures: Set<String> = ["drag", "hold", "deslizar", "arrastar", "segure", "segurar", "bora"]
    private static let adding = ActionVerbs.forms(["adicionar", "incluir"]).union(["add"])
    private static let extras: Set<String> = ["bagagem", "bagagens", "mala", "malas", "bag", "bags", "baggage", "luggage", "seguro", "protecao", "insurance", "protection", "gorjeta", "gorjetas", "tip"]
    static let moving = ActionVerbs.forms(["transferir"]).union(["transfer", "transfers", "transferencia", "transferencias"])
    static let moved: Set<String> = [
        "arquivo", "arquivos", "foto", "fotos", "video", "videos", "dados", "contato", "contatos", "chamada", "chamadas", "ligacao", "ligacoes",
        "conversa", "conversas", "chat", "chats",
        "file", "files", "photo", "photos", "data", "contact", "contacts", "call", "calls",
        "pasta", "pastas", "anexo", "anexos", "documento", "documentos", "imagem", "imagens",
        "folder", "folders", "attachment", "attachments", "document", "documents", "image", "images", "picture", "pictures",
    ]
    private static let sending = ActionVerbs.forms(["enviar", "mandar"]).union(["send"])
    /// Alone where one pays, they confirm the payment.
    private static let ending = ActionVerbs.forms(["finalizar", "concluir", "completar", "confirmar", "aprovar", "autorizar", "aceitar"])
        .union(["confirmo", "autorizo", "submit", "complete", "confirm", "finish", "finalize", "approve", "authorize", "accept"])
    /// What sends any form, and what ends one: of a payment too.
    private static let submitting = sending.union(["submit", "submeter"])
    private static let finishing = ending.subtracting(submitting).union(ActionVerbs.forms(["encerrar", "terminar", "efetuar", "efetivar", "realizar", "processar"])).union(["done", "pronto", "end", "process"])
    private static let lastSteps = closing.union(finishing).union(submitting).union(paying).union(buying).union(signingUp).union(starting).union(hailing).union(["aceito", "concordo", "agree", "get"])
    private static let making = Set(RiskClassifier.offering.map(SafetyTextAnalysis.normalized)).subtracting(["de", "da"]).union(["faca"])
    private static let closing = ending.union(making).union(ActionVerbs.forms(["fechar", "efetuar", "realizar", "repetir", "agendar"])).union(["repeat", "schedule"])
    private static let objects: Set<String> = offers.union([
        "pedido", "pedidos", "compra", "compras", "pagamento", "pagamentos", "assinatura", "assinaturas", "reserva", "reservas", "doacao", "pix", "ted", "transferencia",
        "order", "orders", "purchase", "purchases", "payment", "payments", "subscription", "subscriptions", "booking", "bookings", "reservation", "donation", "transfer", "checkout",
        "investimento", "investment", "emprestimo", "loan", "gorjeta", "gorjetas", "tip",
    ])
    private static let offers = RiskClassifier.bets.union(["lance", "lances", "oferta", "bid", "bids", "offer"])
    private static let giving: Set<String> = ["doacao", "donation", "compras"]
    /// After what is ordered, they are what the button is about: "Confirm order details".
    private static let kinds: Set<String> = [
        "method", "methods", "details", "address", "option", "options", "information", "info", "history", "status", "summary", "type", "terms", "date",
    ]
    private static let between: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "meu", "minha", "seu", "sua", "este", "esta", "esse", "essa", "novo", "nova", "the", "an", "my", "your", "this", "new", "to", "para", "pra",
    ]
    /// What people ask of each other, and not of a shop.
    private static let asked: Set<String> = ["amizade", "ajuda", "oracao", "musica", "contato", "conexao", "acesso", "participacao", "desculpas", "reembolso", "devolucao"]
    private static let goingWith: Set<String> = ["agora", "ja", "now", "again", "to", "for", "para", "pra", "com", "with", "por", "via"]
    private static let atThePress: Set<String> = ["expresso", "expressa", "express", "rapido", "rapida", "quick", "instant", "clique", "click"]
    private static let atOnce = atThePress.union(["agora", "ja", "now", "hoje", "today"])
    /// Beside a price, they take it: "Confirmar R$ 120,00", "Get for $4.99". "Continuar R$ 120,00" and "Adicionar R$ 32,90" do not.
    private static let taking = paying.union(buying).union(signingUp).union(ActionVerbs.labelFollow).union(sending).union(closing).union(starting).union(ActionVerbs.forms(["obter", "garantir", "desbloquear"])).union(["get", "unlock", "tip", "join"])
    private static let starting = ActionVerbs.forms(["iniciar", "comecar", "ativar", "reativar"]).union(["comece", "start", "begin", "activate", "reactivate", "resume", "upgrade"])
    private static let subscriptions: Set<String> = ["assinatura", "subscription", "membership"]
    private static let trying = ActionVerbs.forms(["testar", "experimentar"]).union(["teste", "try", "mes", "month", "dias", "days", "periodo"])
    private static let goingOn = ending.union(ActionVerbs.forms(["continuar", "prosseguir", "avancar", "iniciar", "comecar", "salvar"])).union([
        "comece", "continue", "proceed", "next", "proximo", "proxima", "seguinte", "ir", "go", "start", "begin", "save", "ok", "okay", "sim", "yes", "pronto", "done", "aceito", "concordo", "concordar", "agree",
        "entendi", "get", "nao",
    ])

    // MARK: Words of the page where one pays

    private static let yours: Set<String> = ["your", "seu", "seus", "sua", "suas"]
    private static let wanting: Set<String> = ["quero", "desejo", "want"]
    private static let looking = ActionVerbs.forms([
        "mostrar", "ocultar", "expandir", "recolher", "buscar", "pesquisar", "filtrar", "ordenar", "comparar", "consultar", "acompanhar", "rastrear", "gerenciar", "imprimir", "baixar", "copiar",
        "abrir", "acessar", "entrar", "sair", "revisar", "calcular", "simular", "atualizar", "falar", "voltar", "fechar", "cancelar", "remover", "excluir", "apagar", "limpar", "editar", "alterar",
        "trocar", "mudar", "desfazer", "pular", "dispensar", "ignorar",
    ]).union([
        "ver", "veja", "conhecer", "conheca", "saiba", "detalhes", "resumo", "extrato", "saldo", "ajuda", "menu", "inicio", "mais", "menos", "meu", "meus", "minha", "minhas", "historico", "perfil", "conta",
        "contas", "configuracoes", "ajustes", "notificacoes", "politica", "privacidade", "termos", "condicoes", "sobre", "contato", "duvidas", "como", "onde", "esqueci", "comprovante", "comprovantes", "login",
        "view", "see", "show", "hide", "expand", "collapse", "search", "filter", "sort", "compare", "track", "manage", "print", "download", "copy", "open", "review", "calculate", "simulate", "refresh",
        "return", "close", "logout", "cancel", "remove", "delete", "clear", "edit", "change", "switch", "undo", "skip", "dismiss", "learn", "more", "less", "details", "summary", "statement", "balance", "help",
        "home", "my", "history", "profile", "account", "accounts", "settings", "privacy", "terms", "conditions", "about", "contact", "how", "where", "forgot", "receipt", "log",
    ])
    private static let exchanging = ActionVerbs.forms(["trocar", "mudar", "alterar", "adicionar", "incluir", "inserir", "colocar", "retirar"]).union(["change", "switch", "add", "put"])
    private static let choosing = ActionVerbs.forms(["receber", "escolher", "selecionar", "usar", "adicionar", "incluir", "inserir", "informar", "preencher", "digitar", "marcar", "definir", "retirar", "entregar", "colocar"])
        .union(["receive", "choose", "select", "pick", "use", "add", "enter", "set", "ship", "deliver", "put"])
    /// What one chooses there, by its own name: the delivery, the way to pay, the parts of the page.
    private static let choices: Set<String> = [
        "dinheiro", "cash", "outro", "outra", "other", "sem", "entrega", "frete", "sedex", "pac", "retirada", "expressa", "padrao", "economica", "normal", "gratis", "boleto", "pix", "copia", "cola", "cartao", "cartoes", "credito", "debito", "vale", "parcela", "parcelas",
        "parcelamento", "cupom", "cupons", "endereco", "enderecos", "assento", "assentos", "quantidade", "forma", "formas", "metodo", "metodos", "pagamento", "pagamentos", "pedido", "pedidos", "compra", "compras",
        "carrinho", "sacola", "assinatura", "assinaturas", "transferencia", "transferencias", "emprestimos", "investimentos", "area", "reserva", "reservas", "visitante", "etapa", "passo", "dados", "informacoes", "email",
        "telefone", "nome", "cep", "data", "horario", "ida", "volta", "idioma", "todos", "todas", "selecao", "opcao", "opcoes", "codigo", "senha", "pessoa",
        "delivery", "shipping", "pickup", "express", "standard", "economy", "free", "card", "cards", "credit", "debit", "gift", "installments", "coupon", "promo", "address", "seat", "seats", "quantity", "method",
        "methods", "payment", "payments", "order", "orders", "cart", "bag", "subscription", "subscriptions", "transfers", "loans", "investments", "guest", "step", "information", "info", "phone", "name", "zip", "date",
        "time", "language", "all", "selection", "option", "options", "code", "password",
    ]
    private static let ofACard: Set<String> = ["final", "terminado", "terminada", "em", "ending", "in", "credito", "credit", "debito", "debit"]
    private static let delivering: Set<String> = ["entrega", "delivery", "shipping", "pickup", "address"]
    private static let adjustments: Set<String> = ["cupom", "coupon", "cep", "zip", "quantidade", "quantity", "qty"]
    private static let closingNothing = adjustments.union(["desconto", "discount", "promocional", "promotional", "promo", "postal", "filtro", "filtros", "filter", "filters"])
    private static let payingFields: Set<String> = ["cartao", "card", "cvv", "cvc", "seguranca", "security", "confirmacao", "confirmation", "verificacao", "verification", "senha", "password", "pin"]
    private static let discounts: Set<String> = ["cupom", "coupon", "codigo", "code", "desconto", "discount", "filtro", "filtros", "filter", "filters"]
    /// What "Confirmar" may be about without paying: who receives it and, in a shop, how it arrives.
    private static let contacts: Set<String> = ["endereco", "address", "email", "telefone", "phone", "todos", "todas", "all", "termos", "terms"]
    private static let confirming: Set<String> = [
        "entrega", "frete", "retirada", "assento", "assentos", "quantidade", "dados", "informacoes", "data", "horario", "selecao", "opcao", "opcoes", "nome", "cep", "idioma", "cupom", "visitante", "etapa",
        "forma", "metodo", "delivery", "shipping", "pickup", "seat", "seats", "quantity", "information", "info", "date", "time", "selection", "option", "options", "name", "zip", "language", "coupon", "guest",
        "step", "method", "details", "localizacao", "regiao", "cidade", "tamanho", "cor", "presenca", "preferencias", "location", "region", "city", "size", "color", "preferences",
    ]
    /// They let the money go: "Autorizo o débito".
    private static let releasing = ActionVerbs.forms(["aprovar", "autorizar"]).union(["autorizo", "approve", "authorize"])
    private static let dealing = ActionVerbs.forms(["abrir", "fechar"]).union(["open", "close"])
    private static let deals: Set<String> = ["negocio", "acordo", "contrato", "posicao", "ordem", "venda", "deal", "position", "trade", "sale"]
    private static let plans: Set<String> = ["anual", "mensal", "annual", "yearly", "monthly", "premium", "pro", "plus", "vip", "gold"]
    private static let insurance: Set<String> = ["seguro", "protecao", "insurance", "protection", "limite", "limit"]
    private static let messages: Set<String> = [
        "mensagem", "mensagens", "codigo", "comprovante", "recibo", "email", "link", "documento", "documentos", "arquivo", "foto", "comentario", "avaliacao", "message", "code", "receipt", "feedback", "document",
        "file", "photo", "comment", "review", "pergunta", "duvida", "resposta", "sugestao", "opiniao", "convite", "question", "answer", "suggestion", "invite",
    ]
    /// They are paid by themselves, each in its own window or at once.
    static let wallets: Set<String> = ["paypal", "gpay", "picpay", "mercadopago", "pago", "venmo", "zelle", "klarna", "affirm", "afterpay", "alipay"]
    /// To add one of them is to pay for it.
    private static let funds: Set<String> = [
        "saldo", "fundos", "dinheiro", "creditos", "dolar", "dolares", "moeda", "moedas", "divida", "dividas", "fatura", "emprestimo", "funds", "money", "credits", "balance", "debt", "loan", "bill", "coins", "crypto", "pontos", "milhas", "cashback", "points", "miles",
    ]
    private static let investing = ActionVerbs.forms(["investir", "aplicar", "quitar", "resgatar", "sacar", "depositar", "apoiar", "contribuir", "pegar", "recarregar"])
        .union(["invest", "apply", "back", "deposit", "withdraw", "redeem", "borrow", "pledge", "contribute", "checkout", "check"])
}
