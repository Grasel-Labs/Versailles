import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

// The setup's test by speaking, the same one on Windows and on Linux: Linux links this file.
actor SpokenTestCapture {
    private let pipeline: VoicePipeline
    private let onPreempted: @Sendable () -> Void
    private var readerTask: Task<Void, Never>?
    private var starting: Task<Void, Error>?
    private(set) var isCancelled = false
    private var lastTranscript: Transcript?
    private var lastError: VersaillesError?

    init(pipeline: VoicePipeline, onPreempted: @escaping @Sendable () -> Void = {}) {
        self.pipeline = pipeline
        self.onPreempted = onPreempted
    }

    func start(locale: String, onWords: @escaping @Sendable (String) -> Void) async throws {
        await pipeline.setManualEndpointing(true)
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        let events = await pipeline.events
        let errors = await pipeline.errors
        guard !isCancelled else { return }
        readerTask = Task { [weak self, events, errors] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { [weak self] in
                    for await event in events {
                        if case let .transcript(transcript) = event {
                            await self?.recordTranscript(transcript)
                            onWords(transcript.text)
                            if transcript.isFinal { break }
                        }
                    }
                }
                group.addTask { [weak self] in
                    for await error in errors {
                        await self?.recordError(error)
                        break
                    }
                }
                await group.next()
                group.cancelAll()
            }
        }
        let starting = Task { [pipeline] in try await pipeline.startListening(locale: locale, format: format) }
        self.starting = starting
        do {
            try await starting.value
        } catch {
            readerTask?.cancel()
            readerTask = nil
            guard !isCancelled else { return }
            throw error
        }
    }

    private func recordTranscript(_ transcript: Transcript) {
        lastTranscript = transcript
    }

    private func recordError(_ error: VersaillesError) {
        lastError = error
    }

    func finish() async -> (Transcript?, VersaillesError?) {
        await pipeline.finishUtterance()
        if let readerTask {
            let waiter = Task {
                try? await Task.sleep(for: .seconds(12))
                readerTask.cancel()
            }
            await readerTask.value
            waiter.cancel()
        }
        await pipeline.stopListening()
        readerTask = nil
        let result = (lastTranscript, lastError)
        lastTranscript = nil
        lastError = nil
        return result
    }

    func cancel(notifyPreempted: Bool = false) async {
        isCancelled = true
        readerTask?.cancel()
        readerTask = nil
        await pipeline.stopListening()
        // One still on its way closes the microphone it opens, and only then is it free for a request.
        starting?.cancel()
        _ = try? await starting?.value
        lastTranscript = nil
        lastError = nil
        if notifyPreempted { onPreempted() }
    }
}

extension WindowsSessionAssembly {
    /// The request of the setup's test, the whole way: the router, the gate and Calculator open.
    func openCalculator() async -> CalculatorDemoResult {
        await ensureSession()
        // A request under way is the person's: this one does not stop it.
        guard let session = currentSession(), [.idle, .interrupted, .error].contains(await session.state) else { return .actionDidNotRun }
        return await CalculatorDemoResult.running(OnboardingStrings.demoCommand(locale: .system()), using: session, journal: journal)
    }

    /// Checks the chosen recognizer before step 6's spoken test takes the shortcut. This never opens a session,
    /// a capture or the microphone: those belong to the press and to `beginSpokenTestListening`.
    func prepareSpokenTest() async -> String? {
        if let trouble = await whyItCannotHear() { return trouble.why }
        guard let engine = stateLock.withLock({ voiceState.parakeet }) else { return nil }
        let silence = AudioChunk(format: AgentTestRoom.format, data: Data(count: 2 * AgentTestRoom.blockFrames), hostTimeNanos: 0)
        guard (try? await engine.words(in: [silence])) != nil else {
            return VoiceProblem.parakeetNotReady.message()
        }
        return nil
    }

    private func close(_ capture: SpokenTestCapture, notifyPreempted: Bool = false) async {
        await capture.cancel(notifyPreempted: notifyPreempted)
        stateLock.withLock {
            if voiceState.spokenTestCapture === capture { voiceState.spokenTestCapture = nil }
        }
    }

