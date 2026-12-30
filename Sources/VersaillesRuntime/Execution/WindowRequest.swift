import Foundation
import VersaillesCore

/// "Põe o Safari na esquerda", "Notes and Mail side by side", "esconde o Mail": what the system does with windows by itself, read
/// from the words alone. No screen shows a control for it, so a model looking for one ends saying that it cannot.
///
/// What is named has to be an application of this computer, or a window: "põe o texto na esquerda" and "put France on the map"
/// go on to whoever reads the screen.
enum WindowRequest {
    /// Each application comes to the front, and there the system does the rest (`CommonCommand`). Nil for any other request.
    /// `hasRecentPair`: true when the app just placed two distinct windows, so a damaged or cut place ending still swaps them.
    static func actions(for request: String, front: AppRef?, applications: CitedApplicationFinder, on system: HostSystem = .current,
                        hasRecentPair: Bool = false) -> [Action]? {
        guard !FastPathEngine.isQuoted(request) else { return nil }
        let words = Reader(request, system, front)
        if let (head, swap) = words.trailingSwap(applications, hasRecentPair: hasRecentPair) {
            guard let head else { return [.swapWindows(swap)] }
            guard let first = actions(for: head, front: front, applications: applications, on: system) else { return nil }
            return first + [.swapWindows(swap)]
        }
        if !hasRecentPair, let (head, swap) = words.trailingSwap(applications, hasRecentPair: true), let head,
           let placed = actions(for: head, front: front, applications: applications, on: system),
           placesTwoWindows(placed, front: front) {
            return placed + [.swapWindows(swap)]
        }
        guard words.mayBeAboutWindows,
              let orders = words.hides(applications) ?? words.standsSideBySide(applications) ?? words.places(applications) else { return nil }
        var front = front?.bundleID
        return orders.flatMap { order -> [Action] in
            guard let application = order.application, application.bundleID != front else { return [.press(order.keys)] }
            front = application.bundleID
            return [.openApplication(name: application.displayName), .press(order.keys)]
        }
    }

    /// Whether `actions` place two distinct windows, as in "abre o Safari na esquerda, o Notas na direita".
    private static func placesTwoWindows(_ actions: [Action], front: AppRef?) -> Bool {
        var current = front?.bundleID?.lowercased() ?? front.map { TextNormalizer.normalize($0.name) } ?? "front"
        var placed: Set<String> = []
        for action in actions {
            switch action {
            case let .openApplication(name):
                current = TextNormalizer.normalize(name)
            case let .press(combo) where WindowPlace(combo) != nil:
                placed.insert(current)
            default:
                break
            }
        }
        return placed.count >= 2
    }

    /// Whether `request` might be a short or misheard swap of two recently placed windows ("troca eles de possalo",
    /// "troca os dois"), so the router checks `recentlyPlacedWindows()` before giving up on a local swap.
    static func mayBeRecentSwap(_ request: String) -> Bool {
        guard !FastPathEngine.isQuoted(request) else { return false }
        return Reader(request, .current, nil).mayBeRecentSwap
    }

    /// Whether all that `request` asks is where the window of `app` goes, with it in front.
    static func onlyPlaces(_ app: AppRef, _ request: String, applications: (any FastPathApplicationResolving)?, on system: HostSystem) -> Bool {
        placement(of: app, request, applications: applications, on: system) != nil
    }

    /// Whether `request` begins by placing a window it does not name: "ele na direita e o Mail na esquerda". Read from those words alone: what
    /// follows is read by who knows the open applications, and the wait for the one opened before does not hang on that.
    static func placesUnnamedFirst(_ request: String, on system: HostSystem) -> Bool {
        Reader(request, system, nil).startsUnnamed
    }

    /// The step that does it, when that is all.
    static func placement(of app: AppRef, _ request: String, applications: (any FastPathApplicationResolving)?, on system: HostSystem) -> KeyCombo? {
        guard let applications else { return nil }
        let finder = CitedApplicationFinder(applications: applications) { Set([app.bundleID].compactMap { $0 }) }
        guard let actions = actions(for: request, front: app, applications: finder, on: system), actions.count == 1,
              case let .press(keys) = actions[0], WindowPlace(keys) != nil else { return nil }
        return keys
    }

    private struct Order {
        /// Nil: the window in front.
        var application: CitedApplication?
        var keys: KeyCombo
    }

    /// What the words name.
    private enum Subject {
        case front, application(CitedApplication)

        var application: CitedApplication? { if case let .application(application) = self { application } else { nil } }
    }

    /// The words, as written and as compared, from the first one not read yet.
    private struct Reader {
        private let written: [String]
        private let plain: [String]
        /// Whether a comma or another mark comes after each word.
        private let isMarked: [Bool]
        private let isAskedBack: Bool
        private var isForThePerson = false
        private var start = 0
        private let system: HostSystem
        private let front: AppRef?

