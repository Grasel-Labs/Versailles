import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
@testable import VersaillesLinux

/// For the eye: writes each page as the window gets it, one file each, for `gjs -m Resources/linux/settings.js < file` to draw.
@MainActor @Suite struct LinuxSettingsPicturesTests {
    private struct Message: Encodable { var open: String, section: String? }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_PICTURES"] != nil), arguments: ["pt-BR", "en-US"])
    func pagesForTheWindowToDraw(_ language: String) async throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_PICTURES"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let computer = HardwareInfo(chip: "Intel Core i5", architecture: "x86_64", physicalMemoryBytes: 17_179_869_184, hasNeuralEngine: false,
                                    osName: "Ubuntu", osVersion: OSVersion(major: 26, minor: 4, patch: 0))
        let change: (inout WindowsSettings.Outside) -> Void = {
            $0.microphone = { .granted }
            $0.computer = { computer }
            $0.version = "0.3.0"
        }
        func write(_ bench: Bench, _ name: String, _ section: SettingsSection?) async throws {
            let line = try await JSONEncoder().encode(Message(open: SettingsLine.encode(bench.settings.lines), section: section?.rawValue))
            try (line + Data("\n".utf8)).write(to: folder.appendingPathComponent("\(language)-\(name).json"))
        }

        let bench = try Bench(languages: [language], saved: [.jev(), .anthropic(), .quebraGalho()], change)
        defer { bench.end() }
        try bench.voice.pretendToHave(.parakeet)
        await bench.settings.start()
        await bench.settings.show(welcome: false)
        for section in SettingsSection.allCases { try await write(bench, section.rawValue, section) }
        await bench.take("provider.edit:jev\t")
        try await write(bench, "providers-edit", .providers)
        await bench.take("provider.back\t", "provider.add\t")
        try await write(bench, "providers-add", .providers)
        await bench.settings.showReport()
        try await write(bench, "report", .privacy)

        // A new version that waits for the person, that goes in while the system asks for the password, and that is in.
        let updating = try Bench(languages: [language], change), next = AppVersionNumber("0.3.1")!, center = NotificationCenter()
        defer { updating.end() }
        let (password, typed) = AsyncStream<Void>.makeStream()
        var work = UpdateModel.Work.unavailable
        work.ready = { next }
        work.staysOpen = true
        work.install = { _, _ in for await _ in password {} }
        let settings = UpdateSettings(defaults: updating.defaults)
        settings.lastCheck = .now
        let model = UpdateModel(current: AppVersionNumber("0.3.0"), canReplace: true, settings: settings, work: work)
        let updates = LinuxUpdates(model, settings: updating.settings, notice: { _, _ in true }, sinceInput: { 60 }, installed: {}, center: center)
        await updating.settings.start()
        updates.start()
        await updates.change(to: .idle)
        #expect(model.phase == .ready(next))
        await updating.settings.show(welcome: false)
        try await write(updating, "general-ready", .general)
        center.post(name: .versaillesUpdateRestart, object: nil)
        try await eventually("it goes in") { model.phase == .installing(next) }
        await updating.settings.show(welcome: false)
        try await write(updating, "general-installing", .general)
        typed.finish()
        try await eventually("it is in") { model.phase == .installed(next) }
        await updating.settings.show(welcome: false)
        try await write(updating, "general-installed", .general)

        let new = try Bench(languages: [language], change)
        defer { new.end() }
        await new.settings.start()
        await new.settings.show(welcome: true)
        for step in 1...7 {
            #expect(await new.settings.lines.contains { if case .setup(step, _, _, _, _, _, _) = $0 { true } else { false } })
            try await write(new, "welcome-\(step)", nil)
            let mayBeSkipped = await new.settings.lines.contains { if case .footerButton("welcome.skip", _, _, _, _) = $0 { true } else { false } }
            await new.take(mayBeSkipped ? "welcome.skip\t" : "welcome.next\t")
        }
    }
}
