import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// What the voice and its tests keep, behind `stateLock`.
struct VoiceState {
    /// Of the session.
    var called: CalledVoiceIO?
    var spokenTestCapture: SpokenTestCapture?
    /// One more at each test and at each end of one: what was asked before is not done after.
    var spokenTestGeneration: UInt64 = 0
    /// What hears the requests, for the setup's test to hear the same way. Nil with nobody to hear.
    var speechToText: (any SpeechToTextProvider)?
    var parakeet: WindowsParakeet?
}

/// The microphone of the test in Settings, written down while its level is measured.
private struct HeardWhileTested: AudioInput {
    let microphone: any AudioInput, recognizer: any SpeechToTextProvider, locale: String
    let heard: @Sendable (String) -> Void

    var level: AsyncStream<Float> { microphone.level }
    var latency: Duration { microphone.latency }
    func stop() async { await microphone.stop() }

    func start(_ configuration: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        let audio = try await microphone.start(configuration)
        let (chunks, onward) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        Task {
            let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
            let session = try? await recognizer.makeSession(locale: locale, format: format)
            let words = session.map { session in
                Task { for try await transcript in session.transcripts where !transcript.text.isEmpty { heard(transcript.text) } }
            }
            do {
                for try await chunk in audio {
                    onward.yield(chunk)
                    try? await session?.append(chunk)
                }
                onward.finish()
            } catch {
                onward.finish(throwing: error)
            }
            await session?.cancel()
            _ = await words?.result
        }
        return chunks
    }
}

// The tests of the voice that Settings and the welcome offer.
extension WindowsSessionAssembly {
    /// The shortcut and the words that Settings asks of the voice.
    func join(_ settings: WindowsSettings) { voiceSession.joins(settings) }

    /// Who writes down the test in Settings: the model on this computer and no other, as the page says.
    var hearsTheMicrophoneTest: (any SpeechToTextProvider)? {
        test.recognizer ?? (hearsHere ? parakeetInUse().map { ParakeetSentences(hear: $0.read) } : nil)
    }

    /// For the test in Settings: how loud the microphone hears, for a minute at most. Nothing of it is kept.
    func beginMicrophoneTest(
        with microphone: any AudioInput & AnyObject = WindowsAudioInput(), onLevel: @escaping @Sendable (Int) -> Void,
        onEnded: @escaping @Sendable (Bool) -> Void
    ) async -> MicrophoneTestStartResult {
        guard voiceSession.testBegins(with: microphone) else { return .failed }
        var input: any AudioInput = microphone
        if let settings = voiceSession.settings {
            settings.heardInTheMicrophoneTest("")
            if let recognizer = hearsTheMicrophoneTest {
                input = HeardWhileTested(microphone: microphone, recognizer: recognizer, locale: Self.speechLocale()) {
                    settings.heardInTheMicrophoneTest($0)
                }
            }
        }
        let capture = MicrophoneTestCapture(input: input)
        do {
            // Whoever locks the screen, or gives the test up, closes the microphone, and that ends the capture: until then nobody
            // but this closure holds it.
            try await capture.start(onLevel: onLevel) { [voiceSession, capture] failed in
                withExtendedLifetime(capture) { voiceSession.testEnded(microphone) }
                onEnded(failed)
            }
        } catch {
            voiceSession.testEnded(microphone)
            return .failed
        }
        // It may have been closed before it opened.
        guard voiceSession.isTest(microphone) else {
            await capture.stop()
            return .failed
        }
        return .started
    }

    /// Without a voice on this computer nobody waits for the name.
    func wakeTestSnapshot() -> WindowsWakeTestSnapshot { .init(unavailability: voiceModels.inUse == nil ? .speechModelNotInstalled : nil) }

    func stopMicrophoneTest() async { await voiceSession.takeTest()?.stop() }

    // MARK: - What the setup's test by speaking asks (`WindowsSessionAssembly+SpokenTest.swift`)

    func isBusyForVoiceTest() async -> Bool {
        if isConversing || isWaitingForWords { return true }
        guard let session = currentSession() else { return false }
        return !(await session.state.isResting)
    }

    /// Nobody waits for the name while the test has the microphone.
    func voiceTestListens(_ listens: Bool) async { await names?.changed(to: listens ? .listening : .idle) }

    /// Before the microphone: with nothing to understand it, or no microphone, it would only end in "couldn't start listening".
    func whyItCannotHear() async -> VoiceTrouble? {
        let hasVoice = hearsSpeech
        // What only matters without a voice is not read at every press of the shortcut.
        let online = hasVoice ? nil : (try? configurationStore.load()).flatMap(WindowsProviderForm.speech)
        var hasItsKey = false
        if let ref = online?.secretRef { hasItsKey = (try? await secrets.secret(for: ref)) != nil }
        return VoiceTrouble.known(hasVoice: hasVoice, online: online, hasItsKey: hasItsKey,
                                  microphone: microphone.isThere ? .granted : .unknown, on: .linux)
    }

    func whySpokenTestDidNotListen(_ error: any Error) -> String {
        LinuxSpeech.whyItFailed(error) ?? VoiceProblem.describing(error).message()
    }
}
