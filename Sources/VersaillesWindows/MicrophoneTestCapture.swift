import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

enum MicrophoneTestStartResult: Equatable, Sendable {
    case started
    case busy
    case failed
}

actor MicrophoneTestCapture {
    private let input: any AudioInput
    private let limit: Duration
    private var levelTask: Task<Void, Never>?
    private var streamTask: Task<Void, Never>?
    private var onLevel: (@Sendable (Int) -> Void)?
    private var onEnded: (@Sendable (Bool) async -> Void)?
    private var opening: Task<AsyncThrowingStream<AudioChunk, Error>, Error>?
    private var closing: Task<Void, Never>?
    private(set) var stopped = false

    init(input: any AudioInput, limit: Duration = .seconds(60)) {
        self.input = input
        self.limit = limit
    }

    static func percent(for rms: Float) -> Int {
        let normalized = rms.isFinite ? Double(min(1, max(0, rms))) : 0
        let shown = min(1, sqrt(normalized * 6))
        return Int((shown * 100).rounded())
    }

    func start(
        onLevel: @escaping @Sendable (Int) -> Void,
        onEnded: @escaping @Sendable (Bool) async -> Void
    ) async throws {
        guard !stopped else { return }
        self.onLevel = onLevel
        self.onEnded = onEnded
        let levels = input.level
        let opening = Task { [input] in try await input.start(AudioInputConfiguration(voiceProcessing: false)) }
        self.opening = opening
        let chunks = try await opening.value
        guard !stopped else { return }
        levelTask = Task {
            for await rms in levels {
                guard !Task.isCancelled else { break }
                onLevel(Self.percent(for: rms))
            }
        }
        let limit = self.limit
        streamTask = Task { [weak self] in
            let timeout = Task {
                do { try await Task.sleep(for: limit) } catch { return }
                guard !Task.isCancelled else { return }
                await self?.finishFromInside(failed: false)
            }
            defer { timeout.cancel() }
            var failed = false
            do {
                for try await _ in chunks { try Task.checkCancellation() }
            } catch is CancellationError {
                return
            } catch {
                failed = true
            }
            await self?.finishFromInside(failed: failed)
        }
    }

    /// One still on its way opens first, and only this closes it: a request takes the same microphone next, and closed any later it
    /// would be the request's.
    private func close() async {
        if closing == nil, let opening {
            closing = Task { [input] in
                guard (try? await opening.value) != nil else { return }
                await input.stop()
            }
        }
        await closing?.value
    }

    private func finishFromInside(failed: Bool) async {
        guard !stopped else { return }
        stopped = true
        levelTask?.cancel()
        levelTask = nil
        streamTask?.cancel()
        streamTask = nil
        let levelCallback = onLevel
        let endedCallback = onEnded
        onLevel = nil
        onEnded = nil
        await close()
        levelCallback?(0)
        await endedCallback?(failed)
    }

    func stop(notifyEnded: Bool = false) async {
        let wasStopped = stopped
        stopped = true
        levelTask?.cancel()
        levelTask = nil
        streamTask?.cancel()
        streamTask = nil
        let levelCallback = onLevel
        let endedCallback = onEnded
        onLevel = nil
        onEnded = nil
        await close()
        if notifyEnded, !wasStopped {
            levelCallback?(0)
            await endedCallback?(false)
        }
    }
}
