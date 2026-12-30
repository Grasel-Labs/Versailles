import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport

@Suite("A saved key stays with the address it was typed for")
struct SecretOriginBindingTests {
    private func origin(of ref: SecretRef, in store: any SecretStore) async -> SecretOrigin? {
        try? await SecretOriginBinding.storedOrigin(for: ref, in: store)
    }

    private func testFlow(_ dir: URL, _ secrets: any SecretStore, inProvidersStep: Bool = false) -> OnboardingFlow {
        OnboardingFlow(
            state: inProvidersStep
                ? OnboardingState(
                    currentStep: .providers, completedSteps: [.welcome, .permissions, .voice],
                    skippedSteps: [.voice], welcomeAcknowledged: true,
                    permissionStatuses: [.accessibility: .granted, .inputMonitoring: .granted])
                : OnboardingState(),
            permissions: FakePermissionsProvider(),
            hardware: FakeHardwareProfile(hardwareInfo: HardwareInfo(
                chip: "inventado", architecture: "arm64", physicalMemoryBytes: 8_589_934_592,
                hasNeuralEngine: true, osName: "macOS", osVersion: OSVersion(major: 27, minor: 0, patch: 0))),
            secretStore: secrets,
            configurationStore: ConfigurationStore(fileURL: dir.appendingPathComponent("providers.json")),
            transport: MockHTTPTransport(),
            platformFactories: .decisions
        )
    }

    @Test func anOldKeyIsAnnotatedOnceAndThenRefusedAtAnotherAddress() async throws {
        let entry = ConfiguredProvider.openAI(), ref = try #require(entry.secretRef)
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("chave-inventada"), for: ref)
        let transport = MockHTTPTransport()
        let factory = ProviderFactory(secretStore: secrets, transport: transport,
                                      platformFactories: .decisions, screenOutOfReach: nil)

        let first = await factory.build(configuration: ProvidersConfiguration(providers: [entry]))
        #expect(first.issues.isEmpty)
        #expect(await origin(of: ref, in: secrets) == SecretOrigin(url: try #require(entry.baseURL)))

        var moved = entry
        moved.baseURL = URL(string: "https://outro.example/v1")!
        let second = await factory.build(configuration: ProvidersConfiguration(providers: [moved]))
        #expect(second.issues.map(\.kind) == [.secretOriginMismatch])
        #expect(second.issues.first?.message == SecretOriginBinding.mismatchMessage)
        let secondGenerator = await second.registry.generatorProvider(requiring: [.textGeneration])
        #expect(secondGenerator == nil)
        #expect(transport.recordedRequests().isEmpty)