        init(_ request: String, _ system: HostSystem, _ front: AppRef?) {
            (self.system, self.front) = (system, front)
            var words = request.split(whereSeparator: \.isWhitespace).map(String.init).filter { $0.contains { !$0.isPunctuation } }
                // "The top-right corner", and no name with a hyphen.
                .flatMap { word -> [String] in
                    let parts = word.split(separator: "-").map(String.init)
                    let isPlace = parts.count == 2 && parts.allSatisfy { WindowPlace.mayBeSaid(in: [TextNormalizer.normalize($0.trimmingCharacters(in: .punctuationCharacters))]) }
                    return isPlace ? parts : [word]
                }
            let compared = words.map { TextNormalizer.normalize($0.trimmingCharacters(in: .punctuationCharacters)) }
            isAskedBack = FastPathEngine.isAskedBackOrQuoted(request)
            if !isAskedBack, let aside = forThePerson.first(where: { compared.count > $0.count && compared.suffix($0.count).elementsEqual($0) }) { words.removeLast(aside.count); isForThePerson = true }
            written = words.map { $0.trimmingCharacters(in: .punctuationCharacters) }
            // "É o Safari na direita?" asks, and "e o Safari na direita" goes on.
            plain = written.map { $0.lowercased() == "é" ? "é" : TextNormalizer.normalize($0) }
            isMarked = words.map { $0.last?.isPunctuation == true }
        }

        var mayBeAboutWindows: Bool {
            WindowPlace.mayBeSaid(in: plain) || plain.contains(where: hiding.contains) || sideBySideEnding != nil || theOtherSide != nil || asksToSplit
        }

        var mayBeRecentSwap: Bool {
            let trimmed = Self.trimmedCourtesy(plain, written: written, marked: isMarked).words
            if Self.isRecentSwapClause(trimmed) { return true }
            guard plain.count > 1 else { return false }
            for start in 1..<plain.count {
                let before = plain[start - 1]
                guard courtesy.contains(before) || isMarked[start - 1] || [",", "e", "and"].contains(written[start - 1].lowercased()) else { continue }
                let tail = Self.trimmedCourtesy(Array(plain[start...]), written: Array(written[start...]), marked: Array(isMarked[start...])).words
                if Self.isRecentSwapClause(tail) { return true }
            }
            return false
        }

        private static func isRecentSwapClause(_ words: [String]) -> Bool {
            guard words.count >= 2, swapVerbs.contains(words[0]), words[0] != "switch" else { return false }
            let rest = Array(words.dropFirst())
            if isBareRecentPair(rest) { return true }
            guard rest.count >= 3, rest[rest.count - 2] == "de", isNearSwapPlace(rest[rest.count - 1]) else { return false }
            return isFuzzySwapObject(Array(rest.dropLast(2)))
        }

        /// A swap said alone, or at the end of a request that already placed or opened windows. `head`: what comes before
        /// it, as written; nil when the whole request is only the swap.
        func trailingSwap(_ applications: CitedApplicationFinder, hasRecentPair: Bool = false) -> (head: String?, swap: WindowSwap)? {
            let trimmed = Self.trimmedCourtesy(plain, written: written, marked: isMarked)
            if let swap = swapClause(trimmed.words, trimmed.written, applications, hasRecentPair: hasRecentPair) { return (nil, swap) }
            guard plain.count > 1 else { return nil }
            for start in 1..<plain.count {
                let before = plain[start - 1]
                let marked = isMarked[start - 1]
                guard courtesy.contains(before) || marked || [",", "e", "and"].contains(written[start - 1].lowercased()) else { continue }
                let tail = Self.trimmedCourtesy(Array(plain[start...]), written: Array(written[start...]), marked: Array(isMarked[start...]))
                guard let swap = swapClause(tail.words, tail.written, applications, hasRecentPair: hasRecentPair) else { continue }
                // The marks of the words before it are kept, so the orders before the swap read apart as they were said.
                var headWords = (0..<start).map { written[$0] + (isMarked[$0] ? "," : "") }
                while let last = headWords.last {
                    let bare = TextNormalizer.normalize(last.trimmingCharacters(in: CharacterSet.punctuationCharacters))
                    guard courtesy.contains(bare) || last.allSatisfy(\.isPunctuation) else { break }
                    headWords.removeLast()
                }
                guard !headWords.isEmpty else { continue }
                return (headWords.joined(separator: " "), swap)
            }
            return nil
        }

        private static func trimmedCourtesy(_ words: [String], written: [String], marked: [Bool]) -> (words: [String], written: [String]) {
            var from = 0, to = words.count
            while from < to, courtesy.contains(words[from]) { from += 1 }
            while to > from, courtesy.contains(words[to - 1]) || marked[to - 1] && written[to - 1].allSatisfy(\.isPunctuation) { to -= 1 }
            return (Array(words[from..<to]), Array(written[from..<to]))
        }

