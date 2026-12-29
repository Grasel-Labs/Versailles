import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

/// A speech recognizer that runs on this Mac: no model behind a network, no audio leaving the machine.
///
/// Only such a recognizer may serve `StopOnlyListener`, so the type itself keeps a cloud recognizer out of the
/// stop-only microphone. Conform a provider only when that is true of every session it makes.
public protocol OnDeviceSpeechRecognizing: SpeechToTextProvider {}

/// What the stop-only microphone can make of speech while a continuous scroll runs: stop it, or turn it round.
public enum ContinuousVoiceCommand: Hashable, Sendable {
    /// "pare", "para", "chega", "stop".
    case stop
    /// "agora role para cima", "sobe", "desce", "scroll down": the same loop, the other way.
    case direction(up: Bool)
    /// "Versailles, sim", or "confirmar" while a question waits. Only words that are nothing but an answer.
    case answer(SpokenAnswer)
}

/// Reads what the stop-only microphone heard as a `ContinuousVoiceCommand`. In doubt it is a stop: a false stop only
/// ends a scroll early.
///
/// - A stop word anywhere stops, whatever comes after it: "para de descer", "chega de rolar", "stop scrolling down".
///   The way the recognizer misspells "pare" (`StopPhrases.recognizerSpellings`) counts.
/// - "para cima" and "para baixo" are always a direction: they have no other reading.
/// - Any other "para" is a preposition only right after a verb of motion in the same sentence ("vai para o fim").
///   With a full stop between them ("Continua. Para."), or no such verb, it is the verb.
/// - "role para", the recognizer still writing, is not decided yet (`Reading.unfinished`). A "para" with no such verb
///   stops at once, even if "cima" was coming: stopping fast is worth more.
/// - After a verb of motion that names no direction, the top of the page is up and its end is down: "volta para o
///   topo", "vai para o fim".
public enum ContinuousCommandSpotter {
    /// What a text says so far.
    enum Reading: Hashable, Sendable {
        case command(ContinuousVoiceCommand)
        /// It ends in a "para" that the next word makes a direction or, if none comes, leaves a stop.
        case unfinished
        /// An answer. The next word may change it until `isOver`: "pode", before "mandar" or "parar".
        case answer(HeardAnswer, isOver: Bool)
        case nothing
    }

    struct HeardAnswer: Hashable {
        /// Without the name.
        var words: String
        var isByName: Bool
        /// Its first word in the text (`WakeText.tokens`): the name, when there is one.
        var first: Int
    }

    static let upWords: Set<String> = ["sobe", "subindo", "subir", "suba", "up", "upward", "upwards"]
    static let downWords: Set<String> = ["desce", "descendo", "descer", "desca", "down", "downward", "downwards"]
    /// Places that say the way after one of `motionVerbs`. After "sobe" they do not: "sobe até o fim" goes up.
    static let topWords: Set<String> = ["topo", "inicio", "comeco", "top"]
    static let bottomWords: Set<String> = ["fim", "final", "bottom"]
    /// Verbs of motion that name no direction of their own.
    static let motionVerbs: Set<String> = [
        "rola", "role", "rolar", "rolando", "enrola", "enrolando", "volta", "volte", "voltar", "vai", "va", "ir",
        "vamos", "continua", "continue", "segue", "siga", "vira", "vire", "muda", "mude", "inverte", "inverta",
        "move", "mova", "scroll", "scrolling", "go",
    ]
    /// Of those, the ones that go on with what was being done: "continua para a página" is no place to go to.
    private static let continuingVerbs: Set<String> = ["continua", "continue"]
    private static let prepositions: Set<String> = ["para", "pra", "pro"]
    /// What may follow the "para" of a place right after a verb of motion: "vai para o fim", "volta para trás".
    private static let placeOpeners: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "la", "frente", "tras", "esquerda", "direita",
    ]
    private static let sentenceEnds: Set<Character> = [".", "!", "?", "…", ";", "\n"]

    /// The command in `text`; nil when there is none, or none yet. `isFinal`: no more words are coming.
    public static func command(
        in text: String, isFinal: Bool = false, config: FastPathConfig = .default
    ) -> ContinuousVoiceCommand? {
        guard case let .command(command) = reading(of: text, isFinal: isFinal, config: config) else { return nil }
        return command
    }

    static func reading(of text: String, isFinal: Bool = false, config: FastPathConfig = .default) -> Reading {
        var latest = Reading.nothing
        var rest = Substring(text)
        while !rest.isEmpty {
            let end = rest.firstIndex(where: sentenceEnds.contains)
            let sentence = String(rest[..<(end ?? rest.endIndex)])
            rest = end.map { rest[rest.index(after: $0)...] } ?? ""
            switch read(sentence, isOver: end != nil || isFinal, config: config) {
            case .command(.stop): return .command(.stop)
            case .nothing: continue
            case let reading: latest = reading
            }
        }
        return latest
    }

    /// One sentence. `isOver`: it ended, so a "para" at its end waits for nothing.
    private static func read(_ sentence: String, isOver: Bool, config: FastPathConfig) -> Reading {
        let words = TextNormalizer.words(TextNormalizer.normalize(sentence))
            .map { StopPhrases.recognizerSpellings[$0] ?? $0 }
        if StopPhrases.isStopSaidAlone(words) { return .command(.stop) }
        let phrases = config.stopPhrases.map(TextNormalizer.words).filter { $0.count > 1 && $0[0] != "para" }
        var reading = Reading.nothing
        /// The verb of motion whose direction may still come.
        var verb: Int?
        /// A verb of `motionVerbs` whose place ("o topo") may still come.
        var placeMayCome = false
        var negated = false
        var index = 0
        while index < words.count {
            let word = words[index]
            let next = index + 1 < words.count ? words[index + 1] : nil
            if prepositions.contains(word) {
                if let next, let up = way(next) {
                    reading = .command(.direction(up: up))
                    verb = nil
                    placeMayCome = false
                    index += 2
                    continue
                }
                if word == "para" {
                    guard let motion = verb else { return .command(.stop) }
                    guard let next else { return isOver ? .command(.stop) : .unfinished }
                    guard motion == index - 1, !continuingVerbs.contains(words[motion]), placeOpeners.contains(next),
                          index + 2 >= words.count || words[index + 2] != "rolagem"
                    else { return .command(.stop) }
                    verb = nil
                }
            } else if StopPhrases.stopVerbs.contains(word)
                        || phrases.contains(where: { words[index...].starts(with: $0) }) {
                return .command(.stop)
            } else if let up = way(word) {
                if verb != nil { reading = .command(.direction(up: up)) }
                verb = nil
                placeMayCome = false
            } else if placeMayCome, topWords.contains(word) || bottomWords.contains(word) {
                reading = .command(.direction(up: topWords.contains(word)))
                verb = nil
                placeMayCome = false
            } else if upWords.contains(word) || downWords.contains(word) {
                reading = .command(.direction(up: upWords.contains(word)))
                verb = index
                placeMayCome = false
            } else if motionVerbs.contains(word) {
                verb = index
                placeMayCome = true
            } else if negated, word == "mais" || word == "anymore", reading != .nothing || verb != nil {
                // "não desce mais", "don't scroll down anymore".
                return .command(.stop)
            } else if word == "nao" || word == "don" || word == "dont" {
                negated = true
            }
            index += 1
        }
        return reading
    }

    /// "cima" and "baixo": the way to go, after "para" or a verb of motion ("em cima" is neither). True is up.
    private static func way(_ word: String) -> Bool? {
        switch word {
        case "cima": true
        case "baixo": false
        default: nil
        }
    }
}

