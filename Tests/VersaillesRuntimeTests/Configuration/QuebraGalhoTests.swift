import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

struct QuebraGalhoTests {
    private let shared = SharedKeyService.quebraGalho.secretRef

    private func legacy(_ model: String = "old-model", priority: Int = 84, enabled: Bool = true) -> ConfiguredProvider {
        var entry = ConfiguredProvider.anthropic()
        entry.id = ProviderID(rawValue: "quebragalho-anthropic")
        entry.secretRef = SecretRef(name: "provider.quebragalho-anthropic.apiKey")
        entry.baseURL = URL(string: "https://api.quebragalho.dev")
        (entry.model, entry.priority, entry.enabled) = (model, priority, enabled)
        return entry
    }

    /// A file with these entries, for the length of `body`.
    private func withFile(_ entries: [ConfiguredProvider], _ body: (ConfigurationStore) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json"))
        try store.save(.init(providers: entries))
        try await body(store)
    }

    /// The option that is on stays, wherever it is in the list; alike, the one above, always in the current format.
    @Test(arguments: [
        // old: priority, on; current: priority, on; the model that stays
        (91, true, 90, true, "old-model"), (89, true, 90, true, "current"), (90, true, 90, true, "current"),
        (91, false, 90, true, "current"), (89, true, 90, false, "old-model"), (91, false, 90, false, "old-model"),
    ]) func migrationNeverErasesTheOptionThatIsOn(old: Int, oldIsOn: Bool, now: Int, nowIsOn: Bool, model: String) async throws {
        let current = ConfiguredProvider.quebraGalho(model: "current", priority: now, enabled: nowIsOn)
        let decision = ConfiguredProvider.quebraGalhoDecision()
        let kept = model == "current" ? current : .quebraGalho(model: model, priority: old, enabled: oldIsOn)
        try await withFile([current, decision, legacy(priority: old, enabled: oldIsOn)]) { store in
            let loaded = try #require(try await store.loadIfPresent(migratingKeysIn: InMemorySecretStore()))
            #expect(loaded.providers.filter { $0 != decision } == [kept])
            #expect(loaded.providers.contains(decision))
            #expect(try store.load() == loaded)
        }
    }

    @Test func migrationKeepsThePlaceOfAnOptionAlone() async throws {
        let decision = ConfiguredProvider.quebraGalhoDecision()
        try await withFile([decision, legacy(priority: 91, enabled: false)]) { store in
            let loaded = try await store.loadIfPresent(migratingKeysIn: InMemorySecretStore())
            #expect(loaded?.providers == [decision, .quebraGalho(model: "old-model", priority: 91, enabled: false)])
        }
        // Edited to another server: it is no QuebraGalho, and its key stays where it is.
        var proxy = legacy()
        proxy.baseURL = URL(string: "https://proxy.example")
        try await withFile([proxy]) { store in
            let loaded = try await store.loadIfPresent(migratingKeysIn: InMemorySecretStore())
            #expect(loaded?.providers == [proxy])
        }
    }

    /// Reading the file somewhere else and saving it again cannot lose the way to the old key.
    @Test func aPlainLoadLeavesTheMigrationForLater() async throws {
        let old = try #require(legacy().secretRef)
        let vault = InMemorySecretStore(secrets: [old: Secret("legacy")])
        try await withFile([legacy()]) { store in
            #expect(try store.load().providers == [legacy()])
            try store.save(store.load())
            #expect(try await store.loadIfPresent(migratingKeysIn: vault)?.providers.first?.secretRef == shared)
            #expect(try await vault.secret(for: shared) == Secret("legacy"))
        }
    }

    // MARK: - The shared reference at another address

    private func custom(_ address: String, key service: SharedKeyService = .quebraGalho) -> ConfiguredProvider {
        var entry = ConfiguredProvider.openAI()
        entry.id = ProviderID(rawValue: service.rawValue)
        entry.baseURL = URL(string: address)
        entry.secretRef = service.secretRef
        return entry
    }

