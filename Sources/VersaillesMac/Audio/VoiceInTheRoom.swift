import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// Who said words heard while this Mac had an output open: what the sound shows (``VoiceEvidence``) and, when that is not
/// enough, whether this Mac was playing those very words (``PlayedWords``). Nil when nobody can tell.
public enum VoiceInTheRoom {
    // The recognizer of what this Mac played is the one of the microphone: a video in another language becomes the same
    // wrong words only when the same one hears both.
    private static let chosen = MacLockedState<[MusicFilter.Microphone: PlayedSpeech]>([:])
    #if canImport(Speech)
    /// The microphone that waits for the name, and is open after a request, has Apple's whatever the person chose.
    private static let window = PlayedSpeech.apple { WakeSettings.load().phrases }
    private static let dictated = PlayedSpeech.apple { PersonalWords.load().words }
    #endif

    /// The recognizer of a microphone. On a Mac only a request's may change.
    static func compareWords(with speech: any SpeechToTextProvider, from microphone: MusicFilter.Microphone = .request) {
        let player = player(of: speech)
        chosen.withValue { $0[microphone] = player }
        #if canImport(Speech)
        if !(speech is AppleSpeechProvider) { dictated?.keepReady(false) }
        #endif
    }

    private static func player(of speech: any SpeechToTextProvider) -> PlayedSpeech? {
        #if canImport(Speech)
        if speech is AppleSpeechProvider { return dictated }
        #endif
        return (speech as? any PlayedSpeechReading).map(PlayedSpeech.parakeet)
    }

    static func player(for microphone: MusicFilter.Microphone) -> PlayedSpeech? {
        #if canImport(Speech)
        if microphone == .wake { return window }
        #endif
        return chosen.read { $0[microphone] }
    }

    /// The agent test mode with a recording: what this Mac plays counts for its words as for those of a microphone.
    public static func hearsARecording(_ isOn: Bool, on filter: MusicFilter = .shared) { filter.hearsARecording(isOn) }

    /// Of a request's microphone: the shortcut's, the one the name opens, and the one open while a request runs.
    public static func measure(_ words: Transcript, using filter: MusicFilter = .shared) async -> MeasuredVoice? {
        await measure(words.text, at: words.wordTimes, from: words.earliestStart, using: filter)
    }

    /// `began`: when the first of them began, when the microphone tells it from the pause in its time (`Transcript.earliestStart`).
    public static func measure(_ words: String, at times: [UInt64]?, from began: UInt64?,
                               using filter: MusicFilter = .shared) async -> MeasuredVoice? {
        await filter.whoSaid(words, at: times, since: began, from: .request, comparingWith: player(for: .request))
    }

    /// ``measure(_:at:from:)`` of words that may still be asked about: nothing of their sound is let go.
    public static func peek(_ words: String, at times: [UInt64]?, from began: UInt64?,
                            using filter: MusicFilter = .shared) async -> MeasuredVoice? {
        await filter.peek(words, at: times, since: began, from: .request, comparingWith: player(for: .request))
    }

    /// The same by the sound alone, at once, of a whole sentence.
    public static func measureBySound(_ words: Transcript, using filter: MusicFilter = .shared) -> MeasuredVoice? {
        filter.whoSaidBySound(words.text, at: words.wordTimes, since: words.earliestStart, from: .request)
    }

    /// Of the microphone that waits for the name, in the open window after a request.
    public static func measure(inTheWindow call: WakeActivation, using filter: MusicFilter = .shared) async -> MeasuredVoice? {
        await filter.whoSaid([call.phrase, call.request].compactMap { $0 }.joined(separator: " "), at: call.wordTimes,
                             from: .wake, comparingWith: player(for: .wake))
    }

    /// The same by the sound alone, at once.
    public static func measureBySound(inTheWindow call: WakeActivation, using filter: MusicFilter = .shared) -> MeasuredVoice? {
        filter.voiceOrigin(ofWordsAt: call.wordTimes, from: .wake).measured
    }

    /// Nobody asks about this call any more: its sound goes away as soon as the microphone is closed.
    public static func decided(_ call: WakeActivation, using filter: MusicFilter = .shared) {
        filter.decided(call.wordTimes, from: .wake)
    }

    /// The person left, the app quits, or the listening was turned off (`sparingARequest`: one that listens now goes on): the sound
    /// kept to judge the last words goes away at once.
    public static func forgetSound(sparingARequest: Bool, using filter: MusicFilter = .shared) {
        filter.forget(sparingARequest: sparingARequest)
    }
}
