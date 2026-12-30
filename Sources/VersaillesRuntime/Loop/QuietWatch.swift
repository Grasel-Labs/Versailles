import Foundation
import VersaillesPlatform

/// Listens for sound of this computer, and for somebody on a call, while a question waits: what there was during an answer is known
/// from before its first word to its last (`during`).
///
/// With a `silencer`, it also makes silence: over sound nobody could prove to be in the room. The first sound found is taken away, and
/// given back at `end()`. So is one that comes out of another output after that, and the music that is left when a call is over; a volume
/// the person raises again meanwhile is theirs (`SoundSilencing`).
actor QuietWatch {
    /// How often to check for a call. Open questions may ask less often.
    static let interval: Duration = .milliseconds(150)
    private static let soundInterval: Duration = .milliseconds(75)
    /// The shortest "sim" in the voice samples at 300 words/min was 185 ms. Leave room for quiet edges.
    static let longestPause: Duration = .milliseconds(150)
    /// The loudspeaker's last word is still in the room this long after it.
    static let echoTail: Duration = .milliseconds(500)

    private let playback: any MediaPlaybackProbing
    private let silencer: (any SoundSilencing)?
    private let question: UUID
    private let callInterval: Duration
    /// How long a verdict waits for a reading, by the real clock: one that does not come back cannot hold the question open.
    private let longestLook: Duration
    private let clock: TextModelWaitClock
    private var now: @Sendable () -> ContinuousClock.Instant { clock.now }
    private var sounds: SignHistory
    private var calls: SignHistory
    private var watching: Task<Void, Never>?
    /// Four 75 ms periods cover a 300 ms reply. Leave one slot for a verdict or a late wakeup.
    private static let maxReadings = 5
    private var readings: [Task<Void, Never>] = []
    private var lastAsked: ContinuousClock.Instant?
    private var checkingCall: Task<Void, Never>?
    private var nextCall = ContinuousClock.now
    /// The question is being read out loud, which the silence would take away too.
    private var isReading: Bool
    private var hasSilenced = false
    /// What came of the last try to silence; nil when there is something new to try it on.
    private var silence: SoundSilence?
    private var isOver = false

    init(_ playback: any MediaPlaybackProbing, silencer: (any SoundSilencing)? = nil, for question: UUID = UUID(), isReading: Bool = false,
         every interval: Duration = QuietWatch.interval, longestPause: Duration = QuietWatch.longestPause,
         longestLook: Duration = SessionCoordinator.longestWait, clock: TextModelWaitClock = .continuous) {
        self.playback = playback
        self.silencer = silencer
        self.question = question
        self.isReading = isReading
        self.callInterval = interval
        self.longestLook = longestLook
        self.clock = clock
        sounds = SignHistory(longestPause: longestPause)
        calls = SignHistory(longestPause: max(longestPause, .milliseconds(500)))
    }

    /// Whoever asked is gone without saying so: the sound comes back all the same.
    deinit {
        watching?.cancel()
        guard let silencer, hasSilenced, !isOver else { return }
        Task { [question] in await silencer.giveBack(after: question) }
    }

    /// `lifetime`: nobody looks after that. Without it, until `end()`.
    func start(for lifetime: Duration? = nil) {
        guard watching == nil, !isOver else { return }
        let last = lifetime.map { now() + $0 }
        let interval = min(callInterval, Self.soundInterval)
        watching = Task { [weak self, now] in
            while !Task.isCancelled, last.map({ now() < $0 }) ?? true {
                let next = ContinuousClock.now + interval
                guard await self?.readSound(periodic: true) != nil else { return }
                try? await Task.sleep(until: next, clock: .continuous)
            }
        }
    }

    /// The question was read to its end, or is not read any more.
    func wasRead() { isReading = false }

    /// The question is over: the sound comes back.
    func end() async {
        isOver = true
        watching?.cancel()
        guard hasSilenced else { return }
        await silencer?.giveBack(after: question)
    }

    /// Whether sound is about to be taken away, and what is said before that has to be said again.
    var isAboutToSilence: Bool { silencer != nil && isReading && !hasSilenced }

    /// What there was during words said just now, or some time ago, as far as somebody looked.
    func during(_ span: SpeechSpan) async -> (sound: AnswerGate.Sign, call: AnswerGate.Sign) {
        guard await lookedInTime() else { return (.unseen, .unseen) }
        return (sounds.during(span), calls.during(span))
    }

    /// What keeps an answer said now from counting; nil when nothing does.
    func obstacle() async -> AnswerSetAside? {
        guard await lookedInTime() else { return .cannotTell }
        if calls.last == .yes { return .mayBeTheCall }
        if sounds.last == .yes { return .mayBeTheComputer }
        if calls.last == .unknown { return .onlyWithTheShortcut }
        return sounds.last == .no && calls.last == .no ? nil : .cannotTell
    }

    /// A call lookup can take longer than the whole answer. Keep sampling sound while it runs.
    private func pollCall() {
        guard !isOver, checkingCall == nil else { return }
        if ContinuousClock.now >= nextCall || sounds.last != .no && silencer != nil && (silence == nil || silence == .silent) {
            _ = checkCall()
        }
    }

    /// The system may never reply. A full queue cannot take a fresh reading, and a late one must
    /// leave the answer to the voice measurement. The readings themselves can still come back.
    private func lookedInTime() async -> Bool {
        guard !isOver, readings.count < Self.maxReadings else { return false }
        let (results, result) = AsyncStream<Bool>.makeStream()
        // Not on the question's clock: one that passes a wait at once would give up before any reading came.
        let deadline = Task { [longestLook] in
            try? await Task.sleep(for: longestLook)
            result.finish()
        }
        defer { deadline.cancel() }
        Task {
            await look()
            result.yield(true)
            result.finish()
        }
        for await checked in results { return checked }
        return false
    }

    /// For the invitation and the verdict, collect a fresh reading of both.
    func look() async {
        await readSound()
        if let checkingCall { await checkingCall.value }
        guard !isOver else { return }
        let check = checkingCall ?? checkCall()
        await check.value
    }

    /// Start the next sample on time, even when a previous answer is slow. Commit in order so that a
    /// quick silence cannot hide an earlier sound. Forced readings wait for their result, including all
    /// earlier samples. A busy poller skips a tick, leaving a gap for the history to judge.
    private func readSound(periodic: Bool = false, known: AnswerGate.Sign? = nil) async {
        while readings.count >= Self.maxReadings, let first = readings.first {
            if periodic { return }
            await first.value
        }
        guard !isOver else { return }
        let before = readings.last, asked = now()
        // There is no new interval to cover while a reading for this very instant is still pending.
        if periodic, before != nil, lastAsked == asked { return }
        lastAsked = asked
        let read = Task<Void, Never> { [weak self, playback, now] in
            let heard = known == nil ? await playback.isAnySoundPlaying() : nil
            let answered = now()
            await before?.value
            await self?.record(heard, known: known, asked: asked, answered: answered, periodic: periodic)
        }
        readings.append(read)
        if !periodic { await read.value }
    }

    private func record(_ heard: Bool?, known: AnswerGate.Sign?, asked: ContinuousClock.Instant, answered: ContinuousClock.Instant,
                        periodic: Bool) {
        readings.removeFirst()
        sounds.note(known ?? sign(heard), asked: asked, answered: answered)
        if periodic { pollCall() }
    }

    private func checkCall() -> Task<Void, Never> {
        nextCall = .now + callInterval
        let check = Task {
            defer { checkingCall = nil }
            await checkCallAndSilence()
        }
        checkingCall = check
        return check
    }

    /// A reading that did not come is one nobody made, and said again it is known. `unknown`, which the shortcut held is enough for, is only
    /// of a system that never tells.
    private func sign(_ heard: Bool?) -> AnswerGate.Sign { heard == nil && playback.saysWhatPlays ? .unseen : .init(heard) }

    private func checkCallAndSilence() async {
        // A call may be silent just now, or come out where nobody hears it here.
        let asked = now()
        var call = sign(await playback.isInACall())
        // The call kept the sound as it was. With nobody on it any more, what is left may be taken away.
        if call == .no, silence == .inACall || silence == .impossible && calls.last != .no { silence = nil }
        let answered = now()
        defer { calls.note(call, asked: asked, answered: answered) }
        let sound = sounds.last
        guard sound != .no else { return }
        // Something is heard again: this is no silence. It may come out of an output that was not in use then.
        if silence == .silent { silence = nil }
        guard let silencer, !isReading, !isOver, silence == nil else { return }
        // The sound of a call, or of what may be one, is left as it is.
        let came: SoundSilence
        switch call {
        case .yes: came = .inACall
        case .unknown, .unseen: came = .impossible
        case .no:
            hasSilenced = true
            came = await silencer.silence(for: question)
        }
        silence = came
        // It went on until now, however long that took.
        await readSound(known: sound)
        if came == .inACall { call = .yes }
        // It ended meanwhile, and gave back what was not taken yet.
        if isOver { return await silencer.giveBack(after: question) }
        guard came == .silent else { return }
        // One output is silent now. Another may play on.
        await readSound()
    }
}

