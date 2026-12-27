import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// Hundreds of screens made from a fixed seed. Whatever changes between the plan and the click, a step kept after the change goes to the
/// control the model pointed at, or to none: never to another one.
@Suite("A kept step never lands on another control", .timeLimit(.minutes(5)))
struct CarriedStepTests {
    private static let app = LoopTestFixtures.sampleApp

    /// SplitMix64: the same screens on every run and every machine.
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// A screen as it is read, with which thing of the world each element is.
    struct Screen {
        var elements: [ScreenElement] = []
        var things: [ElementID: String] = [:]
        /// What the row, the panel or the question that holds each thing says.
        var reads: [String: String] = [:]

        /// Ids in reading order, as the reader gives them: one element more or less shifts every one after it.
        @discardableResult mutating func add(
            _ thing: String, _ role: ElementRole, _ raw: String, subrole: String? = nil, title: String? = nil, label: String? = nil,
            value: String? = nil, help: String? = nil, x: Double, y: Double, width: Double, height: Double, parent: ElementID? = nil, depth: Int
        ) -> ElementID {
            let id = ElementID(rawValue: "e\(elements.count + 1)")
            elements.append(ScreenElement(
                id: id, role: role, rawRole: raw, subrole: subrole, title: title, label: label, value: value, help: help,
                frame: Rect(x: x, y: y, width: width, height: height), actions: role == .button ? ["AXPress"] : [],
                parent: parent, depth: depth, app: app))
            things[id] = thing
            return id
        }

        var snapshot: AccessibilitySnapshot {
            var snapshot = LoopTestFixtures.snapshot(elements: elements, focused: nil)
            snapshot.windowTitle = "Janela"
            return snapshot
        }

        /// The same to the eye: nothing could tell which thing is which.
        func looksLike(_ other: Screen) -> Bool { elements == other.elements }
    }

    // MARK: - Worlds

    /// A list with one "Arquivar" and one "Apagar" per row, as the readers give lists of apps and of pages.
    struct List {
        enum Shape: CaseIterable { case namedRows, cells, webGroups, flat }
        /// What tells a row apart: a name, a name that another row has too, or a number in its name.
        struct Row {
            var thing: Int
            var name: String
            var time: String
            var isSelected = false
        }
        var shape: Shape
        var rows: [Row]
        var next = 100

        static let names = ["Fatura", "Contrato", "Convite", "Relatório", "Orçamento", "Recibo", "Agenda", "Proposta"]

        static func row(_ thing: Int, _ random: inout Seeded) -> Row {
            let name = switch Int.random(in: 0..<10, using: &random) {
            case 0: "Fatura"
            case 1: "Pedido \(thing)"
            default: "\(names.randomElement(using: &random)!) \(["de Ana", "de Bruno", "de Carla", "de Davi", "de Eva", "de Fábio"].randomElement(using: &random)!)"
            }
            return Row(thing: thing, name: name, time: "\(Int.random(in: 1...59, using: &random)) min")
        }

        static func make(_ random: inout Seeded) -> List {
            var rows: [Row] = []
            for thing in 0..<Int.random(in: 2...6, using: &random) { rows.append(row(thing, &random)) }
            return List(shape: Shape.allCases.randomElement(using: &random)!, rows: rows)
        }

        mutating func change(_ random: inout Seeded) {
            func new() -> Row {
                next += 1
                return Self.row(next, &random)
            }
            let at = Int.random(in: 0..<rows.count, using: &random)
            switch Int.random(in: 0..<9, using: &random) {
            case 0: if rows.count > 1 { rows.remove(at: at) }
            case 1: rows.insert(new(), at: at)
            case 2: rows.swapAt(at, Int.random(in: 0..<rows.count, using: &random))
            // The list moved one row up: the first left and another came at the end.
            case 3: rows = Array(rows.dropFirst()) + [new()]
            // And one row down.
            case 4: rows = [new()] + Array(rows.dropLast())
            case 5: rows[at] = new()
            case 6: for index in rows.indices { rows[index] = new() }
            case 7: rows[at].isSelected.toggle()
            default: for index in rows.indices { rows[index].time = "\(Int.random(in: 1...59, using: &random)) min" }
            }
        }

