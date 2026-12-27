import CWinNative
import Foundation
import Testing
@testable import VersaillesLinux

/// What this app loads and what it runs.
@Suite final class VoiceEngineTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("motor-\(UUID().uuidString)", isDirectory: true)

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: folder) }

    /// Some library of the system, with bytes of its own after the end, which nothing reads: a file no other test has.
    private func library(_ name: String) throws -> (file: URL, sha256: String) {
        let place = try #require(["x86_64", "aarch64"].map { "/usr/lib/\($0)-linux-gnu/libgmodule-2.0.so.0" }.first(where: FileManager.default.fileExists))
        let file = folder.appendingPathComponent(name)
        try (Data(contentsOf: URL(fileURLWithPath: place)) + Data(UUID().uuidString.utf8)).write(to: file)
        return (file, try #require(WindowsVoiceModels.sha256(file)))
    }

    private var mapped: String { get throws { try String(contentsOfFile: "/proc/self/maps", encoding: .utf8) } }

    @Test func onlyTheKnownFileIsLoadedAndFromACopyNobodyCanChange() throws {
        let (file, sha256) = try library("conhecida.so")
        let library = try #require(versailles_linux_library(folder.path, "conhecida.so", sha256))
        #expect(dlsym(library, "g_module_open") != nil)
        #expect(try mapped.contains("memfd:conhecida.so"))
        #expect(try !mapped.contains(file.path))
        // Changed after that, it is still the one that was checked.
        try Data("outra".utf8).write(to: file)
        #expect(versailles_linux_library(folder.path, "conhecida.so", sha256) == library)
    }

    @Test func anotherFileInItsPlaceIsNotLoaded() throws {
        let (file, sha256) = try library("trocada.so")
        try (Data(contentsOf: file) + Data([0])).write(to: file)
        #expect(versailles_linux_library(folder.path, "trocada.so", sha256) == nil)
        #expect(versailles_linux_library(folder.path, "ausente.so", sha256) == nil)
        #expect(try !mapped.contains("trocada.so"))
    }

    /// Each is known by its own hash, though both were opened by a number.
    @Test func twoLibrariesAreNotTakenForOneAnother() throws {
        let (_, one) = try library("uma.so"), (_, other) = try library("duas.so")
        #expect(try #require(versailles_linux_library(folder.path, "uma.so", one)) != #require(versailles_linux_library(folder.path, "duas.so", other)))
    }

    /// Not beside the test that downloads the real one: what this app knows is loaded once, wherever it was.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_VOICE_DOWNLOAD_TEST"] == nil)) func anEngineThatIsNotTheOneOfThisAppHearsNothing() async throws {
        for name in WindowsVoiceModel.engineParts.keys { _ = try library(name) }
        #expect(VoiceEngine.sherpa(in: folder) == nil)
        await #expect(throws: (any Error).self) { try await WindowsParakeet(folder: folder, keep: { false }).read([0.1]) }
    }

    @Test(.timeLimit(.minutes(1))) func whatIsNoFileIsNotWaitedFor() throws {
        let (_, sha256) = try library("fila.so")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("fila.so"))
        #expect(mkfifo(folder.appendingPathComponent("fila.so").path, 0o600) == 0)
        #expect(versailles_linux_library(folder.path, "fila.so", sha256) == nil)
        #expect(versailles_linux_library("/", "usr", sha256) == nil)
    }

    @Test func aProgramIsTheOneOfTheSystemAndSoAreTheOnesItCalls() throws {
        let tool = try #require(versailles_win_tool_start("sh.exe", "-c 'echo $0 $PATH > escrito'", folder.path))
        defer { versailles_win_tool_end(tool) }
        #expect(versailles_win_tool_wait(tool, 10_000) == 0)
        #expect(try String(contentsOf: folder.appendingPathComponent("escrito"), encoding: .utf8) == "/usr/bin/sh /usr/bin:/bin\n")
        #expect(versailles_win_tool_start("um-programa-que-nao-existe", "", folder.path) == nil)
    }
}
