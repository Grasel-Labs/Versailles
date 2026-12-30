import Foundation
import VersaillesCore
import VersaillesPlatform

/// Time as the recorded microphone sees it; injected so tests can drive it.
public protocol AgentTestAudioClock: Sendable {
    var now: Duration { get }
    func sleep(until deadline: Duration) async throws
}

public struct SystemAgentTestAudioClock: AgentTestAudioClock {
    private let origin = ContinuousClock.now
    public init() {}
    public var now: Duration { origin.duration(to: .now) }
    public func sleep(until deadline: Duration) async throws {
        try await Task.sleep(until: origin.advanced(by: deadline), clock: .continuous)
    }
}

/// One clock for a recorded run whose microphone and what the Mac played are two files: the host times of the chunks,
/// the moments of the audio and the filter's own time all come from here.
public final class AgentTestAudioTime: @unchecked Sendable {
    public let clock: any AgentTestAudioClock
    private let origin: Duration
    private let epochHost: UInt64

    /// `epochHost`: the moment of the recording's start on the clock of `AudioChunk.hostTimeNanos`.
    public init(clock: any AgentTestAudioClock = SystemAgentTestAudioClock(),
                epochHost: UInt64 = AgentTestRoom.monotonicNanos()) {
        self.clock = clock
        self.origin = clock.now
        self.epochHost = epochHost
    }

    /// Now, on the clock of `AudioChunk.hostTimeNanos`.
    public var hostNanos: UInt64 {
        let parts = (clock.now - origin).components
        let nanos = UInt64(max(0, parts.seconds)) * 1_000_000_000 + UInt64(max(0, parts.attoseconds) / 1_000_000_000)
        return epochHost &+ nanos
    }

    /// The same moment in seconds.
    public var hostSeconds: Double { Double(hostNanos) / 1e9 }

    /// Waits until `seconds` on the same clock; returns at once when that moment has passed.
    public func sleep(untilHostSeconds seconds: Double) async throws {
        let target = seconds - Double(epochHost) / 1e9
        let parts = (clock.now - origin).components
        let current = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        guard target > current else { return }
        let delta = Duration.nanoseconds(Int64(((target - current) * 1e9).rounded(.up)))
        try await clock.sleep(until: clock.now + delta)
    }
}

/// What a recorded microphone's chunks go through before reaching the app: the lane of the filter that takes the
/// music out and measures who spoke (``MicrophoneLane`` on the Mac). Without one, the chunks go out as they came.
public protocol AgentTestAudioLane: AnyObject, Sendable {
    /// Takes one chunk; `level` is its raw level and `time` is the moment of its first sample on the recording's clock.
    func take(_ chunk: AudioChunk, level: Float, at time: Double?)
    /// The microphone closed: what is still held goes out before this returns.
    func close()
}

/// Makes a lane for one opening of the recorded microphone. `emit` hands the audio on to the app.
public typealias AgentTestAudioLaneFactory = @Sendable (
    _ voiceProcessing: Bool,
    _ emit: @escaping @Sendable (AudioChunk, Float) -> Void
) -> any AgentTestAudioLane

/// A recording in the microphone's place: same port (`AudioInput`), same format and block size as
/// `EngineAudioInput`, at real time. No device is opened and no permission is read.
///
/// The recording (``AgentTestRoom``) starts with the first opening and keeps running from then on: what "plays" while the
/// microphone is closed is lost, like the words of a person who goes on talking. After the last sample the
/// microphone keeps delivering silence, as a real one does.
public final class AgentTestAudioInput: AudioInput, @unchecked Sendable {
    public static let blockFrames = AgentTestRoom.blockFrames
    public static let format = AgentTestRoom.format

    /// What it hears. Another microphone in the same room hears the same instants.
    public let room: AgentTestRoom
    private let laneFactory: AgentTestAudioLaneFactory?
    private let lock = NSLock()
    private var generation = 0
    private var continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?
    private var leave: (@Sendable () -> Void)?
    private var lane: (any AgentTestAudioLane)?
    private var isClosing = false
    private var levels: [UUID: AsyncStream<Float>.Continuation] = [:]
    private var openings: [AgentTestSpeechSpan] = []

    public init(room: AgentTestRoom, lane: AgentTestAudioLaneFactory? = nil) {
        self.room = room
        self.laneFactory = lane
    }