    func beginSpokenTestListening(
        onWords: @escaping @Sendable (String) -> Void,
        onCancelled: @escaping @Sendable () -> Void = {}
    ) async -> String? {
        // Leaving from here on, while anything below is still waited for, keeps the microphone closed.
        let entry = stateLock.withLock { voiceState.spokenTestGeneration }
        if await isBusyForVoiceTest() {
            return appText("O Versailles já está ouvindo.", "Versailles is already listening.")
        }
        await stopMicrophoneTest()
        let claimed = stateLock.withLock { () -> (earlier: SpokenTestCapture?, generation: UInt64)? in
            guard voiceState.spokenTestGeneration == entry else { return nil }
            voiceState.spokenTestGeneration &+= 1
            return (voiceState.spokenTestCapture, voiceState.spokenTestGeneration)
        }
        guard let (earlier, generation) = claimed else { return nil }
        if let earlier {
            await close(earlier)
            await voiceTestListens(false)
        }
        if await isBusyForVoiceTest() {
            return appText("O Versailles já está ouvindo.", "Versailles is already listening.")
        }
        await ensureSession()
        guard stateLock.withLock({ voiceState.spokenTestGeneration == generation }) else { return nil }
        if await isBusyForVoiceTest() {
            return appText("O Versailles já está ouvindo.", "Versailles is already listening.")
        }
        if let trouble = await whyItCannotHear() { return trouble.why }
        guard stateLock.withLock({ voiceState.spokenTestGeneration == generation }) else { return nil }
        guard let speechToText = stateLock.withLock({ voiceState.speechToText }) else {
            return VoiceProblem.noVoiceChosen.message()
        }
        let pipeline = VoicePipeline(dependencies: .init(
            audioInput: listening.requests,
            speechToText: speechToText,
            hostTime: { WindowsAudioInput.hostTimeNanos() },
            releasedAt: { [tail] in tail.releasedAt }
        ))
        let capture = SpokenTestCapture(pipeline: pipeline, onPreempted: onCancelled)
        let registered = stateLock.withLock { () -> Bool in
            guard voiceState.spokenTestGeneration == generation else { return false }
            voiceState.spokenTestCapture = capture
            return true
        }
        guard registered else { return nil }
        await voiceTestListens(true)
        let stillBeforeStart = stateLock.withLock {
            voiceState.spokenTestGeneration == generation && voiceState.spokenTestCapture === capture
        }
        guard stillBeforeStart else {
            await voiceTestListens(false)
            return nil
        }
        do {
            try await capture.start(locale: Self.speechLocale(), onWords: onWords)
            let stillCurrent = stateLock.withLock { voiceState.spokenTestGeneration == generation && voiceState.spokenTestCapture === capture }
            guard stillCurrent else {
                await capture.cancel()
                await voiceTestListens(false)
                return nil
            }
            return nil
        } catch {
            let stillOurs = stateLock.withLock { () -> Bool in
                guard voiceState.spokenTestCapture === capture else { return false }
                voiceState.spokenTestCapture = nil
                return true
            }
            if stillOurs {
                await voiceTestListens(false)
            }
            return whySpokenTestDidNotListen(error)
        }
    }

    func finishSpokenTestListening() async -> SpokenTestCaptureResult {
        guard let capture = stateLock.withLock({ () -> SpokenTestCapture? in
            voiceState.spokenTestGeneration &+= 1
            defer { voiceState.spokenTestCapture = nil }
            return voiceState.spokenTestCapture
        }) else {
            return .cancelled
        }
        let (transcript, error) = await capture.finish()
        await voiceTestListens(false)
        let text = transcript?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let transcript, !text.isEmpty {
            let grammar = stateLock.withLock { fastPath } ?? makeFastPath(over: catalog)
            if CalculatorDemoResult.opensCalculator(transcript, fastPath: grammar, applications: catalog) {
                return .calculator(await openCalculator())
            }
            return .heardOther(text)
        }
        if let error {
            return .problem(VoiceProblem.describing(error).message())
        }
        return .heardNothing(microphone: nil)
    }

    func cancelSpokenTestListening(forRequest: Bool = false) async {
        guard let capture = stateLock.withLock({ () -> SpokenTestCapture? in
            voiceState.spokenTestGeneration &+= 1
            return voiceState.spokenTestCapture
        }) else { return }
        if !forRequest, await capture.isCancelled { return }
        await close(capture, notifyPreempted: forRequest)
        if !forRequest {
            await voiceTestListens(false)
        }
    }
}
