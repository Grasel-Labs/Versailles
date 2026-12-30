import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesMac

/// Time that moves only when the test says so; `sleep` resumes when the step reaches its deadline.
private final class SteppedAudioClock: AgentTestAudioClock, @unchecked Sendable {
    private let lock = NSLock()
    private var time = Duration.zero
    private var sleepers: [(id: UUID, deadline: Duration, wake: CheckedContinuation<Void, Error>)] = []

    var now: Duration { lock.withLock { time } }

    func advance(by step: Duration) {
        let due: [CheckedContinuation<Void, Error>] = lock.withLock {
            time += step
            var ready: [CheckedContinuation<Void, Error>] = []
            sleepers.removeAll { item in
                guard item.deadline <= time else { return false }
                ready.append(item.wake)
                return true
            }
            return ready
        }
        for wake in due { wake.resume() }
    }

    func sleep(until deadline: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, Error>) in
                let ready: (Bool, Bool) = lock.withLock {
                    if Task.isCancelled { return (true, true) }
                    guard time < deadline else { return (true, false) }
                    sleepers.append((id, deadline, wake))
                    return (false, false)
                }
                if ready.0 {
                    if ready.1 { wake.resume(throwing: CancellationError()) } else { wake.resume() }
                }
            }
        } onCancel: {
            let wake: CheckedContinuation<Void, Error>? = lock.withLock {
                guard let index = sleepers.firstIndex(where: { $0.id == id }) else { return nil }
                return sleepers.remove(at: index).wake
            }
            wake?.resume(throwing: CancellationError())
        }
    }
}

/// The filter's timers, run by the test when its stepped clock reaches them.
private final class SteppedTimers: @unchecked Sendable {
    private let time: AgentTestAudioTime
    private let lock = NSLock()
    private var works: [(due: Double, queue: DispatchQueue, work: @Sendable () -> Void)] = []

    init(time: AgentTestAudioTime) { self.time = time }

    var scheduler: AgentTestAudioSetup.Scheduler {
        { [self] queue, seconds, work in
            let due = time.hostSeconds + seconds
            lock.withLock { works.append((due, queue, work)) }
        }
    }

    func runDue(_ filter: MusicFilter) {
        let now = time.hostSeconds
        let due: [(queue: DispatchQueue, work: @Sendable () -> Void)] = lock.withLock {
            var ready: [(queue: DispatchQueue, work: @Sendable () -> Void)] = []
            works.removeAll { item in
                guard item.due <= now + 1e-9 else { return false }
                ready.append((item.queue, item.work))
                return true
            }
            return ready
        }
        for item in due { item.queue.async(execute: item.work) }
        filter.settle()
    }
}

/// The same files the app takes: the microphone's and what the Mac played, with the app's own filter and real timers
/// stepped by the test.
private final class Bench: @unchecked Sendable {
    static let host: UInt64 = 7_000_000_000
    let clock = SteppedAudioClock()
    let time: AgentTestAudioTime
    let timers: SteppedTimers
    let canceller = PerfectCanceller()
    let logs = Locked<[String]>([])
    let setup: AgentTestAudioSetup

    init(played: AgentTestWAV, microphone: AgentTestWAV) {
        let time = AgentTestAudioTime(clock: clock, epochHost: Self.host)
        self.time = time
        let timers = SteppedTimers(time: time)
        self.timers = timers
        let logs = self.logs, canceller = self.canceller
        setup = AgentTestAudioSetup(recording: microphone, played: played, time: time, after: timers.scheduler,
                                    interval: nil, makeCanceller: { canceller },
                                    log: { line, _ in logs.update { $0.append(line) } })
    }

    func advance(_ blocks: Int = 1) async {
        for _ in 0..<blocks {
            clock.advance(by: .milliseconds(85))
            for _ in 0..<16 {
                await Task.yield()
                setup.filter.settle()
                timers.runDue(setup.filter)
            }
        }
    }

    /// The middle of the played film, where the room is already known: three words, `abre o Notas`.
    var words: [UInt64] {
        (0...3).map { Self.host + UInt64((2.2 + 0.25 * Double($0)) * 1e9) }
    }
}

/// Two files in the app's own path: the microphone's and what the Mac played.
@Suite("Agent test: the played file measured by the app", .serialized, .timeLimit(.minutes(3)))
struct AgentTestAudioSetupTests {
    private static let seconds = 4.5
    private static let total = Int(seconds * 16_000)

    /// A noise that is the same at the same moment, as a film's sound.
    private static func played(_ gain: Float = 0.5) -> AgentTestWAV {
        AgentTestWAV(samples: (0..<total).map { Int16((FakeMusicMac.music($0) * gain * 32_767).rounded()) })
    }

    /// What the microphone heard of the loudspeaker, at half of what the Mac played.
    private static func echo() -> AgentTestWAV {
        AgentTestWAV(samples: (0..<total).map { Int16((FakeMusicMac.music($0) * 0.25 * 32_767).rounded()) })
    }

    /// Somebody speaking in the room over the film the loudspeaker plays: the echo and a quiet voice, nothing like the film's sound.
    private static func personOverTheFilm() -> AgentTestWAV {
        AgentTestWAV(samples: (0..<total).map {
            Int16(((FakeMusicMac.music($0) * 0.25 + FakeMusicMac.music($0 + 100_000) * 0.1) * 32_767).rounded())
        })
    }

