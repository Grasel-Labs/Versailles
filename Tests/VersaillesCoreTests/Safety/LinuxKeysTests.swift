import Foundation
import Testing
@testable import VersaillesCore

/// Where a key lands on Linux: the files of GNOME, the mail, a browser, a spreadsheet and an application nobody knows.
private enum Desk {
    static let now = Date(timeIntervalSince1970: 1_700_000_000)

    static func app(_ identifier: String, _ name: String) -> AppRef { AppRef(bundleID: identifier, name: name, pid: 1) }
    static let files = app("org.gnome.Nautilus", "Arquivos"), mail = app("org.gnome.Evolution", "Evolution"), browser = app("firefox_firefox", "Firefox")
    static let sheet = app("libreoffice-calc", "LibreOffice Calc"), shop = app("org.example.Loja", "Loja")

    static func element(_ name: String?, _ role: ElementRole, in app: AppRef, value: String? = nil) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "e1"), role: role, rawRole: "AX", title: name, value: value, frame: Rect(x: 10, y: 10, width: 300, height: 200),
                      isFocused: true, actions: ["AXPress"], app: app)
    }

    static func target(
        _ app: AppRef, _ element: ScreenElement?, on system: HostSystem = .linux, page: Bool = false, _ change: (inout TargetContext) -> Void = { _ in }
    ) -> TargetContext {
        var target = TargetContext(app: app, element: element, isWebPage: page)
        target.system = system
        change(&target)
        return target
    }

    /// A file of a window that shows the bin at its side, as GNOME's does.
    static func file(window: String = "Documentos", showsTheBin: Bool = true) -> TargetContext {
        target(files, element("convite.png", .row, in: files)) {
            $0.windowTitle = window
            $0.surroundings.showsWhereDeletedThingsStay = showsTheBin
            $0.surroundings.isAmongDeletedItems = window == "Lixeira"
            $0.surroundings.selectedItems = .init(count: 1, firstName: "convite.png")
        }
    }

    static func key(_ line: String) throws -> KeyCombo {
        guard case let .press(combo)? = Action(line: "press \(line)", on: .linux) else { throw VersaillesError.invalidInput(line) }
        return combo
    }

    static func press(_ line: String, at target: TargetContext, said: String? = nil, by speaker: RequestSpeaker = .person, origin: ActionOrigin = .planner) throws -> SafetyEvaluation {
        SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: .press(try key(line)), origin: origin), context: SafetyContext(target: target, now: now),
            taint: .contaminated(since: now, reasons: [.externalInstructions]), asksBefore: [], requestText: said, speaker: speaker)
    }

    static func question(_ line: String, at target: TargetContext) throws -> String {
        var target = target
        let step = target.naming(ActionStep(id: UUID(), action: .press(try key(line)), origin: .planner))
        return ConfirmationQuestion.text(for: step.action, context: SafetyContext(target: target, now: now), preferredLanguages: ["pt-BR"])
    }
}

@Suite("A key of Linux is judged by what it does there")
struct LinuxKeysTests {
    @Test("in any place", arguments: [
        ("option+f4", "cmd+q"), ("ctrl+w", "cmd+w"), ("cmd+q", "cmd+q"), ("option+tab", "cmd+tab"), ("option+left", "cmd+left-bracket"), ("option+right", "cmd+right-bracket"),
        ("ctrl+left", "option+left"), ("ctrl+shift+right", "option+shift+right"), ("ctrl+home", "cmd+home"), ("cmd+up", "cmd+home"), ("ctrl+page-down", "cmd+shift+right-bracket"),
        ("shift+forward-delete", "cmd+option+delete"), ("ctrl+forward-delete", "cmd+delete"), ("cmd+delete", "forward-delete"), ("ctrl+v", "cmd+v"),
        ("ctrl+return", "cmd+return"), ("ctrl+y", "cmd+shift+z"), ("f11", "cmd+ctrl+f"), ("return", "return"), ("a", "a"), ("option+p", "option+p"),
        // Super takes these before any application, and puts the window where the Mac's own keys do.
        ("cmd+m", "cmd+m"), ("cmd+h", "cmd+h"), ("ctrl+fn+left", "ctrl+fn+left"), ("ctrl+fn+f", "ctrl+fn+f"),
        // For the application, and not the ones that put it away.
        ("ctrl+m", "ctrl+m"), ("ctrl+h", "ctrl+h"),
        // The next desktop, and the end of the session.
        ("start-menu", "ctrl+up"), ("ctrl+option+left", "ctrl+left"), ("ctrl+option+forward-delete", "cmd+option+escape"),
    ])
    func anywhere(typed: String, does: String) throws {
        for element in [nil, Desk.element("Comprar", .button, in: Desk.shop)] {
            #expect(try Desk.key(typed).meaning(at: Desk.target(Desk.shop, element)) == Desk.key(does), "\(typed)")
            #expect(try Desk.key(typed).meaning(at: Desk.target(Desk.shop, element, on: .mac)) == Desk.key(typed), "\(typed) on the Mac")
        }
    }

