import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

private let editor = AppRef(bundleID: "com.example.editor", name: "Exemplo", pid: 7)

/// A screen that something of the system may cover at any moment.
private final class CoveredScreen: ScreenSource, @unchecked Sendable {
    private let lock = NSLock()
    private var reason: ScreenOutOfReach?
    init(_ reason: ScreenOutOfReach? = nil) { self.reason = reason }

    func cover(_ reason: ScreenOutOfReach) { lock.withLock { self.reason = reason } }
    var outOfReach: ScreenOutOfReach? { lock.withLock { reason } }

    func displays() async throws -> [DisplayInfo] { [] }
    func capture(_ config: CaptureConfiguration) async throws -> ScreenFrame { throw VersaillesError.unsupported("no picture") }
    func frames(_ config: CaptureConfiguration) -> AsyncThrowingStream<ScreenFrame, Error> { AsyncThrowingStream { $0.finish() } }
    func setActivity(_ level: CaptureActivity) async {}
}

/// Hands that Windows takes away: it either says so beforehand, or refuses the click as it goes out.
private final class TakenHands: InputDriver, @unchecked Sendable {
    let outOfReach: ScreenOutOfReach?
    private let refusal: ScreenOutOfReach?
    private let lock = NSLock()
    private var tried = 0
    init(says: ScreenOutOfReach? = nil, refuses: ScreenOutOfReach? = nil) { (outOfReach, refusal) = (says, refuses) }

    var attempts: Int { lock.withLock { tried } }
    var userActivity: AsyncStream<UserInputEvent> { AsyncStream { $0.finish() } }
    func execute(_ primitive: InputPrimitive) async throws {
        lock.withLock { tried += 1 }
        if let refusal { throw refusal }
    }
}

@Suite("A screen that nobody can see", .timeLimit(.minutes(5)))
struct ScreenOutOfReachTests {
    private struct Bench {
        let screen: CoveredScreen
        let router: FakeTurnRouter
        let executor: FakeStepExecutor
        let voice = FakeVoiceIO()
        let overlay = LoopFakeOverlay()
        let coordinator: SessionCoordinator

        /// `steps` are what the request does. The last of them, once done, covers the screen with `then`.
        init(_ screen: CoveredScreen, steps: Int = 1, then: ScreenOutOfReach? = nil) throws {
            self.screen = screen
            let keys = try (0..<steps).map { LoopTestFixtures.step(.press(try KeyCombo(key: "\($0)")), origin: .fastPath) }
            router = FakeTurnRouter { _, _ in .local(steps: keys, spokenReply: nil) }
            executor = FakeStepExecutor { step in
                if let then { screen.cover(then) }
                return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            }
            let field = ScreenElement(
                id: ElementID(rawValue: "e2"), role: .textField, rawRole: "AXTextField", title: "Assunto",
                frame: Rect(origin: Point(x: 100, y: 120), size: Size(width: 240, height: 28)),
                isEnabled: true, isFocused: true, isSelected: false, actions: ["AXConfirm"], depth: 1, app: editor)
            let page = AccessibilitySnapshot(app: editor, windowTitle: "Contrato", elements: [field], capturedAt: Date(),
                                             focusedElement: field.id)
            var configuration = ScreenObserverConfiguration(settleTimeout: .milliseconds(1), ownProcessID: -1)
            configuration.pageScanQuery = nil
            let observer = ScreenObserver(accessibilityReader: FakeAccessibilityReader(snapshots: [page], frontmost: editor),
                                          screenSource: screen, configuration: configuration)
            coordinator = SessionCoordinator(dependencies: .init(
                router: router, gate: FakeStepGate { _, _ in .allow }, executor: executor, observer: observer, voice: voice,
                overlay: overlay, journal: ActionJournal(), eventBus: EventBus()))
        }

        func shown() async -> [String] { await overlay.states.compactMap(\.1) }
    }

    /// Reading on would give the model the windows behind the lock, and a picture of nothing.
    @Test(arguments: ScreenOutOfReach.allCases)
    func theRequestEndsWithTheReason(_ reason: ScreenOutOfReach) async throws {
        let bench = try Bench(CoveredScreen(reason))
        await bench.coordinator.runTurn(transcript: LoopTestFixtures.transcript("aperta a tecla"))
        #expect(await bench.router.routedContexts.isEmpty)
        #expect(await bench.executor.executedSteps.isEmpty)
        #expect(await bench.shown().contains(reason.message()))
        #expect(await bench.voice.spokenTexts == [reason.message()])
        await bench.coordinator.stop()
    }

    /// The installer was opened, and Windows asks whether it may change the computer: the next step would go nowhere.
    @Test func aPermissionWindowInTheMiddleEndsTheRequest() async throws {
        let bench = try Bench(CoveredScreen(), steps: 2, then: .systemWindow)
        await bench.coordinator.runTurn(transcript: LoopTestFixtures.transcript("aperta as duas teclas"))
        #expect(await bench.executor.executedSteps.count == 1)
        #expect(await bench.shown().last == ScreenOutOfReach.systemWindow.message())
        #expect(await bench.voice.spokenTexts == [ScreenOutOfReach.systemWindow.message()])
        await bench.coordinator.stop()
    }

