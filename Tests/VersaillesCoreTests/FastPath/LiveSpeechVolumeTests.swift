import Foundation
import Testing
@testable import VersaillesCore

/// "Aumenta o volume" runs at the first pause, and what is said after it still ends where the whole sentence would.
@Suite struct LiveSpeechVolumeTests {
    private struct Catalog: FastPathApplicationResolving {
        static let names = ["Notas", "Spotify", "Mail"]
        func resolveExactApplication(named name: String) -> FastPathApplication? {
            Self.names.first { TextNormalizer.normalize($0) == TextNormalizer.normalize(name) }.map { FastPathApplication(displayName: $0, bundleID: "com.example.\($0)") }
        }
        func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    }
    private final class TestClock: @unchecked Sendable { var instant = ContinuousClock.now }

    /// A volume of 0 to 16 keys, and everything else that was asked for.
    private struct Computer: Equatable { var volume: Double = 8, isMuted = false, others: [String] = [] }
    /// At the ends the key moves nothing, and any key gives the sound back.
    private static let beginnings = [Computer(), Computer(volume: 8, isMuted: true), Computer(volume: 16, isMuted: true), Computer(volume: 0, isMuted: true), Computer(volume: 1), Computer(volume: 15)]

    private struct Speech {
        let clock = TestClock(), engine = FastPathEngine(appResolver: Catalog()), locale: String
        var live: LiveSpeechCoordinator, computer = Computer()

        init(_ locale: String, _ computer: Computer = Computer()) {
            let clock = clock
            (self.locale, self.computer) = (locale, computer)
            live = LiveSpeechCoordinator(fastPath: engine, applicationNames: { Catalog.names }, now: { clock.instant })
        }

        private mutating func hear(_ text: String, final: Bool = false, paused: Bool = false) -> [LiveSpeechRequest] {
            heard = text
            return live.ingest(transcript(text, final: final, paused: paused))
        }
        private func transcript(_ text: String, final: Bool = false, paused: Bool = false) -> Transcript {
            Transcript(id: UUID(), text: text, isFinal: final, locale: locale, startedAt: Date(), updatedAt: Date(), providerID: "parakeet-local",
                       origin: .shortcut, endsSegment: paused)
        }

