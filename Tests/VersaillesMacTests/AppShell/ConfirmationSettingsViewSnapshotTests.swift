import AppKit
import SwiftUI
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesMac

/// Renders the new page through the same `ImageRenderer` path the other settings snapshots use.
@Suite(.graphical)
@MainActor
struct ConfirmationSettingsViewSnapshotTests {
    @Test func rendersFourLinesInLightAndDark() throws {
        let folder = ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_SNAPSHOTS"]
        var rendered: [(scheme: ColorScheme, png: Data)] = []
        for scheme in [ColorScheme.light, .dark] {
            let view = ConfirmationSettingsView(locale: .ptBR, store: InMemoryConfirmationPreferencesStore())
                .buttonStyle(SetupButtonStyle())
                .toggleStyle(SetupSwitch())
                .tint(Color.setupAccent)
                .frame(width: 548)
                .padding(24)
                .background(scheme == .dark ? Color(dobra: 0x222328) : Color(dobra: 0xfbf9f5))
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            #expect(bitmap.pixelsWide == 2 * (548 + 48))
            #expect(bitmap.pixelsHigh >= 2 * 300, "the four lines and the rest of the page are drawn, not an empty view")
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            rendered.append((scheme, png))
            if let folder {
                let url = URL(fileURLWithPath: folder).appendingPathComponent("confirmations-\(scheme).png")
                try png.write(to: url)
            }
        }
        #expect(rendered.count == 2 && rendered[0].png != rendered[1].png, "light and dark are not the same picture")
    }
}