    /// Whoever locked the screen knows it: nothing is said to an empty room, neither in the middle nor at the end.
    @Test(arguments: [1, 2])
    func lockingTheScreenEndsTheRequestInSilence(steps: Int) async throws {
        let bench = try Bench(CoveredScreen(), steps: steps, then: .locked)
        await bench.coordinator.runTurn(transcript: LoopTestFixtures.transcript("bloqueia a tela"))
        // The reading behind the last step is over when the next request gets its own.
        await bench.coordinator.runTurn(transcript: LoopTestFixtures.transcript("aperta a tecla"))
        #expect(await bench.executor.executedSteps.count == 1)
        #expect(await bench.voice.spokenTexts == [ScreenOutOfReach.locked.message()], "only the request made with it locked")
        await bench.coordinator.stop()
    }

    /// The reading behind may find the screen clear again: the refusal alone ends the request, with its own words.
    @Test(arguments: ScreenOutOfReach.allCases)
    func aClickRefusedAsItGoesOutEndsTheRequest(_ reason: ScreenOutOfReach) async throws {
        let hands = TakenHands(refuses: reason)
        let done = try await click(hands, actions: [])
        #expect(hands.attempts == 1, "not tried again")
        #expect(done.performed.isEmpty)
        #expect(done.asked == [1, 0], "no other round of the model")
        #expect(done.shown == reason.message())
        #expect(done.spoken == (reason == .locked ? [] : [reason.message()]))
    }

    /// A press by accessibility goes through no key or mouse: the step is refused before it starts.
    @Test func nothingIsPressedWhileTheHandsAreTaken() async throws {
        let hands = TakenHands(says: .systemWindow)
        let done = try await click(hands, actions: ["AXPress"])
        #expect(hands.attempts == 0 && done.performed.isEmpty)
        #expect(done.asked == [1, 0])
        #expect(done.spoken == [ScreenOutOfReach.systemWindow.message()])
    }

    /// A yes given to a question behind a permission window could not be followed, and nobody sees the question.
    @Test(arguments: ScreenOutOfReach.allCases)
    func nothingIsAskedOfThePersonBehindTheScreen(_ reason: ScreenOutOfReach) async throws {
        let done = try await click(TakenHands(says: reason), actions: ["AXPress"], asksFirst: true)
        #expect(done.questions == 0 && done.performed.isEmpty)
        #expect(done.shown == reason.message())
        #expect(done.spoken == (reason == .locked ? [] : [reason.message()]))
    }

    /// The words were sent with nobody there: they are dropped, and "Thinking", shown as they were sent, is taken down.
    @Test func aDroppedRequestLeavesNothingOnTheScreen() async {
        let overlay = LoopFakeOverlay(), router = FakeTurnRouter { _, _ in .local(steps: [], spokenReply: nil) }
        let coordinator = SessionCoordinator(dependencies: .init(
            router: router, gate: FakeStepGate { _, _ in .allow },
            executor: FakeStepExecutor { ActionExecutionResult(step: $0, outcome: .success, duration: .zero) },
            observer: FakeObserver(), voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
            confirmPresent: { false }))
        await coordinator.runTurn(transcript: LoopTestFixtures.transcript("aperta a tecla"))
        #expect(await overlay.hideCount == 1)
        #expect(await router.routedContexts.isEmpty)
        await coordinator.stop()
    }

    /// `nil`: gone, with no lock that is known.
    @Test(arguments: ScreenOutOfReach.allCases.map(Optional.some) + [nil])
    func whatStopsWhenThePersonLeavesSaysWhy(_ reason: ScreenOutOfReach?) async {
        let overlay = LoopFakeOverlay()
        let coordinator = SessionCoordinator(dependencies: .init(
            router: FakeTurnRouter { _, _ in .local(steps: [], spokenReply: nil) }, gate: FakeStepGate { _, _ in .allow },
            executor: FakeStepExecutor { ActionExecutionResult(step: $0, outcome: .success, duration: .zero) },
            observer: FakeObserver(), voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus()))
        await coordinator.beginListening()
        await coordinator.interrupt(for: reason)
        #expect(await overlay.states.last { $0.0 == .interrupted }?.1 == (reason?.message() ?? ScreenOutOfReach.awayMessage()))
        await coordinator.stop()
    }

    /// A failure has no turn behind it, and stays as the state until the next request.
    @Test func aRequestDroppedAfterAFailureLeavesNothingOnTheScreen() async {
        let overlay = LoopFakeOverlay(), present = PortableLock(initialState: true)
        let coordinator = SessionCoordinator(dependencies: .init(
            router: FakeTurnRouter { _, _ in throw VersaillesError.unsupported("sem caminho") }, gate: FakeStepGate { _, _ in .allow },
            executor: FakeStepExecutor { ActionExecutionResult(step: $0, outcome: .success, duration: .zero) },
            observer: FakeObserver(), voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
            confirmPresent: { present.withLock { $0 } }))
        await coordinator.runTurn(transcript: LoopTestFixtures.transcript("aperta a tecla"))
        #expect(await coordinator.state == .error)
        let hidden = await overlay.hideCount
        present.withLock { $0 = false }
        await coordinator.runTurn(transcript: LoopTestFixtures.transcript("aperta de novo"))
        #expect(await overlay.hideCount == hidden + 1)
        await coordinator.stop()
    }

