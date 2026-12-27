import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport
#if canImport(VersaillesLinux)
@testable import VersaillesLinux
#else
@testable import VersaillesWindows
#endif

private let service = "https://app.quebragalho.dev"
private let page = service + "/confirm?user_code=TEST-ABCD"
private let issued = "qg-sk-fake_for_testing"
private let device = Here.says("PC com Windows")
private let keyName = "provider.quebragalho.apiKey"
private let both = #"{"id":"writer","type":"text"},{"id":"decider","type":"decision"}"#

private extension [SettingsLine] {
    func button(_ id: String) -> (title: String, look: SettingsLine.Look, enabled: Bool)? {
        for case let .button(found, title, look, enabled) in self where found == id { return (title, look, enabled) }
        return nil
    }

    func list(_ id: String) -> (value: String, choices: [String])? {
        for case let .list(found, value, _, choices) in self where found == id { return (value, choices.map(\.value)) }
        return nil
    }

    var failures: [String] { compactMap { if case let .status(.bad, words) = $0 { words } else { nil } } }
}

/// A vault that never writes.
private struct ClosedVault: SecretStore {
    func secret(for ref: SecretRef) async throws -> Secret? { nil }
    func setSecret(_ secret: Secret, for ref: SecretRef) async throws { throw VersaillesError.system(operation: "credential.write", code: 5) }
    func removeSecret(for ref: SecretRef) async throws {}
}