        let report = await ProviderConnectionTester(secretStore: secrets, transport: transport, configuration: nil).test(moved)
        #expect(report.failure == .keyOriginMismatch)
        #expect(report.messagePtBR == SecretOriginBinding.mismatchMessage)
        #expect(transport.recordedRequests().isEmpty)
        #expect(SecretOriginBinding.mismatch(preferredLanguages: ["pt-BR"]).contains("Digite a chave de novo"))
        #expect(SecretOriginBinding.mismatch(preferredLanguages: ["en"]).contains("Enter the key again"))
    }

    @Test func changingTheAddressInTheAppUpdatesTheAnnotation() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-origin-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let secrets = InMemorySecretStore(), flow = testFlow(dir, secrets)
        let entry = ConfiguredProvider.openAI(), ref = try #require(entry.secretRef)
        try await secrets.setSecret(Secret("chave-inventada"), for: ref)

        try await flow.saveProvidersConfiguration(ProvidersConfiguration(providers: [entry]))
        try await SecretOriginBinding.bind(SecretOrigin(url: try #require(entry.baseURL))!, to: ref, in: secrets)
        #expect(await origin(of: ref, in: secrets) == SecretOrigin(url: try #require(entry.baseURL)))

        var moved = entry
        moved.baseURL = URL(string: "https://novo.example/v1")!
        try await flow.saveProvidersConfiguration(ProvidersConfiguration(providers: [moved]))
        #expect(await origin(of: ref, in: secrets) == SecretOrigin(url: try #require(moved.baseURL)))

        let factory = ProviderFactory(secretStore: secrets, transport: MockHTTPTransport(),
                                      platformFactories: .decisions, screenOutOfReach: nil)
        #expect(await factory.build(configuration: ProvidersConfiguration(providers: [moved])).issues.isEmpty)

        var outside = moved
        outside.baseURL = URL(string: "https://alterado.example/v1")!
        let rejected = await factory.build(configuration: ProvidersConfiguration(providers: [outside]))
        #expect(rejected.issues.map(\.kind) == [.secretOriginMismatch])
    }

    @Test func loopbackAndKeylessProvidersAreUnchanged() async throws {
        let factory = ProviderFactory(secretStore: InMemorySecretStore(), transport: MockHTTPTransport(),
                                      platformFactories: .decisions, screenOutOfReach: nil)
        let keyless = await factory.build(configuration: ProvidersConfiguration(providers: [.ollama(enabled: true)]))
        #expect(keyless.issues.isEmpty)
        let keylessGenerator = await keyless.registry.generatorProvider(requiring: [.textGeneration])
        #expect(keylessGenerator != nil)

        let secrets = InMemorySecretStore()
        var local = ConfiguredProvider.ollama(enabled: true)
        local.secretRef = SecretRef(name: "provider.local.apiKey")
        let ref = try #require(local.secretRef)
        try await secrets.setSecret(Secret("chave-inventada"), for: ref)
        try await SecretOriginBinding.bind(SecretOrigin(url: URL(string: "https://outro.example/v1")!)!, to: ref, in: secrets)
        let localFactory = ProviderFactory(secretStore: secrets, transport: MockHTTPTransport(),
                                           platformFactories: .decisions, screenOutOfReach: nil)
        let built = await localFactory.build(configuration: ProvidersConfiguration(providers: [local]))
        #expect(built.issues.isEmpty)
        let localGenerator = await built.registry.generatorProvider(requiring: [.textGeneration])
        #expect(localGenerator != nil)
    }

    @Test func savingOtherSettingsDoesNotBlessAnExternallyChangedAddress() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-origin-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let secrets = InMemorySecretStore(), flow = testFlow(dir, secrets)
        let entry = ConfiguredProvider.openAI(), ref = try #require(entry.secretRef)
        var other = ConfiguredProvider.anthropic()
        other.model = "modelo-inventado-um"
        try await flow.saveProvidersConfiguration(ProvidersConfiguration(providers: [entry, other]))
        try await secrets.setSecret(Secret("chave-inventada"), for: ref)
        try await SecretOriginBinding.bind(SecretOrigin(url: try #require(entry.baseURL))!, to: ref, in: secrets)

        // Another program changes the file behind the app's back.
        var moved = entry
        moved.baseURL = URL(string: "https://outro.example/v1")!
        try ConfigurationStore(fileURL: dir.appendingPathComponent("providers.json"))
            .save(ProvidersConfiguration(providers: [moved, other]))

        // The person changes something else in the app and saves.
        var changedOther = other
        changedOther.model = "modelo-inventado-dois"
        try await flow.saveProvidersConfiguration(ProvidersConfiguration(providers: [moved, changedOther]))
        let factory = ProviderFactory(secretStore: secrets, transport: MockHTTPTransport(),
                                      platformFactories: .decisions, screenOutOfReach: nil)
        let refused = await factory.build(configuration: ProvidersConfiguration(providers: [moved]))
        #expect(refused.issues.map(\.kind) == [.secretOriginMismatch])
        let original = await factory.build(configuration: ProvidersConfiguration(providers: [entry]))
        #expect(original.issues.isEmpty)

        // Changing the address through the editor still allows the new one.
        var byEditor = moved
        byEditor.baseURL = URL(string: "https://novo.example/v1")!
        try await flow.saveProvidersConfiguration(ProvidersConfiguration(providers: [byEditor, changedOther]))
        let allowed = await factory.build(configuration: ProvidersConfiguration(providers: [byEditor]))
        #expect(allowed.issues.isEmpty)
    }

    @Test func twoEntriesWithOneReferenceAndDifferentAddresses() async throws {
        let first = ConfiguredProvider.openAI()
        var second = first
        second.id = ProviderID(rawValue: "openai-second")
        second.baseURL = URL(string: "https://second.example/v1")!
        let ref = try #require(first.secretRef)
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("chave-inventada"), for: ref)
        let config = ProvidersConfiguration(providers: [first, second])
        let factory = ProviderFactory(secretStore: secrets, transport: MockHTTPTransport(),
                                      platformFactories: .decisions, screenOutOfReach: nil)

        // An old key with no annotation works for both addresses.
        let old = await factory.build(configuration: config)
        #expect(old.issues.isEmpty)

        // Changing one address outside the app is refused.
        var outside = second
        outside.baseURL = URL(string: "https://outside.example/v1")!
        let refused = await factory.build(configuration: ProvidersConfiguration(providers: [first, outside]))
        #expect(refused.issues.map(\.kind) == [.secretOriginMismatch])

        // Typing a new key in Settings allows every address that uses the reference now.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-origin-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try ConfigurationStore(fileURL: dir.appendingPathComponent("providers.json")).save(config)
        let flow = testFlow(dir, secrets, inProvidersStep: true)
        try await flow.saveAPIKey("chave-nova-inventada", for: ref)
        for entry in [first, second] {
            let built = await factory.build(configuration: ProvidersConfiguration(providers: [entry]))
            #expect(built.issues.isEmpty)
        }
    }

    @Test func testerWithCurrentConfigurationLetsBothEntriesUseAnUnannotatedKey() async throws {
        let first = ConfiguredProvider.openAI()
        var second = first
        second.id = ProviderID(rawValue: "openai-second")
        second.baseURL = URL(string: "https://second.example/v1")!
        let ref = try #require(first.secretRef)
        let configuration = ProvidersConfiguration(providers: [first, second])
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("chave-inventada"), for: ref)
        let transport = MockHTTPTransport()
        let tester = ProviderConnectionTester(secretStore: secrets, transport: transport, configuration: configuration)
        _ = await tester.test(first)
        let factory = ProviderFactory(secretStore: secrets, transport: MockHTTPTransport(),
                                      platformFactories: .decisions, screenOutOfReach: nil)
        let built = await factory.build(configuration: configuration)
        #expect(built.issues.isEmpty)
    }
}