    /// Whatever the file says, Settings open: the entry gets a reference of its own, and the key of the service never goes
    /// with it to another server.
    @Test(arguments: [
        (SharedKeyService.quebraGalho, "https://proxy.example/v1", "qg-sk-fixture", false),
        (.quebraGalho, "https://api.quebragalho.dev:8443/v1", "qg-sk-fixture", false),
        (.quebraGalho, "https://proxy.example/v1", "key-of-the-proxy", true),
        (.openCode, "https://proxy.example/v1", "fixture", false), (.openCode, "https://opencode.ai.example/v1", "fixture", false),
    ]) func anEntryAtAnotherAddressNeverStopsTheFile(service: SharedKeyService, address: String, key: String, keepsKey: Bool) async throws {
        let entry = custom(address, key: service), shared = service.secretRef
        let vault = InMemorySecretStore(secrets: [shared: Secret(key)])
        try await withFile([.anthropic(), entry]) { store in
            #expect(try store.load().providers.count == 2)
            let loaded = try #require(try await store.loadIfPresent(migratingKeysIn: vault))
            #expect(loaded.providers.map(\.id) == [ConfiguredProvider.anthropic().id, entry.id])
            let own = try #require(loaded.providers[1].secretRef)
            #expect(own != shared)
            #expect(ConfigurationValidator.validate(loaded.providers[1]) == nil)
            #expect(try await vault.secret(for: own) == (keepsKey ? Secret(key) : nil))
            #expect(try await store.loadIfPresent(migratingKeysIn: vault) == loaded)
        }
        // While the keychain refuses, the list opens all the same.
        struct Locked: SecretStore {
            func secret(for ref: SecretRef) async throws -> Secret? { throw VersaillesError.unsupported("locked") }
            func setSecret(_ secret: Secret, for ref: SecretRef) async throws { throw VersaillesError.unsupported("locked") }
            func removeSecret(for ref: SecretRef) async throws {}
        }
        try await withFile([entry]) { store in
            let loaded = try await store.loadIfPresent(migratingKeysIn: Locked())
            #expect(loaded?.providers == [entry])
        }
    }

    /// The path is no matter: the key still goes to the server it is of.
    @Test(arguments: [(SharedKeyService.quebraGalho, "https://api.quebragalho.dev"), (.openCode, "https://opencode.ai/another/v1")])
    func anotherPathOfTheServiceKeepsItsKey(service: SharedKeyService, address: String) async throws {
        let entry = custom(address, key: service)
        let vault = InMemorySecretStore(secrets: [service.secretRef: Secret("fixture")])
        try await withFile([entry]) { store in
            let loaded = try await store.loadIfPresent(migratingKeysIn: vault)
            #expect(loaded?.providers == [entry])
            #expect(ConfigurationValidator.validate(entry) == nil)
        }
    }

    @Test func theOldOptionBringsItsKeyWhenTheSharedOneWasOfAnotherServer() async throws {
        let old = try #require(legacy().secretRef)
        let vault = InMemorySecretStore(secrets: [shared: Secret("key-of-the-proxy"), old: Secret("legacy")])
        try await withFile([custom("https://proxy.example/v1"), legacy()]) { store in
            let loaded = try #require(try await store.loadIfPresent(migratingKeysIn: vault))
            let own = try #require(loaded.providers[0].secretRef)
            #expect(try await vault.secret(for: own) == Secret("key-of-the-proxy"))
            #expect(loaded.providers[1].secretRef == shared)
            #expect(try await vault.secret(for: shared) == Secret("legacy"))
        }
    }

    @Test func theUsualPortWrittenOutIsTheSameAddress() async throws {
        var entry = ConfiguredProvider.quebraGalho()
        entry.baseURL = URL(string: "https://api.quebragalho.dev:443/v1")
        try await withFile([entry]) { store in
            let loaded = try store.load()
            #expect(loaded.providers == [.quebraGalho()])
        }
    }

