import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A step planned before the screen changed acts on the item it was planned for, or not at all (21/12/2026): role,
/// name and place are the same for every "Arquivar" of a list, and the list moves up when a row leaves it.
@Suite("A step's target is told apart by its item", .timeLimit(.minutes(5)))
struct TargetIdentityTests {
    private static let app = LoopTestFixtures.sampleApp

    private static func element(
        _ id: String, _ role: ElementRole, _ raw: String, label: String? = nil, value: String? = nil,
        x: Double = 0, y: Double, width: Double = 80, height: Double = 30, parent: String? = nil, depth: Int = 1
    ) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: raw, label: label, value: value,
                      frame: Rect(x: x, y: y, width: width, height: height), actions: role == .button ? ["AXPress"] : [],
                      parent: parent.map(ElementID.init(rawValue:)), depth: depth, app: app)
    }

    private static func screen(_ elements: [ScreenElement]) -> AccessibilitySnapshot {
        var snapshot = LoopTestFixtures.snapshot(elements: elements, focused: nil)
        snapshot.windowTitle = "Caixa de entrada"
        return snapshot
    }

    /// How a list reaches the loop: rows with their name, rows whose name is only in a text inside a cell, the plain
    /// groups of a web page, and a flat reading without parents.
    enum Shape: String, CaseIterable, Sendable { case namedRows, cells, webGroups, flat }

    private static func inbox(_ names: [String], _ shape: Shape) -> AccessibilitySnapshot {
        var elements = [element("list", .list, "AXList", label: "Mensagens", y: 0, width: 700, height: 900, depth: 0)]
        for (index, name) in names.enumerated() {
            let y = 100 + Double(index) * 60
            func id(_ part: String) -> String { "\(part)\(index + 1)" }
            let text = element(id("t"), .staticText, "AXStaticText", value: name, x: 10, y: y + 10, width: 300, depth: 3)
            let button = element(id("b"), .button, "AXButton", label: "Arquivar", x: 500, y: y + 10, depth: 3)
            func inside(_ element: ScreenElement, _ parent: String) -> ScreenElement {
                var element = element
                element.parent = ElementID(rawValue: parent)
                return element
            }
            switch shape {
            case .namedRows:
                elements += [element(id("r"), .row, "AXRow", label: name, y: y, width: 600, height: 50, parent: "list"),
                             inside(button, id("r"))]
            case .cells:
                elements += [element(id("r"), .row, "AXRow", y: y, width: 600, height: 50, parent: "list"),
                             element(id("c"), .cell, "AXCell", y: y, width: 400, height: 50, parent: id("r"), depth: 2),
                             inside(text, id("c")),
                             element(id("d"), .cell, "AXCell", x: 400, y: y, width: 200, height: 50, parent: id("r"), depth: 2),
                             inside(button, id("d"))]
            case .webGroups:
                elements += [element(id("g"), .group, "AXGroup", y: y, width: 600, height: 50, parent: "list"),
                             inside(text, id("g")),
                             element(id("a"), .group, "AXGroup", x: 480, y: y, width: 120, height: 50, parent: id("g"), depth: 2),
                             inside(button, id("a"))]
            case .flat:
                elements += [text, button]
            }
        }
        return screen(elements)
    }

    private static func click(_ id: String, generation: UInt64 = 1) -> ActionStep {
        let target = ElementID(rawValue: id)
        return ActionStep(id: UUID(), action: .click(target: .element(target), button: .left, count: 1), origin: .planner,
                          provenance: StepProvenance(referencedElementIDs: [target], snapshotGeneration: generation))
    }

    private static func carried(
        _ id: String, from earlier: AccessibilitySnapshot, to now: AccessibilitySnapshot, clocksForgiven: Bool = false
    ) -> Action? {
        PlannerRoundPolicy.carriedOver(click(id), plannedOn: earlier, now: now, nowGeneration: 2, clocksForgiven: clocksForgiven)?.action
    }

    @Test(arguments: Shape.allCases)
    func theSecondRowsButtonIsNotTheOneThatMovedIntoItsPlace(shape: Shape) {
        let before = Self.inbox(["Fatura", "Contrato", "Convite"], shape)
        #expect(Self.carried("b2", from: before, to: Self.inbox(["Contrato", "Convite", "Aviso"], shape)) == nil)
        #expect(Self.carried("b2", from: before, to: before) != nil, "nothing changed")
        let below = Self.inbox(["Fatura", "Contrato", "Aviso"], shape)
        #expect(Self.carried("b2", from: before, to: below) != nil, "another row changed, this one did not")
    }

    /// The whole turn: the first click archives a row, the list moves up, and the second one is planned again.
    @Test(arguments: Shape.allCases)
    func archivingTheFirstTwoNeverArchivesTheThird(shape: Shape) async {
        let before = Self.inbox(["Fatura", "Contrato", "Convite"], shape)
        let after = Self.inbox(["Contrato", "Convite"], shape)
        let rounds = RoundCounter()
        let router = FakeTurnRouter(routeHandler: { _, _ in
            .planner(stream: Self.plan([.action(Self.click("b1")), .action(Self.click("b2")), .control(.done)]))
        }, continueHandler: { _, _ in
            rounds.add()
            return Self.plan([.control(.done)])
        })
        let harness = LoopTestHarness(
            observer: FakeObserver(
                snapshot: before,
                reobserveHandler: { _, _ in ObservationUpdate(snapshot: after, elementsInvalidated: true, generation: 2) }),
            router: router)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("arquiva as duas primeiras"))
        #expect(await harness.executor.executedSteps.map(\.action) == [Self.click("b1").action])
        #expect(rounds.count == 1, "planned again from the list as it is")
    }

    private static func plan(_ steps: [PlannedStep]) -> AsyncThrowingStream<PlannedStep, Error> {
        AsyncThrowingStream { continuation in
            steps.forEach { continuation.yield($0) }
            continuation.finish()
        }
    }

    // MARK: Not cut for nothing

    @Test func theOnlyButtonOfItsNameStaysWhateverChangesElsewhere() {
        func page(_ words: String) -> AccessibilitySnapshot {
            Self.screen([Self.element("t", .staticText, "AXStaticText", value: words, y: 0, width: 300),
                         Self.element("b", .button, "AXButton", label: "Salvar", y: 300)])
        }
        #expect(Self.carried("b", from: page("Rascunho"), to: page("Salvo às 18:40")) != nil)
    }

    /// Two "+" in a form: each is told by the name on its line. A number on the line changing is the step button's own
    /// doing, so it keeps the click; any other button ("Excluir") is told by its whole line and the number is part of it.
    @Test func aRepeatedButtonKeepsItsLineWhenItsNumberChanges() {
        func form(_ adults: String, _ children: String, button: String = "+") -> AccessibilitySnapshot {
            Self.screen([("Adultos", adults, 100.0), ("Crianças", children, 200.0)].enumerated().flatMap { index, line in
                [Self.element("l\(index)", .staticText, "AXStaticText", value: line.0, y: line.2),
                 Self.element("n\(index)", .staticText, "AXStaticText", value: line.1, x: 200, y: line.2),
                 Self.element("b\(index)", .button, "AXButton", label: button, x: 300, y: line.2)]
            })
        }
        #expect(Self.carried("b1", from: form("1", "0"), to: form("2", "0")) != nil)
        #expect(Self.carried("b0", from: form("1", "0"), to: form("2", "0")) != nil, "the step button changes its own number")
        #expect(Self.carried("b0", from: form("1", "0", button: "Excluir"), to: form("2", "0", button: "Excluir")) == nil,
                "the number is part of what any other button's line says")
    }

    /// A step button that MOVED between one press and the next is not the same button: the line grew and the "+" went
    /// from x=300 to x=340. It must stop and look again, even though only the number on the line changed.
    @Test func aStepButtonThatMovedIsNotKept() {
        func form(_ adults: String, _ children: String, plusX: Double) -> AccessibilitySnapshot {
            Self.screen([("Adultos", adults, 100.0), ("Crianças", children, 200.0)].enumerated().flatMap { index, line in
                [Self.element("l\(index)", .staticText, "AXStaticText", value: line.0, y: line.2),
                 Self.element("n\(index)", .staticText, "AXStaticText", value: line.1, x: 200, y: line.2),
                 Self.element("b\(index)", .button, "AXButton", label: "+", x: plusX, y: line.2)]
            })
        }
        #expect(Self.carried("b0", from: form("1", "0", plusX: 300), to: form("2", "0", plusX: 300)) != nil,
                "same place, only the number changed: the step button keeps the click")
        #expect(Self.carried("b0", from: form("1", "0", plusX: 300), to: form("2", "0", plusX: 340)) == nil,
                "the button moved: stop and look again")
    }

    /// Counting and progress read like a clock: "3 de 10" becoming "4 de 10" is the same dialog, and so is
    /// "faltam 3 arquivos" becoming "faltam 2 arquivos". But a number that IS the question ("Apagar 3 arquivos?"
    /// becoming "Apagar 30 arquivos?") or a price that changed is a real change and must not be forgiven.
    @Test("Counting and progress are forgiven; the number that is the question is not", arguments: [
        ("Enviando 3 de 10", "Enviando 4 de 10", true),
        ("Enviando 3/10", "Enviando 4/10", true),
        ("Sending 3 of 10", "Sending 4 of 10", true),
        ("faltam 3 arquivos", "faltam 2 arquivos", true),
        ("Apagar 3 arquivos?", "Apagar 30 arquivos?", false),
        ("Total R$ 40,00", "Total R$ 90,00", false),
        // A question is never a count or progress, even when it looks like one.
        ("Excluir 3 de 10 itens?", "Excluir 9 de 10 itens?", false),
        ("Cancelar o pedido 1001/2026?", "Cancelar o pedido 1002/2026?", false),
        // A date is not a count: the right side is a year, or another slash is glued to it.
        ("Pedido 1001/2026", "Pedido 1002/2026", false),
        ("Consulta 03/10/2026", "Consulta 04/10/2026", false),
    ])
    func countingIsForgivenButTheQuestionNumberIsNot(was: String, now: String, same: Bool) {
        func ask(_ line: String) -> AccessibilitySnapshot {
            var box = Self.element("d", .group, "AXGroup", y: 100, width: 600, height: 300)
            box.subrole = "AXApplicationDialog"
            return Self.screen([box,
                                Self.element("t", .staticText, "AXStaticText", value: line, y: 120, width: 400, parent: "d", depth: 2),
                                Self.element("b", .button, "AXButton", label: "Cancelar", y: 350, parent: "d", depth: 2)])
        }
        #expect((Self.carried("b", from: ask(was), to: ask(now)) != nil) == same, "'\(was)' -> '\(now)'")
    }

    /// Two rows with the SAME name and a step button: when the first goes away and the second moves up into its place,
    /// the "+" now in that place belongs to the other row. The step-button exception only holds when the line keeps a
    /// word of its own, with no digit, that no other line has; two "Unidades" have none, so the click is cut.
    @Test func aStepButtonOnARepeatedLineNameIsNotKept() {
        func form(_ lines: [(String, String, Double)]) -> AccessibilitySnapshot {
            Self.screen(lines.enumerated().flatMap { index, line in
                [Self.element("l\(index)", .staticText, "AXStaticText", value: line.0, y: line.2),
                 Self.element("n\(index)", .staticText, "AXStaticText", value: line.1, x: 200, y: line.2),
                 Self.element("b\(index)", .button, "AXButton", label: "+", x: 300, y: line.2)]
            })
        }
        // Different names: each line has a word of its own, and the step button keeps the click.
        let adultsBefore = form([("Adultos", "1", 100.0), ("Crianças", "0", 200.0)])
        let adultsAfter = form([("Adultos", "2", 100.0), ("Crianças", "0", 200.0)])
        #expect(Self.carried("b0", from: adultsBefore, to: adultsAfter) != nil)
        // Same name twice: the first goes away and the second moves up; the "+" now there is the other row's.
        let sameBefore = form([("Unidades", "1", 100.0), ("Unidades", "2", 200.0)])
        let sameAfter = form([("Unidades", "2", 100.0)])
        #expect(Self.carried("b0", from: sameBefore, to: sameAfter) == nil,
                "two rows called Unidades cannot tell which one is left")
    }

    @Test func aTextALinkAndACellWithoutANameAreTheirValue() {
        for (role, raw) in [(ElementRole.staticText, "AXStaticText"), (.link, "AXLink"), (.cell, "AXCell")] {
            func people(_ first: String, _ second: String) -> AccessibilitySnapshot {
                Self.screen([Self.element("e1", role, raw, value: first, y: 100, width: 300),
                             Self.element("e2", role, raw, value: second, y: 140, width: 300)])
            }
            #expect(Self.carried("e1", from: people("Ana", "Bruno"), to: people("Bruno", "Ana")) == nil, "\(raw)")
            #expect(Self.carried("e1", from: people("Ana", "Bruno"), to: people("Ana", "Carla")) != nil, "\(raw)")
        }
    }

    /// An unnamed field someone is writing in is still that field.
    @Test func whatIsTypedInAFieldDoesNotChangeTheField() {
        func form(_ value: String?) -> AccessibilitySnapshot {
            Self.screen([Self.element("f", .textField, "AXTextField", value: value, y: 100)])
        }
        #expect(Self.carried("f", from: form(nil), to: form("relatório")) != nil)
    }

    /// Two alike with nothing written near them: kept only while the screen says the same.
    @Test func twoAlikeWithNothingToTellThemApart() {
        func page(_ title: String) -> AccessibilitySnapshot {
            Self.screen([Self.element("t", .staticText, "AXStaticText", value: title, y: 0, width: 300),
                         Self.element("b1", .button, "AXButton", label: "Ver", y: 300),
                         Self.element("b2", .button, "AXButton", label: "Ver", y: 500)])
        }
        #expect(Self.carried("b2", from: page("Hoje"), to: page("Hoje")) != nil)
        #expect(Self.carried("b2", from: page("Hoje"), to: page("Ontem")) == nil)
    }

    /// A click on a point is a click on what is under it.
    @Test func aPointOnARowsButtonFollowsTheSameRule() {
        let before = Self.inbox(["Fatura", "Contrato"], .namedRows)
        let point = ActionStep(id: UUID(), action: .click(target: .point(Point(x: 540, y: 125)), button: .left, count: 1),
                               origin: .planner, provenance: StepProvenance(snapshotGeneration: 1))
        #expect(PlannerRoundPolicy.carriedOver(point, plannedOn: before, now: Self.inbox(["Contrato"], .namedRows), nowGeneration: 2) == nil)
        #expect(PlannerRoundPolicy.carriedOver(point, plannedOn: before, now: Self.inbox(["Fatura"], .namedRows), nowGeneration: 2) != nil)
    }

    // MARK: What tells an item

    private static func rows(_ lines: [[String]], button: String = "Remover") -> AccessibilitySnapshot {
        screen(lines.enumerated().flatMap { index, texts -> [ScreenElement] in
            let y = 100 + Double(index) * 60
            return [element("r\(index)", .row, "AXRow", y: y, width: 600, height: 50)]
                + texts.enumerated().map { element("t\(index)-\($0.offset)", .staticText, "AXStaticText", value: $0.element,
                                                   x: Double($0.offset) * 100, y: y + 10, parent: "r\(index)", depth: 2) }
                + [element("b\(index)", .button, "AXButton", label: button, x: 500, y: y + 10, parent: "r\(index)", depth: 2)]
        })
    }

    @Test(arguments: [
        // Only what a clock counts moved, and that was already seen to move in this request.
        ([["Ana", "há 2 min", "40%"], ["Bruno", "há 5 min"]], [["Ana", "há 3 min", "41%"], ["Bruno", "há 6 min"]], true),
        // Something else of the item changed with the name kept.
        ([["Ana", "há 2 min", "digitando…"], ["Bruno", "há 5 min", "online"]], [["Ana", "há 2 min", "online"], ["Bruno", "há 5 min", "online"]], false),
        ([["Pendente", "Fatura 12 min"], ["Pago"]], [["Pendente", "Outro 12 min"], ["Pago"]], false),
        // The same name twice: nobody can say which one is left.
        ([["Sem título", "10:01"], ["Sem título", "10:02"]], [["Sem título", "10:01"], ["Sem título", "10:03"]], false),
        // A word of the place, not of the item: the row below moved up and is now the selected one.
        ([["Fatura", "Selecionada"], ["Contrato"], ["Convite"]], [["Contrato", "Selecionada"], ["Convite"]], false),
        // Names with a number: the list is as it was, only a time changed.
        ([["Pedido 1001", "1 min"], ["Pedido 1002", "2 min"]], [["Pedido 1001", "2 min"], ["Pedido 1002", "3 min"]], true),
        // Numbered again after one left: the number is of the place.
        ([["Passageiro 1"], ["Passageiro 2"], ["Passageiro 3"]], [["Passageiro 1"], ["Passageiro 2"]], false),
        ([["Pedido 1001"], ["Pedido 1002"]], [["Pedido 1002"], ["Pedido 1003"]], false),
        // A count or progress moves on its own: forgiven like a clock, once the first cut was seen.
        ([["Ana", "3 de 10"], ["Bruno", "online"]], [["Ana", "4 de 10"], ["Bruno", "online"]], true),
        ([["Ana", "faltam 3 arquivos"], ["Bruno", "online"]], [["Ana", "faltam 2 arquivos"], ["Bruno", "online"]], true),
        // But a number that names the item is not a count: it still tells another item.
        ([["Ana", "Pedido 3"], ["Bruno", "online"]], [["Ana", "Pedido 30"], ["Bruno", "online"]], false),
        // A list scrolled by one: every row moved up, and the count alone must not carry a click to the next row.
        ([["Aula 1 de 10"], ["Aula 2 de 10"], ["Aula 3 de 10"]], [["Aula 2 de 10"], ["Aula 3 de 10"], ["Aula 4 de 10"]], false),
    ] as [([[String]], [[String]], Bool)])
    func aRowIsKnownByATextOnlyItHas(before: [[String]], after: [[String]], same: Bool) {
        #expect((Self.carried("b0", from: Self.rows(before), to: Self.rows(after), clocksForgiven: true) != nil) == same)
    }

    @Test("In a list the whole of an item tells it, numbers and all", arguments: [
        ("Alice 12", "Beto 12"), ("Fatura 12 min", "Outro 12 min"), ("Pedido 1001", "Pedido 1002"), ("R$ 40,00", "R$ 90,00"),
        ("relatorio 2.pdf", "relatorio 3.pdf"), ("3 itens", "4 itens"),
    ])
    func anotherItemThatSharesAWord(was: String, now: String) {
        func list(_ text: String) -> AccessibilitySnapshot { Self.rows([["Pendente", text], ["Pendente", "Carla"]]) }
        #expect(Self.carried("b0", from: list(was), to: list(now), clocksForgiven: true) == nil)
        #expect(Self.carried("b1", from: list(was), to: list(now)) != nil, "the other row is as it was")
    }

    /// Cut once, so that a plan is made on the list as it is; from then on a clock is not a change.
    @Test("What a clock alone counts cuts once", arguments: [("há 2 min", "há 3 min"), ("Baixando 40%", "Baixando 41%"), ("00:12", "00:13")])
    func onlyAClockMoved(was: String, now: String) {
        func list(_ text: String) -> AccessibilitySnapshot { Self.rows([["Ana", text], ["Bruno", "online"]]) }
        #expect(Self.carried("b0", from: list(was), to: list(now)) == nil)
        #expect(Self.carried("b0", from: list(was), to: list(now), clocksForgiven: true) != nil)
        var forgiven = false
        func carry() -> ActionStep? {
            PlannerRoundPolicy.forgivingClocksOnce(&forgiven) {
                PlannerRoundPolicy.carriedOver(Self.click("b0"), plannedOn: list(was), now: list(now), nowGeneration: 2, clocksForgiven: $0)
            }
        }
        #expect(carry() == nil)
        #expect(carry() != nil)
    }

    /// A step cut for more than a clock forgives nothing.
    @Test func aCutForAnotherReasonForgivesNoClock() {
        func list(_ name: String) -> AccessibilitySnapshot { Self.rows([[name, "há 2 min"]]) }
        var forgiven = false
        let cut = PlannerRoundPolicy.forgivingClocksOnce(&forgiven) {
            PlannerRoundPolicy.carriedOver(Self.click("b0"), plannedOn: list("Ana"), now: list("Bruno"), nowGeneration: 2, clocksForgiven: $0)
        }
        #expect(cut == nil && !forgiven)
    }

    /// A sheet, a web page's dialog and a popover: "Cancelar" and the same warning come with any question.
    @Test("A question is told by all it says outside its controls", arguments: [("AXSheet", String?.none), ("AXGroup", "AXApplicationDialog"), ("AXPopover", nil)])
    func aQuestionIsToldByAllItSays(raw: String, subrole: String?) {
        func ask(_ question: String, _ progress: String = "Enviando 40%") -> AccessibilitySnapshot {
            var box = Self.element("d", .group, raw, y: 100, width: 600, height: 300)
            box.subrole = subrole
            return Self.screen([box]
                + ["Esta ação não pode ser desfeita.", question, progress].enumerated().map {
                    Self.element("t\($0.offset)", .staticText, "AXStaticText", value: $0.element, y: 120 + Double($0.offset) * 40, width: 400,
                                 parent: "d", depth: 2)
                }
                + [Self.element("b", .button, "AXButton", label: "Cancelar", y: 350, parent: "d", depth: 2)])
        }
        #expect(Self.carried("b", from: ask("Apagar o arquivo?"), to: ask("Publicar agora?")) == nil)
        #expect(Self.carried("b", from: ask("Apagar 3 arquivos?"), to: ask("Apagar 12 arquivos?")) == nil)
        #expect(Self.carried("b", from: ask("Apagar o arquivo?"), to: ask("Apagar o arquivo?", "Enviando 41%")) != nil)
    }

    /// One item at a time in a group, with a button of its own: the texts of the group tell, by the same rule.
    @Test func aLoneButtonInAGroupFollowsTheTextsOfTheGroup() {
        func card(_ name: String, _ time: String) -> AccessibilitySnapshot {
            Self.screen([Self.element("h", .staticText, "AXStaticText", value: "Pedidos", y: 0),
                         Self.element("g", .group, "AXGroup", y: 100, width: 600, height: 200),
                         Self.element("n", .staticText, "AXStaticText", value: name, y: 110, parent: "g", depth: 2),
                         Self.element("t", .staticText, "AXStaticText", value: time, y: 150, parent: "g", depth: 2),
                         Self.element("b", .button, "AXButton", label: "Entregar", y: 200, parent: "g", depth: 2)])
        }
        #expect(Self.carried("b", from: card("Ana", "há 1 min"), to: card("Ana", "há 2 min")) != nil)
        #expect(Self.carried("b", from: card("Ana", "há 1 min"), to: card("Bruno", "há 1 min")) == nil)
    }

    /// Rows that hold only a control with a name of its own, as in the settings: the name is enough.
    @Test func aControlWithItsOwnNameInAnEmptyRowStays() {
        func settings(_ status: String) -> AccessibilitySnapshot {
            Self.screen(["Wi-Fi", "Bluetooth"].enumerated().flatMap { index, name in
                [Self.element("r\(index)", .row, "AXRow", y: 100 + Double(index) * 60, width: 600, height: 50),
                 Self.element("c\(index)", .checkbox, "AXCheckBox", label: name, y: 110 + Double(index) * 60, parent: "r\(index)", depth: 2)]
            } + [Self.element("s", .staticText, "AXStaticText", value: status, y: 0)])
        }
        #expect(Self.carried("c1", from: settings("Ligado"), to: settings("Desligado")) != nil)
    }

    // MARK: The address of the page

    /// "Order 1001" that became "Order 1002", with one button and no group: only the address knows.
    @Test(arguments: [(UInt64(1), UInt64(2), false), (1, 1, true), (nil, 2, true), (nil, nil, true)] as [(UInt64?, UInt64?, Bool)])
    func aLoneButtonIsNotTheSameOnAnotherPage(before: UInt64?, after: UInt64?, same: Bool) {
        func order(_ number: String, _ page: UInt64?) -> AccessibilitySnapshot {
            var snapshot = Self.screen([Self.element("n", .staticText, "AXStaticText", value: "Pedido \(number)", y: 60),
                                        Self.element("b", .button, "AXButton", label: "Marcar como entregue", y: 300)])
            snapshot.pageFingerprint = page
            return snapshot
        }
        #expect((Self.carried("b", from: order("1001", before), to: order("1002", after)) != nil) == same)
    }

    /// A row that keeps its own name is the same one, whatever a filter did to the address.
    @Test func aRowIsKnownByItsNameWhenTheAddressChanges() {
        var before = Self.rows([["Ana"], ["Bruno"]]), after = Self.rows([["Ana"], ["Bruno"]])
        before.pageFingerprint = 1
        after.pageFingerprint = 2
        #expect(Self.carried("b0", from: before, to: after) != nil)
    }

    // MARK: Rows without a name, and what this answer wrote

    private static func boxes(_ counts: [String], _ values: [String?] = [nil, nil]) -> AccessibilitySnapshot {
        screen(counts.enumerated().flatMap { index, count -> [ScreenElement] in
            let y = 100 + Double(index) * 100
            return [element("g\(index)", .group, "AXGroup", y: y, width: 600, height: 90),
                    element("f\(index)", .textField, "AXTextField", label: "Comentário", value: values[index], y: y, width: 400, parent: "g\(index)", depth: 2),
                    element("n\(index)", .staticText, "AXStaticText", value: count, y: y + 50, parent: "g\(index)", depth: 2),
                    element("b\(index)", .button, "AXButton", label: "Enviar", x: 300, y: y + 50, parent: "g\(index)", depth: 2)]
        })
    }

    @Test func theItemThisAnswerJustTypedIntoIsKnownByThat() {
        let before = Self.boxes(["0/280", "0/280"]), after = Self.boxes(["3/280", "0/280"], ["Olá", nil])
        func kept(_ id: String, _ field: String?) -> Bool {
            PlannerRoundPolicy.carriedOver(
                Self.click(id), plannedOn: before, now: after, nowGeneration: 2,
                written: before.elements.filter { $0.id.rawValue == field }) != nil
        }
        #expect(kept("b0", "f0"))
        #expect(!kept("b1", "f0"), "nothing tells the other one")
        #expect(!kept("b0", nil))
    }

    /// Only the text of the last typing counts: a click in between may have taken an item out of the list.
    @Test(arguments: [true, false])
    func aClickAfterTheTypingMakesTheItemDoubtfulAgain(clickBetween: Bool) async {
        let field = ElementID(rawValue: "f0")
        let typing = ActionStep(id: UUID(), action: .typeText(text: "Olá", into: .element(field)), origin: .planner,
                                provenance: StepProvenance(referencedElementIDs: [field], snapshotGeneration: 1))
        let steps = [typing] + (clickBetween ? [Self.click("b0")] : []) + [Self.click("b0")]
        let rounds = RoundCounter()
        let router = FakeTurnRouter(routeHandler: { _, _ in
            .planner(stream: Self.plan(steps.map(PlannedStep.action) + [.control(.done)]))
        }, continueHandler: { _, _ in
            rounds.add()
            return Self.plan([.control(.done)])
        })
        let harness = LoopTestHarness(
            observer: FakeObserver(snapshot: Self.boxes(["0/280", "0/280"]), reobserveHandler: { _, index in
                ObservationUpdate(snapshot: Self.boxes(["\(index + 3)/280", "0/280"], ["Olá", nil]), elementsInvalidated: true,
                                  generation: UInt64(index + 2))
            }), router: router)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("comenta olá"))
        #expect(await harness.executor.executedSteps.count == 2)
        #expect(rounds.count == (clickBetween ? 1 : 0))
    }

    // MARK: What the next round is told

    /// Through the real router and prompt: the text already written is in the history, and the model is told not to
    /// write it again.
    @Test(arguments: [false, true])
    func anAnswerCutAfterWritingTellsTheNextRoundThatTheTextIsThere(writesNothing: Bool) async {
        let text = "Amanhã às dez, na sala de reunião do segundo andar."
        let first = writesNothing ? "wait 100\nclick @b0\ndone\n" : "type \"\(text)\" @f0\nclick @b0\ndone\n"
        let generator = AnswersInTurn([first, "done\n"])
        let gone = Self.boxes(["9/280", "0/280"]).elements.map { element -> ScreenElement in
            var element = element
            if element.id.rawValue == "b0" { element.frame = Rect(x: 300, y: 900, width: 80, height: 30) }
            return element
        }
        let harness = SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
            router: TurnRouterEngine(generator: generator, plannerSpeculationEnabled: false), gate: FakeStepGate(),
            executor: FakeStepExecutor(),
            observer: FakeObserver(snapshot: Self.boxes(["0/280", "0/280"]), reobserveHandler: { _, _ in
                ObservationUpdate(snapshot: Self.screen(gone), elementsInvalidated: true, generation: 2)
            }),
            voice: FakeVoiceIO(), overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus()))
        await harness.runTurn(transcript: LoopTestFixtures.transcript("Versailles, organiza os comentários"))

        #expect(generator.prompts.count == 2)
        let next = generator.prompts.last ?? ""
        let history = next.components(separatedBy: "<history>").last?.components(separatedBy: "</history>").first ?? ""
        #expect(history.contains(writesNothing ? "wait 100" : "type "), "\(history)")
        #expect(next.contains("already on the screen (\(text.count) characters)") == !writesNothing)
        #expect(next.contains("Do not wait again") == writesNothing)
        #expect(generator.prompts.first?.contains("already on the screen") == false)
    }
}

private final class RoundCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var rounds = 0
    var count: Int { lock.withLock { rounds } }
    func add() { lock.withLock { rounds += 1 } }
}

/// Writes one answer per call, and keeps what it was asked.
private final class AnswersInTurn: GeneratorProvider, @unchecked Sendable {
    let id = ProviderID(rawValue: "answers-in-turn")
    let kind = ProviderKind.generator
    let displayName = "Scripted"
    let capabilities: Set<Capability> = [.textInput, .textGeneration, .streamingOutput]
    private let answers: [String]
    private let lock = NSLock()
    private var asked: [String] = []

    init(_ answers: [String]) { self.answers = answers }

    var prompts: [String] { lock.withLock { asked } }

    func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        let text = request.messages.filter { $0.role == .user }.flatMap(\.content)
            .compactMap { if case let .text(text) = $0 { text } else { nil } }.joined(separator: "\n")
        let index = lock.withLock { asked.append(text); return asked.count - 1 }
        return AsyncThrowingStream { continuation in
            continuation.yield(.textDelta(answers[min(index, answers.count - 1)]))
            continuation.yield(.finished(GenerationUsage(model: "scripted", total: .zero)))
            continuation.finish()
        }
    }
}
