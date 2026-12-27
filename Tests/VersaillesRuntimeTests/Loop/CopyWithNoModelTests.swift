import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore

/// "Copia isso" presses the keys with no model, and only the clipboard tells whether anything was selected.
@Suite("A copy with no model")
struct CopyWithNoModelTests {
    private final class Clipboard: Sendable {
        private let state: PortableLock<(changes: Int, hasSelection: Bool)>
        init(hasSelection: Bool) { state = PortableLock(initialState: (5, hasSelection)) }
        func write() { state.withLock { $0.changes += 1 } }
        func select() { state.withLock { $0.hasSelection = true } }
        func press() { state.withLock { if $0.hasSelection { $0.changes += 1 } } }
        @Sendable func count() -> Int { state.withLock { $0.changes } }
    }

    private struct Run {
        var lines: [String]
        /// The note of each call to the model.
        var notes: [String?]
        /// For each step, whether the gate heard that this request had copied something from the application in front.
        var saysItWasCopied: [Bool]
    }

    /// `isNamed`: the keys were asked for by their names, and nothing says that something is to be taken. `isWrittenMeanwhile`: another program writes in
    /// the clipboard while the gate judges the step.
    private func run(
        _ request: String, pressing key: String = "c", takes: Bool, after earlier: RecentConversation.Exchange? = nil, isNamed: Bool = false, isWrittenMeanwhile: Bool = false
    ) async throws -> Run {
        let clipboard = Clipboard(hasSelection: takes), recent = RecentRequest()
        let step = ActionStep(id: UUID(), action: .press(try KeyCombo(key: key, modifiers: [.command])), rationale: isNamed ? nil : key == "v" ? CalledOnScreen.pastingRationale : CalledOnScreen.takingRationale,
                              origin: isNamed ? .fastPath : .planner)
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .local(steps: [step]) },
            // The model selects what was meant and copies it.
            continueHandler: { _, _ in
                clipboard.select()
                return makePlannedStream([.action(ActionStep(id: UUID(), action: step.action, origin: .planner)), .control(.done)])
            })
        let harness = LoopTestHarness(
            router: router,
            gate: FakeStepGate(handler: { _, _ in
                if isWrittenMeanwhile { clipboard.write() }
                return .allow
            }),
            executor: FakeStepExecutor(customHandler: { step in
                clipboard.press()
                return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            }),
            recentRequest: recent, clipboardChanges: clipboard.count)
        if let earlier { recent.conversation.note(earlier, at: harness.time.source.now()) }
        let isOver = PortableLock(initialState: false)
        let turn = Task {
            await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(request))
            isOver.withLock { $0 = true }
        }
        // Only short waits are let pass, never a limit of the turn.
        let ended = await harness.time.advanceUntil(within: .milliseconds(500)) {
            guard isOver.withLock({ $0 }) else { return false }
            let state = await harness.coordinator.state
            return [.idle, .listening].contains(state)
        }
        if !ended { turn.cancel() }
        #expect(ended, "\(request)")
        let lines = await harness.executor.executedSteps.compactMap { try? $0.action.line }
        let notes = await router.continuationContexts.map(\.plannerNote)
        let saysItWasCopied = await harness.gate.evaluatedContexts.map(\.frontApplicationWasCopiedFromByThisRequest)
        await harness.coordinator.stop()
        return Run(lines: lines, notes: notes, saysItWasCopied: saysItWasCopied)
    }

    @Test(arguments: ["copia isso", "copy this", "Copie o texto, por favor.", "pode copiar isso?", "copy that for me"])
    func whatWasSelectedIsCopiedAndNobodyIsAsked(_ request: String) async throws {
        let run = try await run(request, takes: true)
        #expect(run.lines == ["press cmd+c"] && run.notes.isEmpty)
    }

    @Test(arguments: [("copia isso", "c"), ("copy the text", "c"), ("recorta isso", "x"), ("cut this", "x")])
    func withNothingSelectedTheModelFindsWhatWasMeant(_ request: String, _ key: String) async throws {
        let run = try await run(request, pressing: key, takes: false), note = CalledOnScreen.nothingTaken(by: .press(try KeyCombo(key: key, modifiers: [.command])), on: .mac)
        #expect(run.lines == ["press cmd+\(key)", "press cmd+\(key)"] && run.notes == [note])
    }

    @Test func aCutThatTookNothingIsNotToldToCopy() throws {
        let cut = Action.press(try KeyCombo(key: "x", modifiers: [.command]))
        for (system, key) in [(HostSystem.mac, "cmd"), (.windows, "ctrl"), (.linux, "ctrl")] {
            let note = CalledOnScreen.nothingTaken(by: cut, on: system)
            #expect(note.contains("\(key)+x") && !note.contains("+c") && !note.contains("+a"), "\(note)")
        }
    }

    @Test func whatAnotherProgramWritesBeforeTheKeysIsNoCopy() async throws {
        let run = try await run("copia isso", takes: false, isWrittenMeanwhile: true)
        #expect(run.lines == ["press cmd+c", "press cmd+c"] && run.notes.count == 1)
    }

    @Test func theKeysAskedForByNameAreOnlyPressed() async throws {
        let run = try await run("aperta command c", takes: false, isNamed: true)
        #expect(run.lines == ["press cmd+c"] && run.notes.isEmpty)
    }

    @Test func rightAfterAnAnswerItMayBeTheAnswer() async throws {
        let answered = RecentConversation.Exchange(said: "traduz isso pro inglês", outcome: .answered("The meeting is on Monday."))
        let run = try await run("copia isso", takes: true, after: answered)
        #expect(run.lines == ["press cmd+c"] && run.notes == [nil])
        let opened = RecentConversation.Exchange(said: "abre o Safari", outcome: .did(["open \"Safari\""]))
        let other = try await self.run("copia isso", takes: true, after: opened)
        #expect(other.lines == ["press cmd+c"] && other.notes.isEmpty)
    }

    /// What was in the clipboard is older than the answer that "aqui" is about.
    @Test(arguments: ["cola aqui", "cola isso aqui", "paste it here"])
    func aPasteRightAfterAnAnswerIsForTheModel(_ request: String) async throws {
        var typed = RecentConversation.Exchange(said: "escreve um bilhete", outcome: .did(["type"]))
        typed.text = RecentConversation.Text(whole: "Volto às seis.")
        for earlier in [RecentConversation.Exchange(said: "traduz isso pro inglês", outcome: .answered("The meeting is on Monday.")), typed] {
            #expect(try await run(request, pressing: "v", takes: false, after: earlier).notes == [nil])
        }
        #expect(try await run(request, pressing: "v", takes: false).notes.isEmpty)
    }

    /// The gate asks less about pasting back in an application what was copied from it.
    @Test func whatTookNothingWasNotCopied() async throws {
        #expect(try await run("copia isso", takes: false).saysItWasCopied == [false, false])
    }
}
