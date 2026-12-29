import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime
@testable import VersaillesLinux

/// Report a problem, where the window itself asks for the folder and writes the file.
@Suite struct LinuxReportSettingsTests {
    /// A log apart from the person's, turned on, with one failure in it.
    private func bench(_ language: String = "pt-BR", sender: (any FailureReportSending)? = nil, save: @escaping @Sendable (Data) -> Bool? = { _ in nil }) async throws -> (Bench, FailureLogStore, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("relato-\(UUID().uuidString)", isDirectory: true)
        let log = FailureLogStore(directoryURL: folder, appVersion: "0.3.0")
        let bench = try Bench(languages: [language]) {
            $0.failureLog = log
            $0.saveReportFile = save
            $0.reportSender = sender
            $0.reportEnvironment = {
                FailureReportEnvironment(appVersion: "0.3.0", systemName: "Linux", systemVersion: "Exemplo 26.04", localeIdentifier: language, macModel: nil)
            }
        }
        try await log.setEnabled(true)
        bench.defaults.set(true, forKey: FailureLogStore.defaultsKey)
        try await log.record(area: .planner, code: "exemplo", message: "Exemplo")
        return (bench, log, folder)
    }

    private func said(_ bench: Bench) async -> [String] {
        await bench.settings.lines.compactMap { if case let .status(_, text) = $0 { text } else { nil } }
    }

    @Test(arguments: [("pt-BR", "1", "Arquivo salvo."), ("en-US", "1", "File saved."),
                      ("pt-BR", "0", "Não foi possível salvar o arquivo. Tente em outra pasta."),
                      ("en-US", "0", "The file could not be saved. Try another folder.")])
    func thePageSaysHowTheSavingEnded(_ language: String, _ result: String, _ text: String) async throws {
        let written = Asked()
        let (bench, _, folder) = try await bench(language) { written.note(String(decoding: $0, as: UTF8.self)); return nil }
        defer { bench.end(); try? FileManager.default.removeItem(at: folder) }
        await bench.settings.showReport()
        await bench.take("report.save\t")
        #expect(written.take().first?.contains("Exemplo_26.04") == true)
        #expect(await !said(bench).contains(text), "the person is still choosing the folder")
        await bench.take("saved.report\t\(result)")
        #expect(await said(bench).contains(text))
    }

    @Test(arguments: ["/home/ana maria/Documentos/contrato.pdf", "/home/ana maria/snap/firefox/common/perfil", "/run/user/1000/doc/a1b2/contrato.pdf",
                      "/home/ana maria/.var/app/org.exemplo.App/config/contrato.json", "file:///home/ana%20maria/contrato.pdf"])
    func noFolderOfThePersonIsInTheReport(_ place: String) {
        let kept = FailureReportRedaction.message("open failed at \(place) code 13", homeDirectories: ["/home/ana maria"])
        #expect(!kept.contains("ana") && !kept.contains("maria") && !kept.contains("contrato") && !kept.contains("firefox") && !kept.contains("a1b2"))
        #expect(kept.hasPrefix("open failed at"))
    }

    /// The window may take its time: the person has left the page.
    @Test func aFileSavedAfterThePageWasLeftSaysNothingElsewhere() async throws {
        let (bench, _, folder) = try await bench()
        defer { bench.end(); try? FileManager.default.removeItem(at: folder) }
        await bench.settings.showReport()
        await bench.take("report.save\t", "report.back\t", "saved.report\t1")
        #expect(await !said(bench).contains("Arquivo salvo."))
    }

    @Test func theLogIsOnTheComputerOnlyWhileItIsWanted() async throws {
        let (bench, _, folder) = try await bench()
        defer { bench.end(); try? FileManager.default.removeItem(at: folder) }
        let kept = try #require(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        let mode = try #require(FileManager.default.attributesOfItem(atPath: kept.path)[.posixPermissions] as? Int)
        #expect(mode == 0o600, "nobody else of this computer reads it")
        await bench.settings.show()
        await bench.take("privacy.log\t0")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    /// The person reads the whole text first, and what leaves is that text, once they say so.
    @Test func onlyWhatThePersonReadIsSentAndOnlyWhenTheySaySo() async throws {
        let endpoint = try #require(URL(string: "https://reports.example.test/failures")), transport = MockHTTPTransport()
        transport.addResponse(HTTPResponse(statusCode: 201, body: Data(#"{"reference":"exemplo-7"}"#.utf8)), for: endpoint)
        let (bench, _, folder) = try await bench(sender: HTTPFailureReportSender(endpoint: endpoint, transport: transport))
        defer { bench.end(); try? FileManager.default.removeItem(at: folder) }
        await bench.settings.showReport()
        await bench.take("report.comment\tParou em /home/ana maria/contrato.pdf, escreva para ana@example.com")
        let shown = try #require(await bench.settings.lines.compactMap { if case let .preview(text, _) = $0 { text } else { nil } }.first)
        #expect(!shown.contains("ana@example.com") && !shown.contains("contrato"))
        #expect(transport.recordedRequests().isEmpty)
        await bench.take("report.send\t")
        await bench.settings.report.task?.value
        let sent = transport.recordedRequests()
        #expect(sent.map(\.body) == [Data(shown.utf8)] && sent.map(\.url) == [endpoint])
        #expect(await said(bench).contains { $0.contains("exemplo-7") })
    }

    @Test func withoutAnAddressInThePackageThereIsNoSending() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pacote-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appendingPathComponent("VersaillesLinuxApp")
        #expect(WindowsSettings.configuredReportEndpoint(beside: program) == nil)
        for (written, isTaken) in [("https://reports.example.test/failures\n", true), ("http://reports.example.test/failures\n", false),
                                   ("https://ana:123@reports.example.test/failures\n", false), ("\n", false)] {
            try Data(written.utf8).write(to: folder.appendingPathComponent("report_url.txt"))
            #expect((WindowsSettings.configuredReportEndpoint(beside: program) != nil) == isTaken, "\(written)")
        }
        let (bench, _, log) = try await bench()
        defer { bench.end(); try? FileManager.default.removeItem(at: log) }
        await bench.settings.showReport()
        #expect(await !bench.settings.lines.contains { if case .button("report.send", _, _, _) = $0 { true } else { false } })
    }
}
