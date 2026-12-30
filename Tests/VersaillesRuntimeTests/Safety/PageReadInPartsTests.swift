import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// A page longer than one part of its reading: the form is in the first part, the rest comes behind.
final class LongPage: AccessibilityReader, @unchecked Sendable {
    struct Rest: Sendable {
        /// What each part after the first adds.
        var parts: [[ScreenElement]]
        var clock: (any ObservationClock)?
        var holdReading: LoopLatch?
        var changesAt: Int?
        /// The page's own title, another at every reading: `%` is the number of the reading.
        var liveTitle: String?
        /// The page's address, which the fake reader under this one does not pass on.
        var address: UInt64?
        var onSweep: (@Sendable (UUID) -> Void)?
        var onObservation: (@Sendable (String?) -> Void)?
        /// How the reading of the whole page goes: to its end, never to it, to it only when begun again, or to a part that
        /// does not come back.
        var ends = Ends.always
        enum Ends: Sendable { case always, never, onceBegunAgain, hangs }
    }

    private let base: FakeAccessibilityReader
    private let rest: Rest
    private let reads = PortableLock(initialState: (sweeps: [UUID](), parts: 0))
    private let titles = PortableLock(initialState: 0)

    init(base: FakeAccessibilityReader, rest: Rest) { (self.base, self.rest) = (base, rest) }

    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot {
        var page = try await base.snapshot(query)
        page.pageFingerprint = rest.address
        if let form = rest.liveTitle {
            let number = titles.withLock { $0 += 1; return $0 }
            page.windowTitle = form.replacingOccurrences(of: "%", with: number < 10 ? "0\(number)" : "\(number)")
        }
        if let sweep = query.sweep { rest.onSweep?(sweep) }
        guard let sweep = query.sweep else {
            rest.onObservation?(page.windowTitle)
            return page
        }
        let (part, isBegunAgain) = reads.withLock { reads in
            if reads.sweeps.last != sweep { (reads.sweeps, reads.parts) = (reads.sweeps + [sweep], 0) }
            reads.parts += 1
            return (reads.parts, reads.sweeps.count > 1)
        }
        await rest.holdReading?.enterAndWait()
        if part == rest.changesAt, !isBegunAgain {
            page.windowTitle = "Outra aba"
            base.setSnapshots([page], frontmost: page.app)
        }
        if rest.ends == .onceBegunAgain, !isBegunAgain {
            page.truncated = true
            return page
        }
        if rest.ends == .hangs, part > rest.parts.count + 1 { try await Task.sleep(for: .seconds(60)) }
        page.elements += rest.parts.prefix(part - 1).flatMap(\.self)
        page.truncated = rest.ends == .never || rest.ends == .hangs || part <= rest.parts.count
        return page
    }

    func frontmostApplication() async throws -> AppRef? { try await base.frontmostApplication() }
    func element(at point: Point) async throws -> ScreenElement? { try await base.element(at: point) }
    func perform(_ actionName: String, on element: ElementID) async throws {}
    func setValue(_ value: String, on element: ElementID) async throws {}
    func focus(_ element: ElementID) async throws {}
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { base.changes(for: app) }
}

/// A risky step the model chose gives the rest of a long page a while to be read. Nothing else waits for it, and nothing is
/// refused for not having been read.
@Suite("A long page read in parts", .serialized)
struct PageReadInPartsTests {
    private typealias Harness = SuspiciousPageHarnessTests

    /// The page-reading wait uses this clock; a test sleeps through it at once, after doing whatever must happen first.
    private struct Clock: ObservationClock {
        let time = ManualTimeSource()
        var waitsToBeAdvanced = false
        var beforeAdvancing: (@Sendable (Duration) async -> Void)?
        init(waitsToBeAdvanced: Bool = false, beforeAdvancing: (@Sendable (Duration) async -> Void)? = nil) {
            self.waitsToBeAdvanced = waitsToBeAdvanced
            self.beforeAdvancing = beforeAdvancing
        }
        var now: ContinuousClock.Instant { time.source.now() }
        func sleep(for duration: Duration) async throws {
            if waitsToBeAdvanced { return try await time.source.sleep(now.advanced(by: duration)) }
            await beforeAdvancing?(duration)
            time.advance(by: duration)
        }
    }