        /// Whether the words say to swap two windows, and which two. Nil for anything else ("troca de aba", "troca a música").
        private func swapClause(_ words: [String], _ written: [String], _ applications: CitedApplicationFinder,
                                hasRecentPair: Bool = false) -> WindowSwap? {
            guard !words.isEmpty else { return nil }
            // "Põe um no lugar do outro": the placing verb with the pair said whole.
            if WindowRequest.placing.contains(words[0]) || moves(words[0]) {
                let rest = Array(words.dropFirst())
                if Self.pairEndings.contains(rest) { return WindowSwap() }
            }
            guard Self.swapVerbs.contains(words[0]) else { return nil }
            let verb = words[0]
            let rest = Array(words.dropFirst())
            // "Switch to Safari" goes somewhere; "troca de aba" swaps something else.
            if ["switch", "swap", "troca", "troque", "trocar", "inverte", "inverta", "inverter", "invert"].contains(verb), let first = rest.first {
                if ["to", "para", "pra", "pro", "ao"].contains(first) { return nil }
                if first == "de", rest.count >= 2, !Self.swapEndings.flatMap({ $0 }).contains(rest[1]) { return nil }
            }
            if rest.isEmpty { return nil }
            // Pair said whole: "um com o outro", "um no lugar do outro".
            for ending in Self.pairEndings where rest.count >= ending.count && rest.suffix(ending.count).elementsEqual(ending) {
                let before = Array(rest.dropLast(ending.count))
                if before.allSatisfy({ articles.contains($0) || Self.pronouns.contains($0) || Self.windowObjects.contains($0) }) { return WindowSwap() }
            }
            // Ending of a place: "de lugar", "de posição", "de lado".
            var endingLength: Int?
            for ending in Self.swapEndings where rest.count >= ending.count && rest.suffix(ending.count).elementsEqual(ending) {
                endingLength = ending.count
                break
            }
            // Right after the app placed two windows, accept a damaged or cut spelling of "posição", "lugar" or "lado".
            if endingLength == nil, hasRecentPair, verb != "switch", rest.count >= 3,
               rest[rest.count - 2] == "de", Self.isNearSwapPlace(rest[rest.count - 1]),
               Self.isFuzzySwapObject(Array(rest.dropLast(2))) {
                return WindowSwap()
            }
            let head = endingLength.map { Array(rest.dropLast($0)) } ?? rest
            let stripped = Array(head.drop { articles.contains($0) || ["two", "duas", "dois", "2"].contains($0) })
            let core = stripped.filter { !articles.contains($0) && !Self.swapFillers.contains($0) }
            if core.isEmpty {
                if endingLength != nil { return WindowSwap() }
                if hasRecentPair, verb != "switch", Self.isBareRecentPair(head) { return WindowSwap() }
                return nil
            }
            // Pronouns, windows and positions: "inverte eles", "swap the windows", "inverte as posições".
            if core.allSatisfy({ Self.pronouns.contains($0) || Self.windowObjects.contains($0) || Self.soloSwapObjects.contains($0) }) {
                if core.contains(where: Self.soloSwapObjects.contains) { return WindowSwap() }
                // "switch windows" goes to another window; "switch sides" is a swap.
                if verb == "switch" { return nil }
                if endingLength != nil { return WindowSwap() }
                // Singular without "de lugar/posição/lado" is something else: "troca isso", "troca ele".
                if core.contains(where: Self.pluralSwapObjects.contains) { return WindowSwap() }
                return nil
            }
            // Two applications or two sides of the screen: "o terminal com o navegador", "o da esquerda com o da direita".
            guard let middle = stripped.firstIndex(where: { Self.swapConnectors.contains($0) }) else { return nil }
            let left = Array(stripped[..<middle]), right = Array(stripped[(middle + 1)...])
            if Self.describesTwoSides(left) && Self.describesTwoSides(right) { return WindowSwap() }
            guard let first = applicationSide(left, applications), let second = applicationSide(right, applications)
            else { return nil }
            return WindowSwap(first: first.displayName, second: second.displayName,
                              firstBundleID: first.bundleID, secondBundleID: second.bundleID)
        }

        /// Whether one side of "troca o da esquerda com o da direita" names a side of the screen, not an application.
        private static func describesTwoSides(_ words: [String]) -> Bool {
            let sideWords: Set<String> = ["esquerda", "direita", "lado", "lados", "left", "right", "side", "sides"]
            let fillers: Set<String> = ["da", "do", "de", "das", "dos", "the", "of", "no", "na", "em"]
            let meaningful = words.filter { !articles.contains($0) && !fillers.contains($0) }
            guard meaningful.contains(where: sideWords.contains) else { return false }
            return meaningful.allSatisfy { sideWords.contains($0) || windowObjects.contains($0) }
        }

