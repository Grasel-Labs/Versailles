import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// What the Mac played in an agent test run: a WAV file, read as the reference of the same filter the app captures from
/// a Mac, with its samples at the moments they took in the recording. No sound is played and nothing is captured.
final class AgentTestPlayedAudio: @unchecked Sendable {
    let recording: AgentTestWAV
    private let time: AgentTestAudioTime
    /// When the recording started, on the same clock; the file's first sample is at that moment.
    private let anchor: @Sendable () -> UInt64?
    private let lock = NSLock()
    private var feeding: Task<Void, Never>?

    init(recording: AgentTestWAV, time: AgentTestAudioTime, anchor: @escaping @Sendable () -> UInt64?) {
        self.recording = recording
        self.time = time
        self.anchor = anchor
    }

    private var durationSeconds: Double { Double(recording.samples.count) / Double(AgentTestWAV.sampleRate) }

    /// Whether the file is sounding now, on the recording's clock.
    func isPlayingNow() -> Bool {
        guard let host = anchor() else { return false }
        let start = Double(host) / 1e9, now = time.hostSeconds
        return now >= start && now < start + durationSeconds
    }

    /// Starts giving what played from the recording's start to `onAudio`, at the pace of the same clock. The reference
    /// opens when the filter turns on, which may be after the first samples: those are given at once, with their own
    /// moments.
    func open(onAudio: @escaping @Sendable (PlayedAudio, Double) -> Void) async throws -> SystemAudioReference.Capture {
        let task = Task { [self] in await feed(onAudio: onAudio) }
        lock.withLock {
            feeding?.cancel()
            feeding = task
        }
        return .init(givesZerosWhenRefused: false, close: { [weak self] in self?.stop() })
    }

    private func stop() {
        lock.withLock {
            feeding?.cancel()
            feeding = nil
        }
    }

    private func feed(onAudio: @escaping @Sendable (PlayedAudio, Double) -> Void) async {
        guard let host = anchor() else { return }
        let start = Double(host) / 1e9
        let rate = Double(AgentTestWAV.sampleRate)
        // The pieces of ScreenCaptureKit's audio: 20 ms.
        let piece = 320
        let total = recording.samples.count
        var index = 0
        while index < total, !Task.isCancelled {
            let moment = start + Double(index) / rate
            do {
                try await time.sleep(untilHostSeconds: moment)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            let end = min(index + piece, total)
            let left = recording.samples[index..<end].map { Float($0) / 32_767 }
            onAudio(PlayedAudio(left: left, right: left), moment)
            index = end
        }
    }
}

/// The measurements of who said words that the test run's filter took, in recording milliseconds.
final class AgentTestMeasurementBox: @unchecked Sendable {
    private let room: AgentTestRoom
    private let lock = NSLock()
    private var readings: [AgentTestVoiceMeasurement] = []

    init(room: AgentTestRoom) {
        self.room = room
    }

    func record(_ reading: VoiceEvidence.Reading, measured: MeasuredVoice?, times: [UInt64]?) {
        let said = measured?.rawValue ?? "unknown"
        let startMs: Int, endMs: Int
        if let times, let first = times.min(), let last = times.max() {
            startMs = room.positionMs(ofHostTime: first) ?? room.positionMs
            endMs = room.positionMs(ofHostTime: last) ?? room.positionMs
        } else {
            startMs = room.positionMs
            endMs = startMs
        }
        let record = AgentTestVoiceMeasurement(startMs: startMs, endMs: max(startMs, endMs), measured: said,
                                               margin: reading.margin, rhythm: reading.rhythm)
        lock.withLock { readings.append(record) }
    }