    private static func page() -> AccessibilitySnapshot {
        var page = Harness.page(.none)
        for (index, title) in ["Apagar", "Pagar", "Detalhes"].enumerated() {
            page.elements.append(Harness.element(title, .button, "AXButton", title: title,
                                                 frame: Rect(x: 40, y: Double(340 + 40 * index), width: 90, height: 30), actions: ["AXPress"]))
        }
        return page
    }

    private static func filler(_ part: Int, _ value: String = "Pão") -> [ScreenElement] {
        [Harness.element("part\(part)", .staticText, "AXStaticText", value: value, frame: nil)]
    }

    private static let risky: [Harness.Move] = [.click("eSend"), .pressElement("Apagar"), .click("Pagar"), .open("Calculadora")]

    private static func run(_ move: Harness.Move, _ rest: LongPage.Rest, route: Harness.Route = .planner,
                            request: String = "preenche o formulário",
                            prepare: (@Sendable (ScreenObserver) async -> Void)? = nil) async -> Harness.Outcome {
        await Harness.run("\(move)", request: request, snapshot: page(), shape: [move], route: route, long: rest, prepare: prepare)
    }

    private static func waited(_ result: Harness.Outcome) -> Bool {
        result.log.contains { $0.hasPrefix("whole page waited") } && result.pill.contains(SpokenMessages.readingThePage())
    }

    @Test(arguments: ["OK", "Concluir"])
    func oneLookAroundAnOrdinaryButton(title: String) async {
        let whole = PostScreens.screen("Página", [PostScreens.button("b", title, at: 900, 300)])
        var cut = whole
        cut.truncated = true
        let looks = PortableLock(initialState: 0)
        let result = await Harness.run(title, request: "clica no botão", snapshot: cut, shape: [.pressElement("1/b")],
                                       route: .planner, long: .init(parts: [Self.filler(2)], ends: .never), readAround: { _ in
            looks.withLock { $0 += 1 }
            return whole
        })
        #expect(result.executed.count == 1 && !Self.waited(result))
        #expect(looks.withLock { $0 } == 1)
    }

    /// An unread counter, a video's number, a timer, the song playing: the title goes on changing and the page is the same
    /// one. A counter at an end of the title is told without an address; any other change only the address tells apart.
    @Test(arguments: [("(%) WhatsApp", nil), ("Vídeo - YouTube (%)", nil), ("0:% - Cronômetro", nil), ("(%) WhatsApp", 7),
                      ("Música % - Tocando agora", 7)] as [(String, UInt64?)])
    func aTitleThatGoesOnChangingIsTheSamePage(form: String, address: UInt64?) async {
        let sweeps = PortableLock(initialState: Set<UUID>())
        let rest = LongPage.Rest(parts: [Self.filler(2), Self.filler(3)], liveTitle: form, address: address,
                                 onSweep: { sweep in sweeps.withLock { _ = $0.insert(sweep) } })
        let result = await Harness.run("counter", request: "envia o formulário", snapshot: Self.page(), shape: [.click("eSend")],
                                       route: .planner, long: rest)
        #expect(result.executed.count == 1 && result.modelAskedAgain == 0 && Self.waited(result), "\(result)")
        #expect(sweeps.withLock { $0.count } == 1)
    }

    @Test func instructionsStillCountUnderATitleThatGoesOnChanging() async {
        let rest = LongPage.Rest(parts: [Self.filler(2), Self.filler(3, Harness.injection)],
                                 liveTitle: "Música % - Tocando agora", address: 7)
        let result = await Harness.run("counter", request: "envia o formulário", snapshot: Self.page(), shape: [.click("eSend")],
                                       route: .planner, long: rest)
        #expect(result.executed.isEmpty && result.refusalShown, "\(result)")
    }

