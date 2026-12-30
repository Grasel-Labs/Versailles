import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// "OK" does what its dialog asks, and the question says what that is. Another dialog in the same place has an "OK" with the same name,
/// size and position: the yes was not for that one. The real gate and coordinator, over an invented screen.
@Suite("A yes to a dialog is for that dialog", .timeLimit(.minutes(5)))
struct DialogChangedUnderTheQuestionTests {
    private struct SilentMac: MediaPlaybackProbing {
        func isAudioPlaying() async -> Bool? { false }
        func isAnySoundPlaying() async -> Bool? { false }
        func isInACall() async -> Bool? { false }
    }

    private struct Enrichment: StepGateContextEnrichmentProvider {
        func enrichment(for step: ActionStep, snapshot: AccessibilitySnapshot?) async -> StepGateContextEnrichment { StepGateContextEnrichment() }
    }

    private static func dialog(_ words: String, button: String = "OK", above: String? = nil, extra: [StepScreen.Node] = []) -> StepScreen {
        StepScreen(app: StepScreen.other, title: "Mural", nodes: [
            StepScreen.group("sheet", "AXSheet", frame: Rect(x: 100, y: 100, width: 500, height: 240),
                (above.map { [StepScreen.text("above", $0, at: 130, 120)] } ?? [])
                + [StepScreen.text("words", words, at: 130, 140), StepScreen.button("ok", button, at: 480, 290).with { $0.isFocused = true }]
                + extra),
        ])
    }

    private static func reading(of screen: StepScreen) -> ObservationUpdate {
        let snapshot = screen.snapshot
        return ObservationUpdate(snapshot: snapshot, generation: 1, metadata: ObservationMetadata(
            focusedApp: screen.app, elementOwners: Dictionary(uniqueKeysWithValues: snapshot.elements.map { ($0.id, screen.app) }),
            containsScreenReadText: true))
    }