        /// The words of the turns left for the end.
        var finals: [String] = []
        /// How the volume was before each turn that ran early, and the keys pressed for the last one with what it went on with.
        private var before: [UUID: Computer] = [:], pressed = 0.0
        /// Every volume there was.
        var levels: [Double] = []
        var told: [LiveSpeechRequest.Kind] = []
        /// What was asked for was said: nobody reads in their history an order they never gave.
        private var heard = ""
        /// A stop drops what was asked for with it, as the queue does.
        private mutating func run(_ requests: [LiveSpeechRequest]) {
            let stop = requests.lastIndex { if case .stop = $0.kind { true } else { false } } ?? -1
            told += requests.map(\.kind)
            for request in requests[(stop + 1)...] {
                if case let .immediate(order) = request.kind { #expect(heard.contains(order.text), "\(order.text)") }
                if case let .clauseTurn(order) = request.kind { #expect(heard.contains(order.text), "\(order.text)") }
                if case let .finalTurn(order) = request.kind { #expect(heard.contains(order.text), "\(order.text)") }
                guard case let .immediate(order) = request.kind else {
                    if case let .takeBack(turns) = request.kind, let was = turns.compactMap({ before[$0] }).first {
                        (computer.volume, computer.isMuted) = (was.volume, was.isMuted)
                        levels.append(computer.volume)
                    }
                    if case let .clauseTurn(order) = request.kind { ask(order.text) } else if case let .finalTurn(order) = request.kind {
                        finals.append(order.text)
                        ask(order.text)
                    }
                    continue
                }
                before[order.id] = computer
                ask(order.text, goesOn: order.continuesLastAction)
            }
        }

        private mutating func ask(_ text: String, goesOn: Bool = false) {
            // "Para 50 e abre o Notas" goes whole to the session, which tells the two apart.
            for joint in [" e ", " and "] where !Set(LiveSpeechTokens(text).words).isDisjoint(with: ["volume", "som"]) {
                if let cut = text.range(of: joint) {
                    ask(String(text[..<cut.lowerBound]))
                    return ask(String(text[cut.upperBound...]))
                }
            }
            let decision = engine.evaluate(transcript: transcript(text, final: true), sessionOpen: true, snapshot: nil, lastActionLine: nil)
            if case let .volume(steps)? = decision.intent {
                // As the session does it: what was pressed is a part of what is asked for, when that is more.
                let left = goesOn && abs(Double(steps)) > abs(pressed) ? Double(steps) - pressed : Double(steps)
                pressed = goesOn ? pressed + left : left
                (computer.volume, computer.isMuted) = (min(16, max(0, computer.volume + left)), false)
                levels.append(computer.volume)
                return
            }
            if case let .press(combo)? = decision.actions.first, case let .volume(percent)? = combo.systemSetting, decision.actions.count == 1 {
                (computer.volume, computer.isMuted) = (Double(percent) * 16 / 100, percent > 0 ? false : computer.isMuted)
                return
            }
            let words = LiveSpeechTokens(text).words.drop { LiveSpeechSegmenter.connectors.contains($0) }
            computer.others.append(words.joined(separator: " "))
        }

        mutating func pause(after text: String) {
            run(hear(text, paused: true) + live.poll())
            clock.instant += .milliseconds(400)
        }
        mutating func goOn(_ text: String) {
            run(hear(text))
            clock.instant += LiveSpeechSegmenter.stabilityDelay
            run(live.poll())
        }
        mutating func rest(_ text: String) {
            goOn(text)
            clock.instant += LiveSpeechSegmenter.pauseDelay
            run(live.poll())
        }
        mutating func end(_ text: String) { run(hear(text, final: true)) }
    }

    private static let portuguese = [
        "para 50", "pra 30 por cento", "para zero", "para 0", "para 50 e abre o Notas", "em 10", "em 10 por cento", "em 20 por cento", "10 por cento",
        "só um pouco", "bastante", "mais", "do vídeo", "do computador", "do Spotify", "da televisão", "por favor", "agora", "não", "no máximo",
        "até o máximo", "e pausa a música", "e abre o Notas", "abre o Notas", "cancela", "deixa pra lá", "do alarme e abre o Notas", "bastante e abre o Notas",
        "quando eu chegar", "daqui a dez minutos",
    ]
    private static let english = [
        "to 50", "to 30 percent", "to 50 and open Notas", "by 10 percent", "by 20 percent", "a lot", "of the video", "on Spotify", "please", "now",
        "and pause the music", "and open Notas", "cancel", "never mind", "in ten minutes", "a lot and open Notas",
    ]
    static let sentences: [(half: String, rest: String, locale: String)] =
        ["Aumenta o volume", "Abaixa o volume", "Diminui o som", "Aumenta um pouco o volume", "Abaixa bastante o som"].flatMap { half in portuguese.map { (half, $0, "pt-BR") } }
        + ["Turn up the volume", "Turn the volume down", "Volume up", "Lower the volume"].flatMap { half in english.map { (half, $0, "en-US") } }

    @Test(arguments: ["Aumenta o volume", "Abaixa o volume", "Diminui o som", "Aumenta um pouco o volume", "Abaixa o som do vídeo", "Turn up the volume", "Turn the volume down", "Volume up"])
    func theFirstPauseIsEnough(_ said: String) {
        var speech = Speech(said.contains("olume ") && said.first == "T" || said.hasPrefix("V") ? "en-US" : "pt-BR")
        speech.pause(after: said)
        #expect(speech.computer.volume != 8)
        let there = speech.computer
        speech.end(said + ".")
        #expect(speech.computer == there, "once only")
    }

    @Test(arguments: ["Aumenta o volume do", "Aumenta o volume em 10", "Aumenta o volume em", "Tira o som", "Aumenta"])
    func theseStillWait(_ said: String) {
        var speech = Speech("pt-BR")
        speech.pause(after: said)
        #expect(speech.computer == Computer())
    }

    /// With the pause, and without it, the computer ends the same.
    @Test(arguments: sentences, [" ", ", ", ". "])
    func whatComesAfterEndsAsTheWholeSentence(_ said: (half: String, rest: String, locale: String), joint: String) {
        let whole = said.half + joint + said.rest
        for beginning in Self.beginnings {
            var today = Speech(said.locale, beginning)
            today.goOn(whole)
            today.end(whole + ".")
            var read = Speech(said.locale, beginning)
            read.pause(after: said.half)
            #expect(read.computer != beginning, "it did not run early: \(whole)")
            read.goOn(whole)
            read.end(whole + ".")
            #expect(read.computer == today.computer, "\(whole), from \(beginning)")
            // The final comes with no partial of the rest.
            var short = Speech(said.locale, beginning)
            short.pause(after: said.half)
            short.end(whole + ".")
            #expect(short.computer == today.computer, "no partial: \(whole), from \(beginning)")
        }
    }

    /// "E o brilho" says nothing without the verb before it. `rest`: what the end of the sentence asks for, whole or not.
    @Test(arguments: [
        ("Aumenta o volume", "e o brilho", true), ("Aumenta o volume", "e 20%", true), ("Abaixa o som", "e o brilho pela metade", true),
        ("Turn up the volume", "and the brightness", true), ("Aumenta o volume", "e não o brilho", true),
        ("Aumenta o volume", "e minimiza a janela", false), ("Aumenta o volume", "e clica em entrar", false), ("Aumenta o volume", "e depois minimiza a janela", false),
        ("Turn up the volume", "and minimize the window", false), ("Aumenta o volume", "e abre o Notas", false),
    ])
    func whatNeedsTheVerbTakesTheWholeSentence(_ said: (half: String, rest: String, isWhole: Bool)) {
        for hearsTheRest in [true, false] {
            let whole = said.half + " " + said.rest
            var speech = Speech(said.half.hasPrefix("Turn") ? "en-US" : "pt-BR")
            speech.pause(after: said.half)
            guard speech.computer.volume != 8 else { continue }
            if hearsTheRest {
                for end in whole.indices where end > said.half.endIndex && whole[end] == " " { speech.goOn(String(whole[..<end])) }
                speech.goOn(whole)
            }
            speech.end(whole + ".")
            #expect(speech.finals.allSatisfy { ($0 == whole + ".") == said.isWhole }, "\(speech.finals)")
            #expect(!said.isWhole || speech.finals.count == 1)
        }
    }

    /// The model wrote "baixa o volume" at the pause, and "Abaixa o volume? Não." at the end.
    @Test(arguments: [("baixa", "Abaixa"), ("Aumenta", "Aumente"), ("Abaixa", "Abaixe")], portuguese)
    func aVerbWrittenAnotherWayInTheFinalIsTheSameStep(_ verb: (atThePause: String, final: String), rest: String) {
        for joint in [" ", ", ", ". ", "? "] {
            let whole = verb.final + " o volume" + joint + rest
            var today = Speech("pt-BR")
            today.goOn(whole)
            today.end(whole + ".")
            var early = Speech("pt-BR")
            early.pause(after: verb.atThePause + " o volume")
            #expect(early.computer.volume != 8)
            early.end(whole + ".")
            #expect(early.computer == today.computer, "\(whole)")
        }
    }

    @Test func theFinalMayWriteItWithOtherWords() {
        for (final, volume) in [("Aumente o volume para 50.", 8.0), ("Abaixa o volume.", 6), ("Aumente o volume.", 10)] {
            var speech = Speech("pt-BR")
            speech.pause(after: "Aumenta o volume")
            speech.end(final)
            #expect(speech.computer == Computer(volume: volume), "\(final)")
        }
    }

    // MARK: What leaves it where it is, and what goes on

    private static func isEnglish(_ text: String) -> Bool { ["Turn", "Lower", "Pause"].contains { text.hasPrefix($0) } }

    /// As people say it: with the words still coming, and with only the final.
    private func say(_ half: String, _ rest: String, joint: String, hearsTheRest: Bool, from beginning: Computer = Computer()) -> Speech {
        var speech = Speech(Self.isEnglish(half) ? "en-US" : "pt-BR", beginning)
        let whole = half + joint + (joint == ". " ? rest.prefix(1).uppercased() + rest.dropFirst() : rest)
        speech.pause(after: half)
        if hearsTheRest {
            for end in whole.indices where end > whole.index(half.endIndex, offsetBy: joint.count - 1) && whole[end] == " " { speech.goOn(String(whole[..<end])) }
            speech.pause(after: whole)
        }
        speech.end(whole + ".")
        return speech
    }

    static let approvals = [
        "tá bom", "pronto", "isso", "isso aí", "assim", "assim tá bom", "agora sim", "ok", "beleza", "perfeito", "deixa quieto", "deixa assim", "chega", "tá ótimo", "melhorou", "muito bem", "obrigado", "valeu", "muito obrigado",
        "tá bom, obrigado", "se puder", "quando puder", "se não for incômodo", "por favor",
    ], englishApprovals = ["that's good", "that's it", "ok", "perfect", "great", "good", "leave it", "thanks", "thank you", "if you can", "when you get a chance", "please"]

    @Test("what approves or is polite leaves it there", arguments: approvals.flatMap { [("Aumenta o volume", $0), ("Abaixa o som", $0)] } + englishApprovals.map { ("Turn up the volume", $0) }, [" ", ", ", ". "])
    func approval(said: (half: String, rest: String), joint: String) {
        for (hearsTheRest, beginning) in [(true, Computer()), (false, Computer()), (false, Computer(volume: 16, isMuted: true)), (true, Computer(volume: 0, isMuted: true))] {
            let speech = say(said.half, said.rest, joint: joint, hearsTheRest: hearsTheRest, from: beginning)
            #expect(speech.levels.count == 1 && speech.finals.isEmpty && !speech.computer.isMuted && speech.computer.others.isEmpty, "\(said), \(hearsTheRest): \(speech.told)")
            #expect(speech.told.last == .finalHandled)
        }
    }

    @Test("an order after it is done, and what goes on from the word is no approval", arguments: [" ", ", "])
    func afterTheApproval(joint: String) {
        for hearsTheRest in [true, false] {
            let speech = say("Aumenta o volume", "tá bom e abre o Notas", joint: joint, hearsTheRest: hearsTheRest)
            #expect(speech.computer == Computer(volume: 10, others: ["abre o notas"]), "\(speech.told)")
            for rest in ["isso é do Spotify", "tá bom não", "assim não", "deixa pra lá", "não tá bom"] {
                #expect(say("Aumenta o volume", rest, joint: joint, hearsTheRest: hearsTheRest).computer.volume == 8, "\(rest)")
            }
        }
    }

    /// The steps from where the volume was. It never moves against what was asked, not even on the way.
    @Test("more goes on from where it is, and less leaves it there", arguments: [
        ("Aumenta o volume", "mais um pouco", 3.0), ("Aumenta o volume", "um pouco mais", 3), ("Aumenta o volume", "mais um pouquinho", 3), ("Abaixa o volume", "mais um pouco", -3),
        ("Aumenta um pouco o volume", "mais um pouco", 2), ("Abaixa bastante o som", "mais um pouco", -5), ("Turn up the volume", "a bit more", 3), ("Turn the volume down", "a little more", -3),
        ("Aumenta o volume", "bastante", 4), ("Abaixa o volume", "bastante", -4), ("Aumenta o volume", "em 20 por cento", 3), ("Turn up the volume", "a lot", 4), ("Turn up the volume", "by 20 percent", 3),
        ("Aumenta o volume", "um pouco", 2), ("Aumenta o volume", "um pouquinho", 2), ("Abaixa bastante o som", "um pouco", -4), ("Turn up the volume", "a bit", 2), ("Turn up the volume", "a little", 2),
        ("Aumenta o volume", "de novo", 2), ("Turn up the volume", "again", 2),
    ], [" ", ", "])
    func more(said: (half: String, rest: String, steps: Double), joint: String) {
        for hearsTheRest in [true, false] {
            let speech = say(said.half, said.rest, joint: joint, hearsTheRest: hearsTheRest)
            #expect(speech.computer == Computer(volume: 8 + said.steps), "\(said), \(hearsTheRest): \(speech.told)")
            let way = [8] + speech.levels
            #expect(zip(way, way.dropFirst()).allSatisfy { ($1 - $0) * said.steps > 0 }, "\(way)")
        }
    }

    @Test("a denial, a correction and a number take it back", arguments: [
        ("Aumenta o volume", "não", 0.0), ("Aumenta o volume", "cancela", 0), ("Turn up the volume", "no", 0), ("Turn up the volume", "never mind", 0), ("Aumenta o volume", "do Spotify", 0),
        ("Aumenta o volume", "em 5 por cento", 1), ("Turn up the volume", "by 5 percent", 1),
    ])
    func denial(said: (half: String, rest: String, steps: Double)) {
        for (joint, hearsTheRest) in [(" ", true), (" ", false), (", ", true), (", ", false)] {
            #expect(say(said.half, said.rest, joint: joint, hearsTheRest: hearsTheRest).computer.volume == 8 + said.steps, "\(said), \(joint), \(hearsTheRest)")
        }
    }

    /// "Mais um pouco" is a part of what was asked: both go, muted again if it was, also when the second one is still in the queue.
    @Test(arguments: [true, false]) func givingUpTakesBackAllOfIt(hearsTheRest: Bool) {
        let muted = Computer(volume: 15, isMuted: true)
        #expect(say("Aumenta o volume", "mais um pouco, cancela", joint: ", ", hearsTheRest: hearsTheRest, from: muted).computer == muted)
    }

    @Test("a pause stays paused, and only a time is left to do", arguments: approvals.filter { !["deixa quieto", "deixa assim", "chega"].contains($0) }.map { ("Pausa a música", $0, true) }
        + ["if you can", "when you get a chance", "thanks"].map { ("Pause the music", $0, true) }
        + ["quando acabar esta", "às cinco", "daqui a dez minutos"].map { ("Pausa a música", $0, false) })
    func pausing(said: (half: String, rest: String, isPolite: Bool)) {
        for (joint, hearsTheRest) in [(" ", true), (" ", false), (", ", true), (", ", false)] {
            let speech = say(said.half, said.rest, joint: joint, hearsTheRest: hearsTheRest), whole = said.half + joint + said.rest + "."
            #expect(speech.computer.others == (said.isPolite ? [said.half] : [said.half, whole]).map { LiveSpeechTokens($0).words.joined(separator: " ") }, "\(speech.told)")
            #expect(!speech.told.contains { if case .takeBack = $0 { true } else { false } })
        }
    }

    // MARK: When it is taken back

    private func takesBack(_ speech: Speech) -> Int { speech.told.count { if case .takeBack = $0 { true } else { false } } }

    @Test func aStopAtThePauseTakesItBackAtOnce() {
        var speech = Speech("pt-BR", Computer(isMuted: true))
        speech.pause(after: "Aumenta o volume")
        speech.rest("Aumenta o volume, cancela")
        #expect(speech.computer == Computer(isMuted: true) && takesBack(speech) == 1)
    }

    /// The number is where it ends: going back first would be heard. Only zero, which leaves the mute alone, needs it.
    @Test func aNumberIsSetFromWhereItIs() {
        for hearsTheRest in [true, false] {
            let ten = say("Aumenta o volume", "para 10", joint: " ", hearsTheRest: hearsTheRest), zero = say("Aumenta o volume", "para zero", joint: " ", hearsTheRest: hearsTheRest)
            #expect(takesBack(ten) == 0 && ten.computer.volume == 1.6 && takesBack(zero) == 1 && zero.computer.volume == 0)
        }
    }

    /// It is told as a change of what ran, and nothing else is done.
    @Test("a final that writes something else there takes nothing back", arguments: ["Abre o Notas.", "Aumenta o brilho.", "Pausa a música."])
    func anotherFinal(final: String) {
        var speech = Speech("pt-BR")
        speech.pause(after: "Aumenta o volume")
        speech.end(final)
        #expect(takesBack(speech) == 0 && speech.computer.volume == 10)
        guard case .corrected? = speech.told.last else { return #expect(Bool(false), "\(speech.told)") }
    }

    @Test("nothing is taken back before the clause is over", arguments: [["do", "do Spo", "do Spotify"], ["para", "para o", "para o Notas"], ["não"], ["isso", "isso é", "isso é do Spotify"]])
    func halfSaid(parts: [String]) {
        var speech = Speech("pt-BR")
        speech.pause(after: "Aumenta o volume")
        for part in parts {
            speech.goOn("Aumenta o volume " + part)
            speech.pause(after: "Aumenta o volume " + part)
            #expect(speech.told.count == 1, "\(part): \(speech.told)")
        }
        speech.end("Aumenta o volume " + parts[parts.count - 1] + ".")
        #expect(takesBack(speech) == 1)
    }

    @Test func theWayBackNamesTheTurnItUndoes() throws {
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine())
        func heard(_ text: String) -> Transcript {
            Transcript(id: UUID(), text: text, isFinal: false, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "parakeet-local", origin: .shortcut, endsSegment: true)
        }
        let step = try #require((live.ingest(heard("Aumenta o volume")) + live.poll()).first)
        guard case let .immediate(ran) = step.kind else { return #expect(Bool(false)) }
        var end = heard("Aumenta o volume, cancela.")
        end.isFinal = true
        let after = live.ingest(end)
        #expect(after.dropFirst().first?.kind == .takeBack([ran.id]))
        guard case .stop? = after.first?.kind else { return #expect(Bool(false), "the stop goes first") }
    }
}