    enum Leaving: CaseIterable { case never, whileAsking, afterTheQuestion }

    /// The model asked before the person left: a "yes" on coming back takes nothing up again.
    @Test(arguments: Leaving.allCases)
    func theModelsQuestionDoesNotOutlastThePerson(_ leaving: Leaving) async {
        let rounds = PlannerCalls(answers: [[.control(.ask("Clico em Salvar?"))]]), recent = RecentRequest()
        let router = FakeTurnRouter(
            routeHandler: { transcript, context in
                if leaving == .whileAsking, rounds.calls.isEmpty { recent.conversation.personLeft() }
                return .planner(stream: rounds.next(transcript, context))
            },
            continueHandler: { transcript, context in rounds.next(transcript, context) })
        let coordinator = SessionCoordinator(dependencies: .init(
            router: router, gate: FakeStepGate { _, _ in .allow },
            executor: FakeStepExecutor { ActionExecutionResult(step: $0, outcome: .success, duration: .zero) },
            observer: FakeObserver(), voice: FakeVoiceIO(), overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus(),
            recentRequest: recent),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(1), reopenListeningOnAsk: false))
        await coordinator.runTurn(transcript: LoopTestFixtures.transcript("termina o documento"))
        if leaving == .afterTheQuestion { recent.conversation.personLeft() }
        await coordinator.runTurn(transcript: LoopTestFixtures.transcript("sim"))
        #expect(rounds.calls.contains { $0.note?.contains("Clico em Salvar?") == true } == (leaving == .never))
        await coordinator.stop()
    }

    /// One request that clicks a button, on a screen that reads as clear. `asksFirst`: the gate wants a yes for it.
    private func click(_ hands: TakenHands, actions: [String], asksFirst: Bool = false) async throws
        -> (performed: [RecordedAccessibilityAction], asked: [Int], shown: String?, spoken: [String], questions: Int) {
        let button = ScreenElement(
            id: ElementID(rawValue: "e2"), role: .button, rawRole: "AXButton", title: "Salvar",
            frame: Rect(origin: Point(x: 100, y: 120), size: Size(width: 80, height: 28)),
            isEnabled: true, isFocused: false, isSelected: false, actions: actions, depth: 1, app: editor)
        let page = AccessibilitySnapshot(app: editor, windowTitle: "Contrato", elements: [button], capturedAt: Date())
        let step = LoopTestFixtures.step(
            .click(target: .element(button.id), button: .left, count: 1), origin: .fastPath,
            provenance: StepProvenance(referencedElementIDs: [button.id], snapshotGeneration: 1))
        let router = FakeTurnRouter { _, _ in .local(steps: [step], spokenReply: nil) }
        let accessibility = FakeAccessibilityReader(snapshots: [page], frontmost: editor)
        let voice = FakeVoiceIO()
        let overlay = LoopFakeOverlay(confirmationBehavior: .deny())
        var configuration = ScreenObserverConfiguration(settleTimeout: .milliseconds(1), ownProcessID: -1)
        configuration.pageScanQuery = nil
        let coordinator = SessionCoordinator(dependencies: .init(
            router: router, gate: FakeStepGate { step, _ in
                asksFirst ? .confirm(request: ConfirmationRequest(
                    id: UUID(), summary: "Clicar?", risk: .medium, step: step, expiresAt: Date().addingTimeInterval(30))) : .allow
            },
            executor: ActionExecutor(input: hands, applications: FakeApplicationController(runningApplications: [editor]),
                                     accessibility: accessibility),
            observer: ScreenObserver(accessibilityReader: accessibility, screenSource: CoveredScreen(), configuration: configuration),
            voice: voice, overlay: overlay, journal: ActionJournal(), eventBus: EventBus()))
        await coordinator.runTurn(transcript: LoopTestFixtures.transcript("clica em salvar"))
        let done = (accessibility.recordedActions(), [await router.routedContexts.count, await router.continuationContexts.count],
                    await overlay.states.compactMap(\.1).last, await voice.spokenTexts, await overlay.confirmationRequests.count)
        await coordinator.stop()
        return done
    }

    @Test func theWordsAreInTheLanguageOfThePerson() {
        for reason in ScreenOutOfReach.allCases where reason != .unknownScreen {
            let (portuguese, english) = (reason.message(preferredLanguages: ["pt-BR"]), reason.message(preferredLanguages: ["en-US"]))
            #expect(portuguese.contains("peça de novo") && english.contains("ask again"))
        }
        #expect(ScreenOutOfReach.unknownScreen.message(preferredLanguages: ["pt-BR"]).contains("Tente de novo"))
        #expect(ScreenOutOfReach.unknownScreen.message(preferredLanguages: ["en-US"]).contains("Try again"))
    }
}
