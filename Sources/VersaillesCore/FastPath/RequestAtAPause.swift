import Foundation

/// A request said before a pause that is too short to end a sentence.
///
/// People pause inside a sentence, so who calls by name waits for half a second of silence. A request that is whole, harmless and
/// leaves nothing open can run sooner: when the person goes on after all, ``rest(of:in:)`` says what is still to be done of
/// the sentence, as `LiveSpeechCoordinator` does for the shortcut held.
public struct RequestAtAPause: Sendable {
    public enum Rest: Hashable, Sendable {
        case nothing
        /// `continues`: as `Transcript.continuesLastAction`.
        case request(String, continues: Bool)
        /// What ran is taken back first, and then this is asked as if nothing had run.
        case instead(String)
    }

    let fastPath: FastPathEngine
    private let applicationNames: @Sendable () -> [String]
    let locale: String

    public init(fastPath: FastPathEngine, applicationNames: @escaping @Sendable () -> [String], locale: String) {
        self.fastPath = fastPath
        self.applicationNames = applicationNames
        self.locale = locale
    }

    /// Whether `request` may run at the pause: one clause that no other name or number goes on from, which only moves the screen, pauses
    /// what plays, or opens an app, which goes again if they then say "não, o Safari" (``OpeningTakenBack``).
    public func mayRun(_ request: String) -> Bool { opensOrMoves(request, opensSystemTools: false) }

    /// The same, and with the name also what only it lets run (``isWholeOrder(_:)``). Without the name, what is heard may be a talk.
    public func mayRun(_ request: String, isCalled: Bool) -> Bool { mayRun(request) || isCalled && isWholeOrder(request) }

    func opensOrMoves(_ request: String, opensSystemTools: Bool) -> Bool {
        var live = coordinator()
        live.opensSystemTools = opensSystemTools
        let requests = live.atThePause(transcript(request))
        guard requests.count == 1, live.hasReadEverything, case .immediate = requests[0].kind,
              !SpokenSentence.stopsInTheMiddle(request) else { return false }
        switch requests[0].clause {
        case .scroll, .screen, .navigation: return true
        case .open: return requests[0].application != nil
        case .newNote, .newWindow, .newTab, .newItem, .search, .other: return false
        }
    }

    /// What denies, corrects or takes back.
    private static let holding = WithheldRequestData.negations.union(LiveSpeechCoordinator.correctionWords)
        .union(RequestRefusal.holding).union(["sem", "without"])

    static func held(_ sentence: String, locale: String) -> Bool {
        let words = LiveSpeechTokens(sentence).words.filter { $0 != "no" || locale.hasPrefix("en") }
        return !holding.isDisjoint(with: words) || zip(words, words.dropFirst()).contains { OpeningTakenBack.corrections.contains([$0, $1]) }
    }

    /// Whether `sentence` has a mid-sentence stop before an imperative, outside quoted/dictated spans.
    private static func hasMidSentenceStop(_ sentence: String, apps: (any FastPathApplicationResolving)?) -> Bool {
        let tokens = LiveSpeechTokens(sentence)
        let protected = RequestSpans(words: tokens.words, original: sentence, apps: apps)
        return StopPhrases.midSentenceStopIndex(in: tokens.words, protected: protected, tokens: tokens.tokens, text: sentence) != nil
    }