        /// The application of one side of "troca o terminal com o navegador".
        private func applicationSide(_ words: [String], _ applications: CitedApplicationFinder) -> CitedApplication? {
            var rest = words
            while let first = rest.first, articles.contains(first) || ["um", "uma", "meu", "minha", "my", "do", "da", "de", "the"].contains(first) { rest.removeFirst() }
            while let first = rest.first, Self.windowObjects.contains(first) || ["do", "da", "de", "of", "the"].contains(first) { rest.removeFirst() }
            guard !rest.isEmpty else { return nil }
            let name = rest.joined(separator: " ")
            if CommandGrammar.browserObjects.contains(name),
               let browser = applications.browser(front: CommandGrammar.defaultBrowserObjects.contains(name) ? nil : front) {
                return browser
            }
            return applications.application(named: name, isAskedToOpen: true)
        }
        private var theOtherSide: [String]? { WindowRequest.theOtherSide.first { plain.suffix($0.count).elementsEqual($0) } }
        /// "Divide a tela entre", wherever the courtesies before it end.
        private var splitting: [String]? { WindowRequest.splitting.first { plain[start...].starts(with: $0) } }
        private var asksToSplit: Bool {
            var asked = self
            asked.skip(courtesy)
            return asked.splitting != nil
        }
        private var sideBySideEnding: [String]? { sideBySide.first { plain.suffix($0.count).elementsEqual($0) } }

        /// Whether any was there.
        @discardableResult
        private mutating func skip(_ words: Set<String>) -> Bool {
            let from = start
            while start < plain.count, words.contains(plain[start]) { start += 1 }
            return start > from
        }

        /// Skips the courtesy at the start and says whether any was there and whether one of `words` was among them ("agora", "now").
        private mutating func skipCourtesy(seeing words: Set<String>) -> (any: Bool, saw: Bool) {
            let from = start
            var saw = false
            while start < plain.count, courtesy.contains(plain[start]) {
                if words.contains(plain[start]) { saw = true }
                start += 1
            }
            return (start > from, saw)
        }

        /// The words that swap two windows: "troca", "inverte", "swap", "switch" (only with a swap object).
        private static let swapVerbs: Set<String> = ["troca", "troque", "trocar", "inverte", "inverta", "inverter", "invert", "swap", "switch"]
        private static let pronouns: Set<String> = ["eles", "elas", "ele", "ela", "them", "it", "both", "isso", "isto"]
        private static let windowObjects: Set<String> = ["janela", "janelas", "window", "windows", "app", "apps", "aplicativo", "aplicativos"]
        /// Said after the verb alone: "inverte as posições", "switch sides", "switch places".
        private static let soloSwapObjects: Set<String> = ["posicao", "posicoes", "lugar", "lugares", "lado", "lados", "sides", "places", "positions"]
        /// Plural pronouns and window words: "troca eles", "swap the windows"; singular needs a place ending.
        private static let pluralSwapObjects: Set<String> = [
            "eles", "elas", "them", "both", "janelas", "windows", "apps", "aplicativos", "posicoes", "positions", "lados", "places", "sides",
        ]
        private static let swapFillers: Set<String> = [
            "deles", "delas", "their", "das", "dos", "dessas", "desses", "destes", "destas", "both", "ambas", "ambos", "two", "duas", "dois", "2",
        ]
        private static let swapEndings: [[String]] = [
            ["de", "posicao"], ["de", "posicoes"], ["de", "lugar"], ["de", "lados"], ["de", "lado"],
            ["de", "um", "pro", "outro"], ["de", "uma", "pra", "outra"],
        ]
        private static let pairEndings: [[String]] = [
            ["um", "com", "o", "outro"], ["uma", "com", "a", "outra"], ["um", "no", "lugar", "do", "outro"], ["uma", "no", "lugar", "da", "outra"],
            ["um", "pelo", "outro"], ["uma", "pela", "outra"], ["one", "with", "the", "other"], ["each", "other"],
        ]
        private static let swapConnectors: Set<String> = ["e", "com", "and", "with"]
        private static let fuzzySwapObjects: Set<String> = ["eles", "elas", "janelas", "dois", "duas", "2"]
        private static let barePairCounts: Set<String> = ["dois", "duas", "two", "2"]
        private static let swapPlaceTargets: [String] = ["posicao", "posicoes", "lugar", "lugares", "lado", "lados"]

        private static func isBareRecentPair(_ words: [String]) -> Bool {
            words.allSatisfy { articles.contains($0) || barePairCounts.contains($0) }
                && words.contains(where: barePairCounts.contains)
        }

        private static func isFuzzySwapObject(_ words: [String]) -> Bool {
            !words.isEmpty
                && words.allSatisfy { articles.contains($0) || fuzzySwapObjects.contains($0) }
                && words.contains(where: fuzzySwapObjects.contains)
        }

        /// Common words that start like "posição" but are not it.
        private static let commonPosWords: Set<String> = [
            "posto", "posse", "pose", "postos", "poses", "positivo", "poste", "posts",
        ]
        private static let nearSwapPlaceTargets: [String] = ["posicao", "posicoes"]

        /// The exact place word or its cut start of 3+ letters ("lugar", "lado", "Pos"); the sound distance is
        /// only for "posição"/"posições" and only from a word that starts like it and is not a common one.
        private static func isNearSwapPlace(_ word: String) -> Bool {
            guard word.count >= 3 else { return false }
            if swapPlaceTargets.contains(where: { $0.hasPrefix(word) }) { return true }
            guard word.hasPrefix("pos"), !commonPosWords.contains(word) else { return false }
            return nearSwapPlaceTargets.contains { WordSounds.distance(word, $0) <= 0.35 }
        }