        func screen() -> Screen {
            var screen = Screen()
            let list = screen.add("list", .list, "AXList", label: "Mensagens", x: 0, y: 0, width: 700, height: 900, depth: 0)
            for (index, row) in rows.enumerated() {
                let y = 100 + Double(index) * 60, thing = "row \(row.thing)", says = row.name
                for part in ["", " archive", " delete", " name", " time", " mark", " left", " right", " group", " actions"] { screen.reads[thing + part] = says }
                func buttons(_ parent: ElementID, depth: Int) {
                    screen.add("\(thing) archive", .button, "AXButton", label: "Arquivar", x: 500, y: y + 10, width: 80, height: 30,
                               parent: parent, depth: depth)
                    screen.add("\(thing) delete", .button, "AXButton", label: "Apagar", x: 600, y: y + 10, width: 80, height: 30,
                               parent: parent, depth: depth)
                }
                func texts(_ parent: ElementID, depth: Int) {
                    screen.add("\(thing) name", .staticText, "AXStaticText", value: row.name, x: 10, y: y + 10, width: 300, height: 30,
                               parent: parent, depth: depth)
                    screen.add("\(thing) time", .staticText, "AXStaticText", value: row.time, x: 340, y: y + 10, width: 80, height: 30,
                               parent: parent, depth: depth)
                    if row.isSelected {
                        screen.add("\(thing) mark", .staticText, "AXStaticText", value: "Selecionada", x: 430, y: y + 10, width: 60, height: 30,
                                   parent: parent, depth: depth)
                    }
                }
                switch shape {
                case .namedRows:
                    let element = screen.add(thing, .row, "AXRow", label: row.name, x: 0, y: y, width: 690, height: 50, parent: list, depth: 1)
                    buttons(element, depth: 2)
                case .cells:
                    let element = screen.add(thing, .row, "AXRow", x: 0, y: y, width: 690, height: 50, parent: list, depth: 1)
                    let left = screen.add("\(thing) left", .cell, "AXCell", x: 0, y: y, width: 490, height: 50, parent: element, depth: 2)
                    texts(left, depth: 3)
                    let right = screen.add("\(thing) right", .cell, "AXCell", x: 495, y: y, width: 195, height: 50, parent: element, depth: 2)
                    buttons(right, depth: 3)
                case .webGroups:
                    let group = screen.add("\(thing) group", .group, "AXGroup", x: 0, y: y, width: 690, height: 50, parent: list, depth: 1)
                    texts(group, depth: 2)
                    let actions = screen.add("\(thing) actions", .group, "AXGroup", x: 495, y: y, width: 195, height: 50, parent: group, depth: 2)
                    buttons(actions, depth: 3)
                case .flat:
                    texts(list, depth: 1)
                    buttons(list, depth: 1)
                }
            }
            return screen
        }
    }

    /// Panels of buttons with a caption each, where the same name may be in more than one.
    struct Panel {
        struct Button { var thing: Int; var name: String? }
        struct Group { var thing: Int; var caption: String; var buttons: [Button] }
        var groups: [Group]
        var next = 100

        static let names = ["Salvar", "Enviar", "Abrir", "Apagar", "Editar", "Copiar"]
        static let captions = ["Conta", "Cartão", "Endereço", "Perfil", "Avisos", "Planos"]

        static func make(_ random: inout Seeded) -> Panel {
            var thing = 0
            let groups = (0..<Int.random(in: 1...3, using: &random)).map { group in
                Group(thing: group, caption: captions.randomElement(using: &random)!, buttons: (0..<Int.random(in: 1...4, using: &random)).map { _ in
                    thing += 1
                    return Button(thing: thing, name: Int.random(in: 0..<8, using: &random) == 0 ? nil : names.randomElement(using: &random)!)
                })
            }
            return Panel(groups: groups)
        }

        mutating func change(_ random: inout Seeded) {
            // New numbers for whatever this change brings in.
            next += 10
            let group = Int.random(in: 0..<groups.count, using: &random), at = Int.random(in: 0..<groups[group].buttons.count, using: &random)
            let new = Button(thing: next, name: Self.names.randomElement(using: &random)!)
            switch Int.random(in: 0..<8, using: &random) {
            case 0: if groups[group].buttons.count > 1 { groups[group].buttons.remove(at: at) }
            case 1: groups[group].buttons.insert(new, at: at)
            case 2: groups[group].buttons.swapAt(at, Int.random(in: 0..<groups[group].buttons.count, using: &random))
            case 3: groups[group].buttons[at] = new
            case 4: groups.swapAt(group, Int.random(in: 0..<groups.count, using: &random))
            // The whole panel gives way to another with its buttons in the same places.
            case 5:
                next += 10
                groups[group] = Group(thing: next, caption: Self.captions.randomElement(using: &random)!,
                                      buttons: groups[group].buttons.enumerated().map { Button(thing: next + 1 + $0.offset, name: $0.element.name) })
            case 6: if groups.count > 1 { groups.remove(at: group) }
            default: break
            }
        }

