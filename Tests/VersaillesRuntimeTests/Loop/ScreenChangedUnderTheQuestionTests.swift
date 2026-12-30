import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// The question draws the message and whom it is for, and going to another conversation does not take it back. A yes said after that
/// was for what was drawn. The real gate and coordinator, over an invented screen.
@Suite("A yes is for what the question showed", .timeLimit(.minutes(5)))
struct ScreenChangedUnderTheQuestionTests {
    private struct SilentMac: MediaPlaybackProbing {
        func isAudioPlaying() async -> Bool? { false }
        func isAnySoundPlaying() async -> Bool? { false }
        func isInACall() async -> Bool? { false }
    }

    private struct Enrichment: StepGateContextEnrichmentProvider {
        func enrichment(for step: ActionStep, snapshot: AccessibilitySnapshot?) async -> StepGateContextEnrichment {
            StepGateContextEnrichment(sensitiveFlows: [.messaging])
        }
    }

    /// The conversation with `name`, with `written` in its box, `others` in the list of conversations, and `notice` over the button.
    private static func conversation(with name: String, _ written: String, in box: String = "box", others: [String] = [], notice: String? = nil) -> StepScreen {
        func chat(_ index: Int, _ name: String, isSelected: Bool) -> StepScreen.Node {
            StepScreen.group("chat\(index)", "AXCell", []).with { ($0.name, $0.isSelected) = (name, isSelected) }
        }
        let chats = [chat(0, "\(name), Oi", isSelected: true)] + others.enumerated().map { chat($0.offset + 1, $0.element, isSelected: false) }
        return StepScreen(app: StepScreen.messages, title: name, nodes: [
            StepScreen.group("chats", "AXList", chats), StepScreen.box(box, "Mensagem", written, at: 320, 600).with { $0.isFocused = true },
            StepScreen.button("go", "Enviar", at: 640, 600),
        ] + (notice.map { [StepScreen.text("notice", $0, at: 400, 570)] } ?? []), flows: [.messaging])
    }

    private static func reading(of screen: StepScreen) -> ObservationUpdate {
        let snapshot = screen.snapshot
        return ObservationUpdate(snapshot: snapshot, generation: 1, metadata: ObservationMetadata(
            focusedApp: screen.app, elementOwners: Dictionary(uniqueKeysWithValues: snapshot.elements.map { ($0.id, screen.app) }),
            containsScreenReadText: true))
    }

