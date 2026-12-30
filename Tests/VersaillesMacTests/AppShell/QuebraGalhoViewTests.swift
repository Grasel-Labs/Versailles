import AppKit
import SwiftUI
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesMac
@testable import VersaillesRuntime

@MainActor
struct QuebraGalhoViewTests {
    @Test func onlyTheHardwareFamilyIsUsed() {
        #expect(SignInSystem.macFamily("MacBookPro18,3") == "MacBook Pro")
        #expect(SignInSystem.macFamily("Macmini9,1") == "Mac mini")
        // From the M2 on the identifier only says "Mac15,7"; the name it is sold by still says which one it is.
        #expect(SignInSystem.macFamily("MacBook Pro (16-inch, Nov 2023)") == "MacBook Pro")
        #expect(SignInSystem.macFamily("MacBook Air (13-inch, M2, 2022)") == "MacBook Air")
        #expect(SignInSystem.macFamily("Mac Studio (2023)") == "Mac Studio")
        #expect(SignInSystem.macFamily("iMac (24-inch, 2023, Two ports)") == "iMac")
        #expect(SignInSystem.macFamily("Mac15,7") == "Mac")
        #expect(SignInSystem.macFamily("someone.local") == "Mac")
    }

    private typealias Harness = SharedKeyProviderTests.Harness