    @Test(arguments: ["https://api.quebragalho.dev", "https://proxy.example/v1", "https://api.quebragalho.dev:443/v1"], ["QuebraGalho", "OpenCode"])
    func aProviderNamedAsAServiceCanBeAdded(address: String, name: String) async throws {
        guard let url = URL(string: address) else { return }
        for anthropic in [true, false] {
            var list = ProvidersConfiguration()
            let added = anthropic ? try list.addAnthropicCompatible(displayName: name, baseURL: url, model: "m")
                : try list.addOpenAICompatible(displayName: name, baseURL: url, model: "m")
            #expect(added.secretRef != nil && ConfigurationValidator.validate(added) == nil)
            try await withFile(list.providers) { store in
                let loaded = try store.load()
                #expect(loaded.providers.map(\.secretRef) == [added.secretRef])
            }
        }
    }

    @Test func wholeKeyIsHiddenEvenWithoutWhitespace() {
        let text = PrivacyRedactor().redactText("prefixqg-sk-fake_test_suffix,qg-sk-demo!")
        #expect(text.text == "prefix<redacted:api-key>,<redacted:api-key>!")
    }
    @Test func onlyAnEmptyDestinationReceivesTheLegacyKey() async throws {
        for existing in [nil, Secret(""), Secret("keep-me")] {
            let destination = SharedKeyService.quebraGalho.secretRef
            let old = SecretRef(name: "provider.quebragalho-anthropic.apiKey")
            let vault = InMemorySecretStore(secrets: [old: Secret("legacy")])
            if let existing { try await vault.setSecret(existing, for: destination) }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let store = ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json"))
            var legacy = ConfiguredProvider.anthropic()
            legacy.id = ProviderID(rawValue: "quebragalho-anthropic")
            legacy.baseURL = URL(string: "https://api.quebragalho.dev")
            legacy.secretRef = old
            try store.save(.init(providers: [legacy]))
            let loaded = try await store.loadIfPresent(migratingKeysIn: vault)
            #expect(loaded?.providers.first?.secretRef == destination)
            #expect(try await vault.secret(for: destination) == (existing == Secret("keep-me") ? existing : Secret("legacy")))
            try await vault.removeSecret(for: destination)
            _ = try await store.loadIfPresent(migratingKeysIn: vault)
            #expect(try await vault.secret(for: destination) == nil)
        }
    }

