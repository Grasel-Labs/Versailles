import Foundation
import Testing
@testable import VersaillesCore

@Suite("Active file URLs and data URL MIME types")
struct FileAndDataURLTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func evaluate(_ url: URL, on system: HostSystem = .mac) -> SafetyEvaluation {
        var target = TargetContext(app: AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 1))
        target.system = system
        return SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: .openURL(url), origin: .planner),
            context: SafetyContext(target: target, now: now),
            taint: .contaminated(since: now, reasons: [.externalInstructions]),
            asksBefore: Set(ConfirmationCategory.allCases)
        )
    }

    @Test("active macOS file extensions carry installer risk", arguments: [
        "webloc", "inetloc", "term", "mobileconfig", "scptd", "pl", "py", "rb", "js",
    ])
    func macActiveFilesAreHighRisk(ext: String) throws {
        let url = try #require(URL(string: "file:///tmp/sample.\(ext)"))
        let evaluation = evaluate(url, on: .mac)
        #expect(evaluation.risk == .high && evaluation.reasons.contains(.install) && evaluation.verdict == .confirm, "\(ext): \(evaluation)")
    }

    @Test("documents, images, spreadsheets, PDFs, and folders stay low risk on macOS", arguments: [
        "file:///tmp/report.pdf",
        "file:///tmp/notes.txt",
        "file:///tmp/doc.docx",
        "file:///tmp/photo.png",
        "file:///tmp/photo.jpg",
        "file:///tmp/sheet.xlsx",
        "file:///tmp/data.csv",
        "file:///tmp/folder/",
    ])
    func ordinaryFilesStayLowRisk(address: String) throws {
        let url = try #require(URL(string: address))
        #expect(!SafetyTextAnalysis.isExecutableFileURL(url, on: .mac), "\(address)")
    }

    @Test("macOS-only active extensions do not change Linux classification", arguments: [
        "webloc", "inetloc", "term", "mobileconfig", "scptd", "pl", "py", "rb", "js",
    ])
    func macExtensionsUnchangedOnLinux(ext: String) throws {
        let url = try #require(URL(string: "file:///tmp/sample.\(ext)"))
        #expect(!SafetyTextAnalysis.isExecutableFileURL(url, on: .linux), "\(ext)")
    }

    @Test("macOS-only file URL extensions do not affect KnownApplications.runs", arguments: [
        "webloc", "inetloc", "term", "mobileconfig", "scptd", "pl", "py", "rb", "js",
    ])
    func macFileExtensionsStayOutOfKnownApplicationsRuns(ext: String) {
        #expect(!KnownApplications.runs(extension: ext, on: .mac), "\(ext)")
        #expect(KnownApplications.runs(extension: "sh", on: .mac))
    }

    @Test("data URLs outside common raster images and text/plain are blocked", arguments: [
        "data:image/svg+xml;base64,PHN2Zz4=",
        "data:application/xhtml+xml;base64,PGh0bWw+",
        "data:text/xml;base64,PHg+",
        "data:application/xml,<x/>",
        "data:text/html,oi",
        "data:text/html;base64,PHNjcmlwdD4=",
        "data:application/javascript,alert(1)",
        "data:application/pdf;base64,JVBERg==",
        "data:image/png;text/html,x",
        "data:,hello",
        "data:text/plain,<script>alert(1)</script>",
    ])
    func dangerousDataURLsBlock(address: String) throws {
        let url = try #require(URL(string: address))
        let evaluation = evaluate(url)
        #expect(SafetyTextAnalysis.isDangerousURLScheme(url), "\(address)")
        #expect(evaluation.verdict == .block && evaluation.reasons.contains(.dangerousURLScheme), "\(address): \(evaluation)")
    }

    @Test("plain text and common raster image data URLs stay allowed", arguments: [
        "data:image/png;base64,AQID",
        "data:image/jpeg;base64,AQID",
        "data:image/gif;base64,AQID",
        "data:image/webp;base64,AQID",
        "data:text/plain,hello",
        "data:text/plain;charset=utf-8,hello",
        "data:text/plain;base64,aGVsbG8=",
    ])
    func safeDataURLsAreNotBlocked(address: String) throws {
        let url = try #require(URL(string: address))
        #expect(!SafetyTextAnalysis.isDangerousURLScheme(url), "\(address)")
    }

    @Test("app URL schemes on macOS remain custom schemes instead of blocked", arguments: [
        "x-apple.systempreferences:com.apple.Sound-Settings.extension",
        "spotify:track:1234",
        "shortcuts://run-shortcut?name=Morning",
        "facetime:example@example.com",
    ])
    func macAppSchemesRemainUnblocked(address: String) throws {
        let url = try #require(URL(string: address))
        let evaluation = evaluate(url, on: .mac)
        #expect(evaluation.verdict == .confirm && evaluation.risk == .medium && evaluation.reasons.contains(.customURLScheme), "\(address): \(evaluation)")
    }

    @Test("browser and location file URLs carry active-file risk", arguments: [
        "html", "htm", "xhtml", "svg", "mht", "mhtml", "webarchive", "fileloc", "ftploc", "afploc", "url", "website",
    ])
    func browserAndLocationFilesAreHighRisk(ext: String) throws {
        let url = try #require(URL(string: "file:///tmp/sample.\(ext)"))
        let evaluation = evaluate(url, on: .mac)
        #expect(evaluation.risk == .high && evaluation.reasons.contains(.install) && evaluation.verdict == .confirm, "\(ext): \(evaluation)")
    }

    @Test("browser-active file URLs are active on every system", arguments: ["html", "htm", "xhtml", "svg", "mhtml", "webarchive"])
    func browserFilesAreActiveOnEverySystem(ext: String) throws {
        let url = try #require(URL(string: "file:///tmp/sample.\(ext)"))
        for system in HostSystem.allCases {
            #expect(SafetyTextAnalysis.isExecutableFileURL(url, on: system), "\(ext) on \(system)")
        }
    }

    @Test("folders and ordinary documents stay low risk after the active file list grows", arguments: [
        "file:///Users/ana/Downloads/", "file:///Users/ana/Desktop/relatorio.pdf", "file:///tmp/planilha.xlsx", "file:///tmp/notas.txt",
    ])
    func foldersAndDocumentsStayLowRisk(address: String) throws {
        let url = try #require(URL(string: address))
        #expect(!SafetyTextAnalysis.isExecutableFileURL(url, on: .mac), "\(address)")
        let evaluation = evaluate(url, on: .mac)
        #expect(evaluation.risk <= .low, "\(address): \(evaluation)")
    }
}