/// Reads a stop while a request runs. Unlike a scroll, a request says and plays things of its own, and stopping it by
/// mistake loses work: "para a Ana", "ela chega amanhã" and "pausa a música" are no stop.
enum RequestStopSpotter {
    /// Said by nobody who does not want something to stop, when it is an order (`isNoOrder`).
    private static let sure: Set<String> = ["pare", "stop", "cancela", "cancele", "cancel", "interrompe", "aborta", "abort", "halt"]
    /// A stop only when nothing follows, or what follows only says of what ("para com isso", "chega de rolar").
    private static let whenLast: Set<String> = StopPhrases.stopVerbs.union(["basta", "enough"]).subtracting(sure)
    private static let insisting: Set<String> = ["agora", "ai", "ja", "tudo", "por", "favor", "now", "please"]
    private static let demonstratives: Set<String> = ["isso", "isto", "that", "this", "it"]
    /// With a question on the screen these answer it, and only when nothing follows: "cancela a reunião de amanhã" is
    /// about something else.
    private static let refusals: Set<String> = ["cancela", "cancele", "cancel"]

    /// The same, and an answer to the question on the screen: after one of `names`, or alone while `question` waits.
    /// `pauses`: after how many words the person was silent. `before`: how many of them were said before the question came. `opening`: the
    /// word that opens the last sentence, which is all that an approval is read in.
    static func reading(
        of text: String, isFinal: Bool, names: WakePhraseDetector?, pauses: Set<Int> = [], question: ExpectedAnswer? = nil, before: Int = 0,
        opening: Int = 0
    ) -> ContinuousCommandSpotter.Reading {
        let opening = max(before, opening)
        let called = names?.wordsAfterTheLastName(in: text, pauses: pauses)
        func answer(_ heard: ContinuousCommandSpotter.HeardAnswer) -> ContinuousCommandSpotter.Reading {
            guard let question, heard.first > opening, ConfirmationMatcher.mayApprove(heard.words, to: question.act),
                  !leadsToAnAnswer(text, from: opening, to: heard.first, pauses: pauses, names: names, question: question)
            else { return .answer(heard, isOver: isFinal) }
            // The whole sentence, for the gate: its last word alone could mean the opposite.
            let sentence = String(text[WakeText.tokens(in: text)[opening].range.lowerBound...])
            return .answer(.init(words: sentence, isByName: false, first: opening), isOver: isFinal)
        }
        func byName(_ words: String) -> ContinuousCommandSpotter.Reading {
            let count = WakeText.tokens(in: text).count - WakeText.tokens(in: words).count
            return answer(.init(words: words, isByName: true, first: max(0, count - 1)))
        }
        let reading = reading(of: text, isFinal: isFinal, isAsked: question != nil)
        // "Cancela isso" ends the whole request, and not only what is asked.
        func answers(_ words: String) -> Bool {
            ConfirmationMatcher.isAnswer(words, to: question?.act) || question != nil && reading != .command(.stop) && ConfirmationMatcher.isRefusal(words)
        }
        if question != nil, let called, answers(called), let no = ConfirmationMatcher.refusal(before: called, in: text) {
            return .answer(.init(words: no, isByName: true, first: 0), isOver: isFinal)
        }
        if question != nil, reading == .nothing, let no = refusal(in: text, pauses: pauses, after: before, opening: opening) { return .answer(no, isOver: isFinal) }
        if let called, answers(called) { return byName(called) }
        guard let question else { return reading }
        if let heard = answerAlone(in: text, pauses: pauses, question: question), answers(heard.words) { return answer(heard) }
        // "Versailles, não, o da Débora": with the question on the screen, nobody else hears who asked by name.
        if reading == .nothing, let called, question.act?.isCorrected(by: called) == true { return byName(called) }
        return reading
    }

    /// "Não. Sim.": what refuses in any part of what was said since the question came, whatever comes after it. A part that opens or ends as a
    /// refusal ("não, acho que era outro", "acho que não") takes the place of a yes behind it in the same sentence, and refuses nothing by itself.
    private static func refusal(in text: String, pauses: Set<Int>, after before: Int, opening: Int) -> ContinuousCommandSpotter.HeardAnswer? {
        let tokens = WakeText.tokens(in: text)
        let starts = tokens.indices.dropFirst(before).filter { index in
            index == before || pauses.contains(index) || openers.contains(tokens[index].normalized)
                || text[tokens[index - 1].range.upperBound..<tokens[index].range.lowerBound].contains { ".;!?\u{2026}\n".contains($0) }
        }
        let parts = zip(starts, starts.dropFirst() + [tokens.count]).map { start, end in
            ContinuousCommandSpotter.HeardAnswer(
                words: String(text[tokens[start].range.lowerBound..<tokens[end - 1].range.upperBound]), isByName: false, first: start)
        }
        return parts.first { ConfirmationMatcher.isRefusal($0.words) } ?? parts.dropLast().first {
            $0.first >= opening && (ConfirmationMatcher.opensWithARefusal($0.words)
                || WakeText.tokens(in: $0.words).last.map { negations.contains($0.normalized) } == true)
        }
    }

    /// An answer that is all that was said since the last silence. Two things may come right before it: a "sim" (the
    /// recognizer writes one over a noise), and the question the assistant was reading out, heard back.
    private static func answerAlone(
        in text: String, pauses: Set<Int>, question: ExpectedAnswer
    ) -> ContinuousCommandSpotter.HeardAnswer? {
        let tokens = WakeText.tokens(in: text)
        let start = pauses.filter { $0 < tokens.count }.max() ?? 0
        let aloud = question.aloud.map { WakeText.tokens(in: $0).map(\.normalized) } ?? []
        // From the end: the fewest words that answer are the ones whose voice has to be the person's.
        for first in (start..<tokens.count).reversed() {
            let words = String(text[tokens[first].range.lowerBound..<tokens[tokens.count - 1].range.upperBound])
            let before = tokens[start..<first].map(\.normalized)
            // "Pare" stops the request, as without a question. The mark that makes it a question comes after the last word.
            guard ConfirmationMatcher.isAnswerAlone(String(text[tokens[first].range.lowerBound...]), to: question.act), !stopsTheRequest(words),
                  before.allSatisfy(openers.contains) || isRead(before, from: aloud, toApprove: !ConfirmationMatcher.isRefusal(words)) else { continue }
            return .init(words: words, isByName: false, first: first)
        }
        return nil
    }

