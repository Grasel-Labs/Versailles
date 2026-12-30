import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

private final class StopSource: WindowsRequestVoice, @unchecked Sendable {
    let (events, input) = AsyncStream<VoiceEvent>.makeStream()
    private let lock = NSLock()
    private var isOpen = false
    func setManualEndpointing(_ manual: Bool) async {}
    func finishUtterance() async {}
    func startListening(locale: String, format: AudioFormat) async throws { lock.withLock { isOpen = true } }
    func stopListening() async { lock.withLock { isOpen = false } }
    func speak(_ text: String, voice: String?, locale: String) async throws {}
    func stopSpeaking() async {}
    func say(_ text: String) {
        input.yield(.transcript(Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                                           startedAt: Date(), updatedAt: Date(), providerID: "test")))
    }
}

private final class WaitRouter: TurnRouter, @unchecked Sendable {
    let asked = Locked<[String]>([])
    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        asked.update { $0.append(transcript.text) }
        return .local(steps: [ActionStep(id: UUID(), action: .wait(milliseconds: 60_000), origin: .fastPath)])
    }
}

private final class HoldingExecutor: StepExecutor, @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var held: [CheckedContinuation<Void, Never>] = []

    func waitStarted() async {
        await withCheckedContinuation { continuation in
            let already = lock.withLock { () -> Bool in
                if started { return true }
                startWaiters.append(continuation)
                return false
            }
            if already { continuation.resume() }
        }
    }

    func releaseAll() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            let held = self.held
            self.held = []
            return held
        }
        for continuation in waiting { continuation.resume() }
    }

    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
        lock.withLock {
            started = true
            let waiters = startWaiters
            startWaiters = []
            for continuation in waiters { continuation.resume() }
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let cancelled = lock.withLock { () -> Bool in
                    if Task.isCancelled { return true }
                    held.append(continuation)
                    return false
                }
                if cancelled { continuation.resume() }
            }
        } onCancel: {
            let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                let held = self.held
                self.held = []
                return held
            }
            for continuation in waiting { continuation.resume() }
        }
        return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: false)
    }

    func resetInterruptState() async {}
    func stopMonitoring() {}
}

private struct SoundProbe: MediaPlaybackProbing {
    let isPlaying: Bool
    func isAudioPlaying() async -> Bool? { isPlaying }
    func isAnySoundPlaying() async -> Bool? { isPlaying }
}

private let stopFormat = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

@Suite("Stopping a request from the name or the open microphone over sound", .timeLimit(.minutes(1)))
struct StopUnderSoundTests {
    @Test(arguments: [("para", true), ("para", false), ("stop", true), ("stop", false)] as [(String, Bool)])
    func stopPhrasesStopTheRequest(word: String, playing: Bool) async throws {
        for origin in [RequestOrigin.wakePhrase, .openMicrophone] {
            let source = StopSource(), sound = Locked(playing), clock = SteppedClock()
            let voice = CalledVoiceIO(source, soundPlaying: { sound.value }, isRequest: { _, _ in true },
                                      measure: { _ in sound.value ? .room : nil }, clock: clock)
            let router = WaitRouter(), executor = HoldingExecutor(), bus = EventBus()
            let session = SessionCoordinator(
                dependencies: .init(
                    router: router,
                    gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()),
                    executor: executor,
                    observer: EditorInFront(),
                    voice: voice,
                    overlay: FakeOverlay(),
                    journal: ActionJournal(),
                    eventBus: bus,
                    mediaPlayback: SoundProbe(isPlaying: playing),
                    recentRequest: RecentRequest()),
                configuration: .init(interruptedDisplayDuration: .seconds(60), silentMode: true),
                system: .linux)
            let now = Date()
            let request = Task {
                await session.runTurn(transcript: Transcript(id: UUID(), text: "faz uma tarefa", isFinal: true, locale: "pt-BR",
                                                             startedAt: now, updatedAt: now, providerID: "test", origin: .shortcut))
            }
            await executor.waitStarted()
            #expect(await session.state == .acting, "\(origin) \(word) playing=\(playing)")

            try await voice.press(by: origin) { try await voice.startListening(locale: "pt-BR", format: stopFormat) }
            source.say(word)
            source.input.finish()
            var events = voice.events.makeAsyncIterator()
            var said: Transcript?
            while let event = await events.next() {
                if case let .transcript(transcript) = event { said = transcript }
            }
            let stop = try #require(said, "\(origin) \(word) playing=\(playing)")
            if origin == .openMicrophone && playing {
                #expect(stop.measured == nil, "a stop is not measured")
                #expect(!stop.isJudgedRequest)
            }
            await session.handleVoiceEvent(.transcript(stop))
            #expect(await session.state == .interrupted, "\(origin) \(word) playing=\(playing)")
            for _ in 0..<200 {
                if await !session.hasTurn { break }
                await Task.yield()
            }
            #expect(await !session.hasTurn, "\(origin) \(word) playing=\(playing)")
            executor.releaseAll()
            await request.value
            await session.stop()
            await voice.stopListening()
        }
    }
}