    /// The vault refuses while the Mac is locked, for example: the old option goes on as it was until the key can move.
    @Test func aRefusingVaultLeavesTheOldOptionForTheNextOpening() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json"))
        let old = SecretRef(name: "provider.quebragalho-anthropic.apiKey")
        var legacy = ConfiguredProvider.anthropic()
        legacy.id = ProviderID(rawValue: "quebragalho-anthropic")
        legacy.baseURL = URL(string: "https://api.quebragalho.dev")
        legacy.secretRef = old
        try store.save(.init(providers: [legacy]))
        // Reads the environment and refuses every write.
        struct ReadOnly: SecretStore {
            func secret(for ref: SecretRef) async throws -> Secret? { ref.name.contains("anthropic") ? Secret("legacy") : nil }
            func setSecret(_ secret: Secret, for ref: SecretRef) async throws { throw VersaillesError.unsupported("locked") }
            func removeSecret(for ref: SecretRef) async throws {}
        }
        #expect(try await store.loadIfPresent(migratingKeysIn: ReadOnly())?.providers == [legacy])
        let vault = InMemorySecretStore(secrets: [old: Secret("legacy")])
        let destination = SharedKeyService.quebraGalho.secretRef
        #expect(try await store.loadIfPresent(migratingKeysIn: vault)?.providers.first?.secretRef == destination)
        #expect(try await vault.secret(for: destination) == Secret("legacy"))
    }

    /// Neither the test of the connection nor a command: only that entry stops, and the others go on.
    @Test(arguments: SharedKeyService.allCases, SharedKeyService.Use.allCases)
    func aSharedKeyCannotBeSentToAnotherOrigin(service: SharedKeyService, use: SharedKeyService.Use) async throws {
        for name in [service.secretRef.name, service.secretRef.name.lowercased()] {
            var entry = service.preset(use)
            entry.baseURL = URL(string: "https://other.example/v1")
            entry.secretRef = SecretRef(name: name)
            let good = SharedKeyService.allCases.filter { $0 != service }.map { $0.preset(.text) }
            let transport = MockHTTPTransport()
            let vault = InMemorySecretStore(secrets: Dictionary(uniqueKeysWithValues: ([entry] + good).map { ($0.secretRef!, Secret("fixture")) }))
            let tester = ProviderConnectionTester(secretStore: vault, transport: transport)
            #expect(await tester.test(entry).failure == .invalidConfiguration)
            _ = await tester.catalog(for: entry)
            #expect(transport.recordedRequests().isEmpty)
            let built = await ProviderFactory(secretStore: vault, transport: transport).build(configuration: .init(providers: [entry] + good))
            #expect(built.registeredIDs == good.map(\.id))
            #expect(built.issues.map(\.kind) == [.invalidConfiguration])
        }
    }

    @Test(arguments: SharedKeyService.Use.allCases) func aTestThatGetsA401OffersReconnection(use: SharedKeyService.Use) async throws {
        let entry = SharedKeyService.quebraGalho.preset(use)
        let transport = MockHTTPTransport()
        transport.addResponse(.init(statusCode: 401), for: try #require(URL(string: "https://api.quebragalho.dev/v1/models")))
        let vault = InMemorySecretStore(secrets: [shared: Secret("fixture-" + UUID().uuidString)])
        let report = await ProviderConnectionTester(secretStore: vault, transport: transport).test(entry)
        #expect(report.httpStatus == 401)
        #expect(report.messagePtBR == SpokenMessages.reconnectQuebraGalho())
    }

    @Test func a401OffersReconnectionForBothUses() async throws {
        let base = try #require(URL(string: "https://api.quebragalho.dev/v1"))
        let transport = MockHTTPTransport()
        for path in ["systemone", "chat/completions"] {
            transport.addResponse(.init(statusCode: 401, body: Data("private-response".utf8)), for: base.appending(path: path))
        }
        // One for each: a refused key is not sent twice.
        let keys = (0..<2).map { _ in Secret("fictional-test-key-" + UUID().uuidString) }
        let decision = JevDecisionProvider(configuration: .init(baseURL: base, apiKey: keys[0]), transport: transport)
        do {
            _ = try await decision.decide(.init(evidence: [NamedEvidence(key: "state", value: .text("a"))],
                                                 questions: ["a": DecisionQuestion(instructions: "?", kind: .noul)]))
            Issue.record("Expected a refusal")
        } catch {
            let problem = SpokenMessages.DecisionProblem(failure: error)
            #expect(SpokenMessages.decisionUnavailable(problem, preferredLanguages: ["pt"]).contains("conectar novamente"))
        }
        let text = OpenAICompatibleGenerator(configuration: .init(baseURL: base, model: "writer", apiKey: keys[1]), transport: transport)
        do {
            for try await _ in text.generate(.init(messages: [ChatMessage(role: .user, content: [.text("a")])])) {}
            Issue.record("Expected a refusal")
        } catch {
            #expect(SpokenMessages.textModelFailure(error, preferredLanguages: ["en"])?.contains("reconnect") == true)
            #expect(!String(describing: error).contains("private-response"))
        }
        #expect(transport.recordedRequests().count == 2)
        #expect(transport.recordedRequests().allSatisfy { $0.headers["User-Agent"]?.hasPrefix("versailles/") == true })
    }
}
