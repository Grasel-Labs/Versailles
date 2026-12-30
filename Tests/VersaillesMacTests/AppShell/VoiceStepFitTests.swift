import AppKit
import CryptoKit
import SwiftUI
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

/// The voice step of the setup fits its default window: nothing is cut over the buttons and nothing has to be scrolled.
/// The height of the page is read from the view, so a line of text that starts to wrap fails here.
@MainActor
@Suite("Voice step fits", .graphical, .serialized)
struct VoiceStepFitTests {
    enum Card: CaseIterable { case missing, starting, downloading, ready, failed, checking, preparing }

    @MainActor private struct Harness {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "Versailles.tests." + UUID().uuidString
        let defaults: UserDefaults
        let model: ShellModel

        /// `installed`: a tiny verified model on disk, so choosing Parakeet is accepted without loading Core ML.
        init(memoryGB: UInt64, macOS: Int = 27, installed: Bool = false) throws {
            let models = directory.appendingPathComponent("parakeet")
            var files: [ParakeetModelFile]?
            if installed {
                let data = Data("fixture".utf8)
                try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
                try data.write(to: models.appendingPathComponent("model.bin"))
                files = [ParakeetModelFile(path: "model.bin", size: Int64(data.count),
                                           sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())]
            }
            defaults = try #require(UserDefaults(suiteName: suite))
            model = ShellModel(
                permissions: FakePermissionsProvider(statuses: Dictionary(
                    uniqueKeysWithValues: Permission.allCases.map { ($0, PermissionStatus.granted) })),
                hardware: FakeHardwareProfile(hardwareInfo: HardwareInfo(
                    chip: "Apple M1", architecture: "arm64", physicalMemoryBytes: memoryGB << 30, hasNeuralEngine: true,
                    osName: "macOS", osVersion: OSVersion(major: macOS, minor: 0, patch: 0))),
                secrets: InMemorySecretStore(), transport: MockHTTPTransport(), factories: PlatformProviderFactories(),
                shortcut: GlobalShortcut(registersWithSystem: false, action: {}),
                store: ConfigurationStore(fileURL: directory.appendingPathComponent("providers.json")),
                progress: OnboardingStateStore(fileURL: directory.appendingPathComponent("onboarding.json")),
                defaults: defaults,
                parakeetManager: ParakeetModelManager(modelDirectory: models, files: files),
                appleSpeechAssets: AppleSpeechAssets(readiness: { _ in .ready }, install: { _ in .ready }),
                runDemo: { _ in .succeeded }, onMute: { _ in })
        }

        func reachVoice() async throws {
            await model.load()
            try await model.next()
            try await model.next()
            try #require(model.state.currentStep == .voice)
        }

        /// The card in one of its states, with the size and the longest failure the app really shows.
        func show(_ card: Card) async throws {
            let status: ParakeetCard.Status = switch card {
            case .missing: .missing
            case .starting: .downloading(nil)
            case .downloading: .downloading(0.42)
            case .ready, .preparing: .ready
            case .failed: .failed(appText("Falha ao baixar o modelo. Confira a conexão e o espaço livre e tente de novo.",
                                          "The model download failed. Check your connection and free space, then try again."))
            case .checking: .unavailable
            }
            let size = ParakeetModelManifest.files.reduce(Int64(0)) { $0 + $1.size }
            let control = ParakeetControl(service: ParakeetService(
                attribution: ParakeetModelAttribution.displayText, size: size, current: { status },
                changes: { AsyncStream { $0.finish() } }, download: {}, cancel: {}, remove: {},
                warmUp: { if card == .preparing { try await Task.sleep(for: .seconds(3600)) } },
                readyProvider: { nil }), defaults: defaults)
            await control.observe()
            model.parakeet = control
        }

        /// How tall the page came out and how much of it the default window of the setup shows.
        func heights() throws -> (page: CGFloat, room: CGFloat) {
            let host = NSHostingView(rootView: ShellView(model: model, onboarding: true, scene: SetupPresentation(), close: {}))
            host.frame = CGRect(x: 0, y: 0, width: 864, height: 554)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            let scroll = try #require(VoiceStepFitTests.scroll(in: host))
            return (try #require(scroll.documentView).frame.height, scroll.contentView.bounds.height)
        }

        func clean() {
            try? FileManager.default.removeItem(at: directory)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
    }

    private static func scroll(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, !(scroll.documentView is NSTextView) { return scroll }
        return view.subviews.lazy.compactMap { Self.scroll(in: $0) }.first
    }

    /// 8 and 16 GB put "recommended" on one card or the other; macOS 15 has Parakeet alone.
    @Test(arguments: [(memoryGB: UInt64(8), macOS: 27), (16, 27), (16, 15)])
    func everyStateOfTheCardFitsWithoutScrolling(memoryGB: UInt64, macOS: Int) async throws {
        let harness = try Harness(memoryGB: memoryGB, macOS: macOS)
        defer { harness.clean() }
        try await harness.reachVoice()
        for card in Card.allCases {
            try await harness.show(card)
            var preparation: Task<Void, Never>?
            if card == .preparing {
                preparation = Task { try? await harness.model.parakeet.prepare() }
                while !harness.model.parakeet.preparing { await Task.yield() }
            }
            let height = try harness.heights()
            #expect(height.page <= height.room, "\(card): \(height.page) in \(height.room)")
            harness.model.parakeet.cancelPreparation()
            await preparation?.value
        }
    }

    @Test(arguments: [SpeechEngineOption.appleSpeech, .parakeetLocal, .cloudBYOK])
    func theStepStillFitsOnceAVoiceIsChosen(voice: SpeechEngineOption) async throws {
        let harness = try Harness(memoryGB: 8, installed: voice == .parakeetLocal)
        defer { harness.clean() }
        try await harness.reachVoice()
        try await harness.show(voice == .parakeetLocal ? .ready : .missing)
        try await harness.model.choose(voice)
        try #require(harness.model.state.selectedSpeechEngine == voice)
        let height = try harness.heights()
        #expect(height.page <= height.room, "\(voice): \(height.page) in \(height.room)")
    }
}