    /// The next order of `sentence`, still being said, that is over and may run now: the person went on to another one. The same
    /// orders as at a pause, and none once anything is denied or taken back. `done`: those that ran already, as they were told.
    public func mayRunAlready(in sentence: String, after done: [String]) -> String? {
        if let last = done.last {
            let said = LiveSpeechTokens(sentence), read = done.flatMap { LiveSpeechTokens($0).words }
            if said.words.starts(with: read) {
                if isSiteCorrection(said, from: read.count, after: last) { return said.text(from: read.count) }
            }
        }
        guard !Self.held(sentence, locale: locale), !Self.hasMidSentenceStop(sentence, apps: fastPath.appResolver) else { return nil }
        if !SpokenWindow.prefix(of: SpokenImperatives.canonical(sentence), using: fastPath).isEmpty {
            guard var live = coordinator(after: done, in: sentence) else { return nil }
            return orders(live.atRest(transcript(sentence))).first
        }
        var live = coordinator()
        let requests = live.atRest(transcript(sentence))
        // Nothing after the last one: the pause tells.
        guard !live.hasReadEverything else { return nil }
        var ready: [String] = []
        for request in requests {
            // Read alone, as ``rest(of:in:)`` will: one that is not whole there would be asked again.
            guard case let .immediate(order) = request.kind, mayRun(order.text) else { break }
            ready.append(order.text)
        }
        guard ready.count > done.count, ready.starts(with: done) else { return nil }
        return ready[done.count]
    }

    /// In the open window, with no name: the order the sentence begins with runs while the rest is said, if it is clear and
    /// has a sure way back (`mayRun`, a whole order such as the volume, or a window sent to a side). Never words said after
    /// something else, which may be about the order and not an order.
    public func mayRunInTheOpenWindow(in sentence: String, after done: [String]) -> String? {
        guard !Self.held(sentence, locale: locale), !Self.hasMidSentenceStop(sentence, apps: fastPath.appResolver) else { return nil }
        let said = LiveSpeechTokens(sentence).words
        var live = openWindowCoordinator()
        if let last = done.last {
            guard said.starts(with: LiveSpeechTokens(last).words), let after = coordinator(after: done, in: sentence, base: live) else { return nil }
            live = after
        }
        let requests = live.atThePause(transcript(sentence))
        for request in requests {
            guard case let .immediate(order) = request.kind else { continue }
            let places = SpokenWindow.prefix(of: SpokenImperatives.canonical(order.text), using: fastPath, isOver: true, allowPlacing: true)
                .contains { $0.isPlacingOnly && !$0.isBegun }
            guard mayRun(order.text, isCalled: true) || places else { continue }
            guard !done.isEmpty || said.starts(with: LiveSpeechTokens(order.text).words) else { return nil }
            return order.text
        }
        // Whole orders that wait for the end of the sentence ("muta o som", "aumenta o volume"): only when nothing goes on from them.
        let tokens = LiveSpeechTokens(sentence)
        for end in stride(from: said.count, through: 1, by: -1) {
            guard end == said.count || LiveSpeechSegmenter.connectors.contains(said[end]) || tokens.tokens[end - 1].punctuationAfter else { continue }
            let order = tokens.text(of: 0..<end)
            guard isWholeOrder(order), said.starts(with: LiveSpeechTokens(order).words) else { continue }
            return done.isEmpty ? order : nil
        }
        return nil
    }

    private func openWindowCoordinator() -> LiveSpeechCoordinator {
        var live = LiveSpeechCoordinator(fastPath: fastPath, applicationNames: applicationNames, createsAfterPause: true)
        live.closesAWrongOpening = false
        live.undoesTurnedScrolls = false
        live.allowsPlacingWindows = true
        return live
    }

    /// Whether `text` goes on with what `order` opened: its site instead, or only the place of its window.
    public func goesOn(_ text: String, with order: String) -> Bool {
        isSiteCorrection(text, after: order) || OpeningTakenBack.application(in: order, locale, fastPath).map { app in
            WindowPlace.allCases.contains { text == SpokenWindow.order(placing: app, at: $0, isEnglish: locale.hasPrefix("en")) }
        } == true
    }

    public func isSiteCorrection(_ text: String, after order: String) -> Bool { isSiteCorrection(LiveSpeechTokens(text), from: 0, after: order) }

    private func isSiteCorrection(_ said: LiveSpeechTokens, from start: Int, after order: String) -> Bool {
        var live = coordinator()
        guard let last = live.atThePause(transcript(order)).last, last.clause == .open, let app = last.application else { return false }
        return OpeningTakenBack.site(in: said, from: start, for: app.displayName, isOver: false, locale: locale, fastPath: fastPath) != nil
    }