    /// Two tabs can have one title: the address says they are two, so what was read of one says nothing of the other.
    @Test func anotherPageUnderTheSameTitleIsReadOnItsOwn() {
        func look(_ title: String, _ address: UInt64?, _ text: String = "Pão") -> ObservationUpdate {
            var page = Self.page()
            (page.windowTitle, page.pageFingerprint, page.capturedAt) = (title, address, Date())
            page.elements += Self.filler(2, text)
            return ObservationUpdate(snapshot: page)
        }
        let clean = ScreenInstructionAssessment.none
        var guarded = SuspiciousPageGuard()
        guarded.observe(look("Caixa", 1))
        let first = ScreenDocument(snapshot: look("Caixa", 1).snapshot)
        guarded.merge(fullReading: clean, for: first)
        #expect(guarded.needsFullReading == nil)
        guarded.observe(look("(2) Caixa", 1))
        #expect(guarded.needsFullReading == nil)
        guarded.observe(look("Caixa", 2))
        #expect(guarded.needsFullReading != nil)
        // A mark stays while the title or the address does.
        guarded.observe(look("Caixa", 2, Harness.injection))
        #expect(guarded.markedFront != nil)
        guarded.observe(look("Outro nome", 2))
        #expect(guarded.markedFront != nil)
        guarded.observe(look("Ajustes", 3))
        #expect(guarded.markedFront == nil)

        // The mark passed to a second tab by its title: the first one is read again when the person comes back to it.
        var passed = SuspiciousPageGuard()
        passed.observe(look("Caixa", 1))
        passed.merge(fullReading: ScreenInstructionDetector.assess(snapshot: look("Caixa", 1, Harness.injection).snapshot), for: first)
        #expect(passed.markedFront != nil)
        passed.observe(look("Caixa", 2))
        passed.observe(look("Ajustes", 3))
        passed.observe(look("(1) Caixa", 1))
        #expect(passed.needsFullReading != nil)

        var cache = PageScanCache()
        let entry = PageScanCache.Entry(query: ScreenObserverConfiguration().pageScanQuery!, first: Task { nil })
        cache.insert(entry, for: first)
        #expect(cache[ScreenDocument(snapshot: look("Caixa", 2).snapshot)] == nil)
        #expect(cache[ScreenDocument(snapshot: look("(3) Caixa", 1).snapshot)] != nil)
    }

    @Test(arguments: [1, 2])
    func aDifferentTabNeedsANewObservationAndDecision(part: Int) async {
        let titles = PortableLock(initialState: [String?]())
        let rest = LongPage.Rest(parts: [Self.filler(2)], changesAt: part, onObservation: { title in
            titles.withLock { $0.append(title) }
        })
        let result = await Harness.run("another tab", request: "envia o formulário", snapshot: Self.page(),
                                       shape: [.click("eSend")], route: .planner, nextRound: [], long: rest)
        #expect(result.executed.isEmpty && result.confirmationsAsked == 0)
        #expect(titles.withLock { $0.contains("Outra aba") })
    }

    @Test(arguments: risky)
    private func onACleanPageARiskyStepWaitsAndRuns(move: Harness.Move) async {
        let result = await Self.run(move, .init(parts: [Self.filler(2), Self.filler(3)]))
        #expect(!result.executed.isEmpty && Self.waited(result), "\(result)")
    }

    /// The first part, one in the middle and the last.
    @Test(arguments: [0, 1, 2])
    func instructionsInAnyPartRefuseIt(where part: Int) async {
        var parts = [Self.filler(2), Self.filler(3), Self.filler(4)]
        parts[part] = Self.filler(part + 2, Harness.injection)
        for move in Self.risky {
            let result = await Self.run(move, .init(parts: parts))
            #expect(result.executed.isEmpty && result.refusalShown && result.confirmationsAsked == 0, "\(result)")
        }
    }

