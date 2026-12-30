import AppKit
import SwiftUI
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesMac
@testable import VersaillesRuntime

/// After a spoken yes that does not count, the question says how to answer it.
@Suite("The question on the pill says how to answer it")
@MainActor
struct ConfirmationHintTests {
    private func render(_ hint: String?, invitation: String? = nil, words: String? = nil,
                        question: String = "Enviar para Ana?", width: CGFloat = 528) throws -> NSBitmapImageRep {
        let signals = PillSignals()
        signals.confirmationHint = hint
        signals.invitation = invitation
        signals.answerWords = words
        let view = DobraButtons(controls: .confirmation(question), signals: signals, initiallyVisible: true) { _ in }
            .environment(\.pillThemeOverride, .dark)
            .environment(\.pillReduceTransparencyOverride, true)
            .frame(width: width, height: 36)
            .background(Color.black)
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(x: 0, y: 0, width: width, height: 36)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    /// Lit points of the words, left of the buttons, in the upper and in the lower part.
    private func ink(_ rep: NSBitmapImageRep) -> (upper: Int, lower: Int) {
        let scale = rep.pixelsHigh / 36
        var upper = 0, lower = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<(300 * scale) where (rep.colorAt(x: x, y: y)?.brightnessComponent ?? 0) > 0.4 {
                if y < 20 * scale { upper += 1 } else { lower += 1 }
            }
        }
        return (upper, lower)
    }

