import Foundation
import Testing
@testable import VersaillesRuntime
@testable import VersaillesCore

private func installed(_ names: [String]) -> InstalledAppsCatalog {
    InstalledAppsCatalog(initialApps: names.map {
        InstalledApp(displayName: $0, bundleID: "dev.test." + $0.replacingOccurrences(of: " ", with: ""), path: "/Applications/\($0).app")
    })
}

private final class Clock: @unchecked Sendable { var instant = ContinuousClock.now }

/// "Abre o meu…" with a pause opened Mail: a short, ordinary word is no name of an application that only resembles it.
@Suite("ShortWordsOpenNothing")
struct ShortWordsOpenNothingTests {
    private let shipped = installed([
        "Mail", "Terminal", "Safari", "Finder", "Casa", "Calculadora", "Calendário", "Contatos", "Senhas", "Tempo", "Lupa",
        "Notas", "Notas Adesivas", "Mapas", "Fotos", "Jogos", "Buscar", "Photo Booth", "Mensagens", "Microsoft Store",
    ])

    private func decide(
        _ text: String, origin: RequestOrigin = .shortcut, system: HostSystem = .mac, with apps: InstalledAppsCatalog? = nil
    ) -> FastPathDecision {
        let now = Date()
        let transcript = Transcript(id: UUID(), text: text, isFinal: true, locale: text.hasPrefix("open") ? "en-US" : "pt-BR",
                                    startedAt: now, updatedAt: now, providerID: "apple-speech", origin: origin)
        return FastPathEngine(appResolver: apps ?? shipped, system: system)
            .evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    private static let owners = [
        "abre o meu", "Abre o meu.", "abre os meus", "abre a minha", "abre as minhas", "abre o seu", "abre o teu",
        "abre o meu app", "abre o meu aplicativo", "abre o app do meu", "open my", "open your", "open my app",
    ]

    @Test(arguments: owners)
    func whoseItIsWaitsForWhatItIs(_ text: String) {
        for system in [HostSystem.mac, .windows] {
            for origin in [RequestOrigin.shortcut, .openMicrophone] {
                let decision = decide(text, origin: origin, system: system)
                #expect(decision.actions.isEmpty && decision.clarification == nil, "\(text) \(system) \(origin): \(decision)")
                #expect(decision.reason == .incompleteUtterance, "\(text) \(system) \(origin): \(decision)")
            }
        }
    }

    @Test func anAppCalledSoInWholeOpens() {
        #expect(decide("abre o meu", with: installed(["Meu", "Mail"])).actions == [.openApplication(name: "Meu")])
        // A part of a name is not the name.
        #expect(decide("abre o meu", with: installed(["Meu Bloco", "Mail"])).actions.isEmpty)
    }

    /// Held, with a pause after each word: what is on the way is waited for.
    @Test func nothingOpensBeforeWhatItIsIsSaid() {
        let apps = shipped
        let pause = RequestAtAPause(
            fastPath: FastPathEngine(appResolver: apps, system: .mac), applicationNames: { apps.snapshot().map(\.displayName) },
            locale: "pt-BR")
        for sentence in ["Abre o meu", "abre os meus", "abre o meu app"] {
            var live = LiveSpeechCoordinator(
                fastPath: FastPathEngine(appResolver: apps, system: .mac), applicationNames: { apps.snapshot().map(\.displayName) })
            let words = sentence.split(separator: " ")
            for count in 1...words.count {
                let said = words.prefix(count).joined(separator: " "), now = Date()
                let transcript = Transcript(id: UUID(), text: said, isFinal: false, locale: "pt-BR", startedAt: now,
                                            updatedAt: now, providerID: "parakeet-local")
                #expect(live.atThePause(transcript).compactMap(\.application).isEmpty, "\(said)")
                #expect(!pause.mayRun(said), "\(said)")
            }
        }
    }

    @Test(arguments: [
        "abre o se", "abre o ter", "abre o tem", "abre o dia", "abre o mas", "abre o sem", "abre o no", "abre o me",
        "abre o te", "abre a conta", "abre o hoje", "abre o nome", "abre o caso", "abre o dentro",
        "open all", "open if", "open in", "open we", "open but", "open some", "open case", "open there", "open make",
        "open sorry", "open story", "abre o mil",
    ])
    func anOrdinaryWordOpensNothing(_ text: String) {
        let decision = decide(text)
        #expect(!decision.actions.contains { if case .openApplication = $0 { true } else { false } }, "\(text): \(decision.actions)")
        if case .chooseApplication = decision.clarification { Issue.record("\(text): \(decision)") }
    }

    /// The small words of talk are no name either, however close one is.
    @Test(arguments: [
        ("abre o tá", "Tao"), ("abre o aí", "Air"), ("abre o bora", "Boro"), ("abre o ué", "Uer"), ("abre o né", "Neo"),
        ("abre o eita", "Eite"), ("abre o opa", "Opal"), ("abre o hein", "Heino"), ("abre o peraí", "Perau"),
        ("open nope", "Nopa"), ("open yeah", "Yeha"), ("open hey", "Hex"), ("open uh", "Uhu"),
    ])
    func aWordOfTalkOpensNothing(_ text: String, _ near: String) {
        #expect(!decide(text, with: installed([near])).actions.contains(.openApplication(name: near)), "\(text)")
    }

    /// "Word", "News", "Teams" and "Zoom" asked for still open, the first three while they are said too.
    @Test(arguments: [
        ("abre o Word", "Microsoft Word"), ("open Word", "Microsoft Word"), ("abre o Teams", "Microsoft Teams"),
        ("vai para o Teams", "Microsoft Teams"), ("abre o Zoom", "zoom.us"), ("open News", "News"),
    ])
    func aWordThatNamesAProgramStillOpensIt(_ said: String, _ app: String) {
        let apps = installed(["Microsoft Word", "Microsoft Teams", "zoom.us", "News", "Mail"])
        #expect(decide(said, with: apps).actions == [.openApplication(name: app)])
        // "Zoom" is no whole word of "zoom.us", so it waits for the end of the sentence.
        if app != "zoom.us" { #expect(Self.opened(midSpeech: said, with: apps, system: .mac) == [app]) }
    }

    /// Said to the app (typed, after its shortcut, with its name), a program that is not there is said to be missing.
    @Test(arguments: [("abre o meio", "meio"), ("open the middle", "middle"), ("abre o trabalho", "trabalho")])
    func saidToTheAppAMissingProgramIsSaid(_ text: String, _ name: String) {
        for decision in [
            decide(text, origin: .shortcut), decide(text, origin: .typed),
            decide("Versailles, " + text, origin: .openMicrophone), decide("Versailles, " + text, origin: .wakePhrase),
        ] {
            #expect(decision.actions.isEmpty && decision.clarification == .applicationNotFound(name: name), "\(text): \(decision)")
        }
    }

    /// Heard by an open microphone with no name called, it may be for somebody else: nothing is said.
    @Test(arguments: ["abre o meio", "open the middle", "abre o trabalho"])
    func overheardItStaysQuiet(_ text: String) {
        let decision = decide(text, origin: .openMicrophone)
        #expect(decision.actions.isEmpty && decision.clarification == nil, "\(text): \(decision)")
    }

    /// "Abre um app" names none, and what the window in front calls so is looked for there.
    @Test func aCommonWordThatIsNoProgramGoesOn() {
        #expect(decide("abre um app").clarification == nil)
        let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 1)
        let button = ScreenElement(id: ElementID(rawValue: "1"), role: .button, rawRole: "AXButton", title: "Início", app: safari)
        let screen = AccessibilitySnapshot(app: safari, elements: [button], capturedAt: Date())
        let now = Date()
        let transcript = Transcript(id: UUID(), text: "abre o início", isFinal: true, locale: "pt-BR", startedAt: now,
                                    updatedAt: now, providerID: "apple-speech", origin: .shortcut)
        let decision = FastPathEngine(appResolver: shipped, system: .mac)
            .evaluate(transcript: transcript, sessionOpen: true, snapshot: screen, lastActionLine: nil)
        #expect(decision.clarification == nil, "\(decision)")
    }

    /// The same by the rules alone, with words and applications that are on no list.
    @Test func aShortWordIsAWholeWordOfANameOrNothing() {
        let apps = installed(["Zimbro", "Lume", "T3 Code (Nightly)"])
        #expect(decide("abre o zim", with: apps).actions.isEmpty)
        #expect(decide("abre o zimb", with: apps).actions == [.openApplication(name: "Zimbro")])
        #expect(decide("abre o T3", with: apps).actions == [.openApplication(name: "T3 Code (Nightly)")])
        // A vowel heard another way is the same name; another consonant is another word.
        #expect(decide("abre o lumi", with: apps).actions == [.openApplication(name: "Lume")])
        #expect(decide("abre o rume", with: apps).actions.isEmpty)
        #expect(decide("abre o luve", with: apps).actions.isEmpty)
    }

    @Test(arguments: [
        ("abre o meil", "Mail"), ("abre o termimal", "Terminal"), ("abre o terminau", "Terminal"), ("abre o safri", "Safari"),
        ("abre a cauculadora", "Calculadora"), ("abre o calc", "Calculadora"), ("abre o fainder", "Finder"),
        ("abre a foto", "Fotos"), ("abre o mapa", "Mapas"), ("abre o jogo", "Jogos"),
    ])
    func aNameHeardAlmostRightStillOpens(_ text: String, _ app: String) {
        #expect(decide(text).actions == [.openApplication(name: app)], "\(text): \(decide(text))")
    }

    /// While the sentence is still said, only a name opens: what only resembles one waits for the whole of it.
    @Test func whileItIsSaidOnlyANameOpens() {
        let apps = installed(["Mail", "Safari", "Lousa", "Adobe Photoshop 2025", "Bloco Azul (Nightly)"])
        func opened(_ said: String) -> [String] {
            var live = LiveSpeechCoordinator(
                fastPath: FastPathEngine(appResolver: apps, system: .mac), applicationNames: { apps.snapshot().map(\.displayName) })
            let now = Date()
            return live.atThePause(Transcript(id: UUID(), text: said, isFinal: false, locale: "pt-BR", startedAt: now,
                                              updatedAt: now, providerID: "parakeet-local")).compactMap(\.application).map(\.displayName)
        }
        // A name, a listed mishearing, whole words of a name, its letters heard with other spaces.
        for (said, app) in [("abre a Lousa", "Lousa"), ("abre o saafari", "Safari"), ("abre o Photoshop", "Adobe Photoshop 2025"),
                            ("abre o sa fari", "Safari")] {
            #expect(opened(said) == [app], "\(said)")
        }
        // By a letter, by the start of a name, by ear: said whole, each opens.
        for (said, app) in [("abre o meil", "Mail"), ("abre o louza", "Lousa"), ("abre o adobe photo", "Adobe Photoshop 2025"),
                            ("abre o safarri", "Safari")] {
            #expect(opened(said) == [], "\(said)")
            #expect(decide(said, with: apps).actions == [.openApplication(name: app)], "\(said)")
        }
    }

    private static let factory = [
        "Mail", "Finder", "Safari", "Terminal", "Notas", "Mapas", "Calendário", "Calculadora", "Casa", "Fotos", "Jogos",
        "Outlook", "Bloco de Notas", "Explorador de Arquivos", "Maps",
    ]

    private static func opened(midSpeech said: String, with apps: InstalledAppsCatalog, system: HostSystem) -> [String] {
        var live = LiveSpeechCoordinator(
            fastPath: FastPathEngine(appResolver: apps, system: system), applicationNames: { apps.snapshot().map(\.displayName) })
        let now = Date()
        return live.atThePause(Transcript(id: UUID(), text: said, isFinal: false, locale: "pt-BR", startedAt: now,
                                          updatedAt: now, providerID: "parakeet-local")).compactMap(\.application).map(\.displayName)
    }

    /// What opens once the words rest, as the recognizers that tell of no pause have it.
    private static func opened(atRest said: String, with apps: InstalledAppsCatalog, system: HostSystem) -> [String] {
        let clock = Clock()
        var live = LiveSpeechCoordinator(
            fastPath: FastPathEngine(appResolver: apps, system: system), applicationNames: { apps.snapshot().map(\.displayName) },
            now: { clock.instant })
        let now = Date()
        let requests = live.ingest(Transcript(id: UUID(), text: said, isFinal: false, locale: "pt-BR", startedAt: now,
                                              updatedAt: now, providerID: "windows-parakeet"))
        clock.instant += .seconds(3)
        return (requests + live.poll()).compactMap(\.application).map(\.displayName)
    }

    private static let inPortuguese = ["Bloco de Notas", "Pintura", "Lousa", "Microsoft Word"]
    private static let inEnglish = ["Notepad", "Sketchbook", "Slate", "Microsoft Word"]

    /// "Abre o bloco de notas e…", with "abre a pintura" still to come: the name is whole, and what joins the two is no part of it.
    @Test(arguments: [
        ("abre o bloco de notas e", "Bloco de Notas"), ("Abre o bloco de notas,", "Bloco de Notas"), ("abre a pintura e", "Pintura"),
        ("abre a lousa e", "Lousa"), ("abre a lousa,", "Lousa"), ("abre o Microsoft Word e", "Microsoft Word"),
        ("open Notepad and", "Notepad"), ("Open Notepad,", "Notepad"), ("open the sketchbook and", "Sketchbook"),
        ("open Slate and", "Slate"), ("open Microsoft Word and", "Microsoft Word"),
    ])
    func aWholeNameOpensAtWhatJoinsItToTheNextOrder(_ said: String, _ app: String) {
        let isEnglish = said.lowercased().hasPrefix("open"), names = isEnglish ? Self.inEnglish : Self.inPortuguese
        for system in [HostSystem.mac, .windows] {
            // Another name that goes on in another way is not on its way here.
            for apps in [installed(names)] + (said.hasSuffix(",") ? [] : [installed(names + [app + " Beta"])]) {
                #expect(Self.opened(midSpeech: said, with: apps, system: system) == [app], "\(said) \(system)")
                #expect(Self.opened(atRest: said, with: apps, system: system) == [app], "\(said) \(system)")
            }
            let longer = installed(names + [app + (isEnglish ? " and Notes" : " e Lembretes")])
            #expect(Self.opened(midSpeech: said, with: longer, system: system) == [], "\(said) \(system)")
            #expect(Self.opened(atRest: said, with: longer, system: system) == [], "\(said) \(system)")
        }
    }

    /// "Aí", "né", "now" after a whole name add nothing to it: it opens at the pause, and by itself, never one that resembles them together.
    @Test(arguments: [
        ("abre o bloco de notas aí", "Bloco de Notas"), ("abre a pintura, né", "Pintura"), ("abre a lousa, tá?", "Lousa"),
        ("abre a lousa agora", "Lousa"), ("abre o Word ok", "Microsoft Word"), ("vai para a lousa aí", "Lousa"),
        ("abre a lousa aí, por favor", "Lousa"), ("abre o app Lousa aí", "Lousa"), ("abre a lousa aí e", "Lousa"),
        ("open Notepad now", "Notepad"), ("open the sketchbook, ok?", "Sketchbook"), ("open Slate now, please", "Slate"),
        ("open the Slate app now", "Slate"), ("open Slate now and", "Slate"), ("go to Slate now", "Slate"),
    ])
    func whatIsSaidLooselyAfterANameIsNoPartOfIt(_ said: String, _ app: String) {
        let isEnglish = said.hasPrefix("open") || said.hasPrefix("go"), names = isEnglish ? Self.inEnglish : Self.inPortuguese + ["Notepad++"]
        let word = ["aí", "né", "tá", "agora", "ok", "now"].first { said.contains(" \($0)") } ?? ""
        for system in [HostSystem.mac, .windows] {
            #expect(Self.opened(midSpeech: said, with: installed(names), system: system) == [app], "\(said) \(system)")
            #expect(Self.opened(atRest: said, with: installed(names), system: system) == [app], "\(said) \(system)")
            if !said.hasSuffix("e"), !said.hasSuffix("and") {
                #expect(decide(said, system: system, with: installed(names)).actions == [.openApplication(name: app)], "\(said) \(system)")
            }
            // The word may begin the rest of a longer name.
            if said.hasSuffix(word) {
                let longer = installed(names + ["\(app) \(word) Studio"])
                #expect(Self.opened(midSpeech: said, with: longer, system: system) == [], "\(said) \(system)")
            }
        }
    }

    /// The word may be the end of the name itself, and only a whole name goes without it.
    @Test func aLooseWordThatIsPartOfTheNameStays() {
        let apps = installed(["Lume", "Lume AI", "Bloco Azul", "Notepad++", "Pintura"])
        #expect(Self.opened(midSpeech: "abre o Lume aí", with: apps, system: .mac) == ["Lume AI"])
        #expect(Self.opened(midSpeech: "abre o Lume AI e", with: apps, system: .mac) == ["Lume AI"])
        #expect(decide("abre o Lume aí", with: apps).actions == [.openApplication(name: "Lume AI")])
        for said in ["abre o bloco aí", "abre a pintu aí", "abre a pintula né", "abre o meu aí", "abre o aí", "abre o bloco e"] {
            #expect(Self.opened(midSpeech: said, with: apps, system: .mac) == [], "\(said)")
            #expect(Self.opened(atRest: said, with: apps, system: .windows) == [], "\(said)")
        }
    }

    /// The word went with the order: the final brings only what was asked after it.
    @Test func theLooseWordIsNoRequestOfItsOwn() {
        let apps = installed(Self.inPortuguese + ["Notepad++"]), now = Date()
        func words(_ text: String, isFinal: Bool = false) -> Transcript {
            Transcript(id: UUID(), text: text, isFinal: isFinal, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "parakeet-local")
        }
        for word in ["aí", "né", "tá", "agora"] {
            var live = LiveSpeechCoordinator(
                fastPath: FastPathEngine(appResolver: apps, system: .windows), applicationNames: { apps.snapshot().map(\.displayName) })
            #expect(live.atThePause(words("abre o bloco de notas \(word)")).compactMap(\.application).map(\.displayName) == ["Bloco de Notas"])
            var more = live
            #expect(live.ingest(words("Abre o bloco de notas \(word).", isFinal: true)).map { "\($0.kind)" } == ["finalHandled"], "\(word)")
            let rest = more.ingest(words("Abre o bloco de notas \(word) e abre a pintura.", isFinal: true))
            #expect(rest.map { if case let .finalTurn(order) = $0.kind { order.text } else { "\($0.kind)" } } == ["e abre a pintura."], "\(word)")
        }
    }

    /// "App" beside the name is no part of it, whichever name of the application is said.
    @Test(arguments: [
        ("abre o app Lousa", "Lousa"), ("abre o aplicativo Pintura", "Pintura"), ("abre o programa Lousa e", "Lousa"),
        ("abre o app Calculadora", "Calculadora"), ("open the Calculator app", "Calculadora"), ("open the app Slate", "Lousa"),
        ("open the Slate app and", "Lousa"), ("open the Sticky Notes app", "Notas Autoadesivas"), ("open the Notes app", "Notas Autoadesivas"),
    ])
    func saidToBeAnAppItOpensWhileItIsSaid(_ said: String, _ app: String) {
        for system in [HostSystem.mac, .windows] {
            #expect(Self.opened(midSpeech: said, with: Self.withTwoNames, system: system) == [app], "\(said) \(system)")
            #expect(Self.opened(atRest: said, with: Self.withTwoNames, system: system) == [app], "\(said) \(system)")
        }
    }

    /// "Open Notes and write hello", on a Windows in Portuguese: the name in the other language is a name of it as well.
    @Test func whatFollowsAWholeWordOfTheOtherNameDoesNotHoldIt() {
        for (said, app) in [("open Notes", "Notas Autoadesivas"), ("open Notes and write hello", "Notas Autoadesivas"),
                            ("open Slate and write hello", "Lousa")] {
            #expect(Self.opened(midSpeech: said, with: Self.withTwoNames, system: .windows) == [app], "\(said)")
        }
        for said in ["open Note and write hello", "open Stick and write hello"] {
            #expect(Self.opened(midSpeech: said, with: Self.withTwoNames, system: .windows) == [], "\(said)")
        }
    }

    private static let withTwoNames = InstalledAppsCatalog(initialApps: [
        ("Notas Autoadesivas", "Sticky Notes", "dev.test.notes"), ("Calculadora", "Calculator", "com.apple.calculator"),
        ("Lousa", "Slate", "dev.test.slate"), ("Pintura", "Paint", "dev.test.paint"),
    ].map { InstalledApp(displayName: $0, bundleID: $2, path: "/Applications/\($0).app", alternateNames: [$1]) })

    /// One cut short, or that only resembles a name, waits for the whole sentence there too.
    @Test(arguments: [
        "abre o bloco de nota e", "abre a pintula e", "abre a pintu e", "abre a louza e", "abre o meu e", "abre o e",
        "open the sketchbock and", "open notepa and", "open slat and", "open my and",
    ])
    func whatOnlyResemblesANameWaitsBeforeTheNextOrderToo(_ said: String) {
        let apps = installed(said.hasPrefix("open") ? Self.inEnglish : Self.inPortuguese)
        for system in [HostSystem.mac, .windows] {
            #expect(Self.opened(midSpeech: said, with: apps, system: system) == [], "\(said) \(system)")
            #expect(Self.opened(atRest: said, with: apps, system: system) == [], "\(said) \(system)")
        }
    }

    /// What the session is asked for has no "e" at its end. The final brings the rest, or nothing when that ran at a pause too.
    @Test(arguments: [(["abre a lousa", "abre a pintura"], "e"), (["open Slate", "open Notepad"], "and")])
    func theNextOrderComesAfterIt(_ said: [String], _ joiner: String) {
        let apps = installed(joiner == "and" ? Self.inEnglish : Self.inPortuguese), now = Date()
        let whole = said.joined(separator: " \(joiner) ")
        func words(_ text: String, isFinal: Bool = false) -> Transcript {
            Transcript(id: UUID(), text: text, isFinal: isFinal, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "parakeet-local")
        }
        func orders(_ requests: [LiveSpeechRequest]) -> [String] {
            requests.map { switch $0.kind { case let .immediate(order), let .finalTurn(order): order.text; default: "\($0.kind)" } }
        }
        var live = LiveSpeechCoordinator(
            fastPath: FastPathEngine(appResolver: apps, system: .windows), applicationNames: { apps.snapshot().map(\.displayName) })
        #expect(orders(live.atThePause(words("\(said[0]) \(joiner)"))) == [said[0]])
        var bySteps = live
        #expect(orders(live.ingest(words(whole + ".", isFinal: true))) == ["\(joiner) \(said[1])."])
        #expect(orders(bySteps.atThePause(words("\(whole) \(joiner)"))) == [said[1]])
        #expect(orders(bySteps.ingest(words(whole + ".", isFinal: true))) == ["finalHandled"])
    }

    /// Names cut off while being said, each of which opened Mail or Finder (recordings read by the local recognizer).
    @Test(arguments: [
        "abre o calo", "abre o canal", "abre o sapo", "abre o gui", "abre o man", "open man", "go full", "open full",
        "vai para o fingo",
    ])
    func aCutNameOpensNeitherMailNorFinder(_ said: String) {
        let apps = installed(Self.factory), wrong: Set<String> = ["Mail", "Finder", "Outlook", "Explorador de Arquivos"]
        for system in [HostSystem.mac, .windows] {
            #expect(wrong.isDisjoint(with: Self.opened(midSpeech: said, with: apps, system: system)), "\(said) \(system)")
            let decision = decide(said, system: system, with: apps)
            for action in decision.actions {
                if case let .openApplication(name) = action { #expect(!wrong.contains(name), "\(said) \(system): \(name)") }
            }
            if case .chooseApplication = decision.clarification { Issue.record("\(said) \(system): \(decision)") }
        }
    }

    /// "Open map" may be Maps once it is the whole sentence; before that it may be the start of "open mail".
    @Test(arguments: ["open map", "abre as llotas"])
    func aNameByResemblanceWaitsForTheFinal(_ said: String) {
        let apps = installed(Self.factory)
        for system in [HostSystem.mac, .windows] {
            #expect(Self.opened(midSpeech: said, with: apps, system: system) == [], "\(said) \(system)")
        }
    }

    /// The start of "Open my terminal", as the recognizer has written it.
    @Test(arguments: ["Open the same.", "open same", "open my", "abre o meu", "abre os meus"])
    func theStartOfASentenceIsNoMail(_ said: String) {
        #expect(decide(said).actions.isEmpty, "\(said): \(decide(said).actions)")
    }
}