        /// The order of a verb heard as the first person ("coloco", "boto"), next to a place of the window.
        private static let misheardPlacing: [String: String] = [
            "coloco": "coloca", "boto": "bota", "jogo": "joga", "deixo": "deixa", "movo": "move",
            "mando": "manda", "encosto": "encosta", "levo": "leva", "passo": "passa", "arrasto": "arrasta", "ponho": "poe",
        ]

        /// The placing verb as said, or as it was heard as a first person when a place comes after it.
        private func placingVerb(_ at: Int) -> String? {
            if placing.contains(plain[at]) { return plain[at] }
            guard let verb = Self.misheardPlacing[plain[at]] else { return nil }
            guard let said = WindowPlace.said(in: plain, from: at + 1), said.isLed, !said.mayBeOverTheRest else { return nil }
            return verb
        }

        /// A word that moves a window, as said or as heard as a first person.
        private func moves(_ word: String) -> Bool { moving.contains(word) || Self.misheardPlacing[word].map(moving.contains) ?? false }

        /// "o Safari", "essa janela", "a janela do Notas": all that is left before `end`. Nil when it is neither an
        /// application nor a window. `isPlacing`: a verb that places the window of what is named, which may name an open app by a piece of its name.
        private mutating func subject(upTo end: Int, _ applications: CitedApplicationFinder, isPlacing: Bool = false, openedWith verb: String? = nil) -> Subject? {
            defer { start = end }
            // All that was said of it: "o app do meu Ventan" does not open what "Ventan" opens.
            let object = written[start..<end].joined(separator: " ")
            var isWindow = false
            while start < end, articles.contains(plain[start]) || windows.contains(plain[start]) {
                isWindow = isWindow || windows.contains(plain[start])
                start += 1
            }
            guard start < end else { return isWindow ? .front : nil }
            // "Abre um Safari" is how "abre o Safari" is heard; "abre uma janela" asks for a new one.
            if ["um", "uma"].contains(plain[start]), start + 1 < end, !windows.contains(plain[start + 1]) { start += 1 }
            let nameEnd = end > start + 1 && plain[end - 1] == "app" ? end - 1 : end
            let name = plain[start..<nameEnd].joined(separator: " ")
            if CommandGrammar.browserObjects.contains(name),
               let browser = applications.browser(front: CommandGrammar.defaultBrowserObjects.contains(name) ? nil : front) { return .application(browser) }
            let asWritten = written[start..<nameEnd].joined(separator: " ")
            return (applications.application(named: asWritten, isAskedToOpen: verb != nil)
                ?? (isPlacing ? applications.openApplication(named: name) : nil)
                ?? verb.flatMap { applications.application(openedBy: $0 + " " + object, on: system) }).map(Subject.application)
        }

        /// "Agora põe na esquerda.", "joga pra esquerda": a word that says just now makes an order on the window in front, and so does throwing it to a side.
        private static let throwing: Set<String> = ["joga", "jogue", "jogar", "throw"]
        /// A word before the verb that says now: "agora põe na esquerda", "now put it on the left".
        private static let timeLed: Set<String> = ["agora", "now", "ja", "ai", "entao"]

        /// From here to `end` no name is said: nothing after a verb that drags, or "ele" and "it" after one that moves, and a side for a verb of
        /// moving said after a time word or a throw. "Coloca na direita" alone may be about something else on the screen.
        private func isUnnamed(upTo end: Int, isTimeLed: Bool = false, isASide: Bool = false) -> Bool {
            switch end - start {
            case 0:
                if dragging.contains(plain[start - 1]), saysWhereTo(end) { return true }
                return isASide && moves(plain[start - 1]) && (isTimeLed || Self.throwing.contains(plain[start - 1]))
            case 1: return moves(plain[start - 1]) && itAgain.contains(plain[start])
            default: return false
            }
        }

        /// "Para a direita", "to the right": where it is dragged to. "O da direita" is the thing, and "da esquerda" where it comes from.
        private func saysWhereTo(_ index: Int) -> Bool {
            ["para", "pra", "pro"].contains(plain[index]) || written[index].lowercased() == "à" || plain[index...].starts(with: ["to", "the"])
        }

        var startsUnnamed: Bool {
            var rest = self
            let wasTimeLed = rest.skipCourtesy(seeing: Self.timeLed).saw
            guard rest.skipPlacing(), let said = WindowPlace.said(in: plain, from: rest.start) else { return false }
            return said.isLed && !said.mayBeOverTheRest
                && rest.isUnnamed(upTo: said.words.lowerBound, isTimeLed: wasTimeLed, isASide: [.left, .right].contains(said.place))
        }

        func hides(_ applications: CitedApplicationFinder) -> [Order]? {
            var rest = self
            rest.skip(courtesy)
            var end = plain.count
            while end > 0, courtesy.contains(plain[end - 1]) { end -= 1 }
            // With "pra mim" the grammar reads it, and looks for a panel of that name first.
            guard !isForThePerson, rest.skip(hiding), rest.start < end, let subject = rest.subject(upTo: end, applications), let keys = CommonCommand.hideApp.keys(on: system).first
            else { return nil }
            // One that is not open has nothing to hide.
            if case let .application(application) = subject, !application.isOpen { return nil }
            return [Order(application: subject.application, keys: keys)]
        }