    /// How many steps are done by a yes to the question asked on `first`, given with `now` on the screen, and how many questions there were.
    /// `isWatched`: whether the question is about something that is asked again after the yes.
    private func stepsDone(
        _ action: Action, askedOn first: StepScreen, answeredOn now: StepScreen, isWatched: Bool = true
    ) async -> (steps: Int, questions: Int) {
        let executor = FakeStepExecutor(), overlay = LoopFakeOverlay(confirmationBehavior: .hang), time = ManualTimeSource()
        let front = PortableLock(initialState: Self.reading(of: first)), hasEnded = PortableLock(initialState: false)
        let observer = FakeObserver(snapshot: first.snapshot, reobserveHandler: { _, _ in front.withLock { $0 } })
        await observer.setObservation(Self.reading(of: first))
        await observer.answerFields()
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: FakeTurnRouter { _, _ in .planner(stream: makePlannedStream([.action(LoopTestFixtures.step(action)), .control(.done)])) },
                gate: SafetyStepGate.forTests(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor, observer: observer,
                voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(), gateContextEnrichmentProvider: Enrichment(),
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
        #expect(await waitUntil {
            guard await !overlay.confirmationRequests.isEmpty else { return false }
            return await !observer.fieldsWatched.isEmpty || !isWatched
        }, "it asks, and keeps what it asked about")
        if let question = await overlay.confirmationRequests.first {
            front.withLock { $0 = Self.reading(of: now) }
            await observer.setObservation(Self.reading(of: now))
            await coordinator.resolveConfirmation(id: question.id, approved: true)
            // It does the step, asks about what is there now, or gives up.
            #expect(await waitUntil {
                if await !executor.executedSteps.isEmpty { return true }
                if await overlay.confirmationRequests.count > 1 { return true }
                return hasEnded.withLock { $0 }
            })
        }
        let done = (await executor.executedSteps.count, await overlay.confirmationRequests.count)
        await coordinator.stop()
        await turn.value
        #expect(await observer.fieldsWatched.isEmpty != isWatched)
        return done
    }

    private static let sending = [Action.pressing("return"), .on("go")]

    @Test("another conversation, or another text in the same one, is not what the yes was for", arguments: [
        ("Davi Rocha", "Ainda estou escrevendo"), ("Davi Rocha", "Já chego"), ("Ana Luz", "Já chego, e levo o bolo"),
    ])
    func somethingElseIsThere(name: String, written: String) async {
        let asked = Self.conversation(with: "Ana Luz", "Já chego")
        for action in Self.sending {
            #expect(await stepsDone(action, askedOn: asked, answeredOn: Self.conversation(with: name, written)).steps == 0, "\(action)")
        }
    }

    /// A message that also costs something is still a message.
    @Test("the question about what a message costs is about that message too")
    func aMessageThatCosts() async {
        func costly(_ name: String, _ written: String) -> StepScreen { Self.conversation(with: name, written, notice: "Você será cobrado agora.") }
        let asked = costly("Ana Luz", "Já chego")
        for action in Self.sending {
            for now in [costly("Davi Rocha", "Já chego"), costly("Ana Luz", "Já chego, e levo o bolo")] { #expect(await stepsDone(action, askedOn: asked, answeredOn: now).steps == 0, "\(action)") }
            #expect(await stepsDone(action, askedOn: asked, answeredOn: asked) == (1, 1), "\(action)")
        }
    }

    /// What arrives in another conversation meanwhile is nothing of the message.
    @Test("the same message goes", arguments: [[], ["Caio Prado, Bom dia"]])
    func theSameMessageGoes(others: [String]) async {
        let asked = Self.conversation(with: "Ana Luz", "Já chego")
        for action in Self.sending {
            #expect(await stepsDone(action, askedOn: asked, answeredOn: Self.conversation(with: "Ana Luz", "Já chego", others: others)) == (1, 1), "\(action)")
        }
    }

    /// Pages draw their boxes anew all the time, and a yes to the same words is not asked for twice.
    @Test("the same message in a box drawn anew goes with one yes")
    func aNewBox() async {
        let asked = Self.conversation(with: "Ana Luz", "Já chego"), now = Self.conversation(with: "Ana Luz", "Já chego", in: "another")
        #expect(await stepsDone(.pressing("return"), askedOn: asked, answeredOn: now) == (1, 1))
    }

    @Test("a question that is not about sending looks at no field")
    func anotherQuestion() async {
        let asked = Self.conversation(with: "Ana Luz", "Já chego"), now = Self.conversation(with: "Ana Luz", "Já chego, e levo o bolo")
        #expect(await stepsDone(.pressing("cmd+w"), askedOn: asked, answeredOn: now, isWatched: false) == (1, 1))
    }

    /// A heavier evaluation, or another attachment or extra field, is not what the first yes covered.
    private func escalatedRun(escalate: Bool) async -> (questions: Int, evaluations: Int, steps: Int) {
        let time = ManualTimeSource()
        let first = Self.conversation(with: "Ana Luz", "Já chego")
        let second = Self.conversation(with: "Ana Luz", "Já chego").with { $0.title = "Ana Luz — nova mensagem" }
        let firstRead = Self.reading(of: first), secondRead = Self.reading(of: second)
        let executor = FakeStepExecutor(), overlay = LoopFakeOverlay(confirmationBehavior: .hang)
        let observer = FakeObserver(snapshot: first.snapshot, reobserveHandler: { _, _ in secondRead })
        await observer.setObservation(firstRead)
        await observer.answerFields()
        let count = PortableLock(initialState: 0)
        let gate = FakeStepGate { step, _ in
            let n = count.withLock { $0 += 1; return $0 }
            let summary = "Enviar “Já chego” para Ana Luz?"
            let first = SafetyEvaluation(verdict: .confirm, risk: .medium, reasons: [.send], summary: summary,
                                         requiresPhysicalConfirmation: false, voiceConfirmationAllowed: true, sessionRememberAllowed: false)
            let second = escalate
                ? SafetyEvaluation(verdict: .confirm, risk: .high, reasons: [.send, .injectionObserved], summary: summary,
                                   requiresPhysicalConfirmation: true, voiceConfirmationAllowed: false, sessionRememberAllowed: false)
                : first
            let evaluation = n == 1 ? first : second
            let request = ConfirmationRequest(id: UUID(), summary: summary, risk: evaluation.risk, step: step, expiresAt: Date().addingTimeInterval(600))
            return .confirm(request: request, evaluation: evaluation, voiceConfirmationAllowed: evaluation.voiceConfirmationAllowed)
        }
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: FakeTurnRouter { _, _ in .planner(stream: makePlannedStream([.action(LoopTestFixtures.step(.pressing("return"))), .control(.done)])) },
                gate: gate, executor: executor, observer: observer, voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                gateContextEnrichmentProvider: Enrichment(), mediaPlayback: SilentMac()),
            configuration: SessionCoordinatorConfiguration(), timeSource: time.source)
        var said = LoopTestFixtures.transcript("envia a mensagem")
        said.origin = .wakePhrase
        said.soundWhileSaid = false
        let turn = Task { await coordinator.runTurn(transcript: said) }
        #expect(await waitUntil {
            guard await overlay.confirmationRequests.count >= 1 else { return false }
            return await !observer.fieldsWatched.isEmpty
        })
        await observer.setSnapshot(second.snapshot)
        if let id = await overlay.confirmationRequests.first?.id { await coordinator.resolveConfirmation(id: id, approved: true) }
        _ = await waitUntil {
            if await overlay.confirmationRequests.count >= 2 { return true }
            if await !executor.executedSteps.isEmpty { return true }
            if await coordinator.state == .idle { return true }
            return false
        }
        let observed = (await overlay.confirmationRequests.count, count.withLock { $0 }, await executor.executedSteps.count)
        await coordinator.stop()
        await turn.value
        return observed
    }

    @Test("an evaluation heavier than the one answered asks again")
    func heavierEvaluationAsksAgain() async {
        let bug = await escalatedRun(escalate: true)
        let control = await escalatedRun(escalate: false)
        #expect(control == (1, 2, 1), "\(control)")
        #expect(bug == (2, 2, 0), "\(bug)")
    }

    private static func withExtras(attachment name: String? = nil, note: String? = nil) -> StepScreen {
        var kids = Self.conversation(with: "Ana Luz", "Já chego").nodes
        if let name {
            kids.append(StepScreen.group("file", "AXGroup", frame: Rect(x: 320, y: 550, width: 300, height: 30), [
                StepScreen.text("filename", name, at: 330, 555), StepScreen.button("remove", "Remover anexo", at: 560, 555),
            ]))
        }
        if let note { kids.append(StepScreen.line("note", "Nota", note, at: 650, 550)) }
        return StepScreen(app: StepScreen.messages, title: "Ana Luz", nodes: kids, flows: [.messaging])
    }

    @Test("swapping an attachment or an extra field asks again")
    func swappedExtrasAskAgain() async {
        let attachment = await stepsDone(.pressing("return"), askedOn: Self.withExtras(attachment: "contrato.pdf"), answeredOn: Self.withExtras(attachment: "foto.png"))
        #expect(attachment.steps == 0 && attachment.questions == 2, "\(attachment)")
        let note = await stepsDone(.pressing("return"), askedOn: Self.withExtras(note: "primeiro"), answeredOn: Self.withExtras(note: "segundo"))
        #expect(note.steps == 0 && note.questions == 2, "\(note)")
        // Control: the same attachment and note still take one yes.
        let same = await stepsDone(.pressing("return"), askedOn: Self.withExtras(attachment: "contrato.pdf", note: "primeiro"),
                                   answeredOn: Self.withExtras(attachment: "contrato.pdf", note: "primeiro"))
        #expect(same.steps == 1 && same.questions == 1, "\(same)")
    }
}
