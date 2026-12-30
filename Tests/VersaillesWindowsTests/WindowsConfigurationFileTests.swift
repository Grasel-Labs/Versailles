import Foundation
import Testing
import VersaillesRuntime
@testable import VersaillesWindows
import WinSDK

private final class HeldFile: @unchecked Sendable {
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
        Thread.detachNewThread {
            Sleep(100)
            held.close()
        }

        var changed = ProvidersConfiguration.defaults
        changed.providers = []
        try store.save(changed)
        held.close()

        #expect(try store.load() == changed)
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
        Thread.detachNewThread {
            Sleep(100)
            held.close()
        }

        let loaded = try store.load()
        held.close()

        #expect(loaded == changed)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["providers.json"])
    }
}
