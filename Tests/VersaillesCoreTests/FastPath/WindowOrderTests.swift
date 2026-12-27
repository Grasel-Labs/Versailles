import Foundation
import Testing
@testable import VersaillesCore

private struct Running: FastPathApplicationResolving {
    var open: Set<String> = ["com.apple.Safari", "com.apple.Notes", "com.google.Chrome", "com.apple.Terminal", "com.apple.Music", "com.apple.Photos"]
    private let apps = [
        "safari": "com.apple.Safari", "notas": "com.apple.Notes", "notes": "com.apple.Notes", "google chrome": "com.google.Chrome", "chrome": "com.google.Chrome",
        "terminal": "com.apple.Terminal", "musica": "com.apple.Music", "music": "com.apple.Music", "fotos": "com.apple.Photos", "photos": "com.apple.Photos",
        "mail": "com.apple.mail",
    ]

    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        apps[name].map { FastPathApplication(displayName: name.capitalized, bundleID: $0) }
    }
    func isApplicationRunning(bundleID: String) -> Bool? { open.contains(bundleID) }
}

/// "Minimiza a tela", "coloca o Safari em tela cheia": the keys of the system do it, and no screen has to be read for it.
@Suite("Windows minimized and filling the screen")
struct WindowOrderTests {
    private func decide(
        _ text: String, resolver: Running = Running(), screen: AccessibilitySnapshot? = nil, on system: HostSystem = .mac
    ) -> FastPathDecision {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var transcript = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test")
        transcript.origin = .typed
        return FastPathEngine(appResolver: resolver, system: system).evaluate(transcript: transcript, sessionOpen: true, snapshot: screen, lastActionLine: nil)
    }

    private func lines(_ decision: FastPathDecision, on system: HostSystem) -> [String] { decision.actions.compactMap { try? $0.line(on: system) } }

    /// The same request on every system: on Windows no key does it, and the step has the name of what is done to the window. Linux keeps the names of the Mac.
    private func expect(_ text: String, _ expected: [String], screen: AccessibilitySnapshot? = nil) {
        let onWindows = ["press cmd+m": "press minimize-window", "press ctrl+cmd+f": "press maximize-window"]
        for system in HostSystem.allCases {
            let decision = decide(text, screen: screen, on: system)
            #expect(decision.route == .local && decision.remainder == nil, "\(text) \(system)")
            #expect(lines(decision, on: system) == (system == .windows ? expected.map { onWindows[$0] ?? $0 } : expected), "\(text) \(system)")
        }
    }

    @Test("The window in front goes out of the way", arguments: [
        "minimiza a janela", "minimiza essa janela", "Minimiza a tela.", "minimiza essa tela aqui", "minimize a janela", "minimiza o app", "minimiza esse aplicativo", "minimiza a janela, por favor",
        "minimize the window", "Minimize this window.", "minimize my window", "minimize this app please", "can you minimize the window for me", "can you minimize the window?",
        "minimise the window", "minimize the screen",
    ])
    func minimizes(_ text: String) { expect(text, ["press cmd+m"]) }

    @Test("The window in front fills the screen", arguments: [
        "maximiza a janela", "maximiza essa tela", "maximize a janela", "maximiza o aplicativo", "coloca a janela em tela cheia", "Coloque essa janela em tela cheia.", "põe a janela na tela inteira",
        "deixa essa janela em tela cheia", "bota a janela na tela toda", "coloca esse app em tela cheia, por favor", "põe a janela no modo tela cheia",
        "maximize the window", "Maximize this window.", "put the window in full screen", "put this window in fullscreen", "make the window full screen", "make this app full screen",
        "make the window fullscreen please", "put the window in full screen mode", "maximise the window", "maximize the screen",
    ])
    func fillsTheScreen(_ text: String) {
        #expect(lines(decide(text, on: .windows), on: .windows) == ["press maximize-window"], "\(text)")
        expectTheMenu(text, front: AppRef(bundleID: "com.example.editor", name: "Editor", pid: 7))
    }

    /// The key of the Mac also takes a window out of full screen, so none is sent for these: the router presses the item that only goes in.
    /// The sentences that always sent it still do, for when there is no such item.
    private func expectTheMenu(_ text: String, front: AppRef) {
        let sent = lines(decide(text), on: .mac)
        #expect(sent.isEmpty || Self.alwaysSentTheKey.contains(text) && sent == ["press ctrl+cmd+f"], "\(text) \(sent)")
        #expect(FastPathEngine(appResolver: Running(), system: .mac).fillsTheScreen(typed(text), front: front) || text == "maximize a janela", "\(text)")
    }

    private static let alwaysSentTheKey: Set<String> = ["maximiza a janela", "maximize a janela", "Maximize this window."]