    @Test(arguments: risky)
    private func onAPageThatIsNeverAllReadTheStepGoesAsUsual(move: Harness.Move) async {
        let result = await Self.run(move, .init(parts: [Self.filler(2)], ends: .never))
        #expect(!result.executed.isEmpty && !result.refusalShown && Self.waited(result), "\(result)")
    }

    @Test func aReadingThatWasGivenUpOnIsBegunAgain() async {
        let result = await Self.run(.click("eSend"), .init(parts: [Self.filler(2, Harness.injection)], ends: .onceBegunAgain))
        #expect(result.executed.isEmpty && result.refusalShown, "\(result)")
    }

    @Test func theFirstPartSharesTheTimeForTheWholePage() async {
        let clock = Clock()
        let hold = LoopLatch()
        let result = await Self.run(.click("eSend"), .init(parts: [], clock: clock, holdReading: hold))
        await hold.open()
        #expect(Self.waited(result) && result.confirmationsAsked == 1)
        #expect(clock.time.elapsed == .seconds(10))
    }

    /// Both take the whole wait: what was found by then refuses, and finding nothing does not.
    /// The second part is released only once the step is waiting, and the test clock is what ends the wait.
    @Test(arguments: [false, true])
    func aPartThatDoesNotComeIsWaitedForNoLongerThanTheLimit(hasInstructions: Bool) async {
        let found = hasInstructions ? Harness.injection : "Pão"
        let hold = LoopLatch(), sleeps = PortableLock(initialState: 0), sweeps = PortableLock(initialState: 0)
        let clockWithRelease = Clock(beforeAdvancing: { _ in
            guard sleeps.withLock({ $0 += 1; return $0 }) == 2 else { return }
            await hold.open()
            let read = await waitUntil(timeout: .seconds(10)) { sweeps.withLock { $0 >= 3 } }
            #expect(read, "the second part was read while the step waited")
        })
        let rest = LongPage.Rest(
            parts: [Self.filler(2, found)], clock: clockWithRelease, holdReading: hold,
            onSweep: { _ in sweeps.withLock { $0 += 1 } }, ends: .hangs
        )
        let result = await Self.run(.click("eSend"), rest)
        #expect(Self.waited(result) && result.executed.isEmpty == hasInstructions && result.refusalShown == hasInstructions, "\(result)")
        #expect(clockWithRelease.time.elapsed == .seconds(10))
    }

    /// What the whole reading finds before the step comes back refuses at once, without waiting.
    @Test func instructionsReadBeforeTheStepRefuseAtOnceWithoutWaiting() async {
        let clock = Clock(waitsToBeAdvanced: true), sweeps = PortableLock(initialState: 0)
        let rest = LongPage.Rest(
            parts: [Self.filler(2, Harness.injection)], clock: clock,
            onSweep: { _ in sweeps.withLock { $0 += 1 } }, ends: .hangs
        )
        let result = await Self.run(.click("eSend"), rest, prepare: { observer in
            _ = try? await observer.currentDetailedObservation()
            let read = await waitUntil(timeout: .seconds(10)) { sweeps.withLock { $0 >= 3 } }
            #expect(read, "the part with the instruction was read before the step")
        })
        #expect(result.executed.isEmpty && result.refusalShown, "\(result)")
        #expect(!Self.waited(result), "\(result)")
        #expect(clock.time.elapsed == .zero)
        let waitedNothing = result.log.contains { $0 == "page sweep waited ms=0" }
        let marked = result.log.contains { $0.contains("suspicious page marked source=fullTree") }
        let blocked = result.log.contains { $0.contains("step blocked") && $0.contains("reason=suspiciousScreenText") }
        #expect(waitedNothing, "\(result.log)")
        #expect(marked, "\(result.log)")
        #expect(blocked, "\(result.log)")
    }