    /// Whether `order`, one that ran, asked for an app.
    public func opensAnApp(_ order: String) -> Bool {
        var live = coordinator()
        // At a pause "abre o Terminal" waits for more of it, and after "abre o Terminal na" it does not.
        return live.atThePause(transcript(order)).first?.clause == .open || OpeningTakenBack.application(in: order, locale, fastPath) != nil
    }

    /// The words of `sentence` after `done`, when it was written the same again.
    public func wordsLeft(after done: String, in sentence: String) -> String? {
        let known = LiveSpeechTokens(done).words, said = LiveSpeechTokens(sentence)
        return said.words.starts(with: known) && said.words.count > known.count ? said.text(from: known.count) : nil
    }

    /// What is left of `sentence`, read again from its first word, once `done` ran at a pause of it. `opened`: the app it asked for
    /// did come to the front.
    public func rest(of done: String, in sentence: String, opened: Bool = true) -> Rest {
        // The recognizer ends with a full stop whatever it hears before a pause.
        let done = done.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;:!?…")))
        if !mayRun(done), isWholeOrder(done) { return rest(after: done, in: sentence, opened: opened) }
        let known = LiveSpeechTokens(done).words, said = LiveSpeechTokens(sentence).words
        // "… por favor": bringing the app again would do no harm, and nothing either.
        if said.starts(with: known), said.dropFirst(known.count).allSatisfy(LiveSpeechCoordinator.softWords.contains) { return .nothing }
        // A cough, and less of it was written this time.
        if known.starts(with: said) { return .nothing }
        // A placing order corrected in its side ("… não, na direita"): alone the correction says no window, so the sentence is read whole.
        let canonical = SpokenImperatives.canonical(done)
        if said.starts(with: known), let window = SpokenWindow.prefix(of: canonical, using: fastPath, isOver: true, allowPlacing: true).last,
           window.isPlacingOnly, window.end == LiveSpeechTokens(canonical).words.count,
           Self.held(LiveSpeechTokens(sentence).text(from: known.count), locale: locale) {
            return .request(sentence, continues: false)
        }
        // An application opened and then placed: what ran is not what was said, word by word.
        if opened, var live = coordinator(after: done.components(separatedBy: ", "), in: sentence, base: restCoordinator()),
           live.hasOpenedBeforeThePlace {
            return end(of: sentence, for: &live)
        }
        var live = restCoordinator()
        let ran = live.atThePause(transcript(done))
        // What was to be written in that app must not land in another.
        if !opened, ran.first?.clause == .open { return .request(sentence, continues: false) }
        // From the opening on: who takes it back also says what for.
        if let taken = openingTakenBack(from: sentence, ran: ran) { return .request(taken, continues: false) }
        return end(of: sentence, for: &live)
    }

    private func end(of sentence: String, for live: inout LiveSpeechCoordinator) -> Rest {
        let final = live.ingest(transcript(sentence, isFinal: true))
        // The side of a window that came with the last words. Whoever called hears them once, so what follows it goes in the same request.
        let left = orders(final).joined(separator: locale.hasPrefix("en") ? " and " : " e ")
        return switch final.last?.kind {
        // From an opening on, it says again where the window goes.
        case let .finalTurn(rest)? where left.isEmpty || final.last?.skippedClauses != live.actedCount:
            .request(placingWithItsVerb(rest.text) ?? rest.text, continues: rest.continuesLastAction)
        case let .finalTurn(rest)?:
            .request(withLeft(left, and: rest.text), continues: false)
        // Read as something else now: it is asked whole, as if nothing had run.
        case .corrected?: .request(sentence, continues: false)
        case .immediate? where !left.isEmpty, .finalHandled? where !left.isEmpty: .request(left, continues: false)
        // A stop comes with the turn of what was said after it, and has nothing left to stop.
        case .immediate?, .clauseTurn?, .deferred?, .finalHandled?, .stop?, .takeBack?, nil: .nothing
        }
    }