    private static let openers: Set<String> = ["sim", "yes", "ok"]
    private static let answerFiller: Set<String> = ["hum", "hmm", "hm", "e", "eh", "ah", "entao", "ta", "well", "uh"]
    private static let negations: Set<String> = [
        "nao", "nem", "nunca", "jamais", "sem", "not", "no", "never", "don", "dont", "don't", "without",
    ]

    /// Whether an answer may follow the words of `text` from `first` to `end`: from pause to pause, none of them is somebody's own sentence.
    static func leadsToAnAnswer(
        _ text: String, from first: Int, to end: Int? = nil, pauses: Set<Int>, names: WakePhraseDetector?, question: ExpectedAnswer
    ) -> Bool {
        let tokens = WakeText.tokens(in: text), end = end ?? tokens.count
        let aloud = question.aloud.map { WakeText.tokens(in: $0).map(\.normalized) } ?? []
        if isRead(tokens[first..<end].map(\.normalized), from: aloud) { return true }
        let starts = [first] + pauses.filter { $0 > first && $0 < end }.sorted()
        return zip(starts, starts.dropFirst() + [end]).allSatisfy { start, next in
            let part = String(text[tokens[start].range.lowerBound..<(next < tokens.count ? tokens[next].range.lowerBound : text.endIndex)])
            let words = tokens[start..<next].map(\.normalized)
            return !ConfirmationMatcher.isRefusal(part) && (words.allSatisfy { openers.contains($0) || answerFiller.contains($0) }
                || isRead(words, from: aloud) || answerAlone(in: part, pauses: [], question: question) != nil
                || names?.wordsAfterTheName(in: "\(part), sim") == "sim")
        }
    }

    private static func stopsTheRequest(_ words: String) -> Bool {
        reading(of: words, isFinal: true, isAsked: false) == .command(.stop)
            && !WakeText.tokens(in: words).contains { refusals.contains($0.normalized) || $0.normalized == "cancelar" }
    }

    /// Whether `words` are the assistant's, from a question it reads out. The recognizer may miss one in four; before an
    /// approval, not the last, nor a "não": "ele vai" and "não" are said by somebody.
    private static func isRead(_ words: [String], from aloud: [String], toApprove: Bool = true) -> Bool {
        guard words.count >= min(3, aloud.count), let last = words.last else { return false }
        if toApprove, !aloud.contains(last) || words.contains(where: { negations.contains($0) && !aloud.contains($0) }) { return false }
        return words.count(where: aloud.contains) * 4 >= words.count * 3
    }

    /// `isAsked`: a question waits, and `refusals` are for it.
    static func reading(of text: String, isFinal: Bool, isAsked: Bool = false) -> ContinuousCommandSpotter.Reading {
        let sure = isAsked ? Self.sure.subtracting(refusals) : Self.sure
        let whenLast = isAsked ? Self.whenLast.union(refusals) : Self.whenLast
        // A pause parts "não, cancela", which stops, from "não cancele".
        let clauses = text.split(whereSeparator: { ",;:.!?…".contains($0) }).map { clause in
            TextNormalizer.words(TextNormalizer.normalize(String(clause))).map { StopPhrases.recognizerSpellings[$0] ?? $0 }
        }
        for words in clauses where words.indices.contains(where: { sure.contains(words[$0]) && !isNoOrder(words, at: $0) }) {
            return .command(.stop)
        }
        guard let words = clauses.last(where: { !$0.allSatisfy(insisting.contains) }) else { return .nothing }
        if let last = words.lastIndex(where: { !insisting.contains($0) }), whenLast.contains(words[last]), !isNoOrder(words, at: last) {
            return isFinal ? .command(.stop) : .unfinished
        }
        if words.indices.contains(where: {
            whenLast.contains(words[$0]) && !isNoOrder(words, at: $0)
                && (saysOfWhat(words[($0 + 1)...]) || isAsked && refusals.contains(words[$0]) && isOnlyThis(words[($0 + 1)...]))
        }) || rejects(words) {
            return .command(.stop)
        }
        // Its stop word forbids or tells, so the clause gives nothing up either: "nunca cancele".
        if words.indices.contains(where: { (sure.contains(words[$0]) || whenLast.contains(words[$0])) && isNoOrder(words, at: $0) }) {
            return .nothing
        }
        // "deixa" may still become "deixa a janela aberta".
        if RequestRefusal.withdrawnTail(words) > 0 || RequestRefusal.dropsRequest(words.joined(separator: " ")) {
            return isFinal ? .command(.stop) : .unfinished
        }
        return .nothing
    }

    /// The verb at `index` tells, forbids or offers instead of ordering.
    private static func isNoOrder(_ words: [String], at index: Int) -> Bool {
        let word = words[index]
        let before = index > 0 ? words[index - 1] : "", earlier = index > 1 ? words[index - 2] : ""
        let after = index + 1 < words.count ? words[index + 1] : "", later = index + 2 < words.count ? words[index + 2] : ""
        // "nunca pare", "sem parar", "don't stop".
        if ["nunca", "jamais", "sem", "never", "dont", "don't", "not", "non", "without"].contains(before) { return true }
        if before == "t", ["don", "can", "won", "doesn", "didn"].contains(earlier) { return true }
        // Portuguese forbids with the subjunctive: "não pare", "não cancele". "Não cancela" may be a "não" and an order.
        if before == "nao", ["pare", "cancele", "para", "parar"].contains(word) { return true }
        // "você cancela", "it stops", but "can you stop" asks for it.
        if ["voce", "vc", "ele", "ela", "gente", "you", "it", "he", "she", "we", "they"].contains(before),
           !["can", "could", "would", "will"].contains(earlier) { return true }
        // "cancela quando quiser", "cancel anytime": whenever, so not now.
        if ["quando", "se", "anytime", "whenever", "when", "if"].contains(after) { return true }
        if after == "any" && later == "time" || after == "a" && later == "qualquer" { return true }
        // "pare para pensar", "stop to think".
        return (["para", "pra"].contains(after) && later.count > 2 && later.hasSuffix("r")) || (after == "to" && !later.isEmpty)
    }

    /// "cancela isso", "cancel that please".
    private static func isOnlyThis(_ rest: ArraySlice<String>) -> Bool {
        rest.first.map(demonstratives.contains) == true && rest.dropFirst().allSatisfy(insisting.contains)
    }

    /// "com isso", "disso", "de rolar", "of this".
    private static func saysOfWhat(_ rest: ArraySlice<String>) -> Bool {
        guard let first = rest.first else { return false }
        if ["disso", "disto"].contains(first) { return true }
        guard let second = rest.dropFirst().first else { return false }
        switch first {
        case "com", "with", "of": return demonstratives.contains(second)
        case "de": return demonstratives.contains(second) || (second.count > 2 && second.hasSuffix("r"))
        default: return false
        }
    }