    public convenience init(recording: AgentTestWAV, clock: any AgentTestAudioClock = SystemAgentTestAudioClock(),
                            lane: AgentTestAudioLaneFactory? = nil) {
        self.init(room: AgentTestRoom(recording: recording, clock: clock), lane: lane)
    }

    public var recording: AgentTestWAV { room.recording }

    /// Whether the recording started, which is when a microphone first opened.
    public var hasStarted: Bool { room.hasStarted }

    /// Where the recording is now; zero before the first opening.
    public var position: Duration { room.position }
    public var positionMs: Int { room.positionMs }

    static func milliseconds(_ duration: Duration) -> Int { AgentTestRoom.milliseconds(duration) }

    /// When the microphone was open, in the recording's time. An opening still going ends now.
    public var openedSpans: [AgentTestSpeechSpan] {
        let now = positionMs
        return lock.withLock { openings.map { $0.endMs < 0 ? .init(startMs: $0.startMs, endMs: now) : $0 } }
    }

    public var level: AsyncStream<Float> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(16)) { continuation in
            lock.withLock { levels[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                lock.withLock { _ = levels.removeValue(forKey: id) }
            }
        }
    }

    public func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        guard (config.format ?? Self.format) == Self.format else {
            throw VersaillesError.invalidInput("the recorded microphone only delivers 16 kHz mono PCM16")
        }
        let (stream, continuation) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        let claimed: Int? = lock.withLock {
            guard self.continuation == nil, !isClosing else { return nil }
            self.continuation = continuation
            generation += 1
            openings.append(.init(startMs: room.positionMs, endMs: -1))
            return generation
        }
        guard let claimed else { throw VersaillesError.invalidInput("the microphone is already started") }
        let lane = laneFactory?(config.voiceProcessing) { [weak self] chunk, level in
            _ = self?.deliver(chunk, level: level, generation: claimed)
        }
        lock.withLock { self.lane = lane }
        let leave = room.listen { [weak self] chunk in
            guard let self else { return false }
            if let lane {
                guard self.isOpen(claimed) else { return false }
                let level = ChunkRMSLevel.level(of: chunk)
                let frames = chunk.data.count / MemoryLayout<Int16>.size
                // The stamp is the end of the chunk; the lane aligns its first sample in the reference.
                let first = Double(chunk.hostTimeNanos) / 1e9 - Double(frames) / Double(AgentTestWAV.sampleRate)
                lane.take(chunk, level: level, at: first)
                return true
            }
            return self.deliver(chunk, generation: claimed)
        }
        lock.withLock { if self.generation == claimed, self.continuation != nil { self.leave = leave } }
        continuation.onTermination = { [weak self] _ in self?.close(generation: claimed) }
        return stream
    }

    private func isOpen(_ claimed: Int) -> Bool {
        lock.withLock { generation == claimed && continuation != nil && !isClosing }
    }

    public func stop() async {
        close(generation: lock.withLock { generation })
    }

    private func close(generation claimed: Int) {
        let open: (leave: (@Sendable () -> Void)?, lane: (any AgentTestAudioLane)?)? = lock.withLock {
            guard generation == claimed, continuation != nil, !isClosing else { return nil }
            isClosing = true
            let open = (leave, lane)
            leave = nil
            lane = nil
            return open
        }
        guard let open else { return }
        open.leave?()
        open.lane?.close()
        let finish: AsyncThrowingStream<AudioChunk, Error>.Continuation? = lock.withLock {
            guard generation == claimed, let continuation else { return nil }
            self.continuation = nil
            isClosing = false
            openings[openings.count - 1].endMs = room.positionMs
            return continuation
        }
        finish?.finish()
    }

    private func deliver(_ chunk: AudioChunk, generation claimed: Int) -> Bool {
        deliver(chunk, level: ChunkRMSLevel.level(of: chunk), generation: claimed)
    }

    private func deliver(_ chunk: AudioChunk, level: Float, generation claimed: Int) -> Bool {
        let targets: (AsyncThrowingStream<AudioChunk, Error>.Continuation, [AsyncStream<Float>.Continuation])? =
            lock.withLock {
                guard generation == claimed, let continuation else { return nil }
                return (continuation, Array(levels.values))
            }
        guard let targets else { return false }
        for observer in targets.1 { observer.yield(level) }
        targets.0.yield(chunk)
        return true
    }
}
