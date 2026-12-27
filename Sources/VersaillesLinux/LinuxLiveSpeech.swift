import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

// What the person is saying, while they say it: the words on the pill, and what runs before the end (`WindowsLiveSpeech`).
extension WindowsSessionAssembly {
    /// `tell`: the session came to rest, and its events do not say it.
    func actBeforeTheEnd(of coordinator: SessionCoordinator, over voice: CalledVoiceIO, tell: @escaping @Sendable (AgentState) async -> Void) async {
        voice.live = await WindowsLiveSpeech(
            over: voice, session: coordinator, pill: overlay,
            grammar: { [weak self] in
                guard let self, let fastPath = stateLock.withLock({ self.fastPath }) else { return nil }
                return (fastPath, { [catalog] in catalog.snapshot().map(\.displayName) }, { [recentRequest] in recentRequest.line() })
            },
            isRequest: { [weak self] in self?.isForTheConversation($0, soundPlaying: $1) ?? false },
            frontmostApplication: { [accessibility] in (try? await accessibility.frontmostApplication())?.bundleID },
            tell: tell)
    }

    /// The session does not read its voice (`start(monitorVoice: false)`): what ran before the end of a sentence is not run again, an answer
    /// is of the question that was there as it was said, and a question may open a microphone of its own.
    func hear(_ events: AsyncStream<VoiceEvent>, of voice: CalledVoiceIO, for coordinator: SessionCoordinator) async {
        for await event in events {
            guard case let .transcript(words) = event else {
                await coordinator.handleVoiceEvent(event)
                continue
            }
            guard words.isFinal else {
                await show(words, of: voice, over: coordinator)
                await coordinator.handleVoiceEvent(event)
                continue
            }
            let (wasTaken, question) = (voice.wasTaken(words), voice.question(of: words))
            await voice.whileItCounts(words) {
                if voice.isConversing, StopPhrases.endsTheConversation(words.text) {
                    await endConversation(by: .voice)
                } else if !wasTaken, let question {
                    // The question may be gone when they get here: an answer is then nobody's, and no request.
                    await coordinator.handleAnswer(words, to: question)
                } else if !wasTaken {
                    await coordinator.handleVoiceEvent(event)
                } else if await voice.live?.lastThatRan == words.id {
                    // Its partials get to the session only now: without its end after them, the answer that comes next would be taken as
                    // begun with it, before the question.
                    await coordinator.endUtterance()
                }
                await voice.live?.handedOver()
                // "Para" ends "Which one?" too, with nothing running to stop.
                if StopPhrases.stopsTheAssistant(words.text) { await coordinator.dropWhichOne() }
            }
        }
    }

    /// The person sees what is understood as they speak. Not what a film says in the microphone that is open after a request.
    /// Nor over a question, which is there to be answered.
    private func show(_ words: Transcript, of voice: CalledVoiceIO, over coordinator: SessionCoordinator) async {
        guard words.text.contains(where: \.isLetter), !voice.isOverSound || voice.listensFor != .conversation,
              voice.isMidRequest || voiceSession.invocation.state.withLock({ $0.session }) == .listening,
              await coordinator.pendingQuestion == nil, voice.stillHears(words) else { return }
        await overlay.show(state: .listening, detail: WindowsOverlay.drawn(words.text))
    }

    /// The person ends it, by word: what runs stops with it.
    private func endConversation(by source: InterruptSource) async {
        recentRequest.forget()
        await endListening()
        await voiceOfTheSession?.live?.leave()
        await currentSession()?.interrupt(source: source)
    }
}