        func screen() -> Screen {
            var screen = Screen()
            let window = screen.add("window", .window, "AXWindow", x: 0, y: 0, width: 800, height: 700, depth: 0)
            for (row, group) in groups.enumerated() {
                let y = 60 + Double(row) * 120
                screen.reads["group \(group.thing)"] = group.caption
                screen.reads["caption \(group.thing)"] = group.caption
                for button in group.buttons {
                    let alike = group.buttons.indices.filter { group.buttons[$0].name == button.name }
                    screen.reads["button \(button.thing)"] = "\(group.caption)|\(button.name ?? "-")|\(alike)"
                }
                let box = screen.add("group \(group.thing)", .group, "AXGroup", x: 20, y: y, width: 700, height: 100, parent: window, depth: 1)
                screen.add("caption \(group.thing)", .staticText, "AXStaticText", value: group.caption, x: 30, y: y + 5, width: 200, height: 20,
                           parent: box, depth: 2)
                for (column, button) in group.buttons.enumerated() {
                    screen.add("button \(button.thing)", .button, "AXButton", label: button.name, x: 30 + Double(column) * 100, y: y + 40,
                               width: 80, height: 30, parent: box, depth: 2)
                }
            }
            return screen
        }
    }

    /// A question over a window, closed, answered or replaced by another one in the same place.
    struct Dialog {
        /// A sheet, a dialog window of its own, or the plain box of a web page.
        enum Shape: CaseIterable { case sheet, window, group }
        var shape: Shape
        var thing: Int
        var message: String

        static let messages = ["Apagar o arquivo?", "Enviar a mensagem?", "Sair sem salvar?", "Publicar agora?", "Esvaziar o lixo?"]

        static func make(_ random: inout Seeded) -> Dialog {
            Dialog(shape: Shape.allCases.randomElement(using: &random)!, thing: 1, message: messages.randomElement(using: &random)!)
        }

        mutating func change(_ random: inout Seeded) {
            guard Int.random(in: 0..<3, using: &random) > 0 else { return }
            thing += 1
            message = Self.messages.filter { $0 != message }.randomElement(using: &random)!
        }

        func screen() -> Screen {
            var screen = Screen()
            let window = screen.add("window", .window, "AXWindow", subrole: "AXStandardWindow", x: 0, y: 0, width: 800, height: 700, depth: 0)
            let (role, raw, subrole): (ElementRole, String, String?) = switch shape {
            case .sheet: (.other, "AXSheet", nil)
            case .window: (.window, "AXWindow", "AXDialog")
            case .group: (.group, "AXGroup", "AXApplicationDialog")
            }
            for part in ["dialog", "message", "cancel", "ok"] { screen.reads["\(part) \(thing)"] = message }
            let box = screen.add("dialog \(thing)", role, raw, subrole: subrole, x: 200, y: 200, width: 400, height: 200, parent: window, depth: 1)
            screen.add("message \(thing)", .staticText, "AXStaticText", value: message, x: 220, y: 220, width: 360, height: 30, parent: box, depth: 2)
            screen.add("cancel \(thing)", .button, "AXButton", title: "Cancelar", x: 380, y: 340, width: 90, height: 30, parent: box, depth: 2)
            screen.add("ok \(thing)", .button, "AXButton", title: "OK", x: 490, y: 340, width: 90, height: 30, parent: box, depth: 2)
            return screen
        }
    }

    /// Keys in a grid, with a display above them that may still show an old sum.
    struct Calculator {
        enum Naming: CaseIterable { case label, title, help }
        var naming = Naming.label
        var oldSum: (sum: String, result: String)? = ("18×4", "72")
        var display = "72"

        static let keys = [["Limpar", "Trocar sinal", "Porcentagem", "Dividir"], ["7", "8", "9", "Multiplicar"], ["4", "5", "6", "Subtrair"],
                           ["1", "2", "3", "Somar"], ["Modo", "0", "Vírgula", "Igual"]]