/// What was seen of one thing, look after look.
struct SignHistory {
    typealias Instant = ContinuousClock.Instant
    /// Looks one after another that saw the same.
    private struct Stretch {
        let sign: AnswerGate.Sign
        let from: Instant
        /// A silent sample may have been taken as late as the end of its query.
        let latestStart: Instant
        var to: Instant
    }

    /// With this much time between two looks, nobody knows what came and went.
    let longestPause: Duration
    private var stretches: [Stretch] = []

    init(longestPause: Duration) { self.longestPause = longestPause }

    var last: AnswerGate.Sign { stretches.last?.sign ?? .unseen }

    /// A look takes a moment: silence is sure of when it was asked for, and anything else may be of the whole of it.
    mutating func note(_ sign: AnswerGate.Sign, asked: Instant, answered: Instant) {
        // To bridge two silences, allow for the first being read at its start and the next at its end.
        let latestStart = sign == .no ? answered : asked
        let seen = sign == .no ? asked : answered
        if let last = stretches.last, last.sign == sign, latestStart - last.to < longestPause {
            stretches[stretches.count - 1].to = max(last.to, seen)
        } else {
            stretches.append(Stretch(sign: sign, from: asked, latestStart: latestStart, to: seen))
        }
    }

    /// What there was during `span`. What began after its end, or was over before it by more than `SpeechSpan.slack`, had nothing to do
    /// with it; when nobody looked at the right moment, nobody knows.
    func during(_ span: SpeechSpan) -> AnswerGate.Sign {
        guard let began = span.firstBegan, let from = span.soundFrom, let first = stretches.first, first.from <= began else { return .unseen }
        var found: Set<AnswerGate.Sign> = []
        for (index, stretch) in stretches.enumerated() {
            let before = index > 0 ? stretches[index - 1] : nil, after = index + 1 < stretches.count ? stretches[index + 1] : nil
            // It may have begun as soon as nothing was last seen, and have gone on until nothing was seen again.
            if let before, before.to >= span.end { break }
            if let before, stretch.latestStart - before.to >= longestPause, stretch.latestStart > from { found.insert(.unseen) }
            // A quiet reading only bounds the previous stretch at its reply, not when it was asked.
            if stretch.to >= from || after.map({ $0.latestStart > from }) ?? true { found.insert(stretch.sign) }
        }
        // Nobody has looked since.
        if let last = stretches.last, last.to < span.end, span.end - last.to >= longestPause { found.insert(.unseen) }
        return [.yes, .unseen, .unknown].first(where: found.contains) ?? .no
    }
}