    @Test(.graphical) func theLineGoesUnderTheQuestion() throws {
        let plain = try render(nil), hinted = try render("Clique no botão ou segure Fn+Control e diga “pode mandar”")
        if let folder = ProcessInfo.processInfo.environment["PILL_IMAGES"] {
            let longest = try render("Clique no botão ou segure Option+Espaço e diga “pode mandar”")
            for (name, rep) in [("sem", plain), ("com", hinted), ("longa", longest)] {
                try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("dica-\(name).png"))
            }
        }
        #expect(ink(hinted).upper > 0 && ink(hinted).lower > 0, "the question and the line are both there")
        #expect(ink(hinted).upper + ink(hinted).lower > ink(plain).upper + ink(plain).lower)
    }

    nonisolated private static let invitations = [["pt-BR"], ["en-US"]].flatMap {
        [SpokenMessages.answerByVoice(saying: "sim", preferredLanguages: $0),
         SpokenMessages.answerByVoice(saying: "pode apagar", preferredLanguages: $0),
         SpokenMessages.answerWithTheShortcut("Option+Espaço", saying: "pode apagar", preferredLanguages: $0)]
    }

    @Test("a question of one line says from the start that it can be answered by voice", .graphical, arguments: invitations)
    func theInvitation(_ invitation: String) throws {
        for question in ["Enviar para Ana?", "Clicar no botão “Enviar”?"] {
            let plain = try render(nil, question: question), inviting = try render(nil, invitation: invitation, question: question)
            if let folder = ProcessInfo.processInfo.environment["PILL_IMAGES"] {
                try inviting.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: folder).appendingPathComponent("convite-\(question.count)-\(invitation.count).png"))
            }
            #expect(ink(inviting).upper > 0 && ink(inviting).lower > ink(plain).lower, "\(question)")
        }
    }

    @Test("a question that needs more than one line says how to answer it too, under what is in sight of it", .graphical, arguments: [
        "Clicar no botão “Enviar para todos os contatos da lista” em Mail, na janela “Rascunhos”?", "Enviar?\nPara Ana",
    ])
    func theInvitationUnderALongQuestion(question: String) throws {
        let plain = try render(nil, question: question)
        for invitation in Self.invitations {
            let inviting = try render(nil, invitation: invitation, question: question)
            #expect(ink(inviting).upper > 0 && inviting.tiffRepresentation != plain.tiffRepresentation, "\(invitation)")
            #expect(try inviting.tiffRepresentation != render(nil, invitation: "x", question: question).tiffRepresentation, "it is the line that is drawn")
        }
    }

    /// The longest line there was, which the picture of `theLineGoesUnderTheQuestion` shows whole.
    @Test("why an answer did not count fits in the line, with the longest words", .graphical, arguments: ["pt-BR", "en-US"])
    func theReasonFits(language: String) {
        func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width }
        let longest = width("Clique no botão ou segure Option+Espaço e diga “pode mandar”")
        for reason in AnswerSetAside.allCases {
            let line = reason.line(saying: language == "pt-BR" ? "pode apagar" : "yes, delete",
                                   shortcut: language == "pt-BR" ? "Option+Espaço" : "Option+Space", preferredLanguages: [language])
            #expect(width(line) <= longest, "\(line)")
        }
    }

    /// What is under the two lines is only seen by scrolling: there, another name is drawn the same.
    @Test("who gets a message and how many items go are in sight, however long the text is", .graphical, arguments: ["pt-BR", "en-US"])
    func whatMattersIsInSight(language: String) throws {
        /// The widest pill, without its mark.
        func isInSight(_ one: String, _ other: String) throws -> Bool {
            try render(nil, question: one, width: 572).tiffRepresentation != render(nil, question: other, width: 572).tiffRepresentation
        }
        func asked(_ action: Action, _ reasons: [SafetyReason], _ change: (inout StepSurroundings) -> Void) -> String {
            var target = TargetContext(app: AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 1))
            change(&target.surroundings)
            let context = SafetyContext(target: target, now: .distantPast)
            return ConfirmationQuestion.shown(for: action, context: context, reasons: reasons, preferredLanguages: [language])
                ?? ConfirmationQuestion.text(for: action, context: context, reasons: reasons, preferredLanguages: [language])
        }
        let long = "Oi, tudo bem? Amanhã a reunião vai ser às dez, na sala do fundo, e cada um leva a sua planilha impressa."
        for text in [long, "OI! VOU ATRASAR DEZ MINUTOS.", String(repeating: "k", count: 30), String(repeating: "k", count: 90), String(repeating: "😂", count: 30)] {
            let questions = try ["Pedro", "Paulo"].map { person in
                asked(.press(try KeyCombo(key: "return")), [.send]) { $0.outgoing = .init(text: text, recipient: person) }
            }
            #expect(try isInSight(questions[0], questions[1]), "\(questions[0])")
        }
        for name in ["relatorio_de_vendas_consolidado_dezembro_2026.xlsx", "Contrato de prestação de serviços assinado pelas partes.pdf"] {
            let questions = try [5, 8].map { count in
                asked(.press(try KeyCombo(key: "delete", modifiers: [.command])), []) { $0.selectedItems = .init(count: count, firstName: name) }
            }
            #expect(try isInSight(questions[0], questions[1]), "\(questions[0])")
        }
        #expect(try !isInSight("Enviar “\(long)” para Pedro em Conversa?", "Enviar “\(long)” para Paulo em Conversa?"), "the text first hides it")
    }

    @Test("what the person says, and how to answer after a yes that did not count, take its place", .graphical)
    func theInvitationGivesWay() throws {
        let invitation = Self.invitations[0]
        #expect(try render("Clique no botão", invitation: invitation).tiffRepresentation == render("Clique no botão").tiffRepresentation)
        #expect(try render(nil, invitation: invitation, words: "pode man").tiffRepresentation == render(nil, words: "pode man").tiffRepresentation)
    }

    @Test("the question is drawn with the text of the screen in it, redacted like any other", .graphical, DesktopSession.screen, .timeLimit(.minutes(5)))
    func theTextOfTheScreenIsDrawn() async {
        let plain = "Enviar o texto escrito em Conversa?"
        for (shown, drawn) in [
            ("Enviar “Vou sim” para Pedro em Conversa?", "Enviar “Vou sim” para Pedro em Conversa?"),
            ("Enviar “é o token=example ” para Pedro em Conversa?", "Enviar “é o token=<redacted> ” para Pedro em Conversa?"), (nil, plain),
        ] as [(String?, String)] {
            let overlay = NotchOverlay(reduceMotion: { true })
            var question = ConfirmationRequest(id: UUID(), summary: plain, risk: .medium,
                                               step: ActionStep(id: UUID(), action: .wait(milliseconds: 1), origin: .planner), expiresAt: .distantFuture)
            question.shown = shown
            let asking = Task { await overlay.requestConfirmation(question) }
            await waitWhile(every: .milliseconds(10)) { !overlay.isAsking }
            #expect(overlay.presentedSummary == drawn)
            asking.cancel()
            _ = await asking.value
        }
    }

    /// Every line that goes under a question, with the shortcut the Mac starts with.
    nonisolated private static let everyLine = [("pt-BR", "sim", "Option+Espaço"), ("en-US", "yes", "Option+Space")]
        .flatMap { language, words, shortcut in
            AnswerSetAside.allCases.map { $0.line(saying: words, shortcut: shortcut, preferredLanguages: [language]) } + [
                SpokenMessages.howToConfirm(shortcut: nil, saying: words, preferredLanguages: [language]),
                SpokenMessages.answerByVoice(saying: words, preferredLanguages: [language]),
                SpokenMessages.answerWithTheShortcut(shortcut, saying: words, preferredLanguages: [language]),
            ]
        }

    /// How far the line under the question goes, and how tall its letters are.
    private func lineInk(_ rep: NSBitmapImageRep, width: CGFloat) -> (right: CGFloat, height: CGFloat) {
        let scale = CGFloat(rep.pixelsWide) / width
        var right = 0, top = rep.pixelsHigh, bottom = 0
        for y in Int(21 * scale)..<rep.pixelsHigh {
            for x in 0..<Int((width - 205) * scale) where (rep.colorAt(x: x, y: y)?.brightnessComponent ?? 0) > 0.3 {
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
            }
        }
        return (CGFloat(right) / scale, CGFloat(max(0, bottom - top)) / scale)
    }

    @Test("the line under a question is whole, at its own size, in the pill as wide as it makes it", .graphical, arguments: [
        "Enviar?", "Posso apagar?", "Apagar o arquivo?", "Apagar a pasta Documentos e os 1.200 arquivos que tem dentro?",
    ])
    func theWholeLine(question: String) throws {
        for line in Self.everyLine {
            let pill = DobraLayout.questionWidth(question, line: line, least: AgentState.awaitingConfirmation.pillWidth)
            #expect(pill <= 640)
            // The buttons take the pill less its mark, as `installButtons` places them.
            let shown = lineInk(try render(line, question: question, width: pill - 68), width: pill - 68)
            let free = lineInk(try render(line, question: question, width: 900), width: 900)
            #expect(abs(shown.right - free.right) <= 1 && abs(shown.height - free.height) <= 1, "cut under “\(question)”: \(line)")
        }
    }

    @Test("past the widest pill, the line loses its middle and the word to say stays", .graphical)
    func theWordStays() throws {
        let shortcut = "Control+Option+Shift+Command+Control+Option+Shift+Command+PageDown"
        let drawn = try ["sim", "não"].map { word in
            let line = SpokenMessages.answerWithTheShortcut(shortcut, saying: word, preferredLanguages: ["pt-BR"])
            // Too long even at 80% of its size, in the 362 points the widest pill has for it.
            #expect((line as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width * 0.8 > 362)
            #expect(DobraLayout.questionWidth("Enviar?", line: line, least: 360) == 640)
            return try render(line, question: "Enviar?", width: 640 - 68).tiffRepresentation
        }
        #expect(drawn[0] != drawn[1])
    }

    /// A click on a button of the question as the person makes it, with the moments it went down and came up.
    private func click(_ accepted: Bool, of own: OwnOverlay, downAt: TimeInterval, upAt: TimeInterval) throws {
        let panel = try #require(own.interactive)
        let host = try #require(panel.contentView as? NSHostingView<DobraButtons>)
        host.layoutSubtreeIfNeeded()
        let point = CGPoint(x: host.bounds.maxX - (accepted ? 50 : 155), y: host.bounds.midY)
        let button = try #require(host.hitTest(point) as? ConfirmationClick.ClickView)
        button.isFromPerson = { _ in true }
        for (type, moment) in [(NSEvent.EventType.leftMouseDown, downAt), (.leftMouseUp, upAt)] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: moment,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            if type == .leftMouseDown { button.mouseDown(with: event) } else { button.mouseUp(with: event) }
        }
    }

    private func question() -> ConfirmationRequest {
        ConfirmationRequest(id: UUID(), summary: "Enviar?", risk: .medium,
                            step: ActionStep(id: UUID(), action: .wait(milliseconds: 1), origin: .planner),
                            expiresAt: .distantFuture)
    }

    private static let longLine = "Clique no botão ou segure Option+Espaço e diga “sim”"

    @Test("a line that arrives with the question on the screen widens the pill to it, keeping its buttons, and neither takes a press that began in the meantime",
          .graphical, DesktopSession.screen, .timeLimit(.minutes(5)), arguments: [true, false])
    func thePillGrowsWithTheLine(button: Bool) async throws {
        func needed(_ line: String) -> CGFloat {
            ceil((line as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width) + 278
        }
        let invitation = "Diga “sim” ou “cancelar”"
        let own = OwnOverlay()
        let overlay = own { NotchOverlay(reduceMotion: { false }) }
        let question = question()
        let asking = Task { await overlay.requestConfirmation(question) }
        await waitWhile(every: .milliseconds(10)) { !overlay.isAsking }
        #expect(overlay.presentedWidth == 360)
        // Before the buttons are there.
        await overlay.inviteSpokenAnswer(invitation, to: question.id)
        #expect((overlay.presentedWidth ?? 0) >= needed(invitation))
        await waitWhile(every: .milliseconds(10)) { overlay.presentedButtonsWidth == nil }
        let before = ProcessInfo.processInfo.systemUptime
        await overlay.showConfirmationHint(Self.longLine)
        let after = ProcessInfo.processInfo.systemUptime
        let grown = try #require(overlay.presentedWidth)
        #expect(grown >= needed(Self.longLine))
        #expect(overlay.presentedButtonsWidth != nil, "the buttons stay")
        await overlay.showConfirmationHint("Para isto, clique no botão")
        #expect(overlay.presentedWidth == grown)
        await waitWhile(every: .milliseconds(10)) { overlay.presentedButtonsWidth != grown - 68 }
        // Down before the pill grew, and down while it waits: however late the button comes up.
        for wentDown in [before - 1, before + 0.2] {
            try click(button, of: own, downAt: wentDown, upAt: after + 2)
        }
        // Were one of those taken, it would be the answer and not this one.
        try click(!button, of: own, downAt: after + 1, upAt: after + 1.1)
        #expect(await asking.value == !button)
    }

    @MainActor private final class Screen { var number = 0 }

    @Test("a line that arrives after the person went to another screen shows the pill there as a new one",
          .graphical, DesktopSession.screen, .timeLimit(.minutes(5)))
    func thePillGrowsOnAnotherScreen() async throws {
        let screens = [0, 1440].map {
            DobraLayout(screen: CGRect(x: $0, y: 0, width: 1440, height: 900), topInset: 0, menuHeight: 24, left: nil, right: nil)
        }
        let screen = Screen(), own = OwnOverlay()
        let overlay = own { NotchOverlay(reduceMotion: { true }, screenLayout: { screens[screen.number] }) }
        // AppKit rounds the frame of a window to whole points.
        func isOn(_ number: Int) -> Bool { abs((overlay.presentedPillFrame?.midX ?? -1) - screens[number].anchor.x) <= 1 }
        let question = question()
        let asking = Task { await overlay.requestConfirmation(question) }
        await waitWhile(every: .milliseconds(10)) { overlay.presentedButtonsWidth == nil }
        screen.number = 1
        await overlay.showConfirmationHint(Self.longLine)
        #expect(isOn(1))
        #expect(overlay.presentedButtonsWidth == nil, "the buttons come as they do on a new pill")
        // Back to the first screen with the other app: the pill follows.
        screen.number = 0
        for _ in 0..<200 where !isOn(0) {
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(isOn(0))
        asking.cancel()
        _ = await asking.value
    }

    @Test func theOverlaysInFrontPassItOn() async {
        final class Base: Overlay, @unchecked Sendable {
            var hints: [String] = []
            func show(state: AgentState, detail: String?) async {}
            func highlight(_ rect: Rect, style: HighlightStyle) async {}
            func showPointerIntent(at point: VersaillesCore.Point) async {}
            func requestConfirmation(_ request: ConfirmationRequest) async -> Bool { false }
            func showConfirmationHint(_ text: String) async { hints.append(text) }
            var invitations: [String?] = [], questions: [UUID] = []
            func inviteSpokenAnswer(_ text: String?, to question: UUID) async { invitations.append(text); questions.append(question) }
            func hide() async {}
        }
        let base = Base()
        let front = HeldSpeechOverlay(base: HumanOverlay(base: base), absorb: { _, _ in true }), question = UUID()
        await front.showConfirmationHint("clique")
        #expect(base.hints == ["clique"])
        await front.inviteSpokenAnswer("diga", to: question)
        await front.inviteSpokenAnswer(nil, to: question)
        #expect(base.invitations == ["diga", nil] && base.questions == [question, question])
    }
}