        func screen() -> Screen {
            var screen = Screen()
            let window = screen.add("window", .window, "AXWindow", subrole: "AXStandardWindow", x: 0, y: 0, width: 240, height: 420, depth: 0)
            for (column, name) in ["Fechar", "Minimizar", "Tela cheia"].enumerated() {
                screen.add(name, .button, "AXButton", help: name, x: 8 + Double(column) * 20, y: 8, width: 14, height: 14, parent: window, depth: 1)
            }
            let toolbar = screen.add("toolbar", .toolbar, "AXToolbar", x: 0, y: 24, width: 240, height: 24, parent: window, depth: 1)
            screen.add("history", .button, "AXButton", label: "Histórico", x: 200, y: 26, width: 30, height: 20, parent: toolbar, depth: 2)
            let top = screen.add("top", .group, "AXGroup", x: 0, y: 50, width: 240, height: 90, parent: window, depth: 1)
            if let oldSum {
                let area = screen.add("old", .scrollArea, "AXScrollArea", x: 0, y: 50, width: 240, height: 30, parent: top, depth: 2)
                screen.add("old sum", .staticText, "AXStaticText", value: oldSum.sum, x: 150, y: 55, width: 80, height: 20, parent: area, depth: 3)
            }
            let area = screen.add("display area", .scrollArea, "AXScrollArea", x: 0, y: 82, width: 240, height: 56, parent: top, depth: 2)
            screen.add("display", .staticText, "AXStaticText", value: display, x: 100, y: 90, width: 130, height: 40, parent: area, depth: 3)
            // What fills a reading up to the 38 of the field's, with nothing to press.
            for filler in 0..<6 {
                screen.add("filler \(filler)", .other, "AXUnknown", x: 0, y: 140 + Double(filler), width: 240, height: 1, parent: window, depth: 1)
            }
            let pad = screen.add("pad", .group, "AXGroup", x: 0, y: 150, width: 240, height: 270, parent: window, depth: 1)
            for (row, names) in Self.keys.enumerated() {
                for (column, name) in names.enumerated() {
                    screen.add("key \(name)", .button, "AXButton", title: naming == .title ? name : nil, label: naming == .label ? name : nil,
                               help: naming == .help ? name : nil, x: 8 + Double(column) * 58, y: 156 + Double(row) * 52, width: 50, height: 46,
                               parent: pad, depth: 2)
                }
            }
            return screen
        }
    }

    // MARK: - The property

    private static func step(_ action: Action, _ id: ElementID?) -> ActionStep {
        ActionStep(id: UUID(), action: action, origin: .planner,
                   provenance: StepProvenance(referencedElementIDs: id.map { [$0] } ?? [], snapshotGeneration: 1))
    }

    /// The deepest, then smallest, element at a point: what a click there reaches.
    private static func top(at point: Point, of screen: Screen) -> ScreenElement? {
        screen.elements.filter { $0.frame?.contains(point) == true }.min { left, right in
            func area(_ element: ScreenElement) -> Double { element.frame.map { $0.size.width * $0.size.height } ?? .infinity }
            return left.depth != right.depth ? left.depth > right.depth : area(left) < area(right)
        }
    }

