import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

// Called by the name.
extension WindowsSessionAssembly {
    /// Between requests. It shows itself, so it needs somewhere to.
    func listenForTheName(showingOn uiHost: WindowsUIHost) -> NameListening { NameListening(app: callsByName(showingOn: uiHost), tail: tail) }

    func callsByName(showingOn uiHost: WindowsUIHost) -> NameListening.App {
        let tail = tail
        let model: @Sendable () -> WindowsParakeet.Phase = { [weak self] in self?.modelOfTheVoice ?? .out }
        return .init(
            recognizer: { [weak self] in self?.nameRecognizer() },
            microphone: { NameMicrophone(tail: tail, model: model) },
            knownVoiceLevel: { MicrophoneVoiceMemory().level },
            soundPlaying: { CoreAudioPlaybackProbe.anotherProcessIsAudible() },
            whoSaid: { [weak self] in await self?.whoSaid([$0.phrase, $0.request].compactMap { $0 }.joined(separator: " "), at: $0.wordTimes) },
            isOrder: { [weak self, recentRequest] in
                recentRequest.isAnswered(byName: $0) || self?.stateLock.withLock { self?.fastPath }?.isAnOrderHeardWrong($0) == true
            },
            nameSound: SoundOfTheName.inTheApp(),
            actsAtOnce: { [weak self] in
                guard let self, let local = stateLock.withLock({ self.fastPath }) else { return false }
                return HeardVoice.actsAtOnce($0, calledByName: true, fastPath: local, locale: WakeSettings.recognizerLocale())
            },
            show: { [weak self] in
                // A browser builds its page only when asked: by the end of the sentence it is there.
                self?.personCalled()
                uiHost.overlayShow(stateCode: WindowsOverlay.stateCode(for: .listening), detail: $0)
            },
            level: { uiHost.setAudioLevel($0) },
            hide: { [weak self] in Task { if await self?.currentSession()?.state == .idle { uiHost.overlayHide() } } },
            open: { [weak self] in await self?.called($0, locks: $1) ?? false },
            isResting: { [weak self] in await self?.isResting() ?? true },
            requestMicrophoneOpened: { [microphone] in for await _ in microphone.level { return } },
            model: model,
            tellNotListening: { [weak self] in
                self?.uiOverlay?.showNotice(WakeSettingsText.notListeningTitle(), WakeSettingsText.notListeningDetail(.recognizerFailed, on: .linux)) == true
            },
            locks: { [voiceSession] in voiceSession.locks })
    }

    /// Nil with no model on this computer.
    func nameRecognizer() -> (any WakeRecognizer)? {
        guard let engine = parakeetInUse() else { return nil }
        // In the memory before anybody calls, and tried again when it could not load.
        engine.prepare()
        // Whichever is in use when somebody speaks.
        return SpeechProviderWakeRecognizer(provider: WindowsParakeetProvider(hear: { [weak self] in
            guard let engine = self?.parakeetInUse() else { throw VersaillesError.providerUnavailable("No voice model") }
            return try await engine.read($0)
        }, reserve: nil), isOnDevice: true)
    }

    /// Somebody said the name. With a request it is done, and otherwise listened to. False: something else goes on, or the screen
    /// locked since `locks`.
    func called(_ call: WakeActivation, locks: Int) async -> Bool {
        let presses = voiceSession.presses
        await ensureSession()
        guard call.phrase != nil || call.isByTheSound, let session = currentSession(), let voice = stateLock.withLock({ voiceState.called }) else { return false }
        guard await isResting(), voiceSession.isPresent(since: locks) else { return false }
        // Heard just before the setup's test began: the call has the microphone.
        await cancelSpokenTestListening(forRequest: true)
        guard let request = call.request, !request.isEmpty else {
            // They went on talking and none of it was written: the microphone of the request hears it again. Not with a name that
            // was written as something else, which would be part of the request.
            let goesFirst = voiceSession.nameGoesFirst(since: presses) {
                if call.isUnfinished, !call.isByTheSound, tail.offersACall { tail.hearTheCallAgain() }
            }
            guard goesFirst else { return false }
            await LinuxVoiceSession.$asked.withValue(locks) {
                await voice.press(by: call.origin) { await session.beginListening(locale: nil) }
            }
            return true
        }
        voice.converse()
        let now = Date()
        var transcript = Transcript(id: UUID(), text: request, isFinal: true, locale: Self.speechLocale(), startedAt: now, updatedAt: now,
                                    providerID: "windows-parakeet", origin: call.origin, soundWhileSaid: call.soundWhileSaid,
                                    isJudgedRequest: call.isByTheSound)
        transcript.wordTimes = call.wordTimes
        transcript.measured = call.measured
        await LinuxVoiceSession.$asked.withValue(locks) { await session.runTurn(transcript: transcript) }
        return true
    }

    func isResting() async -> Bool {
        guard let session = currentSession() else { return true }
        let state = await session.state, isReadingAloud = await session.isReadingAloud
        return [.idle, .interrupted, .error].contains(state) || isReadingAloud
    }

    /// "Manter a voz sempre pronta" or "Acionar pela voz" changed.
    func voiceSettingsChanged() async {
        if let parakeet = parakeetInUse() {
            if VoiceModelResidency.keepVoiceModelLoaded() || WakeSettings.load().isActive { parakeet.prepare() } else { parakeet.mayLeave() }
        }
        await names?.apply()
    }
}