    private static let voice = "abre o Notas"

    @Test func aPhrasePlayedByTheMacIsTheLoudspeakers() async throws {
        let bench = Bench(played: Self.played(), microphone: Self.echo())
        bench.canceller.voice.value = .init(loudness: 3, restSwing: 90, referenceSwing: 90, commonSwing: 0)
        let stream = try await bench.setup.input.start(.init(format: AgentTestRoom.format, voiceProcessing: false))
        await bench.advance(50)
        #expect(bench.setup.filter.isFiltering, "the played file turned the filter on")
        let words = bench.words
        #expect(bench.setup.filter.voiceOrigin(ofWordsAt: words, from: .request) == .loudspeaker)
        // The words are in the piece the way the microphone heard them: the last word ends 0.5 s before the piece does.
        let player = PlayedSpeech.ofTheTest { samples in
            let duration = Double(samples.count) / 16_000
            let last = duration - PlayedWords.after - 0.25
            let first = last - 0.5
            return .init(text: Self.voice, times: [first, first + 0.25, first + 0.5, first + 0.75])
        }
        #expect(await bench.setup.filter.whoSaid(Self.voice, at: words, from: .request, comparingWith: player) == .loudspeaker)
        let measured = try #require(bench.setup.measurements.last)
        #expect(measured.measured == "loudspeaker")
        #expect(measured.margin != nil && measured.rhythm != nil)
        #expect(measured.margin ?? 0 < 0)
        await bench.setup.input.stop()
        withExtendedLifetime(stream) {}
    }

    @Test func aPhraseOnlyInTheMicrophoneIsOfSomebodyInTheRoom() async throws {
        let bench = Bench(played: Self.played(), microphone: Self.personOverTheFilm())
        bench.canceller.voice.value = .init(loudness: 18, restSwing: 90, referenceSwing: 90, commonSwing: 5)
        let stream = try await bench.setup.input.start(.init(format: AgentTestRoom.format, voiceProcessing: false))
        await bench.advance(50)
        #expect(bench.setup.filter.isFiltering, "the played file turned the filter on")
        let words = bench.words
        #expect(bench.setup.filter.voiceOrigin(ofWordsAt: words, from: .request) == .room)
        #expect(await bench.setup.filter.whoSaid(Self.voice, at: words, from: .request, comparingWith: nil) == .room)
        let measured = try #require(bench.setup.measurements.last)
        #expect(measured.measured == "room")
        #expect(measured.margin != nil && measured.rhythm != nil)
        #expect((measured.margin ?? 0) > 0)
        await bench.setup.input.stop()
        withExtendedLifetime(stream) {}
    }

    /// The real canceller and the two files, as the app: a loudspeaker voice heard late is the loudspeaker's.
    @Test func theRealCancellerTellsThePlayedVoiceFromTheRoom() async throws {
        let total = 8 * 16_000, delay = 1_600
        let played = AgentTestWAV(samples: (0..<total).map { Int16((FakeMusicMac.music($0) * 0.5 * 32_767).rounded()) })
        let microphone = AgentTestWAV(samples: (0..<total).map { index -> Int16 in
            guard index >= delay else { return 0 }
            return Int16((FakeMusicMac.music(index - delay) * 0.25 * 32_767).rounded())
        })
        let clock = SteppedAudioClock()
        let time = AgentTestAudioTime(clock: clock, epochHost: Bench.host)
        let timers = SteppedTimers(time: time)
        let setup = AgentTestAudioSetup(recording: microphone, played: played, time: time, after: timers.scheduler,
                                        interval: nil, makeCanceller: { EchoCanceller() }, log: { _, _ in })
        let stream = try await setup.input.start(.init(format: AgentTestRoom.format, voiceProcessing: false))
        for _ in 0..<80 {
            clock.advance(by: .milliseconds(85))
            for _ in 0..<16 {
                await Task.yield()
                setup.filter.settle()
                timers.runDue(setup.filter)
            }
        }
        #expect(setup.filter.isFiltering)
        let words = (0...3).map { Bench.host + UInt64((5.0 + 0.25 * Double($0)) * 1e9) }
        #expect(setup.filter.voiceOrigin(ofWordsAt: words, from: .request) == .loudspeaker)
        await setup.input.stop()
        withExtendedLifetime(stream) {}
    }

    @Test func theWakeMicrophoneGoesThroughTheSameFilterAndReference() async throws {
        let bench = Bench(played: Self.played(), microphone: Self.echo())
        bench.canceller.voice.value = .init(loudness: 3, restSwing: 90, referenceSwing: 90, commonSwing: 0)
        bench.setup.setWindowOpen(true)
        let wake = WakeEngineAudioSource(room: bench.setup.room, tail: nil, musicFilter: bench.setup.filter)
        let frames = try await wake.startWakeListening()
        await bench.advance(50)
        #expect(bench.setup.filter.isFiltering, "the played file turned the filter on")
        #expect(bench.setup.filter.voiceOrigin(ofWordsAt: bench.words, from: .wake) == .loudspeaker)
        await wake.stopWakeListening()
        _ = frames
    }
}