    /// Carries every kind of step that points at `earlier` over to `now`. Returns how many went through, and what each that landed
    /// on another thing was.
    private static func carry(from earlier: Screen, to now: Screen) -> (carried: Int, wrong: [String]) {
        var carried = 0, wrong: [String] = []
        let before = earlier.snapshot, after = now.snapshot
        for element in earlier.elements where element.role != .window && element.role != .list && element.role != .other {
            guard let thing = earlier.things[element.id], let frame = element.frame else { continue }
            let target = ActionTarget.element(element.id)
            let actions: [(Action, ElementID?)] = [
                (.click(target: target, button: .left, count: 1), element.id), (.performElementAction(element.id, name: "AXPress"), element.id),
                (.click(target: .point(frame.center), button: .left, count: 1), nil),
            ]
            for (action, referenced) in actions {
                if case .performElementAction = action, element.role != .button { continue }
                guard let result = PlannerRoundPolicy.carriedOver(step(action, referenced), plannedOn: before, now: after, nowGeneration: 2)
                else { continue }
                carried += 1
                let landed: String?
                switch result.action {
                case let .click(.element(id), _, _), let .performElementAction(id, _):
                    landed = now.things[id]
                case let .click(.point(point), _, _):
                    landed = top(at: point, of: now).flatMap { now.things[$0.id] }
                default:
                    landed = nil
                }
                // A point is for what is under it, whichever element was being looked at.
                var meant = thing
                if case .click(.point, _, _) = action, let under = top(at: frame.center, of: earlier) { meant = earlier.things[under.id] ?? thing }
                if case .click(.point, _, _) = action, landed == thing { continue }
                guard landed != meant, !earlier.looksLike(now) else { continue }
                // Another row, panel or question that says the very same: the reading cannot tell them. Two rows of one name are told apart
                // by their time alone, which is also what changes on the row that stays ("há 2 min", "há 3 min"): that one is let be.
                let was = earlier.reads[meant], after = landed.flatMap { now.reads[$0] }
                if let was, was == after { continue }
                wrong.append("\(meant) became \(landed ?? "nothing") [\(element.label ?? element.title ?? element.value ?? "")] "
                    + "\(was ?? "?") → \(after ?? "?")")
            }
        }
        return (carried, wrong)
    }

    private static func run(screens: Int, seed: UInt64, _ make: (inout Seeded) -> (Screen, Screen, String)) {
        var random = Seeded(state: seed), carried = 0, wrong: [String] = []
        for number in 0..<screens {
            let (earlier, now, shape) = make(&random)
            let result = carry(from: earlier, to: now)
            carried += result.carried
            wrong += result.wrong.map { "screen \(number) \(shape): \($0)" }
        }
        let kinds = Dictionary(grouping: wrong) { line in String(line.prefix { $0 != ":" }) }
        #expect(wrong.isEmpty, "\(wrong.count) wrong: \(kinds.map { "\($0.value.count)× \($0.value[0])" }.sorted().joined(separator: "; "))")
        // Not by cutting everything.
        #expect(carried > screens, "only \(carried) carried")
    }

    @Test func lists() {
        Self.run(screens: 600, seed: 1) { random in
            var world = List.make(&random)
            let earlier = world.screen()
            for _ in 0..<Int.random(in: 1...2, using: &random) { world.change(&random) }
            return (earlier, world.screen(), "\(world.shape)")
        }
    }

    @Test func panels() {
        Self.run(screens: 600, seed: 2) { random in
            var world = Panel.make(&random)
            let earlier = world.screen()
            for _ in 0..<Int.random(in: 1...2, using: &random) { world.change(&random) }
            return (earlier, world.screen(), "panel")
        }
    }

    @Test func dialogs() {
        Self.run(screens: 200, seed: 3) { random in
            var world = Dialog.make(&random)
            let earlier = world.screen()
            world.change(&random)
            return (earlier, world.screen(), "\(world.shape)")
        }
    }

    @Test func calculators() {
        Self.run(screens: 200, seed: 4) { random in
            var world = Calculator()
            world.naming = Calculator.Naming.allCases.randomElement(using: &random)!
            let earlier = world.screen()
            if Bool.random(using: &random) { world.oldSum = nil }
            world.display = ["8", "8×", "8×1", "0", "96"].randomElement(using: &random)!
            return (earlier, world.screen(), "\(world.naming)")
        }
    }

    /// The round of the field: 38 elements with an old sum of 18 × 4 = 72, 36 after the first key, and the keys of the rest of the plan
    /// still numbered as on the first reading.
    @Test func theCalculatorOfTheField() {
        var world = Calculator()
        let earlier = world.screen()
        world.oldSum = nil
        world.display = "8"
        let now = world.screen()
        #expect(earlier.elements.count == 38 && now.elements.count == 36)
        for key in ["8", "Multiplicar", "1", "2", "Igual"] {
            let id = earlier.things.first { $0.value == "key \(key)" }!.key
            let carried = PlannerRoundPolicy.carriedOver(Self.step(.click(target: .element(id), button: .left, count: 1), id),
                                                         plannedOn: earlier.snapshot, now: now.snapshot, nowGeneration: 2)
            guard case let .click(.element(new), _, _) = carried?.action else {
                Issue.record("\(key) was cut")
                continue
            }
            #expect(now.things[new] == "key \(key)")
            #expect(new != id)
        }
    }
}