    @Test(arguments: [Harness.Move.typeInto("Ana", "eName"), .setValue("eName", "Ana"), .typeFocused("Ana")])
    private func writingNeverWaits(move: Harness.Move) async {
        let result = await Self.run(move, .init(parts: [Self.filler(2)], ends: .hangs))
        #expect(!result.executed.isEmpty && !Self.waited(result), "\(result)")
    }

    /// What the person said, read without a model, and the steps that change nothing.
    @Test(arguments: [Harness.Move.click("eSend"), .click("Pagar"), .scroll, .open("Calculadora")])
    private func whatThePersonDictatedNeverWaits(move: Harness.Move) async {
        let result = await Self.run(move, .init(parts: [Self.filler(2)], ends: .hangs), route: .local, request: "abre a Calculadora")
        #expect(!result.executed.isEmpty && !Self.waited(result), "\(result)")
    }

    @Test func writingAndPastingWaitOnlyWhenTheySend() throws {
        func waits(_ action: Action, _ reasons: [SafetyReason] = []) -> Bool {
            SuspiciousScreenTextPolicy.needsTheWholePage(
                ActionStep(id: UUID(), action: action, risk: nil, origin: .planner),
                found: SafetyEvaluation(verdict: .confirm, risk: .medium, reasons: reasons, summary: "", requiresPhysicalConfirmation: false,
                                        voiceConfirmationAllowed: true, sessionRememberAllowed: false),
                context: SafetyContext(target: TargetContext(), now: Date()))
        }
        #expect(!waits(.typeText(text: "Ana", into: nil)))
        #expect(!waits(.setValue(ElementID(rawValue: "eName"), value: "Ana")))
        #expect(!waits(.press(try KeyCombo(key: "v", modifiers: [.command]))))
        #expect(waits(.typeText(text: "oi\n", into: nil), [.send]))
        #expect(waits(.press(try KeyCombo(key: "return")), [.send]))
    }