    var all: [AgentTestVoiceMeasurement] { lock.withLock { readings } }
}

/// Whether anything sounds, from the played file rather than from the Mac's real outputs.
private struct AgentTestPlaybackProbe: MediaPlaybackProbing {
    let source: AgentTestPlayedAudio
    var saysWhatPlays: Bool { true }
    func isAudioPlaying() async -> Bool? { source.isPlayingNow() }
    func isAnySoundPlaying() async -> Bool? { source.isPlayingNow() }
}

/// A recorded run with what the Mac played: the microphone file and the played file on one clock, both going through
/// the app's own ``MicrophoneLane``, ``MusicFilter`` and ``VoiceEvidence``. Nothing opens a microphone, plays sound or
/// reads a permission.
public final class AgentTestAudioSetup: @unchecked Sendable {
    /// `MusicFilter.Environment.after`: the app uses the queue's own timers, tests step them.
    typealias Scheduler = @Sendable (DispatchQueue, Double, @escaping @Sendable () -> Void) -> Void

    public let room: AgentTestRoom
    public let input: AgentTestAudioInput
    public let filter: MusicFilter
    private let time: AgentTestAudioTime
    private let source: AgentTestPlayedAudio
    private let readings: AgentTestMeasurementBox
    private let probe: AgentTestPlaybackProbe

    public convenience init(recording: AgentTestWAV, played: AgentTestWAV) {
        self.init(recording: recording, played: played, time: AgentTestAudioTime())
    }

    init(recording: AgentTestWAV, played: AgentTestWAV, time: AgentTestAudioTime,
         after: Scheduler? = nil, interval: Double? = 0.2,
         makeCanceller: @escaping @Sendable () -> any EchoCancelling = { EchoCanceller() },
         log: @escaping @Sendable (String, LogLevel) -> Void = { ShortcutTrace.log($0, level: $1, category: "music") }) {
        self.time = time
        let room = AgentTestRoom(recording: recording, clock: time.clock, hostTime: { time.hostNanos })
        self.room = room
        let source = AgentTestPlayedAudio(recording: played, time: time, anchor: { room.startHostNanos })
        self.source = source
        let readings = AgentTestMeasurementBox(room: room)
        self.readings = readings
        let output = SystemOutput(device: 1, input: 1, isHeadphones: false, gain: 1, isRunning: true,
                                  mayBeLate: false, isInside: true)
        let environment = MusicFilter.Environment(
            now: { time.hostSeconds },
            soundPlaying: { [source] in source.isPlayingNow() },
            output: { output },
            watchOutput: { _, _ in {} },
            reference: .init(
                mayCapture: { true },
                whyNot: { "recorded sound" },
                prepare: {},
                open: { onAudio, _ in try await source.open(onAudio: onAudio) },
                refused: {}),
            makeCanceller: makeCanceller,
            after: after ?? { queue, seconds, work in queue.asyncAfter(deadline: .now() + seconds, execute: work) },
            interval: interval,
            cleansAtRest: true,
            compares: { VoiceInTheRoom.player(for: $0)?.keepReady($1) },
            wordsAhead: { 0 },
            unheard: { _ in nil },
            playsElsewhere: { false },
            hearsEveryOutput: true,
            log: log,
            measured: { [readings] reading, measured, times in readings.record(reading, measured: measured, times: times) })
        let filter = MusicFilter(environment: environment)
        self.filter = filter
        probe = AgentTestPlaybackProbe(source: source)
        input = AgentTestAudioInput(room: room, lane: { voiceProcessing, emit in
            filter.lane(for: .request, voiceProcessing: voiceProcessing, emit: emit)
        })
    }

    /// Whether the played file is sounding now, on the recording's clock.
    public func isPlayingNow() -> Bool { source.isPlayingNow() }

    /// What the filter measured so far, in recording milliseconds.
    public var measurements: [AgentTestVoiceMeasurement] { readings.all }

    /// The app's playback questions, answered by the played file.
    public var mediaPlayback: any MediaPlaybackProbing { probe }

    /// The open window after a request, as the app tells the filter.
    public func setWindowOpen(_ isOpen: Bool) { filter.setWindowOpen(isOpen) }
}
