import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

private final class MidStopDiagnostics: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func add(_ line: String) { lock.lock(); values.append(line); lock.unlock() }
    var lines: [String] { lock.lock(); defer { lock.unlock() }; return values }
}

private actor MidStopMeasure {
    struct Asked: Sendable { var words: String; var times: [UInt64] }
    private(set) var asked: [Asked] = []
    private let voice: MeasuredVoice?
    init(_ voice: MeasuredVoice? = .room) { self.voice = voice }
    func of(_ words: String, _ times: [UInt64]) -> MeasuredVoice? {
        asked.append(Asked(words: words, times: times))
        return voice
    }
}

@Suite("Mid-sentence stop in the runtime loop", .timeLimit(.minutes(5)))
struct MidSentenceStopLoopTests {
    private actor EventRecorder {
        private(set) var events: [AgentEvent] = []
        func record(_ event: AgentEvent) { events.append(event) }
    }

    private func subscribe(_ eventBus: EventBus) async -> (EventRecorder, Task<Void, Never>) {
        let recorder = EventRecorder()
        let stream = await eventBus.subscribe()
        let task = Task {
            for await event in stream {
                await recorder.record(event)
            }
        }
        return (recorder, task)
    }

    @Test("when a first request is in flight, mid-sentence para stops it, keeps finished work, and runs only what follows")
    func midSentenceParaStopsInFlightRequestAndRunsNext() async throws {
        let time = ManualTimeSource()
        let router = FakeTurnRouter { transcript, _ in
            if transcript.text.lowercased().contains("organiza") {
                return .local(steps: [
                    LoopTestFixtures.step(.wait(milliseconds: 10)),
                    LoopTestFixtures.step(.wait(milliseconds: 20)),
                ])
            }
            return .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 5))])
        }
        let executor = FakeStepExecutor(time: time) { step in
            switch step.action {
            case .wait(milliseconds: 20):
                // Keep step 2 of the first request in flight on the injected test clock until cancelled.
                do {
                    try await time.source.sleep(time.source.now().advanced(by: .seconds(600)))
                } catch {
                    return ActionExecutionResult(step: step, outcome: .cancelled, duration: .zero, effectApplied: false)
                }
                return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            default:
                return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            }
        }
        let harness = LoopTestHarness(time: time, router: router, executor: executor)
        let (recorder, listener) = await subscribe(harness.eventBus)
        defer { listener.cancel() }

        // Start the first request and wait until step 1 finished and step 2 is actively in progress.
        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("organiza os arquivos"))
        let firstInFlight = await waitUntil {
            let state = await harness.coordinator.state
            let steps = await executor.executedSteps.count
            let entries = await harness.journal.entries().count
            return state == .acting && steps == 2 && entries == 1
        }
        #expect(firstInFlight)
        let finishedBefore = await harness.journal.entries()
        #expect(finishedBefore.count == 1)
        #expect(finishedBefore.first?.effectApplied == true)

        // The recognizer writes the exact observed sentence with no comma around "para".
        let spoken = "abre o terminal na direita para abre o bloco de notas na esquerda."
        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript(spoken))

        let settled = await waitUntil {
            let count = await router.routedTranscripts.count
            let state = await harness.coordinator.state
            return count >= 2 && state == .idle
        }
        #expect(settled)

        let routedTexts = await router.routedTranscripts.map(\.text)
        #expect(routedTexts == ["organiza os arquivos", "abre o bloco de notas na esquerda."])

        let events = await recorder.events
        #expect(events.contains {
            if case let .transcript(t) = $0 { t.text == "para" } else { false }
        })
        #expect(events.contains {
            if case .interrupted(.voice) = $0 { true } else { false }
        })

        // The step already finished before "para" stays recorded as applied (not undone).
        let journal = await harness.journal.entries()
        #expect(journal.first?.effectApplied == true)
        #expect(journal.contains { $0.outcome == .cancelled })
        #expect(journal.last?.outcome == .success)

        await harness.coordinator.stop()
    }

    @Test("in English, mid-sentence stop cancels the running request and routes only what follows")
    func englishMidSentenceStopInFlight() async throws {
        let time = ManualTimeSource()
        let router = FakeTurnRouter { transcript, _ in
            if transcript.text.lowercased().contains("organize") {
                return .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 20))])
            }
            return .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 5))])
        }
        let executor = FakeStepExecutor(time: time) { step in
            if case .wait(milliseconds: 20) = step.action {
                do {
                    try await time.source.sleep(time.source.now().advanced(by: .seconds(600)))
                } catch {
                    return ActionExecutionResult(step: step, outcome: .cancelled, duration: .zero, effectApplied: false)
                }
            }
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
        }
        let harness = LoopTestHarness(time: time, router: router, executor: executor)
        let (recorder, listener) = await subscribe(harness.eventBus)
        defer { listener.cancel() }

        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("organize my files"))
        let acting = await waitUntil { await harness.coordinator.state == .acting }
        #expect(acting)

        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("open Terminal on the right stop open Notes"))
        let settled = await waitUntil {
            let count = await router.routedTranscripts.count
            let state = await harness.coordinator.state
            return count == 2 && state == .idle
        }
        #expect(settled)

        #expect(await router.routedTranscripts.map(\.text) == ["organize my files", "open Notes"])
        let events = await recorder.events
        #expect(events.contains {
            if case let .transcript(t) = $0 { t.text == "stop" } else { false }
        })
        await harness.coordinator.stop()
    }

    @Test("a prepositional para reaches the router whole with no stop event")
    func prepositionDoesNotSplitInRuntime() async throws {
        let time = ManualTimeSource()
        let router = FakeTurnRouter { _, _ in .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 5))]) }
        let harness = LoopTestHarness(time: time, router: router, executor: FakeStepExecutor(time: time))
        let (recorder, listener) = await subscribe(harness.eventBus)
        defer { listener.cancel() }

        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("abre o Safari para ver o jogo"))
        let settled = await waitUntil {
            let count = await router.routedTranscripts.count
            let state = await harness.coordinator.state
            return count == 1 && state == .idle
        }
        #expect(settled)
        #expect(await router.routedTranscripts.map(\.text) == ["abre o Safari para ver o jogo"])
        let events = await recorder.events
        #expect(!events.contains {
            if case let .transcript(t) = $0 { t.text == "para" } else { false }
        })
        await harness.coordinator.stop()
    }

    @Test("loudspeaker speech with mid-sentence para never stops an in-flight request")
    func loudspeakerMidSentenceParaIgnored() async throws {
        let time = ManualTimeSource()
        let router = FakeTurnRouter { _, _ in .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 20))]) }
        let executor = FakeStepExecutor(time: time) { step in
            do {
                try await time.source.sleep(time.source.now().advanced(by: .seconds(600)))
            } catch {
                return ActionExecutionResult(step: step, outcome: .cancelled, duration: .zero, effectApplied: false)
            }
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
        }
        let harness = LoopTestHarness(time: time, router: router, executor: executor)
        let (recorder, listener) = await subscribe(harness.eventBus)
        defer { listener.cancel() }

        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("organiza os arquivos"))
        let acting = await waitUntil { await harness.coordinator.state == .acting }
        #expect(acting)

        var fromSpeaker = LoopTestFixtures.transcript("abre o terminal na direita para abre o bloco de notas na esquerda.")
        fromSpeaker.origin = .openMicrophone
        fromSpeaker.measured = .loudspeaker
        await harness.coordinator.handleTranscript(fromSpeaker)

        // Yield enough for any spurious interrupt to run.
        for _ in 0..<20 { await Task.yield() }
        #expect(await harness.coordinator.state == .acting)
        let events = await recorder.events
        #expect(!events.contains {
            if case let .transcript(t) = $0 { t.text == "para" } else { false }
        })
        await harness.coordinator.stop()
    }

    @Test("unmeasured sound while speaking does not stop an in-flight request at a mid-sentence para")
    func unmeasuredSoundMidSentenceParaIgnored() async throws {
        let time = ManualTimeSource()
        let router = FakeTurnRouter { _, _ in .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 20))]) }
        let executor = FakeStepExecutor(time: time) { step in
            do {
                try await time.source.sleep(time.source.now().advanced(by: .seconds(600)))
            } catch {
                return ActionExecutionResult(step: step, outcome: .cancelled, duration: .zero, effectApplied: false)
            }
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
        }
        let harness = LoopTestHarness(time: time, router: router, executor: executor)
        let (recorder, listener) = await subscribe(harness.eventBus)
        defer { listener.cancel() }

        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("organiza os arquivos"))
        let acting = await waitUntil { await harness.coordinator.state == .acting }
        #expect(acting)

        var fromRoom = LoopTestFixtures.transcript("abre o terminal na direita para abre o bloco de notas na esquerda.")
        fromRoom.origin = .openMicrophone
        fromRoom.soundWhileSaid = true
        await harness.coordinator.handleTranscript(fromRoom)

        let routed = await waitUntil { await router.routedTranscripts.count >= 2 }
        #expect(routed)
        #expect(await router.routedTranscripts.last?.text.lowercased().contains("abre o terminal na direita para abre o bloco de notas na esquerda") == true)
        for _ in 0..<20 { await Task.yield() }
        #expect(await harness.coordinator.state == .acting)
        let events = await recorder.events
        #expect(!events.contains {
            if case let .transcript(t) = $0 { t.text == "para" } else { false }
        })
        await harness.coordinator.stop()
    }

    @Test("mid-sentence stop measures the whole speech once and does not inherit the created item")
    func midSentenceStopReusesVerdictAndClearsCreatedItem() async throws {
        let time = ManualTimeSource()
        let measure = MidStopMeasure(.room)
        let diagnostics = MidStopDiagnostics()
        let router = FakeTurnRouter { _, _ in .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 5))]) }
        let harness = LoopTestHarness(
            time: time, router: router, executor: FakeStepExecutor(time: time),
            diagnostics: { diagnostics.add($0) },
            measureVoice: { words, times, _ in await measure.of(words, times) },
            peekVoice: { words, times, _ in await measure.of(words, times) }
        )
        let full = "abre o terminal na direita para abre o bloco de notas na esquerda."
        let after = "abre o bloco de notas na esquerda."
        let count = WakeText.tokens(in: full).count
        var said = LoopTestFixtures.transcript(full)
        said.origin = .shortcut
        said.wordTimes = Array(repeating: 1_000_000_000, count: count + 1)
        let created = AppRef(bundleID: "com.example.notes", name: "Notes", pid: 7)
        await harness.coordinator.runTurn(transcript: said, createdItemApplication: created)

        #expect(await measure.asked.map(\.words) == [full])
        #expect(await router.routedTranscripts.map(\.text) == [after])
        #expect(!diagnostics.lines.contains { $0.contains("direct write skipped reason=noWriter") }, "\(diagnostics.lines)")
        await harness.coordinator.stop()
    }

}