private extension Bench {
    /// The service as far as the login goes.
    func serve(token: (Int, String)? = nil, revoke: Int = 204, models: (Int, String) = (200, both)) throws {
        let approved = #"{"access_token":"\#(issued)","api_key":{"name":"Versailles · \#(device)"}}"#
        for (address, status, body) in [
            (service + "/api/cli/v1/capabilities", 200, """
            {"data":{"device_flow":{"code_url":"\(service)/start","token_url":"\(service)/poll","verification_uri":"\(service)/confirm"},
            "revoke_url":"\(service)/revoke"}}
            """),
            (service + "/start", 200, """
            {"device_code":"private-fixture","user_code":"TEST-ABCD","verification_uri":"\(service)/confirm",
            "verification_uri_complete":"\(page)","interval":5,"expires_in":600}
            """),
            (service + "/poll", token?.0 ?? 200, token?.1 ?? approved),
            (service + "/revoke", revoke, ""),
            ("https://api.quebragalho.dev/v1/models", models.0, #"{"data":[\#(models.1)]}"#),
        ] {
            transport.addResponse(HTTPResponse(statusCode: status, body: Data(body.utf8)), for: try #require(URL(string: address)))
        }
    }

    /// The page has heard of everything that the account did until now.
    func settled() async {
        await settings.quebraGalhoModel?.settle()
        await heard()
    }

    /// The same, with the account still waiting for the approval.
    func heard() async {
        let turns = await settings.turns
        await withCheckedContinuation { done in _ = turns.yield { _ in done.resume() } }
    }

    /// Goes to the code on the page, which waits for the approval.
    func waitForTheCode() async {
        await take("provider.quebragalho.signIn\t")
        await pollWhile { if case .waiting = await settings.quebraGalho.phase { false } else { true } }
    }

    func signIn() async {
        await take("provider.quebragalho.signIn\t")
        await settled()
    }

    func paths() -> [String] { transport.recordedRequests().map(\.url.path) }
    func saved(_ id: String) throws -> ConfiguredProvider? { try store.load().providers.first { $0.id.rawValue == id } }
}

/// `waits`: nobody approves the login. Otherwise the wait takes no time.
private func opened(_ language: String = "pt-BR", saved: [ConfiguredProvider] = [.jev()], secrets: any SecretStore = InMemorySecretStore(), waits: Bool = false,
                    browser: Bool = true, _ change: @Sendable (inout WindowsSettings.Outside) -> Void = { _ in }) async throws -> Bench {
    let visited = Asked()
    let bench = try Bench(languages: [language], saved: saved, secrets: secrets) {
        if !waits { $0.signInClock = RecordingClock() }
        $0.version = "9.8.7"
        $0.device = Here.says($0.device)
        $0.openSignIn = { visited.note($0.absoluteString); return browser }
        change(&$0)
    }
    try bench.serve()
    await bench.settings.show(welcome: false)
    return bench
}

@MainActor
@Suite("Settings: the QuebraGalho login", .timeLimit(.minutes(5)))
struct WindowsQuebraGalhoSettingsTests {
    @Test(arguments: ["pt-BR", "en-US"]) func oneLoginServesDecidingAndWriting(_ language: String) async throws {
        func say(_ pt: String, _ en: String) -> String { language == "pt-BR" ? pt : en }
        let bench = try await opened(language)
        defer { bench.end() }
        await bench.take("provider.add\t", "provider.addKind:quebraGalho\t")
        var lines = await bench.settings.providersPage
        #expect(lines.button("provider.quebragalho.signIn")?.title == say("Entrar com o QuebraGalho", "Sign In with QuebraGalho"))
        #expect(lines.button("provider.quebragalho.signIn")?.look == .main)
        #expect(lines.button("provider.quebragalho.useKey")?.title == say("Usar uma chave", "Use a Key"))
        #expect(!lines.contains { ["provider.new.key", "provider.new.save", "provider.new.use:text"].contains($0.id) }, "nothing to fill in before there is a key")

        await bench.signIn()
        lines = await bench.settings.providersPage
        #expect(lines.contains(.row(say("Conectado", "Connected"), "Versailles · \(device)", mark: .check, on: .joined)))
        #expect(lines.button("provider.quebragalho.signOut")?.title == say("Sair", "Sign Out"))
        #expect(!lines.contains { $0.id == "provider.new.key" || $0.id == "provider.new.models:text" })
        #expect(lines.list("provider.new.model:text")?.choices == ["writer"] && lines.list("provider.new.model:text")?.value == "writer")
        #expect(lines.list("provider.new.model:decision")?.choices == ["decider"] && lines.list("provider.new.model:decision")?.value == "decider")
        #expect(lines.filter { $0 == .row(say("Modelo", "Model"), on: .inline) }.count == 2, "both say what the Mac says")
        #expect(lines.button("provider.new.save")?.enabled == true && lines.button("provider.new.save")?.look == .main)
        #expect(bench.asked.take().contains("session"), "the session is built again with the key")
        #expect(Here.foreignWords(in: SettingsLine.encode(lines)) == [])

        await bench.take("provider.new.save\t")
        for (id, model) in [("quebragalho", "writer"), ("quebragalho-decision", "decider")] {
            let entry = try #require(try bench.saved(id))
            #expect(entry.model == model && entry.secretRef == SharedKeyService.quebraGalho.secretRef && entry.enabled)
        }
        #expect(try bench.saved("jev") == .jev())
        #expect(try await bench.key(keyName) == issued)

        // What the service is told of this computer.
        let start = try #require(bench.transport.recordedRequests().first { $0.url.path == "/start" })
        #expect(start.headers["User-Agent"] == "versailles/9.8.7")
        #expect(try JSONDecoder().decode([String: String].self, from: #require(start.body))["device_label"] == device)
    }

    @Test(arguments: ["pt-BR", "en-US"]) func theCodeIsOnThePageUntilItIsApprovedOrGivenUp(_ language: String) async throws {
        func say(_ pt: String, _ en: String) -> String { language == "pt-BR" ? pt : en }
        let visited = Asked(), copied = Asked()
        let bench = try await opened(language, waits: true) {
            $0.openSignIn = { visited.note($0.absoluteString); return true }
            $0.copyToClipboard = { copied.note($0); return true }
        }
        defer { bench.end() }
        await bench.take("provider.add\t", "provider.addKind:quebraGalho\t")
        await bench.waitForTheCode()
        let lines = await bench.settings.providersPage
        let caption = say("Confira este código na página que abriu", "Check this code on the page that opened")
        #expect(lines.contains(.code("TEST-ABCD", spoken: caption + ": T E S T - A B C D")))
        #expect(SettingsLine.encode([.code("TEST-ABCD", spoken: "T E S T")]) == "status\tcode\tTEST-ABCD\tT E S T")
        #expect(lines.contains(.row("", caption, on: .joined)))
        #expect(lines.button("provider.quebragalho.reopen")?.title == say("Abrir de novo", "Open Again"))
        #expect(lines.button("provider.quebragalho.copy")?.title == say("Copiar link", "Copy Link"))
        #expect(lines.button("provider.quebragalho.cancel")?.title == say("Cancelar", "Cancel"))
        #expect(lines.button("provider.quebragalho.signIn") == nil && lines.button("provider.new.save") == nil)
        #expect(!SettingsLine.encode(await bench.settings.lines).contains("private-fixture"))
        #expect(visited.take() == [page])
        await bench.take("provider.quebragalho.reopen\t", "provider.quebragalho.copy\t")
        #expect(visited.take() == [page] && copied.take() == [page])

        await bench.take("provider.quebragalho.cancel\t")
        await bench.settled()
        #expect(await bench.settings.providersPage.button("provider.quebragalho.signIn")?.title == say("Entrar com o QuebraGalho", "Sign In with QuebraGalho"))
        #expect(await bench.settings.providersPage.failures == [], "giving up is no failure")
        #expect(!bench.paths().contains("/poll"))
        #expect(try await bench.key(keyName) == nil)
    }

    @Test(arguments: ["provider.back\t", "provider.tab\ttext", "window.closed\t"]) func leavingThePageEndsTheWait(_ way: String) async throws {
        let bench = try await opened(waits: true)
        defer { bench.end() }
        await bench.take("provider.add\t", "provider.addKind:quebraGalho\t")
        await bench.waitForTheCode()
        await bench.take(way)
        #expect(await bench.settings.quebraGalho.phase == .signedOut)
        await bench.settled()
        #expect(!bench.paths().contains("/poll"))
    }

    @Test(arguments: ["pt-BR", "en-US"]) func whatWentWrongIsSaidWithAWayToTryAgain(_ language: String) async throws {
        func say(_ pt: String, _ en: String) -> String { language == "pt-BR" ? pt : en }
        for (token, vault, words) in [
            ((400, #"{"error":"access_denied"}"#), false, say("O QuebraGalho não autorizou o acesso.", "QuebraGalho denied access.")),
            ((400, #"{"error":"expired_token"}"#), false, say("O código venceu.", "The code expired.")),
            ((400, #"{"error":"unexpected"}"#), false, say("Não foi possível entrar no QuebraGalho.", "Couldn’t sign in to QuebraGalho.")),
            (nil, true, say("Não foi possível salvar a chave. Ela foi revogada.", "Couldn’t save the key. It was revoked.")),
        ] as [((Int, String)?, Bool, String)] {
            let bench = try await opened(language, secrets: vault ? ClosedVault() : InMemorySecretStore())
            defer { bench.end() }
            try bench.serve(token: token)
            await bench.take("provider.add\t", "provider.addKind:quebraGalho\t")
            await bench.signIn()
            let lines = await bench.settings.providersPage
            #expect(lines.failures == [words])
            #expect(lines.button("provider.quebragalho.signIn")?.title == say("Tentar de novo", "Try Again"))
            #expect(lines.button("provider.quebragalho.useKey") != nil)
            #expect(Here.foreignWords(in: SettingsLine.encode(lines)) == [])
        }
    }

    @Test(arguments: ["pt-BR", "en-US"]) func aBrowserThatDoesNotOpenLeavesTheLinkToCopy(_ language: String) async throws {
        let bench = try await opened(language, waits: true, browser: false)
        defer { bench.end() }
        await bench.take("provider.add\t", "provider.addKind:quebraGalho\t")
        await bench.waitForTheCode()
        await bench.take("provider.quebragalho.reopen\t")
        let lines = await bench.settings.providersPage
        #expect(lines.failures == [language == "pt-BR" ? "O navegador não abriu. Copie o link e abra-o no navegador."
                                       : "The browser didn’t open. Copy the link and open it in your browser."])
        #expect(lines.button("provider.quebragalho.copy") != nil)
    }

    /// Both uses share the key: a new account changes the models of both, with the form of only one open.
    @Test(arguments: ["pt-BR", "en-US"]) func anotherAccountUpdatesBothUsesAndSaysSo(_ language: String) async throws {
        func say(_ pt: String, _ en: String) -> String { language == "pt-BR" ? pt : en }
        let bench = try await opened(language, saved: [.jev(), .quebraGalho(), .quebraGalhoDecision()])
        defer { bench.end() }
        // A key of its own: signing out ends it for the other tests too.
        try bench.serve(token: (200, #"{"access_token":"qg-sk-fake_to_sign_out_\#(language)"}"#))
        await bench.take("provider.edit:quebragalho\t")
        #expect(await bench.settings.providersPage.button("provider.quebragalho.signIn")?.look == .plain, "Enter in the model field saves, as before")
        await bench.signIn()
        #expect(try bench.saved("quebragalho")?.model == "writer" && bench.saved("quebragalho-decision")?.model == "decider")
        #expect(try bench.saved("jev") == .jev())
        var lines = await bench.settings.providersPage
        #expect(lines.list("provider.edit.model")?.value == "writer")
        // One sentence, with the names of the models now in use: not the generic caption in the picker, and not none.
        let named = say("O QuebraGalho não libera o modelo que estava escolhido. Agora em uso: writer, decider.",
                        "QuebraGalho doesn't allow the model that was chosen. Now in use: writer, decider.")
        let generic = say("O modelo anterior não está disponível.", "The previous model is unavailable.")
        let said = SettingsLine.encode(lines)
        #expect(said.components(separatedBy: named).count - 1 == 1, "the named sentence is said exactly once")
        #expect(!said.contains(generic), "the generic caption is gone")
        #expect(!lines.contains { $0.id == "provider.edit.models" || $0.id == "provider.edit.key" })
        #expect(lines.button("provider.edit.save")?.enabled == true && lines.button("provider.edit.test")?.enabled == true)

        await bench.take("provider.quebragalho.signOut\t")
        await bench.settled()
        #expect(try await bench.key(keyName) == nil)
        #expect(bench.paths().contains("/revoke"))
        lines = await bench.settings.providersPage
        #expect(lines.button("provider.quebragalho.signIn")?.title == say("Entrar com o QuebraGalho", "Sign In with QuebraGalho"))
        #expect(try bench.saved("quebragalho")?.model == "writer", "leaving takes away only the key")
    }

    @Test func aKeyWithNoModelForThisUseSavesNothing() async throws {
        let bench = try await opened(saved: [.jev(), .quebraGalho()])
        defer { bench.end() }
        try bench.serve(models: (200, #"{"id":"decider","type":"decision"}"#))
        await bench.take("provider.edit:quebragalho\t")
        await bench.signIn()
        let lines = await bench.settings.providersPage
        #expect(lines.failures.contains("Esta chave não libera modelos para este uso."))
        #expect(lines.button("provider.edit.save")?.enabled == false && lines.button("provider.edit.test")?.enabled == false)
        let before = try bench.store.load()
        await bench.take("provider.edit.enabled\t0", "provider.edit.save\t")
        #expect(try bench.store.load() == before)
    }

    @Test func aListThatDoesNotComeCanBeAskedForAgain() async throws {
        let bench = try await opened(saved: [.jev(), .quebraGalho()])
        defer { bench.end() }
        try bench.serve(models: (500, ""))
        await bench.take("provider.edit:quebragalho\t")
        await bench.signIn()
        #expect(await bench.settings.providersPage.failures.contains("Não foi possível listar os modelos."))
        #expect(await bench.settings.providersPage.button("provider.quebragalho.models")?.title == "Tentar de novo")
        try bench.serve()
        await bench.take("provider.quebragalho.models\t")
        await pollWhile { await bench.settings.quebraGalho.catalog == nil }
        await bench.settled()
        #expect(await bench.settings.providersPage.list("provider.edit.model")?.value == "writer")
    }

    /// The person opens the page another day: the login is there, with nothing to do.
    @Test func theLoginIsThereTheNextTimeTheAppOpens() async throws {
        let bench = try await opened(saved: [.jev(), .quebraGalho().withModel("writer")])
        defer { bench.end() }
        bench.defaults.set("Versailles · \(device)", forKey: "quebraGalho.signIn.name")
        // Not the key of the other tests: one of them signs out of it.
        let key = Secret("qg-sk-fake_of_another_day")
        bench.defaults.set(QuebraGalhoAccount.mark(of: key), forKey: "quebraGalho.signIn.mark")
        try await bench.secrets.setSecret(key, for: SharedKeyService.quebraGalho.secretRef)
        await bench.take("provider.edit:quebragalho\t")
        await pollWhile { await bench.settings.quebraGalho.catalog == nil }
        let lines = await bench.settings.providersPage
        #expect(lines.contains { if case .row("Conectado", _, .check, .joined) = $0 { true } else { false } } && lines.list("provider.edit.model")?.value == "writer")
        #expect(!SettingsLine.encode(lines).contains("Selecionamos"))
        #expect(!bench.paths().contains("/start"))
    }

    @Test(arguments: ["pt-BR", "en-US"]) func aKeyThatTheServiceRefusesAsksForTheLoginAgain(_ language: String) async throws {
        let bench = try await opened(language, saved: [.jev(), .quebraGalho()]) {
            $0.test = { ProviderConnectionReport(providerID: $0.id, isSuccess: false, failure: .rejectedKey, httpStatus: 401, messagePtBR: "Recusada") }
        }
        defer { bench.end() }
        await bench.take("provider.edit:quebragalho\t")
        await bench.signIn()
        await bench.take("provider.edit.test\t")
        await bench.settings.provider.activeTask?.value
        await pollWhile { await bench.settings.quebraGalho.phase != .reconnect }
        let lines = await bench.settings.providersPage
        #expect(lines.contains(.status(.bad, language == "pt-BR" ? "O acesso ao QuebraGalho terminou." : "QuebraGalho access ended.")))
        #expect(lines.button("provider.quebragalho.signIn")?.title == (language == "pt-BR" ? "Conectar novamente" : "Reconnect"))
        #expect(lines.button("provider.quebragalho.signIn")?.look == .main && lines.button("provider.edit.save")?.enabled == false)
    }

    /// Who pasted a key before goes on with it, and does not see the field unless it is asked for.
    @Test func aPastedKeyWorksAsItAlwaysDid() async throws {
        let bench = try await opened(saved: [.jev(), .quebraGalho()])
        defer { bench.end() }
        try await bench.secrets.setSecret(Secret("chave-colada-antes"), for: SharedKeyService.quebraGalho.secretRef)
        await bench.take("provider.edit:quebragalho\t")
        var lines = await bench.settings.providersPage
        #expect(!lines.contains { $0.id == "provider.edit.key" })
        #expect(lines.contains { $0.id == "provider.edit.model" } && lines.button("provider.edit.models")?.enabled == true)
        #expect(lines.button("provider.edit.save")?.enabled == true)
        await bench.take("provider.edit.model\toutro", "provider.edit.save\t")
        #expect(try bench.saved("quebragalho")?.model == "outro")
        #expect(try await bench.key(keyName) == "chave-colada-antes")

        await bench.take("provider.edit:quebragalho\t", "provider.quebragalho.useKey\t")
        lines = await bench.settings.providersPage
        #expect(lines.contains { $0.id == "provider.edit.key" } && lines.button("provider.quebragalho.useKey") == nil)
        #expect(lines.button("provider.quebragalho.signIn") != nil)
    }

    @Test func aPastedKeyTakesThePlaceOfTheLogin() async throws {
        let bench = try await opened(saved: [.jev(), .quebraGalho()])
        defer { bench.end() }
        await bench.take("provider.edit:quebragalho\t")
        await bench.signIn()
        #expect(bench.defaults.string(forKey: "quebraGalho.signIn.name") != nil)
        // The service refused it, and the person pastes another.
        await bench.settings.quebraGalhoRefused(.quebraGalho())
        await bench.take("provider.quebragalho.useKey\t", "provider.edit.key\tchave-colada-depois", "provider.edit.save\t")
        #expect(try await bench.key(keyName) == "chave-colada-depois")
        #expect(await bench.settings.quebraGalho.phase == .signedOut)
        #expect(bench.defaults.string(forKey: "quebraGalho.signIn.name") == nil)
    }

    @Test func aKeyBeingTypedGivesWayToTheLogin() async throws {
        let bench = try await opened(waits: true)
        defer { bench.end() }
        await bench.take("provider.add\t", "provider.addKind:quebraGalho\t", "provider.quebragalho.useKey\t", "provider.new.key\tchave-pela-metade")
        #expect(await bench.settings.providersPage.contains { if case .secret("provider.new.key", true, _) = $0 { true } else { false } })
        await bench.waitForTheCode()
        await bench.take("provider.quebragalho.cancel\t", "provider.quebragalho.useKey\t")
        #expect(await bench.settings.providersPage.contains { if case .secret("provider.new.key", false, _) = $0 { true } else { false } })
    }

    /// The saved key of the other use, after the person tried the login and gave up.
    @Test func givingUpKeepsThePastedKey() async throws {
        let bench = try await opened(saved: [.jev(), .quebraGalho()], waits: true)
        defer { bench.end() }
        try await bench.secrets.setSecret(Secret("chave-colada-antes"), for: SharedKeyService.quebraGalho.secretRef)
        await bench.take("provider.add\t", "provider.addKind:quebraGalho\t")
        await bench.waitForTheCode()
        await bench.take("provider.quebragalho.cancel\t")
        await bench.settled()
        let lines = await bench.settings.providersPage
        #expect(lines.button("provider.new.ownKey")?.title == "Usar outra chave")
        #expect(lines.button("provider.new.save")?.enabled == true)
        #expect(try await bench.key(keyName) == "chave-colada-antes")
    }

    @Test func theOtherUseIsTurnedOnWithAModelOfTheAccount() async throws {
        let bench = try await opened(saved: [.jev(), .quebraGalho()])
        defer { bench.end() }
        await bench.take("provider.edit:quebragalho\t")
        await bench.signIn()
        await bench.take("provider.edit.otherUse\t")
        #expect(try bench.saved("quebragalho-decision")?.model == "decider")
        #expect(await bench.settings.providersPage.contains(.status(.ok, "Modelo disponível selecionado: decider.")))
    }

    /// The same page is a step of the setup guide.
    @Test func theGuideHasTheSameLoginAndLeavingTheStepEndsTheWait() async throws {
        let bench = try await opened(saved: [], waits: true)
        defer { bench.end() }
        await bench.settings.show(welcome: true)
        await bench.take("welcome.next\t", "welcome.next\t", "welcome.skip\t", "provider.add\t", "provider.addKind:quebraGalho\t")
        #expect(await bench.settings.welcomeState.state.currentStep == .providers)
        #expect(await bench.settings.lines.button("provider.quebragalho.signIn")?.look == .main)
        await bench.waitForTheCode()
        #expect(await bench.settings.lines.contains { if case .code("TEST-ABCD", _) = $0 { true } else { false } })
        await bench.take("welcome.back\t")
        #expect(await bench.settings.quebraGalho.phase == .signedOut)
        await bench.settled()
        #expect(!bench.paths().contains("/poll"))
    }
}

/// The moments of the login, for the eye and for the smallest window.
@MainActor
private func moments(_ language: String) async throws -> [(name: String, lines: [SettingsLine])] {
    var all: [(String, [SettingsLine])] = []
    let add = "provider.addKind:quebraGalho\t"
    for (name, browser) in [("code", true), ("code-without-browser", false)] {
        let waiting = try await opened(language, waits: true, browser: browser)
        defer { waiting.end() }
        await waiting.take("provider.add\t", add)
        if browser {
            all.append(("signed-out", await waiting.settings.lines))
            await waiting.take("provider.quebragalho.useKey\t")
            all.append(("key", await waiting.settings.lines))
        }
        await waiting.waitForTheCode()
        await waiting.heard()
        all.append((name, await waiting.settings.lines))
    }
    for (name, error) in [("denied", "access_denied"), ("expired", "expired_token")] {
        let bench = try await opened(language)
        defer { bench.end() }
        try bench.serve(token: (400, #"{"error":"\#(error)"}"#))
        await bench.take("provider.add\t", add)
        await bench.signIn()
        all.append((name, await bench.settings.lines))
    }
    let bench = try await opened(language, saved: [.jev(), .quebraGalho()])
    defer { bench.end() }
    await bench.take("provider.edit:quebragalho\t")
    all.append(("editor", await bench.settings.lines))
    await bench.signIn()
    all.append(("editor-connected", await bench.settings.lines))
    await bench.settings.quebraGalhoRefused(.quebraGalho())
    all.append(("editor-reconnect", await bench.settings.lines))
    let new = try await opened(language)
    defer { new.end() }
    await new.take("provider.add\t", add)
    await new.signIn()
    all.append(("connected", await new.settings.lines))
    return all
}

#if os(Windows)
extension WindowsPillTests {
    @MainActor @Test(arguments: ["pt-BR", "en-US"]) func theQuebraGalhoLoginFitsTheSmallestWindow(_ language: String) async throws {
        let all = try await moments(language)
        let settings = HiddenSettings(all[0].lines, .providers)
        defer { settings.host.stop() }
        for (name, lines) in all {
            settings.open(lines, .providers)
            for scale in [96, 120, 144, 192] {
                settings.size(760, 520, scale: scale)
                #expect(settings.misplaced(scale: scale) == [], "\(name) at \(scale)")
            }
        }
    }

    /// Read as a word, a code tells nothing.
    @Test func theCodeIsSaidLetterByLetter() throws {
        func page(_ code: String, _ spoken: String) -> [SettingsLine] {
            [.page(.providers, title: "Provedores"), .row("", on: .bare), .code(code, spoken: spoken), .button("cancel", "Cancelar")]
        }
        let settings = HiddenSettings(page("AB-12", "Confira: A B - 1 2"), .providers)
        defer { settings.host.stop() }
        #expect(try settings.read().contains { $0.contains("Confira: A B - 1 2") })
        #expect(settings.controls("STATIC").map(settings.text).contains("AB-12"), "and seen as it is")
        settings.update(page("CD-34", "Confira: C D - 3 4"))
        #expect(try settings.read().contains { $0.contains("Confira: C D - 3 4") })
    }

    /// For the eye, as in `pictures`.
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_PICTURES"] != nil), arguments: ["pt-BR", "en-US"])
    func picturesOfTheQuebraGalhoLogin(_ language: String) async throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_PICTURES"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let all = try await moments(language)
        for light in [true, false] {
            try withWindows(light: light) {
                let settings = HiddenSettings(all[0].lines, .providers)
                defer { settings.host.stop() }
                settings.size(860, 680, scale: 96)
                for (name, lines) in all {
                    settings.open(lines, .providers)
                    let file = "quebragalho-\(language)-\(light ? "light" : "dark")-\(name).png"
                    try picture(of: #require(settings.window)).write(to: folder.appendingPathComponent(file))
                }
            }
        }
    }
}
#endif

// ---- Só da sessão de tela (não vai para o PR) ----

#if os(Windows)
extension WindowsPillTests {
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_PICTURES"] != nil)) func sessaoLogin() async throws {
        let folder = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["VERSAILLES_PICTURES"] ?? "") + "/")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var guide: [(name: String, lines: [SettingsLine])] = []
        for (name, waits, answer) in [("codigo", true, nil), ("conectado", false, nil), ("negado", false, (400, #"{"error":"access_denied"}"#))] as [(String, Bool, (Int, String)?)] {
            let bench = try await opened(saved: [], waits: waits)
            defer { bench.end() }
            try bench.serve(token: answer)
            await bench.settings.show(welcome: true)
            await bench.take("welcome.next\t", "welcome.next\t", "welcome.skip\t", "provider.add\t", "provider.addKind:quebraGalho\t")
            if waits {
                guide.append(("entrar", await bench.settings.lines))
                await bench.waitForTheCode()
                await bench.heard()
            } else {
                await bench.signIn()
            }
            guide.append((name, await bench.settings.lines))
        }
        let pages = try await moments("pt-BR")
        for light in [true, false] {
            try withWindows(light: light) {
                let settings = HiddenSettings(pages[0].lines, .providers)
                defer { settings.host.stop() }
                for (tall, height) in [("", 554), ("inteira-", 1100)] {
                    settings.size(864, height, scale: 192)
                    for (kind, section, all) in [("ajustes", SettingsSection.providers, pages), ("assistente", nil, guide)] as [(String, SettingsSection?, [(name: String, lines: [SettingsLine])])] {
                        for (name, lines) in all {
                            settings.open(lines, section)
                            try picture(of: #require(settings.window)).write(to: folder.appendingPathComponent("login-\(tall)\(light ? "claro" : "escuro")-\(kind)-\(name).png"))
                        }
                    }
                }
            }
        }
    }
}
#endif