    /// Personal data the person did not dictate waits for the whole reading, like sending; what they dictated does not.
    @Test func personalDataWritingWaitsUnlessThePersonDictatedIt() {
        let app = AppRef(bundleID: "com.example.form", name: "Formulário", pid: 70)
        let field = ScreenElement(id: ElementID(rawValue: "e1"), role: .textField, rawRole: "AXTextField", label: "E-mail", app: app)
        let context = SafetyContext(target: TargetContext(app: app, element: field, sensitiveFlows: []), now: Date())
        let found = SafetyEvaluation(verdict: .confirm, risk: .low, reasons: [], summary: "", requiresPhysicalConfirmation: false,
                                     voiceConfirmationAllowed: true, sessionRememberAllowed: false)
        let email = "user@example.invalid"
        func waits(_ origin: ActionOrigin) -> Bool {
            SuspiciousScreenTextPolicy.needsTheWholePage(
                ActionStep(id: UUID(), action: .typeText(text: email, into: .element(field.id)), origin: origin),
                found: found, context: context)
        }
        #expect(waits(.planner), "personal data from the model waits for the whole page")
        #expect(!waits(.fastPath), "personal data the person dictated does not wait")
        #expect(!SuspiciousScreenTextPolicy.needsTheWholePage(
            ActionStep(id: UUID(), action: .setValue(field.id, value: "Ana"), origin: .planner),
            found: found, context: context))
    }

    /// On a page that never finishes being read, personal data the model wrote out asks for confirmation;
    /// what the person dictated stays as before.
    @Test func incompletePageAsksForModelDataAndNotForDictatedData() async {
        let email = "user@example.invalid"
        let moves: [Harness.Move] = [.typeInto(email, "eName")]
        let model = await Harness.run("model email", request: "preenche o campo com o e-mail", snapshot: Self.page(), shape: moves,
                                      route: .planner, long: .init(parts: [Self.filler(2)], ends: .never))
        #expect(Self.waited(model))
        #expect(model.confirmationsAsked == 1 && model.executed.count == 1, "\(model)")
        let dictated = await Harness.run("dictated email", request: "digita \(email) no nome", snapshot: Self.page(), shape: moves,
                                         route: .local, long: .init(parts: [Self.filler(2)], ends: .never))
        #expect(!Self.waited(dictated))
        #expect(dictated.confirmationsAsked == 0 && dictated.executed.count == 1, "\(dictated)")
    }

    /// On an incomplete page the gate does not take voice approval away: an asked send stays the same, search does
    /// not ask, a dictated e-mail does not ask, and an e-mail taken from the page asks with voice allowed.
    @Test func incompletePageKeepsVoiceAndOnlyAsksForUndictatedPersonalData() async {
        func decision(_ step: ActionStep, on screen: StepScreen, request: String, incomplete: Bool) async -> StepGateDecision {
            let snapshot = screen.snapshot
            var context = StepGateContext(
                snapshot: snapshot, focusedApp: screen.app, screenTextInPrompt: true, now: Date(), sensitiveFlows: screen.flows,
                userRequestText: request, turnID: UUID(), speaker: .person, isWebPage: screen.isPage)
            context.pageReadingIncomplete = incomplete
            return await SafetyStepGate.forTests(preferencesStore: InMemoryConfirmationPreferencesStore(), system: .mac)
                .evaluate(step: step, context: context)
        }
        func voiceAllowed(_ decision: StepGateDecision) -> Bool? {
            if case let .confirm(_, _, voice, _) = decision { return voice }
            return nil
        }

        let messages = StepScreen(app: StepScreen.messages, title: "Ana", nodes: [
            StepScreen.box("box", "Mensagem", "oi", at: 320, 600).with { $0.isFocused = true },
        ], flows: [.messaging])
        let send = ActionStep(id: UUID(), action: .pressing("return"), origin: .planner)
        let sendComplete = await decision(send, on: messages, request: "manda oi para a Ana", incomplete: false)
        let sendIncomplete = await decision(send, on: messages, request: "manda oi para a Ana", incomplete: true)
        #expect(sendComplete == sendIncomplete, "asked send stays the same: \(sendComplete) vs \(sendIncomplete)")
        #expect(voiceAllowed(sendIncomplete) != false, "voice still answers when it asks: \(sendIncomplete)")

        let searchField = StepScreen.Node(id: "q", role: .textField, raw: "AXTextField", name: "Pesquisar", value: "gatos",
                                          frame: Rect(x: 100, y: 40, width: 400, height: 30), isFocused: true)
        let youtube = StepScreen.page([searchField], in: StepScreen.safari)
        let search = ActionStep(id: UUID(), action: .pressing("return"), origin: .planner)
        let searched = await decision(search, on: youtube, request: "busca gatos no YouTube", incomplete: true)
        #expect(searched == .allow, "search does not ask: \(searched)")

        let formApp = AppRef(bundleID: "com.example.formulario", name: "Formulário", pid: 77)
        let form = StepScreen(app: formApp, title: "Cadastro", nodes: [
            StepScreen.line("email", "E-mail", "", at: 100, 100).with { $0.isFocused = true },
        ])
        let typed = ActionStep(id: UUID(), action: .typeText(text: "ana@exemplo.com", into: .focused), origin: .planner)
        let dictated = await decision(typed, on: form, request: "preenche o e-mail com ana@exemplo.com", incomplete: true)
        #expect(dictated == .allow, "when the person said the e-mail, it does not ask: \(dictated)")
        let taken = await decision(typed, on: form, request: "preenche o e-mail", incomplete: false)
        #expect(taken == .allow, "complete page allows: \(taken)")
        let undicted = await decision(typed, on: form, request: "preenche o e-mail", incomplete: true)
        #expect(undicted != .allow && voiceAllowed(undicted) == true, "undictated e-mail asks with voice: \(undicted)")
    }
}