    private func typed(_ text: String) -> Transcript {
        var transcript = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: .distantPast, updatedAt: .distantPast, providerID: "test")
        transcript.origin = .typed
        return transcript
    }

    @Test("An application fills the screen by its name", arguments: [
        ("maximiza o Chrome", "Chrome", "com.google.Chrome"), ("coloca o Safari em tela cheia", "Safari", "com.apple.Safari"), ("põe o Notas em tela cheia", "Notas", "com.apple.Notes"),
        ("deixa a janela do Notas em tela cheia", "Notas", "com.apple.Notes"), ("maximize Notes", "Notes", "com.apple.Notes"), ("maximise Notes", "Notes", "com.apple.Notes"),
        ("make Safari full screen", "Safari", "com.apple.Safari"), ("put the Safari window in full screen", "Safari", "com.apple.Safari"), ("put Chrome in fullscreen", "Chrome", "com.google.Chrome"),
    ])
    func fillsTheScreenByName(_ text: String, app: String, bundleID: String) {
        #expect(lines(decide(text, on: .windows), on: .windows) == ["open \"\(app)\"", "press maximize-window"], "\(text)")
        expectTheMenu(text, front: AppRef(bundleID: bundleID, name: app, pid: 7))
        let engine = FastPathEngine(appResolver: Running(), system: .mac)
        #expect(!engine.fillsTheScreen(typed(text), front: AppRef(bundleID: "com.example.editor", name: "Editor", pid: 7)), "another one is in front")
    }

    @Test("An application that is open, by its name", arguments: [
        ("minimiza o Safari", "Safari", "press cmd+m"), ("minimiza a janela do Safari", "Safari", "press cmd+m"), ("minimiza o app Notas, por favor", "Notas", "press cmd+m"),
        ("minimize Safari", "Safari", "press cmd+m"), ("minimize the Safari window", "Safari", "press cmd+m"), ("minimize Google Chrome", "Google Chrome", "press cmd+m"),
        ("minimise Safari", "Safari", "press cmd+m"),
    ])
    func byName(_ text: String, app: String, key: String) { expect(text, ["open \"\(app)\"", key]) }

    @Test("One that is not open is not opened for it", arguments: ["minimiza o Mail", "maximize Mail", "coloca o Mail em tela cheia", "make Mail full screen"])
    func notOpen(_ text: String) {
        for system in HostSystem.allCases { #expect(decide(text, on: system).actions.isEmpty, "\(text)") }
    }

    /// In an editor "minimiza o terminal" is its panel, and only the screen tells.
    @Test func theNameMayBeOfAPartOfWhatIsInFront() {
        let editor = AppRef(bundleID: "com.example.editor", name: "Editor", pid: 7)
        let panel = ScreenElement(id: ElementID(rawValue: "e1"), role: .tab, rawRole: "AXTab", title: "Terminal", label: "Terminal",
                                  frame: Rect(x: 10, y: 10, width: 80, height: 20), app: editor)
        let screen = AccessibilitySnapshot(app: editor, elements: [panel], capturedAt: Date(timeIntervalSince1970: 0))
        for text in ["minimiza o terminal", "maximiza o Terminal", "coloca o terminal em tela cheia", "minimiza a janela do terminal", "minimize the terminal window"] {
            for system in HostSystem.allCases { #expect(decide(text, screen: screen, on: system).actions.isEmpty, "\(text)") }
            #expect(FastPathEngine(appResolver: Running(), system: .windows).mayHideAPartOfTheWindow(decide(text, on: .windows), typed(text)), "\(text)")
        }
        #expect(!FastPathEngine(appResolver: Running(), system: .mac).mayHideAPartOfTheWindow(decide("minimiza o app Terminal"), typed("minimiza o app Terminal")))
        expect("minimiza o app Terminal", ["open \"Terminal\"", "press cmd+m"], screen: screen)
    }

    /// Nothing here is done to a window by a key.
    @Test("Anything else is as it was", arguments: Self.lookAlikes)
    func anythingElse(_ text: String) {
        for system in HostSystem.allCases {
            let done = lines(decide(text, on: system), on: system)
            #expect(!FastPathEngine(appResolver: Running(), system: system).fillsTheScreen(typed(text), front: AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 7)), "\(text)")
            #expect(!done.contains { ["press cmd+m", "press ctrl+cmd+f", "press minimize-window", "press maximize-window"].contains($0) }, "\(text) \(system) \(done)")
        }
    }

    @Test func thereAreEnoughOfThem() {
        #expect(Set(Self.lookAlikes).count >= 150)
        #expect(Self.lookAlikes.filter { $0.contains(/\b(the|this|my|I|to|it|and|full screen|window|minimize|maximize|how)\b/) }.count >= 60)
    }

    private static let lookAlikes: [String] = [
        // Asked about.
        "como eu minimizo a janela?", "como minimizar a janela?", "como eu coloco a janela em tela cheia?", "dá pra minimizar a janela?", "por que a janela minimiza sozinha?",
        "qual é o atalho pra maximizar a janela?", "o que acontece se eu minimizar a janela?", "minimizar a janela fecha o app?", "a janela está em tela cheia?", "você minimizou a janela?",
        "how do I minimize the window?", "how do I put the window in full screen?", "why did the window minimize?", "what is the shortcut to maximize the window?",
        "minimize the window?", "put the window in full screen?", "coloca a janela em tela cheia?", "minimiza o Safari?", "“minimize the window”", "\"maximize the window\"",
        "does it minimize the window?", "did you minimize the window?", "is the window full screen?", "where did the minimized window go?", "what happens if I maximize the window?",
        // Said or quoted, or not wanted.
        "ele disse minimiza a janela", "escreve minimiza a janela", "digita coloca a janela em tela cheia", "o texto diz maximiza a janela", "pesquisa minimiza a janela", "não minimiza a janela",
        "não coloca a janela em tela cheia", "nunca maximiza a janela", "eu minimizei a janela", "a janela minimizou", "minimizei o Safari", "o Safari está em tela cheia",
        "she said minimize the window", "type minimize the window", "write make the window full screen", "the text says maximize the window", "search for minimize the window", "don't minimize the window",
        "do not put the window in full screen", "never maximize the window", "I minimized the window", "the window got minimized", "I minimized Safari", "Safari is in full screen",
        // Something else goes with it.
        "minimiza a janela e abre o Notas", "minimiza a janela depois que terminar", "minimiza a janela quando o vídeo acabar", "minimiza a janela e a outra também", "minimiza a janela amanhã às dez",
        "maximiza a janela se couber", "coloca a janela em tela cheia e aumenta o volume", "coloca a janela em tela cheia no outro monitor", "coloca o Safari e o Notas em tela cheia", "minimiza o Safari e o Notas",
        "minimize the window and open Notes", "minimize the window when it finishes", "minimize the window after the call", "maximize the window if it fits", "put the window in full screen and turn it up",
        "put the window in full screen on the other display", "put Safari and Notes in full screen", "minimize Safari and Notes", "minimize the window at ten tomorrow", "make the window full screen on my TV",
        // More than one, or another one.
        "minimiza tudo", "minimiza todas as janelas", "minimiza as janelas", "minimiza as outras janelas", "minimiza a outra janela", "maximiza a janela de baixo", "minimiza a primeira janela",
        "coloca a janela de baixo em tela cheia", "coloca as duas janelas em tela cheia", "coloca a outra janela em tela cheia", "minimiza a janela da direita", "minimiza duas janelas",
        "minimize everything", "minimize all windows", "minimize the windows", "minimize the other windows", "minimize the other window", "maximize the bottom window", "minimize the first window",
        "put the bottom window in full screen", "put both windows in full screen", "put the other window in full screen", "minimize the window on the right", "minimize two windows",
        // Something that is no window.
        "minimiza o painel", "minimiza a barra lateral", "minimiza os custos", "minimiza o risco", "minimiza o impacto", "minimiza a planilha", "minimiza o chat", "minimiza o gráfico", "minimiza as fotos", "minimiza isso",
        "maximiza o lucro", "maximiza o gráfico", "maximiza a imagem", "maximiza as chances", "maximiza o desempenho", "maximiza a foto", "maximiza o brilho", "maximiza a fonte",
        "minimize the panel", "minimize the sidebar", "minimize the costs", "minimize the risk", "minimize the impact", "minimize the spreadsheet", "minimize the chat", "minimize the chart", "minimize the photos", "minimize it",
        "maximize profit", "maximize the chart", "maximize the picture", "maximize our chances", "maximize the performance", "maximize the photo", "maximize the brightness", "maximize the font",
        // Another size, or another place.
        "aumenta a janela", "diminui a janela", "deixa a janela maior", "deixa a janela menor", "coloca a janela no centro", "coloca a janela no outro monitor", "restaura a janela", "move a janela pra cima",
        "coloca a janela em cima da outra", "deixa a janela na metade de cima", "coloca a janela em 80 por cento da tela", "estica a janela", "coloca a janela por cima", "deixa a janela cheia de abas",
        "make the window bigger", "make the window smaller", "make the window wider", "center the window", "put the window on the other monitor", "restore the window", "move the window up", "resize the window",
        "put the window on top", "make the window taller", "put the window at the top half", "make the window fill half the screen", "stretch the window", "make the window transparent",
        // The full screen of something else, or leaving it.
        "coloca a foto em tela cheia", "coloca a apresentação em tela cheia", "coloca o gráfico em tela cheia", "coloca a planilha em tela cheia", "coloca o jogo em tela cheia", "coloca uma janela em tela cheia",
        "tira a janela da tela cheia", "tira o Safari da tela cheia", "a tela cheia de janelas abertas me irrita", "coloca um aviso na tela cheia", "minha tela inteira ficou preta", "limpa a tela inteira",
        "put the photo in full screen", "put the presentation in full screen", "put the chart in full screen", "put the spreadsheet in full screen", "make the game full screen", "make a full screen window",
        "take the window out of full screen", "take Safari out of full screen", "the whole screen went black", "put a note on the whole screen", "make a full screen banner", "make full screen the default",
    ]
}