    /// What runs is not what was asked: "não era isso", "não foi isso que eu pedi", "that's not it", "not what I asked".
    private static func rejects(_ words: [String]) -> Bool {
        let asked: Set<String> = ["queria", "quero", "quis", "pedi", "disse", "falei", "wanted", "want", "asked", "meant", "said"]
        return words.indices.contains { index in
            let rest = words[(index + 1)...]
            if words[index] == "nao", let copula = rest.first, ["e", "era", "foi"].contains(copula),
               let thing = rest.dropFirst().first, demonstratives.contains(thing) {
                let tail = rest.dropFirst(2)
                return tail.allSatisfy(insisting.contains) || !asked.isDisjoint(with: tail.prefix(3))
            }
            guard words[index] == "not" || words[index] == "t", let thing = rest.first else { return false }
            if thing == "what" { return !asked.isDisjoint(with: rest.dropFirst().prefix(2)) }
            return demonstratives.contains(thing) && rest.dropFirst().allSatisfy(insisting.contains)
        }
    }
}

/// The microphone opened only to hear "pare" / "stop" (or a change of direction) while a continuous action runs
/// (`StopOnlyListening`).
///
/// - Recognition is the on-device recognizer's (`OnDeviceSpeechRecognizing`); no model is asked.
/// - Nothing heard leaves this actor: no transcript is published, logged, journaled or routed. Only the command
///   read from it (`ContinuousVoiceCommand`) comes out, and the same command is not repeated while the
///   recognizer rewrites the same words.
/// - A "para" that may still become "para cima" is a stop when no word follows it for `unfinishedStopDelay`: the
///   recognizer gives no final text in the middle of a scroll, so nothing else would decide it.
/// - A "para" that may still become "para o Safari" stops after `unfinishedParaSilence` of silence following it; a
///   voice that goes on keeps the whole `unfinishedStopDelay`.
/// - When the recognizer or the microphone fails, both are opened again once, within `reopenLimit`. If that does not
///   work, or they fail again, the stream finishes and the microphone closes: a dead microphone never passes for one
///   that hears.
/// - A microphone that opened and gives no audio for `silentMicrophoneLimit` is lost at once, not opened again: that
///   would only double the time nobody hears.
/// - The microphone opens only when `mayOpenMicrophone` says the person already allowed it: this never asks for a
///   permission.
/// - `close()` closes it; a newer `open` or a `close` during an `open` still under way wins, so the microphone
///   never stays open for nobody.
public actor StopOnlyListener: StopOnlyListening {
    /// The longest the scroll goes on unheard while listening is opened again.
    static let reopenLimit: Duration = .seconds(1)
    /// How long an open microphone may take to give its first audio. A wireless headset is slow to wake up.
    static let silentMicrophoneLimit: Duration = .seconds(2)
    /// How long "role para" waits for "cima" or "baixo".
    static let unfinishedStopDelay: Duration = .milliseconds(700)
    /// How long a silence after a "para" makes it a stop, when no word goes on after it; a voice that goes on waits the
    /// whole `unfinishedStopDelay`.
    static let unfinishedParaSilence: Duration = .milliseconds(300)
    /// The longest voice before that silence that may still be the word "para" alone: the recognizer writes in bursts
    /// almost a second apart, so a longer voice may be "para cima" or "para o Safari" still being written.
    static let unfinishedParaVoiceLimit: Duration = .milliseconds(450)
    /// No new word for this long is a silence, not the recognizer catching up.
    static let speechPause: Duration = .seconds(1)
    /// The recognizer writes a word up to this long after it is said.
    static let recognitionDelay: Duration = .seconds(1)
    /// The recognizer that says when a word was said takes a long one for this much shorter.
    static let wordStartError: Duration = .milliseconds(300)
    /// After a silence this long the person begins another sentence.
    static let sentencePause: Duration = .seconds(4)

    private let audioInput: any AudioInput
    private let recognizer: any OnDeviceSpeechRecognizing
    private let mayOpenMicrophone: @Sendable () -> Bool
    private let names: @Sendable () -> WakePhraseDetector?
    private let format: AudioFormat
    private let diagnostics: (@Sendable (String) -> Void)?
    private let clock: TextModelWaitClock
    /// Now, on the clock of `Transcript.wordTimes`; nil when nobody can tell.
    private let hostTime: (@Sendable () -> UInt64)?
    /// Told of every command heard, and of a question that ended: what was said until then is nobody's next request.
    private let onCommand: (@Sendable () -> Void)?

    private var generation: UInt64 = 0
    private var activity = StopListeningActivity.scroll
    private var session: (any SpeechToTextSession)?
    /// Counts connections, so what an old one reports late is not taken for the current one's.
    private var connection: UInt64 = 0
    private var microphoneOpen = false
    /// When it was asked to open, if it also gives what another one heard before: that may only stop the request.
    private var openedAt: ContinuousClock.Instant?
    private var feedTask: Task<Void, Never>?
    private var readTask: Task<Void, Never>?
    private var heardContinuation: AsyncStream<HeardVoiceCommand>.Continuation?
    private var lastCommand: ContinuousVoiceCommand?
    private var question: ExpectedAnswer?
    /// Since when it waits.
    private var askedAt: ContinuousClock.Instant?
    /// Tells when the person stopped talking, while a question waits.
    private var voice = VoiceEndpointingDetector()
    /// Hears every voice, with a question up or not (`WordsStart.unwritten`).
    private var everyVoice = VoiceEndpointingDetector()
    /// Audio heard since the last of them ended, while no word is written.
    private var wordlessSince = Duration.zero
    private var voiceEndedAt: ContinuousClock.Instant?
    /// The first audio `voice` was given. Who talked already by then began before it, and nobody knows when.
    private var voiceHeardFrom: UInt64?
    /// When the current text may have begun, for a recognizer that does not say when its words were said.
    private var wordsStart = WordsStart()
    /// Told of all that is heard over a question, until it is dropped here or read by who asked. What a microphone that closes had not
    /// weighed stays there: it may have been a refusal.
    private let onTheirWay: WordsOnTheirWay?
    /// Of what waits for its last word.
    private var unfinishedTicket: WordsOnTheirWay.Ticket?
    /// An answer was written and no other word came.
    private var answerSettled = false
    /// The text being closed is cut with no silence.
    private var isCutting = false
    /// When that was: words right after it go on with the same sentence.
    private var cutAt: ContinuousClock.Instant?
    /// An answer, and when its first word was first there: the same words said again are another one.
    private struct AnswerID: Equatable {
        var words: String
        var since: ContinuousClock.Instant
    }
    /// The answer given last: the recognizer goes on rewriting it.
    private var lastAnswer: AnswerID?
    /// The words of the current text, when the last of them came, and after how many of them there was a silence.
    private var words: [String] = []
    private var lastWordAt: ContinuousClock.Instant?
    /// When each of `words` was first there.
    private var arrivals: [ContinuousClock.Instant] = []
    /// When each of `words` was said, and then when the last one ended (`Transcript.wordTimes`), on the clock of `hostTime`;
    /// nil when the recognizer did not say it of every one.
    private var times: [UInt64]?
    /// As `Transcript.wasRaised`.
    private var wasRaised = false
    private var pauses: Set<Int> = []
    /// What was said since the last sentence began.
    private struct Said {
        var words: String
        /// An answer may follow: none of it is a sentence of somebody's own.
        var leadsToAnAnswer: Bool
        /// At the latest.
        var ended: ContinuousClock.Instant
    }
    /// Until the end of the text before this one, which a recognizer may close in the middle of a sentence, and of this one.
    private var earlier: Said?, current: Said?
    /// When the pill last said how to answer the question.
    private var hintedAt: ContinuousClock.Instant?
    /// Runs out when the word after "role para" does not come.
    private var unfinishedTask: Task<Void, Never>?
    /// What it becomes when that time runs out.
    private var unfinishedCommand = ContinuousVoiceCommand.stop
    /// The answer that waits; nil for a stop.
    private var unfinishedAnswer: AnswerID?
    /// Runs out when an open microphone gives no audio.
    private var silenceTask: Task<Void, Never>?
    /// Listening failed once since `open` and was opened again: the next failure ends it.
    private var reopened = false
    private var reopenTask: Task<Void, Never>?
    private var reopenLimitTask: Task<Void, Never>?

    public init(
        audioInput: any AudioInput,
        recognizer: any OnDeviceSpeechRecognizing,
        format: AudioFormat = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
        mayOpenMicrophone: @escaping @Sendable () -> Bool = { true },
        names: @escaping @Sendable () -> WakePhraseDetector? = { nil },
        diagnostics: (@Sendable (String) -> Void)? = nil,
        hostTime: (@Sendable () -> UInt64)? = nil,
        onCommand: (@Sendable () -> Void)? = nil,
        onTheirWay: WordsOnTheirWay? = nil
    ) {
        self.init(audioInput: audioInput, recognizer: recognizer, format: format, mayOpenMicrophone: mayOpenMicrophone,
                  names: names, diagnostics: diagnostics, clock: .continuous, hostTime: hostTime, onCommand: onCommand, onTheirWay: onTheirWay)
    }

    init(
        audioInput: any AudioInput,
        recognizer: any OnDeviceSpeechRecognizing,
        format: AudioFormat = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
        mayOpenMicrophone: @escaping @Sendable () -> Bool = { true },
        names: @escaping @Sendable () -> WakePhraseDetector? = { nil },
        diagnostics: (@Sendable (String) -> Void)? = nil,
        clock: TextModelWaitClock,
        hostTime: (@Sendable () -> UInt64)? = nil,
        onCommand: (@Sendable () -> Void)? = nil,
        onTheirWay: WordsOnTheirWay? = nil
    ) {
        self.onTheirWay = onTheirWay
        self.onCommand = onCommand
        self.names = names
        self.hostTime = hostTime
        self.audioInput = audioInput
        self.recognizer = recognizer
        self.format = format
        self.mayOpenMicrophone = mayOpenMicrophone
        self.diagnostics = diagnostics
        self.clock = clock
    }

    /// Whether the microphone is open now.
    public var isListening: Bool { microphoneOpen }

    public func open(locale: String) async -> AsyncStream<ContinuousVoiceCommand> {
        await open(locale: locale, during: .scroll)
    }

    private func begin(locale: String, during activity: StopListeningActivity) async -> UInt64? {
        let opening = await close(for: nil)
        guard generation == opening else { return nil }
        self.activity = activity
        lastCommand = nil
        lastAnswer = nil
        reopened = false
        guard mayOpenMicrophone() else {
            diagnostics?("stop listening unavailable reason=microphoneNotAllowed")
            return nil
        }
        return opening
    }

    public func open(locale: String, during activity: StopListeningActivity) async -> AsyncStream<ContinuousVoiceCommand> {
        let heard = await openHeard(locale: locale, during: activity)
        let (events, continuation) = AsyncStream.makeStream(of: ContinuousVoiceCommand.self)
        let forwarding = Task {
            for await item in heard { continuation.yield(item.command) }
            continuation.finish()
        }
        continuation.onTermination = { _ in forwarding.cancel() }
        return events
    }

    public func openHeard(locale: String, during activity: StopListeningActivity) async -> AsyncStream<HeardVoiceCommand> {
        let (stream, continuation) = AsyncStream.makeStream(of: HeardVoiceCommand.self)
        guard let opening = await begin(locale: locale, during: activity) else {
            continuation.finish()
            return stream
        }
        self.heardContinuation = continuation
        if await connect(locale: locale, in: opening) {
            diagnostics?("stop listening open")
        } else if generation == opening {
            finish()
        } else {
            continuation.finish()
        }
        return stream
    }

    public func expectAnswer(_ question: ExpectedAnswer?) async {
        // Clicked, or out of time: a "confirmar" still being said was for it.
        if self.question != nil { onCommand?() }
        (self.question, askedAt, hintedAt) = (question, clock.now(), nil)
        listenForTheEnd()
        // What waited for its next word was about the question before.
        if unfinishedAnswer != nil { stopWaiting() }
    }

    public func hintWasShown(for id: UUID) async {
        if question?.id == id { hintedAt = clock.now() }
    }

    public func close() async { _ = await close(for: nil) }

    public func close(leavingItFor next: MicrophoneHandover) async { _ = await close(for: next) }

    private func close(for next: MicrophoneHandover?) async -> UInt64 {
        generation &+= 1
        let closing = generation
        let heard = heardContinuation
        heardContinuation = nil
        reopenTask?.cancel()
        reopenTask = nil
        reopenLimitTask?.cancel()
        reopenLimitTask = nil
        let wasOpen = microphoneOpen
        let session = disconnect()
        if wasOpen {
            if let next, let shared = audioInput as? any HandsOverAudioInput {
                await shared.stop(leavingItFor: next)
            } else {
                await audioInput.stop()
            }
        }
        await session?.cancel()
        heard?.finish()
        if wasOpen { diagnostics?("stop listening closed") }
        return closing
    }

    // MARK: - Connection

    /// Opens the recognizer and the microphone and starts reading. False when either could not open, or when a
    /// `close` or a newer `open` came meanwhile: then nothing is left open.
    private func connect(locale: String, in opening: UInt64) async -> Bool {
        let configuration = AudioInputConfiguration(format: format, voiceProcessing: false)
        // A question is answered at once: its microphone, closed until now, opens beside the recognizer.
        let ahead = activity == .question ? audioInput as? any HandsOverAudioInput : nil
        async let openingAhead: Void? = ahead?.openAhead(configuration)
        let session: any SpeechToTextSession
        do {
            session = try await recognizer.makeSession(locale: locale, format: format)
        } catch {
            diagnostics?("stop listening unavailable reason=recognizer")
            await openingAhead
            await ahead?.stop()
            return false
        }
        await openingAhead
        guard generation == opening, !Task.isCancelled else {
            await ahead?.stop()
            await session.cancel()
            return false
        }
        self.session = session

        let chunks: AsyncThrowingStream<AudioChunk, Error>
        let asked = hostTime?()
        do {
            openedAt = nil
            if activity == .request, !reopened, let shared = audioInput as? any HandsOverAudioInput {
                chunks = try await shared.startToStop(configuration)
            } else {
                chunks = try await audioInput.start(configuration)
            }
        } catch {
            diagnostics?("stop listening unavailable reason=microphone")
            if generation == opening { self.session = nil }
            await session.cancel()
            return false
        }
        guard generation == opening, !Task.isCancelled else {
            // Closed while the microphone was opening: it is closed again at once.
            await audioInput.stop()
            await session.cancel()
            return false
        }
        microphoneOpen = true
        let openedHere = (asked, clock.now())
        // What the one before was still writing was said all the same.
        textEnded()
        cutAt = nil
        wordsStart = WordsStart()
        everyVoice = VoiceEndpointingDetector()
        wordlessSince = .zero
        listenForTheEnd()
        connection &+= 1
        let current = connection

        let silenceDeadline = clock.now().advanced(by: Self.silentMicrophoneLimit)
        silenceTask = Task { [weak self, clock] in
            guard (try? await clock.sleep(silenceDeadline)) != nil, !Task.isCancelled else { return }
            await self?.gaveNoAudio(current, in: opening)
        }
        feedTask = Task { [weak self] in
            var gaveAudio = false
            do {
                for try await chunk in chunks {
                    try Task.checkCancellation()
                    if !gaveAudio {
                        gaveAudio = true
                        await self?.gaveAudio(current, from: chunk.hostTimeNanos, openedAt: openedHere)
                    }
                    try await session.append(chunk)
                    if await self?.wantsTheFinal(after: chunk, in: opening) == true { try await session.finishInput() }
                }
            } catch {}
            // It ended and nobody here closed it, whether or not it gave an error or any audio.
            guard !Task.isCancelled else { return }
            await self?.failed(current, locale: locale, in: opening)
        }
        let transcripts = session.transcripts
        let activity = activity
        let names = activity == .scroll ? nil : names()
        readTask = Task { [weak self, onTheirWay] in
            do {
                for try await transcript in transcripts {
                    let ticket = activity == .scroll ? nil : onTheirWay?.came()
                    try Task.checkCancellation()
                    // Read here and dropped here: only the command leaves.
                    let reading: ContinuousCommandSpotter.Reading
                    switch activity {
                    case .scroll: reading = ContinuousCommandSpotter.reading(of: transcript.text, isFinal: transcript.isFinal)
                    case .request, .question:
                        guard let heard = await self?.read(transcript, names: names) else { return }
                        reading = heard
                    }
                    await self?.heard(reading, in: opening)
                    if transcript.isFinal, activity != .scroll { await self?.textEnded(timed: transcript.wordTimes) }
                    onTheirWay?.isRead(ticket)
                }
            } catch {}
            // Ended by itself, with or without an error: nobody hears any more.
            guard !Task.isCancelled else { return }
            await self?.failed(current, locale: locale, in: opening)
        }
        return true
    }

    /// Lets go of the current connection. The caller stops the microphone and cancels the session returned.
    private func disconnect() -> (any SpeechToTextSession)? {
        feedTask?.cancel()
        feedTask = nil
        readTask?.cancel()
        readTask = nil
        unfinishedTicket = nil
        stopWaiting()
        silenceTask?.cancel()
        silenceTask = nil
        microphoneOpen = false
        defer { session = nil }
        return session
    }

    /// Connection `failed` stopped hearing: open another one, the first time; otherwise listening is over.
    private func failed(_ failed: UInt64, locale: String, in opening: UInt64) async {
        // The microphone and the recognizer may both report the same failure.
        guard generation == opening, failed == connection, microphoneOpen else { return }
        // "Role para", and then nothing: whether "cima" was coming will never be known.
        if unfinishedTask != nil, unfinishedCommand == .stop {
            heard(.command(.stop), in: opening)
            guard generation == opening, failed == connection, microphoneOpen else { return }
        }
        guard !reopened else { return await giveUp(in: opening) }
        let session = disconnect()
        reopened = true
        diagnostics?("stop listening failed; opening again")
        let deadline = clock.now().advanced(by: Self.reopenLimit)
        reopenLimitTask = Task { [weak self, clock] in
            guard (try? await clock.sleep(deadline)) != nil else { return }
            await self?.lost(in: opening)
        }
        reopenTask = Task { [weak self] in
            await self?.reopen(locale: locale, in: opening, after: session)
        }
    }

    /// The microphone of connection `current` works.
    private func gaveAudio(_ current: UInt64, from first: UInt64, openedAt opened: (host: UInt64?, instant: ContinuousClock.Instant)) {
        guard current == connection else { return }
        if activity == .request, let host = opened.host, first < host { openedAt = opened.instant }
        silenceTask?.cancel()
        silenceTask = nil
    }

    private func gaveNoAudio(_ silent: UInt64, in opening: UInt64) async {
        guard generation == opening, silent == connection, microphoneOpen else { return }
        diagnostics?("stop listening failed reason=noAudio")
        await giveUp(in: opening)
    }

    /// Closes the connection there is and says that listening is over.
    private func giveUp(in opening: UInt64) async {
        let session = disconnect()
        await lost(in: opening)
        await audioInput.stop()
        await session?.cancel()
    }

    private func reopen(locale: String, in opening: UInt64, after failed: (any SpeechToTextSession)?) async {
        await audioInput.stop()
        await failed?.cancel()
        guard generation == opening, !Task.isCancelled else { return }
        let connected = await connect(locale: locale, in: opening)
        guard generation == opening else { return }
        reopenLimitTask?.cancel()
        reopenLimitTask = nil
        reopenTask = nil
        guard connected else { return await lost(in: opening) }
        diagnostics?("stop listening open again")
    }

    /// Listening is over and nobody asked for it: whoever reads the stream sees it finish.
    private func lost(in opening: UInt64) async {
        guard generation == opening else { return }
        diagnostics?("stop listening lost")
        finish()
        await close()
    }

    // MARK: - Commands

    /// How many readings were weighed: a test on its own time waits for each before it lets that time go on.
    private(set) var weighedForTesting = 0
    /// Whether the open microphone gave audio: before that, time that goes on makes it a lost one.
    var gaveAudioForTesting: Bool { microphoneOpen && silenceTask == nil }
    /// Whether something heard still waits to be the last word.
    var isWaitingForTesting: Bool { unfinishedTask != nil || answerSettled }

    /// Notes when the words of a text came, and reads it.
    private func read(_ transcript: Transcript, names: WakePhraseDetector?) -> ContinuousCommandSpotter.Reading {
        let tokens = WakeText.tokens(in: transcript.text)
        note(tokens.map(\.normalized), said: transcript.wordTimes)
        wasRaised = transcript.wasRaised
        let before = words.indices.prefix { mayHaveBeenSaid($0) < askedAt ?? mayHaveBeenSaid($0) }.count
        let opening = words.indices.last(where: opensASentence) ?? 0
        func reading(_ question: ExpectedAnswer?) -> ContinuousCommandSpotter.Reading {
            RequestStopSpotter.reading(of: transcript.text, isFinal: transcript.isFinal, names: names, pauses: pauses, question: question,
                                       before: before, opening: opening)
        }
        var heard = reading(question)
        if !tokens.isEmpty {
            let earlier = opening > 0 || opensASentence(0) ? nil : earlier
            let said = String(transcript.text[tokens[opening].range.lowerBound...])
            let leads = RequestStopSpotter.leadsToAnAnswer(
                transcript.text, from: opening, pauses: pauses, names: names, question: question ?? ExpectedAnswer())
            current = Said(words: [earlier?.words, said].compactMap(\.self).joined(separator: " "), leadsToAnAnswer: leads && earlier?.leadsToAnAnswer != false,
                           ended: times?.last.flatMap(instant) ?? lastWordAt ?? clock.now())
            if let question, before == 0, let earlier, !earlier.leadsToAnAnswer, case let .answer(answer, isOver) = heard,
               ConfirmationMatcher.mayApprove(answer.words, to: question.act) {
                heard = .answer(.init(words: earlier.words + " " + said, isByName: false, first: 0), isOver: isOver)
            }
        }
        guard activity == .request else { return heard }
        switch heard {
        case let .answer(answer, isOver) where isEarly(answer): return stopOnly(answer, isOver: isOver)
        case .nothing where question == nil:
            // "Não" as the request starts is about the request.
            guard case let .answer(answer, isOver) = reading(ExpectedAnswer()), isEarly(answer) else { return heard }
            return stopOnly(answer, isOver: isOver)
        default: return heard
        }
    }

    /// The latest a word may have been said.
    private func mayHaveBeenSaid(_ index: Int) -> ContinuousClock.Instant {
        times.flatMap { instant($0[index]) }.map { $0 + Self.wordStartError } ?? arrivals[index]
    }

    /// `time`, of `hostTime`, on the clock of this actor; nil when nobody can tell, or when it is still to come.
    private func instant(_ time: UInt64) -> ContinuousClock.Instant? {
        guard let now = hostTime?(), now >= time else { return nil }
        return clock.now() - .nanoseconds(Int64(clamping: now - time))
    }

    /// Whether a word begins a sentence: after a long silence, or after a shorter one in which the question, or its hint, came. In doubt it
    /// goes on with the one before: a word is written up to `recognitionDelay` after it is said, and takes no longer than that to say.
    private func opensASentence(_ index: Int) -> Bool {
        let ended: ContinuousClock.Instant, said: UInt64?
        if index > 0 {
            ended = times.flatMap { instant($0[index - 1]) }.map { $0 + Self.recognitionDelay } ?? arrivals[index - 1]
            said = times?[index]
        } else {
            guard let earlier else { return true }
            ended = earlier.ended
            said = times.map { Transcript.earliestStart(of: $0, voice: wordsStart.voice) } ?? wordsStart.voice
        }
        let began = said.flatMap(instant) ?? arrivals[index] - Self.recognitionDelay
        if began - ended >= Self.sentencePause { return true }
        guard let asked = hintedAt ?? askedAt, began - ended >= Self.speechPause else { return false }
        return ended <= asked && asked <= began - Self.wordStartError
    }

    /// Whether it may have been said before this microphone opened.
    private func isEarly(_ answer: ContinuousCommandSpotter.HeardAnswer) -> Bool {
        guard let openedAt, let (said, _) = spoken(answer) else { return false }
        return said.began < openedAt
    }

    private func stopOnly(_ answer: ContinuousCommandSpotter.HeardAnswer, isOver: Bool) -> ContinuousCommandSpotter.Reading {
        guard ConfirmationMatcher.isRefusal(answer.words) else { return .nothing }
        return isOver ? .command(.stop) : .unfinished
    }

    /// Rewriting words, or adding a mark to them, makes none of them new: one that is still there keeps the moment it
    /// came, even when the ones before it became more or fewer.
    private func note(_ heard: [String], said: [UInt64]?) {
        times = said.flatMap { $0.count == heard.count + 1 ? $0 : nil }
        if heard != words {
            let now = clock.now()
            if heard.count > words.count, !words.isEmpty, let lastWordAt, now - lastWordAt >= Self.speechPause { pauses.insert(words.count) }
            if heard.count < words.count { pauses = pauses.filter { $0 < heard.count } }
            let shared = min(heard.count, words.count)
            let head = zip(heard, words).prefix { $0 == $1 }.count
            let tail = min(shared - head, zip(heard.reversed(), words.reversed()).prefix { $0 == $1 }.count)
            // Fewer words: the text began again, and only what it still says was there before.
            let rewritten = heard.count < words.count ? head : shared - tail
            arrivals = Array(arrivals.prefix(rewritten))
                + Array(repeating: now, count: heard.count - rewritten - tail)
                + Array(arrivals.suffix(tail))
            words = heard
            lastWordAt = now
        }
        if let times {
            // How far apart they were said is worth more than how far apart they were written.
            pauses = Set(words.indices.dropFirst().filter {
                times[$0] > times[$0 - 1] && .nanoseconds(Int64(clamping: times[$0] - times[$0 - 1])) >= Self.speechPause
            })
        }
    }

    // MARK: The end of an answer

    /// The recognizer writes in bursts almost a second apart: "confirmar" can stand alone for that long with "presença no
    /// evento" already said. So over a question no answer is read from words still being written. When the person is
    /// silent, or, over sound, when no word comes after an answer, the recognizer is asked for all it heard, and only that
    /// text answers.
    private func wantsTheFinal(after chunk: AudioChunk, in opening: UInt64) -> Bool {
        guard generation == opening, activity != .scroll else { return false }
        switch everyVoice.ingest(chunk) {
        case let .userSpeechStarted(onset)?: wordsStart.heardAVoice(in: onset, lasting: ReplyHeldAudio.duration(of: chunk))
        case .endpointReached?: everyVoice.reset()
        case nil: break
        }
        wordlessSince = words.isEmpty && !everyVoice.sawSpeech ? wordlessSince + ReplyHeldAudio.duration(of: chunk) : .zero
        if let limit = session?.forgetsWordlessAudio, wordlessSince >= limit { wordsStart.forgetTheUnwritten() }
        stopAfterShortSilence(in: opening)
        guard question != nil else { return false }
        let now = clock.now()
        if let ended = voiceEndedAt {
            // A noise: no words came of it.
            if now - ended > Self.recognitionDelay {
                listenForTheEnd()
                wordsStart.forgetTheVoice()
            }
        } else {
            voiceHeardFrom = voiceHeardFrom ?? chunk.hostTimeNanos
            switch voice.ingest(chunk) {
            case .endpointReached?: voiceEndedAt = now
            case let .userSpeechStarted(onset)? where onset != voiceHeardFrom && words.isEmpty:
                wordsStart.voiceBegan(in: onset, lasting: ReplyHeldAudio.duration(of: chunk))
            default: break
            }
        }
        let isSilent = voiceEndedAt != nil && !words.isEmpty
        guard isSilent || answerSettled else { return false }
        isCutting = !isSilent
        listenForTheEnd()
        wordsStart.cut(at: chunk.hostTimeNanos)
        return true
    }

    private func listenForTheEnd() {
        voice.reset()
        voiceHeardFrom = nil
        voiceEndedAt = nil
        answerSettled = false
    }

    /// Whether the words are the end of the sentence that was cut, and not one of their own.
    private var goesOnAfterACut: Bool {
        guard let cutAt, let first = arrivals.first, pauses.isEmpty else { return false }
        return first - cutAt < Self.speechPause + Self.recognitionDelay
    }

    /// The next text starts from nothing. `timed`: the times the one that ended told of its words, and then of the end of the last.
    private func textEnded(timed: [UInt64]? = nil) {
        (earlier, current) = (current ?? earlier, nil)
        words = []
        arrivals = []
        times = nil
        pauses = []
        lastWordAt = nil
        lastAnswer = nil
        cutAt = isCutting ? clock.now() : nil
        isCutting = false
        wordsStart.end(coveredUntil: timed.flatMap { times in times.count > 1 && times[0] <= times[times.count - 1] ? times.last : nil })
        dropUnfinished()
    }

    private func spoken(_ answer: ContinuousCommandSpotter.HeardAnswer) -> (SpokenAnswer, AnswerID)? {
        guard arrivals.indices.contains(answer.first) else { return nil }
        let since = arrivals[answer.first]
        var began = since - Self.recognitionDelay, ended: ContinuousClock.Instant?, isGuessed = true
        let times = times.map { Array($0[answer.first...]) }
        // The voice that the microphone heard begin is that of the first word.
        let voice = answer.first == 0 ? wordsStart.voice : nil
        let start = times.map { Transcript.earliestStart(of: $0, voice: voice) } ?? voice
        if let start, let start = instant(start) {
            began = start - Self.wordStartError
            ended = times?.last.map { instant($0) ?? clock.now() }
            isGuessed = false
        }
        var said = SpokenAnswer(words: answer.words, isByName: answer.isByName, began: began, ended: ended, isGuessed: isGuessed,
                                wordTimes: times, earliestStart: start, question: question?.id)
        said.wasRaised = wasRaised
        // With no times, the voice heard last may not be the one these words were said with.
        if times == nil { said.mayHaveBegun = wordsStart.unwritten.flatMap(instant).map { $0 - Self.wordStartError } }
        return (said,
                AnswerID(words: WakeText.tokens(in: answer.words).map(\.normalized).joined(separator: " "), since: since))
    }

    private func heard(_ reading: ContinuousCommandSpotter.Reading, in opening: UInt64) {
        weighedForTesting += 1
        guard generation == opening else { return }
        switch reading {
        case let .command(command):
            stopWaiting()
            // The recognizer rewrites the same words many times: a direction already given is not given again.
            if case .direction = command, command == lastCommand { return }
            give(command)
        case let .answer(answer, isOver):
            if !answer.isByName, goesOnAfterACut { return stopWaiting() }
            guard let (said, id) = spoken(answer), id != lastAnswer else { return stopWaiting() }
            guard isOver else { return waitForNextWord(orElse: .answer(said), id: id, in: opening) }
            stopWaiting()
            lastAnswer = id
            isCutting = false
            give(.answer(said))
        case .unfinished: waitForNextWord(orElse: .stop, in: opening)
        case .nothing: stopWaiting()
        }
    }

    private func give(_ command: ContinuousVoiceCommand) {
        lastCommand = command
        onCommand?()
        switch command {
        case .stop: diagnostics?("stop listening heard stop")
        case let .direction(up): diagnostics?("stop listening heard direction=\(up ? "up" : "down")")
        case let .answer(answer): diagnostics?("stop listening heard answer named=\(answer.isByName) timed=\(answer.wordTimes != nil)")
        }
        var command = command
        if activity != .scroll {
            switch command {
            case .stop: onTheirWay?.aStopCame()
            case var .answer(answer):
                answer.ticket = onTheirWay?.came()
                command = .answer(answer)
            case .direction: break
            }
        }
        let detail: HeardVoiceCommand
        switch command {
        case .stop:
            detail = HeardVoiceCommand(command: .stop, words: words.isEmpty ? nil : words.joined(separator: " "), began: stopBegan())
        case let .answer(answer):
            detail = HeardVoiceCommand(command: command, words: answer.words, began: answer.began)
        case .direction:
            detail = HeardVoiceCommand(command: command)
        }
        heardContinuation?.yield(detail)
    }

    private func isStopWord(_ word: String) -> Bool {
        StopPhrases.stopVerbs.contains(StopPhrases.recognizerSpellings[word] ?? word)
    }

    /// When the last stop word of the text may have begun, on this actor's clock.
    private func stopBegan() -> ContinuousClock.Instant? {
        guard !words.isEmpty else { return nil }
        let index = words.indices.last(where: { isStopWord(words[$0]) }) ?? words.count - 1
        if let times, times.indices.contains(index), let instant = instant(times[index]) {
            return instant - Self.wordStartError
        }
        guard arrivals.indices.contains(index) else { return nil }
        return arrivals[index] - Self.recognitionDelay - Self.wordStartError
    }

    /// The time runs from the first "role para": the recognizer rewriting the same words does not put it off.
    private func waitForNextWord(orElse command: ContinuousVoiceCommand, id: AnswerID? = nil, in opening: UInt64) {
        if unfinishedAnswer != id { stopWaiting() }
        unfinishedCommand = command
        unfinishedAnswer = id
        if activity != .scroll { unfinishedTicket = unfinishedTicket ?? onTheirWay?.came() }
        guard unfinishedTask == nil else { return }
        let deadline = clock.now().advanced(by: Self.unfinishedStopDelay)
        unfinishedTask = Task { [weak self, clock] in
            guard (try? await clock.sleep(deadline)) != nil, !Task.isCancelled else { return }
            await self?.nothingFollowed(in: opening)
        }
        stopAfterShortSilence(in: opening)
    }

    /// A "para" waiting for its next word stops when the voice after it has been gone for `unfinishedParaSilence`.
    private func stopAfterShortSilence(in opening: UInt64) {
        guard unfinishedTask != nil, unfinishedAnswer == nil, unfinishedCommand == .stop,
              everyVoice.hasBeenSilent(for: Self.unfinishedParaSilence, after: Self.unfinishedParaVoiceLimit) else { return }
        nothingFollowed(in: opening)
    }

    private func nothingFollowed(in opening: UInt64) {
        // Cancelled on its way here: the next word came.
        guard generation == opening, !Task.isCancelled else { return }
        // It is let go once what was heard is handed over, or said by the final.
        let ticket = unfinishedTicket
        unfinishedTicket = nil
        if unfinishedAnswer != nil, question != nil {
            stopWaiting()
            unfinishedTicket = ticket
            answerSettled = true
            return
        }
        if let unfinishedAnswer { lastAnswer = unfinishedAnswer }
        let command = unfinishedCommand
        stopWaiting()
        give(command)
        onTheirWay?.isRead(ticket)
    }

    private func dropUnfinished() {
        onTheirWay?.isRead(unfinishedTicket)
        unfinishedTicket = nil
    }

    private func stopWaiting() {
        unfinishedTask?.cancel()
        unfinishedTask = nil
        unfinishedAnswer = nil
        dropUnfinished()
    }

    private func finish() {
        heardContinuation?.finish()
        heardContinuation = nil
    }
}
