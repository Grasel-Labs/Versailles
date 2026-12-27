import Foundation
import Testing
@testable import VersaillesCore

private struct Apps: FastPathApplicationResolving {
    var apps = [
        FastPathApplication(displayName: "Finder", bundleID: "com.apple.finder"),
        FastPathApplication(displayName: "Safari", bundleID: "com.apple.Safari"),
        FastPathApplication(displayName: "Spotify", bundleID: "com.spotify.client"),
        FastPathApplication(displayName: "System Settings", bundleID: "com.apple.systempreferences"),
        FastPathApplication(displayName: "Visual Studio Code", bundleID: "com.microsoft.VSCode"),
    ]

    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }

    func resolveExactApplication(named name: String) -> FastPathApplication? {
        let said = TextNormalizer.normalize(name)
        return apps.first { $0.bundleID == name || TextNormalizer.normalize($0.displayName) == said }
    }
}

/// "Abre a pasta Imagens", "abre as configurações de som", "open Safari settings": on the Mac these open with no model, as the
/// folders and the pages of the Settings already did on Windows.
@Suite("Folders and settings of the Mac")
struct MacFoldersAndSettingsTests {
    private static let home = URL(fileURLWithPath: "/Users/ana", isDirectory: true)

    private func evaluate(_ text: String, system: HostSystem = .mac, on snapshot: AccessibilitySnapshot? = nil) -> FastPathDecision {
        var config = FastPathConfig.default
        config.systemFolders = switch system {
        case .mac: FastPathConfig.macSystemFolders(home: Self.home)
        case .windows: FastPathConfig.windowsSystemFolders
        case .linux: ["musicas": "Músicas", "music": "Músicas"]
        }
        let now = Date()
        return FastPathEngine(config: config, appResolver: Apps(), system: system).evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                                   providerID: FastPathEngine.typedProviderID),
            sessionOpen: true, snapshot: snapshot, lastActionLine: nil)
    }

    private func lines(_ decision: FastPathDecision) -> [String] {
        decision.route == .local ? decision.actions.compactMap { try? $0.line } : []
    }

    @Test("A folder with no key of its own opens by its address", arguments: [
        ("abre a pasta Imagens", "Pictures"), ("abre a pasta de imagens", "Pictures"), ("open the Pictures folder", "Pictures"),
        ("abre a pasta Músicas", "Music"), ("abre a pasta de música", "Music"), ("open the Music folder", "Music"),
        ("abre a pasta Vídeos", "Movies"), ("abre a pasta Filmes", "Movies"), ("open the Movies folder", "Movies"),
        ("open my Pictures folder", "Pictures"), ("abre a pasta Imagens, por favor", "Pictures"),
    ])
    func folders(text: String, folder: String) {
        #expect(lines(evaluate(text)) == ["open-url file:///Users/ana/\(folder)/"], "\(text)")
    }

    /// The same words where a folder opens by its name, as on Linux: each system keeps its own way, and a question opens nothing.
    @Test("One's own folder opens in the way of each system", arguments: [
        ("abre a pasta minhas músicas", "Music", "Músicas"), ("open my music folder", "Music", "Músicas"),
        ("abre a pasta minhas músicas?", nil, nil), ("open my music folder?", nil, nil),
        ("abre a pasta minhas músicas antigas", nil, nil), ("open my old music folder", nil, nil),
    ] as [(String, String?, String?)])
    func ownFolder(text: String, onTheMac: String?, onLinux: String?) {
        #expect(lines(evaluate(text)) == (onTheMac.map { ["open-url file:///Users/ana/\($0)/"] } ?? []), "\(text)")
        #expect(lines(evaluate(text, system: .linux)) == (onLinux.map { ["open \"\($0)\""] } ?? []), "\(text)")
    }

    @Test("The folders with a key keep it", arguments: ["abre a pasta Downloads", "open the Documents folder", "abre a pasta Mesa"])
    func foldersWithAKey(text: String) {
        #expect(lines(evaluate(text)).first == "open \"com.apple.finder\"", "\(text)")
    }

    @Test("A page of the System Settings opens by its address", arguments: [
        ("abre as configurações de som", "com.apple.Sound-Settings.extension"), ("open Sound settings", "com.apple.Sound-Settings.extension"),
        ("abre as configurações de som e áudio", "com.apple.Sound-Settings.extension"),
        ("open Sound and audio settings", "com.apple.Sound-Settings.extension"),
        ("abre as configurações do Wi-Fi", "com.apple.wifi-settings-extension"), ("open the Wi-Fi settings", "com.apple.wifi-settings-extension"),
        ("abre os ajustes de tela", "com.apple.Displays-Settings.extension"), ("open Display settings", "com.apple.Displays-Settings.extension"),
        ("abre as configurações de rede", "com.apple.Network-Settings.extension"), ("open Network settings", "com.apple.Network-Settings.extension"),
        ("abre as configurações de privacidade", "com.apple.settings.PrivacySecurity.extension"),
        ("open Privacy settings", "com.apple.settings.PrivacySecurity.extension"),
        ("abre as configurações de data e hora", "com.apple.Date-Time-Settings.extension"),
        ("abre as preferências do teclado", "com.apple.Keyboard-Settings.extension"), ("open keyboard preferences", "com.apple.Keyboard-Settings.extension"),
        ("abre as configurações da bateria, por favor", "com.apple.Battery-Settings.extension"),
        ("você consegue abrir as configurações de som?", "com.apple.Sound-Settings.extension"),
        ("can you open Sound settings?", "com.apple.Sound-Settings.extension"),
    ])
    func pages(text: String, page: String) {
        #expect(lines(evaluate(text)) == ["open-url x-apple.systempreferences:\(page)"], "\(text)")
    }

    @Test("The settings of an application open with the key they have in all of them", arguments: [
        ("abre as configurações do Safari", "Safari"), ("open Safari settings", "Safari"), ("open the settings of Safari", "Safari"),
        ("abre as preferências do Spotify", "Spotify"), ("open the Spotify preferences", "Spotify"),
        ("abre os ajustes do Visual Studio Code", "Visual Studio Code"),
    ])
    func settingsOfAnApplication(text: String, application: String) {
        #expect(lines(evaluate(text)) == ["open \"\(application)\"", "press cmd+comma"], "\(text): \(evaluate(text).actions)")
        #expect(evaluate(text, system: .windows).actions.isEmpty, "no such key on Windows: \(text)")
    }

    @Test("A thing of the same name in the window in front is not decided here", arguments: [
        ("open Privacy settings", "Privacy settings"), ("abre as configurações de privacidade", "Configurações de privacidade"),
        ("open Safari settings", "Settings for Safari"),
    ])
    func sameNameInFront(text: String, label: String) {
        #expect(evaluate(text, on: window(["Início", label])).route == .decision, "\(text)")
        #expect(evaluate(text, on: window(["Início", "Privacidade", "Settings"])).route == .local, "\(text)")
    }

    private func window(_ labels: [String]) -> AccessibilitySnapshot {
        let app = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 7)
        let elements = labels.enumerated().map { index, label in
            ScreenElement(id: ElementID(rawValue: "e\(index)"), role: .link, rawRole: "AXLink", title: label,
                          frame: Rect(x: 10, y: Double(20 * index), width: 80, height: 16), isEnabled: true)
        }
        return AccessibilitySnapshot(app: app, elements: elements, capturedAt: Date(timeIntervalSinceReferenceDate: 0))
    }

    @Test("In a room they open as any folder does: by the name, or in a talk with the assistant", arguments: [false, true])
    func inARoom(isJudged: Bool) {
        func heard(_ text: String, sessionOpen: Bool) -> FastPathDecision {
            var config = FastPathConfig.default
            config.systemFolders = FastPathConfig.macSystemFolders(home: Self.home)
            let now = Date(timeIntervalSince1970: 1_700_000_000)
            return FastPathEngine(config: config, appResolver: Apps(), system: .mac).evaluate(
                transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test", origin: .openMicrophone,
                                       conversation: isJudged ? .silence : nil, soundWhileSaid: false, isJudgedRequest: isJudged),
                sessionOpen: sessionOpen, snapshot: nil, lastActionLine: nil)
        }
        for sessionOpen in [false, true] {
            for text in ["abre a pasta Imagens", "abre as configurações de som", "abre as configurações do Safari"] {
                let known = heard("abre a pasta Downloads", sessionOpen: sessionOpen), new = heard(text, sessionOpen: sessionOpen)
                #expect(new.route == known.route && new.addressed == known.addressed && new.actions.isEmpty == known.actions.isEmpty, "\(text) \(sessionOpen)")
            }
        }
        #expect(!heard("Versailles, abre as configurações de som", sessionOpen: false).actions.isEmpty)
    }

    /// Questions, denials, quotes, other verbs, other things: nothing of the settings nor of these folders opens.
    static let lookAlikes: [String] = [
        "como eu abro as configurações de som?", "como abro a pasta Imagens?", "onde ficam as configurações de som?",
        "onde fica a pasta Imagens?", "o que tem na pasta Imagens?", "o que são as configurações de privacidade?",
        "quais são as configurações do Safari?", "por que as configurações de som abriram?",
        "dá para abrir a pasta Imagens?", "não abre as configurações de som", "não abre a pasta Imagens", "não abra os ajustes do Safari",
        "nunca abre as configurações do Wi-Fi", "fecha as configurações de som", "fecha a pasta Imagens", "apaga a pasta Imagens",
        "apaga as imagens", "move a pasta Imagens", "renomeia a pasta Imagens", "copia a pasta Imagens", "compartilha a pasta Imagens",
        "envia a pasta Imagens para a Ana", "esvazia a pasta Imagens", "cria uma pasta Imagens", "cria a pasta Músicas",
        "muda as configurações de som", "altera as configurações de tela", "redefine as configurações de rede",
        "apaga as configurações do Safari", "desliga o Wi-Fi", "liga o bluetooth", "aumenta o som", "abre o som", "abre a tela",
        "abre a bateria", "abre a rede", "abre o teclado", "abre o mouse", "abre a privacidade", "abre a impressora",
        "abre a pasta Imagens do projeto", "abre a pasta de imagens da Ana", "abre a pasta Imagens antigas", "abre a pasta Imagens 2025",
        "abre a pasta Músicas novas", "abre a pasta Vídeos da viagem", "abre a pasta de fotos da viagem", "abre a pasta Fotos",
        "abre a pasta do projeto", "abre a pasta Contratos", "abre uma pasta", "abre outra pasta", "abre essa pasta", "abre a primeira pasta",
        "abre as configurações de som?", "abre a pasta Imagens?", "abre as configurações do Safari?", "“abre as configurações de som”",
        "abre a pasta “Imagens”", "open Sound settings?", "open the Pictures folder?", "\"open Safari settings\"",
        "abre as imagens da pasta", "abre as imagens", "abre os vídeos", "abre as músicas", "abre uma imagem", "abre o vídeo da Ana",
        "abre a imagem da pasta Imagens", "abre a última foto da pasta Imagens", "abre o arquivo da pasta Imagens",
        "abre as configurações do som do Zoom", "abre as configurações do meu Wi-Fi", "abre as configurações de som do Safari",
        "abre as configurações de privacidade do Facebook", "abre as configurações de notificação do WhatsApp",
        "abre as configurações da conta", "abre as configurações da minha conta", "abre as configurações do perfil",
        "abre as configurações do grupo", "abre as configurações do roteador", "abre as configurações da câmera do Zoom",
        "abre as configurações do documento", "abre as configurações da página", "abre as configurações do site",
        "abre as configurações de compartilhamento do documento", "abre as configurações de ontem", "abre as configurações avançadas",
        "abre as configurações de som na TV", "abre as configurações do Safari do iPhone", "abre as configurações que eu mudei",
        "escreve abre as configurações de som", "digita abre a pasta Imagens", "escreve configurações de som",
        "procura configurações de som", "pesquisa por pasta Imagens", "ele disse abre as configurações de som",
        "a Ana pediu abre a pasta Imagens", "o vídeo diz abre as configurações de som", "o manual manda abrir as configurações de rede",
        "me explica as configurações de som", "resume as configurações do Safari", "traduz abre a pasta Imagens",
        "quero mudar as configurações de som para o alto-falante", "abre as configurações de som e escolhe o fone",
        "abre a pasta Imagens e apaga tudo", "lembra de abrir a pasta Imagens amanhã", "me lembra das configurações de som",
        "abre a página de configurações de som", "abre o site de configurações do Safari", "abre o artigo sobre configurações de som",
        "how do I open Sound settings?", "how do I open the Pictures folder?", "where are the Sound settings?",
        "where is the Pictures folder?", "what is in the Pictures folder?", "what are Privacy settings?", "which are the Safari settings?",
        "why did Sound settings open?", "could it open the Pictures folder?", "don't open Sound settings",
        "do not open the Pictures folder", "never open Safari settings", "close Sound settings", "close the Pictures folder",
        "delete the Pictures folder", "delete my pictures", "move the Pictures folder", "rename the Pictures folder",
        "copy the Pictures folder", "share the Pictures folder", "send the Pictures folder to Ana", "empty the Pictures folder",
        "create a Pictures folder", "make a Music folder", "change the Sound settings", "reset Network settings", "erase Safari settings",
        "turn off Wi-Fi", "turn on bluetooth", "turn up the sound", "open the sound", "open the display", "open the battery",
        "open the network", "open the keyboard", "open the mouse", "open the printer", "open the project Pictures folder",
        "open Ana's Pictures folder", "open the old Pictures folder", "open the Pictures 2025 folder", "open the Movies backup folder",
        "open the Photos folder", "open the project folder", "open the Contracts folder", "open a folder", "open another folder",
        "open this folder", "open the first folder", "open the pictures in the folder", "open the pictures", "open the movies",
        "open a picture", "open Ana's movie", "open the last photo in the Pictures folder", "open the file in the Music folder",
        "open Zoom's sound settings", "open the Zoom sound settings", "open the Facebook privacy settings", "open my account settings",
        "open the group settings", "open the router settings", "open the page settings", "open the document settings",
        "open the advanced settings", "open yesterday's settings", "open the Sound settings on the TV", "open the settings I changed",
        "type open Sound settings", "write open the Pictures folder", "search for Sound settings", "he said open Sound settings",
        "the video says open Sound settings", "Ana asked open the Pictures folder", "the manual tells you to open Network settings",
        "explain the Sound settings", "summarize the Safari settings", "translate open the Pictures folder",
        "open Sound settings and pick the headphones", "open the Pictures folder and delete everything",
        "remind me to open the Pictures folder", "open the page about Sound settings", "open the article on Safari settings",
    ]

    @Test("What only looks like one of these opens nothing by itself", arguments: lookAlikes)
    func anythingElse(text: String) {
        #expect(Self.lookAlikes.count >= 150)
        let decision = evaluate(text)
        guard decision.route == .local else { return }
        for case let .openURL(address) in decision.actions {
            #expect(address.scheme != "file" && address.scheme != "x-apple.systempreferences", "\(text): \(address)")
        }
        #expect(!lines(decision).contains("press cmd+comma"), "\(text): \(decision.actions)")
    }

    #if os(macOS)
    /// The address of a page is the identifier of the extension that draws it, and a wrong one opens the Settings anywhere.
    @Test("Every page is one this Mac has")
    func everyPageExists() throws {
        let folder = URL(fileURLWithPath: "/System/Library/ExtensionKit/Extensions", isDirectory: true)
        let found = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .compactMap { Bundle(url: $0)?.bundleIdentifier }
        #expect(Set(FastPathConfig.macSettingsPages.values).subtracting(found) == [])
    }
    #endif
}