        /// "Notes and Mail side by side", "divide a tela entre o Safari e o Notas", "Safari de um lado e Notas do outro".
        func standsSideBySide(_ applications: CitedApplicationFinder) -> [Order]? {
            var asked = self
            asked.skip(courtesy)
            // "Safari de um lado e Notas do outro?" tells what somebody sees.
            let opening = isAskedBack ? nil : asked.splitting, other = isAskedBack ? nil : theOtherSide
            guard let ending = sideBySideEnding ?? other ?? (opening == nil ? nil : []), let toLeft = WindowPlace.left.keys(on: system), let toRight = WindowPlace.right.keys(on: system) else { return nil }
            var rest = self
            rest.skip(courtesy)
            if let opening { rest.start += opening.count } else { rest.skip(placing) }
            var end = plain.count - ending.count
            while opening != nil, end > rest.start, courtesy.contains(plain[end - 1]) { end -= 1 }
            guard rest.start < end, let middle = plain[rest.start..<end].firstIndex(where: { ["e", "and", "com", "with"].contains($0) }) else { return nil }
            var leftEnd = middle
            if other != nil, sideBySideEnding == nil {
                guard let one = oneSide.first(where: { plain[rest.start..<middle].count > $0.count && plain[rest.start..<middle].suffix($0.count).elementsEqual($0) })
                else { return nil }
                leftEnd -= one.count
            }
            guard let left = rest.subject(upTo: leftEnd, applications)?.application else { return nil }
            rest.start = middle + 1
            guard rest.start < end, let right = rest.subject(upTo: end, applications)?.application else { return nil }
            return [Order(application: left, keys: toLeft), Order(application: right, keys: toRight)]
        }

        /// "Safari na esquerda e Notas na direita": every part of the request has to be one of these.
        func places(_ applications: CitedApplicationFinder) -> [Order]? {
            // `opens`: the verb, as written, when it is one that opens.
            var rest = self, orders: [Order] = [], opens: String?, keeps = false
            // "Safari embaixo?" asks about what somebody sees. "Põe o Safari embaixo?" is an order said with the voice going up.
            var isOrder = !isAskedBack
            var isTimeLed = rest.skipCourtesy(seeing: Self.timeLed).saw
            while rest.start < plain.count {
                let hasVerb = rest.skipPlacing()
                if hasVerb {
                    isOrder = true
                    opens = opening.contains(plain[rest.start - 1]) ? written[rest.start - 1] : nil
                    keeps = keeping.contains(plain[rest.start - 1])
                }
                guard let said = WindowPlace.said(in: plain, from: rest.start), let keys = said.place.keys(on: system) else { return nil }
                var end = said.words.lowerBound
                if opens != nil, said.isLed, let second = rest.secondOrder(endingAt: end) {
                    (end, keeps) = (second.afterTheName, keeping.contains(second.verb))
                }
                // "Coloca ele na direita", "arrasta pra esquerda", "agora põe na esquerda": the window in front. "Put it at the top" may be a line of a list.
                let isFront = hasVerb && said.isLed && !said.mayBeOverTheRest
                    && rest.isUnnamed(upTo: end, isTimeLed: isTimeLed, isASide: [.left, .right].contains(said.place))
                // "Snap Safari left", but not "Safari left", which may be news. "Keep the window on the top" is over all others.
                guard isOrder || [.left, .right].contains(said.place), said.isLed || hasVerb, isFront || end > rest.start, !(keeps && said.mayBeOverTheRest),
                      isFront || opens != nil || [.left, .right].contains(said.place) || !namesThings(rest.start..<end),
                      let subject = isFront ? .front : rest.subject(upTo: end, applications, isPlacing: hasVerb && opens == nil, openedWith: opens) else { return nil }
                var lastPlace = said.place
                orders.append(Order(application: subject.application, keys: keys))
                guard rest.goPast(said) else { return nil }
                while isOrder {
                    if let isDenied = rest.takesBack() {
                        rest.skipPlacing()
                        guard let other = WindowPlace.said(in: plain, from: rest.start), other.words.lowerBound == rest.start,
                              let keys = other.place.keys(on: system), rest.goPast(other) else { return nil }
                        if !isDenied {
                            orders[orders.count - 1].keys = keys
                            lastPlace = other.place
                        }
                    } else if let again = WindowPlace.said(in: plain, from: rest.start), again.words.lowerBound == rest.start,
                              again.isLed, again.place == lastPlace,
                              again.words.upperBound == plain.count || !["do", "da", "de", "of"].contains(plain[again.words.upperBound]),
                              !again.mayBeOfSomething || again.words.upperBound == plain.count || !["the", "my"].contains(plain[again.words.upperBound]) {
                        guard rest.goPast(again) else { return nil }
                    } else {
                        break
                    }
                }
                let courtesyThen = rest.skipCourtesy(seeing: Self.timeLed)
                guard courtesyThen.any || rest.start == plain.count || isOrder && isMarked[rest.start - 1] else { return nil }
                isTimeLed = courtesyThen.saw
            }
            return orders.isEmpty ? nil : orders
        }