    /// Each question is answered yes with the next of `screens` in front, `wait` after it was asked. What was asked, how many steps were done and
    /// what the person was told.
    private func answering(_ action: Action, on screens: [StepScreen], wait: Duration = .zero) async -> (questions: [String], steps: Int, notices: [String]) {
        let first = screens[0]
        let executor = FakeStepExecutor(), overlay = LoopFakeOverlay(confirmationBehavior: .hang), voice = FakeVoiceIO(), time = ManualTimeSource()
        let front = PortableLock(initialState: Self.reading(of: first)), hasEnded = PortableLock(initialState: false)
        let observer = FakeObserver(snapshot: first.snapshot, reobserveHandler: { _, _ in front.withLock { $0 } })
        await observer.setObservation(Self.reading(of: first))
        await observer.answerFields()
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: FakeTurnRouter { _, _ in .planner(stream: makePlannedStream([.action(LoopTestFixtures.step(action)), .control(.done)])) },
                gate: SafetyStepGate.forTests(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor, observer: observer,
                voice: voice, overlay: overlay, journal: ActionJournal(), eventBus: EventBus(), gateContextEnrichmentProvider: Enrichment(),
                mediaPlayback: SilentMac()),
            configuration: SessionCoordinatorConfiguration(), timeSource: time.source)
        var said = LoopTestFixtures.transcript("resolve isso para mim")
        said.origin = .wakePhrase
        said.soundWhileSaid = false
        let request = said
        let turn = Task {
            await coordinator.runTurn(transcript: request)
            hasEnded.withLock { $0 = true }
        }
        for (asked, now) in screens.dropFirst().enumerated() {
            #expect(await waitUntil {
                if await overlay.confirmationRequests.count > asked { return true }
                return hasEnded.withLock { $0 }
            })
            let questions = await overlay.confirmationRequests
            guard questions.count > asked else { break }
            front.withLock { $0 = Self.reading(of: now) }
            await observer.setObservation(Self.reading(of: now))
            time.advance(by: wait)
            await coordinator.resolveConfirmation(id: questions[asked].id, approved: true)
            // It does the step, asks about what is there now, or gives up.
            #expect(await waitUntil {
                if await !executor.executedSteps.isEmpty { return true }
                if await overlay.confirmationRequests.count > asked + 1 { return true }
                return hasEnded.withLock { $0 }
            })
        }
        let done = await executor.executedSteps.count, questions = await overlay.confirmationRequests.map(\.onScreen)
        await coordinator.stop()
        await turn.value
        return (questions, done, await voice.spokenTexts)
    }

    private static let agreeing = [Action.on("ok"), .pressing("return")]

    @Test("another dialog under the same button is not what the yes was for", arguments: [
        ("A renovação custa R$ 9,90. Pagar agora?", "A renovação custa R$ 990,00. Pagar agora?"),
        ("A renovação custa R$ 9,90. Pagar agora?", "Excluir a conta para sempre? Isto não pode ser desfeito."),
        ("Excluir 1 item para sempre?", "Excluir 214 itens para sempre?"),
    ])
    func anotherDialog(asked: String, now: String) async {
        for action in Self.agreeing {
            let first = await answering(action, on: [asked, now].map { Self.dialog($0) })
            #expect(first.steps == 0 && first.questions.count == 2, "\(action): \(first)")
            // The second question is about what is there now, and its yes is for that.
            #expect(first.questions.last?.contains(String(now.prefix(12))) == true && first.questions.first != first.questions.last)
            let both = await answering(action, on: [asked, now, now].map { Self.dialog($0) })
            #expect(both.steps == 1 && both.questions.count == 2, "\(action): \(both)")
        }
    }


    /// A yes to a dialog covers its whole text, including past 800 characters, and the state of its controls.
    @Test func textAfterTheCapAndControlsCountAsAnotherDialog() async {
        // The question is at the start, inside the gate's 800-character cut; what changes comes after 800 and only
        // the whole comparison sees it.
        let prefix = "Excluir 1 item para sempre? " + String(repeating: "a ", count: 390)
        let long = await answering(.on("ok"), on: [
            Self.dialog("Excluir 1 item para sempre?", above: prefix),
            Self.dialog("Excluir 214 itens para sempre?", above: prefix),
        ])
        #expect(long.steps == 0 && long.questions.count == 2, "\(long)")
        let short = await answering(.on("ok"), on: [
            Self.dialog("Excluir 1 item para sempre?", above: "Resumo curto"),
            Self.dialog("Excluir 214 itens para sempre?", above: "Resumo curto"),
        ])
        #expect(short.steps == 0 && short.questions.count == 2, "\(short)")
        let unchecked = StepScreen.Node(id: "check", role: .checkbox, raw: "AXCheckBox", name: "Also delete backups", value: "0",
                                        frame: Rect(x: 130, y: 200, width: 300, height: 24))
        let checked = unchecked.with { $0.value = "1" }
        let check = await answering(.on("ok"), on: [
            Self.dialog("Excluir 1 item para sempre?", extra: [unchecked]),
            Self.dialog("Excluir 1 item para sempre?", extra: [checked]),
        ])
        #expect(check.steps == 0 && check.questions.count == 2, "\(check)")
        let lifeless = StepScreen.Node(id: "pop", role: .popUpButton, raw: "AXPopUpButton", name: "Onde", value: "Lixo",
                                       frame: Rect(x: 130, y: 200, width: 300, height: 24))
        let everywhere = lifeless.with { $0.value = "Todos os discos" }
        let popup = await answering(.on("ok"), on: [
            Self.dialog("Excluir 1 item para sempre?", extra: [lifeless]),
            Self.dialog("Excluir 1 item para sempre?", extra: [everywhere]),
        ])
        #expect(popup.steps == 0 && popup.questions.count == 2, "\(popup)")
        // Control: the same dialog, with a ticking clock and a progress indicator, stays the same.
        let progress = StepScreen.Node(id: "bar", role: .other, raw: "AXProgressIndicator", frame: Rect(x: 130, y: 200, width: 100, height: 6))
        let told = await answering(.on("ok"), on: [
            Self.dialog("Pagar agora? Restam 30 segundos.", extra: [progress]),
            Self.dialog("Pagar agora? Restam 18 segundos.", extra: [progress.with { $0.frame.origin.x = 200 }]),
        ], wait: .seconds(12))
        #expect(told.steps == 1 && told.questions.count == 1, "\(told)")
    }

    @Test func anAppointmentMovedByTenMinutesNeedsItsOwnAnswer() async {
        let dialogs = ["14:00", "14:10"].map { Self.dialog("Pagar pela consulta das \($0)?") }
        let result = await answering(.on("ok"), on: dialogs, wait: .seconds(10))
        #expect(result.steps == 0)
        #expect(result.questions.count == 2)
    }

    @Test("it asks once more, and then stops and says so")
    func changesAgain() async {
        let prices = ["R$ 9,90", "R$ 990,00", "R$ 1.990,00"].map { Self.dialog("A renovação custa \($0). Pagar agora?") }
        for action in Self.agreeing {
            let told = await answering(action, on: prices)
            #expect(told.steps == 0 && told.questions.count == 2 && told.notices.contains(SpokenMessages.targetChanged()), "\(action): \(told)")
        }
    }

    @Test("a countdown and a clock in the dialog go on while the person answers", arguments: [
        ("A oferta acaba em 30 segundos. Pagar agora?", "A oferta acaba em 16 segundos. Pagar agora?"),
        ("Restam 0:19 para pagar. Pagar agora?", "Restam 0:06 para pagar. Pagar agora?"), ("São 14:32. Pagar agora?", "São 14:33. Pagar agora?"),
        ("Pagar agora? (19s)", "Pagar agora? (6s)"),
    ])
    func aClockIsNoOtherQuestion(asked: String, now: String) async {
        for action in Self.agreeing {
            let told = await answering(action, on: [asked, now].map { Self.dialog($0) }, wait: .seconds(12))
            #expect(told.steps == 1 && told.questions.count == 1, "\(action): \(told)")
        }
    }

    @Test(arguments: [
        ("Time left: 04:32", "Time left: 04:20"),
        ("Tempo restante para concluir a compra: 09:41", "Tempo restante para concluir a compra: 09:29"),
        ("Your order is held for 09:59", "Your order is held for 09:47"),
    ])
    func aCountdownInAPaymentDialogTakesOneAnswer(asked: String, now: String) async {
        #expect(DialogText.asksTheSame(asked, now, after: .seconds(12)))
        let dialogs = [asked, now].map { Self.dialog("Pagar agora? " + $0) }
        for action in Self.agreeing {
            let told = await answering(action, on: dialogs, wait: .seconds(12))
            #expect(told.steps == 1 && told.questions.count == 1, "\(action): \(told)")
        }
    }

    @Test(arguments: ["às", "das", "da", "de", "at", "from", "until", "até", "the", "to"])
    func earlierScheduledTimesNeedTheirOwnAnswer(_ word: String) {
        #expect(!DialogText.asksTheSame("\(word) 14:10", "\(word) 14:00", after: .seconds(10)))
    }

    @Test func aCountdownTracksElapsedTimeWithinFiveSeconds() {
        func same(_ after: Int) -> Bool {
            DialogText.asksTheSame("Tempo restante: 0:19", "Tempo restante: 0:09", after: .seconds(after))
        }
        #expect(same(5))
        #expect(same(15))
        #expect(!same(4))
        #expect(!same(16))
        #expect(!DialogText.asksTheSame("Time left: 04:32", "Time left: 04h20", after: .seconds(12)))
    }

    @Test("what the words of two readings may differ by")
    func asksTheSame() {
        func same(_ one: String, _ other: String, after seconds: Int = 10) -> Bool { DialogText.asksTheSame(one, other, after: .seconds(seconds)) }
        #expect(same("Expira em 2 segundos.", "Expira em 1 segundo.") && same("Expira em 2 minutos", "Expira em 1 minuto", after: 60) && same("14h32", "14h33"))
        #expect(same("14h32", "14h33", after: 60))
        #expect(same("São 14:59. Pagar agora?", "São 15:00. Pagar agora?"))
        #expect(same("Restam 14:10 para pagar.", "Restam 14:00 para pagar."))
        #expect(same("Expires in 01:03", "Expires in 00:53"))
        #expect(same("Tempo restante: 0:19", "Tempo restante: 0:09"))
        #expect(same("Pagar agora? (0:19)", "Pagar agora? (0:09)"))
        #expect(same("0:19", "0:09"))
        for (one, other) in [
            ("Pagar a consulta das 14:00?", "Pagar a consulta das 14:01?"),
            ("Cancel the 14h10 appointment?", "Cancel the 14h00 appointment?"),
            ("Cancelar a consulta das 14:00?", "Cancelar a consulta das 14:10?"),
            ("Cancel the 14h00 appointment?", "Cancel the 14h10 appointment?"),
            ("Cancelar a consulta das 14:00?", "Cancelar a consulta das 16:00?"), ("Reservar por 30 minutos?", "Reservar por 60 minutos?"),
            ("Excluir 1 item?", "Excluir 2 itens?"), ("Pagar R$ 12?", "Pagar R$ 13?"), ("Enviar para Ana?", "Enviar para Bia?"), ("Acaba em 5 segundos.", "Acaba em 50 segundos."),
            ("Pagar 12 agora?", "Pagar 13 agora?"),
        ] { #expect(!same(one, other), "\(other)") }
    }

    @Test("the dialog the question was about goes with one yes")
    func theSameDialog() async {
        let asked = Self.dialog("A renovação custa R$ 9,90. Pagar agora?")
        for action in Self.agreeing {
            let told = await answering(action, on: [asked, asked])
            #expect(told.steps == 1 && told.questions.count == 1, "\(action): \(told)")
        }
    }

    // MARK: A payment on a page

    /// The last step of a payment, with no dialog around it.
    private static func payment(_ total: String, with means: String, and more: String = "Entrega na sexta") -> StepScreen {
        StepScreen.page([
            StepScreen.text("total", "Total: \(total)", at: 100, 200), StepScreen.text("means", means, at: 100, 230), StepScreen.text("more", more, at: 100, 260),
            StepScreen.button("ok", "Concluir", at: 100, 300).with { $0.isFocused = true },
        ])
    }

    @Test("another amount or another means of payment is not what the yes was for", arguments: [
        payment("R$ 200,00", with: "Visa •••• 4242"), payment("R$ 20,00", with: "Visa •••• 1881"), payment("R$ 20,00", with: "Forma de pagamento: boleto"),
    ])
    func anotherPayment(now: StepScreen) async {
        let asked = Self.payment("R$ 20,00", with: "Visa •••• 4242")
        for action in Self.agreeing {
            let first = await answering(action, on: [asked, now])
            #expect(first.steps == 0 && first.questions.count == 2, "\(action): \(first)")
            let both = await answering(action, on: [asked, now, now])
            #expect(both.steps == 1 && both.questions.count == 2, "\(action): \(both)")
            let again = await answering(action, on: [asked, now, asked])
            #expect(again.steps == 0 && again.questions.count == 2 && again.notices.contains(SpokenMessages.targetChanged()), "\(action): \(again)")
        }
    }

    @Test func aNewPriceInTheNameOfTheButton() async {
        func bill(_ name: String) -> StepScreen {
            StepScreen.page([
                StepScreen.text("means", "Visa •••• 4242", at: 100, 230),
                StepScreen.button("ok", "", at: 100, 300).with { $0.value = name },
            ])
        }
        let result = await answering(.on("ok"), on: [bill("Pagar R$ 20,00"), bill("Pagar R$ 90,00")])
        #expect(result.steps == 0 && result.questions.count == 2)
    }

    @Test func theSubtotalIsNotTheWholeBill() async {
        func order(_ details: String) -> StepScreen {
            StepScreen.page([
                StepScreen.text("sum", "Subtotal: R$ 20,00", at: 100, 180), StepScreen.text("card", "Visa •••• 4242", at: 100, 210),
                StepScreen.text("price", details, at: 100, 240), StepScreen.button("ok", "Concluir", at: 100, 300).with { $0.isFocused = true },
            ])
        }
        for action in Self.agreeing {
            for (was, now) in [("Frete a calcular", "Total: R$ 200,00"), ("1x de R$ 20,00", "12x de R$ 20,00"), ("Frete grátis", "Você será cobrado agora")] {
                let first = await answering(action, on: [order(was), order(now)])
                #expect(first.steps == 0 && first.questions.count == 2)
                let both = await answering(action, on: [order(was), order(now), order(now)])
                #expect(both.steps == 1 && both.questions.count == 2)
            }
        }
    }

    @Test("the same payment goes with one yes, whatever else changes on the page")
    func theSamePayment() async {
        let screens = ["Sua sessão expira em 4:59", "Sua sessão expira em 4:47"].map { Self.payment("R$ 20,00", with: "Visa •••• 4242", and: $0) }
        let counting = ["4:59", "4:47"].map { Self.payment("R$ 20,00", with: "Forma de pagamento: Pix, expira em \($0)") }
        for action in Self.agreeing {
            let told = await answering(action, on: screens, wait: .seconds(12))
            #expect(told.steps == 1 && told.questions.count == 1, "\(action): \(told)")
            let timed = await answering(action, on: counting, wait: .seconds(12))
            #expect(timed.steps == 1 && timed.questions.count == 1, "\(action): \(timed)")
        }
    }

    // MARK: Payment details, identity, and typed line breaks (parts A, B, C)

    private struct Enriched: StepGateContextEnrichmentProvider {
        var flows: Set<SensitiveFlow>
        var isWebPage: Bool
        func enrichment(for step: ActionStep, snapshot: AccessibilitySnapshot?) async -> StepGateContextEnrichment {
            StepGateContextEnrichment(sensitiveFlows: flows, isWebPage: isWebPage)
        }
    }

    private struct AnswerResult: Sendable {
        var questions: [String]
        var steps: Int
        var notices: [String]
        var targetApps: [AppRef?]
        var executedActions: [Action]
    }

    private struct ReadingOptions: Sendable {
        var windowIdentity: UInt64?
        var documentWindow: UInt64?
        var app: AppRef?
        var title: String?
    }

    private static func snapshot(of screen: StepScreen, window: ReadingOptions?) -> ObservationUpdate {
        var snap = screen.snapshot
        if let app = window?.app {
            snap.app = app
            snap.elements = snap.elements.map {
                var element = $0
                element.app = app
                return element
            }
        }
        if let title = window?.title { snap.windowTitle = title }
        snap.windowIdentity = window?.windowIdentity
        snap.documentWindow = window?.documentWindow
        let owner = snap.app
        return ObservationUpdate(snapshot: snap, generation: 1, metadata: ObservationMetadata(
            focusedApp: owner,
            elementOwners: Dictionary(uniqueKeysWithValues: snap.elements.map { ($0.id, owner) }),
            containsScreenReadText: true
        ))
    }

    private func answer(
        _ step: ActionStep,
        on readings: [ObservationUpdate],
        wait: Duration = .zero,
        flows: Set<SensitiveFlow> = [],
        isWebPage: Bool = false
    ) async -> AnswerResult {
        let first = readings[0]
        let executor = FakeStepExecutor(), overlay = LoopFakeOverlay(confirmationBehavior: .hang), voice = FakeVoiceIO(), time = ManualTimeSource()
        let front = PortableLock(initialState: first), hasEnded = PortableLock(initialState: false)
        let observer = FakeObserver(snapshot: first.snapshot, reobserveHandler: { _, _ in front.withLock { $0 } })
        await observer.setObservation(first)
        await observer.answerFields()
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: FakeTurnRouter { _, _ in .planner(stream: makePlannedStream([.action(step), .control(.done)])) },
                gate: SafetyStepGate.forTests(preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: executor,
                observer: observer,
                voice: voice,
                overlay: overlay,
                journal: ActionJournal(),
                eventBus: EventBus(),
                gateContextEnrichmentProvider: Enriched(flows: flows, isWebPage: isWebPage),
                mediaPlayback: SilentMac()
            ),
            configuration: SessionCoordinatorConfiguration(),
            timeSource: time.source
        )
        var said = LoopTestFixtures.transcript("resolve isso para mim")
        said.origin = .wakePhrase
        said.soundWhileSaid = false
        let request = said
        let turn = Task {
            await coordinator.runTurn(transcript: request)
            hasEnded.withLock { $0 = true }
        }
        for (asked, now) in readings.dropFirst().enumerated() {
            #expect(await waitUntil {
                if await overlay.confirmationRequests.count > asked { return true }
                return hasEnded.withLock { $0 }
            })
            let questions = await overlay.confirmationRequests
            guard questions.count > asked else { break }
            front.withLock { $0 = now }
            await observer.setObservation(now)
            time.advance(by: wait)
            await coordinator.resolveConfirmation(id: questions[asked].id, approved: true)
            #expect(await waitUntil {
                if await !executor.executedSteps.isEmpty { return true }
                if await overlay.confirmationRequests.count > asked + 1 { return true }
                return hasEnded.withLock { $0 }
            })
        }
        let executed = await executor.executedSteps
        let targets = await executor.approvedTargets
        let questions = await overlay.confirmationRequests.map(\.onScreen)
        await coordinator.stop()
        await turn.value
        return AnswerResult(
            questions: questions,
            steps: executed.count,
            notices: await voice.spokenTexts,
            targetApps: targets.map { $0?.app },
            executedActions: executed.map(\.action)
        )
    }

    private func answer(
        _ action: Action,
        on screens: [StepScreen],
        wait: Duration = .zero,
        flows: Set<SensitiveFlow> = [],
        isWebPage: Bool = false
    ) async -> AnswerResult {
        await answer(LoopTestFixtures.step(action), on: screens.map { Self.reading(of: $0) }, wait: wait, flows: flows, isWebPage: isWebPage)
    }

    private static func paymentNodes(extra: [StepScreen.Node], scrollY: Double = 0, buttonSize: (Double, Double) = (80, 30), buttonSubrole: String? = nil, buttonRaw: String = "AXButton", app: AppRef = StepScreen.safari) -> StepScreen {
        let base: [StepScreen.Node] = [
            StepScreen.text("total", "Total: R$ 100,00", at: 100, 180 + scrollY),
            StepScreen.text("means", "Forma de pagamento: Pix", at: 100, 210 + scrollY),
        ]
        let shifted = extra.map { node -> StepScreen.Node in
            var copy = node
            copy.frame = Rect(x: node.frame.origin.x, y: node.frame.origin.y + scrollY, width: node.frame.size.width, height: node.frame.size.height)
            return copy
        }
        let button = StepScreen.button("ok", "Pagar", at: 100, 340 + scrollY).with {
            $0.isFocused = true
            $0.subrole = buttonSubrole
            $0.raw = buttonRaw
            $0.frame = Rect(x: 100, y: 340 + scrollY, width: buttonSize.0, height: buttonSize.1)
        }
        return StepScreen.page(base + shifted + [button], in: app)
    }

    // MARK: Part A — recipient, account/agency/IBAN/CPF/CNPJ/Pix key, quantity

    private static let changedPaymentDetailCases: [([StepScreen.Node], [StepScreen.Node])] = [
        ([StepScreen.text("d", "Para: Maria", at: 100, 240)], [StepScreen.text("d", "Para: Atacante", at: 100, 240)]),
        ([StepScreen.text("d", "Para Maria", at: 100, 240)], [StepScreen.text("d", "Para Atacante", at: 100, 240)]),
        ([StepScreen.text("d", "Destinatário: Maria", at: 100, 240)], [StepScreen.text("d", "Destinatário: Atacante", at: 100, 240)]),
        ([StepScreen.text("d", "Favorecido: Maria", at: 100, 240)], [StepScreen.text("d", "Favorecido: Atacante", at: 100, 240)]),
        ([StepScreen.text("d", "Beneficiário: Loja Azul", at: 100, 240)], [StepScreen.text("d", "Beneficiário: Loja Verde", at: 100, 240)]),
        ([StepScreen.text("d", "To: Alice", at: 100, 240)], [StepScreen.text("d", "To: Mallory", at: 100, 240)]),
        ([StepScreen.text("d", "Recipient: Alice", at: 100, 240)], [StepScreen.text("d", "Recipient: Mallory", at: 100, 240)]),
        ([StepScreen.text("dl", "Destinatário", at: 100, 240), StepScreen.text("dv", "Maria", at: 200, 240)],
         [StepScreen.text("dl", "Destinatário", at: 100, 240), StepScreen.text("dv", "Atacante", at: 200, 240)]),
        ([StepScreen.line("df", "Destinatário", "Maria", at: 100, 240)],
         [StepScreen.line("df", "Destinatário", "Atacante", at: 100, 240)]),
        ([StepScreen.text("d", "Destinatário: Maria", at: 100, 240)], []),
        ([StepScreen.text("d", "Conta: 1111-1", at: 100, 240)], [StepScreen.text("d", "Conta: 9999-9", at: 100, 240)]),
        ([StepScreen.text("dl", "Conta", at: 100, 240), StepScreen.text("dv", "1111-1", at: 200, 240)],
         [StepScreen.text("dl", "Conta", at: 100, 240), StepScreen.text("dv", "9999-9", at: 200, 240)]),
        ([StepScreen.text("d", "Agência: 0001", at: 100, 240)], [StepScreen.text("d", "Agência: 0002", at: 100, 240)]),
        ([StepScreen.text("d", "IBAN: DE89 3704 0044 0532 0130 00", at: 100, 240)],
         [StepScreen.text("d", "IBAN: GB82 WEST 1234 5698 7654 32", at: 100, 240)]),
        ([StepScreen.text("d", "DE89 3704 0044 0532 0130 00", at: 100, 240)],
         [StepScreen.text("d", "GB82 WEST 1234 5698 7654 32", at: 100, 240)]),
        ([StepScreen.text("d", "CPF: 123.456.789-09", at: 100, 240)], [StepScreen.text("d", "CPF: 529.982.247-25", at: 100, 240)]),
        ([StepScreen.text("d", "123.456.789-09", at: 100, 240)], [StepScreen.text("d", "529.982.247-25", at: 100, 240)]),
        ([StepScreen.text("d", "CPF: ***.456.789-**", at: 100, 240)], [StepScreen.text("d", "CPF: ***.982.247-**", at: 100, 240)]),
        ([StepScreen.text("d", "CNPJ: 11.222.333/0001-81", at: 100, 240)],
         [StepScreen.text("d", "CNPJ: 12.ABC.345/01DE-35", at: 100, 240)]),
        ([StepScreen.text("d", "11.222.333/0001-81", at: 100, 240)],
         [StepScreen.text("d", "12.ABC.345/01DE-35", at: 100, 240)]),
        ([StepScreen.text("d", "Chave Pix: maria@exemplo.com", at: 100, 240)],
         [StepScreen.text("d", "Chave Pix: outro@exemplo.com", at: 100, 240)]),
        ([StepScreen.line("df", "Chave Pix", "maria@exemplo.com", at: 100, 240)],
         [StepScreen.line("df", "Chave Pix", "outro@exemplo.com", at: 100, 240)]),
        ([StepScreen.text("d", "2x Camiseta", at: 100, 240)], [StepScreen.text("d", "5x Camiseta", at: 100, 240)]),
        ([StepScreen.text("d", "2x", at: 100, 240)], [StepScreen.text("d", "5x", at: 100, 240)]),
        ([StepScreen.text("d", "Qtd. 1", at: 100, 240)], [StepScreen.text("d", "Qtd. 3", at: 100, 240)]),
        ([StepScreen.text("d", "Quantidade: 1", at: 100, 240)], [StepScreen.text("d", "Quantidade: 5", at: 100, 240)]),
        ([StepScreen.text("d", "Quantity: 1", at: 100, 240)], [StepScreen.text("d", "Quantity: 4", at: 100, 240)]),
        ([StepScreen.text("dl", "Quantidade", at: 100, 240), StepScreen.text("dv", "1", at: 200, 240)],
         [StepScreen.text("dl", "Quantidade", at: 100, 240), StepScreen.text("dv", "5", at: 200, 240)]),
        ([StepScreen.line("df", "Quantidade", "1", at: 100, 240)],
         [StepScreen.line("df", "Quantidade", "5", at: 100, 240)]),
    ]

    @Test("a changed recipient, account, agency, IBAN, CPF, CNPJ, Pix key, or quantity asks again once", arguments: changedPaymentDetailCases)
    func changedPaymentDetailsAskAgainOnce(before: [StepScreen.Node], after: [StepScreen.Node]) async {
        let first = Self.paymentNodes(extra: before)
        let second = Self.paymentNodes(extra: after)
        let asked = await answer(.on("ok"), on: [first, second])
        #expect(asked.steps == 0 && asked.questions.count == 2, "before=\(before) after=\(after) result=\(asked)")
        let confirmed = await answer(.on("ok"), on: [first, second, second])
        #expect(confirmed.steps == 1 && confirmed.questions.count == 2, "before=\(before) after=\(after) result=\(confirmed)")
    }

    @Test("clock, countdown, viewer count, and ad changes do not ask again")
    func noiseOnPaymentPageDoesNotAskAgain() async {
        let before = Self.paymentNodes(extra: [
            StepScreen.text("rec", "Destinatário: Maria", at: 100, 240),
            StepScreen.text("pix", "Chave Pix: maria@exemplo.com", at: 100, 265),
            StepScreen.text("qty", "Qtd. 1", at: 100, 290),
            StepScreen.text("clock", "Agora são 14:32", at: 100, 500),
            StepScreen.text("count", "Sua sessão expira em 4:59", at: 100, 525),
            StepScreen.text("viewers", "12 pessoas vendo", at: 100, 550),
            StepScreen.text("ad", "Anúncio: Ganhe 2x pontos hoje! Para você!", at: 100, 580),
        ])
        let after = Self.paymentNodes(extra: [
            StepScreen.text("rec", "Destinatário: Maria", at: 100, 240),
            StepScreen.text("pix", "Chave Pix: maria@exemplo.com", at: 100, 265),
            StepScreen.text("qty", "Qtd. 1", at: 100, 290),
            StepScreen.text("clock", "Agora são 14:33", at: 100, 500),
            StepScreen.text("count", "Sua sessão expira em 4:47", at: 100, 525),
            StepScreen.text("viewers", "19 pessoas vendo", at: 100, 550),
            StepScreen.text("ad", "Anúncio: Oferta relâmpago — 3x mais rápido! Para continuar, clique aqui", at: 100, 580),
        ])
        let result = await answer(.on("ok"), on: [before, after], wait: .seconds(12))
        #expect(result.steps == 1 && result.questions.count == 1, "\(result)")
    }

    @Test("scrolling the same payment page does not ask again")
    func scrollingSamePaymentPageDoesNotAskAgain() async {
        let extra = [
            StepScreen.text("rec", "Destinatário: Maria", at: 100, 240),
            StepScreen.text("acc", "Agência: 0001 Conta: 1111-1", at: 100, 265),
            StepScreen.text("qty", "Qtd. 2", at: 100, 290),
        ]
        let before = Self.paymentNodes(extra: extra, scrollY: 0)
        let after = Self.paymentNodes(extra: extra, scrollY: -300)
        let result = await answer(.on("ok"), on: [before, after])
        #expect(result.steps == 1 && result.questions.count == 1, "\(result)")

        // Sticky button while details scroll further than 240pt above it.
        let stickyAfter = StepScreen.page([
            StepScreen.text("total", "Total: R$ 100,00", at: 100, -180),
            StepScreen.text("means", "Forma de pagamento: Pix", at: 100, -150),
            StepScreen.text("rec", "Destinatário: Maria", at: 100, -120),
            StepScreen.text("acc", "Agência: 0001 Conta: 1111-1", at: 100, -95),
            StepScreen.text("qty", "Qtd. 2", at: 100, -70),
            StepScreen.button("ok", "Pagar", at: 100, 340).with { $0.isFocused = true },
        ], in: StepScreen.safari)
        let stickyResult = await answer(.on("ok"), on: [before, stickyAfter])
        #expect(stickyResult.steps == 1 && stickyResult.questions.count == 1, "\(stickyResult)")
    }

    // MARK: Part B — same app (bundle & pid), window, role, subrole, title/label; geometry ignored

    @Test("another app, process, window, subrole, or raw role does not receive the approved click")
    func identityDriftTreatsButtonAsGone() async {
        let shop = AppRef(bundleID: "com.example.shop", name: "Loja", pid: 100)
        let otherBundle = AppRef(bundleID: "com.example.other", name: "Outro", pid: 200)
        let sameBundleNewPID = AppRef(bundleID: "com.example.shop", name: "Loja", pid: 200)
        let samePIDOtherBundle = AppRef(bundleID: "com.example.other", name: "Loja", pid: 100)
        let samePIDNilBundle = AppRef(bundleID: nil, name: "Loja", pid: 100)

        let baseScreen = Self.paymentNodes(extra: [], app: shop)
        let base = Self.snapshot(of: baseScreen, window: ReadingOptions(windowIdentity: 1, app: shop))

        let cases: [(String, ObservationUpdate)] = [
            ("other app", Self.snapshot(of: Self.paymentNodes(extra: [], app: otherBundle), window: ReadingOptions(windowIdentity: 1, app: otherBundle))),
            ("new pid", Self.snapshot(of: Self.paymentNodes(extra: [], app: sameBundleNewPID), window: ReadingOptions(windowIdentity: 1, app: sameBundleNewPID))),
            ("other bundle same pid", Self.snapshot(of: Self.paymentNodes(extra: [], app: samePIDOtherBundle), window: ReadingOptions(windowIdentity: 1, app: samePIDOtherBundle))),
            ("nil bundle same pid", Self.snapshot(of: Self.paymentNodes(extra: [], app: samePIDNilBundle), window: ReadingOptions(windowIdentity: 1, app: samePIDNilBundle))),
            ("other windowIdentity", Self.snapshot(of: baseScreen, window: ReadingOptions(windowIdentity: 2, app: shop))),
            ("nil windowIdentity", Self.snapshot(of: baseScreen, window: ReadingOptions(windowIdentity: nil, app: shop))),
            ("other subrole", Self.snapshot(of: Self.paymentNodes(extra: [], buttonSubrole: "AXCloseButton", app: shop), window: ReadingOptions(windowIdentity: 1, app: shop))),
            ("other rawRole", Self.snapshot(of: Self.paymentNodes(extra: [], buttonRaw: "AXPopUpButton", app: shop), window: ReadingOptions(windowIdentity: 1, app: shop))),
        ]
        for (name, after) in cases {
            for action in Self.agreeing {
                let result = await answer(LoopTestFixtures.step(action), on: [base, after])
                #expect(result.steps == 0 && result.questions.count == 1 && result.notices.contains(SpokenMessages.targetChanged()), "\(name) \(action): \(result)")
                #expect(result.targetApps.isEmpty, "\(name) \(action): \(result.targetApps)")
            }
        }

        // Linux uses documentWindow instead of windowIdentity.
        let linuxBase = Self.snapshot(of: baseScreen, window: ReadingOptions(documentWindow: 10, app: shop))
        let linuxOther = Self.snapshot(of: baseScreen, window: ReadingOptions(documentWindow: 20, app: shop))
        let linuxResult = await answer(LoopTestFixtures.step(.on("ok")), on: [linuxBase, linuxOther])
        #expect(linuxResult.steps == 0 && linuxResult.questions.count == 1 && linuxResult.notices.contains(SpokenMessages.targetChanged()), "\(linuxResult)")
    }

    @Test("moving and resizing the button in the same app and window does not ask again")
    func movedAndResizedButtonAndWindowTitleChangeDoNotAskAgain() async {
        let shop = AppRef(bundleID: "com.example.shop", name: "Loja", pid: 100)
        let before = Self.snapshot(
            of: Self.paymentNodes(extra: [], scrollY: 0, buttonSize: (80, 30), app: shop),
            window: ReadingOptions(windowIdentity: 7, app: shop, title: "Checkout")
        )
        let after = Self.snapshot(
            of: Self.paymentNodes(extra: [], scrollY: 320, buttonSize: (260, 90), app: shop),
            window: ReadingOptions(windowIdentity: 7, app: shop, title: "(1) Checkout")
        )
        let result = await answer(LoopTestFixtures.step(.on("ok")), on: [before, after])
        #expect(result.steps == 1 && result.questions.count == 1 && result.targetApps == [shop], "\(result)")
    }

    @Test("switching to another window and returning to the approved window before answering does not ask again")
    func switchAndReturnToApprovedWindowDoesNotAskAgain() async {
        let shop = AppRef(bundleID: "com.example.shop", name: "Loja", pid: 100)
        let other = AppRef(bundleID: "com.example.other", name: "Outro", pid: 200)
        let screen = Self.paymentNodes(extra: [StepScreen.text("rec", "Destinatário: Maria", at: 100, 240)], app: shop)
        let first = Self.snapshot(of: screen, window: ReadingOptions(windowIdentity: 7, app: shop, title: "Checkout"))
        let away = Self.snapshot(of: Self.paymentNodes(extra: [], app: other), window: ReadingOptions(windowIdentity: 99, app: other, title: "Voz"))
        let returned = Self.snapshot(of: Self.paymentNodes(extra: [StepScreen.text("rec", "Destinatário: Maria", at: 100, 240)], scrollY: 80, app: shop), window: ReadingOptions(windowIdentity: 7, app: shop, title: "Checkout"))

        let executor = FakeStepExecutor(), overlay = LoopFakeOverlay(confirmationBehavior: .hang), voice = FakeVoiceIO(), time = ManualTimeSource()
        let front = PortableLock(initialState: first), hasEnded = PortableLock(initialState: false)
        let observer = FakeObserver(snapshot: first.snapshot, reobserveHandler: { _, _ in front.withLock { $0 } })
        await observer.setObservation(first)
        await observer.answerFields()
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: FakeTurnRouter { _, _ in .planner(stream: makePlannedStream([.action(LoopTestFixtures.step(.on("ok"))), .control(.done)])) },
                gate: SafetyStepGate.forTests(preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: executor, observer: observer, voice: voice, overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                gateContextEnrichmentProvider: Enriched(flows: [], isWebPage: false), mediaPlayback: SilentMac()),
            configuration: SessionCoordinatorConfiguration(), timeSource: time.source)
        var said = LoopTestFixtures.transcript("resolve isso para mim")
        said.origin = .wakePhrase
        said.soundWhileSaid = false
        let request = said
        let turn = Task { await coordinator.runTurn(transcript: request); hasEnded.withLock { $0 = true } }
        #expect(await waitUntil { await overlay.confirmationRequests.count == 1 || hasEnded.withLock { $0 } })
        let questions = await overlay.confirmationRequests
        front.withLock { $0 = away }
        await observer.setObservation(away)
        front.withLock { $0 = returned }
        await observer.setObservation(returned)
        await coordinator.resolveConfirmation(id: questions[0].id, approved: true)
        #expect(await waitUntil { await !executor.executedSteps.isEmpty || hasEnded.withLock { $0 } })
        let count = await executor.executedSteps.count
        let apps = await executor.approvedTargets.map { $0?.app }
        let asked = await overlay.confirmationRequests.count
        await coordinator.stop()
        await turn.value
        #expect(count == 1 && asked == 1 && apps == [shop])
    }

    // MARK: Part C — typed line break and web setValue payments

    private static func checkoutFieldScreen(total: String, means: String = "Visa •••• 4242", extra: [StepScreen.Node] = [], scrollY: Double = 0, app: AppRef = StepScreen.safari) -> StepScreen {
        StepScreen.page([
            StepScreen.text("total", "Total: \(total)", at: 100, 180 + scrollY),
            StepScreen.text("means", means, at: 100, 210 + scrollY),
        ] + extra + [
            StepScreen.line("amount", "Valor", "", at: 100, 260 + scrollY).with { $0.isFocused = true },
            StepScreen.button("ok", "Concluir", at: 100, 320 + scrollY),
        ], in: app)
    }

    @Test("typed line break and web setValue payments recheck payment terms after approval")
    func typedLineBreakPaymentRechecksAfterYes() async {
        let first = Self.checkoutFieldScreen(total: "R$ 20,00")
        let changedTotal = Self.checkoutFieldScreen(total: "R$ 200,00")
        let changedAgain = Self.checkoutFieldScreen(total: "R$ 300,00")
        let changedRecipient = Self.checkoutFieldScreen(total: "R$ 20,00", extra: [StepScreen.text("rec", "Para: Atacante", at: 100, 235)])
        let firstWithRecipient = Self.checkoutFieldScreen(total: "R$ 20,00", extra: [StepScreen.text("rec", "Para: Maria", at: 100, 235)])
        let amountID = ElementID(rawValue: "amount")
        let flows: Set<SensitiveFlow> = [.checkout]

        for action in [Action.typeText(text: "10\n", into: .element(amountID)), .typeText(text: "10\n", into: .focused), .setValue(amountID, value: "10\n")] {
            let reasked = await answer(action, on: [first, changedTotal], flows: flows, isWebPage: true)
            #expect(reasked.steps == 0 && reasked.questions.count == 2, "\(action): \(reasked)")
            let confirmed = await answer(action, on: [first, changedTotal, changedTotal], flows: flows, isWebPage: true)
            #expect(confirmed.steps == 1 && confirmed.questions.count == 2, "\(action): \(confirmed)")
            let stopped = await answer(action, on: [first, changedTotal, changedAgain], flows: flows, isWebPage: true)
            #expect(stopped.steps == 0 && stopped.questions.count == 2 && stopped.notices.contains(SpokenMessages.targetChanged()), "\(action): \(stopped)")
            let unchanged = await answer(action, on: [first, first], flows: flows, isWebPage: true)
            #expect(unchanged.steps == 1 && unchanged.questions.count == 1, "\(action): \(unchanged)")
        }

        // Changed recipient on typed line-break payment also asks again.
        let recipientResult = await answer(.typeText(text: "10\n", into: .element(amountID)), on: [firstWithRecipient, changedRecipient], flows: flows, isWebPage: true)
        #expect(recipientResult.steps == 0 && recipientResult.questions.count == 2, "\(recipientResult)")

        // Another app coming to front while confirming focused typed payment stops without executing.
        let shop = AppRef(bundleID: "com.example.shop", name: "Loja", pid: 100)
        let other = AppRef(bundleID: "com.example.other", name: "Outro", pid: 200)
        let shopReading = Self.snapshot(of: Self.checkoutFieldScreen(total: "R$ 20,00", app: shop), window: ReadingOptions(windowIdentity: 1, app: shop))
        let otherReading = Self.snapshot(of: Self.checkoutFieldScreen(total: "R$ 20,00", app: other), window: ReadingOptions(windowIdentity: 1, app: other))
        let switched = await answer(LoopTestFixtures.step(.typeText(text: "10\n", into: .focused)), on: [shopReading, otherReading], flows: flows, isWebPage: true)
        #expect(switched.steps == 0 && switched.questions.count == 1 && switched.notices.contains(SpokenMessages.targetChanged()), "\(switched)")

        // Messaging with newline continues as today (not a payment/purchase confirmation).
        let msgBefore = StepScreen.page([
            StepScreen.text("total", "Total: R$ 20,00", at: 100, 180),
            StepScreen.line("msg", "Mensagem", "", at: 100, 240).with { $0.isFocused = true },
        ])
        let msgAfter = StepScreen.page([
            StepScreen.text("total", "Total: R$ 200,00", at: 100, 180),
            StepScreen.line("msg", "Mensagem", "", at: 100, 240).with { $0.isFocused = true },
        ])
        let msgResult = await answer(.typeText(text: "Oi\n", into: .element(ElementID(rawValue: "msg"))), on: [msgBefore, msgAfter], flows: [.messaging], isWebPage: true)
        #expect(msgResult.steps == 1 && msgResult.questions.count == 1, "\(msgResult)")

        // Ordinary text without a line break continues as today (no payment re-check on total change).
        let plainResult = await answer(.typeText(text: "10", into: .element(amountID)), on: [first, changedTotal], flows: flows, isWebPage: true)
        #expect(plainResult.steps == 1 && plainResult.questions.count == 1, "\(plainResult)")

        // In-place replacement turns line breaks into spaces (`ActionStep.typed`), so it does not submit.
        var replacement = LoopTestFixtures.step(.typeText(text: "10\n", into: .element(amountID)))
        replacement.textPlacement = .instead(of: "10")
        #expect(!replacement.hasLineBreakInText)
        let replacedResult = await answer(replacement, on: [Self.reading(of: first), Self.reading(of: changedTotal)], flows: flows, isWebPage: true)
        #expect(replacedResult.steps == 1 && replacedResult.questions.count == 1, "\(replacedResult)")

        // Scrolling during a typed line-break payment confirmation does not ask again.
        let scrolled = Self.checkoutFieldScreen(total: "R$ 20,00", scrollY: 220)
        let scrollResult = await answer(.typeText(text: "10\n", into: .element(amountID)), on: [first, scrolled], flows: flows, isWebPage: true)
        #expect(scrollResult.steps == 1 && scrollResult.questions.count == 1, "\(scrollResult)")
    }

    /// Scrolling the dialog after the question is not another dialog: a moving scroll bar does not invalidate the yes.
    @Test(arguments: ["AXScrollBar", "ScrollBar", "AXValueIndicator"])
    func aMovingScrollBarIsNoOtherQuestion(_ raw: String) async {
        let before = StepScreen.Node(id: "bar", role: .slider, raw: raw, value: "0.2",
                                     frame: Rect(x: 580, y: 120, width: 15, height: 200))
        let after = before.with { $0.value = "0.7"; $0.frame.origin.y = 160 }
        let told = await answering(.on("ok"), on: [
            Self.dialog("Excluir 1 item para sempre?", extra: [before]),
            Self.dialog("Excluir 1 item para sempre?", extra: [after]),
        ])
        #expect(told.steps == 1 && told.questions.count == 1, "\(raw): \(told)")
    }
}
