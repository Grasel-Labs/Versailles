import Foundation
import Testing
@testable import VersaillesProviders

struct QuebraGalhoAPITests {
    /// Windows has no Info.plist: what the package wrote beside the program says which version asks.
    @Test func theVersionBesideTheProgramIsTheOneSent() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("version-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appendingPathComponent("Versailles.exe"), file = folder.appendingPathComponent("version.txt")
        #expect(QuebraGalhoAPI.version(beside: program) == nil && QuebraGalhoAPI.version(beside: nil) == nil)
        try Data("9.8.7\r\n".utf8).write(to: file)
        #expect(QuebraGalhoAPI.version(beside: program) == "9.8.7")
        try Data("9.8.7\r\nX-Other: 1".utf8).write(to: file)
        #expect(QuebraGalhoAPI.version(beside: program) == nil, "nothing that could begin another header")
    }
}
