import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

/// Updating the app keeps the text model: the file 0.2.2 wrote is opened by this version and its model is still there.
@Suite("The providers file of an older version keeps its text model")
struct ProvidersFileOfAnOlderVersionTests {
    /// One entry as 0.2.2 saved it.
    struct Saved: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var type = "anthropic", id: String, address: String, ref: String, key: String
        /// The key goes by the name of the service's, at an address that is not the service's.
        var borrows = false
    }

    static let saved = [
        Saved(testDescription: "QuebraGalho in the Anthropic format", id: "quebragalho-anthropic", address: "https://api.quebragalho.dev",
              ref: "provider.quebragalho-anthropic.apiKey", key: "qg-sk-fixture"),
        Saved(testDescription: "QuebraGalho", type: "openAICompatible", id: "quebragalho", address: "https://api.quebragalho.dev/v1",
              ref: "provider.quebragalho.apiKey", key: "qg-sk-fixture"),
        Saved(testDescription: "Another address with the old name of the key", id: "anthropic", address: "https://api.anthropic.com",
              ref: "provider.quebragalho-anthropic.apiKey", key: "fixture-of-that-address", borrows: true),
        Saved(testDescription: "Another address with the current name of the key", type: "openAICompatible", id: "mine", address: "https://proxy.example/v1",
              ref: "provider.quebragalho.apiKey", key: "fixture-of-that-address", borrows: true),
    ]

    enum Vault: CaseIterable, Sendable { case open, refusesToReadAtFirst, refusesToWriteAtFirst }

    private actor Kept: SecretStore {
        var items: [SecretRef: Secret]
        var refusesReads = false, refusesWrites = false, saysNotFound = false
        init(_ items: [SecretRef: Secret]) { self.items = items }
        func refuse(reads: Bool = false, writes: Bool = false, saysNotFound: Bool = false) {
            (refusesReads, refusesWrites, self.saysNotFound) = (reads, writes, saysNotFound)
        }
        func secret(for ref: SecretRef) throws -> Secret? {
            guard !refusesReads else { throw VersaillesError.unsupported("locked") }
            return saysNotFound ? nil : items[ref]
        }
        func setSecret(_ secret: Secret, for ref: SecretRef) throws {
            guard !refusesWrites else { throw VersaillesError.unsupported("locked") }
            items[ref] = secret
        }
        func removeSecret(for ref: SecretRef) throws {
            guard !refusesWrites else { throw VersaillesError.unsupported("locked") }
            items[ref] = nil
        }
    }

    private func withFile(_ entry: Saved, _ body: (ConfigurationStore) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("providers.json")
        try Data("""
        {"providers":[{"baseURL":"\(entry.address)","capabilities":["textInput","textGeneration","streamingOutput"],"displayName":"Saved",
        "enabled":true,"id":"\(entry.id)","limits":{"maxOutputTokens":4096,"timeoutSeconds":60},"model":"m","options":{},"priority":90,
        "secretRef":"\(entry.ref)","type":"\(entry.type)"}],"version":1}
        """.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try await body(ConfigurationStore(fileURL: file))
    }

    /// The text models the app would have after this opening.
    private func textModels(_ configuration: ProvidersConfiguration, _ vault: Kept) async -> Int {
        let built = await ProviderFactory(secretStore: vault, transport: MockHTTPTransport(), screenOutOfReach: nil).build(configuration: configuration)
        return await built.registry.generatorProviders(requiring: [.textGeneration, .streamingOutput]).count
    }

    @Test(arguments: saved, Vault.allCases)
    func theTextModelStays(_ entry: Saved, vault behaviour: Vault) async throws {
        let ref = SecretRef(name: entry.ref), vault = Kept([ref: Secret(entry.key)])
        try await withFile(entry) { store in
            if behaviour != .open {
                await vault.refuse(reads: behaviour == .refusesToReadAtFirst, writes: behaviour == .refusesToWriteAtFirst)
                let first = try #require(try await store.loadIfPresent(migratingKeysIn: vault))
                // Nothing is lost while the vault refuses. A key borrowed at another address waits for the next opening: that
                // name is the service's, and nothing is sent with it elsewhere.
                await vault.refuse()
                #expect(await textModels(first, vault) == (entry.borrows ? 0 : 1))
            }
            let loaded = try #require(try await store.loadIfPresent(migratingKeysIn: vault))
            #expect(await textModels(loaded, vault) == 1, "\(loaded.providers)")
            let now = try #require(loaded.providers.first?.secretRef)
            #expect(await vault.items[now] == Secret(entry.key))
            // The next opening finds the same.
            #expect(try await store.loadIfPresent(migratingKeysIn: vault) == loaded)
        }
    }

    @Test(arguments: saved)
    func withNoKeyNothingIsMadeUpOrErased(_ entry: Saved) async throws {
        let vault = Kept([:])
        try await withFile(entry) { store in
            let loaded = try #require(try await store.loadIfPresent(migratingKeysIn: vault))
            #expect(await textModels(loaded, vault) == 0)
            #expect(await vault.items.isEmpty)
        }
    }

    /// No vault of the three systems says "not found" for a key it holds (a locked one refuses). If one did, the entry would move on
    /// without the key: nothing is erased, but the key would have to be typed again.
    @Test func aVaultThatDeniesItsKeyKeepsItForTheOwner() async throws {
        let entry = Self.saved[0], ref = SecretRef(name: entry.ref), vault = Kept([ref: Secret(entry.key)])
        try await withFile(entry) { store in
            await vault.refuse(saysNotFound: true)
            _ = try await store.loadIfPresent(migratingKeysIn: vault)
            await vault.refuse()
            #expect(await vault.items[ref] == Secret(entry.key))
        }
    }
}