        /// Skips the placing verb, as said or as heard as a first person next to a place.
        @discardableResult
        private mutating func skipPlacing() -> Bool {
            guard start < plain.count, placingVerb(start) != nil else { return false }
            start += 1
            return true
        }

        /// "Abre o Notas e põe na direita", "open Notes and then put it on the right": the second order before the place, which names
        /// nothing that was not opened. Nil when what is before `end` is anything else.
        private func secondOrder(endingAt end: Int) -> (afterTheName: Int, verb: String)? {
            var at = end - 1
            while at > start, itAgain.contains(plain[at]) || windows.contains(plain[at]) || articles.contains(plain[at]) { at -= 1 }
            guard at > start, let verb = placingVerb(at) else { return nil }
            at -= 1
            if at > start, ["depois", "then"].contains(plain[at]) { at -= 1 }
            guard at > start, ["e", "and"].contains(plain[at]) else { return nil }
            return (at, verb)
        }

        /// False when the rest of it was not heard: "em cima do…".
        private mutating func goPast(_ said: WindowPlace.Said) -> Bool {
            start = said.words.upperBound
            skip(ofTheScreen)
            return !(said.mayBeOfSomething && ["do", "da", "of", "the", "my"].contains(plain[start - 1]))
        }

        /// "Na direita, não, na esquerda": past the words that put another place in that one's. True when it is the other one that is denied
        /// ("na direita, não na esquerda", "on the right, not the left"), as for an application (`OpeningTakenBack`). Nil when nothing is.
        private mutating func takesBack() -> Bool? {
            let from = start
            var isDenied = false
            while start < plain.count {
                if let two = OpeningTakenBack.corrections.first(where: { plain[start...].starts(with: $0) }) {
                    (start, isDenied) = (start + two.count, false)
                } else if plain[start] == "not" {
                    (start, isDenied) = (start + 1, true)
                // "No" is said of a place in Portuguese: "no canto".
                } else if LiveSpeechCoordinator.correctionWords.contains(plain[start]),
                          plain[start] != "no" || isMarked[start] || start + 1 < plain.count && ["on", "in", "at", "to", "the", "left", "right"].contains(plain[start + 1]) {
                    (start, isDenied) = (start + 1, ["nao", "no"].contains(plain[start]) && isMarked[start - 1] && !isMarked[start])
                } else { break }
            }
            return start > from ? isDenied : nil
        }

        /// "Põe as notas embaixo", "put the photos at the top": what is on a page, though applications are called so.
        private func namesThings(_ range: Range<Int>) -> Bool {
            guard windows.isDisjoint(with: plain[range]) else { return false }
            return ["os", "as"].contains(plain[range.lowerBound])
                || plain[range].contains("the") && plain[range.upperBound - 1].hasSuffix("s") && written[range.upperBound - 1].first?.isLowercase == true
        }
    }

    private static let sideBySide = [["lado", "a", "lado"], ["side", "by", "side"], ["um", "do", "lado", "do", "outro"], ["um", "ao", "lado", "do", "outro"],
                                     ["next", "to", "each", "other"]]
    private static let splitting = ["divide", "divida", "dividir"].map { [$0, "a", "tela", "entre"] } + ["split", "divide"].map { [$0, "the", "screen", "between"] }
    private static let oneSide = [["de", "um", "lado"], ["num", "lado"], ["em", "um", "lado"], ["on", "one", "side"], ["on", "1", "side"]]
    private static let theOtherSide = [["do", "outro"], ["no", "outro"], ["do", "outro", "lado"], ["no", "outro", "lado"], ["on", "the", "other"], ["on", "the", "other", "side"]]
    /// Said at the end, it asks for nothing more.
    private static let forThePerson = [["pra", "mim"], ["para", "mim"], ["for", "me"]]
    private static let hiding: Set<String> = ["esconde", "esconda", "esconder", "oculta", "oculte", "ocultar", "hide"]
    private static let placing: Set<String> = [
        "poe", "ponha", "por", "coloca", "coloque", "colocar", "bota", "bote", "botar", "joga", "jogue", "jogar", "deixa", "deixe", "deixar", "encosta",
        "encoste", "encostar", "manda", "mande", "mandar", "move", "mova", "mover", "leva", "leve", "levar", "passa", "passe", "passar", "arrasta",
        "arraste", "arrastar", "abre", "abra", "abrir", "put", "place", "snap", "send", "tile", "drag", "open", "keep", "set", "throw",
    ]
    private static let opening: Set<String> = ["abre", "abra", "abrir", "open"]
    private static let dragging: Set<String> = ["arrasta", "arraste", "arrastar", "drag"]
    /// The ones that only move a window, said of "ele": "abre ele" and "passa ele" may be of something on the screen.
    private static let moving: Set<String> = dragging.union([
        "coloca", "coloque", "colocar", "poe", "ponha", "por", "bota", "bote", "botar", "joga", "jogue", "jogar", "deixa", "deixe", "deixar",
        "manda", "mande", "mandar", "move", "mova", "mover", "put", "throw",
    ])
    private static let itAgain: Set<String> = ["ele", "ela", "it"]
    private static let keeping: Set<String> = ["deixa", "deixe", "deixar", "keep"]
    private static let articles: Set<String> = ["o", "a", "os", "as", "do", "da", "essa", "esta", "esse", "este", "minha", "meu", "the", "this", "my", "of"]
    private static let windows: Set<String> = ["janela", "window", "app", "aplicativo"]
    private static let ofTheScreen: Set<String> = ["side", "half", "da", "do", "of", "the", "my", "tela", "monitor", "screen"]
    private static let courtesy: Set<String> = [
        "e", "and", "agora", "now", "then", "depois", "ai", "entao", "por", "favor", "please", "can", "could", "you", "pode", "voce",
    ]
}

