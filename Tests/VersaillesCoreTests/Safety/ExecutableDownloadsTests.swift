import Foundation
import Testing
@testable import VersaillesCore

@Suite("Download URL detection across systems")
struct ExecutableDownloadsTests {
    @Test("packages, installers, and scripts from all three systems count as downloads", arguments: [
        "deb", "rpm", "appimage", "run", "flatpak", "flatpakref", "flatpakrepo", "snap", "desktop",
        "msi", "msp", "msix", "msixbundle", "appx", "appxbundle", "appinstaller",
        "bat", "cmd", "ps1", "vbs", "vbe", "jse", "wsf", "hta", "scr", "pif", "cpl", "msc", "reg", "lnk",
        "dmg", "pkg", "mpkg", "sh", "exe", "jar", "zip",
    ])
    func executableAndArchiveExtensionsCount(ext: String) throws {
        let url = try #require(URL(string: "https://example.invalid/file.\(ext)"))
        #expect(HarmlessClick.startsADownload(url), "\(ext)")
        let evaluation = SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: .openURL(url), origin: .planner),
            context: SafetyContext(target: TargetContext(), now: Date(timeIntervalSince1970: 1_700_000_000)),
            taint: .clean,
            speaker: .loudspeaker
        )
        #expect(evaluation.verdict == .confirm, "\(ext): \(evaluation)")
    }

    @Test("browser text files, domains, and code repository blob or tree pages stay excluded", arguments: [
        "https://example.invalid/app.js",
        "https://example.invalid/tool.py",
        "https://example.invalid/script.rb",
        "https://example.invalid/index.html",
        "https://github.com/org/repo/blob/main/install.sh",
        "https://github.com/org/repo/blob/main/install.sh?raw=0",
        "https://github.com/org/repo/blob/main/install.sh?raw=false",
        "https://github.com/org/repo/tree/main/pkg.deb",
        "https://gitlab.com/org/repo/-/blob/main/setup.ps1",
        "https://gitlab.com/g1/g2/repo/-/blob/main/setup.ps1",
        "https://gitlab.com/org/repo/-/tree/main/pkg.deb",
        "https://git.sr.ht/~org/repo/tree/main/item/install.sh",
    ])
    func excludedURLsDoNotCount(address: String) throws {
        let url = try #require(URL(string: address))
        #expect(!HarmlessClick.startsADownload(url), "\(address)")
    }

    @Test("blob or tree paths outside code hosts or with raw/download queries still count as downloads", arguments: [
        "https://qualquer.com/blob/x/app.dmg",
        "https://qualquer.com/tree/x/pkg.deb",
        "https://gitlab.example/org/repo/-/blob/main/setup.ps1",
        "https://github.com/org/repo/blob/main/install.sh?raw=1",
        "https://github.com/org/repo/blob/main/install.sh?raw=true",
        "https://github.com/org/repo/blob/main/app.dmg?download",
        "https://github.com/org/repo/blob/main/app.dmg?download=1",
        "https://gitlab.com/org/repo/-/blob/main/setup.ps1?raw=1",
        "https://github.com/org/repo/blob/main/install.sh?raw",
        "https://github.com/org/repo/blob/main/install.sh?raw=",
        "https://github.com/alguem/blob/releases/download/v1/setup.exe",
        "https://github.com/alguem/tree/releases/download/v1/setup.exe",
        "https://gitlab.com/alguem/blob/-/releases/v1/setup.exe",
        "https://gitlab.com/alguem/tree/-/releases/v1/setup.exe",
        "https://github.com/org/repo/releases/download/blob/setup.exe",
        "https://git.sr.ht/~alguem/blob/archive/v1/setup.exe",
    ])
    func nonCodeOrRawBlobURLsStillCount(address: String) throws {
        let url = try #require(URL(string: address))
        #expect(HarmlessClick.startsADownload(url), "\(address)")
    }

    @Test("element text with a domain name is not treated as a download")
    func domainInElementTextDoesNotCount() {
        let link = ScreenElement(id: ElementID(rawValue: "l1"), role: .link, rawRole: "AXLink", title: "Open example.com", label: "Open example.com")
        #expect(!HarmlessClick.startsADownload(link))
        let blob = ScreenElement(id: ElementID(rawValue: "l2"), role: .link, rawRole: "AXLink", title: "https://github.com/org/repo/blob/main/install.sh")
        #expect(!HarmlessClick.startsADownload(blob))
        let bareHostBlob = ScreenElement(id: ElementID(rawValue: "l2b"), role: .link, rawRole: "AXLink", title: "github.com/org/repo/blob/main/install.sh")
        #expect(!HarmlessClick.startsADownload(bareHostBlob))
        let relBlob = ScreenElement(id: ElementID(rawValue: "l2c"), role: .link, rawRole: "AXLink", title: "src/blob/x.dmg")
        #expect(HarmlessClick.startsADownload(relBlob))
        let otherSite = ScreenElement(id: ElementID(rawValue: "l2d"), role: .link, rawRole: "AXLink", title: "https://qualquer.com/blob/x/app.dmg")
        #expect(HarmlessClick.startsADownload(otherSite))
        let rawBlob = ScreenElement(id: ElementID(rawValue: "l2e"), role: .link, rawRole: "AXLink", title: "https://github.com/org/repo/blob/main/install.sh?raw=1")
        #expect(HarmlessClick.startsADownload(rawBlob))
        let bareRawBlob = ScreenElement(id: ElementID(rawValue: "l2e2"), role: .link, rawRole: "AXLink", title: "https://github.com/org/repo/blob/main/install.sh?raw")
        #expect(HarmlessClick.startsADownload(bareRawBlob))
        let blobRepo = ScreenElement(id: ElementID(rawValue: "l2e3"), role: .link, rawRole: "AXLink", title: "https://github.com/alguem/blob/releases/download/v1/setup.exe")
        #expect(HarmlessClick.startsADownload(blobRepo))
        let downloadBlob = ScreenElement(id: ElementID(rawValue: "l2f"), role: .link, rawRole: "AXLink", title: "https://github.com/org/repo/blob/main/app.dmg?download")
        #expect(HarmlessClick.startsADownload(downloadBlob))
        let deb = ScreenElement(id: ElementID(rawValue: "l3"), role: .link, rawRole: "AXLink", title: "Download app.deb")
        #expect(HarmlessClick.startsADownload(deb))
    }
}