    /// The service as far as the login goes. `interval`: long keeps it waiting for the approval.
    private func serve(_ harness: Harness, interval: Int = 5, token: (Int, String)? = nil,
                       models: String = #"{"id":"writer","type":"text"},{"id":"decider","type":"decision"}"#) throws {
        let host = "https://app.quebragalho.dev"
        let approved = #"{"access_token":"qg-sk-fake_for_testing","api_key":{"name":"Versailles · MacBook Pro"}}"#
        for (address, status, body) in [
            (host + "/api/cli/v1/capabilities", 200, """
            {"data":{"device_flow":{"code_url":"\(host)/start","token_url":"\(host)/poll","verification_uri":"\(host)/confirm"},
            "revoke_url":"\(host)/revoke"}}
            """),
            (host + "/start", 200, """
            {"device_code":"private-fixture","user_code":"TEST-ABCD","verification_uri":"\(host)/confirm",
            "verification_uri_complete":"\(host)/confirm?user_code=TEST-ABCD","interval":\(interval),"expires_in":600}
            """),
            (host + "/poll", token?.0 ?? 200, token?.1 ?? approved),
            (host + "/revoke", 204, ""),
            ("https://api.quebragalho.dev/v1/models", 200, #"{"data":[\#(models)]}"#),
        ] {
            harness.transport.addResponse(HTTPResponse(statusCode: status, body: Data(body.utf8)), for: try #require(URL(string: address)))
        }
    }

    private func model(_ id: String, _ harness: Harness) -> String? {
        harness.model.configuration.providers.first { $0.id.rawValue == id }?.model
    }

    /// Both uses share the key: a new account changes the models of both, and no editor has to be open for that.
    @Test func anotherAccountUpdatesBothUses() async throws {
        let harness = try Harness()
        defer { harness.clean() }
        let shell = harness.model
        try await harness.reachProviders()
        try await harness.add(.quebraGalho)
        try await harness.add(.openCode)
        let others = shell.configuration.providers.filter { $0.sharedKeyService != .quebraGalho }
        shell.openBrowser = { _ in true }
        // A key of its own: signing out ends it for the other tests too.
        let approved = (200, #"{"access_token":"qg-sk-fake_to_sign_out"}"#)
        try serve(harness, token: approved)
        shell.quebraGalho.signIn(clock: RecordingClock())
        await shell.quebraGalho.settle()
        #expect(shell.quebraGalho.connected)
        #expect(model("quebragalho", harness) == "writer")
        #expect(model("quebragalho-decision", harness) == "decider")
        #expect(shell.configuration.providers.filter { $0.sharedKeyService != .quebraGalho } == others)
        #expect(shell.notice?.contains("writer") == true && shell.notice?.contains("decider") == true)
        #expect(try await harness.secrets.secret(for: SharedKeyService.quebraGalho.secretRef)?.reveal() == "qg-sk-fake_to_sign_out")
        // It is what a next launch finds, too.
        let written = try ConfigurationStore(fileURL: harness.directory.appendingPathComponent("providers.json")).load()
        #expect(written == shell.configuration)

        shell.quebraGalho.signOut()
        await shell.quebraGalho.settle()
        #expect(shell.quebraGalho.phase == .signedOut)
        try serve(harness, token: approved, models: #"{"id":"other-writer","type":"text"},{"id":"decider","type":"decision"}"#)
        shell.quebraGalho.signIn(clock: RecordingClock())
        await shell.quebraGalho.settle()
        #expect(model("quebragalho", harness) == "other-writer")
        #expect(model("quebragalho-decision", harness) == "decider")
    }

    /// "Test" that gets a 401 offers the login again, over either use.
    @Test(arguments: ["quebragalho", "quebragalho-decision"]) func aTestWithAnEndedKeyAsksToSignInAgain(id: String) async throws {
        let harness = try Harness()
        defer { harness.clean() }
        let shell = harness.model
        try await harness.reachProviders()
        try await harness.add(.quebraGalho)
        shell.openBrowser = { _ in true }
        try serve(harness)
        shell.quebraGalho.signIn(clock: RecordingClock())
        await shell.quebraGalho.settle()
        #expect(shell.quebraGalho.connected)
        harness.transport.addResponse(HTTPResponse(statusCode: 401), for: try #require(URL(string: "https://api.quebragalho.dev/v1/models")))
        await shell.checkProvider(try harness.entry(id))
        #expect(shell.quebraGalho.phase == .reconnect)
    }

    @Test(.graphical, arguments: [true, false]) func closingTheWindowEndsTheWait(onboarding: Bool) async throws {
        let harness = try Harness()
        defer { harness.clean() }
        let shell = harness.model
        await shell.load()
        shell.openBrowser = { _ in true }
        try serve(harness, interval: 600)
        let window = ShellWindow(model: shell, onboarding: onboarding)
        shell.quebraGalho.signIn(clock: ContinuousClock())
        while shell.quebraGalho.phase == .starting { await Task.yield() }
        window.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        #expect(shell.quebraGalho.phase == .signedOut)
        await shell.quebraGalho.settle()
        #expect(!harness.transport.recordedRequests().contains { $0.url.path == "/poll" })
    }

    @Test func aPastedKeySavedAfterALoginReplacesIt() async throws {
        let harness = try Harness()
        defer { harness.clean() }
        let shell = harness.model
        try await harness.reachProviders()
        shell.openBrowser = { _ in true }
        try serve(harness)
        shell.quebraGalho.signIn(clock: RecordingClock())
        await shell.quebraGalho.settle()
        #expect(shell.quebraGalho.connected)
        try await harness.add(.quebraGalho, key: "pasted-key-for-tests")
        #expect(shell.quebraGalho.phase == .signedOut)
        await shell.quebraGalho.load()
        #expect(shell.quebraGalho.phase == .signedOut)
    }

    /// Whoever tries the login and gives up still has the key that was pasted before.
    @Test func givingUpKeepsThePastedKey() async throws {
        let harness = try Harness()
        defer { harness.clean() }
        let shell = harness.model
        try await harness.reachProviders()
        try await harness.add(.quebraGalho, [.text])
        shell.openBrowser = { _ in true }
        try serve(harness, interval: 600)
        let draft = SharedKeyDraft(model: shell, service: .quebraGalho, uses: [.decision])
        await draft.lookForSavedKey(model: shell)
        shell.quebraGalho.signIn(clock: ContinuousClock())
        while shell.quebraGalho.phase == .starting { await Task.yield() }
        shell.quebraGalho.cancel()
        await draft.lookForSavedKey(model: shell)
        #expect(!draft.needsKey && shell.quebraGalho.isIdle)
        #expect(try await harness.secrets.secret(for: SharedKeyService.quebraGalho.secretRef)?.reveal() == "fake-key-for-tests")
    }

    /// The whole page, in Settings and in the setup, to `VERSAILLES_QG_SNAPSHOTS`. Off otherwise.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_QG_SNAPSHOTS"] != nil), arguments: [true, false])
    func pages(onboarding: Bool) async throws {
        let folder = try #require(ProcessInfo.processInfo.environment["VERSAILLES_QG_SNAPSHOTS"])
        let place = onboarding ? "assistente" : "ajustes"
        for (name, state) in [("1-entrar", nil), ("2-esperando", (600, nil)), ("3-navegador-fechado", (600, nil)), ("4-conectado", (5, nil)),
                              ("5-negado", (5, (400, #"{"error":"access_denied"}"#))),
                              ("6-vencido", (5, (400, #"{"error":"expired_token"}"#)))] as [(String, (Int, (Int, String)?)?)] {
            for scheme in [ColorScheme.light, .dark] {
                let harness = try Harness()
                defer { harness.clean() }
                let shell = harness.model
                try await harness.reachProviders()
                await shell.flow.setLocale(SpokenMessages.isPortuguese() ? .ptBR : .en)
                await shell.refreshPermissions()
                shell.openBrowser = { _ in name != "3-navegador-fechado" }
                try serve(harness, interval: state?.0 ?? 5, token: state?.1, models: """
                {"id":"muse-ember-1.1","type":"text"},{"id":"claude-haiku-5.5","type":"text"},{"id":"jev-1.14","type":"decision"}
                """)
                let scene = SetupPresentation()
                scene.providers.add(.quebraGalho)
                let page = ShellView(model: shell, onboarding: onboarding, scene: scene, close: {})
                    .environment(\.colorScheme, scheme)
                    .background(scheme == .dark ? Color(dobra: 0x222328) : Color(dobra: 0xfbf9f5))
                let host = NSHostingView(rootView: page)
                host.frame = CGRect(x: 0, y: 0, width: 864, height: 680)
                let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(300))
                if let state {
                    if state.0 == 600 { shell.quebraGalho.signIn(clock: ContinuousClock()) } else { shell.quebraGalho.signIn(clock: RecordingClock()) }
                }
                try await Task.sleep(for: .milliseconds(700))
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try #require(bitmap.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: folder).appending(path: "\(place)-\(name)-\(scheme == .dark ? "escuro" : "claro").png"))
                window.contentView = nil
                shell.quebraGalho.cancel()
            }
        }
    }

    @Test(.graphical) func signInStatesFitTheEditor() throws {
        let link = try #require(URL(string: "https://app.quebragalho.dev/confirm"))
        let states: [(String, QuebraGalhoAccount.Phase)] = [
            ("entrar", .signedOut), ("abrindo", .starting),
            ("esperando", .waiting(.init(code: "TEST-ABCD", link: link))),
            ("conectado", .connected("Versailles · MacBook Pro")), ("saindo", .signingOut),
            ("negado", .failed(.denied)), ("vencido", .failed(.expired)), ("sem-rede", .failed(.offline)),
            ("indisponivel", .failed(.unavailable)), ("cofre", .failed(.storage)),
            ("revogar", .failed(.revokeManually)), ("reconectar", .reconnect),
        ]
        let folder = ProcessInfo.processInfo.environment["VERSAILLES_QG_SNAPSHOTS"]
        for scheme in [ColorScheme.light, .dark] {
            let appearance = scheme == .dark ? "escuro" : "claro"
            let panels = states.map { _, phase in
                VStack(alignment: .leading, spacing: 11) {
                    Text("QuebraGalho").font(.headline)
                    QuebraGalhoPanel(phase: phase, manual: .constant(false)) { _ in }
                }
                .frame(width: 450, alignment: .leading).padding(22)
            }
            for (index, panel) in panels.enumerated() {
                try render(panel, scheme, folder, "\(states[index].0)-\(appearance)")
            }
            if folder != nil {
                let gallery = VStack(alignment: .leading, spacing: 0) {
                    ForEach(panels.indices, id: \.self) { index in
                        if index > 0 { Divider() }
                        panels[index]
                    }
                }
                try render(gallery, scheme, folder, "estados-\(appearance)", individual: false)
            }
        }
    }

    private func render(_ view: some View, _ scheme: ColorScheme, _ folder: String?, _ name: String, individual: Bool = true) throws {
        let content = view
            .background(scheme == .dark ? Color(dobra: 0x222328) : Color(dobra: 0xfbf9f5))
            .environment(\.colorScheme, scheme)
        let host = NSHostingView(rootView: content)
        host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        if individual { #expect(host.bounds.height > 65 && host.bounds.height < 260) }
        guard let folder else { return }
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }
}