extension WindowPlace {
    /// As macOS writes them in English and in the Portuguese of Brazil and of Portugal.
    public static let menuTitles = ["Move & Resize", "Mover e Redimensionar"]
    public var itemTitles: [String] {
        switch self {
        case .left: ["Left", "Esquerda", "À esquerda"]
        case .right: ["Right", "Direita", "À direita"]
        case .top: ["Top", "Superior", "Em cima"]
        case .bottom: ["Bottom", "Inferior", "Em baixo"]
        case .topLeft: ["Top Left", "Superior Esquerda", "Em cima, à esquerda"]
        case .topRight: ["Top Right", "Superior Direita", "Em cima, à direita"]
        case .bottomLeft: ["Bottom Left", "Inferior Esquerda", "Em baixo, à esquerda"]
        case .bottomRight: ["Bottom Right", "Inferior Direita", "Em baixo, à direita"]
        }
    }

    /// Puts the window in front of `app` there. The keys are only the name of the step: sent by an application they arrive without the mark of the
    /// keyboard's own arrows, and macOS may take them for Control and an arrow, which leave for another desktop. So the window itself is moved, or
    /// the item of the Window menu is pressed: whichever comes first (`movesWindowsFirst`), the other one is for when it fails. The menu slides the
    /// window, and moving it does not. False when both failed, and nil when the person took the window on its way: it is left to them, and nothing was done.
    /// With a question of the system in front no menu is pressed (`mayPlaceWindow`), and whether the window may still be moved is for `moveWindow` to say.
    /// A menu bar is read item by item and no key follows it, so it may take longer than a command that has one.
    func place(_ app: AppRef, by menu: any MenuCommandPressing) async throws -> Bool? {
        let mayPress = await menu.mayPlaceWindow(of: app), movesFirst = await menu.movesWindowsFirst(of: app)
        if movesFirst {
            guard let isThere = await menu.moveWindow(of: app, to: self) else { return nil }
            if isThere {
                if !Task.isCancelled { _ = await menu.keepWindow(of: app, at: self, isThere: true) }
                return true
            }
        }
        guard !Task.isCancelled, mayPress || movesFirst else { return false }
        if mayPress, try await press(app, by: menu) {
            await menu.watchWindow(of: app, goingTo: self)
            return true
        }
        if mayPress, await menu.lastPlacementFailure() == .taken { return nil }
        guard let isThere = movesFirst || Task.isCancelled ? false : await menu.moveWindow(of: app, to: self) else { return nil }
        guard !Task.isCancelled else { return isThere }
        let isKept = await menu.keepWindow(of: app, at: self, isThere: isThere)
        return isThere || isKept
    }

    /// On Linux the shell moves the window with no key, and it alone knows of it from the first moment: the program takes from tenths of a second
    /// to a whole one to tell a reader of its window, its focus and its page, which none of that touches, and the person sees the window stand where
    /// it opened meanwhile.
    public static func isMovedByTheSystem(_ action: Action, on system: HostSystem = .current) -> Bool {
        if system == .linux, case let .press(combo) = action { WindowPlace(combo) != nil } else { false }
    }

    /// The item of the Window menu for this place. False when nothing was pressed.
    public func press(_ app: AppRef, by menu: any MenuCommandPressing) async throws -> Bool {
        try await menu.pressMenuItem(titledAnyOf: itemTitles, inSubmenuTitledAnyOf: Self.menuTitles, in: app, timeout: .milliseconds(800)) != .notPressed
    }

    /// An item that was pressed may do nothing, and a window may stop on its way: one that is not there is moved by itself. False when that failed too, and nil
    /// when nobody can tell or the person took it: that is not to have got there, and nothing more is done to it.
    public func check(_ app: AppRef, by menu: any MenuCommandPressing) async -> Bool? {
        let rests = await menu.windowRests(at: self, of: app)
        guard rests == false else { return rests }
        return Task.isCancelled ? nil : await menu.moveWindow(of: app, to: self)
    }
}