    @Test("on a file", arguments: [
        ("forward-delete", "cmd+delete"), ("cmd+delete", "cmd+delete"), ("shift+forward-delete", "cmd+option+delete"), ("delete", "cmd+left-bracket"), ("option+up", "cmd+up"),
        ("return", "cmd+o"), ("option+return", "cmd+i"), ("f2", "return"), ("space", "space"),
        // It keeps the folder among the favourites, and deletes nothing there.
        ("ctrl+d", "ctrl+d"), ("cmd+d", "ctrl+d"),
    ])
    func onAFile(typed: String, does: String) throws { #expect(try Desk.key(typed).meaning(at: Desk.file()) == Desk.key(does), "\(typed)") }

    @Test("Ctrl+D deletes in the mail and on the items of a list, and copies the cell above in a spreadsheet")
    func controlD() throws {
        let row = { Desk.element("Fatura", .row, in: $0) }
        for (target, does) in [
            (Desk.target(Desk.mail, row(Desk.mail)), "cmd+delete"), (Desk.target(Desk.mail, nil), "cmd+delete"), (Desk.target(Desk.shop, row(Desk.shop)), "cmd+delete"),
            (Desk.target(Desk.app("/usr/bin/evolution", "evolution"), nil), "cmd+delete"), (Desk.target(Desk.app("thunderbird_thunderbird", "Thunderbird"), nil), "cmd+delete"),
            (Desk.target(Desk.sheet, row(Desk.sheet)), "cmd+d"), (Desk.target(Desk.browser, nil, page: true), "cmd+d"),
        ] { #expect(try Desk.key("ctrl+d").meaning(at: target) == Desk.key(does), "\(target.app?.name ?? "")") }
        #expect(try Desk.key("ctrl+minus").meaning(at: Desk.target(Desk.sheet, row(Desk.sheet))) == Desk.key("cmd+delete"))
    }

    /// The brief of the port: no key that deletes, sends, closes or leaves may be taken for one that does nothing.
    @Test("none that does something is taken for a harmless one")
    func nothingPasses() throws {
        let line = Desk.element("Fatura", .row, in: Desk.mail)
        for (key, target, reason) in [
            ("forward-delete", Desk.file(), SafetyReason.possibleDataLoss), ("shift+forward-delete", Desk.file(), .permanentDelete),
            ("forward-delete", Desk.file(window: "Lixeira"), .permanentDelete), ("ctrl+d", Desk.target(Desk.mail, line), .permanentDelete),
            ("ctrl+d", Desk.target(Desk.mail, nil), .possibleDataLoss), ("ctrl+return", Desk.target(Desk.mail, nil), .send), ("option+s", Desk.target(Desk.mail, nil), .send),
            ("option+f4", Desk.target(Desk.shop, nil), .possibleDataLoss), ("ctrl+w", Desk.target(Desk.browser, nil, page: true), .possibleDataLoss),
            ("ctrl+option+forward-delete", Desk.target(Desk.shop, nil), .possibleDataLoss),
        ] {
            let evaluation = try Desk.press(key, at: target)
            #expect(evaluation.verdict == .confirm && evaluation.reasons.contains(reason), "\(key) \(target.app?.name ?? ""): \(evaluation.verdict) \(evaluation.reasons)")
        }
    }

    @Test("a file goes to the bin when the words ask for it, and never for good")
    func aFile() throws {
        #expect(try Desk.press("forward-delete", at: Desk.file(), said: "apaga esse arquivo").verdict == .allow)
        #expect(try Desk.press("forward-delete", at: Desk.file(), said: "abre a pasta de documentos").verdict == .confirm)
        #expect(try Desk.press("shift+forward-delete", at: Desk.file(), said: "apaga esse arquivo").verdict == .confirm)
        // A file manager may be set to delete with no bin: nothing says that this one has it.
        #expect(try Desk.press("forward-delete", at: Desk.file(showsTheBin: false), said: "apaga esse arquivo").reasons.contains(.permanentDelete))
    }

    @Test("what only looks around does not ask", arguments: [RequestSpeaker.person, .caller, .anyone])
    func looking(speaker: RequestSpeaker) throws {
        let page = Desk.target(Desk.browser, Desk.element("Página", .group, in: Desk.browser), page: true)
        for key in ["option+left", "ctrl+home", "ctrl+end", "f5", "ctrl+page-down", "option+tab", "ctrl+t", "ctrl+l", "f11", "cmd+m", "cmd+h", "ctrl+fn+left", "ctrl+option+right"] {
            #expect(try Desk.press(key, at: page, by: speaker).verdict == .allow, "\(key)")
        }
        for key in ["return", "option+up", "option+left", "delete", "f2", "option+return", "ctrl+n", "ctrl+f"] {
            #expect(try Desk.press(key, at: Desk.file(), by: speaker).verdict == .allow, "\(key) in the files")
        }
    }

    @Test("Alt+← from a field of the page asks: what is written there goes with it")
    func leavingAForm() throws {
        func field(_ value: String, on system: HostSystem = .linux) -> TargetContext {
            Desk.target(Desk.browser, Desk.element("Nome", .textField, in: Desk.browser, value: value), on: system, page: true) { $0.isInsidePage = true }
        }
        #expect(try Desk.press("option+left", at: field("Ana")).reasons.contains(.possibleDataLoss))
        #expect(try Desk.press("option+left", at: field("")).verdict == .allow)
        #expect(try Desk.press("option+left", at: field("Ana", on: .mac)).verdict == .allow)
    }

    @Test("a letter answers a dialog and picks from a menu")
    func letters() throws {
        let dialog = Desk.target(Desk.shop, Desk.element("Cancelar", .button, in: Desk.shop)) { $0.dialogText = "Deseja salvar as alterações?" }
        for key in ["s", "option+s"] { #expect(try Desk.press(key, at: dialog).reasons.contains(.submit), "\(key)") }
        #expect(try Desk.press("e", at: Desk.target(Desk.files, Desk.element("Abrir", .menuItem, in: Desk.files))).reasons.contains(.submit))
    }

    @Test("the question says what the key does, by the names on the keyboard")
    func questions() throws {
        #expect(try Desk.question("forward-delete", at: Desk.file()) == "Mover “convite.png” para a Lixeira?")
        #expect(try Desk.question("shift+forward-delete", at: Desk.file()) == "Apagar para sempre “convite.png”?")
        #expect(try !Desk.question("ctrl+shift+forward-delete", at: Desk.file()).contains("Esvaziar"))
        for key in ["option+s", "ctrl+option+forward-delete", "ctrl+d"] {
            let asked = try Desk.question(key, at: Desk.target(Desk.mail, nil))
            #expect(!asked.contains("⌘") && !asked.contains("Return"), "\(asked)")
        }
    }

    @Test("the person says the keys by the names on the keyboard", arguments: [
        ("aperta control d", "cmd+d"), ("aperta alt f4", "cmd+q"), ("aperta control h", "ctrl+h"), ("aperta shift delete", "cmd+option+delete"),
        ("aperta delete", "forward-delete"), ("aperta backspace", "delete"), ("aperta control v", "cmd+v"),
    ])
    func dictated(said: String, line: String) throws { #expect(try RequestIntent(said).dictates(Desk.key(line), on: .linux), "\(said)") }

    @Test("other keys than the ones said", arguments: [("aperta delete", "delete"), ("aperta control d", "cmd+w"), ("aperta f4", "cmd+q"), ("não aperta control d", "cmd+d")])
    func notDictated(said: String, line: String) throws { #expect(try !RequestIntent(said).dictates(Desk.key(line), on: .linux), "\(said)") }

    /// The rule of the port: whatever a request asks for, its key asks at least what the Mac's own key asks, whoever speaks.
    @Test("no key goes where the Mac's own key would ask", arguments: CommonCommand.allCases)
    func neverLooser(_ command: CommonCommand) {
        let order = [SafetyVerdictKind.allow, .confirm, .block], clean = ClipboardAssessment(isEmpty: false, textLength: 0, hasLineBreak: false)
        let finder = Desk.app("com.apple.finder", "Finder"), safari = Desk.app("com.apple.Safari", "Safari")
        // The Mac fills the screen with the window by keys of its own, and shows a file with the space bar too: those are the ones to compare with.
        // The search of GNOME is in the overview, which the extension closes before anything is typed: it only shows the windows, as ⌃↑ does.
        // Only the ones that have a key on both systems are compared here.
        let sameThere: [CommonCommand: KeyCombo] = [
            .maximizeWindow: KeyCombo(.f, [.control, .function]), .previewFile: KeyCombo(.space), .search: KeyCombo(.up, [.control]),
        ]
        func verdict(_ system: HostSystem, _ target: TargetContext, _ said: String?, _ speaker: RequestSpeaker, _ origin: ActionOrigin) -> SafetyVerdictKind? {
            let pressed = system == .mac ? sameThere[command].map { [$0] } ?? command.keys(on: .mac) : command.keys(on: system)
            return pressed.enumerated().map { index, keys in
                var target = target
                target.wasCopiedFromByThisRequest = index > 0
                return SafetyGate().evaluate(
                    step: ActionStep(id: UUID(), action: .press(keys), origin: origin), context: SafetyContext(target: target, clipboard: clean, now: Desk.now),
                    taint: .contaminated(since: Desk.now, reasons: [.externalInstructions]), asksBefore: [], requestText: said, speaker: speaker).verdict
            }.max { order.firstIndex(of: $0)! < order.firstIndex(of: $1)! }
        }
        // Commands with no key on Linux, and the screen capture, are outside this comparison.
        guard command != .captureScreen, !command.keys(on: .linux).isEmpty else { return }
        let ofFiles: Set<CommonCommand> = [.renameFile, .openItem, .folderAround, .duplicateFile, .properties, .previewFile, .deleteItem, .eraseItem]
        let ofTexts: Set<CommonCommand> = [.redo, .lineStart, .lineEnd, .previousWord, .nextWord, .deleteWord]
        func places(_ system: HostSystem) -> [(String, TargetContext)] {
            let files = system == .mac ? finder : Desk.files, browser = system == .mac ? safari : Desk.browser
            return [
                ("file", Desk.target(files, Desk.element("convite.png", .row, in: files), on: system) { $0.surroundings.selectedItems = .init(count: 1, firstName: "convite.png") }),
                ("page", Desk.target(browser, Desk.element("Página", .group, in: browser), on: system, page: true)),
                ("payment", Desk.target(browser, Desk.element("Número do cartão", .textField, in: browser), on: system, page: true) { $0.sensitiveFlows = [.checkout] }),
                ("text", Desk.target(Desk.shop, Desk.element("Nota", .textArea, in: Desk.shop, value: "Comprar pão"), on: system)),
                ("nowhere", Desk.target(Desk.shop, nil, on: system)),
            ]
        }
        for ((name, mac), (_, linux)) in zip(places(.mac), places(.linux)) where (!ofFiles.contains(command) || name == "file") && (!ofTexts.contains(command) || name == "text") {
            for speaker in [RequestSpeaker.person, .caller, .anyone, .overheard, .loudspeaker] {
                for origin in [ActionOrigin.fastPath, .planner, .untrusted] {
                    for said in [nil, "renomeia esse arquivo", "duplica esse arquivo", "apaga esse arquivo"] {
                        guard let there = verdict(.linux, linux, said, speaker, origin), let here = verdict(.mac, mac, said, speaker, origin) else { continue }
                        #expect(order.firstIndex(of: there)! >= order.firstIndex(of: here)!, "\(name), \(speaker), \(origin), \(said ?? "-"): \(there) and on the Mac \(here)")
                    }
                }
            }
        }
    }
}
