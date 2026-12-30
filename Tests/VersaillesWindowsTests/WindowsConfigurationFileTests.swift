import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows
import WinSDK

final class HeldFile: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: HANDLE?
    private var closed = false

    init(_ handle: HANDLE?) {
        self.handle = handle
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        if let handle { _ = CloseHandle(handle) }
    }

    deinit { close() }
}

@Suite("Configuration: replacing a file Windows still holds")
struct WindowsConfigurationFileTests {
    @Test func aSaveWaitsForTheOtherProgramToLetTheFileGo() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-busy-save-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("providers.json")
        let store = ConfigurationStore(fileURL: file)
        try store.save(.defaults)

        let handle = CreateFileW(wideString(file.path), DWORD(GENERIC_READ), 0, nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        try #require(handle != INVALID_HANDLE_VALUE)
        let held = HeldFile(handle)
        defer { held.close() }
        let waits = Locked<[Int]>([])

        var changed = ProvidersConfiguration.defaults
        changed.providers = []
        try store.save(changed, sleep: { milliseconds in
            waits.update { $0.append(milliseconds) }
            held.close()
        })

        #expect(waits.value == [10])
        #expect(try store.load() == changed)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["providers.json"])
    }

    @Test func aSaveHeldUntilTheEndFailsWithTheCodeAndLeavesTheOldFile() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-busy-save-fails-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("providers.json")
        let store = ConfigurationStore(fileURL: file)
        try store.save(.defaults)

        let handle = CreateFileW(wideString(file.path), DWORD(GENERIC_READ), 0, nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        try #require(handle != INVALID_HANDLE_VALUE)
        let held = HeldFile(handle)
        defer { held.close() }
        let waits = Locked<[Int]>([])

        var changed = ProvidersConfiguration.defaults
        changed.providers = []
        do {
            try store.save(changed, sleep: { milliseconds in
                waits.update { $0.append(milliseconds) }
            })
            Issue.record("Expected busy save to fail")
        } catch let failure as SettingsFileFailure {
            #expect(failure.step == .replace)
            #expect([5, 32, 33].contains(failure.code))
            #expect(failure.message == "Failed to replace providers configuration")
        } catch {
            Issue.record("Expected SettingsFileFailure, got \(error)")
        }
        #expect(waits.value == [10, 20, 40, 80, 160, 320])
        held.close()
        #expect(try store.load() == .defaults)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["providers.json"])
    }

    @Test func aReadWaitsForTheOtherProgramToLetTheFileGo() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-busy-read-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("providers.json")
        let store = ConfigurationStore(fileURL: file)
        try store.save(.defaults)
        var changed = ProvidersConfiguration.defaults
        changed.providers = []
        try store.save(changed)

        let handle = CreateFileW(wideString(file.path), DWORD(GENERIC_READ), 0, nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        try #require(handle != INVALID_HANDLE_VALUE)
        let held = HeldFile(handle)
        defer { held.close() }
        let waits = Locked<[Int]>([])

        let loaded = try store.load(sleep: { milliseconds in
            waits.update { $0.append(milliseconds) }
            held.close()
        })

        #expect(waits.value == [10])
        #expect(loaded == changed)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["providers.json"])
    }

    @Test func loadIfPresentWaitsForTheOtherProgramToLetTheFileGo() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-busy-presence-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("providers.json")
        let store = ConfigurationStore(fileURL: file)
        var saved = ProvidersConfiguration.defaults
        saved.providers = []
        try store.save(saved)

        let handle = CreateFileW(wideString(file.path), DWORD(GENERIC_READ), 0, nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        try #require(handle != INVALID_HANDLE_VALUE)
        let held = HeldFile(handle)
        defer { held.close() }
        let waits = Locked<[Int]>([])

        let loaded = try store.loadIfPresent(sleep: { milliseconds in
            waits.update { $0.append(milliseconds) }
            held.close()
        })

        #expect(waits.value == [10])
        #expect(loaded == saved)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["providers.json"])
    }

    @Test func loadIfPresentReportsBusyFileInsteadOfMissing() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-busy-presence-fails-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("providers.json")
        let store = ConfigurationStore(fileURL: file)
        try store.save(.defaults)

        let handle = CreateFileW(wideString(file.path), DWORD(GENERIC_READ), 0, nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        try #require(handle != INVALID_HANDLE_VALUE)
        let held = HeldFile(handle)
        defer { held.close() }
        let waits = Locked<[Int]>([])

        do {
            _ = try store.loadIfPresent(sleep: { milliseconds in
                waits.update { $0.append(milliseconds) }
            })
            Issue.record("Expected busy loadIfPresent to fail")
        } catch let failure as SettingsFileFailure {
            #expect(failure.step == .read)
            #expect([5, 32, 33].contains(failure.code))
        } catch {
            Issue.record("Expected SettingsFileFailure, got \(error)")
        }
        #expect(waits.value == [10, 20, 40, 80, 160, 320])
        held.close()
        #expect(try store.load() == .defaults)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["providers.json"])
    }

    @Test func loadIfPresentMigratingKeysWaitsForTheOtherProgramToLetTheFileGo() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-busy-migrate-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("providers.json")
        let store = ConfigurationStore(fileURL: file)
        var saved = ProvidersConfiguration.defaults
        saved.providers = []
        try store.save(saved)

        let handle = CreateFileW(wideString(file.path), DWORD(GENERIC_READ), 0, nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        try #require(handle != INVALID_HANDLE_VALUE)
        let held = HeldFile(handle)
        defer { held.close() }
        let waits = Locked<[Int]>([])

        let loaded = try await store.loadIfPresent(migratingKeysIn: InMemorySecretStore(), sleep: { milliseconds in
            waits.update { $0.append(milliseconds) }
            held.close()
        })

        #expect(waits.value == [10])
        #expect(loaded == saved)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["providers.json"])
    }

    @Test func loadIfPresentMigratingKeysReportsBusyFileInsteadOfMissing() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-busy-migrate-fails-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("providers.json")
        let store = ConfigurationStore(fileURL: file)
        try store.save(.defaults)

        let handle = CreateFileW(wideString(file.path), DWORD(GENERIC_READ), 0, nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        try #require(handle != INVALID_HANDLE_VALUE)
        let held = HeldFile(handle)
        defer { held.close() }
        let waits = Locked<[Int]>([])

        do {
            _ = try await store.loadIfPresent(migratingKeysIn: InMemorySecretStore(), sleep: { milliseconds in
                waits.update { $0.append(milliseconds) }
            })
            Issue.record("Expected busy migrating loadIfPresent to fail")
        } catch let failure as SettingsFileFailure {
            #expect(failure.step == .read)
            #expect([5, 32, 33].contains(failure.code))
        } catch {
            Issue.record("Expected SettingsFileFailure, got \(error)")
        }
        #expect(waits.value == [10, 20, 40, 80, 160, 320])
        held.close()
        #expect(try store.load() == .defaults)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["providers.json"])
    }
}