    private func withLeft(_ left: String, and rest: String) -> String {
        let text = left + (LiveSpeechTokens(rest).words.first.map(LiveSpeechSegmenter.connectors.contains) == true ? " " : ", ") + rest
        return placingWithItsVerb(text) ?? text
    }

    /// "… e o Notas na direita": what follows the connector only sends another window to a side, without saying so.
    /// The session reads it as an ordinary placing order, with the verb the person left out.
    private func placingWithItsVerb(_ text: String) -> String? {
        let tokens = LiveSpeechTokens(text), words = tokens.words
        let start = words.prefix { LiveSpeechSegmenter.connectors.contains($0) }.count
        guard start < words.count else { return nil }
        let verb = locale.hasPrefix("en") ? "put " : "põe "
        let candidate = verb + tokens.text(from: start)
        let counted = LiveSpeechTokens(candidate).words.count
        guard counted > 0, let window = SpokenWindow.prefix(of: candidate, using: fastPath, isOver: true, allowPlacing: true).last,
              window.isPlacingOnly, window.end == counted, let place = window.place else { return nil }
        let order = SpokenWindow.order(placing: window.application, at: place, isEnglish: locale.hasPrefix("en"))
        let before = tokens.text(of: 0..<start).trimmingCharacters(in: .whitespacesAndNewlines)
        return before.isEmpty ? order : before + " " + order
    }

    private func openingTakenBack(from sentence: String, ran: [LiveSpeechRequest]) -> String? {
        guard let last = ran.last, last.clause == .open, let app = last.application, case let .immediate(order) = last.kind else { return nil }
        let said = LiveSpeechTokens(SpokenImperatives.canonical(sentence)), opening = LiveSpeechTokens(order.text).words
        guard let start = said.words.indices.last(where: { said.words[$0...].starts(with: opening) }) else { return nil }
        let request = said.text(from: start)
        let opened = AppRef(bundleID: app.bundleID, name: app.displayName, pid: 0)
        return OpeningTakenBack(request, opened: opened, locale: locale, fastPath: fastPath) == nil ? nil : request
    }

    private func orders(_ requests: [LiveSpeechRequest]) -> [String] {
        requests.compactMap { if case let .immediate(order) = $0.kind { order.text } else { nil } }
    }

    /// One that read `sentence` as it was being said, and ran exactly `done`. Nil when the sentence does not come to that.
    private func coordinator(after done: [String], in sentence: String, base: LiveSpeechCoordinator? = nil) -> LiveSpeechCoordinator? {
        var live = base ?? coordinator(), left = done.map { LiveSpeechTokens($0).words }[...]
        let said = LiveSpeechTokens(SpokenImperatives.canonical(sentence))
        for index in said.tokens.indices where !left.isEmpty {
            var next = live
            let ran = orders(next.atRest(transcript(said.text(of: 0..<(index + 1))))).map { LiveSpeechTokens($0).words }
            guard !ran.isEmpty, left.starts(with: ran) else { continue }
            (live, left) = (next, left.dropFirst(ran.count))
        }
        return left.isEmpty ? live : nil
    }

    private func coordinator() -> LiveSpeechCoordinator {
        var live = LiveSpeechCoordinator(fastPath: fastPath, applicationNames: applicationNames, createsAfterPause: false)
        live.closesAWrongOpening = false
        live.undoesTurnedScrolls = false
        return live
    }

    /// The same, also reading an order that only moves a window to a side, as the open window ran it.
    private func restCoordinator() -> LiveSpeechCoordinator {
        var live = coordinator()
        live.allowsPlacingWindows = true
        return live
    }

    private func transcript(_ text: String, isFinal: Bool = false) -> Transcript {
        let now = Date()
        return Transcript(id: UUID(), text: text, isFinal: isFinal, locale: locale, startedAt: now, updatedAt: now,
                          providerID: LiveSpeechCoordinator.clauseProviderID, origin: .wakePhrase)
    }
}
